import 'pending_sync_action.dart';
import 'sale_attempt_reconciliation.dart';

class SaleAttemptBatchSummary {
  const SaleAttemptBatchSummary({
    required this.checked,
    required this.automatic,
    required this.kept,
    this.stopped = false,
    this.retryAfter,
  });
  final int checked, automatic, kept;
  final bool stopped;
  final Duration? retryAfter;
}

/// One bounded, cancellable pass. Every decision retains its individual audit;
/// this service never creates/retries a sale and never clears a queue in bulk.
class SaleAttemptBatchRecovery {
  SaleAttemptBatchRecovery(this.reconciler);
  final SaleAttemptReconciler reconciler;
  bool _running = false;

  Future<SaleAttemptBatchSummary> run({
    required List<PendingSyncAction> attempts,
    required String companyId,
    required String userId,
    required Future<bool> Function() isCurrentOwner,
    bool Function()? cancelled,
    void Function(int checked, int total)? progress,
    void Function(PendingSyncAction, SaleAttemptReconciliationResult)? onResult,
  }) async {
    final selected = {
      for (final row in attempts)
        if (row.type == SaleAttemptReconciler.attemptType &&
            row.companyId == companyId &&
            row.userId == userId)
          row.id: row,
    }.values.take(500).toList();
    if (_running) {
      return SaleAttemptBatchSummary(
        checked: 0,
        automatic: 0,
        kept: selected.length,
        stopped: true,
      );
    }
    _running = true;
    var checked = 0, automatic = 0;
    var stopped = false;
    Duration? retryAfter;
    try {
      for (final row in selected) {
        if (cancelled?.call() == true ||
            !await isCurrentOwner()) {
          stopped = true;
          break;
        }
        if (row.nextAttemptAt?.isAfter(DateTime.now().toUtc()) == true &&
            row.payload['reconciliationRetryAfterIsServer'] != false) {
          continue;
        }
        final result = await reconciler.verifyThoroughly(row);
        checked++;
        progress?.call(checked, selected.length);
        if (result == null) {
          stopped = true;
          break;
        }
        onResult?.call(row, result);
        if (result.status == SaleAttemptReconciliationStatus.confirmed) {
          automatic++;
          continue;
        }
        if (result.retryAfter != null ||
            const [
              'LOOKUP_HTTP_429',
              'LOOKUP_HTTP_401',
              'LOOKUP_HTTP_403',
              'LOOKUP_HTTP_422',
            ].contains(result.guidance)) {
          retryAfter = result.retryAfter;
          stopped = true;
          break;
        }
      }
    } finally {
      _running = false;
    }
    return SaleAttemptBatchSummary(
      checked: checked,
      automatic: automatic,
      kept: selected.length - automatic,
      stopped: stopped,
      retryAfter: retryAfter,
    );
  }
}
