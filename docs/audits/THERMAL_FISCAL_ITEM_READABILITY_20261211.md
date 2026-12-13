# Ticket fiscal: descripción legible e ITBIS en totales

Fecha: 2026-12-11. Rama: `agent/ticket-vacio-hotfix-20261211`. PR #73.

## Evidencia y causa

La fotografía del propietario muestra `(Unidad)` dentro del nombre, una línea
`ITBIS:` por artículo y un nombre encogido hasta resultar ilegible.
`TicketData.fromSale` y `TicketData.fromEcf` incorporaban la unidad a la descripción.
El PDF de 80 mm aplicaba `FittedBox(scaleDown)` a todo ese texto. PDF y RAW
agregaban además el ITBIS del artículo; HTML también lo hacía en 58 mm.

## Corrección mínima

- La tabla conserva cantidad, ítem, precio y total. La descripción fiscal puede
  ocupar varias líneas con letra de tamaño estable, sin reducirse para caber.
- ITBIS aparece una vez en el resumen, sin modificar ningún importe o cálculo.
- Tras la prueba del propietario se retiró también la leyenda de unidad debajo
  de la tabla. La unidad permanece asociada al artículo en los datos, sin
  mostrarse en el ticket térmico. Se conserva la marca E para artículos exentos.
- El camino RAW usa la fuente A para el nombre electrónico. Los caminos PDF,
  HTML y RAW comparten la separación entre descripción y unidad.
- No se cambian el PDF A4, el documento fiscal guardado, las autorizaciones,
  numeraciones, QR, firma ni código de seguridad.

Referencia consultada durante la primera propuesta: DGII, CA3432 (formato de
comprobantes). La primera propuesta conservaba una leyenda impresa. El propietario
solicitó retirarla expresamente tras probarla. Esta edición de presentación no
constituye una validación normativa de la representación impresa:
https://ayuda.dgii.gov.do/conversations/facturacin/ca3432-qu-formato-deben-tener-las-facturas-emitidas-con-nmeros-de-comprobantes-fiscales/5f3c176b8cd858ce879cdf8e

## Verificación

- `flutter analyze --no-pub`: PASS, sin incidencias.
- `flutter test --no-pub test/core/printing test/features/ecf/ecf_document_print_test.dart --concurrency=1 --reporter compact`:
  PASS, 254 pruebas.
- `flutter test --no-pub test/core/printing/ecf_thermal_item_readability_test.dart --concurrency=1 --reporter expanded`:
  PASS, cinco pruebas, incluyendo unidades mixtas y fuente mínima de 9 pt en 80 mm y 7.8 pt en 58 mm.
- `flutter build windows --release --no-pub`: PASS, 90.3 s.
  Esta compilación precede a la retirada final de la leyenda.
- Retirada final de la leyenda: 11 pruebas específicas PASS; hot reload en la
  aplicación Windows abierta confirmado mediante `app.restart`, código 0.
- Se actualizaron las expectativas del test fiscal anterior: exigía deliberadamente
  ITBIS por artículo. Ahora exige una aparición en PDF y ninguna línea `ITBIS:`
  en RAW, conservando las comprobaciones fiscales y de límites del papel.
- Fallos intermedios del test nuevo: nombre de factory incorrecto, dato exento
  ausente en la muestra y comparación sensible a mayúsculas. Se corrigieron las
  muestras/llamadas sin relajar la comprobación del nombre completo ni de impuestos.
- Muestras ficticias generadas por los renderizadores reales en
  `.uat/thermal-readability/readable-58.pdf` y `readable-80.pdf` (ignoradas por Git).
  Renderizadas con PyMuPDF e inspeccionadas visualmente: sin recortes de producto,
  impuestos sólo en totales, sello y cierre completos. No son emisiones externas.

## Límites de aprobación

La foto recibida corresponde a la versión anterior. La prueba en papel de esta
corrección queda pendiente del propietario. No se emitió ninguna factura real,
no hubo despliegue ni escritura productiva. Mantener NO-GO de publicación hasta
terminar controles del PR y comprobación física de esta versión.
