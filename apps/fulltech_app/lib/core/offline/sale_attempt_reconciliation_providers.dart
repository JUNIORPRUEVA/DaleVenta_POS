import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../api/api_routes.dart';
import '../api/retry_after.dart';
import '../auth/auth_repository.dart';
import '../debug/trace_log.dart';
import 'pending_sync_action.dart';
import 'sale_attempt_audit.dart';
import 'sale_attempt_declaration_providers.dart';
import 'sale_attempt_reconciliation.dart';
import 'sync_queue_service.dart';

/// Reconciliador de intentos de cobro.
///
/// La consulta al backend es de SOLO LECTURA. Si no hay red, el servidor falla o
/// responde algo que no se entiende, se devuelve `null` y el intento se queda
/// intacto: nunca se resuelve un cobro por descarte.
final saleAttemptReconcilerProvider = Provider<SaleAttemptReconciler>((ref) {
  final dio = ref.watch(dioProvider);
  final store = ref.watch(offlineStoreProvider);
  final storage = ref.watch(tokenStorageProvider);

  SaleAttemptAuditEntry buildEntry({
    required PendingSyncAction action,
    required String clientRequestId,
    required SaleAttemptReconciliationResult result,
    required SaleAttemptDecision decision,
    String? actorUserId,
    String? actorRole,
    String? note,
    required DateTime checkedAt,
  }) {
    return SaleAttemptAuditEntry(
      id: '${action.id}#${checkedAt.microsecondsSinceEpoch}#${decision.code}',
      pendingActionId: action.id,
      clientRequestId: clientRequestId,
      decision: decision,
      checkedAt: checkedAt,
      companyId: action.companyId,
      userId: action.userId,
      serverStatus: result.status.name.toUpperCase(),
      guidance: result.guidance,
      voided: result.voided,
      saleId: result.saleId,
      totalSold: result.totalSold,
      paymentMethod: result.paymentMethod,
      movementId: result.movementId,
      actorUserId: actorUserId,
      actorRole: actorRole,
      note: note,
      operationFingerprint: action.operationFingerprint,
      mechanism: SaleAttemptReconciler.mechanism,
    );
  }

  return SaleAttemptReconciler(
    canAccessAttempt: (action) async {
      final user = await storage.getUserSnapshot();
      return user != null &&
          action.companyId == user.companyId &&
          action.userId == user.id;
    },
    listAttempts: ({companyId, userId}) =>
        store.listUnresolvedSaleAttempts(companyId: companyId, userId: userId),
    lookup: (clientRequestId, expectedTotalSold) async {
      try {
        final res = await dio.get(
          '${ApiRoutes.sales}/attempts/$clientRequestId/reconciliation',
          queryParameters: expectedTotalSold == null
              ? null
              : {'expectedTotalSold': expectedTotalSold.toStringAsFixed(2)},
          options: Options(
            extra: const {
              'skipLoader': true,
              'disableRetry': true,
              'disableOfflineCache': true,
            },
          ),
        );
        final data = res.data;
        if (data is Map) return data.cast<String, dynamic>();
        return null;
      } on DioException catch (error) {
        final status = error.response?.statusCode;
        if (status == null) return null;
        return {
          'status': 'UNKNOWN',
          'clientRequestId': clientRequestId,
          'guidance': 'LOOKUP_HTTP_$status',
          if (status == 429)
            'retryAfterSeconds':
                (parseRetryAfter(
                          error.response?.headers.value('retry-after'),
                        ) ??
                        const Duration(minutes: 1))
                    .inSeconds,
        };
      } catch (_) {
        return null;
      }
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
        }) async {
          await store.appendSaleAttemptAudit(
            buildEntry(
              action: action,
              clientRequestId: clientRequestId,
              result: result,
              decision: decision,
              actorUserId: actorUserId,
              actorRole: actorRole,
              note: note,
              checkedAt: DateTime.now().toUtc(),
            ),
          );
          // A publisher or another resolver may have completed this incident
          // while the lookup was in flight. An observation cannot revive it.
          await store.updatePendingActionIfUnchanged(
            action,
            action.copyWith(
              payload: {
                ...action.payload,
                'reconciliationRetryAfterIsServer': result.retryAfter != null || result.guidance == 'LOOKUP_HTTP_429',
                'reconciliationBlocked':
                    result.guidance == 'LOOKUP_HTTP_422' ||
                    result.guidance == 'LOOKUP_HTTP_403' ||
                    result.guidance == 'RESPONSE_MISMATCH_REQUIRES_REVIEW',
              },
              nextAttemptAt: DateTime.now().toUtc().add(
                result.retryAfter ?? const Duration(minutes: 1),
              ),
              updatedAt: DateTime.now().toUtc(),
            ),
          );
        },
    resolveAttempt:
        ({
          required action,
          required clientRequestId,
          required result,
          required decision,
          actorUserId,
          actorRole,
          note,
        }) {
          return store.resolveSaleAttemptAtomically(
            pendingActionId: action.id,
            entry: buildEntry(
              action: action,
              clientRequestId: clientRequestId,
              result: result,
              decision: decision,
              actorUserId: actorUserId,
              actorRole: actorRole,
              note: note,
              checkedAt: DateTime.now().toUtc(),
            ),
          );
        },
    readAudit: ({companyId, clientRequestId, limit = 50}) =>
        store.listSaleAttemptAudit(
          companyId: companyId,
          clientRequestId: clientRequestId,
          limit: limit,
        ),
    declareMoneyReceived:
        ({
          required action,
          required totalDeclared,
          actorUserId,
          actorRole,
          note,
        }) async {
          // La declaración va PRIMERO a la cola local con su propia clave de
          // idempotencia; el servidor solo recibirá una OBLIGACIÓN de
          // conciliación (nunca una venta ni un movimiento de caja).
          try {
            final declaration = await ref
                .read(saleAttemptDeclarationOutboxProvider)
                .declare(
                  action: action,
                  totalDeclared: totalDeclared,
                  actorUserId: actorUserId,
                  actorRole: actorRole,
                  note: note,
                );
            return declaration != null;
          } catch (error, stack) {
            TraceLog.log(
              'reconcile',
              'declaracion.encolado.fallido id=${action.id}: $error',
            );
            debugPrint('[reconcile] declaración no encolada: $error\n$stack');
            return false;
          }
        },
  );
});
