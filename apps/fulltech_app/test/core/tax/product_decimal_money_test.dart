import 'package:flutter_test/flutter_test.dart';
import 'package:daleventa_pos/core/tax/product_tax_preview_calculator.dart';

void main() {
  test('commercial percentage prices and half-cent costs use decimal HALF_UP', () {
    expect(ProductTaxPreviewCalculator.discountedUnitPrice(originalPrice: .29, discountValue: 50, percentage: true), .15);
    expect(ProductTaxPreviewCalculator.roundUnitPrice(.145), .15);
    expect(ProductTaxPreviewCalculator.lineAmount(1.15, .1), .12);
    expect(ProductTaxPreviewCalculator.generalDiscountAmountFromPercent(
      lines: const [ProductCartTaxLineInput(price: .29, quantity: 1)], percent: 50), .15);
  });
  test('mathematically equal discount remainders use original line index', () {
    final result = ProductTaxPreviewCalculator.calculateCart(
      companyTaxEnabled: true,
      companyPricesIncludeTax: false,
      companyDefaultTaxRate: .18,
      globalDiscountAmount: .06,
      lines: const [
        ProductCartTaxLineInput(
          price: .09,
          quantity: .1,
          taxRate: 0,
          taxPriceMode: 'NO_TAX',
        ),
        ProductCartTaxLineInput(
          price: .29,
          quantity: .15,
          taxRate: .18,
          taxPriceMode: 'TAX_INCLUDED',
        ),
        ProductCartTaxLineInput(
          price: .57,
          quantity: .25,
          taxRate: .16,
          taxPriceMode: 'TAX_ADDED',
        ),
        ProductCartTaxLineInput(
          price: .99,
          quantity: .5,
          taxRate: 0,
          taxPriceMode: 'NO_TAX',
        ),
      ],
    );
    expect(result.lines.map((line) => line.generalDiscountAmount), [
      0,
      .01,
      .01,
      .04,
    ]);
    expect(result.subtotal, .69);
    expect(result.discountAmount, .06);
    expect(result.taxableBase, .16);
    expect(result.taxAmount, .02);
    expect(result.exemptAmount, .47);
    expect(result.total, .65);
  });
  test('rounds decimal products before applying any discounts', () {
    final result = ProductTaxPreviewCalculator.calculateCart(
      companyTaxEnabled: false,
      companyPricesIncludeTax: false,
      companyDefaultTaxRate: .18,
      globalDiscountAmount: .01,
      lines: const [ProductCartTaxLineInput(price: .29, quantity: .5)],
    );
    expect(result.subtotal, .15);
    expect(result.discountAmount, .01);
    expect(result.total, .14);
  });
  test('standalone preview and cart use identical rounded gross', () {
    final single = ProductTaxPreviewCalculator.calculate(
      price: .01,
      quantity: .5,
      discountAmount: .01,
      companyTaxEnabled: false,
      companyPricesIncludeTax: false,
      companyDefaultTaxRate: .18,
    );
    expect(single.finalAmount, 0);
    final cart = ProductTaxPreviewCalculator.calculateCart(
      companyTaxEnabled: false,
      companyPricesIncludeTax: false,
      companyDefaultTaxRate: .18,
      lines: const [
        ProductCartTaxLineInput(
          price: .01,
          quantity: .5,
          lineDiscountAmount: .01,
        ),
      ],
    );
    expect(cart.total, single.finalAmount);
    expect(cart.subtotal, .01);
    expect(cart.discountAmount, .01);
  });
  test('fractional quantities, added tax and discount preserve every cent', () {
    final result = ProductTaxPreviewCalculator.calculateCart(
      companyTaxEnabled: true,
      companyPricesIncludeTax: false,
      companyDefaultTaxRate: .18,
      globalDiscountAmount: .03,
      lines: const [
        ProductCartTaxLineInput(price: .57, quantity: .5),
        ProductCartTaxLineInput(price: 1.15, quantity: .1),
      ],
    );
    expect(result.subtotal, .41);
    expect(result.discountAmount, .03);
    expect(result.taxableBase, .38);
    expect(result.taxAmount, .07);
    expect(result.total, .45);
  });
}
