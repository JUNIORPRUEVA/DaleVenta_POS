# Comprobación final de recuperación automática — 2026-12-12

> Informe histórico de la primera fase. La limitación del cierre técnico a tres
> horas se trabaja en `RECOVERY_REQUEST_CLOSURE_PLAN_20261212.md` y su informe de
> comprobación posterior. Este texto conserva la evidencia original; no describe
> el estado final de la implementación posterior ni un despliegue productivo.

## Resultado y límite

Implementación local de confirmación automática de operaciones registradas:
verificada. El requisito completo de retirar automáticamente cualquier intento
sin venta después de tres horas continúa **NO-GO**. No se activó un temporizador
de eliminación ni se ocultaron casos inciertos. El paso del tiempo y un historial
sin coincidencias no acreditan ausencia de pago ni bloquean un POST atrasado.

No se modificó producción, no se procesaron cobros de Sarah y Café, no se generó
instalador ni se hizo commit, push, PR, migración compartida o despliegue.

## Hallazgos y correcciones

1. Un caso publicado antes del commit podía quedar OPEN después de retirarse el
   diario local. El servidor ahora revisa también esos casos persistidos. La app
   ejecuta el sondeo sin requerir entrar al Centro de recuperación.
2. La primera prueba PostgreSQL encontró87 confirmaciones de90: al desaparecer
   el cursor del conjunto OPEN, la paginación omitía una fila por página. Se
   sustituyó cursor/skip por comparación explícita de identidad. La misma prueba
   exige90 confirmaciones,90 eventos y ninguna venta/movimiento nuevo, y pasa.
3. La ausencia de una venta no comprobaba movimientos de caja relacionados.
   Ahora ese movimiento impide la falsa declaración NOT_PERFORMED, incluso en
   la decisión manual y su revalidación transaccional.
4. El usuario veía acciones de lote separadas. La pantalla tiene una sola acción
   que comprueba intentos locales y casos publicados de empresa. Respeta pausa,
   cancelación, cambio de cuenta y límites; nunca reenvía el cobro.
5. Se notifica a la fuente compartida de revisiones tras confirmar en segundo
   plano. La pantalla vuelve a leer el diario real al terminar una comprobación,
   sin conservar filas visuales resueltas. La prueba abre la pantalla, confirma
   sobre SQLite y comprueba «Todo en orden» sin pulsar actualizar.

La prueba inicial del lote de pantalla encontró una espera al obtener un futuro
de un proveedor que ya tenía datos. Se usa la instantánea cargada cuando existe;
se vuelve a validar cada registro en el servidor antes de confirmar. Se detiene
el indicador de trabajo antes de mostrar el resultado. Las comprobaciones finales
de90 casos en390px y1280px pasan. Un error de nulabilidad introducido durante esa
corrección también fue corregido y el análisis final quedó limpio.

## Comportamiento comprobado

- Solo la identidad original, empresa, actor, importe y turno coincidentes
  permiten confirmar. Un importe parecido o el mismo cliente no son suficiente.
- ADMIN revisa únicamente su empresa; otro usuario comprueba automáticamente
  solo sus propios casos. Las decisiones administrativas mantienen su restricción.
- Hasta25 casos por página; pausa local persistida por empresa/usuario; páginas
  siguientes a30 segundos y nueva pasada a5 minutos. El servidor limita por dueño
  a una pasada cada15 segundos. Se conserva Retry-After entre reinicios.
- Confirmaciones simultáneas producen un único evento por caso en PostgreSQL.
- La página completa se valida por empresa/usuario antes de adjuntar resultados
  locales; la actualización del diario conserva el compare-and-update previo.
- Casos inciertos, importes diferentes y movimientos huérfanos quedan protegidos.
  Un caso con tres días de antigüedad y sin venta no se declara pagado ni impagado.

## Validaciones ejecutadas

- `npm run api:build`: PASS; logs inicial y final en
  `.uat/recovery-auto-build.log` y `.uat/recovery-auto-build-final.log`.
- `npm --workspace apps/api test -- --runTestsByPath src/recovery/recovery-review.service.spec.ts src/cash/cash-opening-reconciliation.spec.ts src/cash/cash.recovery-regression.spec.ts src/sales/sale-attempt-reconciliation.service.spec.ts --runInBand`:
  58 PASS,4 suites. `.uat/recovery-auto-backend.log`.
- `python .uat/run_cash_batch_unit.py`:3459 PASS,735 omitidas condicionadas,
  297 suites PASS. `.uat/cash-batch-unit/backend-all.log`.
- `python .uat/run_recovery_auto.py`:4 PASS sobre PostgreSQL real aislado,
  con guardas de nombre, loopback, puerto, etiqueta de propiedad y tmpfs del
  contenedor. `.uat/recovery-auto-pg/recovery-auto-postgres.log`.
- `flutter analyze --no-pub`: sin incidencias, repetido al terminar.
  `.uat/recovery-auto-analyze-final.log`.
- `flutter test --no-pub test/core/offline test/modules/cash test/modules/ventas/sale_attempt_durability_test.dart test/modules/ventas/sale_outcome_classification_test.dart test/features/offline --concurrency=1 --reporter expanded`:
  513 PASS,5 omitidas condicionadas. `.uat/recovery-auto-regression.log`.
- Pruebas dirigidas finales de publicador, repositorio, pantalla y panel:
  67 PASS. `.uat/recovery-auto-final-directed.log`.
- Revalidación del repositorio tras añadir la aserción de notificación compartida:
  28 PASS. `.uat/recovery-auto-notification-final.log`.
- Compilación web local con APP_ENV=local y API_BASE_URL de loopback:
  PASS inicial y recompilación final PASS en74.5s,
  `.uat/recovery-auto-web-final.log`. No es un instalador
  ni una publicación. Los avisos de dry-run Wasm de dependencias no prueban
  compatibilidad Wasm; la compilación verificada es JavaScript.
- Inspección visual de capturas reales de los widget tests en390px y1280px:
  un solo botón de lote, lista agrupada y sin overflow observado.
- `git diff --check`: PASS.

Se utilizó el SDK Flutter instalado mediante su launcher Dart y package_config
del propio SDK. Las pruebas de interfaz usan SQLite real y respuestas HTTP de
fixtures; el servicio se prueba además con PostgreSQL real. No constituyen una
prueba sobre el equipo ni los pendientes reales de un cliente.

## Archivos de esta fase

- `apps/api/src/recovery/recovery-review.controller.ts`
- `apps/api/src/recovery/recovery-review.service.ts`
- `apps/api/src/recovery/recovery-review.service.spec.ts`
- `apps/api/src/recovery/recovery-auto-postgres.integration-spec.ts`
- `apps/fulltech_app/lib/core/offline/recovery_review_publisher.dart`
- `apps/fulltech_app/lib/core/offline/recovery_review_repository.dart`
- `apps/fulltech_app/lib/features/offline/recovery_reviews_panel.dart`
- `apps/fulltech_app/lib/features/offline/sale_attempt_recovery_screen.dart`
- `apps/fulltech_app/test/core/offline/recovery_review_publisher_test.dart`
- `apps/fulltech_app/test/core/offline/recovery_review_repository_test.dart`
- `apps/fulltech_app/test/features/offline/sale_attempt_recovery_screen_test.dart`
- `docs/ARCHITECTURE.md`
- `docs/PRODUCT_SPEC.md`
- `docs/EXECUTION_STATE.md`
- `docs/audits/RECOVERY_AUTOMATION_PLAN_20261212.md`
- Este informe.

El checkpoint inicial conserva128 rutas anteriores en
`.uat/recovery-auto-baseline`; el inventario de la fase está en
`.uat/recovery-auto-inventory.json`. No se descartaron los trabajos fiscales,
tickets, impresión, caja ni recuperación de las fases anteriores.

## Pendiente para autonomía total

Definir e implementar una prueba negativa durable del intento original y la
exclusión transaccional de solicitudes atrasadas, conservando los pagos externos
sin confirmar como obligaciones administrativas. Solo entonces se puede evaluar
una retirada automática a tres horas sin afirmar falsamente que no hubo pago.
Requiere pruebas específicas de solicitudes atrasadas, reinicios, concurrencia,
identidades antiguas y conservación de evidencia. Los casos sin prueba suficiente
siguen con la revisión administrativa existente. No se afirma «blindado al100%».
