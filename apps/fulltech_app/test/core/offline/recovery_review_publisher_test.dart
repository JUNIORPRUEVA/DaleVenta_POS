import 'dart:async';
import 'dart:convert';

import 'package:daleventa_pos/core/auth/operation_scope.dart';
import 'package:daleventa_pos/core/config/uat_identity.dart';
import 'package:daleventa_pos/core/offline/pending_sync_action.dart';
import 'package:daleventa_pos/core/offline/recovery_review_publisher.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late DateTime now;
  OperationScope? principal;
  late List<PendingSyncAction> rows;
  late List<String> sent;
  late Future<void> Function(PendingSyncAction) send;
  PendingSyncAction action(String id, {String user = 'cashier', String company = 'a',
    String status = 'requires_action', String type = 'sales.attempt'}) => PendingSyncAction(
    id: id, type: type, scope: 'sales', companyId: company, userId: user,
    idempotencyKey: id, status: status, attempts: 0, permanent: status != 'pending',
    payload: {'expectedTotalSold': 7, 'paymentMethod': 'cash'}, createdAt: now, updatedAt: now,
  );
  RecoveryReviewPublisher build() => RecoveryReviewPublisher(
    owner: () async => principal, list: (_) async => rows, clock: () => now,
    submit: (a) async {
      expect(OperationScope.current?.userId, principal?.userId);
      sent.add(a.id); await send(a);
    },
  );
  DioException http(int status, {String? retry}) => DioException(
    requestOptions: RequestOptions(path: '/recovery/reviews'),
    response: Response(requestOptions: RequestOptions(path: '/recovery/reviews'),
      statusCode: status, headers: Headers.fromMap({if (retry != null) 'retry-after': [retry]})),
    type: DioExceptionType.badResponse,
  );
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    now = DateTime.utc(2026, 11, 20);
    principal = const OperationScope('a', 'cashier');
    rows = []; sent = []; send = (_) async {};
  });
  test('empty queue makes no requests; cashier publishes only owned blocked operations', () async {
    final publisher = build(); await publisher.runOnce(); expect(sent, isEmpty);
    rows = [action('own'), action('other-user', user: 'other'),
      action('foreign', company: 'b'), action('valid-sale', status: 'pending'),
      action('sending', status: 'syncing'), action('closed', status: 'review_resolved')];
    await publisher.runOnce(); expect(sent, ['own']);
  });
  test('server cases are swept without local journals; cursor survives restart', () async {
    final cursors = <String?>[];
    RecoveryReviewPublisher sweep() => RecoveryReviewPublisher(
      owner: () async => principal, list: (_) async => [], submit: (_) async { fail('No financial journal to publish'); }, clock: () => now,
      reconcile: (cursor) async { cursors.add(cursor); return cursors.length == 1 ? 'next-page' : null; });
    await sweep().runOnce(); await sweep().runOnce();
    expect(cursors, [null]);
    now=now.add(const Duration(seconds:30));await sweep().runOnce();
    expect(cursors,[null,'next-page']);
    now=now.add(const Duration(minutes:4));await sweep().runOnce();expect(cursors,hasLength(2));
    now=now.add(const Duration(minutes:1));await sweep().runOnce();expect(cursors,[null,'next-page',null]);
    principal=const OperationScope('b','cashier');await sweep().runOnce();expect(cursors.last,isNull);expect(cursors,hasLength(4));
  });
  test('server sweep honors body Retry-After and persists it across restart', () async {
    var calls=0;
    RecoveryReviewPublisher sweep() => RecoveryReviewPublisher(owner:()async=>principal,list:(_)async=>rows,
      submit:(_)async{fail('Pause must also apply to publication');},clock:()=>now,
      reconcile:(_)async{calls++;throw DioException(requestOptions:RequestOptions(path:'/recovery/reviews/reconcile'),
        response:Response(requestOptions:RequestOptions(path:'/recovery/reviews/reconcile'),statusCode:429,data:{'retryAfterSeconds':120}));});
    rows=[action('one')];await sweep().runOnce();now=now.add(const Duration(seconds:90));await sweep().runOnce();expect(calls,1);
    now=now.add(const Duration(seconds:30));await sweep().runOnce();expect(calls,2);
  });
  test('damaged polling checkpoint is rebuilt without dropping the incident', () async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(UatIdentity.storageKey('reviewPublisher:a:cashier'), '{broken');
    rows = [action('one')]; await build().runOnce();
    expect(sent, ['one']); expect(rows.single.status, 'requires_action');
  });
  test('malformed polling fields do not permanently block valid financial journals',()async{
    final prefs=await SharedPreferences.getInstance();final key=UatIdentity.storageKey('reviewPublisher:a:cashier');
    await prefs.setString(key,jsonEncode({'pauseUntil':'broken','sweepNextAt':[],'sweepCursor':42,
      'records':{'one':'broken','two':{'nextAt':'broken','failures':[]}}}));
    rows=[action('one'),action('two')];await build().runOnce();
    expect(sent,['one','two']);expect(rows.every((row)=>row.status=='requires_action'),isTrue);
    sent.clear();now=now.add(const Duration(minutes:6));
    await prefs.setString(key,jsonEncode({'records':'broken'}));await build().runOnce();expect(sent,['one','two']);
  });
  test('locally recovered opening refreshes its published review without replaying cash', () async {
    rows=[action('cash.open:one',status:'review_resolved',type:'cash.open').copyWith(
      payload:{'clientSessionId':'one','openingAmount':7,'needsRecoveryReviewRefresh':true})];
    await build().runOnce();
    expect(sent,['cash.open:one']);expect(rows.single.status,'review_resolved');
    rows=[rows.single.copyWith(payload:{...rows.single.payload,'needsRecoveryReviewRefresh':false})];
    now=now.add(const Duration(minutes:10));await build().runOnce();expect(sent,hasLength(1));
  });
  test('successful publication is idempotently polled after restart and five minutes', () async {
    rows = [action('one')]; await build().runOnce();
    await build().runOnce(); expect(sent, ['one']);
    now = now.add(const Duration(minutes: 5)); await build().runOnce();
    expect(sent, ['one', 'one']);
  });
  test('422 is permanent per snapshot and does not starve later incidents', () async {
    rows = [action('bad'), action('good')];
    send = (a) async {if (a.id == 'bad') throw http(422);};
    await build().runOnce(); now = now.add(const Duration(days: 2));
    await build().runOnce(); expect(sent, ['bad', 'good', 'good']);
    rows = [rows.first.copyWith(payload: {'expectedTotalSold': 8})];
    await build().runOnce(); expect(sent.last, 'bad');
  });
  for (final code in [400, 409]) {
    test('$code preserves incident and does not automatically resubmit unchanged evidence', () async {
      rows = [action('bad'), action('good')];
      send = (a) async {if (a.id == 'bad') throw http(code);};
      await build().runOnce(); now = now.add(const Duration(hours: 1));
      await build().runOnce(); expect(sent, ['bad', 'good', 'good']);
      expect(rows.first.status, 'requires_action');
    });
  }
  test('temporary permission failure retries after fifteen minutes without starving other cases',()async{
    rows=[action('bad'),action('good')];send=(a)async{if(a.id=='bad')throw http(403);};
    await build().runOnce();expect(sent,['bad','good']);
    now=now.add(const Duration(minutes:14));await build().runOnce();expect(sent,['bad','good','good']);
    now=now.add(const Duration(minutes:1));send=(_)async{};await build().runOnce();
    expect(sent,['bad','good','good','bad']);expect(rows.first.status,'requires_action');
  });
  test('a legacy permanently rejected checkpoint is reconsidered once after upgrade',()async{
    rows=[action('old')];send=(_)async{throw http(403);};await build().runOnce();
    final prefs=await SharedPreferences.getInstance();final key=UatIdentity.storageKey('reviewPublisher:a:cashier');
    final state=jsonDecode(prefs.getString(key)!) as Map<String,dynamic>;
    state.remove('publicationPolicyVersion');final record=(state['records'] as Map)['old'] as Map;
    record['rejected']=true;record.remove('httpStatus');record['nextAt']=now.millisecondsSinceEpoch;
    await prefs.setString(key,jsonEncode(state));send=(_)async{};await build().runOnce();
    expect(sent,['old','old']);expect(rows.single.id,'old');
    expect((jsonDecode(prefs.getString(key)!) as Map)['publicationPolicyVersion'],2);
  });
  test('429 Retry-After survives restart and does not block another tenant', () async {
    rows = [action('rate'), action('later')]; send = (_) async => throw http(429, retry: '120');
    await build().runOnce(); now = now.add(const Duration(seconds: 119));
    await build().runOnce(); expect(sent, ['rate']);
    principal = const OperationScope('b', 'cashier'); rows = [action('foreign-own', company: 'b')];
    send = (_) async {}; await build().runOnce(); expect(sent.last, 'foreign-own');
    principal = const OperationScope('a', 'cashier'); rows = [action('rate')];
    now = now.add(const Duration(seconds: 1)); await build().runOnce(); expect(sent.last, 'rate');
  });
  for (final code in [401, 503]) {
    test('$code pauses requests without resolving or deleting any incident', () async {
      rows = [action('one'), action('two')]; send = (_) async => throw http(code);
      await build().runOnce(); await build().runOnce(); expect(sent, ['one']);
      expect(rows.length, 2); now = now.add(const Duration(seconds: 31));
      send = (_) async {}; await build().runOnce(); expect(sent, ['one', 'one', 'two']);
    });
  }
  test('owner change during a request prevents the next old-owner request', () async {
    rows = [action('one'), action('two')];
    send = (_) async {principal = const OperationScope('b', 'new');};
    await build().runOnce(); expect(sent, ['one']);
  });
  test('single flight and bounded batches leave new incidents eligible on next pass', () async {
    rows = List.generate(27, (i) => action('row-$i'));
    final gate = Completer<void>(); send = (_) => gate.future;
    final publisher = build(); final first = publisher.runOnce();
    await Future<void>.delayed(Duration.zero); await publisher.runOnce();
    expect(sent.length, 1); gate.complete(); await first;
    expect(sent.length, 25); send = (_) async {}; await publisher.runOnce();
    expect(sent.length, 27);
  });
}
