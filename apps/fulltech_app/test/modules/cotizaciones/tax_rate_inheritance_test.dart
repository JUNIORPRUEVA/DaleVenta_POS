import 'package:flutter_test/flutter_test.dart';
import 'package:daleventa_pos/modules/cotizaciones/cotizacion_models.dart';
import 'package:daleventa_pos/modules/cotizaciones/utils/cotizacion_pdf_service.dart';

void main() {
  const legacy = CotizacionItem(
    productId: 'manual',
    nombre: 'Partida',
    imageUrl: null,
    qty: 1,
    unitPrice: 100,
  );
  test(
    'legacy zero retains inheritance while a marked zero remains explicit',
    () {
      expect(legacy.inheritsTaxRate, true);
      expect(legacy.effectiveTaxRate, null);
      expect(CotizacionItem.fromMap(legacy.toMap()).taxRateInherited, null);
      expect(legacy.toCreateDto().containsKey('taxRate'), false);
      final zero = legacy.copyWith(taxRateInherited: false);
      expect(zero.effectiveTaxRate, 0);
      expect(zero.toCreateDto()['taxRate'], 0);
      expect(CotizacionItem.fromMap(zero.toMap()).effectiveTaxRate, 0);
      expect(zero.copyWith(taxRateInherited: true).effectiveTaxRate, null);
      expect(legacy.copyWith(taxRate: .18).effectiveTaxRate, .18);
    },
  );
  test('API presence separates explicit zero and inherited absent rate', () {
    final input = legacy.toCreateDto();
    expect(CotizacionItem.fromApi(input).inheritsTaxRate, true);
    final zero = CotizacionItem.fromApi({...input, 'taxRate': '0.00'});
    expect(zero.taxRateInherited, false);
    expect(zero.effectiveTaxRate, 0);
    expect(CotizacionItem.fromMap(zero.toMap()).toCreateDto()['taxRate'], 0);
  });
  test('quotation PDF fallback never taxes an explicit zero rate', () {
    final quote = CotizacionModel(
      id: 'synthetic',
      createdAt: DateTime(2026),
      customerId: null,
      customerName: 'Sintético',
      customerPhone: null,
      note: '',
      includeItbis: false,
      itbisRate: .18,
      fiscalTaxEnabled: true,
      fiscalPriceMode: 'TAX_ADDED',
      exemptAmount: 100,
      totalSnapshot: 100,
      items: [
        legacy.copyWith(
          taxRateInherited: false,
          taxTreatment: 'TAXABLE',
          taxPriceMode: 'TAX_ADDED',
        ),
      ],
    );
    final pdf = buildCotizacionPdfViewData(cotizacion: quote);
    expect(pdf.lines.single.total, 100);
    expect(pdf.lines.single.taxAmount, 0);
    expect(pdf.lines.single.exemptAmount, 100);
    expect(pdf.totals.total, 100);
  });
}
