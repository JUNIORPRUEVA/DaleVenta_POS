# Apertura de caja: conexión y evidencia offline — 01/12/2026

## Alcance y procedencia

- Base: merge de PR #64, `5287dc83d101866bfd1033963a45cc53a3fc83ea`.
- Rama propia: `agent/cash-opening-online-20261201`.
- Worktree: `C:/t/fp-cash-opening-20261201`.
- Commits operativos preservados: `6764461` y `5ea27cc`.
- Los cuatro controles del merge #64 terminaron en success, incluido Chrome en
  Linux. No se modifica ese merge ni se reescriben sus commits.
- Esta corrección no cambia backend, Prisma, licencias, datos fiscales, permisos,
  credenciales ni configuraciones productivas. No requiere migraciones.

## HECHO: causa en el cliente

`CashRepository._openSession` obtenía el permiso offline aunque el servidor
estuviera disponible y lo enviaba en la apertura inicial. En el backend,
`openedAt`/`offlineOpenPermit` seleccionan la validación histórica: autorización
vigente en la fecha original, cierre diario y ausencia de cruces. Una apertura
normal podía entrar por ese camino por tener un permiso local guardado.

Esto explica cómo el cliente puede provocar los rechazos encontrados. No
demuestra que todas las incidencias de LANOTABAR tengan la misma causa ni
constituye una comprobación externa de su equipo actualizado.

## Corrección mínima

1. Consulta read-only de `/health`, sin caché, fast-fail ni reintentos automáticos.
2. Servicio disponible: contrato normal existente, sin enviar fecha local ni
   permiso offline. El servidor sigue determinando identidad, permisos y fecha.
3. Sin conexión o 5xx de esa lectura: solo apps instaladas con su permiso sellado
   válido pueden crear el turno offline. Se conserva empresa, usuario, dispositivo,
   fecha firmada y clientSessionId. Un 401/403, certificado inválido, cancelación,
   error desconocido o cuerpo inesperado no habilita esta alternativa.
4. El replay vuelve a comprobar conectividad antes del POST firmado, sin renovar
   la fecha ni convertir una operación antigua en apertura normal.
5. Si se pierde la respuesta del POST, se conserva el journal requires_action
   original. No se crea un turno offline ni se repite automáticamente el POST.
   El bloqueo se conserva al reabrir SQLite. Una nueva referencia se impide
   durante la operación y mientras siga sin comprobar su resultado. Esto incluye
   HTTP 408 y errores al leer una respuesta 2xx: no acreditan un rechazo definitivo.
6. Un intento clasificado failed conserva su fila sin replay automático y permite
   una apertura nueva. No se elimina ni transforma el intento histórico.

Las barreras del backend para evidencia, revocación, cierres, concurrencia y
empresa permanecen intactas. Las operaciones dependientes mantienen su turno
original. Los registros antiguos no se purgan ni se reparan automáticamente.

## Archivos

```text
apps/fulltech_app/lib/modules/cash/cash_repository.dart
apps/fulltech_app/test/modules/cash/cash_opening_connection_test.dart
apps/fulltech_app/test/modules/cash/cash_foreground_journal_test.dart
apps/fulltech_app/test/core/offline/recovery_owner_switch_test.dart
apps/fulltech_app/test/modules/cash/turn_current_no_session_test.dart
docs/PRODUCT_SPEC.md
docs/ARCHITECTURE.md
docs/audits/CASH_OPENING_CONNECTION_20261201.md
```

## Validación ejecutada

- `flutter analyze --no-pub`: PASS, sin incidencias (10,1 s), después de corregir
  el cliente HTTP real del test para usar un HttpOverrides válido del SDK.
- `flutter test --no-pub test/modules/cash/cash_opening_connection_test.dart test/modules/cash/cash_foreground_journal_test.dart --concurrency=1 --reporter expanded`:
  **52/52 PASS**. Incluye 24 casos nuevos y 28 regresiones de journal.
- En tres de esos casos se usa HTTP loopback real con Dio/HttpClient y SQLite
  reales: apertura confirmada, servidor que recibe el POST y pierde la respuesta,
  y conexión rechazada antes de una apertura offline autorizada. El servicio
  remoto es un fixture local, no NestJS productivo ni una emisión fiscal.
- El resto simula respuestas de API manteniendo el repositorio, la política
  sellada y SQLite reales. Cubre permisos caducados/de otro dispositivo/empresa,
  HTTP 401/403/503, TLS/cancelación, doble toque, cambio de propietario,
  aislamiento, recuperación y no duplicación.
- Regresión conjunta con `test/core/offline/recovery_owner_switch_test.dart`:
  **57/57 PASS**. El fixture ahora responde al GET read-only de salud y conserva
  todos los asserts de la apertura interrumpida bajo el propietario nuevo.
- Comprobación final con HTTP 408 y fallo de lectura 2xx:
  **59/59 PASS**; `flutter analyze --no-pub`: PASS, sin incidencias (9,5 s).
- Los 36 casos de backend de permisos, recuperación y cierre pasaron en la fase
  de auditoría; ese código no cambia en esta fase.
- Regresión backend en el nuevo worktree:
  `npm --workspace apps/api test -- --testPathPatterns='cash.*\.spec\.ts$'`:
  **278 suites, 3.219 pruebas PASS** (133,979 s). El patrón coincide con la ruta
  absoluta del worktree, que contiene `cash`, por lo que abarcó todas esas suites,
  no solo los archivos del dominio caja. Sin cambios del backend ni de Prisma.
- `flutter build windows --debug --no-pub`: **PASS** (210,4 s). Se reutilizó
  únicamente el archivo libmpv fijado, tras verificar el MD5 requerido por el
  paquete. Los avisos de CMake no impidieron compilar y no se cambiaron plugins.
  Es una compilación local debug: no es instalador ni release publicado.
- `flutter build web --release --no-pub`: **PASS** (135,2 s), build JavaScript
  local. El dry-run de Wasm avisa sobre dependencias existentes; no se desactiva
  el control ni se presenta como compilación Wasm aprobada.
- Suite completa sobre el código congelado en `5ea27cc`: **3.105 PASS, 10
  omisiones y 2 FAIL** de los diálogos de apertura. Su fixture no respondía a
  `/health`; se adaptó exclusivamente el simulador, sin retirar assertions.
  Las compilaciones anteriores usan el mismo código operativo final: ese arreglo
  posterior cambia solo el test. No se declara verde la pasada con dos fallos.
- Verificación final del árbol con los fixtures corregidos:
  `flutter analyze --no-pub`: **PASS**, sin incidencias (90,5 s).
- `flutter test --no-pub test/modules/cash test/core/offline test/modules/ventas/checkout_cash_recovery_test.dart --concurrency=1 --reporter expanded`:
  **402 PASS, 3 omisiones opt-in, cero fallos** (1 min 32 s). Incluye ambos
  diálogos corregidos, las pruebas HTTP reales y las regresiones de persistencia,
  propietario, apertura, cierre y cobro. La repetición completa final se exige en
  GitHub Actions antes del GO productivo; el PR se publica inicialmente en borrador.

La primera suite completa encontró ese fixture sin respuesta de salud. Se
detuvo exclusivamente esa ejecución local, se corrigió el fixture, se ejecutaron
las 57 pruebas cercanas y se inició una nueva suite completa. No se considera
verde aquella ejecución interrumpida.
Antes de congelar el código en `5ea27cc` se detuvo también la siguiente pasada
para incorporar esos dos casos límite. Ninguna de las pasadas detenidas se
presenta como suite completa aprobada.

Primeros controles: se corrigieron cuatro avisos de llaves del analizador. Una
primera prueba de replay consultaba el resultado antes de finalizar el worker
asíncrono; se corrigió su sincronización y la última ejecución pasó. No se
eliminaron casos, no se relajaron comprobaciones financieras y no se ocultaron
los intentos fallidos de validación.

## Publicación y pendientes

El ajuste requiere actualizar PWA y clientes instalados que lo usen. Un deploy
del backend no sustituye el código de Windows 1.0.8+152. No se genera ni publica
un instalador oficial en esta fase. El equipo real de LANOTABAR no se ha usado
para una nueva apertura de prueba ni se han modificado sus incidencias.
La PWA conserva su apertura online sin journal financiero durable. No se añade
modo offline web ni se afirma haber probado persistencia nativa desde Chrome.

El propietario autorizó publicar únicamente
`integration/cash-opening-20261201` y abrir el PR hacia `production-main`, después
de las pruebas y compilaciones. Se mantiene GO local para revisión y **NO-GO de
despliegue** hasta cerrar los controles completos del PR, merge manual y preparación
de los clientes que se vayan a distribuir. No hay autorización para merge/deploy
automáticos ni para modificar producción.

## Evidencias locales

```text
C:/t/cash-opening-scoped-frozen-20261201.log
C:/t/cash-opening-analyze-frozen-20261201.log
C:/t/cash-opening-backend-cash-20261201.log
C:/t/cash-opening-windows-debug-20261201.log
C:/t/cash-opening-web-release-20261201.log
C:/t/cash-opening-verified-full-suite-20261201.log (pasada completa con dos fixtures fallidos)
C:/t/cash-opening-final-analyze-20261201.log
C:/t/cash-opening-final-regression-20261201.log (402 PASS)
```
