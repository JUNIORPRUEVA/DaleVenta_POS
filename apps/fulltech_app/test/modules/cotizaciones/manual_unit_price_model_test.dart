import 'package:flutter_test/flutter_test.dart';
import 'package:daleventa_pos/modules/cotizaciones/cotizacion_models.dart';
import 'package:daleventa_pos/modules/ventas/sales_models.dart';

void main() {
  test('new fractional costs match rounded stored unit costs and preserve historical snapshots', () {
    const item = CotizacionItem(productId: 'manual', nombre: 'Cost', imageUrl: null,
      unitPrice: 10, qty: 2, externalCostUnit: 1.155);
    expect(item.subtotalCost, 2.32);
    expect(item.copyWith(subtotalCostSnapshot: 2.31).subtotalCost, 2.31);
    const draft = SaleDraftItem(name: 'Cost', imageUrl: null, isExternal: true,
      qty: 2, priceSoldUnit: 10, costUnitSnapshot: 1.155);
    expect(draft.subtotalCost, 2.32);
  });
  test('modo ausente hereda sin convertir un NO_TAX histórico en gravado', () {
    const inherited = CotizacionItem(productId: 'manual', nombre: 'Manual', imageUrl: null, unitPrice: 100, qty: 1);
    expect(inherited.taxPriceMode, '');
    expect(inherited.toCreateDto().containsKey('taxPriceMode'), isFalse);
    expect(CotizacionItem.fromMap({'unitPrice': 100, 'qty': 1}).taxPriceMode, '');
    final noTax = CotizacionItem.fromApi({'unitPrice': 100, 'qty': 1, 'taxPriceMode': 'NO_TAX',
      'lineTotal': 100, 'exemptAmount': 100, 'taxExempt': true});
    final restored = CotizacionItem.fromMap(noTax.toMap());
    expect(restored.taxPriceMode, 'NO_TAX');
    expect(restored.total, 100);
    expect(restored.exemptAmount, 100);
    expect(restored.toCreateDto()['taxPriceMode'], 'NO_TAX');
  });

  const historical = CotizacionItem(
    productId: 'manual',
    nombre: 'Partida',
    imageUrl: null,
    qty: 2,
    unitPrice: 80,
    originalUnitPrice: 100,
    costUnit: 20,
    lineTotalSnapshot: 188.8,
    subtotalCostSnapshot: 40,
    profitSnapshot: 120,
    grossAmount: 200,
    lineDiscountAmount: 40,
    taxableBase: 160,
    taxAmount: 28.8,
  );
  test(
    'old maps retain historical snapshots without inferring manual pricing',
    () {
      final restored = CotizacionItem.fromMap(historical.toMap());
      expect(restored.manualUnitPriceOverride, false);
      expect(restored.total, 188.8);
      expect(
        restored.copyWith(qty: 2, unitPrice: 80, costUnit: 20).total,
        188.8,
      );
      expect(restored.copyWith(nombre: 'Nombre nuevo').profitSnapshot, 120);
    },
  );
  test(
    'real edits invalidate derived snapshots and keep explicit replacements',
    () {
      final quantity = historical.copyWith(qty: 3);
      expect(quantity.lineTotalSnapshot, null);
      expect(quantity.total, 240);
      expect(quantity.subtotalCostSnapshot, null);
      expect(quantity.subtotalCost, 60);
      expect(quantity.profitSnapshot, null);
      expect(quantity.taxAmount, 0);
      final price = historical.copyWith(unitPrice: 70);
      expect(price.total, 140);
      expect(price.subtotalCostSnapshot, 40);
      expect(price.profitSnapshot, null);
      final cost = historical.copyWith(costUnit: 30);
      expect(cost.total, 188.8);
      expect(cost.subtotalCost, 60);
      expect(cost.profitSnapshot, null);
      final explicit = historical.copyWith(
        qty: 3,
        lineTotalSnapshot: 283.2,
        subtotalCostSnapshot: 60,
        profitSnapshot: 180,
        taxableBase: 240,
        taxAmount: 43.2,
      );
      expect(explicit.total, 283.2);
      expect(explicit.taxAmount, 43.2);
      expect(explicit.profitSnapshot, 180);
    },
  );
  test('manual decision survives maps, DTO and server pricing snapshot', () {
    final manual = historical.copyWith(manualUnitPriceOverride: true);
    expect(
      CotizacionItem.fromMap(manual.toMap()).manualUnitPriceOverride,
      true,
    );
    expect(manual.toCreateDto()['manualUnitPriceOverride'], true);
    expect(
      CotizacionItem.fromApi({
        ...manual.toCreateDto(),
        'appliedPricingSnapshot': {'manualUnitPriceOverride': true},
      }).manualUnitPriceOverride,
      true,
    );
    expect(
      historical.toCreateDto().containsKey('manualUnitPriceOverride'),
      false,
    );
    expect(
      manual.copyWith(manualUnitPriceOverride: false).manualUnitPriceOverride,
      false,
    );
  });
  test('sale payload replay preserves manual override and legacy absence', () {
    const draft = SaleDraftItem(
      name: 'Partida',
      imageUrl: null,
      isExternal: true,
      qty: 2,
      priceSoldUnit: 70,
      costUnitSnapshot: 20,
      manualUnitPriceOverride: true,
    );
    final replayed = SaleDraftItem.fromPayload(draft.toPayload());
    expect(replayed.manualUnitPriceOverride, true);
    expect(replayed.copyWith(qty: 3).manualUnitPriceOverride, true);
    expect(
      SaleDraftItem.fromPayload({
        'qty': 2,
        'priceSoldUnit': 80,
      }).manualUnitPriceOverride,
      false,
    );
  });
}
