# Continuidad de cobro tras recuperación

## Plan y alcance

Autorización: el usuario pide implementar continuidad sin que pendientes viejos
impidan vender. Se conserva la protección del mismo intento incierto: no se
elimina evidencia ni se permite un doble registro para ocultar una incertidumbre.
Ventas independientes siguen permitidas, incluso con contenido idéntico en otro
ticket. No se tocan datos ni configuración productiva.

Antes de preparar un cobro en un ticket con un intento local pendiente, se
comprobará únicamente su identidad vigente mediante el repositorio de revisión
existente. Si el servidor devuelve un cierre válido, se relee la revisión durable
y el cobro solicitado por el usuario recibe la siguiente identidad. Si no existe
prueba válida, no se crea otro cobro del mismo ticket. No se hace un barrido de
todos los pendientes en primer plano ni se reenvía el intento anterior.

Aceptación: mismo ticket continúa tras cierre válido sin esperar el temporizador;
datos de artículos/importe/fiscal se conservan; la solicitud cerrada nunca se
reenvía; incertidumbre/red/identidad incorrecta no crean otra venta; pendientes
ajenos o de otros tickets no bloquean; las pruebas previas siguen pasando.

Checkpoint: `.uat/checkout-recovery-baseline.json` y directorio homónimo, 140
archivos anteriores preservados.

## Implementación y revisión

- `apps/fulltech_app/lib/modules/ventas/data/ventas_repository.dart`: comprueba
  solo el diario propio del ticket/dispositivo/identidad vigentes; reutiliza la
  validación existente, revalida sesión y relee la revisión durable. Nunca usa un
  timeout como autorización para incrementar la identidad.
- `apps/fulltech_app/lib/core/offline/recovery_review_repository.dart`: entrada
  de comprobación para checkout, con receiveTimeout de cinco segundos por consulta
  y sin reintentos HTTP automáticos. Se preserva la firma pública `submit` usada
  por el publicador y por implementaciones de prueba. La vía de identidad original
  continúa cubriendo el cambio de diario online/offline.
- `apps/fulltech_app/test/modules/ventas/sale_attempt_durability_test.dart`:
  siete casos adicionales con SQLite real y fixtures HTTP: cierre técnico,
  retirada administrativa, estado abierto, prueba incorrecta, timeout, respuesta
  de otro usuario y venta registrada. Comprobación de checkout real E31, reinicio
  SQLite, identidad exacta de revisión siguiente, artículos/importe/cliente fiscal
  conservados y venta independiente permitida en cada escenario.
- `docs/ARCHITECTURE.md`, `docs/PRODUCT_SPEC.md`, `docs/EXECUTION_STATE.md` y este
  informe documentan el alcance real y los pendientes de publicación.

La primera ejecución dirigida detectó dos expectativas incorrectas de la prueba:
`posAttemptRevision` es metadato local y no forma parte del DTO remoto. Se cambió
la expectativa para comprobar la clave remota exacta derivada de revisión1,
sin añadir un campo no admitido al backend. El análisis detectó además un override
de `submit` en la herramienta de previsualización: se mantuvo la firma pública
existente y se creó una entrada separada. Se corrigieron dos avisos de llaves.

## Validación ejecutada

Desde `apps/fulltech_app`, mediante el SDK Dart y snapshot oficial de Flutter:

```text
flutter analyze --no-pub
PASS: No issues found (13.4 s).

flutter test --no-pub test/modules/ventas/sale_attempt_durability_test.dart
  test/core/offline/recovery_review_repository_test.dart
  test/core/offline/recovery_review_publisher_test.dart --concurrency=1 --reporter expanded
PASS: 105 pruebas. .uat/checkout-continuity-directed-final.log

flutter test --no-pub test/core/offline test/modules/cash
  test/modules/ventas/checkout_cash_recovery_test.dart
  test/modules/ventas/sale_attempt_durability_test.dart
  test/modules/ventas/sale_outcome_classification_test.dart
  test/features/offline --concurrency=1 --reporter expanded
PASS: 565 pruebas; cinco omitidas condicionadas. .uat/checkout-continuity-regression.log

flutter test --no-pub test/modules/ventas/sale_attempt_durability_test.dart
  --concurrency=1 --reporter expanded
Revalidación final: 41 PASS tras la revisión del delta y conservación de la firma.

flutter build web --release --no-pub --dart-define=APP_ENV=local --dart-define=API_BASE_URL=http://127.0.0.1:1
Revalidación final PASS: compilación JavaScript, 74.8 s.

git diff --check
PASS.
```

Los procesos propios de análisis sin salida se detuvieron y se volvió a ejecutar; la salida
directa terminó sin incidencias. No se mataron procesos del usuario. No se cambió
backend/esquema en esta fase ni se ejecutó un instalador. Las cinco omisiones no
cuentan como comprobaciones realizadas. No cambió el diseño de pantallas.

## Límites de aceptación

La continuidad de un ticket cerrado y las ventas independientes están comprobadas
localmente. No se autoriza repetir el mismo cobro de resultado incierto; tampoco
se evaden cierres de caja, licencias, permisos o requisitos fiscales. El cierre
técnico sigue dependiendo de su flag, antigüedad servidor y prueba válida.
Sin despliegue y clientes compatibles no se declara resuelto un caso productivo.
Los pendientes reales de Sarah y Café no se consultaron ni se modificaron.

## Dictamen

GO local para esta continuidad de checkout. NO-GO para declarar desplegado o
resuelto un cliente productivo sin la publicación coordinada y su aceptación.
Siete rutas modificadas en esta fase;134 archivos heredados sin cambios.
Inventario y hashes: `.uat/checkout-recovery-inventory.json`.
La compilación JS emite avisos de incompatibilidades Wasm de dependencias ya
existentes: no es una compilación Wasm ni una prueba de instalación Windows.
