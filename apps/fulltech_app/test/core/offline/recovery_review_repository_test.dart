import 'dart:convert';
import 'dart:typed_data';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:daleventa_pos/core/auth/token_storage.dart';
import 'package:daleventa_pos/core/models/user_model.dart';
import 'package:daleventa_pos/core/offline/offline_store.dart';
import 'package:daleventa_pos/core/offline/pending_sync_action.dart';
import 'package:daleventa_pos/core/offline/recovery_review_repository.dart';
import 'package:daleventa_pos/core/offline/pos_sale_identity.dart';
import 'package:daleventa_pos/core/offline/sale_attempt_audit.dart';
import 'package:daleventa_pos/core/storage/local_database_path.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late OfflineStore store;
  late PendingSyncAction action;
  late Dio dio;
  late RecoveryReviewRepository repository;
  late Map<String, dynamic> reply;
  late List<String> paths;
  late String databaseFileName;
  setUp(() async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    SharedPreferences.setMockInitialValues({});
    await TokenStorage().saveUserSnapshot(
      UserModel.fromJson({
        'id': 'user-a',
        'companyId': 'company-a',
        'email': 'fixture@example.test',
        'nombreCompleto': 'Fixture',
      }),
    );
    databaseFileName='review_${DateTime.now().microsecondsSinceEpoch}.db';
    store = OfflineStore.forTesting(databaseFileName);
    final now = DateTime.now().toUtc();
    action = PendingSyncAction(
      id: 'blocked-a',
      type: 'cash.movement',
      scope: 'cash',
      companyId: 'company-a',
      userId: 'user-a',
      idempotencyKey: 'operation-a',
      payload: {
        'operationId': 'operation-a',
        'sessionId': 'shift-a',
        'amount': 7,
        'type': 'IN',
        'offlineOpenPermit': 'must-not-be-transmitted',
        'accessToken': 'must-not-be-transmitted',
      },
      status: 'requires_action',
      permanent: true,
      attempts: 1,
      createdAt: now,
      updatedAt: now,
    );
    await store.putPendingAction(action, requireDatabase: true);
    reply = {
      'id': 'review-a',
      'companyId': 'company-a',
      'sourceUserId': 'user-a',
      'sourceActionId': 'blocked-a',
      'actionType': 'cash.movement',
      'operationId': 'operation-a',
      'originalSessionId': 'shift-a',
      'expectedAmount': 7,
      'status': 'OPEN',
      'version': 1,
      'financiallyConfirmed': false,
      'needsIntervention': true,
    };
    paths = [];
    dio = Dio()
      ..httpClientAdapter = _Adapter((request) {
        paths.add(request.path);
        return reply;
      });
    repository = RecoveryReviewRepository(dio, store);
  });
  tearDown(() async {
    dio.close(force: true);
    await store.closeForTesting();
  });
  Future<PendingSyncAction> persisted() async =>
      (await store.listPendingActions(
        companyId: 'company-a',
        userId: 'user-a',
        limit: null,
      )).singleWhere((row) => row.id == action.id);

  Future<void> prepareClosure() async {
    await store.removePendingAction(action.id);
    action=PendingSyncAction.fromMap({...action.toMap(),'type':'sales.attempt','scope':'sales',
      'payload':{'clientRequestId':'operation-a','expectedTotalSold':7,'originCashSessionId':'shift-a'}});
    await store.putPendingAction(action,requireDatabase:true);
    reply={...reply,'actionType':'sales.create','status':'RESOLVED_UNREGISTERED',
      'registeredEntityId':null,'retryFinancialOperation':false,'needsIntervention':false,
      'registrationClosure':{'mechanism':'sale-request-closure-v1','companyId':'company-a',
        'sourceUserId':'user-a','clientRequestId':'operation-a','expectedTotalSold':7,
        'closedAt':DateTime.now().toUtc().toIso8601String(),'lateSubmissionBlocked':true}};
  }
  test('typed negative registration proof archives the attempt without asserting a payment or replaying it',()async{
    await prepareClosure();await repository.submit(action);
    final saved=await persisted();
    expect(saved.status,'review_resolved');expect(saved.payload['clientRequestId'],'operation-a');
    expect(saved.payload['registrationClosure'],reply['registrationClosure']);
    expect(await store.listUnresolvedSaleAttempts(companyId:'company-a',userId:'user-a'),isEmpty);
    expect(paths,['/recovery/reviews']);
    expect(saved.isAutomaticallyRetryable,isFalse);
  });
  for(final field in ['mechanism','companyId','sourceUserId','clientRequestId','expectedTotalSold','closedAt','lateSubmissionBlocked']) {
    test('incomplete or mismatched negative proof retains journal: $field',()async{
      await prepareClosure();
      (reply['registrationClosure'] as Map)[field]=field=='lateSubmissionBlocked'?false:field=='expectedTotalSold'?8:'wrong';
      await expectLater(repository.submit(action),throwsA(isA<Exception>()));
      expect((await persisted()).status,'requires_action');
      expect(await store.listUnresolvedSaleAttempts(companyId:'company-a',userId:'user-a'),hasLength(1));
    });
  }
  test('old server not-found response cannot close an attempt',()async{
    await prepareClosure();reply.remove('registrationClosure');reply['status']='OPEN';reply['needsIntervention']=true;
    await repository.submit(action);expect((await persisted()).status,'requires_action');
  });
  test('bulk review reports technical closures separately from registered sales',()async{
    await prepareClosure();
    await TokenStorage().saveUserSnapshot(UserModel.fromJson({'id':'user-a','companyId':'company-a',
      'email':'fixture@example.test','role':'ADMIN'}));
    final source={...reply,'status':'OPEN','needsIntervention':true};
    final result=await repository.verifyAll([source],isCurrentOwner:()async=>true);
    expect(result,(checked:1,confirmed:0,closed:1,kept:0));
    expect((await persisted()).status,'review_resolved');
    expect(paths,['/recovery/reviews/review-a/verify']);
  });
  test('late negative proof cannot turn a synced offline sale back into a conflict',()async{
    final pending=PendingSyncAction.fromMap({...action.toMap(),'id':'offline-request','type':'sales.create',
      'idempotencyKey':'offline-request','status':'pending','permanent':false});
    await store.saveOfflineSaleAtomically(localSaleId:'offline-local',companyId:'company-a',userId:'user-a',
      clientRequestId:'offline-request',salePayload:{},itemPayloads:[{'qty':1,'priceSoldUnit':7}],
      paymentPayload:{'paymentMethod':'cash'},pendingAction:pending,totalSold:7);
    await store.markOfflineSaleSynced(companyId:'company-a',clientRequestId:'offline-request',serverSaleId:'server-sale');
    await store.markOfflineSaleConflict(companyId:'company-a',clientRequestId:'offline-request',protectSynced:true,
      conflict:{'code':'SALE_ATTEMPT_CLOSED_UNREGISTERED'});
    final sale=(await store.listOfflineSales(companyId:'company-a')).single;
    expect(sale['status'],'synced');expect(sale['serverId'],'server-sale');
  });
  test('automatic closure advances the ticket identity and survives a late original rejection',()async{
    final key=posSaleRequestId(companyId:'company-a',userId:'user-a',deviceId:'device-a',ticketId:'ticket-a')!;
    final now=DateTime.now().toUtc();
    final closed=PendingSyncAction(id:'sales.attempt:$key',type:'sales.attempt',scope:'sales',
      companyId:'company-a',userId:'user-a',idempotencyKey:key,status:'review_resolved',permanent:true,attempts:1,
      createdAt:now,updatedAt:now,payload:{'expectedTotalSold':7,'posTicketId':'ticket-a','deviceFingerprint':'device-a',
        'posAttemptRevision':0,'recoveryReviewId':'closure-a','recoveryReviewStatus':'RESOLVED_UNREGISTERED',
        'registrationClosure':{'mechanism':'sale-request-closure-v1','companyId':'company-a','sourceUserId':'user-a',
          'clientRequestId':key,'expectedTotalSold':7,'closedAt':now.toIso8601String(),'lateSubmissionBlocked':true}});
    await store.putPendingAction(closed,requireDatabase:true);
    Future<int> revision()=>store.saleAttemptRevisionForTicket(companyId:'company-a',userId:'user-a',deviceId:'device-a',ticketId:'ticket-a');
    expect(await revision(),1);
    expect(await store.resolveSaleAttemptAtomically(pendingActionId:closed.id,entry:SaleAttemptAuditEntry(
      id:'late-rejection',pendingActionId:closed.id,clientRequestId:key,decision:SaleAttemptDecision.autoDefinitivelyRejected,
      checkedAt:now,companyId:'company-a',userId:'user-a',serverStatus:'DEFINITIVELY_REJECTED')),isTrue);
    expect(await revision(),1);
    expect((await store.listPendingActions(limit:null)).where((row)=>row.id==closed.id),hasLength(1));
    final nextKey=posSaleRequestId(companyId:'company-a',userId:'user-a',deviceId:'device-a',ticketId:'ticket-a',attemptRevision:1)!;
    await store.reserveRemoteSaleAttempt(PendingSyncAction(id:'sales.attempt:$nextKey',type:'sales.attempt',scope:'sales',
      companyId:'company-a',userId:'user-a',idempotencyKey:nextKey,status:'requires_action',attempts:0,
      createdAt:now,updatedAt:now,payload:{'expectedTotalSold':7,'posTicketId':'ticket-a','deviceFingerprint':'device-a','posAttemptRevision':1}));
    expect(nextKey,isNot(key));
  });
  test('a resolution for another company or actor cannot remove a local charge',()async{
    for(final foreign in [('company-b','user-a'),('company-a','user-b')]){
      expect(await store.resolveSaleAttemptAtomically(pendingActionId:action.id,entry:SaleAttemptAuditEntry(
        id:'foreign-${foreign.$1}-${foreign.$2}',pendingActionId:action.id,clientRequestId:'operation-a',
        decision:SaleAttemptDecision.autoDefinitivelyRejected,checkedAt:DateTime.now().toUtc(),
        companyId:foreign.$1,userId:foreign.$2)),isFalse);
      expect((await persisted()).status,'requires_action');
    }
  });
  test('online-to-offline journal handoff consumes only the original typed closure proof',()async{
    await prepareClosure();
    await store.removePendingAction(action.id);
    action=PendingSyncAction.fromMap({...action.toMap(),'type':'sales.create'});
    await store.saveOfflineSaleAtomically(localSaleId:'handoff-local',companyId:'company-a',userId:'user-a',
      clientRequestId:'operation-a',salePayload:action.payload,itemPayloads:[{'qty':1,'priceSoldUnit':7}],
      paymentPayload:{'paymentMethod':'cash'},pendingAction:action,totalSold:7);
    reply['sourceActionId']='old-online-attempt';
    dio.httpClientAdapter=_RegistrationAdapter(()=>reply,paths);
    await repository.submit(action);
    expect((await persisted()).status,'review_resolved');
    expect(paths,['/recovery/reviews','/recovery/reviews/registration/operation-a/reconcile']);
    expect((await persisted()).payload['registrationClosure'],reply['registrationClosure']);
    expect((await store.listOfflineSales(companyId:'company-a')).single['status'],'conflict');
    expect(await store.reviewedFinancialOperationIds(companyId:'company-a',userId:'user-a',type:'sales.create',onlyNotPerformed:true),contains('operation-a'));
  });
  test('a still-open handoff stays retryable for automatic metadata polling',()async{
    await prepareClosure();reply['sourceActionId']='old-online-attempt';
    final closed=Map<String,dynamic>.from(reply);
    reply={...reply,'status':'OPEN','needsIntervention':true};reply.remove('registrationClosure');
    dio.httpClientAdapter=_RegistrationAdapter(()=>reply,paths);
    await repository.submit(action);expect((await persisted()).status,'requires_action');
    reply=closed;await repository.submit(action);expect((await persisted()).status,'review_resolved');
    expect(paths,hasLength(4));
  });
  test('a handoff amount mismatch cannot archive the current journal',()async{
    await prepareClosure();reply['sourceActionId']='old-online-attempt';reply['expectedAmount']=8;
    dio.httpClientAdapter=_RegistrationAdapter(()=>reply,paths);
    await expectLater(repository.submit(action),throwsA(isA<Exception>()));
    expect((await persisted()).status,'requires_action');
  });
  test('background page consumes a closure even after its original journal was replaced',()async{
    await prepareClosure();reply['sourceActionId']='retired-online-journal';
    reply={'items':[Map<String,dynamic>.from(reply)],'nextCursor':null};
    await repository.reconcilePage(null);
    expect((await persisted()).status,'review_resolved');
    expect(paths,['/recovery/reviews/reconcile']);
  });
  test('late rejection also preserves an explicit manual withdrawal registry',()async{
    await prepareClosure();reply['status']='RESOLVED_NOT_PERFORMED';reply.remove('registrationClosure');
    await repository.submit(action);expect((await persisted()).status,'review_resolved');
    await store.resolveSaleAttemptAtomically(pendingActionId:action.id,entry:SaleAttemptAuditEntry(
      id:'late-manual-rejection',pendingActionId:action.id,clientRequestId:'operation-a',
      decision:SaleAttemptDecision.autoDefinitivelyRejected,checkedAt:DateTime.now().toUtc(),
      companyId:'company-a',userId:'user-a'));
    expect((await persisted()).payload['recoveryReviewStatus'],'RESOLVED_NOT_PERFORMED');
    expect((await persisted()).payload['recoveryReviewId'],'review-a');
  });
  test('reconciliation changes inventory estimates only for the exact original request identity',()async{
    final now=DateTime.now().toUtc();
    for(final pair in [('wildcard-local','request_%'),('other-local','request_other')]) {
      final pending=PendingSyncAction(id:'sales.create:${pair.$2}',type:'sales.create',scope:'sales',
        companyId:'company-a',userId:'user-a',idempotencyKey:pair.$2,payload:{'clientRequestId':pair.$2},
        status:'pending',attempts:0,createdAt:now,updatedAt:now);
      await store.saveOfflineSaleAtomically(localSaleId:pair.$1,companyId:'company-a',userId:'user-a',
        clientRequestId:pair.$2,salePayload:{},itemPayloads:[{'productId':'synthetic-product','qty':1,'priceSoldUnit':7}],
        paymentPayload:{'paymentMethod':'cash'},pendingAction:pending,totalSold:7);
    }
    final db=await databaseFactory.openDatabase(await resolveLocalDatabasePath(databaseFileName));
    Future<Map<String,String>> states()async=>{
      for(final row in await db.query('offline_inventory_intents',where:'company_id = ?',whereArgs:['company-a']))
        row['sale_local_id'] as String:row['status'] as String,
    };
    await store.markOfflineSaleConflict(companyId:'company-a',clientRequestId:'request_%',protectSynced:true,conflict:{'code':'SYNTHETIC_REVIEW'});
    expect(await states(),{'wildcard-local':'conflict','other-local':'pending'});
    await store.markOfflineSaleSynced(companyId:'company-a',clientRequestId:'request_%',serverSaleId:'synthetic-server-sale');
    expect(await states(),{'wildcard-local':'synced','other-local':'pending'});
  });

  test('automatic page archives only an exact owned confirmed original', () async {
    var notifications=0;
    repository=RecoveryReviewRepository(dio,store,onAutomaticSweep:()=>notifications++);
    final original = Map<String,dynamic>.from(reply);
    reply = {'items': [{...original, 'status':'RESOLVED_REGISTERED',
      'financiallyConfirmed':true,'registeredEntityId':'movement-existing'}], 'nextCursor':'next'};
    expect(await repository.reconcilePage(null),'next');
    expect(paths,['/recovery/reviews/reconcile']);
    expect((await persisted()).status,'review_resolved');
    expect(notifications,1);
  });
  test('automatic page validates every tenant before archiving any original', () async {
    final original = Map<String,dynamic>.from(reply);
    reply = {'items': [{...original,'status':'RESOLVED_REGISTERED',
      'financiallyConfirmed':true,'registeredEntityId':'movement-existing'},
      {...original,'companyId':'foreign'}], 'nextCursor':null};
    await expectLater(repository.reconcilePage(null),throwsA(isA<Exception>()));
    expect((await persisted()).status,'requires_action');
  });
  test('cashier automatic page rejects another source user even in same company', () async {
    final original = Map<String,dynamic>.from(reply);
    reply = {'items': [{...original,'sourceUserId':'another-user'}], 'nextCursor':null};
    await expectLater(repository.reconcilePage(null),throwsA(isA<Exception>()));
    expect((await persisted()).status,'requires_action');
  });
  test('automatic not-found page keeps the original financial journal', () async {
    reply={'items':[Map<String,dynamic>.from(reply)],'nextCursor':null};
    expect(await repository.reconcilePage(null),isNull);
    expect((await persisted()).status,'requires_action');
  });

  test('one check prepares an idempotent case and verifies without replaying money', () async {
    await TokenStorage().saveUserSnapshot(UserModel.fromJson({
      'id': 'user-a', 'companyId': 'company-a', 'email': 'fixture@example.test', 'role': 'ADMIN',
    }));
    await repository.check(action);
    expect(paths, ['/recovery/reviews', '/recovery/reviews/review-a/verify']);
    final saved = await store.listPendingActions(limit: null);
    expect(saved.single.status, 'requires_action');
    expect(saved.single.payload['amount'], action.payload['amount']);
    expect(saved.single.createdAt.millisecondsSinceEpoch, action.createdAt.millisecondsSinceEpoch);
  });

  test('cashier cannot prepare or check an operation through the admin action', () async {
    await TokenStorage().saveUserSnapshot(UserModel.fromJson({
      'id': 'user-a', 'companyId': 'company-a', 'email': 'fixture@example.test', 'role': 'CAJERO',
    }));
    await expectLater(repository.check(action), throwsA(isA<Exception>()));
    expect(paths, isEmpty);
    expect((await store.listPendingActions(limit: null)).single.payload, action.payload);
  });

  test(
    'submission preserves original evidence and excludes authorization secrets',
    () async {
      final summary =
          RecoveryReviewRepository.requestFor(action)['payloadSummary'] as Map;
      expect(summary.containsKey('accessToken'), isFalse);
      expect(summary.containsKey('offlineOpenPermit'), isFalse);
      await repository.submit(action);
      final saved = await persisted();
      expect(saved.status, 'requires_action');
      expect(saved.payload['accessToken'], action.payload['accessToken']);
      expect(saved.payload['recoveryReviewId'], 'review-a');
      expect(paths, ['/recovery/reviews']);
    },
  );
  for (final mismatch in [
    {'expectedAmount': 8},
    {'operationId': 'other'},
    {'sourceUserId': 'other'},
    {'companyId': 'foreign'},
    {'originalSessionId': 'another-shift'},
  ]) {
    test('mismatched review is never attached: $mismatch', () async {
      reply.addAll(mismatch);
      await expectLater(repository.submit(action), throwsException);
      expect(
        (await persisted()).payload.containsKey('recoveryReviewId'),
        isFalse,
      );
    });
  }
  test('confirmation requires an entity identifier', () async {
    reply.addAll({
      'status': 'RESOLVED_REGISTERED',
      'financiallyConfirmed': true,
      'registeredEntityId': '',
    });
    await repository.submit(action);
    expect((await persisted()).status, 'requires_action');
  });
  test(
    'exact registered result retains row and leaves active counters',
    () async {
      reply.addAll({
        'status': 'RESOLVED_REGISTERED',
        'financiallyConfirmed': true,
        'registeredEntityId': 'movement-a',
      });
      await repository.submit(action);
      expect((await persisted()).status, 'review_resolved');
      expect(
        await store.reviewedFinancialOperationIds(
          companyId: 'company-a',
          userId: 'user-a',
          type: 'cash.movement',
        ),
        {'operation-a'},
      );
      expect(
        await store.reviewedFinancialOperationIds(
          companyId: 'company-b',
          userId: 'user-a',
          type: 'cash.movement',
        ),
        isEmpty,
      );
      final stats = await store.pendingActionStats(
        companyId: 'company-a',
        userId: 'user-a',
      );
      expect(stats.values.fold<int>(0, (sum, count) => sum + count), 0);
      expect(
        paths.every((path) => path.startsWith('/recovery/reviews')),
        isTrue,
      );
    },
  );
  test(
    'human not-performed resolution never claims financial confirmation',
    () async {
      reply.addAll({
        'status': 'RESOLVED_NOT_PERFORMED',
        'financiallyConfirmed': false,
      });
      await repository.submit(action);
      final saved = await persisted();
      expect(saved.status, 'review_resolved');
      expect(saved.payload['recoveryReviewStatus'], 'RESOLVED_NOT_PERFORMED');
      expect(paths, ['/recovery/reviews']);
    },
  );
  for (final type in ['cash.open', 'cash.close']) {
    for (final matching in [true, false]) {
      test(
        '$type confirmation must return the original session: matching=$matching',
        () async {
          action = PendingSyncAction(
            id: 'blocked-$type',
            type: type,
            scope: 'cash',
            companyId: action.companyId,
            userId: action.userId,
            status: 'requires_action',
            permanent: true,
            attempts: 1,
            createdAt: action.createdAt,
            updatedAt: action.updatedAt,
            payload: type == 'cash.open'
                ? {'clientSessionId': 'shift-a', 'openingAmount': 7}
                : {'sessionId': 'shift-a', 'closingAmount': 7},
          );
          await store.putPendingAction(action, requireDatabase: true);
          reply.addAll({
            'sourceActionId': action.id,
            'actionType': type,
            'operationId': 'shift-a',
            'status': 'RESOLVED_REGISTERED',
            'financiallyConfirmed': true,
            'registeredEntityId': matching ? 'shift-a' : 'foreign-shift',
          });
          if (matching) {
            await repository.submit(action);
            expect((await persisted()).status, 'review_resolved');
          } else {
            await expectLater(repository.submit(action), throwsException);
            expect((await persisted()).status, 'requires_action');
            expect(
              (await persisted()).payload.containsKey('recoveryReviewId'),
              isFalse,
            );
          }
        },
      );
    }
  }
  test('changed owner cannot send an old incident', () async {
    await TokenStorage().saveUserSnapshot(
      UserModel.fromJson({
        'id': 'user-b',
        'companyId': 'company-b',
        'email': 'fixture-b@example.test',
        'nombreCompleto': 'Fixture',
      }),
    );
    await expectLater(repository.submit(action), throwsException);
    expect(paths, isEmpty);
  });
  test('withdrawal requires a confirmed company decision before local completion', () async {
    await TokenStorage().saveUserSnapshot(UserModel.fromJson({
      'id': 'user-a', 'companyId': 'company-a', 'email': 'fixture@example.test', 'role': 'ADMIN',
    }));
    await expectLater(repository.resolveNotPerformed(action, 'Synthetic audited withdrawal'), throwsException);
    expect((await persisted()).status, 'requires_action');
    dio.httpClientAdapter = _Adapter((request) {
      if (request.path.endsWith('/decision')) {
        reply['status'] = 'RESOLVED_NOT_PERFORMED';
      }
      return reply;
    });
    await repository.resolveNotPerformed(action, 'Synthetic audited withdrawal');
    expect((await persisted()).status, 'review_resolved');
    expect((await persisted()).payload['amount'], 7);
  });
  test('uncertain sale publishes canonical identity and receives admin resolution', () async {
    action = action.copyWith(payload: {'expectedTotalSold': 7, 'paymentMethod': 'cash'});
    action = PendingSyncAction.fromMap({...action.toMap(), 'id': 'blocked-sale', 'type': 'sales.attempt'});
    await store.putPendingAction(action, requireDatabase: true);
    reply.addAll({'sourceActionId': action.id, 'actionType': 'sales.create',
      'originalSessionId': null, 'status': 'RESOLVED_NOT_PERFORMED'});
    final body = RecoveryReviewRepository.requestFor(action);
    expect(body['actionType'], 'sales.create');
    expect((body['payloadSummary'] as Map)['clientRequestId'], 'operation-a');
    reply.addAll({'actionType': 'sales.create', 'originalSessionId': null,
      'status': 'RESOLVED_NOT_PERFORMED', 'financiallyConfirmed': false});
    await repository.submit(action);
    expect((await persisted()).status, 'review_resolved');
    expect((await persisted()).payload['expectedTotalSold'], 7);
  });
  test('delayed response cannot resurrect an archived incident', () async {
    await store.updatePendingAction(action.copyWith(status: 'review_resolved'));
    await repository.submit(action);
    expect((await persisted()).status, 'review_resolved');
  });
  test(
    'legacy prefixed attempt key is normalized before looking for an existing sale',
    () {
      final original = PendingSyncAction.fromMap({...action.toMap(),
        'type':'sales.attempt','idempotencyKey':'sales.attempt:original-request',
        'payload':{'expectedTotalSold':7}});
      expect(
        RecoveryReviewRepository.requestFor(original)['operationId'],
        'original-request',
      );
    },
  );
  test(
    'ninety company cases are checked individually without financial endpoints',
    () async {
      await TokenStorage().saveUserSnapshot(
        UserModel.fromJson({
          'id': 'user-a',
          'companyId': 'company-a',
          'role': 'ADMIN',
          'email': 'fixture@example.test',
        }),
      );
      dio.httpClientAdapter = _Adapter((request) {
        paths.add(request.path);
        final id = request.path.split('/')[3];
        return {
          'id': id,
          'companyId': 'company-a',
          'sourceUserId': 'other-cashier',
          'status': 'RESOLVED_REGISTERED',
          'financiallyConfirmed': true,
          'registeredEntityId': 'existing-$id',
        };
      });
      final rows = List.generate(
        90,
        (i) => <String, dynamic>{
          'id': 'review-$i',
          'companyId': 'company-a',
          'needsIntervention': true,
        },
      );
      final result = await repository.verifyAll(
        rows,
        isCurrentOwner: () async => true,
      );
      expect(result, (checked: 90, confirmed: 90, closed: 0, kept: 0));
      expect(paths, hasLength(90));
      expect(
        paths.every(
          (path) =>
              path.startsWith('/recovery/reviews/') && path.endsWith('/verify'),
        ),
        isTrue,
      );
      expect((await persisted()).status, 'requires_action');
    },
  );
  test(
    '429 stops group verification and an immediate second click sends nothing',
    () async {
      await TokenStorage().saveUserSnapshot(
        UserModel.fromJson({
          'id': 'user-a',
          'companyId': 'company-a',
          'role': 'ADMIN',
          'email': 'fixture@example.test',
        }),
      );
      dio.httpClientAdapter = _Adapter((request) {
        paths.add(request.path);
        throw DioException(
          requestOptions: request,
          response: Response(
            requestOptions: request,
            statusCode: 429,
            headers: Headers.fromMap({
              'retry-after': ['120'],
            }),
          ),
          type: DioExceptionType.badResponse,
        );
      });
      final rows = List.generate(
        90,
        (i) => <String, dynamic>{
          'id': 'review-$i',
          'companyId': 'company-a',
          'needsIntervention': true,
        },
      );
      expect(
        (await repository.verifyAll(
          rows,
          isCurrentOwner: () async => true,
        )).confirmed,
        0,
      );
      expect(
        (await repository.verifyAll(
          rows,
          isCurrentOwner: () async => true,
        )).kept,
        90,
      );
      expect(paths, hasLength(1));
    },
  );
  test('account switch stops batch before the next case', () async {
    await TokenStorage().saveUserSnapshot(
      UserModel.fromJson({
        'id': 'user-a',
        'companyId': 'company-a',
        'role': 'ADMIN',
        'email': 'fixture@example.test',
      }),
    );
    final rows = List.generate(
      90,
      (i) => <String, dynamic>{
        'id': 'review-$i',
        'companyId': 'company-a',
        'needsIntervention': true,
      },
    );
    final result = await repository.verifyAll(
      rows,
      isCurrentOwner: () async => false,
    );
    expect(result.checked, 0);
    expect(paths, isEmpty);
  });
  test(
    'compare and update does not overwrite newer local evidence or deleted rows', () async {
    final original = await persisted();
    final newer = original.copyWith(payload: {...original.payload, 'newEvidence': true});
    await store.updatePendingAction(newer);
    expect(await store.updatePendingActionIfUnchanged(original,
      original.copyWith(status: 'review_resolved')), isFalse);
    expect((await persisted()).payload['newEvidence'], true);
    await store.removePendingAction(action.id);
    expect(await store.updatePendingActionIfUnchanged(newer,
      newer.copyWith(status: 'review_resolved')), isFalse);
    expect(await store.listPendingActions(limit: null), isEmpty);
  });
}

class _Adapter implements HttpClientAdapter {
  _Adapter(this.reply);
  final Map<String, dynamic> Function(RequestOptions request) reply;
  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async => ResponseBody.fromString(
    jsonEncode(reply(options)),
    200,
    headers: {
      Headers.contentTypeHeader: [Headers.jsonContentType],
    },
  );
  @override
  void close({bool force = false}) {}
}

class _RegistrationAdapter implements HttpClientAdapter {
  _RegistrationAdapter(this.reply,this.paths);
  final Map<String,dynamic> Function() reply;
  final List<String> paths;
  @override
  Future<ResponseBody> fetch(RequestOptions options,Stream<Uint8List>? requestStream,Future<void>? cancelFuture)async{
    paths.add(options.path);
    expect(options.headers.entries.any((entry)=>entry.key.toLowerCase()=='x-recovery-closure-version'&&entry.value=='1'),isTrue);
    final conflict=options.path=='/recovery/reviews';
    if(!conflict)expect(options.path,'/recovery/reviews/registration/operation-a/reconcile');
    return ResponseBody.fromString(jsonEncode(conflict?{'message':'Synthetic immutable journal conflict'}:reply()),
      conflict?409:200,headers:{Headers.contentTypeHeader:[Headers.jsonContentType]});
  }
  @override
  void close({bool force=false}){}
}
