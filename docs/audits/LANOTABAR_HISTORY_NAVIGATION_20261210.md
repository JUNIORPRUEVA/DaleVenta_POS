# LANOTABAR: salida del historial con permisos restringidos

## Hechos y límites del diagnóstico

El propietario informó de una sesión de cajera atrapada en Historial de ventas.
Se inspeccionaron fotogramas del video proporcionado (duración 51,99 s), incluida
la pulsación del botón de regreso y el avatar con iniciales RL. La factura
seleccionada muestra a su autor; ese dato no identifica por sí solo al usuario
conectado. Después el cliente comunicó que pudo volver a trabajar tras reiniciar.
No se obtuvo un registro del proceso Windows afectado; no se afirma haber probado
que todos los síntomas del video tuvieran una sola causa.

La consulta productiva se ejecutó por SSH y Prisma dentro de una transacción
`SET TRANSACTION READ ONLY`, limitada a LANOTABAR. La cajera no estaba bloqueada,
tenía viewSales=true, viewQuotes=false y viewClients=false. El administrador
conservaba su acceso. Los incidentes recientes de Guardian consultados eran de
DNS/timeout del updater; no prueban un error de navegación.

Se reprodujo localmente un defecto independiente y concreto: el inicio calculado
para esos permisos es /ventas/lista. Regresar intenta /ventas/nueva, alias de
/cotizaciones; el guard rechaza viewQuotes=false y devuelve a /ventas/lista.
Reiniciar conserva ese recorrido porque depende de permisos, no de memoria RAM.
El laboratorio previo dio 2 PASS contrastando permiso activo/inactivo; esos PASS
reproducían el defecto y no certificaban una corrección.

## Plan y corrección mínima autorizada

1. Resolver los alias de regreso con las mismas reglas de acceso existentes.
2. Evitar un destino que redirija a la pantalla actual o que esté prohibido.
3. Usar otro inicio permitido o Perfil cuando esté permitido; si no hay ninguno,
   no inventar ni conceder acceso.
4. Aplicarlo al botón y al regreso del sistema. Comprobar nuevamente la sesión
   al pulsar, para respetar cambios de permisos con la pantalla abierta.
5. Conservar la pila de navegación y alias cuando ya son válidos.

Implementado en route_access.dart y app_navigator.dart. No se modifican roles,
permisos guardados, guards HTTP, router de autorización, datos de empresa,
cotizaciones, caja, cobros, tickets ni facturación fiscal. El permiso viewQuotes
sigue protegiendo Facturación y cotizaciones según el contrato existente;
separar esas capacidades sería un cambio funcional adicional, no una concesión
implícita durante esta reparación.

## Validación

- `flutter test --no-pub test/core/routing`: 24 PASS inicialmente, incluidos
  nueve casos nuevos de permisos/alias, móvil/escritorio, botón/regreso del
  sistema, administrador/cajero permitido, cambio de permisos y nueva sesión.
- El laboratorio de router usa los helpers reales y un router reducido, con
  usuarios ficticios y sin backend. Se añaden además dos pruebas con el
  TpvSalesHistoryScreen y CustomAppBar reales; datos de ventas simulados.
- `flutter test --no-pub --concurrency=1 test/core/auth test/core/routing
  test/core/widgets test/features/account test/features/user test/modules/ventas
  test/modules/cash test/core/app_update test/core/guardian`: **916 PASS,
  1 omitida**, 3 min 29 s. Log
  `C:/t/fullpos-navigation-combined-regression.log`. Incluye los dos casos con
  el historial y header reales, sus goldens existentes y los flujos de acceso,
  login offline, usuario, menús, ventas, caja y updater. La prueba omitida no
  se contabiliza como ejecutada.
- `flutter analyze --no-pub`: **sin incidencias**, 4,9 s, sobre los archivos
  finales. Log `C:/t/fullpos-navigation-final-analyze.log`.
- Las capturas de configuración regeneradas por las pruebas, ajenas a esta
  corrección, se restauran a su contenido inicial antes del commit.
- `python scripts/uat/run_updater_signal_windows.py`: **2 PASS** en Windows
  nativo, ejecutable UAT compilado, recepción real de Socket.IO y recuperación
  HTTP en localhost; no se ejecutó ningún instalador. Evidencia
  `.uat/updater-signal-h4lfee9p/windows.log` y
  `C:/t/fullpos-navigation-updater-native.log`.
- `flutter build web --no-pub --release --dart-define=FULLPOS_UAT_PROFILE=true
  --dart-define=APP_ENV=local --dart-define=API_BASE_URL=http://127.0.0.1:4004`:
  **PASS** (78,8 s), `C:/t/fullpos-navigation-web.log`. El artefacto usa el perfil
  local de pruebas; no se publicó. Las advertencias del dry-run WASM de plugins
  no equivalen a soporte WASM; la compilación web JavaScript sí pasó.
- `git diff --check`: PASS. La revisión del diff confirma dos archivos de
  ejecución, dos de pruebas y este informe; no hay cambios en backend o Prisma.

No se prueba una reparación del equipo remoto ni se declara desplegado el
cambio. Producción sigue intacta. No se borran datos locales ni se reinstala.

## Continuidad

El updater continúa conservado en 1cde68e20. La autorización pendiente para
restringir publicadores globales se trata por separado; no se cambia producción
ni se presenta ese control como implementado antes de aprobarlo y validarlo.

La corrección de navegación tiene **GO local para los escenarios probados**.
La publicación productiva conserva **NO-GO** hasta completar el candidato de PR,
CI y la decisión de seguridad del updater. No se atribuye el desbloqueo del
cliente a este código: el cliente había comunicado su recuperación antes de
implementarlo y no se ha instalado esta versión en su equipo.
