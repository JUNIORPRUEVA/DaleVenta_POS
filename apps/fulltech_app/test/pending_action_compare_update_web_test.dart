@TestOn('browser')
library;

// Kept at the test root because Flutter 3.41.6 interpolates Windows directory
// separators unescaped into its browser test selector (flutter_web_platform).

import 'package:daleventa_pos/core/offline/offline_store.dart';
import 'package:daleventa_pos/core/offline/pending_sync_action.dart';
import 'package:daleventa_pos/core/offline/pos_sale_identity.dart';
import 'package:daleventa_pos/core/offline/sale_attempt_audit.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  final store = OfflineStore.instance;
  late PendingSyncAction original;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final at = DateTime.now().toUtc();
    original = PendingSyncAction(id:'sales.attempt:web-race',type:'sales.attempt',scope:'sales',
      companyId:'web-company',userId:'web-user',idempotencyKey:'web-race',
      payload:{'expectedTotalSold':2033},status:'requires_action',permanent:true,attempts:0,
      createdAt:at,updatedAt:at);
    await store.putPendingAction(original);
  });
  test('browser CAS retains retry timing and does not reactivate an archived charge', () async {
    final retry = DateTime.now().toUtc().add(const Duration(minutes:2));
    final observation = original.copyWith(nextAttemptAt:retry,payload:{...original.payload,'checked':true});
    expect(await store.updatePendingActionIfUnchanged(original,observation),isTrue);
    final archived=observation.copyWith(status:'review_resolved');
    expect(await store.updatePendingActionIfUnchanged(observation,archived),isTrue);
    expect(await store.updatePendingActionIfUnchanged(original,observation),isFalse);
    final saved=(await store.listPendingActions(limit:null)).single;
    expect(saved.status,'review_resolved');
    expect(saved.nextAttemptAt?.millisecondsSinceEpoch,retry.millisecondsSinceEpoch);
  });
  test('browser CAS never recreates deleted rows or updates a foreign owner', () async {
    expect(await store.updatePendingActionIfUnchanged(original,original.copyWith(userId:'other')),isFalse);
    await store.removePendingAction(original.id);
    expect(await store.updatePendingActionIfUnchanged(original,original.copyWith(payload:{'old':true})),isFalse);
    expect(await store.listPendingActions(limit:null),isEmpty);
  });
  test('browser negative closure preserves confirmed offline receipts',()async{
    final pending=PendingSyncAction.fromMap({...original.toMap(),'id':'offline-web-request','type':'sales.create',
      'idempotencyKey':'offline-web-request','status':'pending','permanent':false});
    await store.saveOfflineSaleAtomically(localSaleId:'offline-web-local',companyId:'web-company',userId:'web-user',
      clientRequestId:'offline-web-request',salePayload:{},itemPayloads:[{'qty':1,'priceSoldUnit':7}],
      paymentPayload:{'paymentMethod':'cash'},pendingAction:pending,totalSold:7);
    await store.markOfflineSaleSynced(companyId:'web-company',clientRequestId:'offline-web-request',serverSaleId:'server-web-sale');
    await store.markOfflineSaleConflict(companyId:'web-company',clientRequestId:'offline-web-request',protectSynced:true,
      conflict:{'code':'SALE_ATTEMPT_CLOSED_UNREGISTERED'});
    final sale=(await store.listOfflineSales(companyId:'web-company')).single;
    expect(sale['status'],'synced');expect(sale['serverId'],'server-web-sale');
  });
  test('browser closure retains the revision evidence after a late rejection',()async{
    final key=posSaleRequestId(companyId:'web-company',userId:'web-user',deviceId:'device',ticketId:'ticket')!;
    final now=DateTime.now().toUtc();
    final closed=PendingSyncAction(id:'sales.attempt:$key',type:'sales.attempt',scope:'sales',
      companyId:'web-company',userId:'web-user',idempotencyKey:key,status:'review_resolved',permanent:true,attempts:1,
      createdAt:now,updatedAt:now,payload:{'expectedTotalSold':7,'posTicketId':'ticket','deviceFingerprint':'device',
        'recoveryReviewId':'closure','recoveryReviewStatus':'RESOLVED_UNREGISTERED',
        'registrationClosure':{'mechanism':'sale-request-closure-v1','companyId':'web-company','sourceUserId':'web-user',
          'clientRequestId':key,'expectedTotalSold':7,'closedAt':now.toIso8601String(),'lateSubmissionBlocked':true}});
    await store.putPendingAction(closed);
    await store.resolveSaleAttemptAtomically(pendingActionId:closed.id,entry:SaleAttemptAuditEntry(
      id:'late-web-rejection',pendingActionId:closed.id,clientRequestId:key,decision:SaleAttemptDecision.autoDefinitivelyRejected,
      checkedAt:now,companyId:'web-company',userId:'web-user'));
    expect(await store.saleAttemptRevisionForTicket(companyId:'web-company',userId:'web-user',deviceId:'device',ticketId:'ticket'),1);
    expect((await store.listPendingActions(limit:null)).where((row)=>row.id==closed.id),hasLength(1));
  });
  test('browser resolution cannot clear another users charge',()async{
    expect(await store.resolveSaleAttemptAtomically(pendingActionId:original.id,entry:SaleAttemptAuditEntry(
      id:'foreign-web-resolution',pendingActionId:original.id,clientRequestId:'web-race',
      decision:SaleAttemptDecision.autoDefinitivelyRejected,checkedAt:DateTime.now().toUtc(),
      companyId:'web-company',userId:'other-user')),isFalse);
    expect((await store.listPendingActions(limit:null)).single.status,'requires_action');
  });
  test('browser late rejection preserves a manual withdrawal registry',()async{
    final reviewed=original.copyWith(status:'review_resolved',permanent:true,payload:{...original.payload,
      'recoveryReviewId':'manual-review','recoveryReviewStatus':'RESOLVED_NOT_PERFORMED'});
    await store.updatePendingAction(reviewed);
    await store.resolveSaleAttemptAtomically(pendingActionId:reviewed.id,entry:SaleAttemptAuditEntry(
      id:'late-manual-web',pendingActionId:reviewed.id,clientRequestId:'web-race',
      decision:SaleAttemptDecision.autoDefinitivelyRejected,checkedAt:DateTime.now().toUtc(),
      companyId:'web-company',userId:'web-user'));
    expect((await store.listPendingActions(limit:null)).single.payload['recoveryReviewStatus'],'RESOLVED_NOT_PERFORMED');
  });
}
