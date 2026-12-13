# Plan: coherencia de partidas fiscales y recuperación

Autorización del propietario: corregir los tres hallazgos de la revisión independiente y repetir la comprobación completa, sólo local. Worktree propio `C:/t/fp-fiscal-wire-20261212`, rama `agent/fiscal-wire-20261212`. El trabajo previo se conserva como baseline por archivo en `.uat/inherited-baseline`; no se edita el worktree de origen.

## Plan y aceptación

1. Compartir una representación fiscal de precio con hasta cuatro decimales, cantidad hasta dos y montos a centavos. Comparar el importe reproducido con el original; nunca modificar cantidad, total ni descuento para forzar la conciliación. Si no existe representación a esa precisión, devolver rechazo tipado y recuperable, sin efectos de venta.
2. Alanube utiliza ese precio representable. DOSA declara la partida bruta coherente con cantidad/precio y lleva el descuento al bloque documentado `descuentosORecargos`, agrupado por indicador tributario. Conservar cabeceras, tasas, documentos históricos, numeración, permisos y aislamiento de empresa.
3. Conservar el guard previo de cantidades que ya existe en SalesService; reforzar validación del documento y aviso en Flutter antes de crear el intento de cobro. Las ventas normales conservan sus reglas de cantidad.
4. Regresiones permanentes sobre el JSON final, E31/E32/E34, cantidades3/100, descuentos, tasas mixtas, cantidad1.234, límites de representación y rechazos sin pendientes falsos. Verificar que cantidad1 a23300/22000 permanece coherente.
5. Ejecutar análisis/build, pruebas cercanas, regresión backend/Flutter y PostgreSQL desechable. Revisar delta propio respecto del baseline; no publicar, emitir, migrar bases compartidas ni generar un release en esta fase.

Fuentes verificadas en esta sesión: documentación pública DOSA (`https://github.com/alapaix13/DosaInvoicecloud-Documentation`, sección descuentos: precio×cantidad bruto y descuentos por indicador); DGII, Formato e-CF V1.0 (cantidad dos decimales) e Informe Técnico e-CF V1.0 (precio unitario hasta cuatro). El esquema Alanube fijado en el repositorio se conserva sin relajarlo.

El guard API de cantidad ya estaba presente en el baseline y tiene pruebas; no se atribuye como corrección nueva. La prueba exploratoria anterior invocaba el adaptador directamente y no demostraba que POST /sales permitiera esa cantidad.

## Implementación completada

- `ecf-line-representation.ts`: cantidad hasta dos decimales, precio hasta cuatro, importe reproducido exactamente al centavo. Prueba vecinos de redondeo antes de rechazar; no inventa descuentos ni altera cantidades/importes.
- Alanube y DOSA usan esa misma representación. DOSA declara cada importe bruto y un ajuste por indicador tributario. La barrera verifica el producto cantidad/precio, los descuentos, las bases por tasa, la identidad y los totales; rechaza descuentos negativos, duplicados, excesivos o asignados a otra tasa.
- El descuento comercial permanece intacto en Sale. En nuevas ventas con snapshot inicial v1, su representación fiscal excluye ITBIS y conserva el precio fiscal original. Ejemplo:23300−1300=22000; precio fiscal original19745.76, descuento fiscal1101.69 e ITBIS3355.93. La venta comercial sigue conservando descuento1300. Los snapshots legados NULL mantienen su representación y no se reescriben históricos.
- `ecf-tax-summary.ts`: conserva el ITBIS total congelado y distribuye únicamente la diferencia de redondeo de un centavo ya permitida por el núcleo, sin ampliar tolerancias. Así las partes del impuesto y el total coinciden también en el JSON final.
- El guard API de cantidades de tres decimales ya existía en el baseline. Se refuerza el adaptador y la interfaz: aviso naranja, ticket editable y ninguna solicitud de cobro al detectar una cantidad fiscal no admitida. Ventas normales conservan la precisión de su unidad.
- Un precio no representable genera un rechazo HTTP400 después de revertir la transacción, reconocible también por clientes que desconocen el código nuevo. La clasificación nueva conserva esa evidencia sin un cobro incierto falso. No se liberan timeouts ni resultados externos desconocidos.
- La representación interna de precio de diez decimales se conserva para evitar cambios innecesarios en fingerprints; la precisión contractual se aplica únicamente al mapear la salida. Los documentos y solicitudes fiscales ya congelados no se reescriben.

## Evidencia final ejecutada

| Verificación | Resultado |
| --- | --- |
| `npm run api:build` | PASS (`.uat/wire-api-build-reviewed.log`) |
| `npm --workspace apps/api test` | 3419 PASS, 721 omitidas por gates (`.uat/wire-api-close.log`) |
| `python .uat/run_discount_regression.py` | 148 PASS, cuatro suites PostgreSQL real; puerto56712, nombre/owner/tmpfs verificados (`.uat/postgres-regression/`) |
| `python .uat/run_wire_http.py` | 46 PASS, tres suites HTTP real + JWT + PostgreSQL temporal; proveedor HTTP simulado local (`.uat/wire-http/http-regression.log`) |
| `flutter analyze --no-pub` | PASS, proyecto completo (`.uat/wire-flutter-analyze.log`) |
| Regresión Flutter ampliada | 929 PASS, 5 omitidas por condiciones de entorno (`.uat/wire-flutter-regression.log`) |
| Matriz permanente de documento final | 1722 combinaciones positivas, cantidades/precios/descuentos/ITBIS incluido-agregado/tasas0-16-18; integrada en los3419 tests |
| `flutter build web --release --no-pub --dart-define=API_BASE_URL=http://127.0.0.1:1 --dart-define=APP_ENV=local` | PASS, compilación local sin publicación; advertencias de dependencias para Wasm, build JavaScript correcto (`.uat/wire-web-build.log`) |
| Visual/funcional del aviso | Widgets reales a1280×900 y390×844; capturas inspeccionadas en `.uat/quantity-visual/` |
| Sondeo independiente sobre el build final | 7 documentos coherentes y 2 rechazos controlados; ventas fuente intactas (`.uat/fiscal-final-probe.json`) |
| `git diff --check` | PASS |
| Revalidación posterior a revisión del delta | 48 PASS, salida financiera y barrera (`.uat/wire-after-diff.log`) |

Regresión Flutter ejecutada desde `apps/fulltech_app`:

```text
flutter test --no-pub test/core/tax test/core/auth test/modules/cotizaciones test/modules/ventas test/features/price_lists test/core/offline test/core/printing/ecf_thermal_item_readability_test.dart test/core/printing/thermal_80_fiscal_footer_test.dart test/modules/documentos/factura_cotizacion_descuentos_test.dart --concurrency=1 --reporter expanded
```

PostgreSQL comprueba ventas E31/E32 con cantidades3/100, descuentos0/5, un único comprobante al reintentar y cero envíos externos. El precio imposible revierte venta, caja, inventario, documento y numeración; corregirlo permite cobrar con la misma identidad. También comprueba el caso real multítem con descuento2250 y total22000, y preservación de históricos. Tres regresiones adicionales de salida cubren descuento de artículo junto con descuento general, y precio original de mayoreo, sin inflar el precio fiscal ni cambiar el importe comercial.

Las 721 omisiones generales no se presentan como ejecutadas:148 PostgreSQL y46 HTTP se ejecutaron expresamente fuera de los gates generales. Las cinco omisiones Flutter conservan los requisitos opt-in existentes. No se tocó producción.

## Fallos intermedios conservados y corregidos

- La primera matriz sobreestimó su número de casos. Se amplió a1722 escenarios; las comprobaciones monetarias no se redujeron.
- Dos fixtures esperaban una partida DOSA neta sin declarar descuento. Se ajustaron al contrato publicado y se añadieron aserciones del bloque de ajustes y de la barrera.
- Los dos nuevos widgets inicialmente dejaban seleccionado Normal. Se preparó explícitamente la empresa sin esa excepción para probar E32. Ambas variantes pasaron y luego pasó la regresión completa.
- El fixture antiguo de redondeo usaba cantidad0.333, incompatible con el contrato. Ahora prueba0.33×3.03; una prueba separada conserva el histórico0.333 y verifica su rechazo de preparación sin modificarlo.
- La comprobación del descuento fiscal incluido esperaba el descuento comercial bruto. Se mantienen ambos controles: venta comercial2250 y documento fiscal1906.77 para el vector multítem, sin inflar los precios originales.
- Una generación Prisma coincidió con Jest y encontró EPERM por DLL retenida. Se ejecutaron secuencialmente y finalizaron correctamente.
- La primera ejecución HTTP comenzó en la raíz y no encontró el esquema Prisma. Se corrigió sólo el directorio del launcher a `apps/api`; los46 casos se repitieron sin cambiar sus aserciones y pasaron.

## Alcance, compatibilidad y límites

El origen `C:/t/fp-ecf-discounts-20261212` conserva los71 archivos del snapshot inicial sin modificaciones de esta tarea. El delta propio se identifica contra ese baseline, no se atribuye trabajo ajeno. Incluye código, pruebas y actualización de los documentos canónicos; el listado exacto está en `.uat/own-changed-files.json`.

No hay una migración nueva de este delta. La migración heredada `20261212170000_sale_initial_request_snapshot` sigue pendiente de un futuro despliegue compartido controlado y debe preceder al backend nuevo. Los clientes instalados/productivos no han recibido este código. No reutilizar el instalador156 publicado; una publicación posterior requiere otra versión, integración y controles.

Las partidas con más de dos decimales o sin representación exacta a cuatro decimales se rechazan con instrucciones; no se corrigen alterando el importe. Los documentos históricos incoherentes y los resultados externos desconocidos mantienen revisión protegida. No se emitió ante DOSA/DGII, no se imprimió físicamente ni se creó commit/push/PR/release en esta tarea.

**GO local para revisión/integración de estos casos corregidos y verificados. NO-GO para afirmar despliegue o aceptación fiscal productiva.** La aprobación local es acotada a la evidencia anterior y no garantiza ausencia absoluta de futuros defectos.
