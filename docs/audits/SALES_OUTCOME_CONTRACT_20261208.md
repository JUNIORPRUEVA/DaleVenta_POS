# Contrato de resultados de venta y corrección del incidente LANOTABAR

**Fecha:** 2026-12-08
**Rama:** `agent/sales-outcome-contract-20261208`
**Worktree:** `C:\t\fp-sales-repair-20261208` (aislado de `C:\t\fp-open-tickets-pr-20261208`)
**Base:** `origin/production-main` = `8cc2b2e32` (PR #69)

---

## 1. Resumen ejecutivo

El intento de venta de RD$2,033 en LANOTABAR fue **rechazado por existencias
insuficientes** (`INSUFFICIENT_WAREHOUSE_STOCK`, HTTP 409). El backend lanza ese
rechazo **dentro** del `$transaction` de la venta, por lo que la venta, sus
partidas y la rebaja de inventario se revierten juntas: no existe venta que
conciliar.

El cliente Flutter, sin embargo, solo liberaba el intento de cobro para cinco
códigos «de caja». El de existencias no estaba en esa lista, así que el intento
quedaba como `requires_action` y aparecía en el Centro de recuperación como
«Cobro por confirmar». La verificación posterior no podía concluir nada
(no hay venta ni movimiento de caja que buscar), y la pantalla se quedaba
esperando una prueba que nunca iba a llegar.

**Corregido en esta rama:** un rechazo por existencias es un **rechazo
definitivo**. Se registra evidencia auditable, se libera el intento, el ticket
sigue editable y **no se abre ninguna incidencia**.

**Revierte de forma explícita** el cierre manual de operaciones inciertas que se
había añadido en un intento anterior: un resultado `UNKNOWN` **no** es prueba de
que la venta no exista y ninguna autorización administrativa puede sustituir la
evidencia transaccional.

---

## 2. Entorno y línea base

Preparado igual que el CI (`cp .env.example .env`). El `.env` no se versiona.

| Comprobación | Resultado | Evidencia |
| --- | --- | --- |
| `flutter analyze` (base, sin cambios) | 1 aviso preexistente, exit 1 | `.uat/evidence/sales-repair/baseline-analyze.txt` |
| Aviso | `The asset file '.env' doesn't exist` | preexistente; el CI crea el `.env` |
| `flutter test test/modules/ventas test/features/offline test/core/offline test/core/errors` (base) | **482 pasan, 3 omitidas, exit 0** | `.uat/evidence/sales-repair/baseline-tests.txt` |

No se partió de un árbol sucio: el worktree del PR de tickets
(`integration/open-tickets-sync-20261208`, `e376b3040`) se dejó **sin cambios
locales** antes de crear esta rama.

---

## 3. Causa raíz (evidencia en código)

| Paso | Evidencia |
| --- | --- |
| El rechazo por stock se lanza dentro de la transacción | `apps/api/src/sales/sales.service.ts` (~2275) llama a `decreaseStockForSaleInTransaction` dentro de `this.prisma.$transaction(...)` (~2079); `apps/api/src/inventory/inventory-mutation.service.ts` devuelve `conflict("INSUFFICIENT_WAREHOUSE_STOCK", …)` |
| La transacción se revierte completa | El `throw` sale del callback de `$transaction`; Prisma revierte venta, partidas y `inventoryMovement` |
| No hay efectos externos | La preparación fiscal (`apps/api/src/ecf/documents/ecf-preparation.service.ts`) solo reserva numeración/metadatos en la misma base; no hay llamadas HTTP al proveedor en la preparación |
| El cliente no lo clasificaba como definitivo | `apps/fulltech_app/lib/modules/ventas/data/ventas_repository.dart`: la lista de 409 definitivos solo incluía códigos de caja |
| La cola lo marcaba como atención humana | `apps/fulltech_app/lib/core/offline/sync_queue_service.dart` → `requires_action` |
| La verificación no podía concluir | `apps/api/src/sales/sale-attempt-reconciliation.service.ts` devuelve `CONFIRMED` / `NOT_FOUND` / `UNKNOWN`; sin venta ni movimiento, `NOT_FOUND`; el cliente solo permite cerrar con `NOT_FOUND`/`DEFINITIVELY_REJECTED` **previa comprobación**, y el pendiente quedaba visible |

---

## 4. Contrato central de resultados

Nuevo módulo puro: `apps/fulltech_app/lib/modules/ventas/domain/sale_outcome.dart`.

Tres clases, decididas por **código de negocio** (no por HTTP):

| Clase | Significado | Efecto |
| --- | --- | --- |
| `definitivelyRejected` | El backend garantiza que no hubo venta ni efectos pendientes | Se registra evidencia, se libera el intento, no hay incidencia |
| `conflict` | La identidad de la operación ya se usó con otro contenido, o un saldo cambió | Se conserva y se revisa: la operación original pudo registrarse |
| `uncertain` | Sin evidencia suficiente (5xx, 408, 429, timeout, 409 desconocido) | Se conserva y se verifica |

### Códigos clasificados como rechazo definitivo (auditados)

| Código | Dónde se lanza | Garantía |
| --- | --- | --- |
| `INSUFFICIENT_WAREHOUSE_STOCK` | dentro del `$transaction` de la venta | rollback completo |
| `ECF_LINE_CLASSIFICATION_UNCONFIRMED` | antes del `$transaction` (~2059) | sin escrituras |
| `ECF_SALE_NOT_READY` | antes (~2039) o al inicio del `$transaction` (~2087) | rollback |
| `ECF_SEQUENCE_EXPIRY_MISMATCH` | inicio del `$transaction` (~2092) | rollback |
| `ECF_NORMAL_SALES_DISABLED` | antes (~2031) | sin escrituras |
| `CASH_SESSION_STALE`, `CASH_OPERATION_BEFORE_SHIFT`, `CASH_OPERATION_AFTER_CLOSE` | `cash-operation-window.ts`, invocados por `resolveOriginCashSessionForSale` **antes** del `$transaction` (~2005) | sin escrituras |
| `ORIGIN_SESSION_NOT_FOUND`, `ORIGIN_SESSION_CLOSED`, `LEGACY_MISSING_SESSION`, `INVALID_PARTIAL_FINANCIAL_REQUEST` | mismo guardián previo (~2570) | sin escrituras |
| HTTP 400/401/403/404/422 sin código de conflicto | validación, sesión, permisos | sin escrituras |

### Señales que NUNCA liberan el intento

| Señal | Motivo |
| --- | --- |
| 5xx, 408, 429, sin respuesta | el servidor pudo haber procesado la operación |
| 409 con código desconocido | no hay evidencia |
| `IDEMPOTENCY_PAYLOAD_MISMATCH`, `SALE_FISCAL_INTENT_MISMATCH` | la primera petición pudo completarse |
| `CREDIT_BALANCE_CHANGED`, `CASH_MOVEMENT_IDENTITY_MISMATCH`, `CASH_SESSION_REQUIRES_REVIEW` | conflicto real |
| `code` y `errorCode` **distintos** en el mismo cuerpo | respuesta inconsistente: no es un rechazo tipado |

Ese último punto lo detectó una prueba adversarial existente
(`checkout_cash_recovery_test.dart`, caso `unmatched-code`) y se conservó su
comportamiento: antes de centralizar, una respuesta con `code` y `errorCode`
en desacuerdo ya se trataba como incierta.

---

## 5. Cambios realizados

### Flutter

| Archivo | Cambio |
| --- | --- |
| `lib/modules/ventas/domain/sale_outcome.dart` | **nuevo**: clasificador puro con evidencia documentada |
| `lib/modules/ventas/data/ventas_repository.dart` | usa el clasificador; sustituye la lista dispersa; registra evidencia del rechazo (`AUTO_DEFINITIVELY_REJECTED`) de forma atómica y libera el intento |
| `lib/core/offline/sale_attempt_audit.dart` | nueva decisión auditable `autoDefinitivelyRejected` (`AUTO_DEFINITIVELY_REJECTED`) |
| `lib/core/offline/sync_queue_service.dart` | deja de duplicar el parseo de códigos: usa `saleFailureCode` (con la regla de `code`/`errorCode` consistentes) |
| `lib/core/errors/operation_error_message.dart` | el mensaje empieza por **«No se realizó el cobro»** para no dejar duda de si el dinero pudo cobrarse |

### Pruebas

| Archivo | Cobertura |
| --- | --- |
| `test/modules/ventas/sale_outcome_classification_test.dart` | **nuevo**: 19 casos (definitivos, conflictos, inciertos, normalización, campos en desacuerdo) |
| `test/modules/ventas/sale_attempt_durability_test.dart` | el rechazo por stock deja **cero** intentos, deja auditoría y **no bloquea** el mismo carrito |
| `test/core/offline/sync_status_menu_button_test.dart` | expectativa del mensaje actualizada |

### Revertido (riesgo de seguridad)

| Cambio anterior | Motivo de la reversión |
| --- | --- |
| Botón «Cerrar pendiente» para resultados `UNKNOWN` con autorización administrativa | Un resultado no concluyente no demuestra que la venta no exista. La autorización no sustituye la evidencia. |

---

## 6. Resultado de pruebas ejecutadas

| Comando | Resultado |
| --- | --- |
| `flutter analyze lib/...` (archivos tocados) | **No issues found** |
| `flutter test test/modules/ventas test/features/offline test/core/offline test/core/errors` | **501 pasan, 3 omitidas, exit 0** (base: 482) |
| `flutter test test/core test/modules/ventas test/modules/cotizaciones test/features/offline` | **1660 pasan, 5 omitidas, exit 0** |

Evidencia: `.uat/evidence/sales-repair/after-tests.txt` y
`.uat/evidence/sales-repair/regression-broad.txt`.

`checkout_cash_recovery_test.dart` sigue exigiendo que un resultado incierto
bloquee el ticket original: los cuatro casos (`timeout`, `generic-conflict`,
`unmatched-code`, `server-error`) pasan.

---

## 7. Lo que NO se ha hecho (no declarar verificado)

| Área | Estado | Motivo |
| --- | --- | --- |
| Consulta de solo lectura a producción (LANOTABAR, RD$2,033) | **NO EJECUTADA** | No hay credenciales ni acceso autorizado en esta sesión. No se asume que la venta no exista: el 409 dentro de la transacción lo hace muy probable, pero exige evidencia en la base de esa empresa |
| Pruebas con PostgreSQL real (backend) | **NO EJECUTADAS** | Requieren `npm ci` y una base aislada; no se han arrancado en esta sesión |
| Facturación electrónica end-to-end (E31/E32 contra proveedor/sandbox) | **NO EJECUTADA** | Prohibido emitir comprobantes reales; requiere entorno de sandbox |
| Windows / Android / iOS / Web en dispositivo | **NO VALIDADO** | Aquí solo se ejecutaron pruebas automatizadas de Flutter |
| UX de rechazos en ventas ya cobradas **offline** | **PENDIENTE DE DECISIÓN** | Hoy un rechazo por stock de una venta offline sigue pidiendo revisión humana (correcto: el cliente ya se fue con la mercancía). Cambiarlo es una decisión comercial/financiera |
| Reconciliación masiva de pendientes antiguos | **NO IMPLEMENTADA** | Requiere simulación, respaldo y autorización expresa antes de tocar datos |

---

## 8. Riesgos y limitaciones conocidas

1. **«No se realizó el cobro» describe el registro, no el efectivo.** Si el
   cajero ya recibió dinero en efectivo antes del rechazo, el mensaje correcto
   es que la venta no se registró: devolver o aplicar ese dinero es un acto
   humano que el sistema no puede deducir.
2. **`INSUFFICIENT_WAREHOUSE_STOCK` en la cola offline** sigue siendo
   `requires_action`, a propósito. La venta se registró localmente con el
   cliente delante; liberarla en silencio ocultaría mercancía entregada.
3. **Un backend antiguo** que no envíe `errorCode` sigue funcionando: el
   clasificador acepta un solo campo. Si envía ambos y no coinciden, se
   conserva el intento.
4. **La clasificación no cubre `POST /sales/:id/return` ni abonos**: son otros
   flujos con su propio contrato; no se han tocado.

---

## 9. Despliegue

No se ha desplegado nada. Para publicar:

1. PR de esta rama contra `production-main`.
2. CI (`multi-tenant-security`, `flutter-regression`).
3. Imagen de backend y PWA desde el commit de merge.
4. Implementar **backend primero**, luego PWA.
5. Verificar commit, health y variables; migraciones deshabilitadas (no hay
   migraciones en este cambio).

**Reversión:** el cambio es de cliente; revertir la imagen de la PWA restaura el
comportamiento anterior sin tocar datos. No hay migraciones ni cambios de
esquema.

---

## 10. Veredicto

**NO APTO PARA PRODUCCIÓN todavía.**

El defecto concreto del incidente está corregido y probado en el cliente, pero
los criterios de aceptación de la misión exigen además: auditoría de producción
del intento de RD$2,033, pruebas con PostgreSQL real, validación fiscal en
sandbox y validación en al menos Windows y Android. Nada de eso se ha ejecutado
en esta sesión.

**Apto para revisión y CI**, no para despliegue.
