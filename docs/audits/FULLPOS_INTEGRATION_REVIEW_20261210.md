# Integración revisada de FullPOS — 10 de diciembre de 2026

## Alcance y procedencia

Worktree exclusivo: `C:/t/fp-final-review-20261210`.
Rama: `integration/fullpos-recovery-review-20261210`.
Base remota comprobada: `8cc2b2e32` (`production-main`, PR #69).
Ninguna operación productiva forma parte de esta revisión.

| Trabajo | Fuente | Estado en esta integración |
| --- | --- | --- |
| Partidas manuales Producto/Servicio, intención fiscal y PDF con descuento correcto | PR #69, `d1409d654`, `af90e6671` | Conservados desde producción |
| Planes, extras autorizados, cuotas E31/E32/E34, versiones por dispositivo y recuperación del actualizador | PR #68, `33b49fc89`, `c1fdd386f`, `3e3467478` | Integrados localmente; PR #68 sigue independiente |
| Sincronización de tickets y selector fiscal compacto | `e376b3040` / `584f7b9c3` | Conservados; correcciones adicionales descritas abajo |
| Clasificación de rechazos, evidencia de stock, recuperación, pruebas SQLite/HTTP y PWA | Copilot: `555fe5597` hasta `e9b0e0035`; candidato `ef5b7a3f9` | Integrados sin conflictos con planes y fiscal |
| Acceso local seguro | `db93ce186` de la copia histórica | Ya existe en producción mediante `21a539a28` y PR #56; no se reimporta una implementación antigua |
| Copias antiguas y archivos sin commit | Inventario de 135 worktrees (68 con cambios) | Conservados en sus carpetas. El trabajo de código pendiente de la raíz tiene además checkpoint `d86e5b807`, rama `archive/pending-local-20261210` |

La comparación completa de `apps/` entre la rama del chat anterior
`agent/quote-pdf-discount-20261206` y la integración del 8 de diciembre resultó
idéntica antes de añadir las correcciones de Copilot. Su trabajo no se perdió.
La combinación posterior conserva la historia de ambas ramas mediante merge.

El inventario completo de rutas, estados y comparación de contenidos está en
`.uat/worktree-inventory.json` (evidencia local, no datos de clientes). Se excluyen
de los commits los plugins Windows regenerados, capturas sobrescritas por pruebas,
entornos, credenciales y datos locales.

La carpeta principal del IDE conserva un HEAD antiguo (`6b3e38ed5`, 12/10/2026).
Sus modificaciones no se pueden copiar completas encima del producto actual.
Se comprobó por aplicación inversa del patch que los cambios de avisos móviles
de Clientes/Inventario y el test de venta rápida ya están incluidos. Las versiones
actuales también contienen la limpieza segura del updater y la recuperación del
buscador móvil. Las variantes de drawer y las herramientas antiguas de instalador
permanecen preservadas; requieren atribución y revisión independiente antes de
reintroducirlas. Se preservaron en `d86e5b807` trece archivos de trabajo más su
nota de procedencia. El checkpoint no se propone para merge: contiene versión
y configuración antiguas. No se afirma que todos los archivos históricos deban
publicarse.

## Hallazgos corregidos durante la revisión

1. `PUT /sales/open-tickets` seguía reemplazando toda la lista. Ahora usa la misma
   fusión transaccional que PATCH: una app anterior no puede borrar tickets solo
   por no conocerlos. La eliminación entre equipos exige lápidas explícitas.
   Una app antigua puede necesitar actualizarse para eliminar o editar una copia
   que ya tiene una revisión posterior en el servidor.
   Un candado transaccional por empresa protege también el primer guardado,
   cuando todavía no existe una fila para `FOR UPDATE`. Una prueba PostgreSQL
   real fuerza ocho escrituras iniciales concurrentes y cuatro PUT antiguos:
   conserva los ocho tickets y no crea ventas.
2. El editor ignoraba la respuesta si no quedaba ningún ticket activo. Ahora
   conserva la eliminación recibida y abre un ticket local vacío con identidad
   nueva; no reutiliza la identidad eliminada.
3. El clasificador aceptaba un código de rechazo definitivo incluso dentro de
   HTTP 500/408/429 o sin respuesta fiable. Estos casos conservan la incertidumbre.
   Dos códigos contradictorios tampoco liberan un intento mediante HTTP 400.
4. Si fallaba la escritura del historial de rechazo, un fallback eliminaba el
   intento por separado. Se conserva ahora la atomicidad: ante ese fallo no se
   borra el intento sin su evidencia. Se prueba con un trigger SQLite que rechaza
   la inserción en el historial.
5. El cambio PWA enviaba dos órdenes al worker, y controlador/temporizador podían
   recargar dos veces. La prueba web existente falló (dos activaciones frente a
   una). Se envía una orden compatible y la recarga es idempotente. Dos nuevas
   pruebas ejecutan el script real en VM de Node, sin sustituirlo por otra
   implementación. Pasan las 27 pruebas web. El worker del SDK local actualmente
   se activa solo y se desregistra: no respalda la afirmación histórica de que
   exigía un mensaje `{type:'SKIP_WAITING'}`.
6. El test nativo de evidencia no exigía perfil de almacenamiento aislado.
   Ahora falla antes de guardar credenciales si falta perfil UAT, prefijo de
   almacenamiento, destino API loopback o raíz temporal propia.
7. La captura real Windows mostró un cobro contado dos veces en «requieren
   atención»: el contador sumaba el intento y las estadísticas de la misma cola.
   Ahora cuenta identidades únicas de acciones y revisiones, sin cambiar ni
   borrar operaciones. Ocho pruebas de la pantalla pasan con la regresión del
   contador; el test Windows exige también una sola incidencia tras reabrir SQLite.

Se añade una prueba HTTP real con dos dispositivos lógicos de una empresa y otra
empresa: concurrencia al crear la fila, lectura por la ruta literal, PUT antiguo
vacío, borrado explícito y copia antigua sin resurrección. No crea ventas.

## Avisos de actualización: investigación y propuesta

El código actual tiene comprobación inicial y al volver a primer plano,
limitación de 30 minutos en el coordinador y recuperación acotada de fallos.
No se encontró un aviso de publicación conectado a `publishRelease`.

Es viable añadir una señal `release.available` al canal realtime autenticado ya
existente. Debe transportar solo plataforma, canal y número de build. La app
compara con su versión instalada y consulta el manifiesto oficial una vez por
build nuevo; nunca instala ni confía en una URL recibida por ese evento.
Se mantienen SHA256, firma/política vigente, identidad del paquete y barreras de
operaciones en curso. La notificación es discreta y deja de mostrarse tras
actualizar. No se deben generar avisos por cada fallo de conexión.

La señal no sustituye una comprobación de respaldo: un equipo apagado, sin red o
conectado a otra réplica puede perderla. Se recomienda comprobar al arrancar o
reconectar, más una comprobación espaciada persistente; agrupar señales simultáneas
y no volver a consultar por el mismo build instalado. La publicación mediante
scripts también debe pasar por la misma ruta que emite la señal.

Esta propuesta está documentada, **no implementada** en este PR de correcciones:
requiere validar publicación, recepción, reconexión, canales, réplicas y clientes
anteriores antes de sustituir el comportamiento actual.

## Validación y límites

Los resultados de esta revisión se registran al terminar los comandos. No se
presentan los resultados históricos de Copilot como ejecuciones de este chat.
Las pruebas fiscales locales usan PostgreSQL real y resultados externos
sintéticos; no prueban una nueva aceptación de DGII. Las pruebas de clientes
lógicos no equivalen a usar tres dispositivos físicos.

| Comprobación ejecutada en esta integración | Resultado |
| --- | --- |
| `npm run api:build` | PASS |
| `npm --workspace apps/api test` | 3281 PASS, 639 omitidas; las 27 fiscales con PostgreSQL se ejecutan además explícitamente |
| Suite fiscal PostgreSQL en contenedor propio | 27 PASS |
| Tres suites HTTP fiscales/tickets con Nest y PostgreSQL locales | 46 PASS |
| `flutter test --no-pub --concurrency=1` (primera ejecución) | 3180 PASS, 12 omitidas, 9 fallos; no se oculta este resultado |
| Repetición de seis archivos afectados y colindantes tras corregir el ticket vacío | 82 PASS, incluidos mayoreo, editor móvil, auditoría SQLite y restauración de tickets |
| Pantalla de recuperación, tras corregir el contador duplicado | 8 PASS, incluidas anchuras 320/390/1280 |
| Flutter→HTTP→Nest→PostgreSQL, sincronización automática real | 2 PASS |
| Windows nativo con API local y perfil temporal | 2 PASS tras el contador; capturas inspeccionadas. Consulta real de conciliación comprobada y rechazo sin intento residual |
| Updater en motor Windows con dos servidores HTTP loopback | 1 PASS: recupera tras rechazo de conexión/503, solo GET, sin credenciales ni lanzamiento del instalador |
| `flutter build web --release --no-pub` contra API loopback | PASS tras el contador, 71.2 s |
| Análisis Flutter posterior | PASS sin incidencias tras corregir un aviso de documentación del test nativo |
| Web: `npm test`, `npm run check`, `npm run build` | 27 PASS; Astro sin errores ni avisos; build PASS |
| `node --test website/tests/desktop-updater-proxy.mjs` | 1 PASS, aceptación del proxy en Docker |
| `node scripts/release/sync_api_docker_lock.mjs --check` | PASS, 756 paquetes |
| Auditorías tenant/endpoints | PASS: 179 modelos y 463 rutas |

La primera prueba Flutter de autosincronización HTTP chocó con otra ejecución
Flutter al preparar una DLL SQLite; no alcanzó a ejecutar el escenario. Se
repitió secuencialmente y pasó. Windows compiló, pero inicialmente Flutter buscó
el nombre UAT mientras CMake había generado el normal. Se repitió usando
`FULLPOS_WINDOWS_CHANNEL=uat-mayoreo` y almacenamiento temporal separado: 2 PASS.
No se cambió CMake ni la identidad productiva para ocultar el fallo.

La aceptación adicional del updater agotó inicialmente dos minutos esperando
un frame (`!_expectingFrame`). Su sondeo de red se pasó a `tester.runAsync` con
esperas reales, conservando todas las aserciones y el límite de reintentos. La
repetición nativa pasó en 10 s y el análisis posterior no encontró incidencias.
No se modificó el actualizador para superar este problema del banco de pruebas.

El PR inicial #70 contiene los commits históricos. GitGuardian detectó siete
apariciones (tres incidentes) en scripts y fixtures locales de Copilot: contraseñas
de pruebas presentes en commits anteriores, aunque las de los scripts ya se
habían retirado del árbol final. No se omite el control. Las dos pruebas Flutter
generan ahora una clave criptográficamente aleatoria por ejecución; los scripts
exigen contraseña local por variable y sus guardas de entorno/base de datos.

La publicación revisada se prepara en `integration/fullpos-recovery-clean-20261210`
desde `production-main`, con el árbol completo de esta revisión en un commit
nuevo. La rama original, los commits y sus fuentes se conservan: no se reescribe
historia ni se hace force-push. Se comprueba igualdad de árboles antes de publicar.
El PR inicial se sustituye para que el propietario no mezcle dos candidatos.
PR vigente: https://github.com/JUNIORPRUEVA/DaleVenta_POS/pull/71.
Las dos pruebas de autosync y las dos nativas de recuperación también pasaron
de nuevo con las credenciales aleatorias. Un import duplicado introducido al
preparar ese fixture fue detectado por el análisis, retirado y revalidado.
Las actualizaciones de resultados y controles del HEAD final se publican en la
descripción del PR vigente; este documento conserva el checkpoint local.

La fusión de tickets no introduce bloqueo de edición ni una reserva distribuida
de cobro del mismo ticket entre dos cajas. Evita perder tickets distintos y
resucitar eliminados, pero no se debe interpretar como autorización para que
dos cajeros cobren simultáneamente la misma cuenta. Las lápidas de eliminación
tienen retención limitada; clientes muy antiguos deben actualizarse.

Los intentos antiguos con resultado incierto conservan la revisión necesaria:
esta integración no borra cobros de clientes ni convierte una venta normal
histórica en un comprobante electrónico.

No se modificó Prisma, la base productiva, credenciales, rangos fiscales,
contadores, licencias reales, pendientes de LANOTABAR ni infraestructura.
No hay merge a `production-main`, deploy, reinicio ni nuevo release distribuido.

Estado provisional: **NO-GO para producción** hasta cerrar la validación de esta
integración y revisar los límites operativos de versiones mixtas y UAT.
