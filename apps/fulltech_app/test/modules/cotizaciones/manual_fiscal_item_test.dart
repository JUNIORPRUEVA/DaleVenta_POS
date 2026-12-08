import 'package:daleventa_pos/modules/cotizaciones/cotizacion_models.dart';
import 'package:daleventa_pos/modules/ventas/sales_models.dart';
import 'package:daleventa_pos/modules/ventas/ecf_pos_fiscal.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('an explicit recovered E31 never falls back to Normal', () {
    expect(
      ecfResolvePreselection(
        current: EcfPosFiscalMode.e31,
        chosenByUser: true,
        available: const [EcfPosFiscalMode.normal],
        clientTaxId: '101000001',
        clientLegalName: 'Fixture',
      ),
      isNull,
    );
  });
  test('a recovered E31 stays selected while the type is available', () {
    expect(
      ecfResolvePreselection(
        current: EcfPosFiscalMode.e31,
        chosenByUser: true,
        available: const [EcfPosFiscalMode.e31, EcfPosFiscalMode.normal],
        clientTaxId: null,
        clientLegalName: null,
      ),
      EcfPosFiscalMode.e31,
    );
  });
  for (final type in ['PRODUCT', 'SERVICE']) {
    test(
      'manual $type survives ticket persistence, editing and payment payload',
      () {
        final item = CotizacionItem(
          productId: '',
          nombre: 'Manual',
          imageUrl: null,
          unitPrice: 23300,
          qty: 1,
          manualItemType: type,
        );
        final restored = CotizacionItem.fromMap(item.toMap()).copyWith(qty: 2);
        expect(restored.manualItemType, type);
        final draft = SaleDraftItem(
          name: restored.nombre,
          imageUrl: null,
          isExternal: true,
          qty: restored.qty,
          priceSoldUnit: restored.unitPrice,
          costUnitSnapshot: 0,
          manualItemType: restored.manualItemType,
        ).captureInventoryDecision(inventoryEnabled: true);
        final decoded = SaleDraftItem.fromPayload(draft.toPayload());
        expect(decoded.manualItemType, type);
        expect(decoded.inventoryTrackedSnapshot, false);
        expect(decoded.toPayload()['manualItemType'], type);
      },
    );
  }
  test('legacy tickets retain unknown classification instead of guessing', () {
    final old = CotizacionItem.fromMap({
      'nombre': 'Legacy',
      'qty': 1,
      'unitPrice': 100,
    });
    expect(old.manualItemType, isNull);
  });
}
