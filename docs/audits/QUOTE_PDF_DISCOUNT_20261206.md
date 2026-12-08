# Cotización PDF: descuento e ITBIS incluido

## Alcance y causa

Corrección local autorizada por el propietario. Rama aislada
`agent/quote-pdf-discount-20261206`, desde `3e3467478`, conservando el PR #68.
Sin producción, migraciones, modificación de documentos ni emisión fiscal.

El PDF infería el descuento mediante subtotal de precios menos base imponible y
monto exento. Con ITBIS incluido esa diferencia contiene también el impuesto.
En el caso reportado: 26.500 − 21.186,44 = 5.313,56, que suma el descuento real
de 1.500 al ITBIS incluido de 3.813,56. El PDF recalculaba además las líneas sin
snapshots usando ese descuento equivocado, aunque el total del documento se
tomaba del snapshot correcto: 25.000.

## Corrección mínima

Se utiliza `globalDiscountAmount`, que ya guardan la pantalla y el backend.
Para snapshots antiguos sin descuento general positivo, se conserva el respaldo
del descuento fiscal registrado menos los descuentos por producto. Nunca se
infiere un descuento restando importes con y sin impuestos.

Se conserva el calculador fiscal compartido, los snapshots de base/ITBIS/total,
los precios y descuentos de producto y el comportamiento de los documentos sin
impuestos. No cambian modelos, contratos API, cálculo del cobro o datos guardados.

Una fixture existente tenía `globalDiscountAmount=700` pese a declarar 500 de
producto y 200 de general. Se corrigió a 200 conforme al contrato real del
backend (que guarda el general separado); sus expectativas de 500/200/700 no
se redujeron. Se agregó además un caso explícito de snapshot antiguo cuyo
descuento combinado registrado es 700 y no trae general.

## Evidencias

- Antes de corregir el servicio: las dos regresiones nuevas fallaron, detectando
  descuento 5.313,56 en el caso reportado y descuento 180 en otro caso sin descuento.
- Después: la primera ejecución focalizada aprobó 15 pruebas.
- PDF real generado con ocho productos ficticios, cantidades e importes del caso:
  subtotal 26.500, descuento 1.500, base 21.186,44, ITBIS 3.813,56 y total 25.000.
  Primera línea 2.358,49; suma de líneas 25.000. Se extrajo el texto con PyMuPDF
  y se renderizó e inspeccionó una página completa, sin recortes.
- Archivos locales de evidencia: `C:/t/quote-pdf-before.log`,
  `C:/t/quote-pdf-after.log`, `C:/t/quote-pdf-corrected.pdf`,
  `C:/t/quote-pdf-corrected.png`.

Pruebas adicionales cubren ITBIS incluido sin descuento, incluido con descuentos
por producto y general, mezcla exenta/gravada, snapshots persistidos, agregado
y documento ordinario sin impuestos. No se presenta el ejemplo sintético como
una cotización real extraída de la base del cliente.

## Validación ampliada

- `flutter analyze`: PASS, sin incidencias (78,7 s).
- `flutter test --no-pub test/modules/cotizaciones test/core/tax --concurrency=4`:
  220 pruebas PASS, sin omisiones.
- `flutter test --no-pub test/modules/documentos/factura_cotizacion_descuentos_test.dart`:
  11 pruebas PASS; conserva descuentos de factura/cotización ordinarias.
- Extracción y aserciones sobre el PDF final: una página, importes correctos,
  ausencia del descuento incorrecto 5.313,56. Imagen final inspeccionada.
- Logs: `C:/t/quote-pdf-analyze.log`, `C:/t/quote-pdf-regression.log`,
  `C:/t/quote-pdf-documents-regression.log`.

- `flutter build web --release`: PASS (80,6 s, JavaScript). Advertencias de
  diagnóstico WASM y fuentes estándar existentes; no se afirma un build WASM.
- `git diff --check`: PASS. Se restauraron únicamente los tres registrantes
  Windows regenerados por Flutter, sin modificar código ajeno.

GO de corrección y validación local. Pendientes integración autorizada y entrega
del cliente actualizado; la app instalada aún no contiene esta corrección.
No hay commit, push, merge ni deploy de esta corrección.
