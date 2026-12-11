# Venta rápida móvil y preparación de publicación — 11/12/2026

## Alcance y base

Parte de production-main cb8c26bd54321f299f52a6f6ff8b081c0b13e233,
merge del PR #71. Conserva las correcciones integradas de cobros, recuperación,
clasificación fiscal y tickets. No modifica API, Prisma ni datos productivos.

## Problema y resultado

El diálogo cerraba antes de validar los datos y después esperaba la liberación
de los controladores antes de incorporar la partida. Un dato inválido cerraba
el formulario sin agregar el producto, perdiendo la oportunidad de corregirlo.

En teléfonos nativos Android/iOS, el formulario ahora valida antes de cerrar,
conserva los datos y explica el problema dentro del diálogo. Agregar/Guardar y
la acción final del teclado usan el mismo camino. Una confirmación repetida no
cierra otra ruta ni acepta dos veces el mismo diálogo. La partida se incorpora
antes de limpiar los controladores; estos sobreviven a la transición de cierre.
Se rechazan cantidades/importes no finitos y costos explícitos inválidos.
El costo vacío sigue siendo opcional y precio cero mantiene su regla anterior.

El botón superior mantiene el relámpago existente con un + pequeño, sin texto,
y abre Venta rápida directamente. El tooltip conserva el nombre accesible.
Una guardia evita aperturas simultáneas. Se retira la entrada duplicada del
drawer del teléfono; el resto continúa accesible por la pestaña y el gesto
laterales. Escritorio/web mantienen su acceso previo a Acciones.

## Evidencia ejecutada

- Regresión de cotizaciones, ventas y caja: 700 PASS antes del ajuste final del
  acceso directo; log C:/t/fullpos-mobile-quick-sale-regression.log.
- Árbol final: flutter analyze --no-pub PASS sin incidencias (11.8 s).
- Árbol final: 30 PASS en mobile_quick_sale_submit_test.dart,
  mobile_sales_controls_test.dart, manual_fiscal_item_test.dart,
  billing_windows_shortcuts_source_test.dart y
  billing_windows_shortcuts_scope_test.dart. Log:
  C:/t/fullpos-mobile-quick-icon-final-tests.log.
- Casos de botón/IME con TargetPlatform Android e iOS: datos inválidos retenidos,
  corrección posterior, confirmación única, cantidades/importes inválidos y
  conservación de clasificación PRODUCT/SERVICE e históricos desconocidos.
  Son pruebas de widgets/modelos, no emisiones fiscales ni ejecución en iPhone.
- Android 15 API 35 real en emulador: compilación debug 1.0.10+155, inspección
  de formulario con validación retenida, relámpago con +, apertura directa y
  drawer sin duplicación. No se agregaron partidas ni se cobraron ventas reales.
- Sesión de desarrollo mediante flutter attach y hot reload confirmado con
  código 0, sin reinstalación durante la adaptación final del icono.

## Publicación pendiente

### Cierre de la primera ejecución CI

La primera ejecución del PR #72 (48795891463) aprobó API, web pública,
actualizador y GitGuardian, pero falló en dos variantes Android/iOS de
billing_ecf_selector_visible_test.dart. El helper seguía pulsando el tooltip
anterior del relámpago (Acciones), que ahora abre Venta rápida; también esperaba
la fila duplicada ya retirada del panel. Se reprodujeron localmente ambos
fallos antes de corregir la prueba (0 aprobados, 2 fallidos).

La prueba ahora abre Acciones mediante MobileSalesEdgeHint, el acceso lateral
real que conserva el usuario. Mantiene la comprobación de carritos separados,
selector fiscal, turno, drawer, calculadora e IA; añade la comprobación del
acceso superior de Venta rápida y ausencia de su fila duplicada. No se omitió
ningún caso ni se alteró código productivo para esta corrección. La suite
completa billing_ecf_selector_visible_test.dart aprobó sus 21 casos localmente.
Evidencias: C:/t/fullpos-pr72-nav-before.log y C:/t/fullpos-pr72-nav-after.log.
Revalidación conjunta después de corregir el acceso: flutter analyze --no-pub
PASS sin incidencias (12.2 s) y 51 PASS en las seis suites de Venta rápida,
controles móviles, clasificación fiscal, atajos Windows y selector/tickets.
Logs: C:/t/fullpos-pr72-ci-fix-analyze.log y C:/t/fullpos-pr72-ci-fix-tests.log.

La lectura productiva del 11/12 confirma Windows estable 1.0.9 (153),
RUN_MIGRATIONS=false y ausencia de columna/índice/registro de la nueva migración.
El DTO desplegado no admite posTicketId y rechaza campos desconocidos. Por eso
no se debe publicar el cliente nuevo sobre la API antigua ni activar la API
nueva sin coordinar la actualización de los clientes que cobran. La preparación
local no aplicó migraciones, publicadores ni fuentes de EasyPanel.

Estos cambios necesitan su PR/CI y merge antes de generar los artefactos finales.
La compilación y aceptación nativas de iPhone siguen pendientes en Codemagic o
un dispositivo Apple; los widgets con TargetPlatform.iOS no las sustituyen.
La firma y numeración Android deben verificarse antes de AAB/APK productivos.
No se generó un instalador Windows, AAB o IPA productivo en esta revisión.

Las imágenes verificadas anteriormente corresponden al merge del PR #71.
Comprobar su procedencia frente al merge definitivo y reconstruir la PWA desde
ese commit; no presentar una imagen anterior como si contuviera estas ediciones.
La API no cambia en este PR, pero mantiene sus puertas productivas previas:
respaldo/autorización de la migración aditiva de identidad de ticket, publicador
global autorizado y coordinación de las apps instaladas que deben actualizarse.

Estado: implementación y vista previa Android verificadas. NO-GO de despliegue
o publicación de instaladores hasta cerrar las puertas productivas y nativas.
