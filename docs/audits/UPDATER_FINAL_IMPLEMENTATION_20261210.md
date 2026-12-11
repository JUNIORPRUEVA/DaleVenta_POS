# Updater: implementación local y evidencias — 10/12/2026

## Alcance autorizado

Continuación aprobada por el propietario tras la auditoría de Guardian.
Worktree exclusivo `C:/t/fp-final-review-20261210`, rama
`integration/fullpos-recovery-review-20261210`, base de trabajo `740e12e4b`.
Se conserva todo el trabajo anterior de recuperación/cobro/e-CF. No se actualiza
el PR ni se hace push, merge, deploy, release, instalación o escritura productiva.
No cambia el esquema Prisma ni se aplican migraciones en esta fase.

Contexto y lecturas productivas anteriores:
[inventario y plan](UPDATER_REVALIDATION_AND_SIGNAL_PLAN_20261210.md).

Contraste adicional de solo lectura: los 33 incidentes de módulo updater de
SIJO/FULLTECH/LANOTABAR/Antonio son todos SEV3. Corresponden a los 28 DNS y cinco
timeouts ya clasificados: están dentro de la política de agrupación preparada.
Los otros dos casos de archivos pertenecen al módulo flutter y no se silencian
como fallos de red. No se modificó ninguno de esos registros.

## Comportamiento implementado

1. `AppUpdatesService` notifica `app-release.published` solamente después de
   confirmar una publicación global Windows/stable. El mensaje lleva identidad,
   plataforma/canal y build; no lleva URL, credenciales ni datos de empresas.
   Un error al entregar la señal no revierte una publicación ya confirmada.
2. El socket autenticado existente entrega el aviso al puente Windows. Se
   rechazan payloads/plataformas/canales inválidos y se ignoran builds instalados,
   inferiores o repetidos. Los avisos simultáneos se agrupan con un pequeño
   jitter. Si hay otro chequeo/descarga/instalación, la señal se conserva para
   comprobarla después. En segundo plano espera hasta recuperar el primer plano.
3. La señal provoca el GET autoritativo existente, nunca instala directamente.
   Se conserva la descarga/verificación y la acción explícita Actualizar con
   barreras de operación crítica. Al reconectar se comprueba el estado perdido;
   las reanudaciones exitosas se espacian seis horas y existe una comprobación
   de seguridad cada seis horas en primer plano para sesiones largas.
   Si la reconexión ocurre dentro del minuto mínimo entre consultas, conserva
   una sola comprobación diferida al vencer ese límite. Tampoco pierde esa
   intención al minimizar la ventana o coincidir con una consulta anterior.
4. Un respaldo que devuelve la web como HTML 200 no se acepta como manifiesto.
   Tras fallo transitorio del primario se conserva su causa recuperable, sin
   volver a consultar repetidamente una página HTML ni relajar TLS/JSON/firma.
5. Guardian agrupa únicamente DNS/timeout de updater en SEV3/SEV4 mediante una
   clave persistente por empresa, equipo, causa, gravedad y ventana de ocurrencia
   de seis horas. La restricción única existente arbitra workers concurrentes.
   Todos los incidentes quedan guardados. Los agrupados conservan evidencia con
   referencia al aviso inicial; no se resuelven ni se borran. El barrido de
   recuperación excluye esas decisiones ya tomadas para no atascar alertas nuevas.
   Otros módulos, SEV1/SEV2, TLS, integridad, firma y permisos quedan excluidos.
6. Las operaciones de rename/delete del estado admiten hasta tres intentos
   acotados ante OS 5/32/33, sin cambiar ACL ni elevar privilegios. La persistencia
   continúa aislada del POS, pero saveAndConfirm exige que la escritura haya
   terminado correctamente: encontrar un .tmp coincidente no confirma por sí solo
   un paquete listo tras un error de escritura. Los datos previos se conservan.

## Verificaciones completadas

- Backend: `npm run api:build`, PASS. Incluye tipos del servicio, política y relay.
- Backend completo: `npm --workspace apps/api test -- --forceExit`, **3303 PASS,
  654 omitidas** (290 suites aprobadas, 62 omitidas; 73,7 s).
  `C:/t/fp-updater-final-api-regression.log`.
- Política/publicación: tres suites enfocadas, **63 PASS**;
  `C:/t/fp-updater-new-api-tests.log`.
- PostgreSQL real/Socket.IO: `python scripts/uat/run_updater_signal_windows.py
  --postgres-only`, **2 PASS**, base local propia y dos empresas ficticias.
  Ocho incidentes concurrentes generan un envío; se conserva la evidencia y una
  alerta urgente de caja posterior sigue avanzando. Se distinguen empresa,
  dispositivo, causa, ventana y gravedad. Una publicación confirmada llega a dos
  sockets autenticados; un socket sin autenticación válida es rechazado.
  Evidencia inicial oficial: `.uat/updater-signal-43j4rmck/postgres-socket.log`.
- Windows nativo: `python scripts/uat/run_updater_signal_windows.py`, **2 PASS**.
  El relay real entrega la señal al `OperationsRealtimeService` real, al provider
  Windows y al controlador; se consulta el manifiesto una sola vez y el duplicado
  no hace otra consulta. El segundo caso recupera conexión HTTP real local tras
  rechazo de conexión/503. No se ejecutó un instalador.
  `.uat/updater-signal-bne_4urv/windows.log`.
- Flutter enfocado: **154 PASS, 2 omitidas**, antes de añadir el caso adicional
  de concurrencia de señales. Ese archivo final repitió **6 PASS** en
  `C:/t/fp-updater-signal-concurrency-final.log`.
- Flutter completo: `flutter test --no-pub --concurrency=1`, **3220 PASS,
  12 omitidas**, sin fallos (18 min 16 s).
  `C:/t/fp-updater-final-full-flutter-green.log`. Las omisiones no cuentan
  como verificaciones ejecutadas. El caso adicional de reconexión dentro del
  primer minuto se valida por separado antes de cerrar esta fase.
- Regresión posterior al último ajuste: `flutter test --no-pub --concurrency=1
  test/core/app_update test/core/startup test/core/lifecycle test/core/guardian`,
  **196 PASS, 1 omitida**. Log
  `C:/t/fp-updater-last-reconnect-regression.log`.
- Windows posterior al último ajuste: el launcher oficial repitió **2 PASS**,
  compiló el ejecutable Debug UAT y no ejecutó instaladores. Evidencia
  `.uat/updater-signal-4v448rrc/windows.log` y
  `C:/t/fp-updater-last-reconnect-native.log`.
- Análisis posterior al último ajuste: `flutter analyze --no-pub`, **PASS,
  sin incidencias** (47,7 s),
  `C:/t/fp-updater-last-reconnect-analyze.log`.
- Compilación web posterior al último ajuste: `flutter build web --no-pub
  --release --dart-define=FULLPOS_UAT_PROFILE=true --dart-define=APP_ENV=local
  --dart-define=API_BASE_URL=http://127.0.0.1:4004`, **PASS**.
  `C:/t/fp-updater-last-reconnect-web.log`. Es un artefacto local de laboratorio,
  no una imagen o release publicado. El dry-run adicional de WebAssembly avisa
  de incompatibilidades en plugins; no se declara soporte WASM. La compilación
  web solicitada con JavaScript sí terminó correctamente.
- Análisis previo al último ajuste del test de concurrencia: sin incidencias
  (5,8 s), `C:/t/fp-updater-final-analyze-repeat.log`. El cierre repite el análisis
  y la batería completa sobre el árbol final; no se atribuye este análisis a
  modificaciones posteriores.
- NGINX Docker real, estático y template runtime: PASS en
  `C:/t/fp-updater-nginx-final-repeat.log`. Ruta fija, query, solo GET, sin
  Authorization/cookies, no-store, sin forwarding arbitrario. Sin TLS edge real.
- Web pública: `node --test website/tests/*.test.mjs`, **27 PASS**, sin omisiones,
  `C:/t/fp-updater-website-final.log`.

## Fallos encontrados durante la validación y su tratamiento

- Primer Flutter enfocado: parámetro obligatorio allowedHosts ausente en un
  fixture, dos timers de seguridad sin pausar al terminar los widgets y un
  reintento redundante al recibir HTML. Se corrigieron; 154 pruebas pasaron sin
  desactivar assertions ni invariantes. Log:
  `C:/t/fp-updater-implementation-flutter-tests.log` y repetición
  `C:/t/fp-updater-implementation-flutter-repeat.log`.
- Primer análisis: brackets, imports condicionales del IO test y dos dobles de
  realtime sin el nuevo stream. Se corrigieron y el análisis pasó.
- Primer NGINX: 502 de arranque del upstream de laboratorio. La espera ahora
  reintenta solo 502/503 de disponibilidad; estados finales y errores persistentes
  siguen fallando. No se modificó NGINX del producto para ocultar el resultado.
- Primer Windows de señal: la configuración de laboratorio usaba el puerto
  46556, rechazado correctamente por UatNetworkGuard (solo 4004). Se cambió la
  fixture al puerto permitido; no se debilitó la guardia. Ambos casos pasaron.
- Una ejecución inicial del launcher desde el subdirectorio Flutter no encontró
  su ruta. Se usó la ruta correcta al script, sin cambios de aplicación.
- La primera batería Flutter completa se detuvo de forma controlada tras
  descubrir un import de dart:async fuera de lugar en el nuevo test. Se corrigió,
  el archivo completo pasó y la batería se reinició. Solo se detuvieron los
  procesos descendientes de esa ejecución, identificada por su comando/log.
  El log abortado `C:/t/fp-updater-final-full-flutter.log` no cuenta como PASS.
- La revisión posterior reprodujo tres casos de reconexión rápida/perdida
  durante otro chequeo o segundo plano: **6 PASS / 3 FAIL** antes de corregir
  la intención diferida, **9 PASS** después. No se suavizaron expectativas.
  Logs `C:/t/fp-updater-reconnect-before.log` y
  `C:/t/fp-updater-reconnect-after.log`. La batería general de 3220 PASS es
  anterior a este último ajuste; la regresión completa del updater, arranque,
  ciclo de vida, Guardian, Windows nativo, análisis y web se repiten después.

## Hallazgo de autorización: corrección local autorizada

Actualización de cierre: el propietario autorizó expresamente esta corrección,
tras aclarar que publicar versiones globales es distinto de instalarlas.
Se añadió AppReleasePublisherGuard a todas las rutas de administración global,
conservando JWT y ADMIN y exigiendo coincidencia exacta con
APP_RELEASE_PUBLISHER_USER_IDS. La lista vacía o con comodín falla de forma
cerrada. No se infieren identidades ni se modifica el manifiesto público.
Las 76 pruebas enfocadas (incluido HTTP con JWT firmado) y las 3343 pruebas
backend aprobadas verifican la protección; detalles de configuración y rollout
en UPDATER_PUBLISHER_AND_FINAL_PR_20261210.md. La cuenta productiva autorizada
se confirma con el dueño antes de preparar su configuración, nunca por suposición.

El texto siguiente conserva el hallazgo y la propuesta originales como evidencia
de por qué se solicitó la autorización; ya no describe una decisión sin respuesta.

La revisión final encontró que `AppUpdateReleasesController` exige JWT y rol
ADMIN, sin distinguir un administrador de negocio de un publicador de versiones
globales. El RolesGuard actual permite inmediatamente a ADMIN. Se reprodujo
localmente esa decisión con un principal ficticio; no se intentó publicar ni
modificar ninguna versión productiva.

Se solicitó autorización específica para restringir estas rutas a identidades
de publicación explícitamente permitidas, dejando el manifiesto público intacto.
Mientras esté pendiente esa respuesta no se modifica la autorización ni se
prepara una variable productiva. El hallazgo debe resolverse o recibir una
decisión explícita antes de declarar GO de publicación productiva.

Propuesta concreta pendiente: conservar JWT y ADMIN y exigir, además, que el
usuario esté en una lista de publicadores de plataforma configurada explícitamente
(`APP_RELEASE_PUBLISHER_USER_IDS`). Sin lista o sin coincidencia, denegar las rutas
de administración global de releases. No introducir otra clave ni cambiar los
permisos de venta, licencia o administración del negocio. Las pruebas deben
rechazar a otro administrador de empresa, a usuarios no administradores y a
configuraciones vacías. Cualquier preparación de esa lista productiva requiere
su propia revisión/autorización; aquí solo se propuso el cambio local.

## Límites

No se garantiza ausencia absoluta de DNS, caída de servidor, permisos denegados
o bloqueo de antivirus. La solución recupera o aísla el fallo, conserva evidencia
y limita el ruido repetido de red. Una avería distinta/importante puede y debe
seguir notificándose. No se cerraron avisos históricos ni se cambiaron flags
productivos. Las pruebas nativas usan descarga/instalador de fixture para los
estados del controlador; no son una actualización de una instalación comercial.
La descarga pública real y su hash fueron comprobados en la auditoría anterior.

Las fixtures Node/Python nuevas quedan versionadas y el procedimiento está en
`docs/TESTING.md`. Sus evidencias y raíces de almacenamiento son únicas e ignoradas.
Las tres capturas PNG regeneradas por la batería general, ajenas a esta fase,
se restauraron al contenido inicial. No se modificó ninguna pantalla del POS.

## Estado de entrega y siguiente puerta

La implementación del updater tiene evidencia local funcional y de regresión.
Se mantiene **NO-GO para publicación productiva** hasta validar CI del candidato
completo y sus prerrequisitos productivos. El control de publicadores globales
ya fue autorizado y corregido localmente; su configuración aún debe prepararse
con la cuenta expresamente indicada por el propietario. El trabajo
no se presenta como desplegado ni como garantía de que desaparezca una avería
real de DNS, antivirus o permisos en equipos que no se pudieron inspeccionar.

No se abrió ni actualizó el PR en esta fase. Después de cerrar esa decisión,
corresponde preparar el candidato limpio conservando los commits anteriores,
revisar su diff y repetir los controles de CI en ese candidato. No se debe hacer
push indiscriminado del historial del worktree de escritura: la preparación
previa detectó fixtures históricas que necesitan conservar el saneamiento del
candidato limpio. La activación y la prueba comercial de actualización requieren
su propia aprobación; los laboratorios aquí no instalaron un release comercial.

## Inventario de archivos de esta fase

```text
apps/api/src/app-updates/app-update-releases.service.spec.ts
apps/api/src/app-updates/app-updates.service.ts
apps/api/src/app-updates/updater-publication-guardian.pg.integration-spec.ts
apps/api/src/guardian/guardian.alert.service.ts
apps/api/src/guardian/guardian.updater-alert-policy.spec.ts
apps/api/src/guardian/guardian.updater-alert-policy.ts
apps/fulltech_app/integration_test/updater_recovery_windows_test.dart
apps/fulltech_app/lib/core/app_update/app_release_signal.dart
apps/fulltech_app/lib/core/app_update/app_update_controller.dart
apps/fulltech_app/lib/core/app_update/app_update_persistence.dart
apps/fulltech_app/lib/core/app_update/app_update_persistence_store_io.dart
apps/fulltech_app/lib/core/app_update/app_update_release_signals.dart
apps/fulltech_app/lib/core/app_update/app_update_repository.dart
apps/fulltech_app/lib/core/realtime/operations_realtime_service.dart
apps/fulltech_app/lib/main.dart
apps/fulltech_app/test/core/app_update/app_update_publication_signals_test.dart
apps/fulltech_app/test/core/app_update/update_check_resilience_test.dart
apps/fulltech_app/test/core/app_update/update_state_file_lock_test.dart
apps/fulltech_app/test/modules/cash/mobile_drawer_turn_menu_test.dart
apps/fulltech_app/test/modules/cash/operations_cash_refresh_test.dart
docs/ARCHITECTURE.md
docs/PRODUCT_SPEC.md
docs/TESTING.md
docs/audits/UPDATER_FINAL_IMPLEMENTATION_20261210.md
docs/audits/UPDATER_REVALIDATION_AND_SIGNAL_PLAN_20261210.md
scripts/uat/run_updater_signal_windows.py
scripts/uat/updater-signal-fixture.cjs
website/tests/desktop-updater-proxy.mjs
```

Los cambios de caja de esta lista son únicamente dobles de prueba que incorporan
el nuevo stream vacío. No se modificó el flujo de caja del producto. El cliente
mantiene su estado UI/actualizador existente; no se añadió otra pantalla ni
un segundo sistema de notificaciones.
