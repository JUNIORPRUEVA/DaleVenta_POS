# Apertura de caja y recuperación en grupo — 2026-12-12

## Resultado y alcance

Candidato implementado y probado LOCALMENTE en `C:/t/fp-fiscal-wire-20261212`,
rama `agent/fiscal-wire-20261212`, base `7a54a4f01`.
Autorización: implementar la conciliación de aperturas y facilitar la recuperación
de muchos cobros. El usuario confirma que los aproximadamente90 de Sarah y Café
sí son ventas existentes en el historial. Esa declaración orienta la solución;
no constituye una inspección de sus datos reales ni autoriza declarar cobros
por descarte. No se consultó ni modificó producción en esta fase.

## Hechos y comportamiento implementado

1. El intento durable `cash.open` se conserva cuando falta su confirmación.
   Antes faltaba una vía de conciliación por su identidad original. Se añadió
   GET `/cash/opening-attempts/:id?openingAmount=...`, autenticado y limitado a
   empresa Y usuario original, también para ADMIN. Valida UUID e importe.
2. Una apertura original confirmada OPEN se recupera sin otro POST; una CLOSED
   se archiva con evidencia durable y permite continuar. Si ya hay un turno
   vigente desde otro dispositivo, se adopta su identidad real sin crear un
   intento adicional. Varias aperturas activas requieren revisión; lecturas
   contradictorias, importes distintos o respuestas ajenas no liberan el bloqueo.
   La vigencia de24 horas y la protección del cierre pendiente se conservan.
3. NOT_FOUND no equivale a operación rechazada. La acción explícita de abrir
   puede reenviar únicamente UUID, importe y recibo offline ORIGINALES.
   Las pasadas automáticas solo leen. Un permiso inválido no se sustituye ni
   debilita. No se borra la cola ni se cambian operaciones dependientes.
4. El archivo local usa compare-and-update para no pisar evidencia más nueva.
   Se conserva el historial original y su comprobación. Cachés de aperturas
   recuperadas no borran una barrera de cierre pendiente.
   Inicio/estado/reconexión/apertura disparan la consulta; una sola comprobación
   comparte el vuelo. Se rotan hasta20 candidatos con presupuesto entre
   peticiones de8 segundos, espera local de30 segundos y respeto de429.
   Cada petición conserva sus timeouts; el presupuesto no cancela una ya enviada.
5. Las incidencias publicadas verifican automáticamente operaciones existentes:
   identidad original, empresa, autor, turno cuando existe e importe.
   Se revalida dentro de la transición serializable y se anexa
   AUTO_REGISTERED_VERIFIED. Solo cambia el caso de revisión, nunca la venta,
   el pago, el inventario ni el movimiento de caja. Resubmisiones son idempotentes.
6. “Verificar y confirmar todos” comprueba una foto de hasta500 incidencias,
   una por una, con progreso y cancelación. Hay una vía para intentos locales y
   otra para casos de la empresa visibles al ADMIN. Únicamente coincidencias
   registradas se confirman; los ambiguos permanecen. Se mantienen las decisiones
   individuales existentes. No se añadió declaración financiera ciega en grupo.
   Las listas locales grandes agrupan fecha/medio de pago; las empresariales se
   presentan como un grupo desplegable. Un resultado parcial indica lo conservado.
7. El motor automático deja de consultar toda la lista cuando falla la conexión,
   la autenticación o aparece429. Retry-After detiene la pasada completa y usa
   la persistencia existente. Las revisiones de aperturas archivadas localmente
   pueden actualizar su caso publicado sin reactivar el aviso.
8. Las claves legacy “sales.attempt:” se normalizan al construir una nueva
   consulta de revisión, sin modificar la identidad financiera persistida.

## Validación ejecutada

Los comandos Flutter se ejecutaron mediante el lanzador Dart del MISMO SDK:
`C:/src/flutter/bin/cache/dart-sdk/bin/dart.exe C:/src/flutter/bin/cache/flutter_tools.snapshot`.
No se cambió Flutter ni se instaló una dependencia nueva.

| Comando real / alcance | Resultado | Evidencia local |
| --- | --- | --- |
| `npm run api:build` | PASS, Prisma generate + tsc | .uat/cash-batch-final2-api-build.log |
| `python .uat/run_cash_batch_unit.py` |3452 PASS;731 omitidas en63 suites condicionadas,297 suites PASS | .uat/cash-batch-unit/backend-all.log |
| `python .uat/run_refund_regression.py` |173 PASS/5 suites PostgreSQL | .uat/refund-postgres/ecf-refund-postgress.log |
| `python .uat/run_wire_http.py` |47 PASS/3 suites HTTP reales con JWT/Nest/PostgreSQL | .uat/wire-http/http-regression.log |
| Lanzador Flutter `analyze --no-pub` | Sin incidencias | .uat/cash-batch-final2-analyze.log |
| Lanzador Flutter `test --no-pub test/modules/cash test/core/offline test/features/offline test/features/account/account_settings_drawer_build_phase_test.dart test/features/account/ecf_company_toggle_drawer_test.dart --concurrency=1 --reporter expanded` |456 PASS,5 omitidas por entorno | .uat/cash-batch-flutter-all-final.log |
| Lanzador Flutter `test --no-pub test/modules/cash/cash_opening_connection_test.dart test/core/offline/sale_attempt_batch_recovery_test.dart test/core/offline/recovery_review_repository_test.dart test/core/offline/recovery_review_publisher_test.dart test/features/offline/recovery_reviews_panel_test.dart --concurrency=1 --reporter expanded` |90 PASS tras última revisión | .uat/cash-batch-final2-flutter.log |
| Lanzador Flutter `build web --release --no-pub --dart-define=APP_ENV=local --dart-define=API_BASE_URL=http://127.0.0.1:1` | PASS; repetición final PASS88.6s | .uat/cash-batch-web-build.log / .uat/cash-batch-final2-web.log |
| `git diff --check` | PASS | revisión local |

El runner PostgreSQL valida nombre, etiqueta de propiedad, tmpfs, puerto loopback
56712 y base efímera antes de generar/aplicar migraciones SOLO locales. Obtiene
credenciales en memoria y redacta sus logs. Ninguna llamada real a DOSA está
permitida. Los tests generales no sustituyen suites externas condicionadas:
las cinco omisiones Flutter incluyen fixtures API dedicados/visuales opt-in.
La evidencia nueva específica de estos cambios sí se ejecutó.

Casos verificados: respuesta de apertura perdida por HTTP real y reinicio SQLite;
apertura abierta/cerrada/ausente; importe/empresa/usuario contradictorios; varios
turnos activos; turno cerrado más un vigente; cierre pendiente; recibo offline;
archivo concurrente; rotación de25 identidades;429 y ausencia de red;90 ventas
registradas, cancelación, cambio de cuenta, doble clic y fallo de escritura.
Se verificó que confirmar un caso no crea otra venta ni otro movimiento real
en PostgreSQL. La ruta HTTP niega acceso sin JWT y no revela aperturas de otra
empresa.

Prueba funcional de90 confirmaciones con SQLite y auditoría individual desde la
pantalla a390 y1280px. Capturas inspeccionadas con view_image:
`.uat/evidence/cash-batch/batch-390.png` y `batch-1280.png`.
Los tests de panel empresarial verifican el botón grupal, su estado en curso y
el resumen de90 casos. No se usó un navegador contra datos productivos.

Durante la validación se corrigieron fixtures que usaban parámetros copyWith
inexistentes, SQLite fuera de runAsync y una identidad repetida para simular
aperturas distintas. Una ejecución Flutter paralela chocó con el copiado de
sqlite3.dll; se detuvo únicamente el proceso de prueba interrumpido de este
worktree y se repitió en serie. Los resultados finales anteriores son verdes.
No se debilitó ninguna comprobación.

La compilación JavaScript web pasó. El dry-run informativo de Wasm advierte sobre
interoperabilidad en dependencias existentes, entre ellas socket_io_common; no se
certifica una compilación Wasm ni se modificaron esas dependencias.

Herramientas realmente usadas: terminal, git de lectura/diff, Node/Jest/Prisma,
Docker/PostgreSQL local, SDK Flutter/Dart, SQLite y view_image para inspeccionar
capturas. No se usaron subagentes, Context7, Figma ni navegador productivo.

Requisitos comprobados localmente:

- [x] Conciliar la apertura original sin duplicar identidades ni debilitar permisos.
- [x] Resolver aperturas ya confirmadas/cerradas y recuperar un turno vigente real.
- [x] Mantener barreras de cierre pendiente, ambigüedad y cambios de cuenta.
- [x] Confirmar ventas existentes automáticamente con evidencia exacta.
- [x] Verificar en grupo90 registros, con auditoría individual y sin nuevos cobros.
- [x] Conservar ambiguos, respetar pausas y permitir detener el lote.
- [x] Agrupar y validar visualmente la recuperación en móvil/escritorio.
- [x] Conservar los trabajos fiscales anteriores y revalidar sus regresiones.
- [ ] Publicación y aceptación de los pendientes reales en el negocio (otra fase).

## Archivos de esta fase

- `apps/api/src/cash/cash-opening-reconciliation.spec.ts`
- `apps/api/src/cash/cash.controller.ts`
- `apps/api/src/cash/cash.service.ts`
- `apps/api/src/ecf/pos/legacy-pos-compatibility-http.e2e-spec.ts`
- `apps/api/src/recovery/recovery-review.service.spec.ts`
- `apps/api/src/recovery/recovery-review.service.ts`
- `apps/api/src/sales/sales-ecf-atomic-postgres.integration-spec.ts`
- `apps/fulltech_app/lib/core/offline/recovery_review_publisher.dart`
- `apps/fulltech_app/lib/core/offline/recovery_review_repository.dart`
- `apps/fulltech_app/lib/core/offline/sale_attempt_batch_recovery.dart`
- `apps/fulltech_app/lib/core/offline/sale_attempt_reconciliation.dart`
- `apps/fulltech_app/lib/core/offline/sale_attempt_recovery_engine.dart`
- `apps/fulltech_app/lib/core/offline/sale_attempt_recovery_providers.dart`
- `apps/fulltech_app/lib/features/offline/recovery_reviews_panel.dart`
- `apps/fulltech_app/lib/features/offline/sale_attempt_recovery_screen.dart`
- `apps/fulltech_app/lib/modules/cash/cash_providers.dart`
- `apps/fulltech_app/lib/modules/cash/cash_repository.dart`
- `apps/fulltech_app/test/core/offline/recovery_review_publisher_test.dart`
- `apps/fulltech_app/test/core/offline/recovery_review_repository_test.dart`
- `apps/fulltech_app/test/core/offline/sale_attempt_batch_recovery_test.dart`
- `apps/fulltech_app/test/core/offline/sale_attempt_recovery_engine_test.dart`
- `apps/fulltech_app/test/features/account/account_settings_drawer_build_phase_test.dart`
- `apps/fulltech_app/test/features/account/ecf_company_toggle_drawer_test.dart`
- `apps/fulltech_app/test/features/offline/recovery_reviews_panel_test.dart`
- `apps/fulltech_app/test/features/offline/sale_attempt_recovery_screen_test.dart`
- `apps/fulltech_app/test/modules/cash/cash_lifecycle_test.dart`
- `apps/fulltech_app/test/modules/cash/cash_opening_connection_test.dart`
- `apps/fulltech_app/test/modules/cash/gasto_ref_disposed_repro_test.dart`
- `apps/fulltech_app/test/modules/cash/mobile_drawer_turn_menu_test.dart`
- `apps/fulltech_app/test/modules/cash/operations_cash_refresh_test.dart`
- `docs/ARCHITECTURE.md`
- `docs/EXECUTION_STATE.md`
- `docs/PRODUCT_SPEC.md`
- `docs/audits/CASH_OPENING_AND_BATCH_RECOVERY_20261212.md`

## Conservación, límites y siguiente fase

Checkpoint anterior:93 archivos en `.uat/cash-batch-baseline`.
El inventario distingue lo heredado de lo cambiado aquí; los trabajos fiscales
anteriores no se descartan. Solo se agregaron pruebas de recuperación al archivo
PostgreSQL previamente modificado y se ampliaron los documentos canónicos.
No hay migración nueva para esta corrección. No se hizo commit, push, PR,
release, instalación, deploy ni reparación de registros reales.

RECOMENDACIÓN de aceptación posterior: publicar coordinadamente backend y cliente,
abrir la versión actualizada en el equipo afectado y observar confirmados/restantes.
Las ventas que existan con una identidad diferente, carezcan de importe original
o tengan evidencia contradictoria NO se pueden cerrar por coincidencia aproximada
de monto. Permanecen en revisión individual. No está probado que los90 casos
reales de Sarah y Café tengan toda esa evidencia; tampoco se investigó en esta
fase qué fallo originó su primer pendiente.

GO para esta implementación local validada. La resolución efectiva en el negocio
y su publicación siguen pendientes; no se garantiza ausencia absoluta de futuros
fallos de red, permisos, datos o dispositivos.

