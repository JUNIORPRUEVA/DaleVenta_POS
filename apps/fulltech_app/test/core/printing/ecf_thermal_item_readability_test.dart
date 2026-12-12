import 'dart:io';

import 'package:daleventa_pos/core/printing/esc_pos/fullpos_esc_pos_receipt_renderer.dart';
import 'package:daleventa_pos/core/printing/esc_pos/thermal_receipt_view_model.dart';
import 'package:daleventa_pos/core/printing/html/html_thermal_receipt_pdf_renderer.dart';
import 'package:daleventa_pos/core/printing/html/html_thermal_receipt_renderer.dart';
import 'package:daleventa_pos/core/printing/models/company_info.dart';
import 'package:daleventa_pos/core/printing/models/ticket_data.dart';
import 'package:daleventa_pos/features/ecf/ecf_print_document.dart';
import 'package:daleventa_pos/modules/ventas/sales_models.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
// ignore: depend_on_referenced_packages
import 'package:syncfusion_flutter_pdf/pdf.dart' as pdf;

import 'ecf_print_representation_test.dart' as fixtures;

const productName = 'Sistema de 4 camaras hiklook audio y color completo';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => initializeDateFormatting('es_DO'));

  ThermalReceiptViewModel thermal() => ThermalReceiptViewModel.fromTicketData(
    data: TicketData.fromSale(
      SaleModel.fromJson({
        'id': 'synthetic-readability',
        'saleDate': '2026-11-13T12:00:00Z',
        'totalSold': 118,
        'taxableBase': 100,
        'taxAmount': 18,
        'fiscalTaxEnabled': true,
        'fiscalVoucherType': 'E31',
        'items': [
          {
            'id': 'synthetic-item',
            'productNameSnapshot': productName,
            'qty': 1,
            'priceSoldUnit': 100,
            'subtotalSold': 118,
            'taxableBase': 100,
            'taxAmount': 18,
            'taxExempt': false,
            'unitNameSnapshot': 'Unidad',
            'unitSymbolSnapshot': 'u',
          },
        ],
      }),
      ecf: fixtures.fiscal(),
    ),
    company: const CompanyInfo(name: 'EMPRESA DEMOSTRACION SRL'),
  );

  test(
    'fiscal description and quantity are clean; unit remains outside table',
    () {
      final receipt = thermal();
      expect(receipt.items.single.name, productName);
      expect(receipt.items.single.qtyText, '1');
      expect(receipt.unitLegend, 'Unidad de medida: u');
      expect(receipt.items.single.taxAmount, 18);
      expect(receipt.taxAmount, 18);
      expect(receipt.total, 118);
      final ordinary = ThermalReceiptViewModel.fromTicketData(
        data: TicketData.fromSale(fixtures.sale(voucherType: 'NORMAL')),
        company: const CompanyInfo(name: 'DEMO'),
      );
      expect(ordinary.unitLegend, isNull);
      expect(ordinary.items.single.qtyText, '1');
    },
  );

  test('document reprints separate unit codes and preserve exempt markers', () {
    final data = TicketData.fromEcf(
      const EcfPrintDocument(
        documentId: 'synthetic-reprint',
        documentType: 'E31',
        label: 'E31',
        encf: 'E310000000001',
        environment: 'SANDBOX',
        state: 'PENDING',
        issueDate: '2026-11-13',
        total: '100',
        subtotal: '100',
        issuerName: 'DEMO',
        issuerRnc: '101000001',
        taxableBase: '0',
        exemptAmount: '100',
        itbisAmount: '0',
        discountAmount: '0',
        lines: [
          EcfPrintLine(
            name: productName,
            quantity: 1,
            unitPrice: 100,
            total: 100,
            taxableBase: 0,
            exemptAmount: 100,
            taxAmount: 0,
            discount: 0,
            taxExempt: true,
            unitOfMeasure: 'UNIT',
          ),
        ],
      ),
    );
    expect(data.items.single.name, 'E $productName');
    expect(data.items.single.unitLabel, 'u');
    expect(data.total, 100);
  });

  test('mixed units keep their item correspondence outside the table', () {
    final receipt = ThermalReceiptViewModel.fromTicketData(
      data: TicketData(
        ticketNumber: 'synthetic-mixed',
        dateTime: DateTime(2026, 11, 13),
        total: 118,
        ecf: fixtures.fiscal(),
        items: const [
          TicketItemData(
            name: 'Producto A',
            qty: 1,
            unitPrice: 59,
            total: 59,
            unitLabel: 'u',
          ),
          TicketItemData(
            name: 'Producto B',
            qty: 2,
            unitPrice: 29.5,
            total: 59,
            unitLabel: 'kg',
          ),
        ],
      ),
      company: const CompanyInfo(name: 'DEMO'),
    );
    expect(receipt.unitLegend, 'Unidades por ítem: 1: u · 2: kg');
    expect(receipt.items.map((item) => item.qtyText), ['1', '2']);
  });

  for (final width in [58.0, 80.0]) {
    test(
      'thermal ${width.toInt()}mm prints ITBIS only in totals in HTML, RAW and PDF',
      () async {
        final receipt = thermal();
        final html = HtmlThermalReceiptRenderer(
          paperWidthMm: width,
        ).render(receipt);
        expect(RegExp('ITBIS').allMatches(html).length, 1);
        expect(html, isNot(contains('(Unidad)')));
        expect(html.toUpperCase(), contains(productName.toUpperCase()));
        expect(
          html.indexOf('Unidad de medida'),
          greaterThan(html.indexOf('</table>')),
        );
        final renderer = FullPosEscPosReceiptRenderer(
          profile: width == 80
              ? ThermalPrinterProfile.mm80()
              : ThermalPrinterProfile.mm58(),
        );
        final lines = renderer.previewLines(receipt).join('\n');
        expect(RegExp('ITBIS').allMatches(lines).length, 1);
        expect(lines, isNot(contains('ITBIS:')));
        expect(lines, isNot(contains('(Unidad)')));
        expect(lines, contains('Unidad de medida: u'));
        expect(await renderer.render(receipt), isNotEmpty);
        final bytes = await HtmlThermalReceiptPdfRenderer(
          paperWidthMm: width,
        ).render(receipt);
        final document = pdf.PdfDocument(inputBytes: bytes);
        final text = pdf.PdfTextExtractor(
          document,
        ).extractText().replaceAll(RegExp(r'\s+'), ' ');
        expect(RegExp('ITBIS').allMatches(text).length, 1);
        expect(text.toUpperCase(), contains(productName.toUpperCase()));
        expect(text, isNot(contains('(Unidad)')));
        expect(text, contains('Unidad de medida: u'));
        expect(text, contains('S9Qvrj'));
        expect(text, contains('118.00'));
        final productLines = pdf.PdfTextExtractor(document)
            .extractTextLines()
            .where((line) => line.text.toUpperCase().contains('SISTEMA'));
        expect(productLines, isNotEmpty);
        for (final line in productLines) {
          expect(line.fontSize, greaterThanOrEqualTo(width == 80 ? 9 : 7.8));
        }
        document.dispose();
        final target = Platform.environment['FULLPOS_ECF_PRINT_QA'];
        if (target != null) {
          await Directory(target).create(recursive: true);
          await File(
            '$target/readable-${width.toInt()}.pdf',
          ).writeAsBytes(bytes);
        }
      },
    );
  }
}
