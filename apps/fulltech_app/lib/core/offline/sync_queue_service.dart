import 'dart:async';
import '../app_update/update_critical_operation_gate.dart';
import 'dart:math';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../auth/auth_repository.dart' show tokenStorageProvider;
import '../auth/operation_scope.dart';
import '../config/uat_identity.dart';
import '../api/retry_after.dart';
import '../debug/app_error_reporter.dart';
import '../debug/trace_log.dart';
import '../errors/api_exception.dart';
import '../errors/operation_error_message.dart';
import '../errors/user_safe_error_text.dart';
import '../../modules/ventas/domain/sale_outcome.dart';
import 'offline_store.dart';
import 'pending_sync_action.dart';

typedef SyncQueueHandler = Future<void> Function(Map<String, dynamic> payload);
typedef SyncScopeResolver = Future<OfflineSyncScope?> Function();

/// Una acción de la cola que ya NO debe ejecutarse nunca (por ejemplo, un
/// cierre de turno offline sin identidad de sesión, que no puede asociarse de
/// forma segura al turno correcto). No se reintenta y no bloquea la cola.
///
/// Nunca se usa para ocultar un fallo transitorio: es exclusivamente para
/// operaciones que serían peligrosas si se ejecutaran contra "el recurso
/// actual" en lugar del recurso original.
class ObsoleteSyncOperationException implements Exception {
  const ObsoleteSyncOperationException(this.reason);

  final String reason;

  @override
  String toString() => reason;
}

class OfflineSyncScope {
  final String? companyId;
  final String? userId;

  const OfflineSyncScope({this.companyId, this.userId});

  bool get hasTenant => (companyId ?? '').trim().isNotEmpty;
  bool get hasUser => (userId ?? '').trim().isNotEmpty;

  OfflineSyncScope normalized() {
    String? clean(String? value) {
      final text = value?.trim() ?? '';
      return text.isEmpty ? null : text;
    }

    return OfflineSyncScope(companyId: clean(companyId), userId: clean(userId));
  }
}

class SyncQueueState {
  final int pendingCount;
  final int syncingCount;
  final int errorCount;
  final int conflictCount;
  final int blockedCount;
  final bool isProcessing;
  final DateTime? lastSyncedAt;
  final DateTime? lastAttemptAt;
  final DateTime? lastErrorAt;
  final String? lastError;

  const SyncQueueState({
    this.pendingCount = 0,
    this.syncingCount = 0,
    this.errorCount = 0,
    this.conflictCount = 0,
    this.blockedCount = 0,
    this.isProcessing = false,
    this.lastSyncedAt,
    this.lastAttemptAt,
    this.lastErrorAt,
    this.lastError,
  });

  SyncQueueState copyWith({
    int? pendingCount,
    int? syncingCount,
    int? errorCount,
    int? conflictCount,
    int? blockedCount,
    bool? isProcessing,
    DateTime? lastSyncedAt,
    DateTime? lastAttemptAt,
    DateTime? lastErrorAt,
    String? lastError,
    bool clearError = false,
  }) {
    return SyncQueueState(
      pendingCount: pendingCount ?? this.pendingCount,
      syncingCount: syncingCount ?? this.syncingCount,
      errorCount: errorCount ?? this.errorCount,
      conflictCount: conflictCount ?? this.conflictCount,
      blockedCount: blockedCount ?? this.blockedCount,
      isProcessing: isProcessing ?? this.isProcessing,
      lastSyncedAt: lastSyncedAt ?? this.lastSyncedAt,
      lastAttemptAt: lastAttemptAt ?? this.lastAttemptAt,
      lastErrorAt: clearError ? null : (lastErrorAt ?? this.lastErrorAt),
      lastError: clearError ? null : (lastError ?? this.lastError),
    );
  }
}

final offlineStoreProvider = Provider<OfflineStore>((ref) {
  return OfflineStore.instance;
});

final syncQueueServiceProvider =
    StateNotifierProvider<SyncQueueService, SyncQueueState>((ref) {
      final storage = ref.watch(tokenStorageProvider);
      final service = SyncQueueService(
        ref.read(offlineStoreProvider),
        scopeResolver: () async {
          final user = await storage.getUserSnapshot();
          return OfflineSyncScope(companyId: user?.companyId, userId: user?.id);
        },
      );
      return service;
    });

final syncQueueBootstrapProvider = Provider<void>((ref) {
  Future<void>.microtask(() {
    ref.read(syncQueueServiceProvider.notifier).start();
  });
  /*
   * La conciliación de intentos de cobro con resultado incierto YA NO se hace
   * aquí. La hace `recoveryEngineBootstrapProvider` con disparadores, backoff y
   * single-flight.
   *
   * Motivo del cambio: al arrancar, este barrido y el motor corrían a la vez
   * sobre los mismos intentos. El segundo llegaba cuando el primero tenía el
   * intento «en vuelo», recibía `null` y lo contaba como servidor inalcanzable,
   * aplicando un backoff inexistente. Un solo dueño, una sola pasada.
   */
});

class SyncQueueService extends StateNotifier<SyncQueueState> {
  SyncQueueService(this._store, {SyncScopeResolver? scopeResolver})
    : _scopeResolver = scopeResolver,
      super(const SyncQueueState());

  final OfflineStore _store;
  final SyncScopeResolver? _scopeResolver;
  final Map<String, SyncQueueHandler> _handlers = {};
  OfflineStore get store => _store;
  Future<OfflineSyncScope?> captureScope() => _resolveScope();

  /// Retain the result of a foreground request using the same classification
  /// and retry deadline as background replay. The original identity survives.
  Future<void> retainFailedAttempt(
    PendingSyncAction action,
    Object error,
  ) async {
    final permanent = _isPermanentFailure(error);
    final now = DateTime.now().toUtc();
    await _store.updatePendingAction(
      action.copyWith(
        status: _failureStatus(error, permanent: permanent),
        error: _customerSyncMessage(error),
        permanent: permanent,
        attempts: action.attempts + 1,
        lastAttemptAt: now,
        updatedAt: now,
        nextAttemptAt: permanent
            ? null
            : now.add(_retryAfter(error) ?? _backoffFor(action.attempts + 1)),
        clearNextAttemptAt: permanent,
      ),
    );
    await refreshStats();
  }

  static const Duration staleSyncingAge = Duration(minutes: 2);
  static const String _lastSyncedAtKey = 'sync_queue.last_synced_at';
  static const String _lastAttemptAtKey = 'sync_queue.last_attempt_at';
  static const String _lastErrorAtKey = 'sync_queue.last_error_at';
  static const String _lastErrorKey = 'sync_queue.last_error';

  Timer? _timer;
  bool _started = false;
  bool _processing = false;
  String? _visibleScopeKey;

  String _scopeKey(OfflineSyncScope? scope) => UatIdentity.storageKey(
    'sync_queue.${Uri.encodeComponent(scope?.companyId ?? '')}.${Uri.encodeComponent(scope?.userId ?? '')}',
  );

  String _metaKey(String key, OfflineSyncScope scope) =>
      '${_scopeKey(scope)}.$key';

  Future<bool> _isCurrentScope(OfflineSyncScope scope) async =>
      _scopeKey(await _resolveScope()) == _scopeKey(scope);

  /// Se invoca al terminar cada pasada de la cola (con éxito o con error).
  /// Lo usa el motor de recuperación automática; nunca la venta.
  void Function()? onSyncCompleted;
  final Random _jitter = Random();

  void _patchState(SyncQueueState Function(SyncQueueState current) update) {
    if (!mounted) return;
    state = update(state);
  }

  void start() {
    if (_started) return;
    _started = true;
    _timer = Timer.periodic(
      const Duration(seconds: 20),
      (_) => unawaited(processPending()),
    );
    unawaited(refreshStats());
    unawaited(processPending());
  }

  void registerHandler(String type, SyncQueueHandler handler) {
    _handlers[type] = handler;
  }

  /// Rehabilita acciones `auth_blocked` de UN tipo concreto.
  ///
  /// Solo se usa para operaciones que no dependen del turno ni del estado de una
  /// sesión concreta (por ejemplo, la declaración de un cobro recibido). Tras
  /// volver a iniciar sesión son seguras de reintentar; dejarlas bloqueadas para
  /// siempre sería perder una obligación financiera.
  Future<int> releaseAuthBlocked({
    required String type,
    String? companyId,
    String? userId,
  }) async {
    final scope = await _resolveScope();
    final resolvedCompany = _clean(companyId) ?? scope?.companyId;
    final resolvedUser = _clean(userId) ?? scope?.userId;
    if (resolvedCompany == null ||
        resolvedUser == null ||
        resolvedCompany != scope?.companyId ||
        resolvedUser != scope?.userId) {
      return 0;
    }
    final actions = await _store.listPendingActions(
      companyId: resolvedCompany,
      userId: resolvedUser,
      limit: null,
    );
    var released = 0;
    for (final action in actions) {
      if (type.isNotEmpty && action.type != type) continue;
      if (action.status != 'auth_blocked') continue;
      await _store.updatePendingAction(
        action.copyWith(
          status: 'pending',
          permanent: false,
          clearError: true,
          clearNextAttemptAt: true,
          updatedAt: DateTime.now().toUtc(),
        ),
      );
      released++;
    }
    if (released > 0) {
      TraceLog.log(
        'sync_queue',
        'released auth_blocked type=$type n=$released',
      );
      await refreshStats();
      unawaited(processPending());
    }
    return released;
  }

  Future<PendingSyncAction?> pendingOperation({
    required String companyId,
    required String userId,
    required String operationId,
  }) async {
    final actions = await _store.listPendingActions(
      companyId: companyId,
      userId: userId,
      limit: 100000,
    );
    for (final action in actions) {
      if (action.idempotencyKey == operationId) return action;
    }
    return null;
  }

  Future<void> enqueue({
    required String id,
    required String type,
    required String scope,
    required Map<String, dynamic> payload,
    String? companyId,
    String? userId,
    String? terminalId,
    String? entityType,
    String? entityId,
    String? idempotencyKey,
    String? cacheKey,
    Map<String, dynamic>? cachePayload,
    bool requireDatabase = false,
    DateTime? createdAt,
  }) => UpdateCriticalOperationGate.instance.run(() async {
    final activeScope = await _resolveScope();
    final resolvedCompanyId =
        _clean(companyId) ??
        OperationScope.current?.companyId ??
        activeScope?.companyId;
    final resolvedUserId =
        _clean(userId) ?? OperationScope.current?.userId ?? activeScope?.userId;
    final resolvedIdempotencyKey =
        _clean(idempotencyKey) ??
        _clean(payload['operationId']?.toString()) ??
        _clean(payload['clientRequestId']?.toString());
    await _store.putPendingAction(
      PendingSyncAction(
        id: id,
        type: type,
        scope: scope,
        companyId: resolvedCompanyId,
        userId: resolvedUserId,
        terminalId: _clean(terminalId),
        entityType: _clean(entityType),
        entityId: _clean(entityId) ?? _clean(payload['id']?.toString()),
        idempotencyKey: resolvedIdempotencyKey,
        payload: payload,
        status: 'pending',
        attempts: 0,
        createdAt: createdAt ?? DateTime.now().toUtc(),
        updatedAt: DateTime.now().toUtc(),
      ),
      cacheKey: cacheKey,
      cachePayload: cachePayload,
      requireDatabase: requireDatabase,
    );
    TraceLog.log('sync_queue', 'enqueued type=$type scope=$scope id=$id');
    await refreshStats();
    unawaited(processPending());
  });

  Future<void> remove(String id) async {
    await _store.removePendingAction(id);
    await refreshStats();
  }

  Future<void> refreshStats() async {
    try {
      final scope = await _resolveScope();
      final scopeKey = _scopeKey(scope);
      if (_visibleScopeKey != scopeKey) {
        _visibleScopeKey = scopeKey;
        _patchState((_) => SyncQueueState(isProcessing: _processing));
        if (scope != null && scope.hasTenant && scope.hasUser) {
          await _restoreSyncMeta(scope);
        }
      }
      final stats = scope == null || !scope.hasTenant || !scope.hasUser
          ? {'pending': 0, 'syncing': 0, 'error': 0, 'conflict': 0}
          : await _store.pendingActionStats(
              companyId: scope.companyId,
              userId: scope.userId,
            );
      if (_scopeKey(await _resolveScope()) != scopeKey) return;
      _patchState(
        (current) => current.copyWith(
          pendingCount: stats['pending'] ?? 0,
          syncingCount: stats['syncing'] ?? 0,
          errorCount: stats['error'] ?? 0,
          conflictCount: stats['conflict'] ?? 0,
          blockedCount: stats['blocked'] ?? 0,
        ),
      );
    } catch (error, stackTrace) {
      TraceLog.log(
        'sync_queue',
        'refresh stats failed',
        error: error,
        stackTrace: stackTrace,
      );
      AppErrorReporter.instance.record(
        error,
        stackTrace,
        context: 'SyncQueue.refreshStats',
        title: 'Sincronizacion en segundo plano limitada',
        userMessage:
            'No se pudo actualizar el estado de la cola offline. La app seguira operando y reintentara automaticamente.',
        technicalDetails:
            'Fallo al consultar estadisticas locales de sincronizacion.',
        severity: AppErrorSeverity.warning,
        dedupeKey: 'sync-queue-refresh-stats-failed',
        retryLabel: 'Reintentar',
        onRetry: refreshStats,
      );
      _patchState(
        (current) => current.copyWith(
          lastError: 'No se pudo actualizar el estado de sincronización.',
        ),
      );
    }
  }

  Future<void> processPending() async {
    if (UpdateCriticalOperationGate.instance.restartReserved) return;
    return UpdateCriticalOperationGate.instance.run(_processPendingGuarded);
  }

  Future<void> _processPendingGuarded() async {
    if (_processing) return;
    _processing = true;
    _patchState(
      (current) => current.copyWith(isProcessing: true, clearError: true),
    );

    try {
      final scope = await _resolveScope();
      if (scope == null || !scope.hasTenant || !scope.hasUser) {
        TraceLog.log('sync_queue', 'process skipped without tenant scope');
        return;
      }
      await _store.recoverStaleSyncingActions(
        olderThan: staleSyncingAge,
        companyId: scope.companyId,
        userId: scope.userId,
      );

      final actions = await _store.listPendingActions(
        limit: null,
        companyId: scope.companyId,
        userId: scope.userId,
        dueOnly: true,
        processableOnly: true,
      );
      var processed = 0;
      for (final action in actions) {
        if (processed >= 40) break;
        final currentScope = await _resolveScope();
        if (currentScope?.companyId != scope.companyId ||
            currentScope?.userId != scope.userId) {
          TraceLog.log(
            'sync_queue',
            'processing stopped after session scope changed',
          );
          break;
        }
        final handler = _handlers[action.type];
        if (handler == null) continue;
        if (action.permanent ||
            action.status == 'failed' ||
            action.status == 'conflict' ||
            action.status == 'requires_action' ||
            action.status == 'auth_blocked' ||
            action.status == 'obsolete' ||
            action.status == 'tenant_mismatch') {
          continue;
        }

        // A close must not overtake an earlier write to the same original
        // shift. A failed opening also keeps its dependent operations local.
        final dependencies = await _store.listPendingActions(
          limit: null,
          companyId: scope.companyId,
          userId: scope.userId,
        );
        String sessionOf(PendingSyncAction item) =>
            (item.payload['operationCashSessionId'] ??
                    item.payload['originCashSessionId'] ??
                    item.payload['sessionId'] ??
                    item.payload['clientSessionId'] ??
                    '')
                .toString();
        final sessionId = sessionOf(action);
        if (sessionId.isNotEmpty &&
            dependencies.any(
              (dependency) =>
                  dependency.status != 'review_resolved' &&
                  dependency.id != action.id &&
                  sessionOf(dependency) == sessionId &&
                  (dependency.type == 'cash.open' ||
                      (action.type == 'cash.close' &&
                          PendingSyncAction.compareOrder(dependency, action) <
                              0 &&
                          (dependency.type == 'sales.create' ||
                              dependency.type == 'sales.attempt' ||
                              dependency.type == 'sales.return' ||
                              dependency.type == 'credit.payment' ||
                              dependency.type == 'cash.movement'))),
            )) {
          continue;
        }

        if (action.type == 'catalog.products.stock' ||
            action.type == 'sales.create') {
          final productIds = action.type == 'catalog.products.stock'
              ? <String>{(action.payload['id'] ?? '').toString()}
              : <String>{
                  for (final item
                      in (action.payload['items'] as List? ?? const []))
                    if (item is Map) (item['productId'] ?? '').toString(),
                };
          final pendingDependencies = await _store.listPendingActions(
            companyId: scope.companyId,
            userId: scope.userId,
            limit: null,
          );
          final blocked = pendingDependencies.any((dependency) {
            if (dependency.id == action.id) return false;
            final productId =
                dependency.entityId ??
                dependency.payload['id']?.toString() ??
                dependency.payload['operationId']?.toString();
            if (!productIds.contains(productId)) return false;
            if (dependency.type == 'catalog.products.create') return true;
            return action.type == 'sales.create' &&
                dependency.type == 'catalog.products.stock' &&
                !dependency.createdAt.isAfter(action.createdAt);
          });
          if (blocked) {
            TraceLog.log(
              'sync_queue',
              'waiting for product/stock dependency id=${action.id}',
            );
            continue;
          }
        }

        final now = DateTime.now().toUtc();
        processed++;
        final syncing = action.copyWith(
          status: 'syncing',
          attempts: action.attempts + 1,
          lastAttemptAt: now,
          updatedAt: now,
          clearError: true,
          clearNextAttemptAt: true,
        );
        await _store.updatePendingAction(syncing);
        await _recordAttempt(now, scope);
        await refreshStats();

        try {
          await OperationScope(
            scope.companyId!,
            scope.userId!,
          ).run(() => handler(action.payload));
          await _store.removePendingAction(action.id);
          final syncedAt = DateTime.now().toUtc();
          TraceLog.log(
            'sync_queue',
            'sync success type=${action.type} id=${action.id}',
          );
          await _recordSuccess(syncedAt, scope);
        } catch (error, stackTrace) {
          final permanent = _isPermanentFailure(error);
          final status = _failureStatus(error, permanent: permanent);
          final nextAttemptAt = permanent
              ? null
              : DateTime.now().toUtc().add(
                  _retryAfter(error) ?? _backoffFor(syncing.attempts),
                );
          TraceLog.log(
            'sync_queue',
            'sync $status type=${action.type} id=${action.id} attempts=${syncing.attempts}',
            error: error,
            stackTrace: stackTrace,
          );
          await _store.updatePendingAction(
            syncing.copyWith(
              status: status,
              error: _customerSyncMessage(error),
              nextAttemptAt: nextAttemptAt,
              permanent: permanent,
              updatedAt: DateTime.now().toUtc(),
            ),
          );
          final customerMessage = _customerSyncMessage(error);
          await _recordError(customerMessage, DateTime.now().toUtc(), scope);
        }
      }
    } catch (error, stackTrace) {
      TraceLog.log(
        'sync_queue',
        'process pending failed',
        error: error,
        stackTrace: stackTrace,
      );
      AppErrorReporter.instance.record(
        error,
        stackTrace,
        context: 'SyncQueue.processPending',
        title: 'Sincronizacion protegida',
        userMessage:
            'La sincronizacion en segundo plano encontro un problema y seguira reintentando sin cerrar la aplicacion.',
        technicalDetails:
            'La cola offline detecto un error no controlado mientras procesaba acciones pendientes.',
        severity: AppErrorSeverity.warning,
        dedupeKey: 'sync-queue-process-pending-failed',
        retryLabel: 'Reintentar',
        onRetry: processPending,
      );
      _patchState(
        (current) => current.copyWith(
          lastError:
              'La sincronización en segundo plano encontró un problema y seguirá reintentando.',
        ),
      );
    } finally {
      _processing = false;
      _patchState((current) => current.copyWith(isProcessing: false));
      await refreshStats();
      // Aviso de fin de pasada: el motor de recuperación aprovecha este momento
      // para verificar intentos inciertos con la conexión ya comprobada.
      try {
        onSyncCompleted?.call();
      } catch (error) {
        TraceLog.log(
          'sync_queue',
          'callback.fin.de.pasada.fallido',
          error: error,
        );
      }
    }
  }

  Future<OfflineSyncScope?> _resolveScope() async {
    try {
      return (await _scopeResolver?.call())?.normalized();
    } catch (error, stackTrace) {
      TraceLog.log(
        'sync_queue',
        'scope resolver failed',
        error: error,
        stackTrace: stackTrace,
      );
      return null;
    }
  }

  Future<void> _restoreSyncMeta(OfflineSyncScope scope) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final lastSyncedAt = _parseIso(
        prefs.getString(_metaKey(_lastSyncedAtKey, scope)),
      );
      final lastAttemptAt = _parseIso(
        prefs.getString(_metaKey(_lastAttemptAtKey, scope)),
      );
      final lastErrorAt = _parseIso(
        prefs.getString(_metaKey(_lastErrorAtKey, scope)),
      );
      final lastError = prefs.getString(_metaKey(_lastErrorKey, scope));
      if (!await _isCurrentScope(scope)) return;
      _patchState(
        (current) => current.copyWith(
          lastSyncedAt: lastSyncedAt,
          lastAttemptAt: lastAttemptAt,
          lastErrorAt: lastErrorAt,
          lastError: (lastError ?? '').trim().isEmpty ? null : lastError,
        ),
      );
    } catch (error, stackTrace) {
      TraceLog.log(
        'sync_queue',
        'restore sync metadata failed',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  Future<void> _recordAttempt(DateTime at, OfflineSyncScope scope) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _metaKey(_lastAttemptAtKey, scope),
        at.toUtc().toIso8601String(),
      );
    } catch (_) {}
    if (await _isCurrentScope(scope)) {
      _patchState((current) => current.copyWith(lastAttemptAt: at.toUtc()));
    }
  }

  Future<void> _recordSuccess(DateTime at, OfflineSyncScope scope) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _metaKey(_lastSyncedAtKey, scope),
        at.toUtc().toIso8601String(),
      );
      await prefs.remove(_metaKey(_lastErrorAtKey, scope));
      await prefs.remove(_metaKey(_lastErrorKey, scope));
    } catch (_) {}
    if (!await _isCurrentScope(scope)) return;
    _patchState(
      (current) => current.copyWith(
        lastSyncedAt: at.toUtc(),
        lastErrorAt: null,
        clearError: true,
      ),
    );
  }

  Future<void> _recordError(
    String message,
    DateTime at,
    OfflineSyncScope scope,
  ) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _metaKey(_lastErrorAtKey, scope),
        at.toUtc().toIso8601String(),
      );
      await prefs.setString(_metaKey(_lastErrorKey, scope), message);
    } catch (_) {}
    if (!await _isCurrentScope(scope)) return;
    _patchState(
      (current) =>
          current.copyWith(lastErrorAt: at.toUtc(), lastError: message),
    );
  }

  DateTime? _parseIso(String? value) {
    final text = value?.trim() ?? '';
    if (text.isEmpty) return null;
    return DateTime.tryParse(text)?.toUtc();
  }

  Duration _backoffFor(int attempts) {
    const schedule = <Duration>[
      Duration(seconds: 5),
      Duration(seconds: 15),
      Duration(seconds: 30),
      Duration(minutes: 1),
      Duration(minutes: 5),
      Duration(minutes: 15),
    ];
    final index = (attempts - 1).clamp(0, schedule.length - 1);
    final base = schedule[index];
    return base + Duration(milliseconds: _jitter.nextInt(3000));
  }

  Duration? _retryAfter(Object error) {
    if (error is ApiException) return error.retryAfter;
    if (error is DioException) {
      return parseRetryAfter(error.response?.headers.value('retry-after'));
    }
    return null;
  }

  bool _isPermanentFailure(Object error) {
    // Una operación obsoleta NUNCA se reintenta (no debe volver a evaluarse
    // contra un recurso distinto al original).
    if (error is ObsoleteSyncOperationException) return true;
    if (error is ApiException) {
      if (error.retryable || error.isNetworkError) return false;
      return error.type == ApiErrorType.badRequest ||
          error.type == ApiErrorType.unauthorized ||
          error.type == ApiErrorType.forbidden ||
          error.type == ApiErrorType.notFound ||
          error.type == ApiErrorType.conflict;
    }
    if (error is DioException) {
      final status = error.response?.statusCode;
      if (status == null) return false;
      return status == 400 ||
          status == 401 ||
          status == 403 ||
          status == 404 ||
          status == 409 ||
          status == 422;
    }
    return false;
  }

  bool _isConflictFailure(Object error) {
    if (error is ApiException) return error.type == ApiErrorType.conflict;
    if (error is DioException) return error.response?.statusCode == 409;
    return false;
  }

  bool _isProductHistoryDecisionRequired(Object error) {
    if (error is DioException) {
      final data = error.response?.data;
      if (data is Map) {
        return data['code']?.toString() == 'PRODUCT_HAS_HISTORY' &&
            data['canArchive'] == true;
      }
    }
    if (error is ApiException) {
      return error.displayCode == 'PRODUCT_HAS_HISTORY';
    }
    return false;
  }

  /// En la COLA, un rechazo definitivo no se descarta solo: la venta ya se
  /// registró localmente con el cliente delante, así que alguien tiene que
  /// corregirla o anularla. El contrato `sale_outcome.dart` decide si el
  /// servidor dejó efectos; esta lista decide qué rechazos de una venta YA
  /// cobrada sin conexión exigen que una persona actúe. Un rechazo definitivo
  /// en el cobro ONLINE nunca llega aquí: libera el intento y no abre incidencia.
  bool _requiresHumanAction(Object error) {
    final code = error is DioException
        ? saleFailureCode(error.response?.data)
        : error is ApiException
        ? error.displayCode
        : null;
    return code == 'ORIGIN_SESSION_CLOSED' ||
        code == 'POS_TICKET_ALREADY_SETTLED' ||
        code == 'POS_TICKET_ID_REQUIRED' ||
        code == 'ECF_EMISSION_CONTRACT_BLOCKED' ||
        code == 'ORIGIN_SESSION_NOT_FOUND' ||
        code == 'LEGACY_MISSING_SESSION' ||
        code == 'INSUFFICIENT_WAREHOUSE_STOCK';
  }

  String _failureStatus(Object error, {required bool permanent}) {
    if (error is ObsoleteSyncOperationException) return 'obsolete';
    if (_requiresHumanAction(error)) return 'requires_action';
    if (_isProductHistoryDecisionRequired(error)) return 'requires_action';
    if (_isConflictFailure(error)) return 'conflict';
    if (error is ApiException && error.type == ApiErrorType.unauthorized) {
      return 'auth_blocked';
    }
    if (error is DioException) {
      final status = error.response?.statusCode;
      if (status == 401) return 'auth_blocked';
    }
    return permanent ? 'failed' : 'error';
  }

  String? _clean(String? value) {
    final text = value?.trim() ?? '';
    return text.isEmpty ? null : text;
  }

  String _customerSyncMessage(Object error) {
    final operationMessage = error is DioException
        ? customerOperationErrorMessage(
            error.response?.data,
            statusCode: error.response?.statusCode,
          )
        : error is ApiException
        ? customerOperationErrorMessage(error.message)
        : customerOperationErrorMessage(error.toString());
    if (operationMessage != null) return operationMessage;
    if (error is ObsoleteSyncOperationException) {
      return 'No se aplicó una operación de caja pendiente porque no pudimos comprobar su turno original. Pide al encargado que la revise con soporte; no la registres en otro turno.';
    }
    if (error is ApiException) {
      if (error.type == ApiErrorType.forbidden) {
        return 'Tu usuario no tiene permiso para completar esta operación. Pide ayuda al administrador de la empresa.';
      }
      if (error.type == ApiErrorType.unauthorized) {
        return 'Necesitas iniciar sesión nuevamente para continuar sincronizando.';
      }
      if (error.isNetworkError) {
        return 'No pudimos comunicarnos con el servidor. Tus cambios permanecen guardados y se sincronizarán cuando vuelva la conexión.';
      }
      if (error.type == ApiErrorType.server || error.retryable) {
        return 'Algunas ventas están pendientes de enviarse al servidor. Tus datos permanecen guardados en este dispositivo y volveremos a intentarlo.';
      }
      return userSafeErrorMessage(
        error,
        fallback:
            'No se pudo completar esta operación. Pide ayuda al encargado antes de repetirla.',
      );
    }

    if (error is DioException) {
      final status = error.response?.statusCode;
      if (status == 403) {
        return 'Tu usuario no tiene permiso para completar esta operación. Pide ayuda al administrador de la empresa.';
      }
      if (status == 401) {
        return 'Necesitas iniciar sesión nuevamente para continuar sincronizando.';
      }
      if (status != null && status >= 500) {
        return 'Algunas ventas están pendientes de enviarse al servidor. Tus datos permanecen guardados en este dispositivo y volveremos a intentarlo.';
      }
      if (status == null ||
          error.type == DioExceptionType.connectionTimeout ||
          error.type == DioExceptionType.sendTimeout ||
          error.type == DioExceptionType.receiveTimeout ||
          error.type == DioExceptionType.connectionError ||
          error.type == DioExceptionType.unknown) {
        return 'No pudimos comunicarnos con el servidor. Tus cambios permanecen guardados y se sincronizarán cuando vuelva la conexión.';
      }
    }

    return 'La sincronización encontró un problema. Tus datos permanecen guardados en este dispositivo.';
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }
}
