# Protección de planes, extras y versiones por instalación

## Alcance autorizado

Implementación local en ramas propias desde production-main y master. Sin push,
merge, cambios productivos, emisión externa ni despliegue.

## Criterios

- El derecho efectivo es catálogo más excepciones administrativas vigentes.
- Conceder e-CF a Básico no cambia su precio, plan, vencimiento ni certificación.
  Incluye el derecho a los impuestos necesarios; el cliente activa el módulo.
- Un código de plan desconocido falla cerrado; se conserva la compatibilidad
  explícita de empresas sin plan y del período de prueba existente.
- Activación y uso deben comprobar derechos; apagar y consultar históricos
  siguen permitidos. La recuperación de resultados fiscales inciertos no se borra.
- Reactivar almacenes respeta cupos y concurrencia igual que crearlos.
- La sección de dispositivos muestra metadatos reportados por clientes, con fecha,
  sin afirmar que un equipo desconectado conserve esa versión o esté en línea.

## Plan de trabajo

1. Reutilizar LicenseEntitlementsService y los extras existentes del CRM.
2. Cerrar rutas alternativas de activación y las entradas operativas.
3. Cubrir cambios de plan, excepciones vencidas, cupos e idempotencia.
4. Mostrar permisos efectivos y versiones reportadas sin duplicar modelos.
5. Probar autorización, tenant, concurrencia y compatibilidad en local; revisar
   diferencias, analizar, compilar y validar vistas móviles y de escritorio.

## Cupo confirmado por el propietario

Cuenta E31/E32 y también E34 productivos aceptados y pendientes reservados.
No cuenta TEST ni reintentos del mismo documento. Los pendientes de meses
anteriores retienen su reserva hasta resolución; un resultado incierto no la
libera. Un rechazo final o cancelación local libera la reserva. El mes se calcula
en República Dominicana. Una concesión e-CF sobre Básico, cuyo cupo es NULL,
mantiene ese cupo sin límite explícito; no se inventa un límite para el extra.
## Resultado de la implementación local

Fecha: 2026-12-03. No se hicieron commits, push, PR, merge, deploy, reinicios,
migraciones productivas ni modificaciones de empresas productivas.

- FullPOS: C:/t/fp-plan-guard-20261203, rama
  agent/plan-entitlements-devices-20261203, base
  02027f37533f5f4dddd3a0163cebfe007d653ef4.
- CRM: C:/t/crm-plan-guard-20261203, rama
  agent/plan-entitlements-devices-final-20261203, base master
  440cddfa9c553bd07b0642578247cdbd88408b63.
  Los tres commits nuevos del remoto afectaban marketing/CI, sin solapamiento
  con estos cambios. Las pruebas del puente del CRM se repitieron tras actualizar
  la base. Los worktrees originales no se editaron.

## Problemas encontrados y correcciones

1. Los interruptores guardados y algunas rutas alternativas permitían activar o
   usar funciones sin comprobar el derecho efectivo del plan. Se reutiliza el
   servicio central de derechos: catálogo más extras vigentes. Hay comprobaciones
   de admisión, del servicio y de la transacción donde corresponde; se incluyen
   e-CF, impuestos, listas de precios, unidades y múltiples almacenes.
2. Un plan asignado cuyo código no existe en catálogo recibía compatibilidad
   heredada. Ahora falla cerrado. Empresas sin código asignado conservan el
  comportamiento anterior, conforme a la decisión confirmada del propietario.
3. El cambio de plan podía apagar el indicador antiguo sin apagar la configuración
   real de e-CF. Ahora desactiva el módulo real si no hay derecho, conservando
   certificados, autorizaciones, rangos, contadores e históricos.
4. Los extras vencidos no podían concederse nuevamente de forma controlada.
   Se permite una nueva concesión explícita; no se reviven otros extras vencidos.
   Se mantienen motivo, control de versión, idempotencia y auditoría existentes.
5. Se reserva el cupo mensual productivo E31/E32/E34 bajo bloqueo por empresa,
   antes de crear un nuevo documento. Reintentos idempotentes no consumen otro.
   La recuperación de envíos inciertos sigue permitida; no se duplican emisiones
   para eludir el cupo. Se conserva el resto de las barreras fiscales.
6. La reactivación de almacenes podía eludir el límite. Se verifica bajo bloqueo
   transaccional, incluyendo dos reactivaciones simultáneas.
7. La deduplicación permanente de telemetría podía retener una versión antigua.
   La clave ahora distingue versión y ventana temporal. La sección de dispositivos
   muestra únicamente versiones reportadas realmente por el cliente.

## Uso desde CRM

Licencias → empresa → Editar licencia → Funciones adicionales de esta empresa →
Facturación electrónica → motivo → confirmar.

Conceder el extra no cambia plan, precio ni vencimiento y no sustituye
certificación ni autorizaciones fiscales. e-CF incluye el derecho a impuestos,
sin activar por sí solo el módulo. Un extra e-CF sobre un plan con cupo NULL no
recibe un cupo inventado.

Licencias → empresa → Actividad del sistema → Dispositivos y versiones.

Esta sección muestra la última información disponible en la ventana de actividad
de 30 días (máximo 50 instalaciones), con plataforma, versión reportada y fecha.
No garantiza inventario permanente ni presencia en línea; clientes antiguos o
sin telemetría pueden no aparecer o no reportar versión.

## Validación ejecutada

| Área | Comando / ejecución | Resultado |
| --- | --- | --- |
| FullPOS API | npm run api:build | PASS: Prisma generate y TypeScript |
| FullPOS API | npm --workspace apps/api test -- --runInBand --watch=false | 281 suites, 3237 pruebas PASS; 61 suites / 625 pruebas omitidas por condiciones existentes |
| PostgreSQL: contratos existentes | test --runTestsByPath crm-license.integration-spec.ts, crm-license-fiscal-postgres.integration-spec.ts, company-activity.integration-spec.ts | 32 PASS |
| PostgreSQL: nueva protección | test --runTestsByPath src/license/plans/plan-enforcement.integration-spec.ts | 10 PASS |
| FullPOS Flutter | flutter analyze | Sin incidencias |
| FullPOS Flutter | flutter test --concurrency=4 | 3114 PASS, 10 omitidas |
| FullPOS Flutter | flutter build web --release | PASS; configuración de validación local |
| CRM Flutter | flutter analyze de los cuatro archivos de widgets/pruebas modificados | Sin incidencias |
| CRM Flutter | flutter test test/license_activity_panel_test.dart test/license_administration_test.dart test/licencias_actions_test.dart test/licencias_workspace_test.dart | 40 PASS |
| CRM backend | npm --prefix backend test (cinco suites de licencias) | 66 PASS |
| CRM backend sobre master actualizado | npm --prefix backend test -- tests/license-management.test.js tests/license-activity.test.js | 19 PASS |
| CRM Windows | flutter build windows --release --dart-define=APP_ENV=uat --dart-define=API_BASE_URL=http://127.0.0.1:56804 | PASS; ejecutable UAT local, no release publicado |
| Ambos repositorios | git diff --check | PASS |

Las suites PostgreSQL usaron exclusivamente el contenedor nuevo
fullpos-plan-guard-local-20261203, enlazado a 127.0.0.1:56711 y base
crm_license_fixture. Se aplicaron las migraciones existentes solo allí.
Los escenarios de aceptación fiscal son estados simulados en PostgreSQL local:
no se emitieron comprobantes ante DOSA/DGII. Los tests validan aislamiento de
empresa, extras y caducidad, cambio de plan, concurrencia de almacenes/cupos,
idempotencia, TEST, E34, resultados inciertos y mes dominicano de aceptación.

Las capturas son de widgets reales con respuestas de backend simuladas;
no equivalen a UAT completa en navegador o a clientes productivos.

Evidencias locales:
- C:/t/plan-backend-release-regression.log
- C:/t/plan-postgres-final.log
- C:/t/plan-postgres-acceptance.log
- C:/t/plan-fullpos-release-analyze.log
- C:/t/plan-full-flutter-final.log
- C:/t/plan-fullpos-web-build.log
- C:/t/crm-plan-all-final.log
- C:/t/crm-plan-unified-backend.log
- C:/t/crm-plan-latest-base.log
- C:/t/crm-plan-corrected-analyze.log
- C:/t/crm-plan-final-build.log
- C:/t/plan-ui-evidence/empresa-plan-sin-ecf-panel.png
- C:/t/crm-plan-guard-20261203/.local-integration/license-activity/visual/workspace-1366-light.png

## Límites y decisiones pendientes

- El propietario confirmó conservar temporalmente el acceso de empresas antiguas
  sin plan. El registro nuevo ahora asigna Básico desde el catálogo real, conserva
  sus siete días de prueba y no recibe la excepción heredada. Un catálogo ausente
  aborta el registro antes de crear empresa/usuario. No se alteran empresas actuales.
- El análisis completo del CRM mostró avisos informativos preexistentes; el
  análisis de los archivos modificados pasó. Flutter web no está configurado
  en este repositorio CRM; no se agregó otra plataforma como parte del cambio.
- No se validó esta candidata mediante una sesión completa en navegador, ni
  instalando clientes nativos finales con backend integrado. Los artefactos
  construidos apuntan a validación local y no deben desplegarse.
- Las omisiones de las suites generales no son pruebas aprobadas. Las suites
  PostgreSQL críticas para este cambio sí se ejecutaron separadamente.
- No hay cambios de esquema Prisma ni migraciones nuevas que publicar.

## Puente de licencias: comprobación de procedencia

Una inspección SSH de solo lectura confirmó que la imagen actualmente ejecutada
del puente soporta allowEcf, allowTaxes y el paso directo de activity (incluido
devices). No requiere cambios para este contrato aditivo.

Imagen actual observada:
ghcr.io/juniorprueva/fullpos-license-bridge@sha256:3098f9e4811cd8845b6c684e93d880835879ad5f0dba9457a6039c46ccc669be
Revision observada: ae86ba994efa5bbbf0066223c4e3a8da919130e9.

El remoto origin/main del repositorio antiguo del puente sigue en afa4230 y no
incluye esas rutas. Es una discrepancia preexistente entre la fuente antigua y
la imagen en ejecución. No redeplegar ese puente desde ese main antiguo; se
dejó intacto y fuera de esta implementación.

## Inventario completo de archivos modificados

### FullPOS

- apps/fulltech_app/test/core/app_update/app_update_controller_test.dart
- apps/api/src/auth/auth.service.ts
- apps/api/src/auth/auth-registration-plan.spec.ts
- apps/api/src/cotizaciones/cotizaciones.service.ts
- apps/api/src/ecf/documents/ecf-checkout-access.spec.ts
- apps/api/src/ecf/documents/ecf-checkout-access.ts
- apps/api/src/ecf/documents/ecf-document-idempotency.service.spec.ts
- apps/api/src/ecf/documents/ecf-document-idempotency.service.ts
- apps/api/src/ecf/documents/ecf-pos-readiness.spec.ts
- apps/api/src/ecf/documents/ecf-preparation.service.ts
- apps/api/src/ecf/ecf.service.spec.ts
- apps/api/src/ecf/ecf.service.ts
- apps/api/src/ecf/provider/dosa/dosa-emission-dispatch.service.ts
- apps/api/src/license/company-activity.service.ts
- apps/api/src/license/crm-license-administration.ts
- apps/api/src/license/crm-license.service.ts
- apps/api/src/license/license-active-protection.spec.ts
- apps/api/src/license/license-integration-compatibility.spec.ts
- apps/api/src/license/license.controller.ts
- apps/api/src/license/license.module.ts
- apps/api/src/license/license.service.ts
- apps/api/src/license/orders/license-activation.service.ts
- apps/api/src/license/plans/license-entitlements.service.spec.ts
- apps/api/src/license/plans/license-entitlements.service.ts
- apps/api/src/price-lists/price-lists.service.ts
- apps/api/src/products/products.service.ts
- apps/api/src/sales/sales.service.inventory-optional.spec.ts
- apps/api/src/sales/sales.service.query-count.spec.ts
- apps/api/src/sales/sales.service.ts
- apps/api/src/settings/settings.service.spec.ts
- apps/api/src/settings/settings.service.ts
- apps/api/src/tax/tax.service.tenant.spec.ts
- apps/api/src/tax/tax.service.ts
- apps/api/src/usage-telemetry/usage-telemetry.service.spec.ts
- apps/api/src/usage-telemetry/usage-telemetry.service.ts
- apps/api/src/warehouses/warehouses.service.ts
- apps/fulltech_app/lib/core/license/license_repository.dart
- apps/fulltech_app/lib/features/account/account_menu_screens.dart
- apps/fulltech_app/test/features/account/account_settings_navigation_test.dart
- apps/fulltech_app/test/features/account/ecf_company_toggle_drawer_test.dart
- apps/fulltech_app/test/features/account/settings_notifications_visual_qa_test.dart
- docs/ARCHITECTURE.md
- docs/PRODUCT_SPEC.md
- apps/api/src/license/plans/commercial-feature.interceptor.spec.ts
- apps/api/src/license/plans/commercial-feature.interceptor.ts
- apps/api/src/license/plans/plan-enforcement.integration-spec.ts
- apps/fulltech_app/test/core/license/license_entitlements_repository_test.dart
- docs/audits/PLAN_ENTITLEMENTS_DEVICES_20261203.md

### CRM

- app/lib/features/licencias/license_activity_panel.dart
- app/lib/features/licencias/license_command_dialog.dart
- app/test/license_activity_panel_test.dart
- app/test/license_administration_test.dart
- backend/tests/license-activity.test.js
- backend/tests/license-management.test.js

## Dictamen

Pruebas locales de la implementación: PASS en el alcance ejecutado.
NO-GO para producción: revisión funcional integrada pendiente y cambios todavía
locales sin publicar. La política de empresas sin plan ya fue confirmada. No se declara
funcionamiento al 100% ni autorización de despliegue.

### Validación adicional de la política confirmada

- Registro/contratos de auth/derechos: 27 pruebas aprobadas, log
  C:/t/plan-new-registration-tests.log.
- PostgreSQL local: 11 pruebas aprobadas (las 10 anteriores más registro real con
  aprovisionamiento local y conservación exacta de una empresa sin plan), log
  C:/t/plan-registration-postgres.log. Login simulado para evitar sesión externa.
- El catálogo inicial es una dependencia explícita: no se inventan derechos
  cuando falta. La prueba es gratuita temporal; no se genera un cobro automático.
- También se rechaza el registro si Básico está inactivo. La repetición general
  del backend aprobó 3240 pruebas (628 omitidas), log
  C:/t/plan-registration-full-regression.log; el último caso de catálogo inactivo
  se verificó en la ejecución focalizada posterior de 27 pruebas.
- Una compilación simultánea con Jest encontró EPERM al reemplazar la DLL de
  Prisma en Windows. Se repite secuencialmente después de terminar Jest; no se
  modificó Prisma ni se redujeron las comprobaciones. La repetición secuencial de
  npm run api:build terminó con código 0 (Prisma generate y TypeScript), log
  C:/t/plan-registration-build.log.

### Actualizaciones: Guardian interno sin controles para el cliente

Petición adicional del propietario: retirar del módulo de Actualizaciones las
menciones y el panel de Guardian. Se quitó su única inclusión en las pantallas
de features, junto con el import y espacio sobrante. No se editaron el arranque,
transporte, autoenrolamiento, almacenamiento ni endpoints de Guardian. El valor
predeterminado activo existente y las decisiones administrativas del CRM se
conservan; abrir Actualizaciones no cambia la configuración del monitoreo.

La prueba estrecha detectó un desbordamiento del botón en el encabezado del panel
de actualización. En móvil ahora se coloca debajo; escritorio conserva su lugar.
Se usó el tema real para la prueba. Tras corregirlo, 108 pruebas de actualizaciones
y Guardian pasaron, incluyendo 390/1366 px y ausencia de textos/interruptor de
monitoreo. Log: C:/t/guardian-updates-ui-tests.log. Análisis completo y focalizado
sin incidencias: C:/t/guardian-updates-analyze.log y
C:/t/guardian-updates-final-analyze.log.

Capturas de widgets con datos simulados inspeccionadas: C:/t/plan-ui-evidence/updates-390.png
y updates-1366.png. Confirman estructura y ausencia del panel; algunos glifos y
el texto del botón se rasterizan como bloques en el motor de pruebas, por lo que
no se presentan como una comprobación visual nativa de esos glifos. No hubo sesión
de producción ni actualización instalada para esta verificación.

flutter build web --release: PASS (90.8 s), log
C:/t/guardian-updates-web-build.log. Artefacto de validación local, sin publicación.
