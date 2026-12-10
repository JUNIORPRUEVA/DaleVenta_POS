import 'dart:io';
import 'dart:convert';
import 'dart:math';
import 'dart:ui' as ui;

import 'package:daleventa_pos/core/auth/token_storage.dart';
import 'package:daleventa_pos/core/auth/auth_repository.dart';
import 'package:daleventa_pos/core/config/uat_identity.dart';
import 'package:daleventa_pos/core/storage/windows_product_paths.dart';
import 'package:daleventa_pos/core/errors/api_exception.dart';
import 'package:daleventa_pos/core/errors/operation_error_message.dart';
import 'package:daleventa_pos/core/models/user_model.dart';
import 'package:daleventa_pos/core/offline/offline_store.dart';
import 'package:daleventa_pos/core/offline/pending_sync_action.dart';
import 'package:daleventa_pos/core/offline/sync_queue_service.dart';
import 'package:daleventa_pos/core/theme/app_theme.dart';
import 'package:daleventa_pos/core/usage/client_telemetry_headers.dart';
import 'package:daleventa_pos/features/offline/sale_attempt_recovery_screen.dart';
import 'package:daleventa_pos/features/offline/reconciliation_obligations_panel.dart';
import 'package:daleventa_pos/features/warehouses/data/warehouse_repository.dart';
import 'package:daleventa_pos/modules/ventas/data/ventas_repository.dart';
import 'package:daleventa_pos/modules/ventas/sales_models.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:path/path.dart' as p;

/// Evidencia real en Windows de la reparación de ventas (commit fa34c845c).
///
/// Se ejecuta con la aplicación real sobre el motor de Flutter de Windows y un
/// backend PostgreSQL aislado, y guarda capturas PNG del render real:
///
///   flutter test integration_test/sales_outcome_windows_evidence_test.dart \
///     -d windows \
///     --dart-define=FULLPOS_UAT_PROFILE=true \
///     --dart-define=API_BASE_URL=http://127.0.0.1:46554 \
///     --dart-define=SALES_EVIDENCE_DIR=TEMPORARY_EVIDENCE_DIRECTORY
/// DALEVENTAS_POS_ROOT must point to its isolated storage subdirectory.
void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  final api = Uri.parse(const String.fromEnvironment('API_BASE_URL'));
  final evidence = Directory(const String.fromEnvironment('SALES_EVIDENCE_DIR'));

  late Dio dio;
  late String cashSessionId;
  late Map<String, dynamic> product;
  late UserModel user;
  late String companyId;
  late String userId;
  late SyncQueueService queue;

  Future<void> shot(WidgetTester tester, String name) async {
    final renderView = tester.binding.renderViews.first;
    final layer = renderView.debugLayer! as OffsetLayer;
    final image = await layer.toImage(renderView.paintBounds);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    File('${evidence.path}/$name.png')
        .writeAsBytesSync(data!.buffer.asUint8List());
  }

  Future<void> pumpFrames(WidgetTester tester, {int frames = 12}) async {
    for (var i = 0; i < frames; i++) {
      await tester.pump(const Duration(milliseconds: 100));
      await tester.runAsync(() => Future<void>.delayed(
            const Duration(milliseconds: 25),
          ));
    }
  }

  Future<void> until(WidgetTester tester, Finder finder) async {
    for (var i = 0; i < 200 && finder.evaluate().isEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 100));
      await tester.runAsync(() => Future<void>.delayed(
            const Duration(milliseconds: 40),
          ));
    }
    expect(finder, findsWidgets);
  }

  setUpAll(() async {
    expect(Platform.isWindows, isTrue, reason: 'Evidencia exclusiva de Windows');
    expect(kUatProfile, isTrue,
        reason: 'La evidencia nativa exige credenciales y caché UAT separadas');
    expect(UatIdentity.storageKey('accessToken'), isNot('accessToken'));
    expect(p.isWithin(Directory.systemTemp.absolute.path, evidence.absolute.path),
        isTrue, reason: 'Las evidencias deben usar un directorio temporal propio');
    final isolatedRoot = WindowsProductPaths.productRoot();
    expect(isolatedRoot, isNotNull);
    expect(p.equals(isolatedRoot!.absolute.path,
        p.join(evidence.absolute.path, 'storage')), isTrue,
        reason: 'No se permite abrir la base instalada del usuario');
    expect(
      ['127.0.0.1', '::1', '[::1]'],
      contains(api.host),
      reason: 'Solo backend aislado en loopback',
    );
    await evidence.create(recursive: true);
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    await OfflineStore.instance.closeForTesting();

    final headers = await ClientTelemetryHeaders.instance.headers();
    dio = Dio(BaseOptions(baseUrl: 'http://${api.host}:${api.port}', headers: headers,
      connectTimeout: const Duration(seconds: 5), receiveTimeout: const Duration(seconds: 10)));
    final stamp = DateTime.now().microsecondsSinceEpoch;
    final random = Random.secure();
    final password = base64UrlEncode(
      List<int>.generate(24, (_) => random.nextInt(256)),
    ) + String.fromCharCodes([65, 97, 49, 33]);
    final login = (await dio.post('/auth/register-business', data: {
      'firstName': 'Windows',
      'lastName': 'Evidencia',
      'email': 'win-evidence-$stamp@example.test',
      'phone': '8095550000',
      'password': password,
      'confirmPassword': password,
      'commercialName': 'Windows Evidence $stamp',
      'taxId': '232323232',
      'businessPhone': '8095551111',
      'address': 'Aislado local',
      'country': 'DO',
    }))
        .data as Map;
    user = UserModel.fromJson(Map<String, dynamic>.from(login['user'] as Map));
    final resolvedCompany = user.companyId;
    if (resolvedCompany == null) {
      fail('La API no devolvió companyId para el usuario de evidencia');
    }
    companyId = resolvedCompany;
    userId = user.id;
    queue = SyncQueueService(
      OfflineStore.instance,
      scopeResolver: () async =>
          OfflineSyncScope(companyId: companyId, userId: userId),
    );
    await TokenStorage().saveTokens(login['accessToken'] as String);
    await TokenStorage().saveUserSnapshot(user);
    dio.options.headers['authorization'] = 'Bearer ${login['accessToken']}';
    final cash =
        (await dio.post('/cash/sessions/open', data: {'openingAmount': 0})).data
            as Map;
    cashSessionId = cash['shiftId'] as String;
    product = Map<String, dynamic>.from(
      (await dio.post('/products', data: {
        'nombre': 'Evidencia Windows $stamp',
        'codigo': 'win-evidence-$stamp',
        'categoria': 'UAT',
        'precio': 100,
        'costo': 40,
        'stock': 5,
      }))
          .data as Map,
    );
  });

  testWidgets('el rechazo por existencias muestra el texto exacto al cajero',
      (tester) async {
    final repository = VentasRepository(
      dio,
      queue,
      WarehouseRepository(dio),
      originCashSessionIdResolver: () async => cashSessionId,
      durableSaleAttemptsForTesting: true,
    );
    repository.registerSyncHandlers();
    // 1) Venta normal: se completa en el servidor real y descuenta existencias.
    final ok = await repository.createSale(
      clientTicketId: 'windows-ok-${DateTime.now().microsecondsSinceEpoch}',
      paymentMethod: 'cash',
      paymentCashAmount: 500,
      cashReceived: 500,
      expectedTotalSold: 500,
      items: [
        SaleDraftItem(
          productId: product['id'] as String,
          name: 'Evidencia Windows',
          imageUrl: null,
          isExternal: false,
          qty: 5,
          priceSoldUnit: 100,
          costUnitSnapshot: 40,
        ),
      ],
    );
    expect(ok, isNotNull);
    expect(ok!.id, isNot(startsWith('local_')));
    final afterSale =
        (await dio.get('/products/${product['id']}')).data as Map;
    expect(double.parse(afterSale['stock'].toString()), 0);

    // 2) Venta rechazada por existencias: la API real responde 409 y el texto
    // que ve el cajero es el mensaje de producción.
    String? message;
    try {
      await repository.createSale(
        clientTicketId: 'windows-stock-${DateTime.now().microsecondsSinceEpoch}',
        paymentMethod: 'cash',
        paymentCashAmount: 500,
        cashReceived: 500,
        expectedTotalSold: 500,
        items: [
          SaleDraftItem(
            productId: product['id'] as String,
            name: 'Evidencia Windows',
            imageUrl: null,
            isExternal: false,
            qty: 5,
            priceSoldUnit: 100,
            costUnitSnapshot: 40,
          ),
        ],
      );
      fail('La venta sin existencias no debía completarse');
    } on ApiException catch (error) {
      message = error.message;
    } on DioException catch (error) {
      expect(error.response?.statusCode, 409);
      message = customerOperationErrorMessage(
        error.response?.data,
        statusCode: error.response?.statusCode,
      );
    }
    expect(message, isNotNull);
    expect(message, contains('No se completó la venta'));
    expect(message, contains('Existencias insuficientes'));
    final afterRejection = await OfflineStore.instance.listPendingActions(
      companyId: companyId,
      userId: userId,
      limit: null,
    );
    expect(afterRejection.where((action) => action.type == 'sales.attempt'),
        isEmpty, reason: 'Un rechazo definitivo no debe dejar un cobro incierto');

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        home: Scaffold(
          body: Center(
            child: AlertDialog(
              icon: const Icon(Icons.report_problem_outlined),
              title: const Text('No se pudo cobrar'),
              content: Text(message!),
              actions: const [TextButton(onPressed: null, child: Text('Entendido'))],
            ),
          ),
        ),
      ),
    );
    await pumpFrames(tester, frames: 6);
    await shot(tester, '02-mensaje-existencias');
  });

  testWidgets('el Centro de recuperación cuenta una vez cada pendiente y lo conserva tras reabrir la base',
      (tester) async {
    final store = OfflineStore.instance;
    final id = 'windows-ui-${DateTime.now().microsecondsSinceEpoch}';
    final now = DateTime.now().toUtc();
    final action = PendingSyncAction(
      id: 'sales.attempt:$id',
      type: 'sales.attempt',
      scope: 'sales',
      companyId: companyId,
      userId: userId,
      idempotencyKey: id,
      entityId: id,
      operationFingerprint: 'windows-evidence-$id',
      status: 'requires_action',
      attempts: 0,
      createdAt: now,
      updatedAt: now,
      payload: const {
        'expectedTotalSold': 200.0,
        'paymentMethod': 'cash',
        'items': [
          {
            'productId': '',
            'productName': 'Artículo UAT Windows',
            'qty': 2.0,
            'priceSoldUnit': 100.0,
            'costUnitSnapshot': 0.0,
          },
        ],
      },
    );
    await store.reserveRemoteSaleAttempt(action);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [dioProvider.overrideWithValue(dio)],
        child: MaterialApp(
          theme: AppTheme.light,
          home: const SaleAttemptRecoveryScreen(),
        ),
      ),
    );
    await until(tester, find.textContaining('requieren atención'));
    final container = ProviderScope.containerOf(
      tester.element(find.byType(SaleAttemptRecoveryScreen)),
    );
    final provider = reconciliationObligationsProvider(companyId);
    // Keep autoDispose alive and observe the current generation: _load may
    // invalidate a previous .future while the screen finishes initializing.
    final subscription = container.listen(provider, (_, _) {});
    List<ReconciliationObligation>? obligations;
    try {
      for (var frame = 0; frame < 200; frame++) {
        await tester.pump(const Duration(milliseconds: 100));
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
        final state = container.read(provider);
        expect(state.hasError, isFalse, reason: 'La consulta HTTP local de conciliación debe responder sin errores');
        if (state.hasValue) {
          obligations = state.requireValue;
          break;
        }
      }
      expect(obligations, isNotNull, reason: 'La API local debe responder dentro del ensayo acotado');
      expect(obligations, isEmpty);
    } finally {
      subscription.close();
    }
    await pumpFrames(tester);
    expect(find.text('Conciliación no disponible ahora'), findsNothing);
    expect(find.text('1 requieren atención'), findsOneWidget);
    expect(find.textContaining('por sincronizar'), findsWidgets);
    await shot(tester, '03-centro-recuperacion');

    // Cierre y reapertura real de SQLite; no es un reinicio del proceso Windows.
    await store.closeForTesting();
    final afterRestart = await store.listPendingActions(
      companyId: companyId,
      userId: userId,
      limit: null,
    );
    expect(
      afterRestart.map((a) => a.idempotencyKey),
      contains(id),
      reason: 'Actualizar o reiniciar no puede borrar un cobro pendiente',
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [dioProvider.overrideWithValue(dio)],
        child: MaterialApp(
          theme: AppTheme.light,
          home: const SaleAttemptRecoveryScreen(),
        ),
      ),
    );
    await until(tester, find.textContaining('requieren atención'));
    expect(find.text('1 requieren atención'), findsOneWidget);
    await shot(tester, '04-centro-recuperacion-tras-reinicio');
  });

  tearDownAll(() async {
    queue.dispose();
    await OfflineStore.instance.closeForTesting();
    dio.close(force: true);
    binding.reportData = {'evidence': evidence.path};
  });
}
