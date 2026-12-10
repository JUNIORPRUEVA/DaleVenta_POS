import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:daleventa_pos/core/auth/token_storage.dart';
import 'package:daleventa_pos/core/models/user_model.dart';
import 'package:daleventa_pos/core/offline/offline_emergency_policy.dart';
import 'package:daleventa_pos/core/offline/offline_store.dart';
import 'package:daleventa_pos/core/offline/sale_attempt_audit.dart';
import 'package:daleventa_pos/core/offline/sync_queue_service.dart';
import 'package:daleventa_pos/core/usage/client_telemetry_headers.dart';
import 'package:daleventa_pos/features/warehouses/data/warehouse_repository.dart';
import 'package:daleventa_pos/modules/ventas/data/ventas_repository.dart';
import 'package:daleventa_pos/modules/ventas/sales_models.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// Comprueba la sincronización **automática** de ventas contra una API real.
///
/// Lo que este test demuestra y otros no: la cola se pone en marcha con el
/// disparador de la aplicación (`SyncQueueService.start()`: arranque, temporizador
/// y reintentos internos), **sin** llamar a `processPending()` desde la prueba.
/// Si el arranque automático se rompiera, el test falla.
///
/// Es opt-in porque necesita la API desechable escuchando en
/// `127.0.0.1:46554` (o la URL de `FULLPOS_HTTP_BASE_URL`):
///   FULLPOS_AUTOSYNC_HTTP_UAT=true flutter test test/core/offline/offline_autosync_http_acceptance_test.dart
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final baseUrl =
      Platform.environment['FULLPOS_HTTP_BASE_URL'] ?? 'http://127.0.0.1:46554';

  Dio transport = Dio();
  final store = OfflineStore.instance;
  late Directory root;
  String? previousPath;
  HttpOverrides? previousHttp;
  late UserModel user;
  late String companyId;
  late String shift;
  late Map<String, dynamic> product;
  SyncQueueService? queue;
  _CountingTransport? adapter;

  Future<void> openTerminal() async {
    final stamp = DateTime.now().microsecondsSinceEpoch;
    final random = Random.secure();
    final password = base64UrlEncode(
      List<int>.generate(24, (_) => random.nextInt(256)),
    ) + String.fromCharCodes([65, 97, 49, 33]);
    final login =
        (await transport.post(
              '/auth/register-business',
              data: {
                'firstName': 'Auto',
                'lastName': 'Sync',
                'email': 'autosync-$stamp@example.test',
                'phone': '8095550000',
                'password': password,
                'confirmPassword': password,
                'commercialName': 'Autosync UAT $stamp',
                'taxId': '232323232',
                'businessPhone': '8095551111',
                'address': 'Disposable local UAT',
                'country': 'DO',
              },
            )).data
            as Map;
    user = UserModel.fromJson(
      Map<String, dynamic>.from(login['user'] as Map),
    );
    final resolvedCompany = user.companyId;
    if (resolvedCompany == null) {
      fail('La API no devolvió companyId para el usuario de prueba');
    }
    companyId = resolvedCompany;
    await TokenStorage().saveUserSnapshot(user);
    transport.options.headers['authorization'] =
        'Bearer ${login['accessToken']}';
    final cash =
        (await transport.post(
              '/cash/sessions/open',
              data: {'openingAmount': 0},
            )).data
            as Map;
    shift = cash['shiftId'] as String;
    product =
        Map<String, dynamic>.from(
          (await transport.post(
                    '/products',
                    data: {
                      'nombre': 'Autosync $stamp',
                      'codigo': 'autosync-$stamp',
                      'categoria': 'UAT',
                      'precio': 100,
                      'costo': 40,
                      'stock': 5,
                    },
                  )).data
                  as Map,
        );
  }

  Future<VentasRepository> buildRepository() async {
    queue = SyncQueueService(
      store,
      scopeResolver: () async =>
          OfflineSyncScope(companyId: companyId, userId: user.id),
    );
    final counting = _CountingTransport(transport);
    adapter = counting;
    final dio = Dio(BaseOptions(baseUrl: transport.options.baseUrl))
      ..httpClientAdapter = counting;
    final repository = VentasRepository(
      dio,
      queue!,
      WarehouseRepository(dio),
      originCashSessionIdResolver: () async => shift,
      durableSaleAttemptsForTesting: true,
    );
    repository.registerSyncHandlers();
    return repository;
  }

  Future<void> queueOfflineSale(
    VentasRepository repository,
    String requestId,
  ) async {
    final sale = await repository.createSale(
      clientRequestId: requestId,
      paymentMethod: 'cash',
      paymentCashAmount: 500,
      cashReceived: 500,
      expectedTotalSold: 500,
      items: [
        SaleDraftItem(
          productId: product['id'] as String,
          name: 'Autosync',
          imageUrl: null,
          isExternal: false,
          qty: 5,
          priceSoldUnit: 100,
          costUnitSnapshot: 40,
        ),
      ],
    );
    expect(sale, isNotNull);
    expect(
      sale!.id,
      startsWith('local_'),
      reason: 'La venta sin red debe quedar guardada en el dispositivo',
    );
  }

  Future<void> waitUntil(
    Future<bool> Function() condition, {
    Duration timeout = const Duration(seconds: 30),
  }) async {
    final deadline = DateTime.now().add(timeout);
    while (DateTime.now().isBefore(deadline)) {
      if (await condition()) return;
      await Future<void>.delayed(const Duration(milliseconds: 250));
    }
    fail('La cola no terminó dentro del plazo de $timeout');
  }

  Future<int> pendingCount() async =>
      (await store.listPendingActions(
        companyId: companyId,
        userId: user.id,
      )).length;

  Future<int> stock() async {
    final current =
        (await transport.get('/products/${product['id']}')).data as Map;
    return double.parse(current['stock'].toString()).round();
  }

  setUp(() async {
    previousHttp = HttpOverrides.current;
    HttpOverrides.global = null;
    SharedPreferences.setMockInitialValues({});
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    previousPath = await getDatabasesPath();
    root = await Directory.systemTemp.createTemp('fullpos-autosync-');
    await databaseFactory.setDatabasesPath(root.path);
    await store.closeForTesting();
    final headers = await ClientTelemetryHeaders.instance.headers();
    transport = Dio(
      BaseOptions(baseUrl: baseUrl, headers: headers),
    );
    await openTerminal();
    // La venta sin red exige la autorización de 48 h que concede la API, igual
    // que en la aplicación. Sin ella el cobro se rechaza en el dispositivo.
    final grant =
        (await transport.post(
              '/auth/offline-emergency/authorize',
              data: {},
            )).data
            as Map;
    expect(grant['maxOfflineHours'], 48);
    await OfflineEmergencyPolicy().recordAuthorizationResponse(
      data: Map<String, dynamic>.from(grant),
      companyId: companyId,
      userId: user.id,
      deviceFingerprint: headers['x-client-device-id']!,
    );
  });

  tearDown(() async {
    queue?.dispose();
    queue = null;
    transport.close(force: true);
    await store.closeForTesting();
    if (previousPath != null) {
      final restore = previousPath;
      if (restore != null) {
        await databaseFactory.setDatabasesPath(restore);
      }
    }
    if (root.existsSync()) await root.delete(recursive: true);
    HttpOverrides.global = previousHttp;
  });

  test(
    'el arranque de la aplicación sube la venta pendiente una sola vez',
    () async {
      final repository = await buildRepository();
      await queueOfflineSale(repository, 'autosync-a');
      expect(await pendingCount(), 1);

      adapter!.offline = false;
      // Disparador real de la app. Deliberadamente NO se llama a processPending.
      queue!.start();

      await waitUntil(() async => await pendingCount() == 0);

      expect(
        adapter!.salePosts,
        1,
        reason: 'Una venta pendiente produce exactamente un intento de subida',
      );
      expect(await stock(), 0, reason: 'La API descontó existencias reales');

      final replay =
          (await transport.post(
                '/sales',
                data: adapter!.lastSalePayload,
              )).data
              as Map;
      expect(await stock(), 0, reason: 'Reenviar el mismo cobro no descuenta dos veces');
      expect(replay['id'], isNotNull);
    },
    skip: Platform.environment['FULLPOS_AUTOSYNC_HTTP_UAT'] != 'true'
        ? 'Opt-in: requiere la API desechable en $baseUrl'
        : false,
  );

  test(
    'si al sincronizar no hay existencias, el intento se cierra y se audita',
    () async {
      final repository = await buildRepository();
      await queueOfflineSale(repository, 'autosync-b1');
      await queueOfflineSale(repository, 'autosync-b2');
      expect(await pendingCount(), 2);

      adapter!.offline = false;
      queue!.start();
      await waitUntil(() async {
        final actions = await store.listPendingActions(
          companyId: companyId,
          userId: user.id,
        );
        return actions.length == 1 && actions.single.permanent;
      }, timeout: const Duration(seconds: 45));

      final remaining = (await store.listPendingActions(
        companyId: companyId,
        userId: user.id,
      )).single;
      expect(adapter!.salePosts, 2, reason: 'Una subida por venta, sin bucle');
      expect(await stock(), 0, reason: 'Solo se descontó la venta que cupo');
      // Una venta que el cliente ya pagó sin red no se descarta nunca sola: queda
      // visible para que una persona decida. Eso NO es un rechazo automático.
      expect(remaining.permanent, isTrue);
      expect(remaining.nextAttemptAt, isNull);
      expect(remaining.error, contains('No se completó la venta'));
      expect(
        (await store.listSaleAttemptAudit(
          companyId: companyId,
          clientRequestId: 'autosync-b2',
          limit: 10,
        )).map((e) => e.decision),
        isNot(contains(SaleAttemptDecision.autoDefinitivelyRejected)),
        reason: 'Si ya se cobró sin red, la plataforma no cierra el caso sola',
      );
      // El temporizador de la cola pasó al menos una vez más (20 s) y no reintentó.
      await Future<void>.delayed(const Duration(seconds: 22));
      expect(
        adapter!.salePosts,
        2,
        reason: 'Una venta cobrada sin red no se reintenta en bucle',
      );
    },
    timeout: const Timeout(Duration(minutes: 2)),
    skip: Platform.environment['FULLPOS_AUTOSYNC_HTTP_UAT'] != 'true'
        ? 'Opt-in: requiere la API desechable en $baseUrl'
        : false,
  );
}

class _CountingTransport implements HttpClientAdapter {
  _CountingTransport(this.transport);

  final Dio transport;
  bool offline = true;
  int salePosts = 0;
  Map<String, dynamic> lastSalePayload = const {};

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? stream,
    Future<void>? cancel,
  ) async {
    if (offline) {
      throw DioException(
        requestOptions: options,
        type: DioExceptionType.connectionError,
      );
    }
    if (options.path == '/sales' && options.method.toUpperCase() == 'POST') {
      salePosts++;
      lastSalePayload = Map<String, dynamic>.from(options.data as Map);
    }
    try {
      final result = await transport.request<dynamic>(
        options.path,
        data: options.data,
        queryParameters: options.queryParameters,
        options: Options(method: options.method),
      );
      return ResponseBody.fromString(
        jsonEncode(result.data),
        result.statusCode!,
        headers: {
          Headers.contentTypeHeader: ['application/json'],
        },
      );
    } on DioException catch (error) {
      final response = error.response;
      if (response == null) rethrow;
      return ResponseBody.fromString(
        jsonEncode(response.data),
        response.statusCode!,
        headers: {
          Headers.contentTypeHeader: ['application/json'],
        },
      );
    }
  }

  @override
  void close({bool force = false}) {}
}
