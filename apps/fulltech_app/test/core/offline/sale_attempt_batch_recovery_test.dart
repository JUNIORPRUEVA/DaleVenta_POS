import 'dart:async';
import 'package:daleventa_pos/core/offline/pending_sync_action.dart';
import 'package:daleventa_pos/core/offline/sale_attempt_batch_recovery.dart';
import 'package:daleventa_pos/core/offline/sale_attempt_reconciliation.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late List<PendingSyncAction> rows;
  late List<String> reads, resolved;
  late SaleAttemptBatchRecovery batch;
  Map<String, dynamic>? Function(String)? response;
  bool writable = true, owner = true;
  Completer<void>? gate;
  setUp(() {
    SaleAttemptReconciler.resetInFlightForTests();
    reads = [];
    resolved = [];
    response = null;
    gate = null;
    writable = true;
    owner = true;
    rows = List.generate(
      90,
      (i) => PendingSyncAction(
        id: 'sales.attempt:$i',
        type: 'sales.attempt',
        scope: 'sales',
        companyId: 'company',
        userId: 'user',
        idempotencyKey: 'request-$i',
        payload: {'expectedTotalSold': 2033},
        status: 'requires_action',
        permanent: true,
        attempts: 1,
        createdAt: DateTime.now().toUtc(),
        updatedAt: DateTime.now().toUtc(),
      ),
    );
    batch = SaleAttemptBatchRecovery(
      SaleAttemptReconciler(
        listAttempts: ({companyId, userId}) async => rows,
        canAccessAttempt: (_) async => owner,
        lookup: (id, amount) async {
          reads.add(id);
          await gate?.future;
          if (response != null) return response!(id);
          return {
            'status': 'CONFIRMED',
            'clientRequestId': id,
            'matchesExpected': true,
            'sale': {'id': 'sale-$id', 'totalSold': amount},
          };
        },
        recordEvidence:
            ({
              required action,
              required clientRequestId,
              required result,
              required decision,
              actorUserId,
              actorRole,
              note,
            }) async {},
        resolveAttempt:
            ({
              required action,
              required clientRequestId,
              required result,
              required decision,
              actorUserId,
              actorRole,
              note,
            }) async {
              if (!writable) return false;
              resolved.add(action.id);
              return true;
            },
      ),
    );
  });
  Future<SaleAttemptBatchSummary> run({bool Function()? cancelled}) =>
      batch.run(
        attempts: rows,
        companyId: 'company',
        userId: 'user',
        isCurrentOwner: () async => owner,
        cancelled: cancelled,
      );
  test(
    'ninety registered sales are confirmed exactly once, including duplicate input',
    () async {
      rows.add(rows.first);
      final result = await run();
      expect(result.automatic, 90);
      expect(result.kept, 0);
      expect(reads.toSet(), hasLength(90));
      expect(resolved.toSet(), hasLength(90));
    },
  );
  test(
    'unknown and missing sales remain, no declaration or sale replay occurs',
    () async {
      response = (id) => {
        'status': id.endsWith('0') ? 'NOT_FOUND' : 'UNKNOWN',
        'clientRequestId': id,
      };
      final result = await run();
      expect(result.automatic, 0);
      expect(result.kept, 90);
      expect(resolved, isEmpty);
    },
  );
  test('429 immediately stops the batch with the server delay', () async {
    response = (id) => {
      'status': 'UNKNOWN',
      'clientRequestId': id,
      'guidance': 'LOOKUP_HTTP_429',
      'retryAfterSeconds': 120,
    };
    final result = await run();
    expect(reads, hasLength(1));
    expect(result.stopped, isTrue);
    expect(result.retryAfter, const Duration(seconds: 120));
  });
  test(
    'an unavailable server does not receive ninety repeated requests',
    () async {
      response = (_) => null;
      expect((await run()).stopped, isTrue);
      expect(reads, hasLength(1));
      expect(resolved, isEmpty);
    },
  );
  test(
    'wrong amount is retained even when response claims confirmed',
    () async {
      response = (id) => {
        'status': 'CONFIRMED',
        'clientRequestId': id,
        'matchesExpected': true,
        'sale': {'id': 'existing', 'totalSold': 999},
      };
      expect((await run()).automatic, 0);
      expect(resolved, isEmpty);
    },
  );
  test('failed durable write stops without claiming confirmation', () async {
    writable = false;
    final result = await run();
    expect(result.automatic, 0);
    expect(result.kept, 90);
    expect(reads, hasLength(1));
  });
  test('cancelled batch keeps remaining operations', () async {
    final result = await run(cancelled: () => reads.length >= 3);
    expect(result.automatic, 3);
    expect(result.kept, 87);
    expect(result.stopped, isTrue);
  });
  test('owner change while response is in flight cannot resolve it', () async {
    gate = Completer<void>();
    final future = run();
    while (reads.isEmpty) {
      await Future<void>.delayed(Duration.zero);
    }
    owner = false;
    gate!.complete();
    expect((await future).automatic, 0);
    expect(resolved, isEmpty);
  });
  test('concurrent button press cannot start another batch', () async {
    gate = Completer<void>();
    final first = run();
    while (reads.isEmpty) {
      await Future<void>.delayed(Duration.zero);
    }
    expect((await run()).checked, 0);
    gate!.complete();
    expect((await first).automatic, 90);
  });
  test('foreign actions and active server delay are not queried', () async {
    rows = [
      rows.first.copyWith(companyId: 'foreign'),
      rows[1].copyWith(
        nextAttemptAt: DateTime.now().toUtc().add(const Duration(minutes: 2)),
      ),
    ];
    expect((await run()).checked, 0);
    expect(reads, isEmpty);
  });
}
