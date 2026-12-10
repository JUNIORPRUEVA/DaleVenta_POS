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
| PostgreSQL real aislado (17.9, puerto 55500, base `fullpos_ecf_ephemeral_test`) | `prisma migrate deploy` + `validate` con exit 0 |
| `sales-ecf-atomic-postgres.integration-spec.ts` (incluye 4 pruebas nuevas) | **24/24, exit 0** |
| `npm run test:tenant` | **97/97, exit 0** |
| `npm run test:security` | **30 pasan, 4 omitidas, exit 0** |
| Suites E32 sandbox (env-gated) sin `APP_ENV=uat` | 38 fallos por `E32_RECONCILIATION_UAT_REQUIRED` |
| Las mismas suites con `APP_ENV=uat UAT_LOCAL_ONLY=true` | **41/41, exit 0** (fallo solo de entorno) |

Evidencia: `.uat/evidence/sales-repair/` (`after-tests.txt`,
`regression-broad.txt`, `api-unit-sales-inventory.txt`, `api-tenant.txt`,
`api-security.txt`).

### Pruebas omitidas de la regresión amplia (las 5 identificadas)

| Prueba | Motivo | ¿Toca ventas/caja/inventario? |
| --- | --- | --- |
| `core/api/env_uat_define_test.dart` | exige `--dart-define=API_BASE_URL=<UAT>` | No: comprueba la URL de entorno |
| `core/app_update/phase17_https_update_bank_test.dart` | opt-in con candidate aislado + fixture TLS | No: actualizador |
| `core/offline/offline_store_uat_copy_test.dart` | exige `FULLPOS_PHASE15_SQLITE_COPY=true` y una copia UAT en `C:\src\fullpos-offline-safe-48h` | **Sí, pero no ejecutada** |
| `core/offline/offline_mayoreo_http_acceptance_test.dart` | exige `FULLPOS_COMBINED_HTTP_UAT=true` | **Sí, pero no ejecutada** |
| `core/offline/phase16_process_worker_test.dart` | exige `FULLPOS_PHASE16_CHILD=true` (se relanza como hijo) | **Sí, pero no ejecutada** |

Ya estaban omitidas antes de la reparación: ninguna de las cinco se añadió en
esta rama. Se listan como **no aprobadas**.

`checkout_cash_recovery_test.dart` sigue exigiendo que un resultado incierto
bloquee el ticket original: los cuatro casos (`timeout`, `generic-conflict`,
`unmatched-code`, `server-error`) pasan.

---

## 7. Lo que NO se ha hecho (no declarar verificado)

| Área | Estado | Motivo |
| --- | --- | --- |
| Consulta a producción (LANOTABAR, RD$2,033) | **NO EJECUTADA** | No hay credenciales en esta sesión. Se entrega `apps/api/scripts/audit/lanotabar-readonly.ts` (solo lectura, validado contra esquema real) para ejecución controlada. No se asume que la venta no exista |
| Pruebas con PostgreSQL real (backend) | **EJECUTADAS** | Clúster aislado 17.9, base efímera; ver sección 6 |
| Facturación electrónica end-to-end contra proveedor/sandbox real | **NO EJECUTADA** | Solo simulación: E31/E32 con `ALANUBE_ENABLE_REAL_CALLS=false`; ningún comprobante real |
| Windows / Android / iOS / Web en dispositivo | **NO VALIDADO** | Solo pruebas automatizadas en el host Windows; sin emuladores ni navegador |
| UX de rechazos en ventas ya cobradas **offline** | **PENDIENTE DE DECISIÓN** | Ver `docs/audits/OFFLINE_SAFE_48H_AUDIT_20261208.md` (3 alternativas, ninguna implementada) |
| Reconciliación masiva de pendientes antiguos | **NO IMPLEMENTADA** | Requiere simulación, respaldo y autorización expresa |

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

## 10. Evidencia en PostgreSQL real (lo que antes eran suposiciones)

Clúster **aislado** creado con `initdb` en `C:\t\pg-sales-repair-20261208`
(puerto 55500, usuario `ci`, autenticación local `trust`, sin relación con
producción). Base `fullpos_ecf_ephemeral_test` con las migraciones del repo.

Cuatro pruebas nuevas en `sales-ecf-atomic-postgres.integration-spec.ts`
demuestran, con consultas reales:

| Garantía | Cómo se comprobó |
| --- | --- |
| Rechazo por stock sin efectos | Tras `INSUFFICIENT_WAREHOUSE_STOCK`: 0 ventas, 0 partidas, 0 movimientos de caja, 0 movimientos de inventario, 0 documentos fiscales, 0 intentos de emisión, 0 auditoría de secuencia; `Product.stock` y `warehouseStock` siguen en 0 (nunca negativos); `ecfSequence.nextNumber` intacto |
| Idempotencia estricta | Reintento con el mismo `clientRequestId` y partidas distintas → `IDEMPOTENCY_PAYLOAD_MISMATCH`; sigue habiendo 1 venta, 1 partida, 1 movimiento de inventario, 1 documento fiscal y 1 consumo de secuencia |
| Dos terminales, última unidad | `Promise.allSettled`: exactamente 1 venta, 1 movimiento, stock 0; la otra recibe `INSUFFICIENT_WAREHOUSE_STOCK` |
| Aislamiento multiempresa | Dos empresas con el MISMO `clientRequestId`: cada conciliación devuelve su propia venta; un intento de A consultado desde B responde `NOT_FOUND` |

La prueba **solo se ejecuta** si la base es efímera
(`isEcfEphemeralTestTarget()`) y `ALANUBE_ENABLE_REAL_CALLS=false`: no puede
apuntar por accidente a una base real ni abrir conexiones al proveedor fiscal.

---

## 11. Auditoría de producción (preparada, no ejecutada)

`apps/api/scripts/audit/lanotabar-readonly.ts`:

- **Solo lectura**: no contiene `create`, `update`, `delete`, `upsert` ni
  `$executeRaw`.
- Filtra por empresa (`slug`), importe, ventana de días y, opcionalmente,
  `clientRequestId` y nombre de producto.
- Responde: ¿hay venta por RD$2,033? ¿partidas? ¿movimiento de caja?
  ¿documento fiscal? ¿movimiento de inventario del producto? ¿existe el
  `clientRequestId`?
- Alcance: cuenta movimientos de caja cuyo `operationId` no corresponde a
  ninguna venta de la misma empresa (la firma de un intento que llegó a caja
  pero no se convirtió en venta).
- Está acotado (`take 200`, barrido 5.000) e informa si truncó.
- **Validado** ejecutándolo contra el esquema real de la base efímera.

Limitación que debe quedar clara: un rechazo antes de escribir **no deja rastro
en PostgreSQL**. Si el informe no encuentra venta ni movimiento, demuestra que el
servidor no registró nada; **no** demuestra que el cajero no haya recibido
efectivo.

---

## 12. Validación offline automatizada (SQLite real)

`apps/fulltech_app/test/features/offline/offline_autosync_e2e_test.dart` (4
pruebas, todas en verde):

1. **Venta offline → reinicio → reconexión → sincronización automática.**
   Se cobra sin red (política 48 h registrada), se comprueba la fila en
   `offline_sales` (`status: pending`) y la acción `sales.create` con su
   `clientRequestId` y `originCashSessionId`; se **cierra la base y se
   reconstruyen los servicios** (arranque en frío); se reconecta y se ejecuta
   `processPending()` (el mismo camino que dispara la app al arrancar, volver a
   primer plano y recuperar conexión). Resultado: un solo POST con la identidad
   original, pendiente retirado, venta offline en `synced` con `serverId` y
   **cero intentos sin resolver** (no hay nada que revisar en el Centro de
   recuperación).
2. **Tres pendientes con un fallo transitorio.** Se encolan tres ventas; al
   sincronizar, una falla por timeout. Queda en `error`, se reintenta con la
   **misma** `clientRequestId` y las tres terminan sincronizadas exactamente una
   vez.
3. **Respuesta perdida.** El servidor recibe la petición pero la respuesta se
   pierde; el reintento reutiliza la misma clave (`['offline-lost',
   'offline-lost']`) y no deja incidencias.
4. **Continuidad comercial.** Con tres ventas pendientes, un carrito distinto se
   cobra sin problema (4 pendientes, ninguna incidencia): una operación
   individual no bloquea ventas nuevas.

Límite: esto prueba el **cliente** (persistencia, reinicio, reenvío con identidad
estable, limpieza del pendiente). La confirmación en PostgreSQL de venta, caja,
inventario y Kardex se prueba en la API (sección 11) y está pendiente la prueba
conjunta por HTTP contra el backend arrancado, que no se ejecutó en esta sesión.

---

## 13. Veredicto

**NO APTO PARA PRODUCCIÓN todavía.**

Corregido y probado: el rechazo por existencias ya no genera incidencia, la
idempotencia y la atomicidad están demostradas en PostgreSQL real, el
aislamiento multiempresa se probó con dos empresas y el mismo identificador, y
el recorrido offline (persistencia, reinicio, reconexión, sincronización
automática y no duplicación) está cubierto con SQLite real.

Falta para producción, según los criterios de aceptación de la misión:

1. Ejecutar el script de auditoría contra producción (o una copia) y confirmar
   el estado real del intento de RD$2,033 y su alcance.
2. Validación fiscal en sandbox real (aquí solo simulación con proveedor
   deshabilitado).
3. Prueba conjunta por HTTP: app ↔ API arrancada ↔ PostgreSQL (la API está
   probada a nivel de servicio y la app a nivel de SQLite; falta el extremo a
   extremo con red real).
4. Validación en Android e iOS en dispositivo; la prueba de navegador (Chrome)
   no completó en este entorno (`flutter test --platform chrome` se quedó en
   «loading» y se canceló).
5. Ejecutar las tres pruebas offline omitidas (copia SQLite UAT, mayoreo HTTP,
   process worker) en su entorno.
6. Decisión expresa sobre la política de ventas offline rechazadas
   (`docs/audits/OFFLINE_SAFE_48H_AUDIT_20261208.md`, alternativa A recomendada).

**Apto para revisión, CI y despliegue controlado tras los puntos anteriores.**
