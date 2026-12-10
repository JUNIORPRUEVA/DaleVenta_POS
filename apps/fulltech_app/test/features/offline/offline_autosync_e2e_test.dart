import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:daleventa_pos/core/auth/token_storage.dart';
import 'package:daleventa_pos/core/models/user_model.dart';
import 'package:daleventa_pos/core/offline/offline_emergency_policy.dart';
import 'package:daleventa_pos/core/offline/offline_store.dart';
import 'package:daleventa_pos/core/offline/sync_queue_service.dart';
import 'package:daleventa_pos/core/usage/client_telemetry_headers.dart';
import 'package:daleventa_pos/features/warehouses/data/warehouse_repository.dart';
import 'package:daleventa_pos/modules/ventas/data/ventas_repository.dart';
import 'package:daleventa_pos/modules/ventas/sales_models.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// Recorrido REAL del modo offline sobre SQLite:
///
///   venta sin internet → persistencia → reinicio → reconexión →
///   sincronización automática (la misma que dispara la app al arrancar,
///   volver a primer plano o recuperar conexión) → pendiente retirado.
///
/// No prueba el servidor (eso está cubierto con PostgreSQL real y HTTP en
/// `apps/api`); prueba que el cliente hace exactamente lo que la app hace en
/// producción: guardar, sobrevivir al reinicio, reenviar con la MISMA
/// identidad y limpiar el pendiente sin pasar por el Centro de recuperación.
class _Adapter implements HttpClientAdapter {
  _Adapter(this.handler);

  final Future<ResponseBody> Function(RequestOptions options) handler;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) =>
      handler(options);

  @override
  void close({bool force = false}) {}
}

ResponseBody _json(Object body, int status) => ResponseBody.fromString(
      jsonEncode(body),
      status,
      headers: {
        Headers.contentTypeHeader: ['application/json'],
      },
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory root;
  late String previousPath;
  final store = OfflineStore.instance;

  setUp(() async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    await store.closeForTesting();
    previousPath = await getDatabasesPath();
    root = await Directory.systemTemp.createTemp('fullpos-offline-e2e-');
    await databaseFactory.setDatabasesPath(root.path);
    SharedPreferences.setMockInitialValues({});
    await TokenStorage().saveUserSnapshot(UserModel.fromJson({
      'id': 'user-a',
      'email': 'offline@fullpos.test',
      'companyId': 'company-a',
      'nombreCompleto': 'Cajero offline',
    }));
    // La app solo permite vender sin internet con una validación reciente.
    final headers = await ClientTelemetryHeaders.instance.headers();
    final now = DateTime.now().toUtc();
    await OfflineEmergencyPolicy().recordServerValidation(
      companyId: 'company-a',
      userId: 'user-a',
      deviceFingerprint: headers['x-client-device-id'] ?? '',
      serverUtc: now,
      observedAtUtc: now,
    );
  });

  tearDown(() async {
    await store.closeForTesting();
    await databaseFactory.setDatabasesPath(previousPath);
    try {
      await root.delete(recursive: true);
    } on FileSystemException {
      // Windows puede retener el archivo un instante; el temporal se limpia solo.
    }
  });

  SaleDraftItem item(double qty, double price) => SaleDraftItem(
        productId: 'product-a',
        name: 'Producto offline',
        imageUrl: null,
        isExternal: false,
        qty: qty,
        priceSoldUnit: price,
        costUnitSnapshot: 40,
      );

  VentasRepository repository(Dio dio, SyncQueueService queue) {
    final repo = VentasRepository(
      dio,
      queue,
      WarehouseRepository(dio),
      originCashSessionIdResolver: () async => 'turn-a',
      durableSaleAttemptsForTesting: false,
    )..registerSyncHandlers();
    return repo;
  }

  /// La app construye la cola con un resolvedor de ámbito (empresa/usuario de
  /// la sesión). Sin él, `processPending` no sabe a quién pertenece el
  /// pendiente y no envía nada.
  SyncQueueService newQueue() => SyncQueueService(
        store,
        scopeResolver: () async =>
            const OfflineSyncScope(companyId: 'company-a', userId: 'user-a'),
      );

  Future<void> sellOffline(
    VentasRepository repo,
    String requestId, {
    required double qty,
  }) async {
    await repo.createSale(
      clientRequestId: requestId,
      fiscalVoucherType: 'NORMAL',
      paymentMethod: 'cash',
      paymentCashAmount: qty * 100,
      cashReceived: qty * 100,
      expectedTotalSold: qty * 100,
      items: [item(qty, 100)],
    );
  }

  test('venta offline: persiste, sobrevive al reinicio y se sincroniza sola', () async {
    final offlineDio = Dio()
      ..httpClientAdapter = _Adapter((request) async {
        throw DioException(
          requestOptions: request,
          type: DioExceptionType.connectionError,
        );
      });
    final queue = newQueue();
    final repo = repository(offlineDio, queue);

    await sellOffline(repo, 'offline-1', qty: 1);

    // 1. Persistencia local ANTES de tener red.
    final queued = await store.listPendingActions(
      companyId: 'company-a',
      userId: 'user-a',
      limit: null,
    );
    expect(queued.single.type, 'sales.create');
    expect(queued.single.idempotencyKey, 'offline-1');
    expect(queued.single.payload['fiscalVoucherType'], 'NORMAL');
    expect(queued.single.payload['originCashSessionId'], 'turn-a');
    final stored = await store.listOfflineSales(
      companyId: 'company-a',
      userId: 'user-a',
    );
    expect(stored.single['status'], 'pending');

    // 2. Reinicio de la aplicación: se cierra la base y se reconstruyen los
    // servicios como en un arranque en frío.
    await store.closeForTesting();
    queue.dispose();
    final sent = <String>[];
    final onlineDio = Dio()
      ..httpClientAdapter = _Adapter((request) async {
        if (request.path != '/sales') return _json([], 200);
        final data = request.data as Map;
        sent.add(data['clientRequestId'].toString());
        return _json({
          'id': 'server-${data['clientRequestId']}',
          'userId': 'user-a',
          'clientRequestId': data['clientRequestId'],
          'totalSold': data['expectedTotalSold'] ?? 100,
          'totalCost': 40,
          'totalProfit': 60,
          'commissionAmount': 0,
          'paymentMethod': 'cash',
          'items': [],
        }, 201);
      });
    final restartedQueue = newQueue();
    repository(onlineDio, restartedQueue);

    // 3. La cola sigue viendo el pendiente tras el reinicio.
    expect(
      await store.listPendingActions(
        companyId: 'company-a',
        userId: 'user-a',
        limit: null,
      ),
      hasLength(1),
    );

    // 4. Reconexión: esto es lo que dispara la app al arrancar, al volver a
    // primer plano y al recuperar conexión. No hay botón ni Centro de
    // recuperación en este camino.
    await restartedQueue.processPending();

    expect(sent, ['offline-1'], reason: 'Un solo envío, con la identidad original');
    expect(
      await store.listPendingActions(
        companyId: 'company-a',
        userId: 'user-a',
        limit: null,
      ),
      isEmpty,
      reason: 'El pendiente desaparece solo al confirmarse',
    );
    final synced = await store.listOfflineSales(
      companyId: 'company-a',
      userId: 'user-a',
      status: 'synced',
    );
    expect(synced, hasLength(1));
    expect(synced.single['serverId'], 'server-offline-1');
    expect(
      await store.listUnresolvedSaleAttempts(
        companyId: 'company-a',
        userId: 'user-a',
      ),
      isEmpty,
      reason: 'Nada que revisar: no se crea incidencia',
    );
    onlineDio.close(force: true);
    offlineDio.close(force: true);
  });

  test('tres ventas pendientes: se envían todas, una sola vez cada una', () async {
    final offlineDio = Dio()
      ..httpClientAdapter = _Adapter((request) async {
        throw DioException(
          requestOptions: request,
          type: DioExceptionType.connectionError,
        );
      });
    final queue = newQueue();
    final repo = repository(offlineDio, queue);
    await sellOffline(repo, 'offline-a', qty: 1);
    await sellOffline(repo, 'offline-b', qty: 2);
    await sellOffline(repo, 'offline-c', qty: 3);
    expect(
      await store.listPendingActions(
        companyId: 'company-a',
        userId: 'user-a',
        limit: null,
      ),
      hasLength(3),
    );

    await store.closeForTesting();
    queue.dispose();

    final sent = <String>[];
    var failingOnce = 0;
    final onlineDio = Dio()
      ..httpClientAdapter = _Adapter((request) async {
        if (request.path != '/sales') return _json([], 200);
        final data = request.data as Map;
        final key = data['clientRequestId'].toString();
        if (key == 'offline-b' && failingOnce == 0) {
          failingOnce++;
          throw DioException(
            requestOptions: request,
            type: DioExceptionType.receiveTimeout,
          );
        }
        sent.add(key);
        return _json({
          'id': 'server-$key',
          'userId': 'user-a',
          'clientRequestId': key,
          'totalSold': data['expectedTotalSold'] ?? 100,
          'totalCost': 40,
          'totalProfit': 60,
          'commissionAmount': 0,
          'paymentMethod': 'cash',
          'items': [],
        }, 201);
      });
    final restartedQueue = newQueue();
    repository(onlineDio, restartedQueue);

    await restartedQueue.processPending();
    // La que falló por timeout sigue pendiente y se reintenta con la MISMA
    // identidad (nunca con una nueva).
    final stillPending = await store.listPendingActions(
      companyId: 'company-a',
      userId: 'user-a',
      limit: null,
    );
    expect(stillPending.single.idempotencyKey, 'offline-b');
    expect(stillPending.single.status, 'error');

    await store.updatePendingAction(
      stillPending.single.copyWith(clearNextAttemptAt: true),
    );
    await restartedQueue.processPending();

    expect(sent.length, 3);
    expect(sent.toSet(), {'offline-a', 'offline-b', 'offline-c'});
    expect(
      await store.listPendingActions(
        companyId: 'company-a',
        userId: 'user-a',
        limit: null,
      ),
      isEmpty,
    );
    final synced = await store.listOfflineSales(
      companyId: 'company-a',
      userId: 'user-a',
      status: 'synced',
    );
    expect(synced, hasLength(3));
    onlineDio.close(force: true);
    offlineDio.close(force: true);
  });

  test('con pendientes acumulados, una venta nueva independiente se cobra igual', () async {
    final offlineDio = Dio()
      ..httpClientAdapter = _Adapter((request) async {
        throw DioException(
          requestOptions: request,
          type: DioExceptionType.connectionError,
        );
      });
    final queue = newQueue();
    final repo = repository(offlineDio, queue);
    await sellOffline(repo, 'block-1', qty: 1);
    await sellOffline(repo, 'block-2', qty: 2);
    await sellOffline(repo, 'block-3', qty: 3);
    // La cuarta venta es un carrito distinto: la cola no puede impedir que el
    // negocio siga vendiendo. Solo la MISMA operación sin resolver se protege.
    await sellOffline(repo, 'block-4', qty: 4);
    expect(
      await store.listPendingActions(
        companyId: 'company-a',
        userId: 'user-a',
        limit: null,
      ),
      hasLength(4),
    );
    expect(
      await store.listUnresolvedSaleAttempts(
        companyId: 'company-a',
        userId: 'user-a',
      ),
      isEmpty,
      reason: 'Una venta offline normal no es una incidencia',
    );
    queue.dispose();
    offlineDio.close(force: true);
  });

  test('respuesta perdida: el reintento reutiliza la identidad y no duplica', () async {
    final offlineDio = Dio()
      ..httpClientAdapter = _Adapter((request) async {
        throw DioException(
          requestOptions: request,
          type: DioExceptionType.connectionError,
        );
      });
    final queue = newQueue();
    final repo = repository(offlineDio, queue);
    await sellOffline(repo, 'offline-lost', qty: 1);
    await store.closeForTesting();
    queue.dispose();

    final attempts = <String>[];
    var lostOnce = false;
    final onlineDio = Dio()
      ..httpClientAdapter = _Adapter((request) async {
        if (request.path != '/sales') return _json([], 200);
        final data = request.data as Map;
        final key = data['clientRequestId'].toString();
        attempts.add(key);
        if (!lostOnce) {
          // El servidor SÍ recibió la petición, pero la respuesta se perdió.
          lostOnce = true;
          throw DioException(
            requestOptions: request,
            type: DioExceptionType.receiveTimeout,
          );
        }
        // Al reintentar con la misma identidad, el backend devuelve la MISMA
        // venta ya registrada (idempotencia); aquí se simula ese contrato.
        return _json({
          'id': 'server-once',
          'userId': 'user-a',
          'clientRequestId': key,
          'totalSold': data['expectedTotalSold'] ?? 100,
          'totalCost': 40,
          'totalProfit': 60,
          'commissionAmount': 0,
          'paymentMethod': 'cash',
          'items': [],
        }, 201);
      });
    final restartedQueue = newQueue();
    repository(onlineDio, restartedQueue);

    await restartedQueue.processPending();
    final pending = await store.listPendingActions(
      companyId: 'company-a',
      userId: 'user-a',
      limit: null,
    );
    expect(pending, hasLength(1));
    await store.updatePendingAction(
      pending.single.copyWith(clearNextAttemptAt: true),
    );
    await restartedQueue.processPending();

    expect(attempts, ['offline-lost', 'offline-lost'],
        reason: 'La clave de idempotencia nunca cambia entre reintentos');
    expect(
      await store.listPendingActions(
        companyId: 'company-a',
        userId: 'user-a',
        limit: null,
      ),
      isEmpty,
    );
    expect(
      await store.listUnresolvedSaleAttempts(
        companyId: 'company-a',
        userId: 'user-a',
      ),
      isEmpty,
    );
    onlineDio.close(force: true);
    offlineDio.close(force: true);
  });
}
