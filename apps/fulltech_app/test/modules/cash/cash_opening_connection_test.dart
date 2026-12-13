import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:daleventa_pos/core/auth/token_storage.dart';
import 'package:daleventa_pos/core/auth/auth_repository.dart';
import 'package:daleventa_pos/core/auth/operation_scope.dart';
import 'package:daleventa_pos/core/offline/recovery_review_repository.dart';
import 'package:daleventa_pos/core/offline/recovery_review_publisher.dart';
import 'package:daleventa_pos/core/offline/sale_attempt_reconciliation_providers.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:daleventa_pos/core/cache/local_json_cache.dart';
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
  Map<String, dynamic>? openingProof;
  int recoveryReads = 0;
  int proofStatus = 200;
  final recoveryIds = <String>[];
  Future<void> Function()? beforeProof;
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
    openingProof = null;
    recoveryReads = 0;
    proofStatus = 200;
    recoveryIds.clear();
    beforeProof = null;
    dio = Dio(BaseOptions(baseUrl: 'http://127.0.0.1:46559'))
      ..httpClientAdapter = _Adapter((request) async {
        if (request.method == 'GET') {
          if (request.path.startsWith('/cash/opening-attempts/')) {
            recoveryReads++;
            final id = request.path.split('/').last;
            recoveryIds.add(id);
            await beforeProof?.call();
            return _json({
              'clientSessionId': id,
              'companyId': activeCompany,
              'userId': activeUser,
              'status': 'UNKNOWN',
              'matchesExpected': false,
              ...?openingProof,
            }, proofStatus);
          }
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

  Future<PendingSyncAction> uncertainOpening() async {
    timeoutAfterPost = true;
    await expectLater(
      repository.openSession(openingAmount: 7),
      throwsException,
    );
    timeoutAfterPost = false;
    await store.closeForTesting();
    repository = buildRepository();
    return (await actions()).single;
  }

  Map<String, dynamic> confirmedOpening(
    PendingSyncAction action, {
    bool closed = false,
  }) {
    final id = action.payload['clientSessionId'];
    return {
      'status': closed ? 'CONFIRMED_CLOSED' : 'CONFIRMED_OPEN',
      'matchesExpected': true,
      'openingAmount': 7,
      if (closed) 'closedAt': DateTime.now().toUtc().toIso8601String(),
      'session': {
        'shiftId': id,
        'userId': activeUser,
        'status': closed ? 'CLOSED' : 'OPEN',
        'openedAt': DateTime.now().toUtc().toIso8601String(),
        'businessDate': '2026-12-12',
      },
    };
  }

  test(
    'closed original opening is archived and allows a genuinely new opening after restart',
    () async {
      final original = await uncertainOpening();
      openingProof = confirmedOpening(original, closed: true);
      final opened = await repository.openSession(openingAmount: 12);
      expect(opened.shiftId, isNot(original.payload['clientSessionId']));
      expect(posts, hasLength(2));
      expect((posts.last.data as Map)['openingAmount'], 12);
      final archived = (await actions()).single;
      expect(archived.id, original.id);
      expect(archived.status, 'review_resolved');
      expect(archived.payload['openingReconciliation'], isA<Map>());
    },
  );
  test('confirmed original open is recovered without another POST', () async {
    final original = await uncertainOpening();
    openingProof = confirmedOpening(original);
    final opened = await repository.openSession(openingAmount: 999);
    expect(opened.shiftId, original.payload['clientSessionId']);
    expect(posts, hasLength(1));
    expect((await actions()).single.status, 'review_resolved');
  });
  test('absent opening retries only its original UUID and amount', () async {
    final original = await uncertainOpening();
    openingProof = {
      'status': 'NOT_FOUND',
      'matchesExpected': false,
      'currentSession': null,
    };
    final opened = await repository.openSession(openingAmount: 999);
    expect(opened.shiftId, original.payload['clientSessionId']);
    expect(posts, hasLength(2));
    expect((posts.last.data as Map)['openingAmount'], 7);
    expect((posts.last.data as Map).containsKey('offlineOpenPermit'), isFalse);
    expect((await actions()).single.status, 'review_resolved');
  });
  test(
    'unknown original remains durable and background checks have a cooldown',
    () async {
      final original = await uncertainOpening();
      await repository.reconcilePendingOpenings();
      await repository.reconcilePendingOpenings();
      expect(recoveryReads, 1);
      expect((await actions()).single.payload, original.payload);
      expect(posts, hasLength(1));
    },
  );
  test('many uncertain openings cannot starve later identities on successive passes', () async {
    final original=await uncertainOpening();
    for(var i=1;i<=24;i++) {
      final id='00000000-0000-4000-8000-${i.toString().padLeft(12,'0')}';
      await store.putPendingAction(PendingSyncAction.fromMap({...original.toMap(),'id':'cash.open:$id',
        'idempotencyKey':'cash.open:$id','entityId':id,'operationFingerprint':'opening-$i',
        'payload':{...original.payload,'clientSessionId':id}}),requireDatabase:true);
    }
    await expectLater(repository.openSession(openingAmount:7),throwsException);
    await expectLater(repository.openSession(openingAmount:7),throwsException);
    expect(recoveryIds.toSet(),hasLength(25));
    expect(posts,hasLength(1));
  });
  test('server rate limit is respected even when opening is pressed again', () async {
    await uncertainOpening();proofStatus=429;
    await repository.reconcilePendingOpenings();
    await expectLater(repository.openSession(openingAmount:7),throwsException);
    await repository.reconcilePendingOpenings();
    expect(recoveryReads,1);expect(posts,hasLength(1));
  });
  test('a newer journal entry cannot be overwritten by delayed opening proof', () async {
    final original=await uncertainOpening();openingProof=confirmedOpening(original);
    beforeProof=()async {
      await store.updatePendingAction(original.copyWith(payload:{...original.payload,'newEvidence':true}));
    };
    await expectLater(repository.openSession(openingAmount:7),throwsException);
    expect((await actions()).single.payload['newEvidence'],isTrue);
    expect((await actions()).single.status,'requires_action');expect(posts,hasLength(1));
  });
  test('manual recovery of an offline opening preserves its signed original receipt', () async {
    await grant();offline=true;
    await repository.openSession(openingAmount:7);await waitForQueue();
    final original=(await actions()).single;
    await store.updatePendingAction(original.copyWith(status:'requires_action',permanent:true));
    offline=false;openingProof={'status':'NOT_FOUND','matchesExpected':false,'currentSession':null};
    await repository.openSession(openingAmount:999);
    final body=posts.single.data as Map;
    for(final key in ['clientSessionId','openingAmount','openedAt','offlineOpenPermit','deviceFingerprint']) {
      expect(body[key],original.payload[key],reason:key);
    }
    expect((await actions()).single.status,'review_resolved');
  });
  test('a closed original adopts the verified current shift without an extra POST', () async {
    final original=await uncertainOpening();
    const currentId='99999999-9999-4999-8999-999999999999';
    openingProof={...confirmedOpening(original,closed:true),
      'currentSession':{'shiftId':currentId,'userId':activeUser,'status':'OPEN','openingAmount':25,
        'openedAt':DateTime.now().toUtc().toIso8601String(),'businessDate':'2026-12-12'}};
    final result=await repository.openSession(openingAmount:999);
    expect(result.shiftId,currentId);expect(posts,hasLength(1));
    expect((await actions()).single.status,'review_resolved');
    expect((await LocalJsonCache().readMap('cash.active.session'))?['openingAmount'],25);
  });
  test('background opening confirmation cannot erase a pending-close barrier', () async {
    final original=await uncertainOpening();openingProof=confirmedOpening(original);
    final cache=LocalJsonCache();
    await cache.writeMap('cash.active.session',{'pendingClose':true,'activeSession':openingProof!['session']});
    await repository.reconcilePendingOpenings();
    expect((await cache.readMap('cash.active.session'))?['pendingClose'],isTrue);
    await expectLater(repository.openSession(openingAmount:7),throwsException);
    expect(posts,hasLength(1));
  });
  for (final mismatch in ['amount', 'user', 'company']) {
    test(
      'recovery rejects $mismatch discrepancy without another opening',
      () async {
        final original = await uncertainOpening();
        openingProof = {
          ...confirmedOpening(original),
          if (mismatch == 'amount') 'openingAmount': 8,
          if (mismatch == 'user') 'userId': 'another-user',
          if (mismatch == 'company') 'companyId': 'another-company',
        };
        await expectLater(
          repository.openSession(openingAmount: 7),
          throwsException,
        );
        expect((await actions()).single.payload, original.payload);
        expect(posts, hasLength(1));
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
          if (request.method == 'GET' &&
              request.uri.path.startsWith('/cash/opening-attempts/')) {
            final original = originalBodies.single;
            request.response.headers.contentType = ContentType.json;
            request.response.write(
              jsonEncode({
                'clientSessionId': original['clientSessionId'],
                'companyId': company,
                'userId': user,
                'status': 'CONFIRMED_OPEN',
                'matchesExpected': true,
                'openingAmount': 7,
                'session': {
                  'shiftId': original['clientSessionId'],
                  'userId': user,
                  'status': 'OPEN',
                  'openedAt': DateTime.now().toUtc().toIso8601String(),
                  'businessDate': '2026-12-12',
                },
              }),
            );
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
          final recovered = await repository.openSession(openingAmount: 7);
          expect(recovered.shiftId, saved.payload['clientSessionId']);
          expect((await actions()).single.status, 'review_resolved');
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
  test('existing turn from another device is freshly verified without another unresolved opening', () async {
    const existing='99999999-9999-4999-8999-999999999999';
    var financialPosts=0;
    dio.httpClientAdapter=_Adapter((request) async {
      if(request.path=='/health') return _json({'status':'ok'},200);
      final current={'userId':user,'shiftId':existing,'status':'OPEN','openingAmount':25,
        'openedAt':DateTime.now().toUtc().toIso8601String(),'businessDate':'2026-12-12'};
      if(request.method=='GET') {
        return _json({'clientSessionId':request.path.split('/').last,'companyId':company,'userId':user,
          'status':'NOT_FOUND','matchesExpected':false,'currentSession':current},200);
      }
      financialPosts++;
      return _json(current,201);
    });
    final result=await repository.openSession(openingAmount:7);
    expect(result.shiftId,existing);expect(result.userId,user);
    final pending=await actions();
    expect(pending.where((a)=>a.status!='review_resolved'),isEmpty);
    expect(pending.single.payload['openingReconciliation'],containsPair('created',false));
    expect((await LocalJsonCache().readMap('cash.active.session'))?['openingAmount'],25);
    expect(financialPosts,1);
  });

  test('an opening in flight cannot be published as a recovery case', () async {
    healthEntered=Completer<void>();healthGate=Completer<void>();
    final open=repository.openSession(openingAmount:7);
    await healthEntered!.future;
    expect(CashRepository.openingInProgressFor(company,user),isTrue);
    final sent=<String>[];
    final now=DateTime.now().toUtc();
    final publisher=RecoveryReviewPublisher(owner:()async=>OperationScope(company,user),
      list:(_)async=>[PendingSyncAction(id:'cash.open:foreground',type:'cash.open',scope:'cash',companyId:company,userId:user,
        payload:{'clientSessionId':'foreground','openingAmount':7},status:'requires_action',permanent:true,attempts:0,createdAt:now,updatedAt:now)],
      submit:(a)async{sent.add(a.id);});
    await publisher.runOnce();expect(sent,isEmpty);
    healthGate!.complete();await open;
    expect(CashRepository.openingInProgressFor(company,user),isFalse);
    await publisher.runOnce();expect(sent,['cash.open:foreground']);
  });

  for(final fault in ['company','user','identity','amount','multiple-open','lookup-403']) {
    test('existing turn is never adopted with contradictory $fault evidence', () async {
      const existing='99999999-9999-4999-8999-999999999999';
      var postsSent=0;
      final current={'userId':user,'shiftId':existing,'status':'OPEN','openingAmount':25,
        'openedAt':DateTime.now().toUtc().toIso8601String(),'businessDate':'2026-12-12'};
      dio.httpClientAdapter=_Adapter((request)async {
        if(request.path=='/health')return _json({'status':'ok'},200);
        if(request.method=='POST'){postsSent++;return _json(current,201);}
        return _json({'clientSessionId':request.path.split('/').last,
          'companyId':fault=='company'?'another-company':company,'userId':fault=='user'?'another-user':user,
          'status':fault=='multiple-open'?'REQUIRES_REVIEW':'NOT_FOUND','matchesExpected':false,
          'currentSession':{...current,if(fault=='identity')'shiftId':'another-session',if(fault=='amount')'openingAmount':26}},
          fault=='lookup-403'?403:200);
      });
      await expectLater(repository.openSession(openingAmount:7),throwsException);
      expect(postsSent,1);expect((await actions()).single.status,'requires_action');
      expect((await LocalJsonCache().readMap('cash.active.session'))?['activeSession'],isNull);
    });
  }

  test('failed opening releases the foreground publication guard', ()async {
    healthStatus=403;
    await expectLater(repository.openSession(openingAmount:7),throwsException);
    expect(CashRepository.openingInProgressFor(company,user),isFalse);
  });

  test('shared recovery flight cannot return another account turn through openSession', () async {
    final original=await uncertainOpening();openingProof=confirmedOpening(original);
    await waitForQueue();queue.dispose();
    final audited=_RecoveryGatedQueue(store,scopeResolver:()async=>OfflineSyncScope(companyId:activeCompany,userId:activeUser));
    queue=audited;repository=buildRepository();audited.pause=true;
    final previous=repository.reconcilePendingOpenings().then((value)=>value,onError:(Object _) => null);
    await audited.entered.future;
    activeCompany='opening-company-b';activeUser='opening-user-b';
    await identity.saveUserSnapshot(UserModel.fromJson({'id':activeUser,'companyId':activeCompany,
      'email':'other@example.test','nombreCompleto':'Other synthetic account'}));
    final next=repository.openSession(openingAmount:7);
    await Future<void>.delayed(const Duration(milliseconds:50));
    audited.release.complete();await previous;
    final result=await next;
    expect(result.userId,activeUser);
    expect(result.shiftId,isNot(original.payload['clientSessionId']));
  });

  for(final outcome in ['confirmed','deleted','newer-evidence']) {
    test('late UNKNOWN cannot overwrite $outcome after publisher confirmation', () async {
      final now=DateTime.now().toUtc();
      final action=PendingSyncAction(id:'sales.attempt:race-sale',type:'sales.attempt',scope:'sales',
        companyId:company,userId:user,idempotencyKey:'race-sale',entityId:'race-sale',
        payload:{'expectedTotalSold':2033},status:'requires_action',permanent:true,attempts:0,createdAt:now,updatedAt:now);
      await store.putPendingAction(action,requireDatabase:true);
      final entered=Completer<void>(),release=Completer<void>();
      dio.httpClientAdapter=_Adapter((request) async {
        if(request.method=='GET') {
          entered.complete();await release.future;
          return _json({'status':'UNKNOWN','clientRequestId':'race-sale','guidance':'INCONCLUSIVE'},200);
        }
        expect(request.path,'/recovery/reviews');
        return _json({'id':'review-race','companyId':company,'sourceUserId':user,'sourceActionId':action.id,
          'actionType':'sales.create','operationId':'race-sale','originalSessionId':null,'expectedAmount':2033,
          'status':'RESOLVED_REGISTERED','financiallyConfirmed':true,'registeredEntityId':'existing-sale'},200);
      });
      final container=ProviderContainer(overrides:[dioProvider.overrideWithValue(dio),
        offlineStoreProvider.overrideWithValue(store),tokenStorageProvider.overrideWithValue(identity)]);
      addTearDown(container.dispose);
      final check=container.read(saleAttemptReconcilerProvider).verify(action);
      await entered.future;
      await RecoveryReviewRepository(dio,store,tokenStorage:identity).submit(action);
      expect((await actions()).single.status,'review_resolved');
      if(outcome=='deleted')await store.removePendingAction(action.id);
      if(outcome=='newer-evidence') {
        final saved=(await actions()).single;
        await store.updatePendingAction(saved.copyWith(payload:{...saved.payload,'newEvidence':'keep'}));
      }
      release.complete();await check;
      if(outcome=='deleted') { expect(await actions(),isEmpty); }
      else {
        final saved=(await actions()).single;
        expect(saved.status,'review_resolved');expect(saved.payload['recoveryReviewStatus'],'RESOLVED_REGISTERED');
        if(outcome=='newer-evidence')expect(saved.payload['newEvidence'],'keep');
      }
    });
  }

  test('ninety publisher confirmations survive concurrent delayed reconciliation', () async {
    final now=DateTime.now().toUtc();
    final rows=List.generate(90,(i)=>PendingSyncAction(id:'sales.attempt:concurrent-$i',type:'sales.attempt',scope:'sales',
      companyId:company,userId:user,idempotencyKey:'concurrent-$i',entityId:'concurrent-$i',payload:{'expectedTotalSold':2033},
      status:'requires_action',permanent:true,attempts:0,createdAt:now,updatedAt:now));
    for(final action in rows){await store.putPendingAction(action,requireDatabase:true);}
    final entered=Completer<void>(),release=Completer<void>();
    var queries=0,metadataPosts=0;
    dio.httpClientAdapter=_Adapter((request) async {
      if(request.method=='GET') {
        queries++;if(!entered.isCompleted)entered.complete();await release.future;
        final id=request.path.split('/').reversed.skip(1).first;
        return _json({'status':'UNKNOWN','clientRequestId':id,'guidance':'INCONCLUSIVE'},200);
      }
      expect(request.path,'/recovery/reviews');metadataPosts++;
      final body=request.data as Map;
      return _json({'id':'review-${body['operationId']}','companyId':company,'sourceUserId':user,
        'sourceActionId':body['sourceActionId'],'actionType':'sales.create','operationId':body['operationId'],
        'originalSessionId':null,'expectedAmount':2033,'status':'RESOLVED_REGISTERED','financiallyConfirmed':true,
        'registeredEntityId':'existing-${body['operationId']}'},200);
    });
    final container=ProviderContainer(overrides:[dioProvider.overrideWithValue(dio),
      offlineStoreProvider.overrideWithValue(store),tokenStorageProvider.overrideWithValue(identity)]);
    addTearDown(container.dispose);
    final check=container.read(saleAttemptReconcilerProvider).syncPendingAttempts(companyId:company,userId:user,maxAttempts:90);
    await entered.future;
    final reviews=RecoveryReviewRepository(dio,store,tokenStorage:identity);
    for(final action in rows){await reviews.submit(action);}
    expect((await actions()).where((a)=>a.status!='review_resolved'),isEmpty);
    release.complete();await check;
    expect(await store.listUnresolvedSaleAttempts(companyId:company,userId:user),isEmpty);
    expect((await actions()).where((a)=>a.status=='review_resolved'),hasLength(90));
    expect(metadataPosts,90);expect(queries,90);
    expect(await store.listSaleAttemptAudit(companyId:company,limit:200),hasLength(90));
  });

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

class _RecoveryGatedQueue extends SyncQueueService {
  _RecoveryGatedQueue(super.store, {super.scopeResolver});
  bool pause = false;
  final entered = Completer<void>(), release = Completer<void>();
  @override
  Future<void> refreshStats() async {
    if (pause) {
      if (!entered.isCompleted) entered.complete();
      await release.future;
    } else {
      await super.refreshStats();
    }
  }
}
