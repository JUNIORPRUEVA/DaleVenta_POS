import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../api/retry_after.dart';
import '../auth/auth_repository.dart';
import '../auth/operation_scope.dart';
import '../config/uat_identity.dart';
import 'pending_sync_action.dart';
import 'recovery_review_repository.dart';
import '../../modules/cash/cash_repository.dart';
import 'sync_queue_service.dart';

final recoveryReviewPublisherProvider = Provider<RecoveryReviewPublisher>((ref) {
  final storage = ref.watch(tokenStorageProvider);
  final store = ref.watch(offlineStoreProvider);
  final repository = ref.watch(recoveryReviewRepositoryProvider);
  return RecoveryReviewPublisher(
    owner: () async {
      final user = await storage.getUserSnapshot();
      if (user == null || (user.companyId ?? '').isEmpty) return null;
      return OperationScope(user.companyId!, user.id);
    },
    list: (scope) => store.listPendingActions(
      companyId: scope.companyId, userId: scope.userId, limit: null,
    ),
    submit: repository.submit,
    reconcile: repository.reconcilePage,
  );
});

/// Publishes summaries only, never money. Each user publishes their own outbox;
/// only the administrator may inspect company cases or make decisions.
class RecoveryReviewPublisher {
  RecoveryReviewPublisher({required this.owner, required this.list,
    required this.submit, this.reconcile, DateTime Function()? clock})
      : clock = clock ?? (() => DateTime.now().toUtc());
  final Future<OperationScope?> Function() owner;
  final Future<List<PendingSyncAction>> Function(OperationScope) list;
  final Future<void> Function(PendingSyncAction) submit;
  final Future<String?> Function(String? cursor)? reconcile;
  final DateTime Function() clock;
  bool _running = false;
  static int _integer(Object? value) => value is num && value.isFinite && value>=0 ? value.toInt() : 0;
  static Map<String,dynamic> _map(Object? value) => value is Map
      ? {for(final entry in value.entries) if(entry.key is String) entry.key as String:entry.value} : {};

  Future<void> runOnce() async {
    if (_running) return;
    _running = true;
    try {
      final scope = await owner();
      if (scope == null) return;
      await scope.run(() async {
        final prefs = await SharedPreferences.getInstance();
        final key = UatIdentity.storageKey('reviewPublisher:${scope.companyId}:${scope.userId}');
        final raw = prefs.getString(key);
        var state = <String, dynamic>{};
        if (raw != null) {
          try { state = Map<String, dynamic>.from(jsonDecode(raw) as Map); }
          on FormatException { /* Only the polling checkpoint is rebuilt. */ }
          on TypeError { /* Original financial evidence is never changed. */ }
        }
        final now = clock().millisecondsSinceEpoch;
        if (_integer(state['pauseUntil']) > now) return;
        if (reconcile != null && _integer(state['sweepNextAt']) <= now) {
          final current = await owner();
          if (current?.companyId != scope.companyId || current?.userId != scope.userId) return;
          try {
            final savedCursor=state['sweepCursor'];
            final cursor = savedCursor is String && savedCursor.isNotEmpty ? savedCursor : null;
            final next = await reconcile!(cursor);
            if (next != null && next == cursor) {
              throw StateError('La comprobación repitió la misma página.');
            }
            state['sweepCursor'] = next;
            state['sweepNextAt'] = now + (next == null
                ? const Duration(minutes: 5) : const Duration(seconds: 30)).inMilliseconds;
          } catch (error) {
            final status = error is DioException ? error.response?.statusCode : null;
            final body = error is DioException ? error.response?.data : null;
            final seconds = body is Map ? body['retryAfterSeconds'] : null;
            final retry = error is DioException
                ? parseRetryAfter(error.response?.headers.value('retry-after'), now: clock()) : null;
            final delay = retry ?? (seconds is num && seconds.isFinite && seconds > 0
                ? Duration(seconds: seconds.ceil()) : const Duration(minutes: 5));
            state['sweepNextAt'] = now + delay.inMilliseconds;
            if (status == 400 || status == 404 || error is! DioException) state['sweepCursor'] = null;
            if (status == 401 || status == 429 || status == null || status >= 500) {
              state['pauseUntil'] = now + delay.inMilliseconds;
            }
          }
          if (!await prefs.setString(key, jsonEncode(state))) {
            throw StateError('No se pudo conservar la comprobación automática.');
          }
          if (_integer(state['pauseUntil']) > now) return;
        }
        final records = _map(state['records']);
        if(state['publicationPolicyVersion']!=2) {
          // Old checkpoints could permanently reject a temporary HTTP403 and
          // did not store its status. Recheck those metadata snapshots once;
          // preserve all timing/rate-limit deadlines and financial journals.
          for(final value in records.values) { if(value is Map)value.remove('rejected'); }
          state['publicationPolicyVersion']=2;state['records']=records;
          if(!await prefs.setString(key,jsonEncode(state)))throw StateError('No se pudo actualizar la comprobación automática.');
        }
        final actions = await list(scope);
        var submitted = 0;
        for (final action in actions) {
          // A foreground opening is still determining its outcome. It will
          // either retire its journal or leave genuine uncertainty to publish.
          if (action.type == 'cash.open' && CashRepository.openingInProgressFor(action.companyId, action.userId)) { continue; }
          if (action.companyId != scope.companyId || action.userId != scope.userId ||
              !RecoveryReviewRepository.types.contains(action.type) ||
              action.isAutomaticallyRetryable ||
              (!{'requires_action', 'failed', 'conflict', 'obsolete'}.contains(action.status) &&
                  !(action.status == 'review_resolved' &&
                      action.payload['needsRecoveryReviewRefresh'] == true))) { continue; }
          // A malformed legacy incident must not starve valid new incidents.
          String signature;
          try {
            signature = sha256.convert(utf8.encode(jsonEncode(
              RecoveryReviewRepository.requestFor(action),
            ))).toString();
          } catch (_) { continue; }
          final saved = _map(records[action.id]);
          if (saved['signature'] == signature &&
              (saved['rejected'] == true || _integer(saved['nextAt']) > now)) { continue; }
          if (submitted >= 25) break;
          final current = await owner();
          if (current?.companyId != scope.companyId || current?.userId != scope.userId) {
            break;
          }
          submitted++;
          var failures = saved['signature'] == signature ? _integer(saved['failures']) : 0;
          final record = <String, dynamic>{'signature': signature};
          try {
            await submit(action);
            record['nextAt'] = now + const Duration(minutes: 5).inMilliseconds;
          } catch (error) {
            failures++;
            final status = error is DioException ? error.response?.statusCode : null;
            record['failures'] = failures;
            record['rejected'] = {400, 409, 422}.contains(status);
            record['httpStatus'] = status;
            final delay = Duration(seconds: (30 * failures).clamp(30, 900));
            final retry = error is DioException
                ? parseRetryAfter(error.response?.headers.value('retry-after'), now: clock()) : null;
            final permissionDelay=const Duration(minutes:15);
            final effectiveDelay=status==403
                ? (retry!=null&&retry>permissionDelay?retry:permissionDelay) : (retry??delay);
            final next = now + effectiveDelay.inMilliseconds;
            record['nextAt'] = next;
            if (status == 429 || status == 401 || status == null || status >= 500) {
              state['pauseUntil'] = next;
            }
          }
          records[action.id] = record;
          state['records'] = records;
          if (!await prefs.setString(key, jsonEncode(state))) {
            throw StateError('No se pudo conservar el estado de publicación.');
          }
          if (_integer(state['pauseUntil']) > now) break;
        }
      });
    } finally { _running = false; }
  }
}
