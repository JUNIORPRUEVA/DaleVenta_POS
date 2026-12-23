# Renovación de licencia sin cierre de sesión — 23/12/2026

> Estado actualizado: **GO para revisión e integración local**, después de corregir los tres hallazgos de la auditoría adversarial. La pasada final aprobó 236 pruebas Flutter, 32 de backend, análisis y compilación web. Véase [el cierre con evidencias](license-renewal-adversarial-20261223.md). No se publicó ni desplegó este candidato.

Base: `c34c7d79e`, rama `agent/license-audit-preview-20261223`.

## Problema y cambio

La fotografía del cliente correspondía a `LicensePurchaseOverlay` en el builder global de `MyApp`. La consulta periódica y los eventos realtime solicitaban un logout cuando la licencia dejaba de ser utilizable; `AuthController` borraba los tokens y aparecía la compra por WhatsApp por encima del flujo nuevo de Planes.

Se retiró ese componente. Las consultas y los eventos realtime actualizan el proveedor de licencia existente. Un error HTTP comercial de licencia notifica esa misma actualización mediante un stream de `AuthSessionEvents`, sin notificar cambios de identidad ni reconstruir Dio. La consulta `/license` no vuelve a generar la misma señal si falla, evitando ciclos de consultas. La ruta heredada `reason: license_expired` se convierte también en una actualización, para que no vuelva a borrar tokens desde otro caller.

Los errores de autenticación reales mantienen el refresco y cierre de sesión existentes. Los rechazos de ventas no se reenvían automáticamente. El backend, su política de licencia y sus restricciones de operaciones no cambiaron.

## Comportamiento esperado

- Demo terminada: pantalla existente de demo finalizada → catálogo → pago por transferencia.
- Plan vencido: pantalla existente de plan vencido → pago, orden, datos bancarios y comprobante.
- Suspensión: pantalla existente de suspensión; pagar si hay deuda identificada o soporte según el motivo.
- Comprobante recibido: permanece el estado de revisión; no se inventa una activación ni se solicita otro comprobante automáticamente.
- Identidad inválida: continúa cerrándose la sesión; la continuidad comercial no concede autenticación.

## Validación local

- Primera pasada: 90 pruebas PASS de interceptor, arranque global y Planes.
- Regresión ampliada: `flutter test --no-pub test/core/auth test/core/license test/core/debug/license_purchase_overlay_test.dart test/features/plans test/widget_test.dart --reporter expanded`: **186 PASS**. Incluye autenticación offline, identidad/empresa, credenciales rechazadas, envío de comprobante, renovación y reactivación.
- `flutter analyze --no-pub`: **sin incidencias**. La primera ejecución señaló un `unused_result` en el nuevo polling; se corrigió antes de la pasada final.
- `flutter build web --debug --no-pub --no-wasm-dry-run --target lib/main.dart --base-href /app-corregida/ --output .uat/license-preview/app-corregida`: **PASS**, incluida una recompilación final después de revisar el diff.
- Política backend sin cambios: `npm --workspace apps/api test -- --runInBand --runTestsByPath src/license/license.access.policy.spec.ts src/license/license-access.interceptor.spec.ts`: **15 PASS**, dos suites. Se ejecutó en `C:/t/fp-guardian-openai-20261216`, con la misma base y los archivos de licencia sin cambios, donde ya estaban instaladas las dependencias. El primer intento en `C:/t/fp-mobile157` no pudo iniciar Jest por dependencias ausentes.
- La regresión del arranque global utiliza `MyApp`, el proveedor real de licencia y el bus real de actualización: pasar de ACTIVE a TRIAL_EXPIRED/EXPIRED muestra las pantallas existentes, bloquea el botón de venta de la prueba y permite navegar al destino de planes/pago sin el overlay antiguo.
- Las vistas previas locales existentes de demo, vencimiento y pago muestran los mismos componentes reutilizados por la corrección; sus datos son ficticios. No se realizó un pago real.

## Segunda verificación profunda

Se amplió la revisión al arranque con la licencia ya vencida, no solo al vencimiento dentro de una sesión. Se reprodujeron y corrigieron tres casos adicionales:

1. Una respuesta antigua `BLOCKED`, sin `access`, no mostraba el gate de suspensión. El modelo reconoce ahora el estado explícito y el gate usa esa misma interpretación.
2. Una respuesta `EXPIRED`, sin fecha ni `access`, no mostraba el vencimiento. El estado explícito ya muestra el aviso y la pantalla declara que la fecha no está disponible; no inventa la fecha actual.
3. El arranque esperaba `/settings`, que el backend rechaza con la licencia restringida. Ahora una licencia restringida confirmada para la **misma empresa autenticada** permite llegar al gate/renovación sin confundirlo con autenticación fallida. La reactivación vuelve a consultar la configuración previamente rechazada. El listener de transición mantiene su historial fuera del proveedor derivado de bootstrap y también admite el contrato anterior sin `access`.

Pruebas nuevas negativas: no se acepta una licencia de otra empresa; no se oculta un fallo de configuración si la licencia es FULL; una respuesta temporal de red conserva el bloqueo ya conocido; solo el snapshot autorizado activo retira ese bloqueo.

Matriz con `MyApp`, proveedor de licencia y bus real: demo vencida, plan vencido, suspensión con deuda, suspensión administrativa y comprobante en revisión, tanto al iniciar vencido como al cambiar durante la sesión. Verifica texto, bloqueo del botón de venta y destino de navegación. La prueba de navegación de esta matriz usa destinos de prueba; las pruebas independientes de Planes cubren las pantallas reales de transferencia, recepción del comprobante y reactivación.

Evidencias adicionales ejecutadas: 24 pruebas de matriz/gate PASS; 10 pruebas finales de bootstrap PASS; 32 pruebas backend PASS (AuthService, JwtStrategy y políticas de licencia sin cambios). Las primeras dos regresiones de compatibilidad y las dos de bootstrap fallaron antes de la corrección y pasaron después. Se generaron capturas de prueba en 390/1280 con el árbol real de widgets; son evidencia estructural de test, no sustituyen aceptación en un dispositivo instalado ni validación de pagos productivos.

## Publicación pendiente

### Resultado de la última pasada

- `flutter analyze --no-pub`: **PASS, sin incidencias**.
- `flutter test --no-pub test/core/auth test/core/license test/core/debug/license_purchase_overlay_test.dart test/features/plans test/widget_test.dart --reporter expanded`: **204 PASS** sobre el código final.
- `flutter build web --debug --no-pub --no-wasm-dry-run --target lib/main.dart --base-href /app-corregida/ --output .uat/license-preview/app-corregida`: **PASS** sobre el código final.
- `npm --workspace apps/api test -- --runInBand --runTestsByPath src/auth/auth.service.spec.ts src/auth/jwt.strategy.spec.ts src/license/license.access.policy.spec.ts src/license/license-access.interceptor.spec.ts`: **32 PASS**, con los mismos archivos backend sin cambios en el worktree de dependencias indicado arriba.
- `git diff --check`: PASS. No se modificaron datos ni configuración productiva. Las pruebas locales no sustituyen aceptación de una instalación actualizada después de publicar.

### Archivos del cambio completo

Código: `apps/fulltech_app/lib/main.dart`, `lib/core/auth/auth_interceptor.dart`, `lib/core/auth/auth_session_events.dart`, `lib/core/auth/app_bootstrap_status.dart`, `lib/core/license/license_repository.dart`, `lib/features/plans/presentation/widgets/license_expiry_gate.dart`, `lib/features/plans/presentation/screens/license_expired_screen_v2.dart` (los paths `lib/` son relativos a `apps/fulltech_app`).

Pruebas: `apps/fulltech_app/test/core/auth/app_bootstrap_status_test.dart`, `test/core/auth/auth_interceptor_unauthorized_guard_test.dart`, `test/core/debug/license_purchase_overlay_test.dart`, `test/features/plans/license_expiry_gate_test.dart` (los paths `test/` son relativos a `apps/fulltech_app`). Este informe completa la lista. Los harnesses y capturas de auditoría permanecen ignorados en `.uat/` y no forman parte del producto.

No se modificó producción, ninguna licencia, cuenta bancaria, orden ni comprobante. No se hizo commit, push, merge, despliegue o publicación. La corrección necesita integración y actualización de los clientes instalados; un cambio de backend por sí solo no retira un componente de una app antigua.
