import 'dart:io';

import 'package:daleventa_pos/modules/cotizaciones/cotizaciones_screen.dart';
import 'package:daleventa_pos/core/models/product_model.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
    'mobile quick sale visible submit finalizes focus without keyboard Done',
    (tester) async {
      bool? result;
      var submittedFromKeyboard = false;
      final focusNode = FocusNode();
      addTearDown(focusNode.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: ElevatedButton(
                onPressed: () async {
                  result = await showDialog<bool>(
                    context: context,
                    builder: (dialogContext) => AlertDialog(
                      content: TextField(
                        focusNode: focusNode,
                        autofocus: true,
                        textInputAction: TextInputAction.done,
                        onSubmitted: (_) => submittedFromKeyboard = true,
                      ),
                      actions: [
                        FilledButton(
                          onPressed: () =>
                              submitMobileExternalItemDialog(dialogContext),
                          child: const Text('Agregar'),
                        ),
                      ],
                    ),
                  );
                },
                child: const Text('Abrir venta rapida'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Abrir venta rapida'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'Servicio puntual');
      expect(focusNode.hasFocus, isTrue);

      await tester.tap(find.text('Agregar'));
      await tester.pumpAndSettle();

      expect(result, isTrue);
      expect(submittedFromKeyboard, isFalse);
      expect(focusNode.hasFocus, isFalse);
    },
  );

  for (final keyboard in [false, true]) {
    testWidgets('invalid quick sale stays editable then submits once (${keyboard ? 'keyboard' : 'button'})', (tester) async {
      final name = TextEditingController(text: 'Servicio puntual');
      final price = TextEditingController();
      addTearDown(name.dispose);
      addTearDown(price.dispose);
      var accepted = 0;
      String? error;
      late VoidCallback submit;
      await tester.pumpWidget(MaterialApp(home: Builder(builder: (context) => Scaffold(body: TextButton(
        child: const Text('Abrir'),
        onPressed: () => showDialog<bool>(context: context, builder: (dialogContext) => StatefulBuilder(builder: (context, update) {
          submit = () {
            if (submitMobileExternalItemDialog(dialogContext,
              validate: () => mobileExternalItemInputError(name: name.text, qty: 1,
                unit: UnitOfMeasureModel.unit, unitPrice: double.tryParse(price.text), externalCost: null, costProvided: false),
              onInvalid: (value) => update(() => error = value))) {
              accepted++;
            }
          };
          return AlertDialog(content: Column(mainAxisSize: MainAxisSize.min, children: [
            TextField(controller: name),
            TextField(controller: price, textInputAction: TextInputAction.done, onSubmitted: (_) => submit()),
            if (error != null) Text(error!),
          ]), actions: [TextButton(onPressed: submit, child: const Text('Agregar'))]);
        })),
      )))));
      await tester.tap(find.text('Abrir'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Agregar'));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsOneWidget);
      expect(name.text, 'Servicio puntual');
      expect(accepted, 0);
      expect(find.text('Introduce un precio unitario válido, igual o mayor que cero.'), findsOneWidget);
      await tester.enterText(find.byType(TextField).last, '23300');
      if (keyboard) {
        await tester.testTextInput.receiveAction(TextInputAction.done);
      } else {
        await tester.tap(find.text('Agregar'));
      }
      // A second confirmation before the route transition must not pop the page.
      submit();
      await tester.pumpAndSettle();
      expect(accepted, 1);
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.text('Abrir'), findsOneWidget);
    }, variant: TargetPlatformVariant({TargetPlatform.android, TargetPlatform.iOS}));
  }

  test('quick sale rejects invalid and non-finite amounts without accepting them as zero', () {
    String? error({String name = 'Producto', double? qty = 1, double? price = 100, double? cost, bool costProvided = false}) =>
      mobileExternalItemInputError(name: name, qty: qty, unit: UnitOfMeasureModel.unit,
        unitPrice: price, externalCost: cost, costProvided: costProvided);
    expect(error(), isNull);
    expect(error(price: 0), isNull);
    expect(error(name: ' '), isNotNull);
    expect(error(qty: 0), isNotNull);
    expect(error(qty: 1.5), isNotNull);
    expect(error(qty: double.infinity), isNotNull);
    expect(error(price: null), isNotNull);
    expect(error(price: double.nan), isNotNull);
    expect(error(price: double.infinity), isNotNull);
    expect(error(costProvided: true), isNotNull);
    expect(error(cost: -1, costProvided: true), isNotNull);
    expect(error(cost: 0, costProvided: true), isNull);
  });

  test('mobile billing search can be cleared and expires after 10 minutes', () {
    final source = File(
      'lib/modules/cotizaciones/cotizaciones_screen.dart',
    ).readAsStringSync();
    final normalizedSource = source.replaceAll('\r\n', '\n');

    expect(
      normalizedSource,
      contains(
        'static const Duration _mobileSearchRestoreTimeout = '
        'Duration(minutes: 10);',
      ),
    );
    expect(
      normalizedSource,
      contains('void _clearStaleMobileSearchIfNeeded()'),
    );
    expect(normalizedSource, contains('_clearStaleMobileSearchIfNeeded();'));
    expect(normalizedSource, contains("tooltip: 'Limpiar busqueda'"));
    expect(normalizedSource, contains('onPressed: _clearSearchQuery'));
    expect(
      normalizedSource,
      contains('defaultTargetPlatform == TargetPlatform.android ||'),
    );
    expect(
      normalizedSource,
      contains('defaultTargetPlatform == TargetPlatform.iOS'),
    );
  });
}
