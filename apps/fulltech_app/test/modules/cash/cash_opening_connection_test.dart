import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:daleventa_pos/core/auth/token_storage.dart';
import 'package:daleventa_pos/core/models/user_model.dart';
import 'package:daleventa_pos/core/offline/offline_emergency_policy.dart';
import 'package:daleventa_pos/core/offline/offline_store.dart';
import 'package:daleventa_pos/core/offline/pending_sync_action.dart';
import 'package:daleventa_pos/core/offline/sync_queue_service.dart';
import 'package:daleventa_pos/core/usage/client_telemetry_headers.dart';
import 'package:daleventa_pos/modules/cash/cash_repository.dart';
import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const company = 'opening-company-a', user = 'opening-user-a';
  final store = OfflineStore.instance;
  late Directory root;
  late String previous;
  late SyncQueueService queue;
  late CashRepository repository;
  late TokenStorage identity;
  late OfflineEmergencyPolicy policy;
  late Dio dio;
  late bool offline, timeoutAfterPost;
  late int healthStatus, postStatus;
  late String healthResult;
  late List<RequestOptions> reads, posts;
  late String activeCompany, activeUser;
  DioExceptionType? healthException;
  DioExceptionType? postException;
  Completer<void>? healthGate;
  Completer<void>? healthEntered;

  Future<List<PendingSyncAction>> actions() =>
      store.listPendingActions(companyId: company, userId: user, limit: null);
  Future<void> waitForQueue() async {
    if (!queue.state.isProcessing) return;
    await queue.stream
        .firstWhere((state) => !state.isProcessing)
        .timeout(const Duration(seconds: 5));
  }

  CashRepository buildRepository() => CashRepository(
    dio,
    queue,
    tokenStorage: identity,
    offlineEmergencyPolicy: policy,
  );
  Future<void> grant({int ageHours = 1, String? device}) async {
    final now = DateTime.now().toUtc();
    final headers = await ClientTelemetryHeaders.instance.headers();
    await policy.recordServerValidation(
      companyId: company,
      userId: user,
      deviceFingerprint: device ?? headers['x-client-device-id']!,
      serverUtc: now.subtract(Duration(hours: ageHours)),
      observedAtUtc: now.subtract(Duration(hours: ageHours)),
      allowedOperations: ['sales.create', 'cash.open'],
      cashOpenPermit: 'synthetic-cash-opening-receipt',
    );
  }

  setUp(() async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    await store.closeForTesting();
    previous = await getDatabasesPath();
    root = await Directory.systemTemp.createTemp('fullpos-opening-policy-');
    await databaseFactory.setDatabasesPath(root.path);
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    identity = TokenStorage();
    activeCompany = company;
    activeUser = user;
    await identity.saveUserSnapshot(
      UserModel.fromJson({
        'id': user,
        'companyId': company,
        'email': 'opening@example.test',
        'nombreCompleto': 'Synthetic operator',
      }),
    );
    policy = OfflineEmergencyPolicy(sealStore: _MemorySealStore());
    queue = SyncQueueService(
      store,
      scopeResolver: () async =>
          OfflineSyncScope(companyId: activeCompany, userId: activeUser),
    );
    offline = false;
    timeoutAfterPost = false;
    healthStatus = 200;
    healthResult = 'ok';
    postStatus = 201;
    reads = [];
    posts = [];
    healthGate = null;
    healthEntered = null;
    healthException = null;
    postException = null;
    dio = Dio(BaseOptions(baseUrl: 'http://127.0.0.1:46559'))
      ..httpClientAdapter = _Adapter((request) async {
        if (request.method == 'GET') {
          expect(request.path, '/health');
          expect(request.extra['disableRetry'], isTrue);
          expect(request.extra['disableOfflineCache'], isTrue);
          expect(request.extra['disableOfflineFastFail'], isTrue);
          reads.add(request);
          healthEntered?.complete();
          if (healthGate != null) await healthGate!.future;
          if (healthException != null) {
            throw DioException(requestOptions: request, type: healthException!);
          }
          if (offline) {
            throw DioException.connectionError(
              requestOptions: request,
              reason: 'Synthetic outage',
            );
          }
          return _json({'status': healthResult}, healthStatus);
        }
        posts.add(request);
        expect(request.path, '/cash/sessions/open');
        expect(request.extra['disableRetry'], isTrue);
        final before = await store.listPendingActions(
          companyId: activeCompany,
          userId: activeUser,
          limit: null,
        );
        final body = request.data as Map;
        final currentAttempt = before.singleWhere(
          (row) => row.payload['clientSessionId'] == body['clientSessionId'],
        );
        expect(
          currentAttempt.payload['clientSessionId'],
          body['clientSessionId'],
        );
        if (timeoutAfterPost) {
          throw DioException(
            requestOptions: request,
            type: DioExceptionType.receiveTimeout,
          );
        }
        if (postException != null) {
          throw DioException(
            requestOptions: request,
            type: postException!,
            response: Response(requestOptions: request, statusCode: postStatus),
          );
        }
        return _json({
          'userId': activeUser,
          'shiftId': body['clientSessionId'],
          'status': 'OPEN',
          'openingAmount': body['openingAmount'],
          'openedAt':
              body['openedAt'] ?? DateTime.now().toUtc().toIso8601String(),
          'businessDate': '2026-12-01',
        }, postStatus);
      });
    repository = buildRepository();
  });
  tearDown(() async {
    await waitForQueue();
    queue.dispose();
    dio.close(force: true);
    await store.closeForTesting();
    await databaseFactory.setDatabasesPath(previous);
    expect(
      root.absolute.path.startsWith(
        '${Directory.systemTemp.absolute.path}${Platform.pathSeparator}',
      ),
      isTrue,
    );
    await root.delete(recursive: true);
  });

  for (final age in [1, 49]) {
    test(
      'online does not use a cached offline receipt, age=$age hours',
      () async {
        await grant(ageHours: age);
        final result = await repository.openSession(openingAmount: 7);
        expect(result.isOpen, isTrue);
        expect(reads, hasLength(1));
        final body = posts.single.data as Map;
        expect(body.containsKey('offlineOpenPermit'), isFalse);
        expect(body.containsKey('openedAt'), isFalse);
        expect(body.containsKey('deviceFingerprint'), isFalse);
        expect(await actions(), isEmpty);
        expect(repository.lastStateFromCache, isFalse);
      },
    );
  }

  test(
    'offline opening queues its original scoped receipt and replays once',
    () async {
      await grant();
      offline = true;
      final result = await repository.openSession(openingAmount: 7);
      await waitForQueue();
      expect(posts, isEmpty);
      expect(repository.lastStateFromCache, isTrue);
      final original = (await actions()).single;
      expect(
        original.payload['offlineOpenPermit'],
        'synthetic-cash-opening-receipt',
      );
      expect(original.payload['clientSessionId'], result.shiftId);
      expect(original.payload['openedAt'], result.openedAt.toIso8601String());
      expect(original.companyId, company);
      expect(original.userId, user);
      expect(original.isAutomaticallyRetryable, isTrue);
      offline = false;
      repository.registerSyncHandlers();
      await queue.processPending();
      expect(posts, hasLength(1));
      expect(
        (posts.single.data as Map)['openedAt'],
        original.payload['openedAt'],
      );
      expect(
        (posts.single.data as Map)['offlineOpenPermit'],
        original.payload['offlineOpenPermit'],
      );
      expect(await actions(), isEmpty);
      await queue.processPending();
      expect(posts, hasLength(1));
    },
  );

  for (final mode in ['missing', 'expired', 'other-device', 'other-company']) {
    test(
      'offline fails before POST and journaling for $mode authorization',
      () async {
        if (mode != 'missing') {
          await grant(
            ageHours: mode == 'expired' ? 49 : 1,
            device: mode == 'other-device' ? 'different-device' : null,
          );
        }
        if (mode == 'other-company') {
          activeCompany = 'opening-company-b';
          activeUser = 'opening-user-b';
          await identity.saveUserSnapshot(
            UserModel.fromJson({
              'id': activeUser,
              'companyId': activeCompany,
              'email': 'b@example.test',
              'nombreCompleto': 'Other operator',
            }),
          );
        }
        offline = true;
        await expectLater(
          repository.openSession(openingAmount: 7),
          throwsException,
        );
        expect(posts, isEmpty);
        expect(await actions(), isEmpty);
        expect(
          await store.listPendingActions(
            companyId: activeCompany,
            userId: activeUser,
            limit: null,
          ),
          isEmpty,
        );
      },
    );
  }

  for (final response in [401, 403]) {
    test('health HTTP $response never grants an offline opening', () async {
      await grant();
      healthStatus = response;
      await expectLater(
        repository.openSession(openingAmount: 7),
        throwsException,
      );
      expect(posts, isEmpty);
      expect(await actions(), isEmpty);
    });
  }
  test('unexpected health payload fails closed', () async {
    healthResult = 'unavailable';
    await expectLater(
      repository.openSession(openingAmount: 7),
      throwsException,
    );
    expect(posts, isEmpty);
    expect(await actions(), isEmpty);
  });

  test(
    'read-only health 503 permits a valid offline opening, without POST',
    () async {
      await grant();
      healthStatus = 503;
      final result = await repository.openSession(openingAmount: 7);
      await waitForQueue();
      expect(result.isOpen, isTrue);
      expect(repository.lastStateFromCache, isTrue);
      expect(posts, isEmpty);
      expect(
        (await actions()).single.payload['offlineOpenPermit'],
        'synthetic-cash-opening-receipt',
      );
    },
  );

  for (final error in [
    DioExceptionType.badCertificate,
    DioExceptionType.cancel,
    DioExceptionType.unknown,
  ]) {
    test('health $error never downgrades to an offline opening', () async {
      await grant();
      healthException = error;
      await expectLater(
        repository.openSession(openingAmount: 7),
        throwsException,
      );
      expect(posts, isEmpty);
      expect(await actions(), isEmpty);
    });
  }

  for (final failure in ['timeout', '500', '408', 'invalid-200']) {
    test(
      'POST $failure preserves identity without creating an offline shift',
      () async {
        await grant();
        timeoutAfterPost = failure == 'timeout';
        postStatus = failure == 'timeout'
            ? 201
            : failure == 'invalid-200'
            ? 200
            : int.parse(failure);
        if (failure == 'invalid-200') postException = DioExceptionType.unknown;
        await expectLater(
          repository.openSession(openingAmount: 7),
          throwsException,
        );
        final original = (await actions()).single;
        expect(original.permanent, isTrue);
        expect(original.status, 'requires_action');
        expect(original.payload.containsKey('offlineOpenPermit'), isFalse);
        expect(repository.lastStateFromCache, isFalse);
        await store.closeForTesting();
        repository = buildRepository();
        await expectLater(
          repository.openSession(openingAmount: 7),
          throwsException,
        );
        expect(posts, hasLength(1));
        expect(reads, hasLength(1));
        expect((await actions()).single.payload, original.payload);
        repository.registerSyncHandlers();
        await queue.processPending();
        expect(posts, hasLength(1));
      },
    );
  }

  test('double tap during preflight cannot issue a second opening', () async {
    healthGate = Completer<void>();
    healthEntered = Completer<void>();
    final first = repository.openSession(openingAmount: 7);
    await healthEntered!.future;
    await expectLater(
      repository.openSession(openingAmount: 7),
      throwsException,
    );
    healthGate!.complete();
    await first;
    expect(posts, hasLength(1));
    expect(await actions(), isEmpty);
  });

  test(
    'an explicit 403 stays in history but does not block a new online opening',
    () async {
      await grant();
      postStatus = 403;
      await expectLater(
        repository.openSession(openingAmount: 7),
        throwsException,
      );
      final rejected = (await actions()).single;
      expect(rejected.status, 'failed');
      postStatus = 201;
      await repository.openSession(openingAmount: 7);
      expect(posts, hasLength(2));
      expect((await actions()).single.toMap(), rejected.toMap());
      repository.registerSyncHandlers();
      await queue.processPending();
      expect(posts, hasLength(2));
    },
  );

  test(
    'an uncertain opening in A does not block or change company B',
    () async {
      timeoutAfterPost = true;
      await expectLater(
        repository.openSession(openingAmount: 7),
        throwsException,
      );
      final original = (await actions()).single;
      activeCompany = 'opening-company-b';
      activeUser = 'opening-user-b';
      await identity.saveUserSnapshot(
        UserModel.fromJson({
          'id': activeUser,
          'companyId': activeCompany,
          'email': 'b@example.test',
          'nombreCompleto': 'Other operator',
        }),
      );
      timeoutAfterPost = false;
      await repository.openSession(openingAmount: 8);
      expect(posts, hasLength(2));
      expect((await actions()).single.toMap(), original.toMap());
      expect(
        await store.listPendingActions(
          companyId: activeCompany,
          userId: activeUser,
          limit: null,
        ),
        isEmpty,
      );
    },
  );

  test(
    'changing owner during preflight prevents every financial POST',
    () async {
      healthGate = Completer<void>();
      healthEntered = Completer<void>();
      final first = repository.openSession(openingAmount: 7);
      final expectation = expectLater(first, throwsException);
      await healthEntered!.future;
      activeCompany = 'opening-company-b';
      activeUser = 'opening-user-b';
      healthGate!.complete();
      await expectation;
      expect(posts, isEmpty);
      expect(await actions(), isEmpty);
    },
  );
  for (final loseResponse in [false, true]) {
    test(
      'real localhost HTTP, SQLite journal, lost response=$loseResponse',
      () async {
        await grant();
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() async => server.close(force: true));
        var accepted = 0;
        final originalBodies = <Map<String, dynamic>>[];
        server.listen((request) async {
          if (request.method == 'GET' && request.uri.path == '/health') {
            request.response.headers.contentType = ContentType.json;
            request.response.write('{"status":"ok"}');
            await request.response.close();
            return;
          }
          expect(request.method, 'POST');
          expect(request.uri.path, '/cash/sessions/open');
          final body =
              jsonDecode(await utf8.decoder.bind(request).join())
                  as Map<String, dynamic>;
          originalBodies.add(body);
          expect(
            (await actions()).single.payload['clientSessionId'],
            body['clientSessionId'],
          );
          accepted++;
          if (loseResponse) {
            final socket = await request.response.detachSocket(
              writeHeaders: false,
            );
            socket.destroy();
            return;
          }
          request.response.statusCode = 201;
          request.response.headers.contentType = ContentType.json;
          request.response.write(
            jsonEncode({
              'userId': user,
              'shiftId': body['clientSessionId'],
              'status': 'OPEN',
              'openingAmount': body['openingAmount'],
              'openedAt': DateTime.now().toUtc().toIso8601String(),
              'businessDate': '2026-12-01',
            }),
          );
          await request.response.close();
        });
        dio.close(force: true);
        dio =
            Dio(
                BaseOptions(
                  baseUrl: 'http://127.0.0.1:${server.port}',
                  connectTimeout: const Duration(seconds: 3),
                  receiveTimeout: const Duration(seconds: 3),
                ),
              )
              ..httpClientAdapter = IOHttpClientAdapter(
                createHttpClient: _loopbackClient,
              );
        repository = buildRepository();
        if (loseResponse) {
          await expectLater(
            repository.openSession(openingAmount: 7),
            throwsException,
          );
          await store.closeForTesting();
          final saved = (await actions()).single;
          expect(saved.status, 'requires_action');
          expect(
            saved.payload['clientSessionId'],
            originalBodies.single['clientSessionId'],
          );
          repository = buildRepository();
          await expectLater(
            repository.openSession(openingAmount: 7),
            throwsException,
          );
          repository.registerSyncHandlers();
          await queue.processPending();
        } else {
          final result = await repository.openSession(openingAmount: 7);
          expect(result.shiftId, originalBodies.single['clientSessionId']);
          expect(await actions(), isEmpty);
        }
        expect(accepted, 1);
        expect(originalBodies.single.containsKey('offlineOpenPermit'), isFalse);
        expect(originalBodies.single.containsKey('openedAt'), isFalse);
      },
    );
  }

  test(
    'real connection refused before POST permits only an authorized offline opening',
    () async {
      await grant();
      final unavailable = await HttpServer.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      final port = unavailable.port;
      await unavailable.close(force: true);
      dio.close(force: true);
      dio =
          Dio(
              BaseOptions(
                baseUrl: 'http://127.0.0.1:$port',
                connectTimeout: const Duration(seconds: 3),
              ),
            )
            ..httpClientAdapter = IOHttpClientAdapter(
              createHttpClient: _loopbackClient,
            );
      repository = buildRepository();
      final result = await repository.openSession(openingAmount: 7);
      await waitForQueue();
      expect(result.isOpen, isTrue);
      expect(repository.lastStateFromCache, isTrue);
      final saved = (await actions()).single;
      expect(saved.isAutomaticallyRetryable, isTrue);
      expect(
        saved.payload['offlineOpenPermit'],
        'synthetic-cash-opening-receipt',
      );
      expect(saved.payload['clientSessionId'], result.shiftId);
    },
  );
}

ResponseBody _json(Object data, int status) => ResponseBody.fromString(
  jsonEncode(data),
  status,
  headers: {
    Headers.contentTypeHeader: [Headers.jsonContentType],
  },
);

// These three cases use only a disposable loopback server, outside the widget
// binding's default HTTP-400 fake. No application networking policy is changed.
HttpClient _loopbackClient() => HttpOverrides.runWithHttpOverrides(
  () => HttpClient(),
  _LoopbackHttpOverrides(),
);

class _LoopbackHttpOverrides extends HttpOverrides {}

class _Adapter implements HttpClientAdapter {
  _Adapter(this.reply);
  final Future<ResponseBody> Function(RequestOptions) reply;
  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) => reply(options);
  @override
  void close({bool force = false}) {}
}

class _MemorySealStore implements OfflineEmergencySealStore {
  final Map<String, String> values = {};
  @override
  Future<String?> read(String key) async => values[key];
  @override
  Future<void> write(String key, String value) async {
    values[key] = value;
  }
}
