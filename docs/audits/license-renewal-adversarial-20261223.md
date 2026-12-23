# Auditoría adversarial de renovación — 23/12/2026

> Estado final: **GO para revisión e integración local**. Los tres hallazgos fueron corregidos y tienen regresiones permanentes. Pasada final: 236 pruebas Flutter y 32 de backend aprobadas, análisis limpio y compilación web correcta. Véase «Cierre de implementación». El NO-GO que sigue conserva el diagnóstico anterior. Publicación y aceptación de la instalación actualizada siguen pendientes.

## Veredicto

**NO-GO para cerrar o publicar el candidato.** Esta auditoría sustituye el visto bueno local anterior. No se modificó código de producto, backend, datos, licencias ni configuración productiva. Se añadieron únicamente documentación y un harness local ignorado en `.uat/` para reproducir los defectos.

Worktree: `C:/t/fp-license-audit-20261223`, rama `agent/license-audit-preview-20261223`, base `c34c7d79e`. Los cambios de implementación preexistentes se conservaron.

## HECHO 1 — Consulta de licencia sin identidad reactiva de cuenta/empresa

`apps/fulltech_app/lib/core/license/license_repository.dart:34` declara un FutureProvider persistente que depende del repositorio, el escenario de demostración y una señal de refresco. No depende de la identidad autenticada. `dioProvider` tampoco observa dicha identidad para reconstruir ese repositorio. El Gate consume directamente el resultado, sin comprobar su empresa.

Reproducción aislada con el provider real y un repositorio de lectura controlado: cargar licencia de empresa `a`, cambiar el estado autenticado a empresa `b`, esperar la cola de eventos y volver a leer. Resultado: **esperado `b`, obtenido `a`**.

Impacto: snapshot visual y decisión de pantalla potencialmente pertenecientes a una cuenta anterior hasta refrescar. La comprobación de empresa añadida al bootstrap evita aceptar ese snapshot para desbloquear un error de settings, pero no renueva el provider ni protege todos sus consumidores. El sondeo al iniciar una nueva sesión puede mitigar el caso; no constituye aislamiento del caché ni impide reutilización temporal o una respuesta anterior en curso. Esta prueba no demuestra acceso a datos de otro tenant en el servidor: el backend mantiene sus consultas autenticadas.

Recomendación: ligar los snapshots de licencia y datos privados de renovación a la identidad autenticada, descartar resultados de generaciones anteriores y comprobar explícitamente las transiciones de cuenta/empresa, incluyendo peticiones en curso. Revisar asimismo providers de órdenes/cotización, que no observan identidad; no se afirmó haber reproducido todos esos providers en esta pasada.

## HECHO 2 — Sondeo de ocho segundos puede impedir terminar una consulta válida

`apps/fulltech_app/lib/main.dart:323` programa comprobaciones cada ocho segundos. Cada `_checkLicenseNow` invalida incondicionalmente el provider (`main.dart:341`) y espera su futuro; no hay exclusión de una comprobación ya en curso. La consulta admite hasta dieciocho segundos (`license_repository.dart:51`).

Reproducción con tiempo virtual: respuestas exitosas de nueve segundos, cuatro invalidaciones a intervalos de ocho segundos. Hubo respuestas completadas del repositorio, pero **`licenseStatusProvider.hasValue == false`**. Las generaciones invalidadas no publican el resultado; mientras continúa la misma cadencia no se obtiene un primer snapshot estable.

Impacto: con conexión lenta, puede no aparecer el aviso correcto de vencimiento al arrancar o actualizar la sesión. El Gate devuelve el contenido cuando aún no hay licencia. Esto no elimina el control comercial del servidor ni demuestra un cobro autorizado por error; sí incumple el requisito de mostrar la renovación de forma fiable. Si existía un snapshot anterior puede permanecer desactualizado.

Recomendación: comprobación única en curso, programar el siguiente ciclo después de terminar y conservar solo el último resultado válido de la misma identidad. Probar latencias menores/mayores que ocho segundos, timeout, reconexión y cambios de cuenta en medio de una consulta.

## HECHO 3 — Fallo de instrucciones bancarias queda sin explicación accionable

`apps/fulltech_app/lib/features/plans/presentation/screens/payment_screen.dart:160` consume solo `paymentInstructionsProvider.valueOrNull`, perdiendo su estado de error. `_BancoCard` recibe `null` y omite los datos bancarios, mientras la pantalla conserva la acción de generar orden. No distingue carga, fallo y falta de configuración.

Reproducción con la pantalla real `PaymentScreen(planCode: 'pro', startPayment: true)`: licencia vencida, cotización válida, órdenes cargadas y error de instrucciones bancarias. La pantalla muestra `Generar orden para transferir`, pero no muestra ningún `ErrorBlock` de fallo/reintento de instrucciones.

Impacto: se llega al flujo correcto, pero el cliente puede encontrarse sin cuenta bancaria ni explicación del fallo. No se generó ninguna orden en la prueba; no se simuló un pago real.

Recomendación: estados explícitos para carga/error/configuración ausente, reintento de instrucciones y orientación a soporte cuando el servidor indique configuración incompleta. No inventar cuentas ni tratar una subida como pago confirmado.

## Comprobaciones ejecutadas

Desde `apps/fulltech_app`:

```text
flutter analyze --no-pub
PASS: No issues found (8.1 s).

flutter test --no-pub test/core/auth test/core/license test/core/routing test/core/debug/license_purchase_overlay_test.dart test/features/plans test/widget_test.dart --reporter expanded
PASS: 228 tests, 1 min 10 s.

flutter test --no-pub .uat/license_adversarial_audit_test.dart --reporter expanded
FAIL: 3 tests, correspondientes a los tres hallazgos anteriores.
```

Logs locales: `.uat/license-final-audit-analyze.log`, `.uat/license-final-audit-regression.log`, `.uat/license-adversarial-audit.log`. Harness: `.uat/license_adversarial_audit_test.dart`; no forma parte del producto ni se añade al control de versiones.

Backend sin cambios, comprobado desde `C:/t/fp-guardian-openai-20261216`, mismo código base para los archivos revisados y dependencias ya instaladas:

```text
npm --workspace apps/api test -- --runInBand --runTestsByPath src/auth/auth.service.spec.ts src/auth/jwt.strategy.spec.ts src/license/license.access.policy.spec.ts src/license/license-access.interceptor.spec.ts
PASS: 32 tests / 4 suites. Advertencia existente de deprecación ts-jest isolatedModules.
```

Se revisaron además el router real, permisos de acceso a Planes, bootstrap, contador de pantallas de planes, tratamiento de 401/403, retorno desde Planes, permisos del backend de órdenes/comprobantes y lista de rutas permitidas con licencia restringida. Las pruebas positivas cubren demo/mensualidad, suspensión, comprobante en revisión, estados antiguos, reactivación, navegación y autenticación. No equivalen a enumerar todos los estados posibles ni a aceptación de una instalación productiva actualizada.

## Para cerrar

Corregir los tres hallazgos, convertir las reproducciones en regresiones permanentes, comprobar el router real con respuestas retrasadas y cambios de sesión, repetir análisis/pruebas/compilación y aceptación visual del flujo de renovación. Hasta entonces no afirmar que quedó cerrado ni publicar este candidato. No se hizo commit, push, merge, release o despliegue.

## Cierre de implementación

La corrección posterior está autorizada por el propietario. Se mantuvieron todos los cambios anteriores del worktree y no se modificó producción.

1. `lib/core/license/renewal_session.dart` observa identidad autenticada, usuario y empresa. Cuando cambia cualquiera de ellos, retira el snapshot anterior antes de reconstruir la consulta; Riverpod descarta la generación anterior. Se aplica a licencia, órdenes, cotización, solicitud de mejora e instrucciones bancarias. No basta con cambiar el nombre visible de la empresa.
2. `refreshLicenseProvider` reutiliza una consulta en curso. El sondeo de MyApp y las señales realtime usan esa entrada; la señal comercial del interceptor tampoco invalida repetidamente una consulta pendiente. Las invalidaciones explícitas después de pagar siguen solicitando datos nuevos. No se reenvía un cobro ni se revoca la sesión por vencer el plan.
3. `PaymentScreen` distingue carga, error de instrucciones con reintento, cuenta sin configurar con soporte y datos disponibles. El reintento recupera la cuenta sin crear órdenes ni pagos en la prueba. En pantallas estrechas el historial usa un icono con tooltip: la validación a 390 px detectó un recorte de la acción anterior. Su prueba de navegación conserva el recorrido real hacia historial y regreso, usando el tooltip accesible.

Regresiones permanentes en `test/core/license/license_renewal_continuity_test.dart`: ocho casos. Incluyen cambio de empresa, cambio de usuario en la misma empresa para todos los providers privados anteriores, respuesta antigua en vuelo, licencia de la cuenta actual, respuestas de nueve segundos con comprobaciones cada ocho, error bancario y recuperación por Reintentar, carga/configuración ausente a 390 y 1280 px. Las ocho pasan. El harness inicial de auditoría se conserva como evidencia histórica; su invalidación manual incondicional fue sustituida por la entrada real `refreshLicenseProvider` en la regresión permanente.

Comprobación visual estructural: se renderizó la pantalla real de pago con fixtures locales a 390 y 1280 px, sin overflow en las pruebas finales. Se inspeccionaron ambas capturas con Vision. El aviso de cuenta sin configurar y el botón de soporte son legibles; algunos glifos/iconos del harness usan fallback de prueba, por lo que estas imágenes no sustituyen aceptación tipográfica nativa. Capturas ignoradas: `.uat/license-preview/closure-unconfigured-390.png` y `closure-unconfigured-1280.png`. No contienen datos de clientes.

Archivos de este cierre: `lib/core/license/renewal_session.dart`, `lib/core/license/license_repository.dart`, `lib/main.dart`, `lib/features/plans/data/plans_repository.dart`, `lib/features/plans/presentation/screens/payment_screen.dart`, `test/core/license/license_renewal_continuity_test.dart`, `test/features/plans/plans_sections_test.dart` (rutas relativas a `apps/fulltech_app`), este informe y el informe anterior de continuidad.

Verificaciones del cierre ya completadas:

```text
flutter analyze --no-pub
PASS: sin incidencias, 5.5 s.

flutter test --no-pub test/core/license/license_renewal_continuity_test.dart test/features/plans/plans_sections_test.dart --reporter expanded
PASS: 33 pruebas.

flutter build web --debug --no-pub --no-wasm-dry-run --target lib/main.dart --base-href /app-corregida/ --output .uat/license-preview/app-corregida
PASS: compilación de MyApp, 67.5 s.

flutter test --no-pub .uat/license_closure_visual_test.dart --plain-name "bank loading and unconfigured" --reporter expanded
PASS: 2 capturas de la pantalla real.

npm --workspace apps/api test -- --runInBand --runTestsByPath src/auth/auth.service.spec.ts src/auth/jwt.strategy.spec.ts src/license/license.access.policy.spec.ts src/license/license-access.interceptor.spec.ts
PASS: 32 pruebas / 4 suites; mismo worktree de dependencias mencionado arriba, backend sin cambios.
```

Incidencias intermedias corregidas: una advertencia de API obsoleta en el helper se resolvió usando `Ref` y callback tipado por el provider, sin suprimir el analizador; el fixture de cotización se alineó con su parámetro opcional real; el recorte estrecho se corrigió en PaymentScreen y la prueba de navegación se adaptó al icono conservando sus aserciones funcionales. No se debilitó autenticación ni aislamiento para pasar pruebas.

Última revalidación completa:

```text
flutter test --no-pub test/core/auth test/core/license test/core/routing test/core/debug/license_purchase_overlay_test.dart test/features/plans test/widget_test.dart --reporter expanded
PASS: 236 pruebas, 1 min 13 s. Exit code 0.

git diff --check
PASS.
```

Logs finales: `.uat/license-closure-regression.log`, `.uat/license-closure-analyze.log`, `.uat/license-closure-focused.log`, `.uat/license-closure-build.log`. Revisión final de diff: solo continuidad de licencia/renovación, tratamiento de datos bancarios, adaptación del historial estrecho y regresiones relacionadas. Los cambios anteriores de otros turnos permanecen intactos.

Los tres defectos reproducidos quedan cerrados en el código local. No se promete ausencia absoluta de fallos externos: red, configuración bancaria real y la instalación distribuida requieren su aceptación posterior. No hubo commit, push, merge, modificación de licencias, envío de comprobantes reales, cobros ni despliegue. El siguiente paso es revisión e integración antes de distribuir nuevas aplicaciones y PWA.

## Integración: preparación de artefactos de prueba

El propietario autorizó la integración a `production-main`. El PR #77 publicó el commit `231a48217375b99e309d9c8e2002f9af8dc9a54c`. CI aprobó backend, actualizador Windows, sitio público y secretos, pero Flutter completo terminó con 3418 pruebas aprobadas, 2 fallidas y 22 omitidas. Ambas fallidas pertenecen a `test/core/printing/thermal_80_minimal_totals_test.dart`: intentan escribir un PDF en `../../.uat/credit-ticket` sin crear antes la carpeta.

Se comprobó que el archivo tiene exactamente el mismo blob en el candidato y en `origin/production-main`: `bd1a456fc51068a7802cbbe83d5038921980d0f2`. No lo cambió el arreglo de licencias. La ejecución local con la carpeta ausente reprodujo los mismos dos `PathNotFoundException`; las otras diez pruebas de ese archivo aprobaron.

La corrección de integración prepara `output.parent` con `create(recursive: true)` antes de escribir el PDF. Es exclusivamente infraestructura de esa prueba: se conservan las doce pruebas, todas sus aserciones y el código productivo de impresión. No se crean carpetas ni documentos en producción. Se vuelve a validar el PR antes de integrar; el primer resultado rojo no se omite ni se trata como aprobado.

Validación local del ajuste: `flutter test --no-pub test/core/printing/thermal_80_minimal_totals_test.dart test/core/license/license_renewal_continuity_test.dart --reporter expanded` aprobó las 20 pruebas (12 de impresión y 8 de continuidad). El log está en `.uat/license-integration-fixture.log`.
