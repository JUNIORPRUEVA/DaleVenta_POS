# Corrección de las tres carreras de recuperación — 2026-12-12

## Resultado

**GO para los tres hallazgos corregidos y validados LOCALMENTE.** Sustituye el
NO-GO de `CASH_RECOVERY_REAUDIT_20261212.md` para estos casos concretos.
No significa que los pendientes reales de Sarah y Café ya se hayan conciliado.

Worktree `C:/t/fp-fiscal-wire-20261212`, rama `agent/fiscal-wire-20261212`,
base `7a54a4f01`. Usuario autoriza corregir y comprobar de nuevo. Se conserva
checkpoint de124 archivos anteriores en `.uat/recovery-three-fixes-baseline`
y su inventario `.uat/recovery-three-fixes-baseline.json`.

## Qué se corrigió

### 1. Una respuesta atrasada ya no reactiva un pendiente confirmado

`sale_attempt_reconciliation_providers.dart` sigue anexando la observación al
historial, pero actualiza el pendiente únicamente mediante el compare-and-update
existente. Comprueba identidad, propietario, estado, fecha y payload originales.
Una respuesta UNKNOWN vieja no pisa la resolución del publicador, no elimina
evidencia más reciente y no recrea filas borradas.

`offline_store.dart` conserva error, próxima fecha y última fecha de intento en
ese CAS. Su ruta de preferencias para navegador compara y envía el cambio sin
un await entre lectura/comparación y envío, en el mismo contexto de aplicación.
Las pruebas Chrome cubren archivo, eliminación, propietario y plazo de reintento.
No se interpreta una falta de registro como prueba de ausencia de pago.

### 2. Los vuelos de apertura ya no mezclan cuentas

`cash_repository.dart` usa vuelos y estado de pausa/rotación separados por
empresa/usuario. Después de esperar un futuro compartido vuelve a comprobar al
propietario y al usuario de la sesión devuelta. El final de A no elimina ni
reutiliza el vuelo de B. El nuevo test reproduce el cambio en el final de la
comprobación, luego llama `openSession` como B y exige un turno de B.

### 3. El primer intento puede recuperar un turno válido existente

Solo la apertura online recién reservada admite ese comportamiento. Requiere:

- POST exitoso con usuario propio, UUID válido y monto real finito.
- GET adicional, autenticado, sin caché ni reintento automático, por el UUID
  original de la solicitud recién reservada.
- Identidad y propietario coincidentes en esa prueba; estado NOT_FOUND del
  original y un único turno actual que coincide con la respuesta POST en UUID,
  usuario, estado OPEN e importe real, con fecha válida.

Se recupera el turno existente, conserva su fondo inicial real (caso probado:
se escribieron7 para una apertura nueva, el turno existente tenía25 y permanece25)
y archiva el journal con evidencia `created=false`, identidad solicitada,
identidad recuperada, ambos importes y fecha. No crea depósito ni otro turno.
Un GET fallido después de un POST exitoso sigue siendo incertidumbre; no se
clasifica como rechazo definitivo del POST. Usuario, empresa, identidad o importe
contradictorios, varios turnos y respuestas incompletas mantienen la protección.

Los replays y aperturas offline NO adoptan otro UUID: conservan identidad,
importe y recibo originales. El cierre pendiente y la vigencia de24 horas
siguen siendo exigidos por las rutas existentes.

`recovery_review_publisher.dart` aplaza solamente los cash.open de un propietario
que todavía está ejecutando su apertura foreground. Un contador por propietario
se libera tanto en éxito como en error. Así no publica como incidencia una
solicitud cuyo resultado todavía se está determinando; un fallo incierto permanece
publicable después. No cambia las decisiones administrativas ni las licencias.

## Validaciones realizadas en esta fase

Lanzador real usado para las ejecuciones finales:

```text
C:/src/flutter/bin/cache/dart-sdk/bin/dart.exe --packages=C:/src/flutter/packages/flutter_tools/.dart_tool/package_config.json C:/src/flutter/bin/cache/flutter_tools.snapshot
```

| Ejecución | Resultado | Evidencia |
| --- | --- | --- |
| `test --no-pub test/modules/cash test/core/offline test/features/offline test/features/account/account_settings_drawer_build_phase_test.dart test/features/account/ecf_company_toggle_drawer_test.dart --concurrency=1 --reporter expanded` |478 PASS,5 omitidas por fixtures opt-in | `.uat/recovery-three-fixes-regression-final.log` |
| `test --platform chrome --no-pub test/pending_action_compare_update_web_test.dart --reporter expanded` |2 PASS, Chrome real con el harness descrito abajo | `.uat/recovery-three-fixes-chrome3.log` |
| `test --no-pub test/modules/cash/cash_opening_connection_test.dart test/modules/cash/cash_foreground_journal_test.dart test/core/offline/recovery_review_repository_test.dart --concurrency=1 --reporter expanded` |105 PASS, después de revisar el delta | `.uat/recovery-three-fixes-after-diff.log` |
| `test --no-pub ../../.uat/audit_recovery_probe_test.dart --name 'AUDIT: (shared\|late)' --concurrency=1 --reporter expanded` |2 reproducciones originales PASS | `.uat/recovery-three-fixes-original-probes.log` |
| `analyze --no-pub` |Sin incidencias | `.uat/recovery-three-fixes-analyze-final.log` |
| `build web --release --no-pub --dart-define=APP_ENV=local --dart-define=API_BASE_URL=http://127.0.0.1:1` |PASS78.2s, artefacto solo local | `.uat/recovery-three-fixes-web-build.log` |
| `npm --workspace apps/api test -- --runTestsByPath src/cash/cash-opening-reconciliation.spec.ts src/cash/cash.recovery-regression.spec.ts src/recovery/recovery-review.service.spec.ts src/sales/sale-attempt-reconciliation.service.spec.ts --runInBand` |51 PASS/4 suites | `.uat/recovery-three-fixes-backend.log` |
| `python .uat/run_refund_regression.py` |173 PASS/5 suites PostgreSQL local | `.uat/refund-postgres/ecf-refund-postgress.log` |
| `python .uat/run_wire_http.py` |47 PASS/3 suites HTTP reales | `.uat/wire-http/http-regression.log` |
| `git diff --check` |PASS | terminal |

Las cantidades de las pasadas se superponen; no se suman como pruebas distintas.
El backend no se modificó en esta fase. PostgreSQL usa el contenedor propio,
tmpfs, puerto loopback56712 y base efímera verificados por el runner; no hay
emisiones externas. Las cinco omisiones corresponden a pruebas opt-in existentes,
no a las nuevas regresiones de estos tres hallazgos.

La reproducción del primer hallazgo conserva sus expectativas funcionales,
añadiendo a su mock la lectura fresca de la ruta real de evidencia. Exige cero
incidencias sin resolver, un archivo auditable y el monto real del turno. Las
otras dos reproducciones originales seleccionadas se ejecutaron sin modificar.

Prueba adicional de concurrencia:90 pendientes, respuesta de reconciliación
retenida,90 confirmaciones del publicador, luego liberación de los90 UNKNOWN.
Ninguno vuelve a requires_action; se conservan sus referencias de revisión y
se anexa evidencia individual. No se llama un endpoint de creación/cobro.
Se prueban además filas eliminadas, evidencia más nueva y rechazo de pruebas
de otro usuario/empresa/UUID/monto, ambigüedad, GET403 y liberación del guard.

### Incidencias de validación resueltas

La primera ampliación de tests detectó dos consultas extra sobre respuestas
malformadas de apertura. Se reforzó el código para exigir UUID válido antes de
consultar un turno existente; las expectativas previas de no repetir POST se
mantuvieron y el conjunto final quedó verde.

En Windows, el ejecutor de Flutter3.41.6 interpolaba separadores sin escapar en
el selector de una prueba anidada, y su handler CanvasKit comparaba una ruta de
Windows con `canvaskit/`, devolviendo404 a archivos existentes. Se verificaron
ambos problemas en el código del SDK y en el navegador de pruebas aislado.
La prueba browser se deja en la raíz de test para evitar el primer problema.
Para el segundo, `.uat/serve_owned_chrome_test_assets.cjs` entregó SOLO los dos
archivos originales e inalterados `chromium/canvaskit.js` y `.wasm` del SDK
instalado al navegador headless propio y su origen localhost, mediante Fetch
del protocolo de depuración. No cambió lógica, expectativas, SDK ni datos de
aplicación. Registro: `.uat/recovery-three-fixes-chrome-assets.log`. El navegador
ejecutó las dos pruebas y terminó en PASS. No se intervino el Chrome del usuario.

El build JavaScript web pasó. El dry-run de Dart Wasm mantiene advertencias
de dependencias existentes; no se certifica una compilación Dart Wasm aquí.
Las pruebas y capturas de recuperación móvil/escritorio también se repitieron
dentro de la regresión Flutter; no hubo rediseño visual en esta corrección.

## Archivos de esta corrección

- `apps/fulltech_app/lib/core/offline/offline_store.dart`
- `apps/fulltech_app/lib/core/offline/recovery_review_publisher.dart`
- `apps/fulltech_app/lib/core/offline/sale_attempt_reconciliation_providers.dart`
- `apps/fulltech_app/lib/modules/cash/cash_repository.dart`
- `apps/fulltech_app/test/modules/cash/cash_opening_connection_test.dart`
- `apps/fulltech_app/test/pending_action_compare_update_web_test.dart`
- `docs/ARCHITECTURE.md`
- `docs/PRODUCT_SPEC.md`
- `docs/EXECUTION_STATE.md`
- `docs/audits/CASH_RECOVERY_REAUDIT_20261212.md`
- `docs/audits/CASH_RECOVERY_CONCURRENCY_FIX_20261212.md`

## Herramientas y límites

Terminal, git, Python para checkpoints/inventario, Flutter/Dart, Chrome headless
de pruebas, Node/ws para diagnosticar y entregar assets de ese harness, SQLite,
Jest y PostgreSQL local. Sin subagentes, Figma ni Context7. No hay dependencias
nuevas ni modificación del backend, contratos públicos o esquema.

Los trabajos anteriores se conservan. Los archivos heredados no afectados se
comparan contra el checkpoint, y el inventario final separa el delta de esta fase.
Sin acceso ni modificaciones a producción, credenciales, datos del negocio,
licencias, migraciones compartidas, deploy, release, instalación, commit, push o PR.
El build local apunta deliberadamente a loopback: NO es un artefacto para enviar
a clientes. No se afirma que los90 pendientes reales ya estén conciliados.

## Requisitos verificados y siguiente fase

- [x] Corregir la reactivación de cobros confirmados por respuestas atrasadas.
- [x] Corregir el cruce de turnos entre cuentas al compartir vuelos.
- [x] Recuperar el turno válido existente sin una nueva incidencia innecesaria.
- [x] Preservar importe real, identidad, permisos, auditoría y replays originales.
- [x] Mantener regresiones y repetir análisis, compilación y controles financieros.
- [x] Conservar los trabajos anteriores y proteger producción.
- [ ] Publicar candidato compatible y validar los pendientes reales en el equipo.

La publicación debe incluir el cliente actualizado y el backend compatible con
la ruta de evidencia de aperturas preparada en la fase anterior. Los registros
sin identidad/importe coincidentes continúan en revisión; no se cierran por una
coincidencia aproximada de monto. GO local de los tres hallazgos verificados,
sin promesa de ausencia absoluta de futuros fallos de comunicación o dispositivos.
