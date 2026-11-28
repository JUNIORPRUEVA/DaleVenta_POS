# Inventario de publicación — 28/11/2026

Alcance: trabajo reciente del video/ticket de FullPOS y navegación/Cobro del otro chat de CRM. Otros chats confirmados detenidos. Se usan worktrees propios y no se reescribe historial.

Actualización: el propietario informó que unió accidentalmente el PR #60. La rama `agent/corregir-merge-ticket-20261128` retira esa implementación experimental y recupera el código de impresión anterior; el trabajo sigue conservado en `b65979e`. La tabla siguiente describe el inventario histórico, no una autorización de despliegue del ticket experimental.

| Trabajo | Conservación y publicación | Estado |
| --- | --- | --- |
| Tutorial de bienvenida FullPOS | df1922f, rama agent/ecf-welcome-video-20261128, PR FullPOS #59 hacia production-main | API compilada; 19 pruebas aprobadas; CI pendiente al consultar |
| Encabezado, subtotal y tabla térmica | b65979e, rama agent/fiscal-subtotal-20261128, PR FullPOS #60 | Borrador; 270 pruebas y análisis aprobados; NO-GO fiscal |
| Navegación y Cobro CRM del otro chat | d69025a, 60e7501, d941b97, 9c939eb, 3726fb5 conservados sin reescritura; e6e7a23 añade revisión; PR CRM #11 hacia master | 443 pruebas aprobadas; 6 omisiones intencionales; 7 avisos informativos anteriores |
| Seis archivos UI/PWA de APPYRA IA todavía modificados en el checkout antiguo | Comparados contra 8410203: diferencia vacía; 8410203 es ancestro de origin/main | Ya integrados; no duplicar |
| Puente de licencias histórico | Worktree limpio C:/t/bridge-total-20261127, commit 1d64545 | Conservado localmente; NO está contenido en una rama remota tras fetch; no publicado en esta entrega |
| Checkouts antiguos FullPOS, AI y puente | Se conservan intactos; contienen diferencias históricas, documentación y archivos locales | No se incluyen ciegamente; no se afirma que todo archivo antiguo esté publicado |

## Video y acceso

El MP4 final se conserva fuera de Git y está subido al almacenamiento R2. El PR #59 permite entregar un enlace temporal HTTPS usando la configuración preparada del backend. El cliente existente ya consume `videoUrl`; este cambio aislado no exige recompilar la PWA. Falta aprobar/mergear el PR, verificar los controles del merge y preparar/publicar la imagen correspondiente antes del despliegue manual. Todavía no se presenta como video disponible en producción.

## Archivos del ticket (PR #60)

- apps/fulltech_app/lib/core/printing/esc_pos/fullpos_esc_pos_receipt_renderer.dart
- apps/fulltech_app/lib/core/printing/esc_pos/thermal_receipt_view_model.dart
- apps/fulltech_app/lib/core/printing/html/html_thermal_receipt_pdf_renderer.dart
- apps/fulltech_app/lib/core/printing/html/html_thermal_receipt_renderer.dart
- apps/fulltech_app/lib/core/printing/invoice_letter_pdf.dart
- apps/fulltech_app/lib/core/printing/models/ticket_builder.dart
- apps/fulltech_app/lib/core/printing/models/ticket_data.dart
- apps/fulltech_app/lib/core/printing/models/ticket_renderer.dart
- apps/fulltech_app/lib/core/printing/models/receipt_subtotal.dart
- apps/fulltech_app/lib/modules/ventas/utils/sales_pdf_service.dart
- apps/fulltech_app/test/core/printing/thermal_80_layout_test.dart
- apps/fulltech_app/test/core/printing/receipt_subtotal_test.dart
- docs/DESIGN_SYSTEM.md
- docs/ecf/REVISION_TICKET_PENDIENTE_20261128.md
- Este inventario.

## Archivos del tutorial (PR #59)

- apps/api/.env.example (solo nombre de configuración de ejemplo)
- apps/api/src/ecf/dgii/ecf-preparation-metadata.service.ts
- apps/api/src/ecf/dgii/ecf-preparation-metadata.service.spec.ts
- apps/api/src/ecf/ecf.module.ts
- docs/ecf/VIDEO_BIENVENIDA_20261128.md

## Archivos CRM (PR #11)

- app/lib/features/ajustes/ajustes_screen.dart
- app/lib/features/cobros/cobros_evidence_block.dart
- app/lib/features/cobros/cobros_screen.dart
- app/lib/features/common/crm_ui.dart
- app/lib/features/common/remote_view.dart
- app/lib/features/compartir/compartir_screen.dart
- app/lib/features/perfil/perfil_screen.dart
- app/lib/features/shell/crm_navigation.dart
- app/lib/features/shell/crm_shell.dart
- app/lib/features/usuarios/usuarios_screen.dart
- app/test/account_settings_layout_test.dart
- app/test/cobros_screen_test.dart
- app/test/features/shell/crm_navigation_test.dart
- app/test/features/shell/crm_notifications_shell_test.dart
- app/test/responsive_design_test.dart
- docs/implementation/CRM_COBRO_COMPACTO_20261128.txt
- docs/implementation/CRM_NAVIGATION_20261128.txt
- docs/implementation/CRM_PUBLICACION_REVISION_20261128.md

## Límites

No se incluyen claves, .env reales, respaldos, datos empresariales, binarios ni videos en Git. No se ha hecho merge, deploy, reinicio ni migración. La publicación del tutorial, el ticket y el CRM son decisiones independientes. El borrador del ticket no debe desplegarse mientras siga la observación fiscal.
