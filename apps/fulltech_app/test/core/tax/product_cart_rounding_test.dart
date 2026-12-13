import 'package:flutter_test/flutter_test.dart';
import 'package:daleventa_pos/core/tax/product_tax_preview_calculator.dart';

void main() {
  test('NO_TAX explícito y modo heredado mantienen bases distintas con descuento general', () {
    final result = ProductTaxPreviewCalculator.calculateCart(
      companyTaxEnabled: true, companyPricesIncludeTax: false,
      companyDefaultTaxRate: .18, globalDiscountAmount: 20,
      lines: const [
        ProductCartTaxLineInput(price: 100, quantity: 2, taxPriceMode: 'NO_TAX'),
        ProductCartTaxLineInput(price: 100, quantity: 2),
      ],
    );
    expect(result.exemptAmount, 190);
    expect(result.taxableBase, 190);
    expect(result.taxAmount, 34.2);
    expect(result.total, 414.2);
    expect(result.lines.first.preview.finalAmount, 190);
    expect(result.lines.last.preview.finalAmount, 224.2);
  });

  ProductCartTaxSummary calculate(
    List<ProductCartTaxLineInput> lines, {
    bool included = false,
    double discount = 0,
  }) => ProductTaxPreviewCalculator.calculateCart(
    lines: lines,
    companyTaxEnabled: true,
    companyPricesIncludeTax: included,
    companyDefaultTaxRate: .18,
    globalDiscountAmount: discount,
  );
  test('six added-tax small lines allocate three cents by stable index', () {
    final result = calculate(
      List.generate(
        6,
        (_) => const ProductCartTaxLineInput(price: .03, quantity: 1),
      ),
    );
    expect(result.taxableBase, .18);
    expect(result.taxAmount, .03);
    expect(result.total, .21);
    expect(result.lines.map((line) => line.preview.taxAmount), [
      0,
      0,
      0,
      .01,
      .01,
      .01,
    ]);
  });
  test('included target rounds aggregate base; final prices remain fixed', () {
    final result = calculate(
      List.generate(
        6,
        (_) => const ProductCartTaxLineInput(price: .03, quantity: 1),
      ),
      included: true,
    );
    expect(result.taxableBase, .15);
    expect(result.taxAmount, .03);
    expect(result.total, .18);
    expect(result.lines.map((line) => line.preview.baseAmount), [
      .02,
      .02,
      .02,
      .03,
      .03,
      .03,
    ]);
  });
  test(
    'included 22000 half cent chooses base rounding rather than tax rounding',
    () {
      final result = calculate(const [
        ProductCartTaxLineInput(price: 22000, quantity: 1),
      ], included: true);
      expect(result.taxableBase, 18644.07);
      expect(result.taxAmount, 3355.93);
      expect(result.total, 22000);
    },
  );
  test(
    'mixed rates, modes, exemption and discount keep independent groups',
    () {
      final result = calculate([
        for (var i = 0; i < 6; i++)
          const ProductCartTaxLineInput(price: .03, quantity: 1),
        for (var i = 0; i < 6; i++)
          const ProductCartTaxLineInput(price: .03, quantity: 1, taxRate: .16),
        for (var i = 0; i < 6; i++)
          const ProductCartTaxLineInput(
            price: .03,
            quantity: 1,
            taxPriceMode: 'TAX_INCLUDED',
          ),
        const ProductCartTaxLineInput(
          price: 1,
          quantity: 1,
          taxTreatment: 'EXEMPT',
        ),
      ], discount: .01);
      expect(result.generalDiscountAmount, .01);
      expect(result.exemptAmount, .99);
      expect(result.taxableBase, .51);
      expect(result.taxAmount, .09);
      expect(result.total, 1.59);
      expect(
        result.lines.fold<double>(
          0,
          (sum, line) => sum + line.preview.finalAmount,
        ),
        closeTo(result.total, 1e-10),
      );
    },
  );
}
