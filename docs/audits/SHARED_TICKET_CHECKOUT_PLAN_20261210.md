# Cobro único de tickets compartidos — fase local autorizada

## Auditoría final antes de PR — nuevo encargo del propietario

El dueño pidió una verificación adicional y detenerse antes del PR. Base local
`8c4a546cf`, árbol inicialmente limpio. Se conservan publicación y producción
sin cambios. La revisión debe cerrar también la ejecución Flutter completa
después de actualizar las dos comprobaciones estructurales antiguas.

Se reprodujo en PostgreSQL propio que un replay directo con otro RNC del comprador
devolvía la venta original sin advertir la divergencia. La inspección identificó
además que la devolución por cotización omitía ese comparador. No duplicaba la
venta, pero podía dar una confirmación engañosa.
Se añaden pruebas de RNC, nombre fiscal y PRODUCT/SERVICE distintos. Plan
mínimo: ampliar el comparador existente solo para campos aportados, reutilizarlo
en la devolución de una venta ya originada desde cotización y mantener el
replay coincidente/antiguo sin campos nuevos. No cambiar históricos ni importar
otro modelo, guardar otra venta, consumir más secuencias o ejecutar migraciones.

### Resultado adicional y evidencia final del 10/12/2026

Se amplió el comparador de reintentos, sin cambiar ventas existentes. Cuando se
aporta otro RNC/nombre fiscal o clasificación manual, devuelve conflicto en vez
de confirmar silenciosamente el documento original. La ruta por cotización
reutiliza el mismo control. La prueba por cotización usa otro `clientRequestId`
para alcanzar esa ruta, además de probar la ruta directa por identidad.

Se conserva el replay antiguo sin los campos nuevos. Si se seleccionó un
cliente, se conserva su snapshot histórico, que tiene prioridad sobre los campos
fiscales libres: cambiar después la ficha no modifica ni bloquea la recuperación
idéntica de su factura. No se reserva otro número ni se crea otra venta.

| Comprobación repetida sobre el árbol revisado | Resultado real |
| --- | --- |
| `npm run api:build` | PASS |
| `npm --workspace apps/api test` | 3290 PASS; 652 omitidas por la selección/condiciones de esas suites |
| `python .uat/local_pg_validation.py` | 41 PASS en las dos suites PostgreSQL y 46 PASS en las tres suites HTTP fiscales |
| `python .uat/ticket_checkout_probe.py` | API HTTP real local: 201/409 concurrentes, una venta, un descuento de stock, cierre atómico, replay original y rechazo 400 al cliente obsoleto |
| `flutter test --no-pub --concurrency=1` | 3203 PASS, 12 omitidas, cero fallos; 11 min 57 s |
| `flutter analyze --no-pub` | PASS, sin incidencias; 60.5 s |
| `python .uat/local_pg_validation.py --schema-only` | Prisma validate PASS con el entorno del contenedor propio |
| `node scripts/release/sync_api_docker_lock.mjs --check` | PASS, 756 paquetes |

Las 41 pruebas PostgreSQL se ejecutaron explícitamente con su habilitación local;
no se presentan las 652 omisiones generales como pruebas ejecutadas. Los casos
incluyen RD$23,000/RD$23,300 E31, PRODUCT/SERVICE, reversión completa ante rechazo,
reintento, cobro único entre usuarios/equipos y separación por empresa. Las
pruebas Flutter de respuestas fallidas usan HTTP simulado y SQLite real; las de
PostgreSQL y el probe usan la base y API locales reales. Ninguna prueba de esta
revisión acredita aceptación externa de DGII.

Incidencias del ensayo conservadas: el primer `prisma validate` aislado no tenía
`DATABASE_URL`; se repitió correctamente con el entorno privado del contenedor
propio. Un fixture inicial de cotización carecía de partidas; se corrigió el
fixture, sin relajar validaciones productivas. La ejecución Flutter completa ya
revalida en verde los dos controles estructurales corregidos previamente.

Logs locales: `C:/t/fp-prepr-api-build.log`, `C:/t/fp-prepr-full-api.log`,
`C:/t/fp-prepr-full-flutter.log`, `C:/t/fp-prepr-analyze.log`, `.uat/local-pg-atomic.log`,
`.uat/local-fiscal-http.log` y `.uat/ticket-checkout-result.json`. Los lanzadores
de `.uat` son locales ignorados y verifican la etiqueta del PostgreSQL propio;
no son una herramienta autorizada para producción ni contienen credenciales
publicadas en Git.

Se mantiene la detención antes del PR: sin push, actualización del PR, merge,
deploy, migración productiva ni manipulación de pendientes o facturas reales.
La publicación futura sigue necesitando CI sobre el nuevo candidato, revisión
de la migración aditiva y coordinación de clientes actualizados. No se convierte
una venta Normal histórica a fiscal ni se repite un cobro todavía incierto.

Estado de esta fase: **GO de validación local**; **NO-GO de publicación o deploy**
hasta completar los controles del candidato y la aprobación correspondiente.

## Evidencia y autorización

La prueba `python .uat/ticket_checkout_probe.py` usó API/Nest y PostgreSQL propios,
empresa ficticia, dos dispositivos y emisión externa desactivada. Para el mismo
ticket produjo HTTP 201/201 y dos ventas distintas. El identificador actual de
reintentos incluye el dispositivo: no identifica un cobro global del ticket.

El propietario autorizó implementar/probar localmente el bloqueo, el contrato
de ventas y una migración aditiva si fuera necesaria. Confirmó exigir actualizar
apps antiguas antes de nuevos cobros POS sin identidad de ticket. No autorizó
migraciones compartidas/productivas ni deploy, datos reales o emisión real.

## Diseño mínimo y criterios de aceptación

1. `posTicketId` identifica el carrito compartido dentro de una empresa. Flutter
   lo envía tanto al cobrar como al sincronizar una venta offline. Se conservan
   `clientRequestId`, revisiones y datos de intentos ya guardados.
2. Campo nullable en Sale e índice único `(companyId, posTicketId)`. No hay
   backfill ni cambios de importes, saldos, numeración, licencias o documentos.
   Los históricos mantienen NULL. Los reintentos ya confirmados se resuelven
   por su clave original antes de exigir el contrato nuevo.
3. Nuevos cobros de FullPOS identificados por clave `pos_` o metadatos oficiales
   de cliente requieren el ticket. Rechazo claro de actualización antes de
   escrituras cuando falta; integraciones no POS conservan su contrato.
4. El cierre del ticket se guarda junto con venta, caja, inventario y preparación
   fiscal. El mismo candado por empresa serializa la sincronización del estado
   de tickets. Si falla la preparación, se revierten venta y cierre.
5. Un segundo dispositivo recibe un rechazo explícito sin otra venta, consumo
   fiscal ni stock. Un reintento del mismo cobro devuelve su venta original.
   Una copia antigua no puede reabrir un ticket liquidado: se consulta la venta
   de esa empresa, sin confiar en marcas enviadas por el cliente.
6. Probar concurrencia, empresas distintas con igual ID de ticket, rollback,
   factura ordinaria/electrónica, reintento tras commit, datos/colas anteriores
   y rechazo de cliente obsoleto. Conservar auditoría local de rechazos.

## Compatibilidad y límites históricos

No se puede deducir de forma segura qué ticket corresponde a una venta histórica
que nunca envió esa identidad. No se inventan enlaces por similitud de importes
o productos. Los pendientes históricos conservan su revisión; el caso LANOTABAR
RD$2033 sigue aplazado. Antes de activar en producción será necesario coordinar
la actualización de clientes y la migración manual, con aprobación separada.

## Verificación técnica

Prisma instalado: 5.22.0; se reutiliza el patrón compuesto `@@unique` ya presente
en Sale. Context7 no está disponible en esta sesión. La URL general de Prisma
redirigió a v7: no se adoptan APIs de esa versión ni se actualizan dependencias.
Se validará/generará con el CLI 5.22 instalado. PostgreSQL 16 permite múltiples
NULL en un índice único compuesto con su semántica predeterminada:
https://www.postgresql.org/docs/16/indexes-unique.html.

## Resultado del checkpoint local — 2026-12-10

### Revisión adicional solicitada: factura manual y recuperación

El propietario pidió revisar especialmente el cobro fiscal de RD$23,000; la
captura del incidente anterior muestra RD$23,300. Se probarán ambos importes,
con ITBIS incluido y clasificación PRODUCT/SERVICE, sin emisión real. Criterios:
E31 no se convierte a NORMAL; preparación inválida no deja venta, inventario ni
numeración consumida; corregir los datos permite reintentar el mismo ticket;
rechazo confirmado no deja pendiente innecesario; timeout conserva evidencia
sin impedir otros tickets. La prueba de diálogo pendiente se revisará sin
debilitar sus verificaciones. No se opera el cobro histórico real ni producción.

Reproducción adicional: con ITBIS incluido, las bases 19,745.76 y 19,491.53
fallan en `/itemDetails/0/unitPriceItem`, `multipleOf`. Ajv 8.20.0 compara el
cociente binario con tolerancia 1e-8, pero estos valores válidos divididos por
0.0001 generan un residuo binario mayor. El módulo decimal ya instalado confirma
que ambos son múltiplos exactos. Cambio mínimo previsto: validar esa misma regla
con Prisma.Decimal, preservando esquemas, límites, tipos y payload sin redondear
ni aceptar fracciones fuera del contrato. Probar válidos/ inválidos E31/E32/E34.
Referencia consultada: https://ajv.js.org/options.html#multipleofprecision y
https://ajv.js.org/guide/user-keywords.html. Sin actualización de dependencias.

También se reprodujo contador `conflictCount=1` después de retirar atómicamente
un rechazo confirmado: faltaba recalcular las estadísticas del ámbito. Actualizar
ese estado compartido después del cierre duradero, tanto rechazo como éxito;
no forzar recargas visuales ni borrar intentos inciertos.

HECHO: implementación local del contrato y del índice único, sin cambios en
producción. La migración se aplicó únicamente al contenedor propio
`fullpos-final-review-pg-20261210`, PostgreSQL 16 en loopback, con comprobación
de su etiqueta de propiedad; los históricos conservan NULL y no hubo backfill.

Validaciones ejecutadas sobre esta fase:

| Comando | Resultado real |
| --- | --- |
| `npm run api:build` | PASS, Prisma generado y TypeScript compilado |
| `npm --workspace apps/api test` | 3287 PASS, 647 omitidas; PostgreSQL se ejecutó aparte |
| `python .uat/local_pg_validation.py` | migraciones locales PASS; 35 pruebas PostgreSQL PASS; 46 pruebas HTTP fiscales PASS |
| `python .uat/ticket_checkout_probe.py` | HTTP real: cliente sin identidad 400; dos cobros simultáneos 409/201; reintento devuelve venta original; un descuento de stock; ticket cerrado |
| `python .uat/local_pg_validation.py --autosync` | 2 PASS, Flutter/SQLite → HTTP/Nest → PostgreSQL locales |
| `python .uat/local_pg_validation.py --windows` | compilación nativa debug y 2 PASS; almacenamiento y API aislados |
| `flutter analyze --no-pub` | PASS, sin incidencias, repetido después del último ajuste de prueba |
| cinco archivos Flutter de durabilidad/clasificación/fusión/selector/mayoreo | 82 PASS antes de añadir la última regresión de diálogo |
| `flutter test --no-pub test/modules/cotizaciones/billing_ecf_selector_visible_test.dart --plain-name "remote paid ticket"` | FAIL: `Expected: not null / Actual: null` en preparación de identidad; además teardown SQLite con archivo ocupado |
| `git diff --check` | PASS |

La prueba de pantalla fallida NO demuestra un segundo cobro: no alcanza el
diálogo porque su doble de repositorio no recibe todavía el ticket activo.
Tampoco demuestra que el bloqueo visual funcione. Se hicieron tres ajustes de
preparación (ciclo de vida y SQLite aislado) sin cerrar el fallo; se detiene ese
bucle según AGENTS.md §13. No se omite, elimina ni debilita la prueba para
presentar un resultado verde. Falta corregir la preparación y su cierre de
SQLite en una siguiente revisión y repetir la suite Flutter completa/build web
sobre el candidato final antes de publicar esta fase.

La preparación del ensayo de dos usuarios PostgreSQL también fue corregida:
cada operador necesita su propio turno válido. Su resultado final sí es PASS.
Las pruebas E31/E32 usan preparación fiscal local, sin enviar a DGII/proveedor.
La inyección de fallo al cerrar el ticket es simulada dentro de una transacción
PostgreSQL real. No confundirla con una verificación fiscal externa.

Evidencia privada local: `.uat/ticket-checkout-result.json`,
`.uat/local-pg-atomic.log`, `.uat/local-fiscal-http.log`,
`.uat/local-autosync-http.log`, `.uat/local-windows-evidence.log` y
`C:/t/fp-shared-widget.log`. Capturas nativas en
`C:/Users/pc/AppData/Local/Temp/fullpos-sales-evidence-20261210-qwm2n4jv/`;
se inspeccionó `03-centro-recuperacion.png`: un pendiente contado una vez.
La comprobación «tras reinicio» de esta suite significa reabrir SQLite, no
reiniciar Windows ni el proceso completo.

## Archivos de esta fase conservados en el worktree escritor

- `apps/api/prisma/schema.prisma`
- `apps/api/src/ecf/alanube/alanube-schema-validator.ts`
- `apps/api/src/ecf/alanube/alanube-contract-validation.spec.ts`
- `apps/api/prisma/migrations/20261210150000_shared_ticket_checkout_identity/migration.sql`
- `apps/api/src/sales/dto/create-sale.dto.ts`
- `apps/api/src/sales/pos-ticket-checkout.ts`
- `apps/api/src/sales/pos-ticket-checkout.spec.ts`
- `apps/api/src/sales/open-sales-ticket-lock.ts`
- `apps/api/src/sales/open-sales-tickets.service.ts`
- `apps/api/src/sales/open-sales-tickets.service.spec.ts`
- `apps/api/src/sales/sales.service.ts`
- `apps/api/src/sales/sales-ecf-atomic-postgres.integration-spec.ts`
- `apps/fulltech_app/lib/core/offline/sync_queue_service.dart`
- `apps/fulltech_app/lib/modules/ventas/data/ventas_repository.dart`
- `apps/fulltech_app/lib/modules/ventas/domain/sale_outcome.dart`
- `apps/fulltech_app/lib/modules/cotizaciones/cotizaciones_screen.dart`
- `apps/fulltech_app/lib/modules/cotizaciones/data/billing_ticket_sync.dart`
- `apps/fulltech_app/test/modules/ventas/sale_attempt_durability_test.dart`
- `apps/fulltech_app/test/modules/ventas/sale_outcome_classification_test.dart`
- `apps/fulltech_app/test/modules/cotizaciones/billing_ticket_merge_test.dart`
- `apps/fulltech_app/test/modules/cotizaciones/billing_ticket_removal_test.dart`
- `apps/fulltech_app/test/modules/cotizaciones/billing_ecf_selector_visible_test.dart`
- `apps/fulltech_app/test/core/offline/offline_autosync_http_acceptance_test.dart`
- `apps/fulltech_app/integration_test/sales_outcome_windows_evidence_test.dart`
- `docs/EXECUTION_STATE.md`
- `docs/ARCHITECTURE.md`
- `docs/PRODUCT_SPEC.md`
- este informe.

No se trasladó esta fase sin terminar al candidato limpio ni se hizo push,
merge, deploy, release, reinicio ni modificación productiva. PR #71 permanece
en borrador: sus controles anteriores (commit `f0a63bf`, run `48557417832`)
terminaron correctamente, pero NO validan estos cambios locales posteriores.

Estado: **NO-GO para publicar esta fase, merge y producción**, pendiente de la
verificación de pantalla indicada y de la regresión final del candidato.

## Revisión fiscal y recuperación posterior al checkpoint

La repetición más específica NO se limitó a las pruebas anteriores:

1. Se reprodujo `ECF_EMISSION_CONTRACT_BLOCKED` para una partida manual de
   RD$23,000/RD$23,300 con ITBIS incluido. La base válida se rechazaba al
   comprobar el múltiplo decimal del precio unitario mediante división binaria.
   La comprobación usa ahora `Prisma.Decimal.mod` con el divisor original del
   esquema. No se modifica, redondea ni relaja el contrato fiscal, ni se añaden
   dependencias. Se prueban decimales válidos y fracciones inválidas E31/E32/E34.
2. Se reprodujo `conflictCount=1` después de un rechazo resuelto, usando un
   resolver de ámbito real en la prueba de cola. Se recalculan las estadísticas
   compartidas tras retirar duraderamente el intento rechazado o confirmado.
3. El bloqueo de contrato local de `POST /sales` devuelve un código tipado y
   explicación segura dentro de la transacción que se revierte. El cambio
   concurrente de habilitación también conserva `ECF_SALE_NOT_READY` tipado.
   El clasificador libera estos rechazos confirmados; timeouts/5xx, códigos
   contradictorios y fallos de despacho tras commit siguen inciertos.
4. Las nuevas pruebas PostgreSQL conservan ticket, venta, caja, stock y
   numeración intactos al fallar. Tras corregir el dato, el mismo ticket produce
   exactamente una venta E31 por su importe original; se prueban PRODUCT y
   SERVICE, transferencia, ITBIS incluido y replay. El borrador fiscal se mapea
   hasta el contrato del proveedor, sin ninguna llamada ni emisión externa.
5. Se añadieron pruebas Flutter de rechazo/corrección/reintento de RD$23,300
   para clasificación, habilitación, contrato, vencimiento, stock, caja y permisos.
   La respuesta de servidor se simula en estas pruebas; SQLite sí es real.
   No se confunden con la suite PostgreSQL real ni con aceptación de DGII.

Resultados adicionales verificados: API build PASS, backend 3290 PASS / 649
omitidas; contratos decimales 26 PASS; PostgreSQL 37 PASS; HTTP fiscal 46 PASS.
La suite Flutter completa y el cierre final de la prueba de diálogo están en
curso. Sus dificultades previas se conservaron como evidencia: identidad del
fixture, footer no renderizado por el shell del ensayo, handles SQLite y
peticiones del manual de IA no aisladas; no se alteró código productivo para
eliminar las aserciones del ensayo.

Este informe no acredita el cobro histórico real de FULLTECH, no convierte una
venta Normal existente a E31 y no autoriza repetir un cobro con resultado aún
incierto. Tampoco se operó el pendiente LANOTABAR RD$2033, aplazado por el dueño.

### Cierre de la revisión local

- La nueva prueba de diálogo PASS: una respuesta remota en vuelo no cambia la
  cuenta durante el pago; al cancelar se adopta el cierre confirmado y ese
  carrito ya no vuelve a abrir el diálogo. El fixture usa identidad remota
  conocida, SQLite temporal y manual IA vacío; mantiene todas sus aserciones.
- Flutter general: **3201 PASS / 12 omitidas / 2 FAIL**. Los dos fallos eran
  comprobaciones estructurales que buscaban literalmente la llamada sin
  parámetro anterior. Se actualizaron para exigir el ID capturado al cobrar,
  manteniendo la verificación de retirar solo después de persistir la venta.
  La repetición de los siete archivos afectados/adyacentes pasó **122 pruebas**,
  incluidas las dos corregidas y recuperación a 320/390/1280 px. No se presenta
  la primera ejecución completa como verde. Evidencia:
  `C:/t/fp-fiscal-full-flutter.log` y `C:/t/fp-fiscal-final-scoped.log`.
- `flutter analyze --no-pub`: PASS sin incidencias en el árbol final.
- PostgreSQL con el mismo par de suites que CI: **38 PASS**, incluyendo
  habilitación y rangos independientes por empresa. La primera ampliación
  se detuvo por faltar `ECF_EMISSION_ENABLED=false` en su entorno y agotó 5 s
  en un fixture de dos empresas. Se corrigió únicamente el entorno del
  lanzador local y se repitió sin aumentar timeout ni alterar aserciones.
- HTTP fiscal: **46 PASS**. Probe HTTP concurrente repetido: 201/409, una venta,
  un descuento de stock, cierre, replay y rechazo 400 a cliente sin identidad.
- Windows nativo recompilado: **2 PASS**; error de existencias y Centro de
  recuperación con un solo pendiente conservado al reabrir SQLite. Capturas en
  `C:/Users/pc/AppData/Local/Temp/fullpos-sales-evidence-20261210-v4u2fohm/`:
  se inspeccionaron 02 y 03. El mensaje de rechazo usa un harness nativo;
  el Centro renderiza el widget real. No es un cobro real de FULLTECH.
- `python .uat/local_pg_validation.py --autosync`: **2 PASS**, repetido al final
  con Flutter/SQLite, HTTP/Nest y PostgreSQL propios.
- `flutter build web --release --dart-define=FULLPOS_UAT_PROFILE=true
  --dart-define=APP_ENV=local --dart-define=API_BASE_URL=http://127.0.0.1:46554`:
  PASS. Compilación de validación local, no es la PWA publicada.
- Los PNG y registros de plugins regenerados se restauraron solo en estos
  archivos incidentales propios; no se incorporan como cambios de diseño o
  dependencias. `git diff --check` se revisa antes del cierre.

Los controles remotos de PR #71 siguen correspondiendo al candidato anterior.
La verificación local permite preparar su integración; **no habilita deploy
inmediato**. Falta incorporar/publicar este checkpoint, repetir CI sobre su HEAD
y coordinar migración aditiva y clientes actualizados con autorización de
producción. No se ejecutan aquí esas acciones.
