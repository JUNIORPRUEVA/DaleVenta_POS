import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../auth/auth_repository.dart';
import '../auth/operation_scope.dart';
import '../auth/token_storage.dart';
import '../api/retry_after.dart';
import '../errors/api_exception.dart';
import '../debug/trace_log.dart';
import 'offline_store.dart';
import 'pending_sync_action.dart';
import 'sale_registration_closure.dart';
import 'sale_attempt_reconciliation.dart';
import 'sync_queue_service.dart';
import '../../modules/cash/cash_repository.dart';
import '../../modules/cash/cash_providers.dart';

final recoveryReviewRevisionProvider = StateProvider<int>((ref) => 0);

final recoveryReviewRepositoryProvider = Provider<RecoveryReviewRepository>(
  (ref) => RecoveryReviewRepository(
    ref.watch(dioProvider),
    OfflineStore.instance,
    tokenStorage: ref.watch(tokenStorageProvider),
    onChanged: ref.read(syncQueueServiceProvider.notifier).refreshStats,
    onAutomaticSweep: () => ref.read(recoveryReviewRevisionProvider.notifier).state++,
    onResolved: (action, confirmed) async {
      if (action.type.startsWith('cash.')) {
        await ref
            .read(cashRepositoryProvider)
            .applyReviewedOperation(action, financiallyConfirmed: confirmed);
        ref.invalidate(activeCashSessionControllerProvider);
      }
    },
  ),
);

/// Administrative requests never replay the original financial operation.
/// Failed requests leave the original durable incident available to resubmit.
class RecoveryReviewRepository {
  RecoveryReviewRepository(
    this._dio,
    this._store, {
    TokenStorage? tokenStorage,
    Future<void> Function()? onChanged,
    void Function()? onAutomaticSweep,
    Future<void> Function(PendingSyncAction action, bool confirmed)? onResolved,
  }) : _tokenStorage = tokenStorage,
       _onChanged = onChanged,
       _onAutomaticSweep = onAutomaticSweep,
       _onResolved = onResolved;
  final Dio _dio;
  final OfflineStore _store;
  DateTime? _verifyAfter;
  String? _verifyOwner;
  final TokenStorage? _tokenStorage;
  final Future<void> Function()? _onChanged;
  final void Function()? _onAutomaticSweep;
  final Future<void> Function(PendingSyncAction action, bool confirmed)?
  _onResolved;
  static const types = {
    'sales.attempt',
    'sales.create',
    'cash.open',
    'cash.close',
    'cash.movement',
  };
  static const fields = {
    'clientRequestId',
    'operationId',
    'clientSessionId',
    'sessionId',
    'originCashSessionId',
    'expectedTotalSold',
    'openingAmount',
    'closingAmount',
    'amount',
    'type',
    'movementType',
    'paymentMethod',
    'saleOccurredAt',
    'occurredAt',
    'createdAt',
    'openedAt',
  };

  Future<T> _owned<T>(Future<T> Function(OperationScope owner) work) async {
    final user = await (_tokenStorage ?? TokenStorage()).getUserSnapshot();
    if (user == null || (user.companyId ?? '').isEmpty || user.id.isEmpty) {
      throw ApiException('Vuelve a iniciar sesión para revisar incidencias.');
    }
    final owner = OperationScope(user.companyId!, user.id);
    return owner.run(() => work(owner));
  }

  static Map<String, dynamic> requestFor(PendingSyncAction action) {
    if (!types.contains(action.type) ||
        action.isAutomaticallyRetryable ||
        action.status == 'syncing') {
      throw ApiException(
        'Espera a que termine el envío antes de solicitar revisión.',
      );
    }
    final summary = <String, dynamic>{
      for (final entry in action.payload.entries)
        if (fields.contains(entry.key) &&
            (entry.value is String ||
                entry.value is num ||
                entry.value is bool))
          entry.key: entry.value,
    };
    final actionType = action.type == 'sales.attempt' ? 'sales.create' : action.type;
    if (action.type == 'sales.attempt') {
      summary['clientRequestId'] ??= SaleAttemptReconciler.requestIdOf(action);
      if ((summary['clientRequestId'] ?? '').toString().trim().isEmpty) {
        throw ApiException('No se pudo identificar el cobro original.');
      }
    }
    final operation = switch (actionType) {
      'sales.create' => summary['clientRequestId'],
      'cash.movement' => summary['operationId'],
      'cash.open' => summary['clientSessionId'],
      _ => summary['sessionId'],
    };
    final operationId = (operation ?? action.idempotencyKey ?? action.id)
        .toString();
    final amount = switch (actionType) {
      'sales.create' => summary['expectedTotalSold'],
      'cash.open' => summary['openingAmount'],
      'cash.close' => summary['closingAmount'],
      _ => summary['amount'],
    };
    final parsed = amount is num
        ? amount.toDouble()
        : double.tryParse('$amount');
    final session =
        summary['sessionId'] ??
        summary['originCashSessionId'] ??
        summary['clientSessionId'];
    return {
      'sourceActionId': action.id,
      'actionType': actionType,
      'operationId': operationId,
      if (session != null) 'originalSessionId': session,
      if (parsed != null && parsed.isFinite && parsed >= 0)
        'expectedAmount': parsed,
      'payloadSummary': summary,
    };
  }

  Future<void> submit(PendingSyncAction action) => _submit(action,false);

  Future<void> submitBeforeCheckout(PendingSyncAction action) => _submit(action,true);

  Future<void> _submit(PendingSyncAction action,bool beforeCheckout) => _owned((owner) async {
    if (action.companyId != owner.companyId || action.userId != owner.userId) {
      throw ApiException('La incidencia pertenece a otra sesión.');
    }
    final body = requestFor(action);
    late Response<dynamic> result;
    try {
      result = await _dio.post('/recovery/reviews', data: body,
        options:Options(headers:const {'X-Recovery-Closure-Version':'1'},
          receiveTimeout:beforeCheckout?const Duration(seconds:5):null,
          extra:{'skipLoader':true,if(beforeCheckout)'disableRetry':true}));
    } on DioException catch(error) {
      if(error.response?.statusCode!=409 || body['actionType']!='sales.create' || body['expectedAmount']==null)rethrow;
      final proof=await _dio.post('/recovery/reviews/registration/${Uri.encodeComponent(body['operationId'] as String)}/reconcile',
        data:body,options:Options(headers:const {'X-Recovery-Closure-Version':'1'},
          receiveTimeout:Duration(seconds:beforeCheckout?5:15),extra:const {'disableRetry':true,'skipLoader':true}));
      final data=proof.data;
      if(data is! Map || data['companyId']!=owner.companyId || data['sourceUserId']!=owner.userId ||
          data['actionType']!=body['actionType'] || data['operationId']!=body['operationId'] ||
          data['originalSessionId']!=body['originalSessionId'] || data['expectedAmount'] is! num ||
          !(data['expectedAmount'] as num).isFinite ||
          ((data['expectedAmount'] as num)-(body['expectedAmount'] as num)).abs()>0.005) {
        throw ApiException('La comprobación no corresponde al intento original. Se conserva para revisión.');
      }
      if({'RESOLVED_UNREGISTERED','RESOLVED_NOT_PERFORMED'}.contains(data['status'])) {
        await _attach(owner,data,closedActionId:action.id);
      } else if(data['sourceActionId']==action.id) {
        await _attach(owner,data);
      } else if(!{'OPEN','REVIEWING','RESOLVED_REGISTERED'}.contains(data['status'])) {
        rethrow;
      }
      return;
    }
    await _attach(owner, result.data);
  });

  /// Evidence-only sweep: also reaches server cases without a local journal.
  Future<String?> reconcilePage(String? cursor) => _owned((owner) async {
    final response = await _dio.post('/recovery/reviews/reconcile',
      queryParameters: {if (cursor != null) 'cursor': cursor},
      options: Options(receiveTimeout: const Duration(seconds: 15),
        extra: const {'disableRetry': true, 'skipLoader': true}));
    final value = response.data;
    if (value is! Map || value['items'] is! List ||
        (value['nextCursor'] != null && value['nextCursor'] is! String)) {
      throw ApiException('No pudimos comprobar las revisiones automáticas.');
    }
    final current = await (_tokenStorage ?? TokenStorage()).getUserSnapshot();
    if (current?.companyId != owner.companyId || current?.id != owner.userId) {
      throw ApiException('La sesión cambió durante la comprobación.');
    }
    // Validate the whole page before attaching any local result.
    for (final row in value['items'] as List) {
      if (row is! Map || row['companyId'] != owner.companyId ||
          (current?.role != 'ADMIN' && row['sourceUserId'] != owner.userId)) {
        throw ApiException('La respuesta no corresponde a esta cuenta.');
      }
    }
    for (final row in value['items'] as List) {
      if (row['sourceUserId'] == owner.userId) await _attach(owner, row);
    }
    if ((value['items'] as List).any((row) => row['status'] == 'RESOLVED_REGISTERED' || row['status'] == 'RESOLVED_UNREGISTERED')) {
      _onAutomaticSweep?.call();
    }
    return value['nextCursor'] as String?;
  });

  /// One user action: preserve an idempotent administrative snapshot, then
  /// check the original record. Never resubmits the financial operation.
  Future<Map<String, dynamic>> prepare(PendingSyncAction action) =>
      _owned((owner) async {
        final user = await (_tokenStorage ?? TokenStorage()).getUserSnapshot();
        if (user?.role != 'ADMIN' || action.companyId != owner.companyId ||
            action.userId != owner.userId) {
          throw ApiException('Solo el administrador de esta cuenta puede comprobar la operación.');
        }
        final response = await _dio.post('/recovery/reviews', data: requestFor(action),
          options:Options(headers:const {'X-Recovery-Closure-Version':'1'}));
        await _attach(owner, response.data);
        return Map<String, dynamic>.from(response.data as Map);
      });

  Future<void> check(PendingSyncAction action) async {
    final row = await prepare(action);
    await verify(row['id'] as String);
  }

  Future<void> resolveNotPerformed(PendingSyncAction action, String note) async {
    final row = await prepare(action);
    if (row['status'] != 'RESOLVED_NOT_PERFORMED') {
      await decide(row, 'NOT_PERFORMED', note);
    }
    final saved = await _store.listPendingActions(
      companyId: action.companyId, userId: action.userId, limit: null,
    );
    if (!saved.any((a) => a.id == action.id && a.status == 'review_resolved' &&
        a.payload['recoveryReviewStatus'] == 'RESOLVED_NOT_PERFORMED')) {
      throw ApiException('La decisión no está confirmada. La incidencia sigue guardada.');
    }
  }

  Future<List<Map<String, dynamic>>> list() => _owned((owner) async {
    final rows = <Map<String, dynamic>>[];
    final cursors = <String>{};
    String? cursor;
    do {
      final response = await _dio.get(
        '/recovery/reviews',
        queryParameters: {if (cursor != null) 'cursor': cursor},
      );
      if (response.data is! Map || response.data['items'] is! List) {
        throw ApiException('No pudimos comprobar las revisiones del servidor.');
      }
      for (final item in response.data['items'] as List) {
        if (item is! Map || item['companyId'] != owner.companyId) {
          throw ApiException(
            'La respuesta de revisión no coincide con tu empresa.',
          );
        }
        final row = Map<String, dynamic>.from(item);
        rows.add(row);
        if (row['sourceUserId'] == owner.userId) await _attach(owner, row);
      }
      cursor = response.data['nextCursor'] as String?;
      if (cursor != null && !cursors.add(cursor)) {
        throw ApiException('No pudimos completar la consulta de revisiones.');
      }
    } while (cursor != null);
    return rows;
  });

  Future<void> verify(String id) async {
    await verifyEvidence(id);
  }

  Future<Map<String, dynamic>> verifyEvidence(String id) => _owned((owner,
  ) async {
    final key = '${owner.companyId}/${owner.userId}';
    if (_verifyOwner != key) {
      _verifyOwner = key;
      _verifyAfter = null;
    }
    if (_verifyAfter?.isAfter(DateTime.now().toUtc()) == true) {
      throw ApiException(
        'El servidor pidió esperar. Los pendientes siguen guardados.',
      );
    }
    late Response<dynamic> response;
    try {
      response = await _dio.post('/recovery/reviews/$id/verify',
        options: Options(
          receiveTimeout: const Duration(seconds: 10),
          extra: const {'disableRetry': true, 'skipLoader': true},
        ),
      );
    } on DioException catch (error) {
      if (error.response?.statusCode == 429) {
        _verifyAfter = DateTime.now().toUtc().add(
          parseRetryAfter(error.response?.headers.value('retry-after')) ??
              const Duration(minutes: 1),
        );
      }
      rethrow;
    }
    if (response.data is! Map ||
        response.data['id'] != id ||
        response.data['companyId'] != owner.companyId) {
      throw ApiException('No pudimos comprobar la identidad de la revisión.');
    }
    if (response.data['sourceUserId'] == owner.userId) {
      await _attach(owner, response.data);
    }
    return Map<String, dynamic>.from(response.data as Map);
  });

  bool _checkingAll = false;
  static bool _hasClosureProof(Map value, {required String companyId,
      required String sourceUserId, required String operationId, required num? expectedAmount}) {
    final proof=value['registrationClosure'];
    return {'RESOLVED_UNREGISTERED','RESOLVED_NOT_PERFORMED'}.contains(value['status']) && value['financiallyConfirmed']==false &&
        value['retryFinancialOperation']==false && value['registeredEntityId']==null &&
        matchesSaleRegistrationClosure(proof,companyId:companyId,sourceUserId:sourceUserId,
          operationId:operationId,expectedAmount:expectedAmount);
  }
  Future<({int checked, int confirmed, int closed, int kept})> verifyAll(
    List<Map<String, dynamic>> rows, {
    required Future<bool> Function() isCurrentOwner,
    bool Function()? cancelled,
    void Function(int checked, int total)? progress,
  }) => _owned((owner) async {
    final selected = {
      for (final row in rows)
        if (row['companyId'] == owner.companyId &&
            row['needsIntervention'] == true &&
            row['id'] is String)
          row['id'] as String: row,
    }.values.take(500).toList();
    if (_checkingAll) return (checked: 0, confirmed: 0, closed: 0, kept: selected.length);
    _checkingAll = true;
    var checked = 0, confirmed = 0, closed = 0;
    try {
      for (final row in selected) {
        final user = await (_tokenStorage ?? TokenStorage()).getUserSnapshot();
        if (cancelled?.call() == true ||
            user?.role != 'ADMIN' ||
            user?.id != owner.userId ||
            user?.companyId != owner.companyId ||
            !await isCurrentOwner()) {
          break;
        }
        // Stop on the first failed request. Already confirmed cases stay saved;
        // untouched cases remain pending for a later pass.
        try {
          final proof = await verifyEvidence(row['id'] as String);
          checked++;
          if (proof['status'] == 'RESOLVED_REGISTERED' &&
              proof['financiallyConfirmed'] == true &&
              proof['registeredEntityId'] is String &&
              (proof['registeredEntityId'] as String).isNotEmpty) {
            confirmed++;
          } else if (_hasClosureProof(proof,companyId:owner.companyId,
              sourceUserId:'${row['sourceUserId']}',operationId:'${row['operationId']}',
              expectedAmount:row['expectedAmount'] is num?row['expectedAmount'] as num:null)) {
            closed++;
          }
          progress?.call(checked, selected.length);
        } catch (error, stack) {
          TraceLog.log('recovery', 'batch.verification.paused', error: error, stackTrace: stack);
          break;
        }
      }
    } finally {
      _checkingAll = false;
    }
    return (
      checked: checked,
      confirmed: confirmed,
      closed: closed,
      kept: selected.length - confirmed - closed,
    );
  });

  Future<void> decide(Map<String, dynamic> row, String decision, String note) =>
      _owned((owner) async {
        if (row['companyId'] != owner.companyId) {
          throw ApiException('La revisión pertenece a otra empresa.');
        }
        final response = await _dio.post(
          '/recovery/reviews/${row['id']}/decision',
          data: {
            'decision': decision,
            'expectedVersion': row['version'],
            'note': note,
          },
        );
        if (response.data is! Map ||
            response.data['id'] != row['id'] ||
            response.data['companyId'] != owner.companyId) {
          throw ApiException('No pudimos comprobar la decisión guardada.');
        }
        if (response.data['sourceUserId'] == owner.userId) {
          await _attach(owner, response.data);
        }
      });

  Future<void> _attach(OperationScope owner, dynamic value, {String? closedActionId}) async {
    if (value is! Map ||
        value['id'] is! String ||
        (value['id'] as String).isEmpty ||
        value['companyId'] != owner.companyId ||
        value['sourceUserId'] != owner.userId) {
      throw ApiException(
        'La respuesta no identifica la incidencia original. Se conserva para revisión.',
      );
    }
    final current = await (_tokenStorage ?? TokenStorage()).getUserSnapshot();
    if (current?.companyId != owner.companyId || current?.id != owner.userId) {
      return;
    }
    final actions = await _store.listPendingActions(
      companyId: owner.companyId,
      userId: owner.userId,
      limit: null,
    );
    final matching = actions.where(
      (action) => action.id == (closedActionId??value['sourceActionId']),
    );
    if(closedActionId==null && _hasClosureProof(value,companyId:owner.companyId,sourceUserId:owner.userId,
        operationId:'${value['operationId']}',expectedAmount:value['expectedAmount'] is num?value['expectedAmount'] as num:null)) {
      // A handoff can retire the online journal while retaining its financial
      // identity in a blocked offline journal. Resolve each owned, idle alias
      // from the same proof; never interrupt a currently sending/retryable job.
      for(final alias in actions) {
        if(alias.id==value['sourceActionId'] || alias.status=='review_resolved' || alias.status=='syncing' ||
            alias.isAutomaticallyRetryable || !{'sales.attempt','sales.create'}.contains(alias.type)) { continue; }
        final requestId=alias.type=='sales.attempt'?SaleAttemptReconciler.requestIdOf(alias):
            (alias.payload['clientRequestId']??alias.idempotencyKey)?.toString();
        if(requestId==value['operationId'])await _attach(owner,value,closedActionId:alias.id);
      }
    }
    if (matching.length != 1) return;
    final action = matching.single;
    if(closedActionId!=null&&!{'RESOLVED_UNREGISTERED','RESOLVED_NOT_PERFORMED'}.contains(value['status'])) {
      throw ApiException('Solo un cierre comprobado puede resolver este cambio de diario.');
    }
    if ((action.status == 'review_resolved' &&
            action.payload['needsRecoveryReviewRefresh'] != true) || action.status == 'syncing' ||
        action.isAutomaticallyRetryable) { return; }
    final expected = requestFor(action);
    final amount = value['expectedAmount'];
    final wanted = expected['expectedAmount'];
    if (value['actionType'] != expected['actionType'] ||
        value['operationId'] != expected['operationId'] ||
        value['originalSessionId'] != expected['originalSessionId'] ||
        (wanted == null
            ? amount != null
            : amount is! num ||
                  !amount.isFinite ||
                  (amount - (wanted as num)).abs() > 0.005)) {
      throw ApiException(
        'Los datos revisados no coinciden con la operación original. Conserva la incidencia.',
      );
    }
    final status = value['status'];
    if(closedActionId!=null&&!_hasClosureProof(value,companyId:owner.companyId,sourceUserId:owner.userId,
        operationId:expected['operationId'] as String,expectedAmount:wanted is num?wanted:null)) {
      throw ApiException('El cierre del intento original no tiene una prueba válida. Se conserva para revisión.');
    }
    if (status == 'RESOLVED_REGISTERED' &&
        (action.type == 'cash.open' || action.type == 'cash.close') &&
        value['registeredEntityId'] is String &&
        (value['registeredEntityId'] as String).isNotEmpty &&
        value['registeredEntityId'] != expected['originalSessionId']) {
      throw ApiException(
        'El turno confirmado no coincide con la incidencia original. Se conserva para revisión.',
      );
    }
    final confirmed =
        status == 'RESOLVED_REGISTERED' &&
        value['financiallyConfirmed'] == true &&
        value['registeredEntityId'] is String &&
        (value['registeredEntityId'] as String).isNotEmpty &&
        wanted != null;
    final notPerformed =
        status == 'RESOLVED_NOT_PERFORMED' &&
        value['financiallyConfirmed'] == false;
    final closure = value['registrationClosure'];
    final unregistered = status == 'RESOLVED_UNREGISTERED' &&
        (action.type == 'sales.attempt' || action.type == 'sales.create') &&
        _hasClosureProof(value,companyId:owner.companyId,sourceUserId:owner.userId,
          operationId:expected['operationId'] as String,expectedAmount:wanted is num?wanted:null);
    if (status == 'RESOLVED_UNREGISTERED' && !unregistered) {
      throw ApiException('El cierre del intento no tiene una prueba válida. Se conserva para comprobarlo.');
    }
    if (confirmed && action.type == 'sales.create') {
      await _store.markOfflineSaleSynced(
        companyId: owner.companyId,
        clientRequestId: expected['operationId'] as String,
        serverSaleId: value['registeredEntityId'] as String,
      );
    }
    if ((unregistered || notPerformed) && action.type == 'sales.create') {
      await _store.markOfflineSaleConflict(companyId:owner.companyId,
        clientRequestId:expected['operationId'] as String, protectSynced:true,
        conflict:{'code':'SALE_ATTEMPT_CLOSED_UNREGISTERED',
          'message':unregistered?'Intento cerrado sin registro. Evidencia conservada; no se repetirá automáticamente.':
              'Revisión finalizada por el encargado. Evidencia conservada; no se repetirá automáticamente.'});
    }
    if (action.status == 'review_resolved' && !confirmed) return;
    if (confirmed || notPerformed) await _onResolved?.call(action, confirmed);
    await _store.updatePendingActionIfUnchanged(
      action,
      action.copyWith(
        status: confirmed || notPerformed || unregistered
            ? 'review_resolved'
            : 'requires_action',
        permanent: true,
        updatedAt: DateTime.now().toUtc(),
        payload: {
          ...action.payload,
          'recoveryReviewId': value['id'],
          'recoveryReviewStatus': status,
          if (confirmed || notPerformed || unregistered) 'needsRecoveryReviewRefresh': false,
          if (unregistered) 'registrationClosure': Map<String,dynamic>.from(closure as Map),
        },
      ),
    );
    await _onChanged?.call();
  }
}
