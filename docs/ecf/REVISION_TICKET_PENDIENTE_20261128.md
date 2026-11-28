# Corrección del merge del ticket — 28/11/2026

El PR #60 se unió accidentalmente aunque estaba documentado como NO-GO. La corrección retira la implementación experimental de `b65979e` mediante un commit nuevo, sin reescribir ni borrar el historial.

## Alcance

- Restaura exactamente el código de impresión, sus pruebas y la sección de diseño al estado anterior al PR #60 (commit `d3bcf88`).
- Retira también la combinación experimental de subtotal y la tipografía nueva: siguen conservadas en `b65979e` y podrán revisarse después por separado.
- Conserva íntegros el tutorial de bienvenida del PR #59, los cambios anteriores de logo/QR y el inventario de publicación.
- No cambia API, Prisma, empresas, numeraciones, documentos históricos, variables ni producción.

El ticket electrónico de 80 mm recupera su detalle anterior, incluyendo ITBIS por artículo y el nombre completo con la unidad cuando procede. Esto corrige la regresión introducida por el merge; no constituye una nueva certificación fiscal.

No desplegar la versión que contiene el #60 sin esta corrección. El despliegue y la comprobación física siguen siendo pasos separados, bajo control del propietario.

## Verificación de la corrección

- Comparación contra `d3bcf88`: código de impresión, sales_pdf_service y diseño idénticos. Tutorial/API sin diferencias. Las pruebas del ticket se restauran y se fortalecen cuatro escenarios electrónicos con controles explícitos del ITBIS por artículo y unidad en PDF/ESC-POS.
- `flutter test --no-pub test/core/printing --reporter compact`: 243 pruebas aprobadas en la restauración inicial.
- `flutter test --no-pub test/core/printing/thermal_80_fiscal_footer_test.dart --reporter compact`: 6 pruebas aprobadas con las nuevas aserciones.
- `flutter analyze --no-pub lib/core/printing lib/modules/ventas/utils/sales_pdf_service.dart test/core/printing`: sin problemas; el archivo de regresión se analizó nuevamente después de editarlo, también sin problemas.
- PDF ficticio `restored-fiscal-signed.pdf` generado localmente y renderizado con PyMuPDF: se revisaron unidad, ITBIS por artículo, e-NCF, datos del emisor/receptor, firma, QR y totales. No se imprimió físicamente ni se emitió una factura real.
- `git diff --check` y comparación del tutorial: correctos.

El número de pruebas vuelve de 270 a 243 porque la corrección retira también las pruebas propias de la función experimental de combinación de subtotal; permanecen en el commit original, junto con su implementación. No se eliminan pruebas para ocultar un fallo.
