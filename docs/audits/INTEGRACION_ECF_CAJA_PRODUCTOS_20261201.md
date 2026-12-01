# Integración e-CF, caja y Productos — 01/12/2026

## Procedencia y preservación

- Destino solicitado: `production-main`, base remota verificada
  `59ce9bc23d9e5e69a3b0fb880b91ceb799a78acb`.
- Rama propia: `integration/ecf-caja-productos-20261201`.
- Worktree aislado: `C:/t/fp-integracion-20261201`.
- Se conservan íntegros, sin squash ni reescritura, estos commits:

| Commit | Trabajo |
| --- | --- |
| `9471e3c` | El menú respeta la desactivación de e-CF por empresa |
| `15df87f` | Ventana única de caja de 24 horas, pruebas y documentación |
| `0887e8b` | Reloj determinista de una prueba de licencia, sin cambiar el servicio |
| `620ed76` | Un solo acceso a Archivados en Productos |

El árbol de esos cuatro commits es
`8d028fea1a294a5254ef99066c54f3394a060827`. La comparación mediante
`git merge-tree --write-tree origin/production-main HEAD` no produjo conflictos.
El repositorio original tiene una referencia interna de checkpoint dañada:
se evitó modificarla utilizando un clon independiente y un bundle verificado.
No se sobrescribieron archivos de otros worktrees.

## Comportamiento y archivos

- e-CF: `app_navigation.dart` ya no usa elegibilidad de piloto para forzar el
  módulo cuando la empresa lo ha desactivado. Conserva la firma de los callers.
  Pruebas: `app_navigation_sections_test.dart` y
  `ecf_company_toggle_drawer_test.dart`.
- Caja: el alcance completo de sus archivos y regresiones está en
  [la auditoría de 24 horas](CASH_SHIFT_24H_20261201.md). La fecha comercial
  original se conserva; cruzar medianoche no vence un turno. A las 24 horas se
  bloquean operaciones nuevas y sigue disponible el cierre manual. Las
  operaciones pendientes se evalúan por su fecha de ocurrencia.
- Licencias: únicamente
  `apps/api/src/license/orders/license-provisional.service.spec.ts` fija el
  reloj de sus seis casos de reversión. No cambia licencias reales, vencimientos
  ni código del servicio.
- Productos: `inventory_module_pages.dart` elimina solo las tres líneas del
  segundo botón idéntico a Archivados. Se conserva el acceso y su permiso.

Son 27 archivos en los cuatro commits, más este informe de integración. Lista
exacta reproducible: `git diff --name-only 59ce9bc..620ed76`.
No hay cambios de esquema, migraciones, dependencias ni variables productivas.

## Validación de la versión integrada

- `npm ci --no-audit --no-fund`: PASS.
- `npm run api:build`: PASS.
- `npm --workspace apps/api run test:unit`: **278 suites, 3.219 pruebas PASS**.
- `npx prisma validate`: PASS con configuración de base local aislada.
- `npm test -- --runTestsByPath src/cash/cash-window-postgres.integration-spec.ts`,
  con `CASH_POSTGRES_TEST=true`: **3/3 PASS** contra PostgreSQL 16 local.
  Usa Prisma y CashService reales, empresas ficticias, concurrencia de cierre,
  expiración y aislamiento. No es una prueba externa ni productiva.
- `node scripts/release/sync_api_docker_lock.mjs --check`: PASS.
- Inventarios `audit:tenant-inventory` y `audit:endpoints`: ejecutados, 179 modelos
  y 461 rutas. Sus archivos generados se excluyen del cambio; no sustituyen las
  pruebas de autorización.
- `git diff --check origin/production-main...HEAD`: PASS.
- `flutter test --no-pub --concurrency=1 --reporter expanded`: **3.082 PASS,
  10 omisiones, cero fallos** (14 min 37 s). Las omisiones incluyen fixtures
  UAT opt-in y la prueba de navegador, que se comprueba por separado. No se
  atribuye aprobación funcional a los escenarios omitidos.
- `flutter analyze --no-pub`: **PASS, sin incidencias** (145 s).
- `flutter test --no-pub --platform chrome test/features/settings/printer_settings_web_test.dart --reporter expanded`:
  **BLOQUEADA en este equipo**. Permaneció en `loading`, sin llegar a ejecutar el
  caso. El host de Chrome y el servidor HTTP local respondían, pero no hubo
  resultado de prueba. Se interrumpió y se detuvieron únicamente sus procesos
  locales huérfanos. No se cambia código para ocultarlo ni se cuenta como PASS.
  El job `flutter-regression` ejecuta este mismo caso en Chrome/Linux; revisar su
  resultado antes de retirar el borrador.

Los builds web release y Windows debug del mismo código, la revisión de
Productos (92 pruebas), las regresiones fiscales/caja (232 pruebas) y las
incidencias históricas de entorno constan en la auditoría de origen. No se
presenta un build debug como instalador oficial.

El primer reintento de PostgreSQL de esta integración no conectó porque el
comando supuso un usuario configurado en el contenedor. Se corrigió el comando
para usar su usuario local predeterminado y puerto loopback verificado. La
ejecución final pasó; no se modificó el código para ocultar el fallo.

## Límites y siguiente paso

El fallo histórico de licencia dependiente del reloj está resuelto en tests y
la suite unitaria completa ya pasa. La otra incidencia de apertura online con
evidencia offline sigue separada y no debe darse por corregida por este PR.
Se requiere comprobar ese flujo antes de autorizar un GO productivo global.

El cliente Windows antiguo conserva su validación local por medianoche. Un
deploy del backend no actualiza ese ejecutable. La distribución de clientes se
debe coordinar aparte; aquí no se genera ni publica un instalador.

El propietario autorizó publicar únicamente la rama de integración y abrir el
PR. No autorizó un merge ni un deploy automáticos en esta fase. No se accedió
ni modificó producción, datos, licencias, numeraciones, credenciales o servicios.
No se necesitan migraciones para este cambio.

**Estado:** preparado para revisión; NO-GO de despliegue hasta cerrar controles,
la comprobación de navegador y los pendientes anteriores. El PR se abre en
borrador. La ejecución local no demuestra que el incidente productivo de
LANOTABAR esté resuelto ni sustituye una comprobación funcional de su apertura.

Evidencias locales de esta integración:

```text
C:/t/fullpos-integrated-api-tests-20261201.log
C:/t/fullpos-integrated-api-build-20261201.log
C:/t/fullpos-integrated-prisma-20261201.log
C:/t/fullpos-integrated-postgres-20261201.log (primer intento fallido de conexión)
C:/t/fullpos-integrated-postgres-final-20261201.log (3/3 PASS)
C:/t/fullpos-integrated-flutter-20261201.log
C:/t/fullpos-integrated-analyze-20261201.log
C:/t/fullpos-integrated-chrome-20261201.log (bloqueo de carga)
```

## Inventario completo de archivos incluidos

```text
apps/api/src/cash/cash-operation-window.ts
apps/api/src/cash/cash-window-postgres.integration-spec.ts
apps/api/src/cash/cash.controller.ts
apps/api/src/cash/cash.operation-window.spec.ts
apps/api/src/cash/cash.service.spec.ts
apps/api/src/cash/cash.service.ts
apps/api/src/cash/cash.stale-session.spec.ts
apps/api/src/license/orders/license-provisional.service.spec.ts
apps/api/src/sales/sales.service.inventory-optional.spec.ts
apps/api/src/sales/sales.service.query-count.spec.ts
apps/api/src/sales/sales.service.quick-sale.spec.ts
apps/api/src/sales/sales.service.tenant.spec.ts
apps/api/src/sales/sales.service.uom.spec.ts
apps/fulltech_app/lib/core/widgets/app_navigation.dart
apps/fulltech_app/lib/features/products/ui/inventory_module_pages.dart
apps/fulltech_app/lib/modules/cash/cash_box_screen.dart
apps/fulltech_app/lib/modules/cash/cash_models.dart
apps/fulltech_app/lib/modules/cash/cash_providers.dart
apps/fulltech_app/lib/modules/cash/cash_turn_menu_button.dart
apps/fulltech_app/test/core/widgets/app_navigation_sections_test.dart
apps/fulltech_app/test/features/account/ecf_company_toggle_drawer_test.dart
apps/fulltech_app/test/modules/cash/cash_operation_window_test.dart
apps/fulltech_app/test/modules/cash/turn_current_no_session_test.dart
apps/fulltech_app/test/modules/cotizaciones/billing_ecf_selector_visible_test.dart
apps/fulltech_app/test/modules/ventas/checkout_cash_recovery_test.dart
docs/PRODUCT_SPEC.md
docs/audits/CASH_SHIFT_24H_20261201.md
docs/audits/INTEGRACION_ECF_CAJA_PRODUCTOS_20261201.md
```
