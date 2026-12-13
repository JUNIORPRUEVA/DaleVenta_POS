# Auditoría profunda de facturación — 12/12/2026

## Resultado y alcance

**NO-GO de publicación del candidato completo.** Se confirmaron 14 hallazgos
adicionales: 2 críticos, 4 altos y 8 medios. La revisión no invalida las pruebas
anteriores: amplía escenarios que no estaban cubiertos. No acredita ausencia de
otros defectos ni el funcionamiento de proveedor/DGII o impresoras físicas.

Auditoría de sólo lectura del producto en `C:/t/fp-ecf-discounts-20261212`.
No se aplicaron correcciones, cambios de permisos, migraciones reales, commits,
despliegues o emisiones. Las reproducciones usan fixtures ficticias, HTTP
simulado y PostgreSQL temporal del trabajo local anterior.

## Hallazgos prioritarios

### F01 — Crítico: una cotización puede convertirse dos veces simultáneamente

**HECHO reproducido en PostgreSQL.** Dos primeras peticiones concurrentes para
una cotización, con tickets e identidades distintos: ambas terminan exitosamente,
se guardan dos ventas y dos movimientos de inventario; stock10→8. No se afirma
que se hayan generado dos movimientos de caja: en esa ruta sintética el contador
de `cashMovement` permaneció cero. No hubo emisión externa.

`apps/api/src/sales/sales.service.ts:1601` consulta la conversión anterior antes
de la transacción de `:2091`. `apps/api/prisma/schema.prisma:4180` sólo tiene
índice, sin exclusividad por empresa/cotización. Las restricciones por ticket o
petición no protegen peticiones distintas de la misma cotización.

**RECOMENDACIÓN:** serializar la conversión por cotización en la transacción y
verificar de nuevo su estado después del bloqueo. Definir la exclusividad para
ventas válidas/canceladas antes de considerar una restricción adicional.

### F02 — Crítico: actualizar cliente puede asociar empresas distintas

**HECHO reproducido en PostgreSQL.** ADMIN sintético de empresa A actualiza sólo
`customerId` en su cotización con un cliente existente de B. La cotización sigue
perteneciendo a A y queda vinculada al cliente de B. No se observó lectura ni
exposición de datos de ese cliente. La conversión posterior sí valida el cliente
y rechaza la asociación, pero la cotización ya quedó incorrectamente enlazada.

Fuente: `apps/api/src/cotizaciones/cotizaciones.service.ts:1146` acepta el ID
directamente y `:1167` lo guarda. La validación de creación no cubre esta ruta
de actualización sin partidas. La actividad del cliente sigue tenant-scoped.

**RECOMENDACIÓN:** validar existencia y pertenencia del nuevo cliente antes de
persistir, también en actualizaciones parciales; no revelar si un ID ajeno existe.

### F03 — Alto: descuento general cambia cabecera y deja partidas anteriores

**HECHO reproducido en PostgreSQL.** Cambiar sólo descuento general10→20:

| Modo | Total actualizado de cabecera | Total conservado en partida |
| --- | ---: | ---: |
| Sin impuestos, unitario100 |80.00|90.00|
| ITBIS adicional, unitario100 |94.40|106.20|
| ITBIS incluido, unitario118 |98.00|108.00|

En adicional, la cabecera queda base80/impuesto14.40 y la partida conserva
base90/impuesto16.20. Convertir a venta normal confirma esa inconsistencia.
E31 detecta `ECF_SALE_TOTALS_MISMATCH` y revierte, sin guardar venta ni documento.
El subtotal sin impuestos también reutiliza un total ya descontado como bruto.

Fuente: `cotizaciones.service.ts:1102` recalcula cabecera; `:1192` sólo sustituye
partidas cuando llega `items`; `:1119` reutiliza `current.items.lineTotal`.
`sales.service.ts:1771` importa partidas y `:1876` cabecera por separado.

**RECOMENDACIÓN:** persistir conjuntamente todos los snapshots fiscales/costos/
utilidad afectados por el cambio y conciliar también conversiones normales.

### F04 — Alto: redondeo fraccionario difiere entre app y servidor

**HECHO reproducido:** 1884 comparaciones sintéticas deterministas, 200 con
diferencias en algún campo; no representan un porcentaje de incidencias reales.

- Precio19.99 ×cantidad0.50, sin impuesto/descuento: API10.00, app9.99.
- Precio19.99 ×cantidad2.50: API49.98, app49.97.
- Precio0.03 ×cantidad0.50 y descuento0.01: API0.01, app0.00.

La app multiplica `double` y vuelve a calcular bruto menos descuento; la API usa
Decimal y redondea el bruto antes de descontar. Repartir centavos de impuestos
no corrige estas diferencias anteriores al impuesto. El control de total del
servidor puede rechazar el cobro; no se demostró sobrecobro por esta vía.

Fuentes: `product_tax_preview_calculator.dart:105,364,372,444` bajo
`apps/fulltech_app/lib/core/tax/`; `tax-calculation.service.ts:87` bajo
`apps/api/src/tax/`.

**RECOMENDACIÓN:** una política decimal exacta para importe por cantidad,
redondeo y orden del descuento, compartida por edición, preview y persistencia.
No ampliar la tolerancia para ocultar diferencias.

### F05 — Alto: tasa explícita cero se convierte en tasa heredada

**HECHO reproducido.** Producto100, tasa0, TAXABLE/TAX_ADDED, empresa18%:
Facturación calcula impuesto18; con cero explícito el calculador devuelve0.
El DTO además omite tasa0. El fallback PDF puede presentar partida118/impuesto18
frente a total registrado100. No se ejecutó un cobro efectivo con esa diferencia.

Fuentes: `cotizaciones_screen.dart:281,2543,2788`,
`cotizacion_models.dart:224`, `utils/cotizacion_pdf_service.dart:124` bajo
`apps/fulltech_app/lib/modules/cotizaciones/`.

**RECOMENDACIÓN:** distinguir tasa ausente y cero, preservando compatibilidad
de mapas/SQLite y snapshots históricos; no reinterpretar todos los ceros antiguos.

### F06 — Alto: el diálogo de pago puede conservar un total anterior

**HECHO reproducido con widget real.** Abrir pago con118 y cambiar el proveedor
fiscal18%→16% deja diálogo118 y carrito116. No se comprobó un cobro aceptado
con esa diferencia: el hallazgo confirmado es previo a confirmar el pago.

Fuente: `cotizaciones_screen.dart:8066` captura total; `:749` aplica cambios
fiscales con el diálogo abierto; `:8088` valida identidad pero el payload de
`:8421` usa el total actual.

**RECOMENDACIÓN:** congelar la versión financiera del ticket durante pago o
invalidar la confirmación y exigir revisar el nuevo total antes de enviar.

## Otros hallazgos confirmados

| ID / gravedad | Evidencia y efecto | Fuente principal |
| --- | --- | --- |
| F07 / Media | Dos partidas qty0.1, costo1.15: cabecera costo0.23/utilidad1.77; partidas costo0.12/utilidad0.89 cada una. Las sumas no coinciden y cada utilidad tampoco equivale a1−0.12. Convertir la cotización cambia costo a0.24/utilidad1.76. | `sales.service.ts:1777,1951,3847`; `schema.prisma:4339` |
| F08 / Media | Mismo precio100+ITBIS18, costo50: utilidad cotización68, utilidad venta convertida50. Diferencia observada; debe definirse una semántica consistente de utilidad neta antes de corregir. | `cotizaciones.service.ts:859,1101`; cálculo de utilidad de venta |
| F09 / Media | Actualizar sólo lista de precios devuelve éxito, pero mantiene lista anterior y total160 aunque la lista nueva válida implicaría120. Cambiar sólo cliente también conserva el precio anterior; la política de repricing por cliente debe definirse. | `cotizaciones.service.ts:996,1162` |
| F10 / Media | Widget restaurado: unitario100, snapshot total118, ITBIS18. Panel muestra subtotal118 + ITBIS18 y total118. Desglose incorrecto; no se demostró cobro136. | `cotizaciones_screen.dart:2681,10167` |
| F11 / Media | Cajero sin grants persistentes necesita PIN para lista manual y descuento. El segundo scope reemplaza el primero: backend rechaza lista con sólo applyDiscounts y descuento con sólo selectManualPriceList. No se amplían permisos; el flujo se bloquea. | `core/auth/admin_authorization_session.dart:101`; `price-lists.service.ts:484,574` |
| F12 / Media | Replay de venta existente con PIN vencido recibe403 antes de consultar la operación original. El servicio directo sí devuelve la venta. No demuestra duplicidad ni borrado de incidencias en app nativa: reserva local, GET de recuperación y ausencia de retry POST la protegen. | `auth/roles.guard.ts:53`; `sales.controller.ts:155`; `sales.service.ts:1622` |
| F13 / Media | Convertir secuencialmente una cotización ya facturada con nuevo clientRequestId devuelve la venta anterior con otro ID. El cliente rechaza esa confirmación y la búsqueda por ID nuevo no encuentra el original: falsa incidencia, sin segunda venta en esa ejecución secuencial. | `sales.service.ts:1600`; `ventas_repository.dart:1633` |
| F14 / Media | Replay permite cambiar descuento general0→20 manteniendo partidas/expectedTotal100. No modifica ni duplica la venta, pero acepta contenido diferente bajo la misma identidad. | `sales.service.ts:287` |

Las rutas Flutter abreviadas corresponden a
`apps/fulltech_app/lib/modules/cotizaciones/`, salvo indicación distinta; las de
servicio API a `apps/api/src/<módulo>/`.

## Verificación y evidencias

- ROOT: `node .uat/deep-tax-vectors.cjs` genera1884 casos con el calculador
  compilado real. `flutter test --no-pub --dart-define=API_BASE_URL=http://127.0.0.1:49999 .uat/deep_tax_audit_test.dart --concurrency=1`
  reproduce el desacuerdo y falla su expectativa de igualdad. Evidencia:
  `.uat/deep-tax-vectors.json`, `.uat/deep-tax-differences.json`,
  `.uat/deep-tax-audit.log`. Ese fallo es evidencia de auditoría, no prueba pasada.
- PostgreSQL aislado en `C:/t/fp-ecf-regression-20261212`:
  `python .uat/run_discount_regression.py`, 109 pruebas (100 base y 9 de
  observación) PASS. Las nueve describen defectos existentes: PASS confirma su
  reproducción, no su corrección. Evidencia copiada a ROOT:
  `.uat/DEEP_QUOTATION_AUDIT_20261212.md`, `.uat/deep-quote-observations.jsonl`.
- Flutter aislado en `C:/t/fp-ecf-auth-pricing-20261212`: pruebas ignoradas
  `.uat/deep_discount_audit_test.dart` y `.uat/deep_snapshot_widget_test.dart`.
  Fallos controlados reproducen tasa cero, subtotal y diálogo obsoleto. Logs:
  `apps/fulltech_app/.uat/deep-audit-results.log`, `deep-widget-results.log`.
  Dos pruebas backend de PIN verifican los rechazos en
  `apps/api/.uat/dual-pin-audit-results.log`.
- Replay sin base de datos/red: `node C:/t/fp-ecf-pin-20261212/.uat/replay_authorization_audit.cjs`.
  Usa clases compiladas de ROOT y dobles de almacenamiento; confirma F12–F14.
- El constructor real de datos PDF fue inspeccionado mediante sus valores, sin
  afirmar inspección visual de un PDF renderizado. Los proveedores fiscales,
  comunicaciones reales e impresión física quedan fuera de esta auditoría.

## Orden recomendado de corrección

1. F01 y F02: exclusividad de conversión y pertenencia del cliente a la empresa.
2. F03: actualización atómica de snapshots y conciliación de conversiones.
3. F04–F06: precisión decimal, tasa cero y versión estable del importe a cobrar.
4. F07–F11: costos/utilidad, listas, desglose y autorizaciones combinadas.
5. F12–F14: identidad completa del replay y referencias de recuperación.

Cada grupo necesita regresiones que pasen después de corregir, preservando
históricos e intentos inciertos. No autoriza reparar datos existentes ni emitir
comprobantes reales. La revisión solicitada termina con diagnóstico y prioridades;
no se han aplicado estas correcciones nuevas.
