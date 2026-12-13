import 'dart:convert';
import '../../../core/app_update/update_critical_operation_gate.dart';

import 'package:dio/dio.dart';
import '../../../features/ecf/data/ecf_connection_guard.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/api/api_routes.dart';
import '../../../core/api/api_error_mapper.dart';
import '../../../core/auth/auth_repository.dart';
import '../../../core/auth/token_storage.dart';
import '../../../core/auth/operation_scope.dart';
import '../../../core/cache/local_json_cache.dart';
import '../../../core/company/company_settings_model.dart';
import '../../../core/company/company_settings_repository.dart';
import '../../../core/debug/trace_log.dart';
import '../../../core/errors/api_exception.dart';
import '../../../core/errors/operation_error_message.dart';
import '../../../core/errors/user_safe_error_text.dart';
import '../../../core/models/product_model.dart';
import '../../../features/catalogo/data/product_pages_loader.dart';
import '../../../core/offline/offline_emergency_policy.dart';
import '../../../core/offline/offline_store.dart';
import '../../../core/offline/sale_attempt_audit.dart';
import '../../../core/offline/pending_sync_action.dart';
import '../../../core/offline/sync_queue_service.dart';
import '../../../core/offline/pos_sale_identity.dart';
import '../../../core/offline/recovery_review_repository.dart';
import '../../../core/usage/client_telemetry_headers.dart';
import '../../../features/warehouses/data/warehouse_repository.dart';
import '../../cash/cash_repository.dart';
import '../../clientes/cliente_model.dart';
import '../domain/sale_outcome.dart';
import '../sales_models.dart';

final ventasRepositoryProvider = Provider<VentasRepository>((ref) {
  final repository = VentasRepository(
    ref.watch(dioProvider),
    ref.read(syncQueueServiceProvider.notifier),
    ref.read(warehouseRepositoryProvider),
    cashRepository: ref.read(cashRepositoryProvider),
    companySettingsRepository: ref.read(companySettingsRepositoryProvider),
    tokenStorage: ref.read(tokenStorageProvider),
  );
  repository.registerSyncHandlers();
  return repository;
});

class SalesPageResult {
  const SalesPageResult({
    required this.items,
    required this.page,
    required this.limit,
    required this.hasMore,
    required this.nextPage,
  });

  final List<SaleModel> items;
  final int page;
  final int limit;
  final bool hasMore;
  final int? nextPage;
}

class VentasRepository {
  final Dio _dio;
  final SyncQueueService _syncQueue;
  final WarehouseRepository _warehouseRepository;
  final CashRepository _cashRepository;
  final Future<String?> Function()? _originCashSessionIdResolver;
  final CompanySettingsRepository _companySettingsRepository;
  final OfflineEmergencyPolicy _offlineEmergencyPolicy;
  final bool _durableSaleAttempts;
  final LocalJsonCache _cache = LocalJsonCache();
  final OfflineStore _offlineStore = OfflineStore.instance;
  final TokenStorage _tokenStorage;
  static const String _createSaleSyncType = 'sales.create';
  static const String _returnSaleSyncType = 'sales.return';
  static const String _creditPaymentSyncType = 'credit.payment';
  static const String _creditsCacheKey = 'sales.credits.v1';
  bool _handlersRegistered = false;
  final Set<String> _creditPaymentsInFlight = {};

  VentasRepository(
    this._dio,
    this._syncQueue,
    this._warehouseRepository, {
    CashRepository? cashRepository,
    Future<String?> Function()? originCashSessionIdResolver,
    CompanySettingsRepository? companySettingsRepository,
    OfflineEmergencyPolicy? offlineEmergencyPolicy,
    TokenStorage? tokenStorage,
    @visibleForTesting bool? durableSaleAttemptsForTesting,
  }) : _cashRepository =
           cashRepository ??
           CashRepository(_dio, _syncQueue, tokenStorage: tokenStorage),
       _tokenStorage = tokenStorage ?? TokenStorage(),
       _originCashSessionIdResolver = originCashSessionIdResolver,
       _companySettingsRepository =
           companySettingsRepository ??
           CompanySettingsRepository(_dio, _syncQueue),
       _offlineEmergencyPolicy =
           offlineEmergencyPolicy ?? OfflineEmergencyPolicy(),
       _durableSaleAttempts = durableSaleAttemptsForTesting ?? !kIsWeb;

  void registerSyncHandlers() {
    if (_handlersRegistered) return;
    _handlersRegistered = true;
    _syncQueue.registerHandler(_createSaleSyncType, (payload) async {
      final clientRequestId = payload['clientRequestId']?.toString().trim();
      final user = await _tokenStorage.getUserSnapshot();
      final companyId = user?.companyId?.trim();
      SaleModel? sale;
      try {
        sale = await _createSaleRemote(
          posTicketId: payload['posTicketId']?.toString(),
          customerId: payload['customerId']?.toString(),
          sourceQuotationId: payload['sourceQuotationId']?.toString(),
          priceListId: payload['priceListId']?.toString(),
          priceListManualOverride: payload['priceListManualOverride'] == true,
          note: payload['note']?.toString(),
          paymentMethod: payload['paymentMethod']?.toString(),
          paymentCashAmount: _nullableDouble(payload['paymentCashAmount']),
          paymentTransferAmount: _nullableDouble(
            payload['paymentTransferAmount'],
          ),
          cashReceived: _nullableDouble(payload['cashReceived']),
          changeAmount: _nullableDouble(payload['changeAmount']),
          creditAmount: _nullableDouble(payload['creditAmount']),
          expectedTotalSold: _nullableDouble(payload['expectedTotalSold']),
          globalDiscountAmount: _nullableDouble(
            payload['globalDiscountAmount'],
          ),
          fiscalVoucherType: payload['fiscalVoucherType']?.toString(),
          sequenceDueDate: payload['sequenceDueDate']?.toString(),
          fiscalCustomerTaxId: payload['fiscalCustomerTaxId']?.toString(),
          fiscalCustomerName: payload['fiscalCustomerName']?.toString(),
          clientRequestId: clientRequestId,
          originCashSessionId: payload['originCashSessionId']?.toString(),
          originTerminalId: payload['originTerminalId']?.toString(),
          terminalId: payload['terminalId']?.toString(),
          warehouseId: payload['warehouseId']?.toString(),
          deviceFingerprint: payload['deviceFingerprint']?.toString(),
          saleOccurredAt: payload['saleOccurredAt']?.toString(),
          items: ((payload['items'] as List?) ?? const [])
              .whereType<Map>()
              .map(
                (item) =>
                    SaleDraftItem.fromPayload(item.cast<String, dynamic>()),
              )
              .toList(growable: false),
        );
      } on DioException catch (error) {
        if (error.response?.statusCode == 409 &&
            (clientRequestId ?? '').isNotEmpty &&
            (companyId ?? '').isNotEmpty) {
          await _offlineStore.markOfflineSaleConflict(
            companyId: companyId!,
            clientRequestId: clientRequestId!,
            conflict: _conflictPayloadFromResponse(error.response?.data),
          );
        }
        rethrow;
      }
      if (sale != null &&
          (clientRequestId ?? '').isNotEmpty &&
          (companyId ?? '').isNotEmpty) {
        await _offlineStore.markOfflineSaleSynced(
          companyId: companyId!,
          clientRequestId: clientRequestId!,
          serverSaleId: sale.id,
        );
      }
    });
    _syncQueue.registerHandler(_returnSaleSyncType, (payload) async {
      await _returnSaleRemote(
        payload['saleId']?.toString() ?? '',
        clientRequestId: payload['clientRequestId']?.toString(),
        originalSaleCashSessionId: payload['originalSaleCashSessionId']
            ?.toString(),
        operationCashSessionId: payload['operationCashSessionId']?.toString(),
        operationOccurredAt: payload['operationOccurredAt']?.toString(),
        reason: payload['reason']?.toString(),
        items: (payload['items'] as List?)
            ?.whereType<Map>()
            .map((e) => e.cast<String, dynamic>())
            .toList(),
      );
    });
    _syncQueue.registerHandler(_creditPaymentSyncType, (payload) async {
      await _addCreditPaymentRemote(
        saleId: payload['saleId']?.toString() ?? '',
        operationId: payload['operationId']?.toString(),
        operationCashSessionId: payload['operationCashSessionId']?.toString(),
        paidAt: payload['paidAt']?.toString(),
        cashAmount: _nullableDouble(payload['cashAmount']) ?? 0,
        transferAmount: _nullableDouble(payload['transferAmount']) ?? 0,
        note: payload['note']?.toString(),
      );
    });
  }

  List<dynamic> _extractRows(dynamic data) {
    if (data is List) return data;
    if (data is Map) {
      const keys = ['items', 'data', 'products', 'rows'];
      for (final key in keys) {
        final candidate = data[key];
        if (candidate is List) return candidate;
      }
    }
    return const [];
  }

  String _extractMessage(dynamic data, String fallback) {
    final operationMessage = customerOperationErrorMessage(data);
    if (operationMessage != null) return operationMessage;
    if (data is Map) {
      final message = data['message'];
      if (message is String &&
          message.trim().isNotEmpty &&
          !looksTechnical(message)) {
        return message;
      }
      if (message is List && message.isNotEmpty) {
        final first = message.first;
        if (first is String &&
            first.trim().isNotEmpty &&
            !looksTechnical(first)) {
          return first;
        }
      }
    }
    return fallback;
  }

  Future<List<SaleModel>> listSales({
    required DateTime from,
    required DateTime to,
    String? userId,
    String? customerId,
    bool includeDeleted = false,
    int? limit,
  }) async {
    final requestedLimit = (limit != null && limit > 0) ? limit : null;
    try {
      return await _requestSalesRows(
        path: ApiRoutes.sales,
        from: from,
        to: to,
        userId: userId,
        customerId: customerId,
        includeDeleted: includeDeleted,
        limit: requestedLimit,
        cacheKey: _salesListCacheKey(
          from: from,
          to: to,
          userId: userId,
          customerId: customerId,
          includeDeleted: includeDeleted,
          limit: requestedLimit,
          page: null,
        ),
      );
    } on DioException catch (e, stackTrace) {
      _logRecentSalesError('GET ${ApiRoutes.sales}', e, stackTrace);
      if (requestedLimit != null && _isLimitPropertyRejected(e)) {
        // Compatibilidad temporal con backend anterior (version skew):
        // el backend NO acepta `limit`; reintentamos UNA vez sin él y
        // recortamos localmente. Solo aplica a este rechazo específico.
        try {
          final compatRows = await _requestSalesRows(
            path: ApiRoutes.sales,
            from: from,
            to: to,
            userId: userId,
            customerId: customerId,
            includeDeleted: includeDeleted,
            limit: null,
            cacheKey: _salesListCacheKey(
              from: from,
              to: to,
              userId: userId,
              customerId: customerId,
              includeDeleted: includeDeleted,
              limit: null,
              page: null,
            ),
          );
          return compatRows.take(requestedLimit).toList(growable: false);
        } on DioException catch (retryError, retryStack) {
          _logRecentSalesError(
            'GET ${ApiRoutes.sales} (compat retry sin limit)',
            retryError,
            retryStack,
          );
        }
      }
      throw ApiException(
        _extractMessage(e.response?.data, 'No se pudieron cargar las ventas'),
        e.response?.statusCode,
      );
    }
  }

  Future<List<SaleModel>> cachedSales({
    required DateTime from,
    required DateTime to,
    String? userId,
    String? customerId,
    bool includeDeleted = false,
    int? limit,
  }) async {
    final data = await _cache.readMap(
      _salesListCacheKey(
        from: from,
        to: to,
        userId: userId,
        customerId: customerId,
        includeDeleted: includeDeleted,
        limit: limit,
        page: null,
      ),
    );
    final rows = _extractRows(data);
    return rows
        .whereType<Map>()
        .map((e) => SaleModel.fromJson(e.cast<String, dynamic>()))
        .toList(growable: false);
  }

  Future<List<SaleModel>> listInvoices({
    required DateTime from,
    required DateTime to,
    String? customerId,
    bool includeDeleted = true,
    int? limit,
  }) async {
    final requestedLimit = (limit != null && limit > 0) ? limit : null;
    try {
      return await _requestSalesRows(
        path: ApiRoutes.salesInvoices,
        from: from,
        to: to,
        customerId: customerId,
        includeDeleted: includeDeleted,
        limit: requestedLimit,
        cacheKey: _salesInvoicesCacheKey(
          from: from,
          to: to,
          customerId: customerId,
          includeDeleted: includeDeleted,
          limit: requestedLimit,
          page: null,
        ),
      );
    } on DioException catch (e, stackTrace) {
      _logRecentSalesError('GET ${ApiRoutes.salesInvoices}', e, stackTrace);
      if (requestedLimit != null && _isLimitPropertyRejected(e)) {
        try {
          final compatRows = await _requestSalesRows(
            path: ApiRoutes.salesInvoices,
            from: from,
            to: to,
            customerId: customerId,
            includeDeleted: includeDeleted,
            limit: null,
            cacheKey: _salesInvoicesCacheKey(
              from: from,
              to: to,
              customerId: customerId,
              includeDeleted: includeDeleted,
              limit: null,
              page: null,
            ),
          );
          return compatRows.take(requestedLimit).toList(growable: false);
        } on DioException catch (retryError, retryStack) {
          _logRecentSalesError(
            'GET ${ApiRoutes.salesInvoices} (compat retry sin limit)',
            retryError,
            retryStack,
          );
        }
      }
      final cached = await cachedInvoices(
        from: from,
        to: to,
        customerId: customerId,
        includeDeleted: includeDeleted,
        limit: limit,
      );
      final offline = await _offlineInvoiceRows(
        from: from,
        to: to,
        customerId: customerId,
        includeDeleted: includeDeleted,
      );
      final merged = _mergeSales(cached, offline);
      if (merged.isNotEmpty) {
        final capped = requestedLimit == null
            ? merged
            : merged.take(requestedLimit).toList(growable: false);
        return capped;
      }
      throw ApiErrorMapper.fromDio(
        e,
        fallbackMessage: 'No se pudieron cargar las facturas',
        dio: _dio,
      );
    }
  }

  Future<SalesPageResult> listInvoicesPage({
    required DateTime from,
    required DateTime to,
    String? customerId,
    bool includeDeleted = true,
    int page = 1,
    int limit = 50,
  }) async {
    final requestedLimit = limit > 0 ? limit : 50;
    final requestedPage = page > 0 ? page : 1;
    try {
      return await _requestSalesPage(
        path: ApiRoutes.salesInvoices,
        from: from,
        to: to,
        customerId: customerId,
        includeDeleted: includeDeleted,
        limit: requestedLimit,
        page: requestedPage,
        cacheKey: _salesInvoicesCacheKey(
          from: from,
          to: to,
          customerId: customerId,
          includeDeleted: includeDeleted,
          limit: requestedLimit,
          page: requestedPage,
        ),
      );
    } on DioException catch (e, stackTrace) {
      _logRecentSalesError('GET ${ApiRoutes.salesInvoices}', e, stackTrace);
      final cached = await cachedInvoicesPage(
        from: from,
        to: to,
        customerId: customerId,
        includeDeleted: includeDeleted,
        limit: requestedLimit,
        page: requestedPage,
      );
      final offline = await _offlineInvoiceRows(
        from: from,
        to: to,
        customerId: customerId,
        includeDeleted: includeDeleted,
      );
      final merged = _mergeSales(cached.items, offline);
      if (merged.isNotEmpty) {
        return _pageLocalSales(
          merged,
          page: requestedPage,
          limit: requestedLimit,
        );
      }
      throw ApiErrorMapper.fromDio(
        e,
        fallbackMessage: 'No se pudieron cargar las facturas',
        dio: _dio,
      );
    }
  }

  Future<List<SaleModel>> cachedInvoices({
    required DateTime from,
    required DateTime to,
    String? customerId,
    bool includeDeleted = true,
    int? limit,
  }) async {
    final data = await _cache.readMap(
      _salesInvoicesCacheKey(
        from: from,
        to: to,
        customerId: customerId,
        includeDeleted: includeDeleted,
        limit: limit,
        page: null,
      ),
    );
    final rows = _extractRows(data);
    return rows
        .whereType<Map>()
        .map((e) => SaleModel.fromJson(e.cast<String, dynamic>()))
        .toList(growable: false);
  }

  Future<SalesPageResult> cachedInvoicesPage({
    required DateTime from,
    required DateTime to,
    String? customerId,
    bool includeDeleted = true,
    int page = 1,
    int limit = 50,
  }) async {
    final requestedLimit = limit > 0 ? limit : 50;
    final requestedPage = page > 0 ? page : 1;
    final data = await _cache.readMap(
      _salesInvoicesCacheKey(
        from: from,
        to: to,
        customerId: customerId,
        includeDeleted: includeDeleted,
        limit: requestedLimit,
        page: requestedPage,
      ),
    );
    return _mapSalesPage(data, requestedPage, requestedLimit);
  }

  Future<SalesSummaryModel> summary({
    required DateTime from,
    required DateTime to,
    String? userId,
    String? customerId,
  }) async {
    try {
      final res = await _dio.get(
        ApiRoutes.salesSummary,
        queryParameters: {
          'from': _dateOnly(from),
          'to': _dateOnly(to),
          if ((userId ?? '').trim().isNotEmpty) 'userId': userId!.trim(),
          if ((customerId ?? '').trim().isNotEmpty)
            'customerId': customerId!.trim(),
        },
        options: Options(extra: const {'skipLoader': true}),
      );
      final raw = res.data;
      if (raw is! Map) {
        throw ApiException(
          'El servidor devolvió una respuesta vacía o inválida al cargar el resumen',
          res.statusCode,
        );
      }
      final data = raw.cast<String, dynamic>();
      await _cache.writeMap(
        _salesSummaryCacheKey(
          from: from,
          to: to,
          userId: userId,
          customerId: customerId,
        ),
        data,
      );
      return SalesSummaryModel.fromJson(data);
    } on DioException catch (e) {
      throw ApiException(
        _extractMessage(e.response?.data, 'No se pudo cargar el resumen'),
        e.response?.statusCode,
      );
    }
  }

  Future<SalesSummaryModel?> cachedSummary({
    required DateTime from,
    required DateTime to,
    String? userId,
    String? customerId,
  }) async {
    final data = await _cache.readMap(
      _salesSummaryCacheKey(
        from: from,
        to: to,
        userId: userId,
        customerId: customerId,
      ),
    );
    if (data == null) return null;
    return SalesSummaryModel.fromJson(data);
  }

  Future<List<SaleModel>> listCredits({bool includePaid = false}) async {
    try {
      final res = await _dio.get(
        ApiRoutes.salesCredits,
        queryParameters: {if (includePaid) 'includePaid': 'true'},
        options: Options(extra: const {'skipLoader': true}),
      );
      final rows = res.data is List ? (res.data as List) : const [];
      if (includePaid) {
        await _cache.writeMap(_creditsCacheKey, {'items': rows});
      }
      return rows
          .whereType<Map>()
          .map((e) => SaleModel.fromJson(e.cast<String, dynamic>()))
          .toList(growable: false);
    } on DioException catch (e) {
      throw ApiException(
        _extractMessage(e.response?.data, 'No se pudieron cargar los créditos'),
        e.response?.statusCode,
      );
    }
  }

  Future<List<SaleModel>> cachedCredits() async {
    final data = await _cache.readMap(_creditsCacheKey);
    final rows = _extractRows(data);
    return rows
        .whereType<Map>()
        .map((e) => SaleModel.fromJson(e.cast<String, dynamic>()))
        .toList(growable: false);
  }

  Future<SaleModel> addCreditPayment({
    required String saleId,
    required double cashAmount,
    required double transferAmount,
    String? note,
  }) => _withCurrentOwner(() async {
    final scope = OperationScope.current;
    final key = '${scope?.companyId}/${scope?.userId}/$saleId';
    if (!_creditPaymentsInFlight.add(key)) {
      throw ApiException(
        'Ya se está registrando un abono. Espera su confirmación.',
      );
    }
    try {
      return await _addCreditPayment(
        saleId: saleId,
        cashAmount: cashAmount,
        transferAmount: transferAmount,
        note: note,
      );
    } finally {
      _creditPaymentsInFlight.remove(key);
    }
  });

  Future<SaleModel> _addCreditPayment({
    required String saleId,
    required double cashAmount,
    required double transferAmount,
    String? note,
  }) async {
    final owner = await _tokenStorage.getUserSnapshot();
    if (owner == null || (owner.companyId ?? '').isEmpty) {
      throw ApiException('Inicia sesión para registrar el abono.');
    }
    final pending = await _offlineStore.listPendingActions(
      companyId: owner.companyId,
      userId: owner.id,
      limit: null,
    );
    if (pending.any(
      (action) =>
          action.type == _creditPaymentSyncType &&
          action.entityId == saleId &&
          action.status != 'review_resolved',
    )) {
      throw ApiException(
        'Este crédito tiene un abono pendiente de confirmar. Sincroniza o revisa esa operación antes de registrar otro.',
      );
    }
    final operationCashSessionId = await _resolveOriginCashSessionId();
    if (operationCashSessionId.isEmpty) {
      throw ApiException('Debes abrir caja antes de registrar un abono.');
    }
    final paidAt = DateTime.now().toUtc();
    final operationId =
        'credit.payment:${paidAt.microsecondsSinceEpoch}:$saleId';
    final payload = {
      'saleId': saleId,
      'operationId': operationId,
      'operationCashSessionId': operationCashSessionId,
      'paidAt': paidAt.toIso8601String(),
      'cashAmount': cashAmount,
      'transferAmount': transferAmount,
      'amount': cashAmount + transferAmount,
      'paymentMethod': cashAmount > 0 && transferAmount > 0
          ? 'mixed'
          : cashAmount > 0
          ? 'cash'
          : 'transfer',
      if ((note ?? '').trim().isNotEmpty) 'note': note!.trim(),
    };
    final action = PendingSyncAction(
      id: '$_creditPaymentSyncType:$operationId',
      type: _creditPaymentSyncType,
      scope: 'sales',
      companyId: owner.companyId,
      userId: owner.id,
      entityType: 'sale_credit_payment',
      entityId: saleId,
      idempotencyKey: operationId,
      payload: payload,
      status: 'pending',
      attempts: 0,
      createdAt: paidAt,
      updatedAt: paidAt,
      // If the process stops after POST, the same identity resumes after this
      // bounded lease. The background queue cannot race the foreground POST.
      nextAttemptAt: paidAt.add(const Duration(minutes: 2)),
    );
    await _offlineStore.putPendingAction(action, requireDatabase: !kIsWeb);
    try {
      await _assertCurrentOwner();
      final confirmed = await _addCreditPaymentRemote(
        saleId: saleId,
        operationId: operationId,
        operationCashSessionId: operationCashSessionId,
        paidAt: paidAt.toIso8601String(),
        cashAmount: cashAmount,
        transferAmount: transferAmount,
        note: note,
      );
      await _assertCurrentOwner();
      await _offlineStore.removePendingAction(action.id);
      await _syncQueue.refreshStats();
      return confirmed;
    } on DioException catch (e) {
      if (_shouldQueueNetworkFailure(e)) {
        await _syncQueue.retainFailedAttempt(action, e);
        return _minimalPendingSale(saleId, status: 'PENDING_SYNC');
      }
      final status = e.response?.statusCode;
      final balanceChanged =
          e.response?.data is Map &&
          e.response!.data['code'] == 'CREDIT_BALANCE_CHANGED';
      if (status == 400 || status == 422 || balanceChanged) {
        // Definitive rejection, retained for audit, never replayed.
        await _offlineStore.updatePendingAction(
          action.copyWith(
            status: 'review_resolved',
            permanent: true,
            error: _extractMessage(
              e.response?.data,
              'Abono rechazado; no aplicado.',
            ),
            updatedAt: DateTime.now().toUtc(),
          ),
        );
      } else {
        await _syncQueue.retainFailedAttempt(action, e);
      }
      throw ApiException(
        _extractMessage(e.response?.data, 'No se pudo registrar el abono'),
        e.response?.statusCode,
      );
    } catch (error) {
      await _syncQueue.retainFailedAttempt(action, error);
      rethrow;
    }
  }

  Future<SaleModel> _addCreditPaymentRemote({
    required String saleId,
    required double cashAmount,
    required double transferAmount,
    String? operationId,
    String? operationCashSessionId,
    String? paidAt,
    String? note,
  }) async {
    final res = await _dio.post(
      ApiRoutes.saleCreditPayments(saleId),
      data: {
        if ((operationId ?? '').trim().isNotEmpty)
          'operationId': operationId!.trim(),
        if ((operationCashSessionId ?? '').trim().isNotEmpty)
          'operationCashSessionId': operationCashSessionId!.trim(),
        if ((paidAt ?? '').trim().isNotEmpty) 'paidAt': paidAt!.trim(),
        'cashAmount': cashAmount,
        'transferAmount': transferAmount,
        if ((note ?? '').trim().isNotEmpty) 'note': note!.trim(),
      },
    );
    final data = (res.data as Map).cast<String, dynamic>();
    final sale = data['sale'];
    final payment = data['payment'];
    final owner = await _tokenStorage.getUserSnapshot();
    if (sale is! Map ||
        sale['id'] != saleId ||
        (sale['companyId'] != null && sale['companyId'] != owner?.companyId) ||
        payment is! Map ||
        '${payment['id'] ?? ''}'.isEmpty ||
        payment['saleId'] != saleId ||
        payment['operationId'] != operationId ||
        payment['companyId'] != owner?.companyId ||
        payment['userId'] != owner?.id ||
        payment['cashSessionId'] != operationCashSessionId ||
        ((_nullableDouble(payment['cashAmount']) ?? double.nan) * 100)
                .roundToDouble() !=
            (cashAmount * 100).roundToDouble() ||
        ((_nullableDouble(payment['transferAmount']) ?? double.nan) * 100)
                .roundToDouble() !=
            (transferAmount * 100).roundToDouble()) {
      throw ApiException(
        'No se pudo comprobar la respuesta del abono. La operación se conserva pendiente; no repitas el pago.',
        409,
      );
    }
    return SaleModel.fromJson(sale.cast<String, dynamic>());
  }

  Future<Map<String, dynamic>> reportsSalesOverview({
    required DateTime from,
    required DateTime to,
    String? category,

    /// Ruta liviana: devuelve SOLO los KPIs de desempeño del periodo con la
    /// misma semantica state-aware del reporte (se usa en las comparativas para
    /// no mostrar dos numeros distintos del mismo KPI).
    bool summaryOnly = false,
  }) async {
    try {
      final res = await _dio.get(
        ApiRoutes.reportsSalesOverview,
        queryParameters: {
          'from': _dateOnly(from),
          'to': _dateOnly(to),
          if ((category ?? '').trim().isNotEmpty) 'category': category!.trim(),
          if (summaryOnly) 'summaryOnly': 'true',
        },
        options: Options(extra: const {'skipLoader': true}),
      );
      final raw = res.data;
      if (raw is! Map) {
        throw ApiException(
          'El servidor devolvió una respuesta vacía o inválida al cargar el reporte',
          res.statusCode,
        );
      }
      return raw.cast<String, dynamic>();
    } on DioException catch (e) {
      throw ApiException(
        _extractMessage(e.response?.data, 'No se pudo cargar el reporte'),
        e.response?.statusCode,
      );
    }
  }

  Future<AdminSalesUsersSummary> adminSummaryByUser({
    required DateTime from,
    required DateTime to,
    String? userId,
  }) async {
    try {
      final res = await _dio.get(
        ApiRoutes.adminSalesSummary,
        queryParameters: {
          'from': _dateOnly(from),
          'to': _dateOnly(to),
          if ((userId ?? '').trim().isNotEmpty) 'userId': userId!.trim(),
        },
        options: Options(extra: const {'skipLoader': true}),
      );
      return AdminSalesUsersSummary.fromJson(
        (res.data as Map).cast<String, dynamic>(),
      );
    } on DioException catch (e) {
      throw ApiException(
        _extractMessage(
          e.response?.data,
          'No se pudo cargar el resumen administrativo de ventas',
        ),
        e.response?.statusCode,
      );
    }
  }

  Future<List<SaleModel>> adminListSalesByUser({
    required DateTime from,
    required DateTime to,
    required String userId,
    bool includeDeleted = false,
  }) async {
    try {
      final res = await _dio.get(
        ApiRoutes.adminSales,
        queryParameters: {
          'from': _dateOnly(from),
          'to': _dateOnly(to),
          'userId': userId.trim(),
          if (includeDeleted) 'includeDeleted': 'true',
        },
        options: Options(extra: const {'skipLoader': true}),
      );

      final rows = res.data is List ? (res.data as List) : const [];
      return rows
          .whereType<Map>()
          .map((e) => SaleModel.fromJson(e.cast<String, dynamic>()))
          .toList(growable: false);
    } on DioException catch (e) {
      throw ApiException(
        _extractMessage(
          e.response?.data,
          'No se pudieron cargar las ventas del usuario',
        ),
        e.response?.statusCode,
      );
    }
  }

  Future<void> deleteSale(String id) async {
    try {
      await _dio.delete(ApiRoutes.saleDetail(id));
    } on DioException catch (e) {
      throw ApiErrorMapper.fromDio(
        e,
        fallbackMessage: 'No se pudo cancelar la venta',
        dio: _dio,
      );
    }
  }

  /// Devuelve la venta y, si la original tenía comprobante electrónico
  /// aceptado, su nota de crédito E34.
  Future<SaleReturnResult> returnSale(
    String id, {
    String? clientRequestId,
    String? originalSaleCashSessionId,
    bool electronic = false,
    String? reason,
    List<Map<String, dynamic>>? items,
  }) async {
    if (electronic) await ensureEcfConnection(_dio);
    final operationCashSessionId = await _resolveOriginCashSessionId();
    if (operationCashSessionId.isEmpty) {
      throw ApiException('Debes abrir caja antes de registrar una devolución.');
    }
    final operationOccurredAt = DateTime.now().toUtc();
    final originalSession = (originalSaleCashSessionId ?? '').trim();
    if (originalSession.isEmpty) {
      throw ApiException(
        'No pudimos identificar el turno original de la venta.',
      );
    }
    final requestId = (clientRequestId ?? '').trim().isNotEmpty
        ? clientRequestId!.trim()
        : _returnClientRequestId(id);
    final payload = {
      'saleId': id,
      'clientRequestId': requestId,
      'operationId': requestId,
      'originalSaleCashSessionId': originalSession,
      'operationCashSessionId': operationCashSessionId,
      'operationOccurredAt': operationOccurredAt.toIso8601String(),
      'paymentMethod': 'refund',
      if (reason != null) 'reason': reason,
      if (items != null) 'items': items,
    };
    try {
      return await _returnSaleRemote(
        id,
        clientRequestId: requestId,
        originalSaleCashSessionId: originalSession,
        operationCashSessionId: operationCashSessionId,
        operationOccurredAt: operationOccurredAt.toIso8601String(),
        reason: reason,
        items: items,
      );
    } on DioException catch (e) {
      if (electronic && ecfCommunicationInterrupted(e)) {
        throw EcfConnectionException(uncertain: true);
      }
      if (_shouldQueueNetworkFailure(e)) {
        await _enqueuePendingSalesAction(
          id: '$_returnSaleSyncType:$requestId',
          type: _returnSaleSyncType,
          entityType: 'sale_return',
          entityId: id,
          idempotencyKey: requestId,
          payload: payload,
          occurredAt: operationOccurredAt,
        );
        return SaleReturnResult(
          sale: _minimalPendingSale('local_$requestId'),
          pendingSync: true,
        );
      }
      throw ApiErrorMapper.fromDio(
        e,
        fallbackMessage: 'No se pudo devolver la venta',
        dio: _dio,
      );
    }
  }

  Future<SaleReturnResult> _returnSaleRemote(
    String id, {
    String? clientRequestId,
    String? originalSaleCashSessionId,
    String? operationCashSessionId,
    String? operationOccurredAt,
    String? reason,
    List<Map<String, dynamic>>? items,
  }) async {
    final res = await _dio.post(
      ApiRoutes.saleReturn(id),
      data: {
        if (reason != null) 'reason': reason,
        if (items != null) 'items': items,
        if ((clientRequestId ?? '').trim().isNotEmpty)
          'clientRequestId': clientRequestId!.trim(),
        if ((originalSaleCashSessionId ?? '').trim().isNotEmpty)
          'originalSaleCashSessionId': originalSaleCashSessionId!.trim(),
        if ((operationCashSessionId ?? '').trim().isNotEmpty)
          'operationCashSessionId': operationCashSessionId!.trim(),
        if ((operationOccurredAt ?? '').trim().isNotEmpty)
          'operationOccurredAt': operationOccurredAt!.trim(),
      },
    );
    return SaleReturnResult(
      sale: SaleModel.fromJson((res.data as Map).cast<String, dynamic>()),
      creditNote: EcfReturnCreditNote.fromJson(
        (res.data as Map)['ecfCreditNote'],
      ),
      fiscalPending: (res.data as Map)['ecfCreditPending'] is Map,
      fiscalPendingMessage:
          ((res.data as Map)['ecfCreditPending'] as Map?)?['message']
              as String?,
    );
  }

  String _returnClientRequestId(String saleId) {
    final normalized = saleId.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '');
    return 'return_req_${DateTime.now().microsecondsSinceEpoch}_$normalized';
  }

  Future<SaleReturnResult> retryRefundFiscal(
    String saleId,
    String refundId,
  ) async {
    final response = await postEcf(
      _dio,
      '/sales/$saleId/refunds/$refundId/fiscal',
    );
    final data = (response.data as Map).cast<String, dynamic>();
    return SaleReturnResult(
      sale: SaleModel.fromJson(data),
      creditNote: EcfReturnCreditNote.fromJson(data['ecfCreditNote']),
      fiscalPending: data['ecfCreditPending'] is Map,
      fiscalPendingMessage:
          (data['ecfCreditPending'] as Map?)?['message'] as String?,
    );
  }

  Future<String> createInvoicePdfShareLink({
    required String saleId,
    required List<int> pdfBytes,
    String? fileName,
  }) async {
    try {
      final response = await _dio.post<Map<String, dynamic>>(
        ApiRoutes.salesPdfShareLink,
        data: {
          'saleId': saleId.trim(),
          'pdfBase64': base64Encode(pdfBytes),
          if (fileName != null && fileName.trim().isNotEmpty)
            'fileName': fileName.trim(),
        },
      );
      final pdfUrl = (response.data?['pdfUrl'] ?? '').toString().trim();
      if (pdfUrl.isEmpty) {
        throw ApiException('No se pudo generar el enlace de la factura');
      }
      return pdfUrl;
    } on DioException catch (e) {
      throw ApiException(
        _extractMessage(
          e.response?.data,
          'No se pudo generar el enlace de la factura',
        ),
        e.response?.statusCode,
      );
    }
  }

  Future<Map<String, dynamic>> purgeAllDebug() async {
    try {
      final res = await _dio.delete(ApiRoutes.salesDebugPurge);
      return Map<String, dynamic>.from(
        (res.data as Map?) ?? const <String, dynamic>{},
      );
    } on DioException catch (e) {
      throw ApiException(
        _extractMessage(e.response?.data, 'No se pudieron limpiar las ventas'),
        e.response?.statusCode,
      );
    }
  }

  Future<SaleModel> getById(String id) async {
    try {
      final res = await _dio.get(ApiRoutes.saleDetail(id));
      return SaleModel.fromJson((res.data as Map).cast<String, dynamic>());
    } on DioException catch (e) {
      throw ApiException(
        _extractMessage(e.response?.data, 'No se pudo cargar la venta'),
        e.response?.statusCode,
      );
    }
  }

  Future<T> _withCurrentOwner<T>(Future<T> Function() body) =>
      UpdateCriticalOperationGate.instance.run(
        () => _withCurrentOwnerGuarded(body),
      );

  Future<T> _withCurrentOwnerGuarded<T>(Future<T> Function() body) async {
    if (OperationScope.current != null) return body();
    final user = await _tokenStorage.getUserSnapshot();
    if (user == null || (user.companyId ?? '').isEmpty) return body();
    return OperationScope(user.companyId!, user.id).run(body);
  }

  Future<void> _assertCurrentOwner() async {
    final owner = OperationScope.current;
    if (owner == null) return;
    final current = await _tokenStorage.getUserSnapshot();
    if (current?.companyId != owner.companyId || current?.id != owner.userId) {
      throw ApiException(
        'La sesión cambió durante la operación. Consulta el historial o el Centro de recuperación de la cuenta original antes de repetirla.',
      );
    }
  }

  Future<int> _checkoutTicketRevision({required String companyId,
    required String userId, required String deviceId, required String ticketId}) async {
    Future<int> revision() => _offlineStore.saleAttemptRevisionForTicket(
      companyId:companyId,userId:userId,deviceId:deviceId,ticketId:ticketId);
    final currentRevision=await revision();
    final key=posSaleRequestId(companyId:companyId,userId:userId,
      deviceId:deviceId,ticketId:ticketId,attemptRevision:currentRevision);
    if(key==null)return currentRevision;
    final actions=await _offlineStore.listPendingActions(companyId:companyId,
      userId:userId,limit:null,includeUnscoped:false);
    final blocked=actions.where((action)=>action.idempotencyKey==key &&
      (action.type=='sales.attempt'||action.type=='sales.create') &&
      action.status!='review_resolved' && action.status!='syncing' &&
      !action.isAutomaticallyRetryable && action.payload['posTicketId']==ticketId &&
      action.payload['deviceFingerprint']==deviceId);
    if(blocked.length!=1)return currentRevision;
    // Query only this ticket's original evidence. Never send the old sale or
    // create a new identity merely because a remote lookup failed.
    try {
      await RecoveryReviewRepository(_dio,_offlineStore,tokenStorage:_tokenStorage,
        onChanged:_syncQueue.refreshStats).submitBeforeCheckout(blocked.single);
    } catch(error,stack) {
      TraceLog.log('recovery','checkout.verification.deferred',error:error,stackTrace:stack);
    }
    await _assertCurrentOwner();
    return revision();
  }

  Future<SaleModel?> createSale({
    String? sourceQuotationId,
    String? customerId,
    String? customerName,
    String? customerPhone,
    String? note,
    String? paymentMethod,
    double? paymentCashAmount,
    double? paymentTransferAmount,
    double? cashReceived,
    double? changeAmount,
    double? creditAmount,
    double? expectedTotalSold,
    double? globalDiscountAmount,
    String? priceListId,
    bool priceListManualOverride = false,
    String? fiscalVoucherType,
    String? sequenceDueDate,
    String? fiscalCustomerTaxId,
    String? fiscalCustomerName,
    // Valores fiscales AUTORITATIVOS del carrito, usados SOLO para el modelo
    // local optimista (impresión inmediata offline). NUNCA se envían al
    // backend (éste recalcula impuestos; el payload NO debe incluir campos
    // que el DTO no acepta).
    double? optimisticTaxableBase,
    double? optimisticTaxAmount,
    double? optimisticExemptAmount,
    double? optimisticDiscountAmount,
    bool? optimisticFiscalTaxEnabled,
    String? clientRequestId,
    String? clientTicketId,
    required List<SaleDraftItem> items,
  }) => _withCurrentOwner(() async {
    if (items.isEmpty) {
      throw ApiException('Agrega al menos un item');
    }
    if (const ['E31', 'E32'].contains(fiscalVoucherType?.trim().toUpperCase()) &&
        items.any((item) => (item.qty * 100 - (item.qty * 100).round()).abs() > 0.000001)) {
      throw ApiException('El comprobante electrónico admite cantidades con hasta dos decimales. Revisa las cantidades antes de cobrar; no se redondearán automáticamente.');
    }
    // Validate before creating any durable attempt. The UI's initial check may
    // be obsolete by the time the payment dialog is confirmed.
    if (const ['E31', 'E32'].contains(fiscalVoucherType?.trim().toUpperCase()) &&
        items.any((item) => item.productId == null &&
          !const ['PRODUCT', 'SERVICE'].contains(item.manualItemType))) {
      throw ApiException('Selecciona Producto o Servicio en cada partida manual antes de cobrar con comprobante electrónico.');
    }
    final originCashSessionId = await _saleCheckoutCashSessionId();
    final normalizedCustomerId = (customerId ?? '').trim();
    final normalizedSourceQuotationId = (sourceQuotationId ?? '').trim();
    final normalizedPriceListId = (priceListId ?? '').trim();
    final occurredAt = DateTime.now().toUtc();
    final syncIdentity = await _resolveSaleSyncIdentity();
    final owner = await _tokenStorage.getUserSnapshot();
    final pinOnlyManualPrice = items.any((item) => item.manualUnitPriceOverride) &&
        owner?.role?.toUpperCase() != 'ADMIN' && owner?.userPermissions['applyDiscounts'] != true;
    final attemptRevision = (clientTicketId ?? '').trim().isEmpty
        ? 0
        : await _checkoutTicketRevision(
            companyId: owner?.companyId?.trim() ?? '',
            userId: owner?.id.trim() ?? '',
            deviceId: syncIdentity.deviceFingerprint?.trim() ?? '',
            ticketId: clientTicketId!.trim(),
          );
    final ticketRequestId = posSaleRequestId(
      companyId: owner?.companyId,
      userId: owner?.id,
      deviceId: syncIdentity.deviceFingerprint,
      ticketId: clientTicketId,
      attemptRevision: attemptRevision,
    );
    if ((clientTicketId ?? '').trim().isNotEmpty && ticketRequestId == null) {
      throw ApiException(
        'No se pudo identificar el ticket. Conserva el carrito y revisa la sesión.',
      );
    }
    if (ticketRequestId != null &&
        (clientRequestId ?? '').trim().isNotEmpty &&
        clientRequestId != ticketRequestId) {
      throw ApiException('La identidad del cobro no coincide con el ticket.');
    }
    final requestId =
        ticketRequestId ??
        ((clientRequestId ?? '').trim().isNotEmpty
            ? clientRequestId!.trim()
            : 'sale_req_${DateTime.now().microsecondsSinceEpoch}');
    final inventoryEnabled = await _currentInventoryEnabled();
    final capturedItems = items
        .map(
          (item) => item.inventoryTrackedSnapshot == null
              ? item.captureInventoryDecision(
                  inventoryEnabled: inventoryEnabled,
                )
              : item,
        )
        .toList(growable: false);
    final payload = {
      'clientRequestId': requestId,
      'originCashSessionId': originCashSessionId,
      if (ticketRequestId != null) 'posTicketId': clientTicketId!.trim(),
      if (attemptRevision > 0) 'posAttemptRevision': attemptRevision,
      'saleOccurredAt': occurredAt.toIso8601String(),
      if ((syncIdentity.deviceFingerprint ?? '').isNotEmpty)
        'deviceFingerprint': syncIdentity.deviceFingerprint,
      if ((syncIdentity.terminalId ?? '').isNotEmpty)
        'terminalId': syncIdentity.terminalId,
      if ((syncIdentity.terminalId ?? '').isNotEmpty)
        'originTerminalId': syncIdentity.terminalId,
      if ((syncIdentity.warehouseId ?? '').isNotEmpty)
        'warehouseId': syncIdentity.warehouseId,
      if (normalizedSourceQuotationId.isNotEmpty)
        'sourceQuotationId': normalizedSourceQuotationId,
      if (normalizedCustomerId.isNotEmpty) 'customerId': normalizedCustomerId,
      if (normalizedPriceListId.isNotEmpty)
        'priceListId': normalizedPriceListId,
      if (priceListManualOverride) 'priceListManualOverride': true,
      if (note != null && note.trim().isNotEmpty) 'note': note.trim(),
      if ((paymentMethod ?? '').trim().isNotEmpty)
        'paymentMethod': paymentMethod!.trim(),
      if (paymentCashAmount != null) 'paymentCashAmount': paymentCashAmount,
      if (paymentTransferAmount != null)
        'paymentTransferAmount': paymentTransferAmount,
      if (cashReceived != null) 'cashReceived': cashReceived,
      if (changeAmount != null) 'changeAmount': changeAmount,
      if (creditAmount != null) 'creditAmount': creditAmount,
      if (expectedTotalSold != null) 'expectedTotalSold': expectedTotalSold,
      if (globalDiscountAmount != null)
        'globalDiscountAmount': globalDiscountAmount,
      if ((fiscalVoucherType ?? '').trim().isNotEmpty)
        'fiscalVoucherType': fiscalVoucherType!.trim().toUpperCase(),
      if (sequenceDueDate != null) 'sequenceDueDate': sequenceDueDate,
      if ((fiscalCustomerTaxId ?? '').trim().isNotEmpty)
        'fiscalCustomerTaxId': fiscalCustomerTaxId!.trim(),
      if ((fiscalCustomerName ?? '').trim().isNotEmpty)
        'fiscalCustomerName': fiscalCustomerName!.trim(),
      'items': capturedItems.map((item) => item.toPayload()).toList(),
    };

    if (const [
      'E31',
      'E32',
    ].contains(fiscalVoucherType?.trim().toUpperCase()) || pinOnlyManualPrice) {
      try {
        await ensureEcfConnection(_dio);
      } on EcfConnectionException {
        if (pinOnlyManualPrice) {
          throw ApiException('El precio manual autorizado con PIN requiere conexión para verificar el permiso antes de cobrar. Conserva el ticket.');
        }
        rethrow;
      }
    }

    String? remoteAttemptId;
    String? remoteAttemptCompanyId;
    String? remoteAttemptUserId;
    await _assertCurrentOwner();
    if (_durableSaleAttempts) {
      final actor = await _tokenStorage.getUserSnapshot();
      if ((actor?.companyId ?? '').trim().isEmpty ||
          (actor?.id ?? '').trim().isEmpty) {
        throw ApiException(
          'No se pudo verificar la identidad del cobro. Revisa la sesión antes de continuar.',
        );
      }
      remoteAttemptId = 'sales.attempt:$requestId';
      remoteAttemptCompanyId = actor!.companyId;
      remoteAttemptUserId = actor.id;
      // Huella del contenido: bloquea repetir ESTE carrito mientras siga sin
      // resolver, sin impedir ventas independientes.
      final operationFingerprint = SaleOperationFingerprint.compute(
        companyId: actor.companyId!,
        originCashSessionId: originCashSessionId,
        paymentMethod: (paymentMethod ?? 'cash').trim().toLowerCase(),
        customerId: normalizedCustomerId,
        priceListId: normalizedPriceListId,
        total: (expectedTotalSold ?? _sumItems(capturedItems)).toStringAsFixed(
          2,
        ),
        items: [
          for (final item in capturedItems)
            (
              productId: item.productId ?? '',
              qty: item.qty,
              price: item.priceSoldUnit,
            ),
        ],
      );
      try {
        await _offlineStore.reserveRemoteSaleAttempt(
          PendingSyncAction(
            id: remoteAttemptId,
            type: 'sales.attempt',
            scope: 'sales',
            companyId: actor.companyId,
            userId: actor.id,
            terminalId: syncIdentity.terminalId,
            entityId: requestId,
            idempotencyKey: requestId,
            payload: payload,
            status: 'requires_action',
            operationFingerprint: operationFingerprint,
            attempts: 0,
            createdAt: occurredAt,
            updatedAt: occurredAt,
          ),
        );
        await _syncQueue.refreshStats();
      } on StateError catch (error) {
        throw ApiException(error.message.toString());
      }
    }

    try {
      final remoteSale = await _createSaleRemote(
        posTicketId: clientTicketId,
        customerId: customerId,
        sourceQuotationId: sourceQuotationId,
        note: note,
        paymentMethod: paymentMethod,
        paymentCashAmount: paymentCashAmount,
        paymentTransferAmount: paymentTransferAmount,
        cashReceived: cashReceived,
        changeAmount: changeAmount,
        creditAmount: creditAmount,
        expectedTotalSold: expectedTotalSold,
        globalDiscountAmount: globalDiscountAmount,
        priceListId: priceListId,
        priceListManualOverride: priceListManualOverride,
        fiscalVoucherType: fiscalVoucherType,
        sequenceDueDate: sequenceDueDate,
        fiscalCustomerTaxId: fiscalCustomerTaxId,
        fiscalCustomerName: fiscalCustomerName,
        clientRequestId: requestId,
        originCashSessionId: originCashSessionId,
        originTerminalId: syncIdentity.terminalId,
        terminalId: syncIdentity.terminalId,
        warehouseId: syncIdentity.warehouseId,
        deviceFingerprint: syncIdentity.deviceFingerprint,
        saleOccurredAt: occurredAt.toIso8601String(),
        items: capturedItems,
      );
      if (remoteSale != null && remoteAttemptId != null) {
        await _offlineStore.removePendingAction(remoteAttemptId);
        await _syncQueue.refreshStats();
      }
      await _assertCurrentOwner();
      return remoteSale;
    } on DioException catch (e) {
      await _assertCurrentOwner();
      if (const [
            'E31',
            'E32',
          ].contains(fiscalVoucherType?.trim().toUpperCase()) &&
          ecfCommunicationInterrupted(e)) {
        throw EcfConnectionException(uncertain: true);
      }
      if (!_shouldQueueNetworkFailure(e)) {
        // Una sola regla decide si el intento se puede liberar. El clasificador
        // se apoya en el código de negocio del backend, no en el estado HTTP:
        // un 409 puede ser un rechazo definitivo (existencias insuficientes) o
        // un conflicto de idempotencia donde la venta original sí se registró.
        final outcome = classifySaleHttpFailure(
          statusCode: e.response?.statusCode,
          responseData: e.response?.data,
        );
        if (remoteAttemptId != null &&
            outcome == SaleOutcomeClass.definitivelyRejected) {
          await _recordDefinitiveRejection(
            attemptId: remoteAttemptId,
            requestId: requestId,
            statusCode: e.response?.statusCode,
            responseData: e.response?.data,
            companyId: remoteAttemptCompanyId,
            userId: remoteAttemptUserId,
          );
        }
        if (_isFiscalClassificationRejection(e)) {
          await _syncQueue.refreshStats();
          throw ApiException('Selecciona Producto o Servicio en cada partida manual antes de cobrar con comprobante electrónico.');
        }
        if (outcome == SaleOutcomeClass.definitivelyRejected &&
            saleFailureCode(e.response?.data) == 'ECF_SALE_TOTALS_MISMATCH') {
          throw ApiException(
            'No se registró la venta. Revisa el descuento y los importes antes de volver a cobrar.',
          );
        }
        throw ApiErrorMapper.fromDio(
          e,
          fallbackMessage: 'No se pudo guardar la venta',
          dio: _dio,
        );
      }
      if ((fiscalVoucherType ?? '').trim().isNotEmpty &&
          fiscalVoucherType?.trim().toUpperCase() != 'NORMAL') {
        throw ApiException(
          remoteAttemptId != null
              ? 'No pudimos confirmar si la factura fiscal se emitió. Revisa el historial con el encargado antes de volver a emitirla.'
              : 'Necesitas internet para emitir una factura con comprobante fiscal (NCF). Conserva el carrito y conecta este equipo antes de continuar.',
          e.response?.statusCode,
        );
      }
      if (pinOnlyManualPrice) {
        throw ApiException('No se confirmó el cobro con precio manual. Consulta el historial o el Centro de recuperación antes de repetirlo; el PIN no se guarda para sincronización.');
      }
      final user = await _tokenStorage.getUserSnapshot();
      final companyId = user?.companyId?.trim();
      final userId = user?.id.trim();
      if (remoteAttemptId != null &&
          (remoteAttemptCompanyId != companyId ||
              remoteAttemptUserId != userId)) {
        throw ApiException(
          'La sesión cambió durante el cobro. Conservamos el intento original para revisión.',
        );
      }
      if ((companyId ?? '').isEmpty || (userId ?? '').isEmpty) {
        throw ApiException(
          'No pudimos comprobar tu usuario y empresa para guardar la venta sin internet. Conecta este equipo y verifica tu sesión antes de continuar.',
          e.response?.statusCode,
        );
      }
      final offlineDecision = await _offlineEmergencyPolicy.canStartOfflineSale(
        companyId: companyId!,
        userId: userId!,
        deviceFingerprint: syncIdentity.deviceFingerprint ?? '',
        nowUtc: occurredAt,
      );
      if (!offlineDecision.allowed) {
        throw ApiException(
          remoteAttemptId == null
              ? offlineDecision.message
              : '${offlineDecision.message} Conservamos el intento de cobro; verifica su resultado antes de iniciar otro.',
          e.response?.statusCode,
        );
      }
      _assertEmergencyOfflinePayment(
        paymentMethod: paymentMethod,
        paymentCashAmount: paymentCashAmount,
        paymentTransferAmount: paymentTransferAmount,
        creditAmount: creditAmount,
        expectedTotalSold: expectedTotalSold,
        items: capturedItems,
        statusCode: e.response?.statusCode,
      );
      final normalizedPaymentMethod = (paymentMethod ?? 'cash')
          .trim()
          .toLowerCase();
      final offlineTotal = expectedTotalSold ?? _sumItems(capturedItems);
      final resolvedPaymentCashAmount =
          paymentCashAmount ??
          (normalizedPaymentMethod == 'cash' ? offlineTotal : 0);
      final resolvedPaymentTransferAmount =
          paymentTransferAmount ??
          (normalizedPaymentMethod == 'transfer' ? offlineTotal : 0);
      final localId = 'local_$requestId';
      final pendingAction = PendingSyncAction(
        id: '$_createSaleSyncType:$localId',
        type: _createSaleSyncType,
        scope: 'sales',
        companyId: companyId,
        userId: userId,
        entityType: 'sale',
        entityId: localId,
        terminalId: syncIdentity.terminalId,
        idempotencyKey: requestId,
        payload: payload,
        status: 'pending',
        attempts: 0,
        createdAt: occurredAt,
        updatedAt: occurredAt,
      );
      final itemPayloads = capturedItems
          .map((item) => item.toPayload())
          .toList();
      await _offlineStore.saveOfflineSaleAtomically(
        localSaleId: localId,
        companyId: companyId,
        userId: userId,
        clientRequestId: requestId,
        salePayload: payload,
        itemPayloads: itemPayloads,
        paymentPayload: {
          'paymentMethod': normalizedPaymentMethod,
          'paymentCashAmount': resolvedPaymentCashAmount,
          'paymentTransferAmount': resolvedPaymentTransferAmount,
          if (cashReceived != null) 'cashReceived': cashReceived,
          if (changeAmount != null) 'changeAmount': changeAmount,
          'creditAmount': creditAmount ?? 0,
        },
        pendingAction: pendingAction,
        totalSold: offlineTotal,
        saleOccurredAt: occurredAt,
        remoteAttemptId: remoteAttemptId,
      );
      await _syncQueue.refreshStats();
      return _optimisticSale(
        id: localId,
        userId: userId,
        userName: _displayNameFromUserSnapshot(user),
        customerId: normalizedCustomerId.isEmpty ? null : normalizedCustomerId,
        customerName: customerName,
        customerPhone: customerPhone,
        note: note,
        paymentMethod: normalizedPaymentMethod,
        paymentCashAmount: resolvedPaymentCashAmount,
        paymentTransferAmount: resolvedPaymentTransferAmount,
        cashReceived: cashReceived,
        changeAmount: changeAmount,
        creditAmount: creditAmount ?? 0,
        optimisticTaxableBase: optimisticTaxableBase,
        optimisticTaxAmount: optimisticTaxAmount,
        optimisticExemptAmount: optimisticExemptAmount,
        optimisticDiscountAmount: optimisticDiscountAmount,
        optimisticFiscalTaxEnabled: optimisticFiscalTaxEnabled,
        fiscalVoucherType: fiscalVoucherType,
        items: capturedItems,
        totalSold: expectedTotalSold,
      );
    }
  });

  Future<SaleModel?> _createSaleRemote({
    String? posTicketId,
    String? customerId,
    String? sourceQuotationId,
    String? note,
    String? paymentMethod,
    double? paymentCashAmount,
    double? paymentTransferAmount,
    double? cashReceived,
    double? changeAmount,
    double? creditAmount,
    double? expectedTotalSold,
    double? globalDiscountAmount,
    String? priceListId,
    bool priceListManualOverride = false,
    String? fiscalVoucherType,
    String? sequenceDueDate,
    String? fiscalCustomerTaxId,
    String? fiscalCustomerName,
    String? clientRequestId,
    String? originCashSessionId,
    String? originTerminalId,
    String? terminalId,
    String? warehouseId,
    String? deviceFingerprint,
    String? saleOccurredAt,
    required List<SaleDraftItem> items,
  }) async {
    final normalizedCustomerId = (customerId ?? '').trim();
    final normalizedSourceQuotationId = (sourceQuotationId ?? '').trim();
    final normalizedPriceListId = (priceListId ?? '').trim();
    final res = await _dio.post(
      ApiRoutes.sales,
      data: {
        if ((posTicketId ?? '').trim().isNotEmpty)
          'posTicketId': posTicketId!.trim(),
        if ((clientRequestId ?? '').trim().isNotEmpty)
          'clientRequestId': clientRequestId!.trim(),
        if ((originCashSessionId ?? '').trim().isNotEmpty)
          'originCashSessionId': originCashSessionId!.trim(),
        if ((saleOccurredAt ?? '').trim().isNotEmpty)
          'saleOccurredAt': saleOccurredAt!.trim(),
        if ((deviceFingerprint ?? '').trim().isNotEmpty)
          'deviceFingerprint': deviceFingerprint!.trim(),
        if ((terminalId ?? '').trim().isNotEmpty)
          'terminalId': terminalId!.trim(),
        if ((originTerminalId ?? '').trim().isNotEmpty)
          'originTerminalId': originTerminalId!.trim(),
        if ((warehouseId ?? '').trim().isNotEmpty)
          'warehouseId': warehouseId!.trim(),
        if (normalizedSourceQuotationId.isNotEmpty)
          'sourceQuotationId': normalizedSourceQuotationId,
        if (normalizedCustomerId.isNotEmpty) 'customerId': normalizedCustomerId,
        if (normalizedPriceListId.isNotEmpty)
          'priceListId': normalizedPriceListId,
        if (priceListManualOverride) 'priceListManualOverride': true,
        if (note != null && note.trim().isNotEmpty) 'note': note.trim(),
        if ((paymentMethod ?? '').trim().isNotEmpty)
          'paymentMethod': paymentMethod!.trim(),
        if (paymentCashAmount != null) 'paymentCashAmount': paymentCashAmount,
        if (paymentTransferAmount != null)
          'paymentTransferAmount': paymentTransferAmount,
        if (cashReceived != null) 'cashReceived': cashReceived,
        if (changeAmount != null) 'changeAmount': changeAmount,
        if (creditAmount != null) 'creditAmount': creditAmount,
        if (expectedTotalSold != null) 'expectedTotalSold': expectedTotalSold,
        if (globalDiscountAmount != null)
          'globalDiscountAmount': globalDiscountAmount,
        if ((fiscalVoucherType ?? '').trim().isNotEmpty)
          'fiscalVoucherType': fiscalVoucherType!.trim().toUpperCase(),
        if (sequenceDueDate != null) 'sequenceDueDate': sequenceDueDate,
        if ((fiscalCustomerTaxId ?? '').trim().isNotEmpty)
          'fiscalCustomerTaxId': fiscalCustomerTaxId!.trim(),
        if ((fiscalCustomerName ?? '').trim().isNotEmpty)
          'fiscalCustomerName': fiscalCustomerName!.trim(),
        'items': items.map((item) => item.toPayload()).toList(),
      },
    );
    if (res.data is Map) {
      final data = (res.data as Map).cast<String, dynamic>();
      final recorded = _nullableDouble(data['totalSold']);
      final expected = expectedTotalSold ?? _sumItems(items);
      if ((clientRequestId ?? '').trim().isEmpty ||
          data['clientRequestId']?.toString() != clientRequestId ||
          data['id'] is! String ||
          (data['id'] as String).trim().isEmpty ||
          !expected.isFinite ||
          recorded == null ||
          !recorded.isFinite ||
          (recorded - expected).abs() > 0.005) {
        throw const ObsoleteSyncOperationException(
          'La respuesta de la venta no coincide con la operación original. Conserva la incidencia y solicita revisión.',
        );
      }
      return SaleModel.fromJson(data);
    }
    throw const ObsoleteSyncOperationException(
      'El servidor no devolvió una confirmación válida. Conserva la incidencia para revisión.',
    );
  }

  Future<String> _resolveOriginCashSessionId() async {
    final fromResolver = (await _originCashSessionIdResolver?.call())?.trim();
    if ((fromResolver ?? '').isNotEmpty) return fromResolver!;
    final originCashSession = await _cashRepository.cachedActiveSession();
    return originCashSession?.shiftId.trim() ?? '';
  }

  Future<String> _saleCheckoutCashSessionId() async {
    // Explicit resolver is used by isolated repository fixtures.
    if (_originCashSessionIdResolver != null) {
      final id = (await _originCashSessionIdResolver())?.trim() ?? '';
      if (id.isEmpty) throw ApiException('Abre un turno de caja antes de cobrar.');
      return id;
    }
    final gate = await _cashRepository.state();
    final reason = gate.checkoutBlockReason();
    if (reason != null) throw ApiException(reason);
    return gate.activeSession!.shiftId;
  }

  bool _isFiscalClassificationRejection(DioException error) {
    // Este rechazo ocurre ANTES de la transacción de la venta: no hay venta ni
    // efectos pendientes. Se comprueba por código, no por estado HTTP, porque
    // el backend lo emite como 400 y como 409 según el camino.
    return saleFailureCode(error.response?.data) ==
        'ECF_LINE_CLASSIFICATION_UNCONFIRMED';
  }

  /// Guarda la evidencia del rechazo definitivo y retira el intento en una sola
  /// operación. Si el registro de evidencia falla, conserva el intento original
  /// para revisión: nunca se borra por separado de su evidencia.
  Future<void> _recordDefinitiveRejection({
    required String attemptId,
    required String requestId,
    required int? statusCode,
    required Object? responseData,
    String? companyId,
    String? userId,
  }) async {
    final code = saleFailureCode(responseData) ?? 'HTTP_${statusCode ?? 0}';
    try {
      final checkedAt = DateTime.now().toUtc();
      final resolved = await _offlineStore.resolveSaleAttemptAtomically(
        pendingActionId: attemptId,
        entry: SaleAttemptAuditEntry(
          id: '$attemptId#${checkedAt.microsecondsSinceEpoch}#'
              '${SaleAttemptDecision.autoDefinitivelyRejected.code}',
          pendingActionId: attemptId,
          clientRequestId: requestId,
          decision: SaleAttemptDecision.autoDefinitivelyRejected,
          checkedAt: checkedAt,
          companyId: companyId,
          userId: userId,
          serverStatus: 'DEFINITIVELY_REJECTED',
          guidance: code,
        ),
      );
      if (resolved) {
        await _syncQueue.refreshStats();
        return;
      }
    } catch (error, stackTrace) {
      TraceLog.log(
        'sales',
        'rechazo.definitivo.sin.evidencia attempt=$attemptId code=$code',
        error: error,
        stackTrace: stackTrace,
      );
    }
    TraceLog.log('sales',
        'rechazo.definitivo.conservado attempt=$attemptId code=$code');
  }

  bool _shouldQueueNetworkFailure(DioException error) {
    final status = error.response?.statusCode;
    return status == null || status >= 500;
  }

  Future<void> _enqueuePendingSalesAction({
    required String id,
    required String type,
    required String entityType,
    required String entityId,
    required String idempotencyKey,
    required Map<String, dynamic> payload,
    required DateTime occurredAt,
  }) async {
    final user = await _tokenStorage.getUserSnapshot();
    final companyId = user?.companyId?.trim();
    final userId = user?.id.trim();
    if ((companyId ?? '').isEmpty || (userId ?? '').isEmpty) {
      throw ApiException(
        'No se pudo guardar la operación offline porque la sesión local no tiene empresa/usuario confiable.',
      );
    }
    String? terminalId;
    try {
      terminalId = (await _resolveSaleSyncIdentity()).terminalId;
    } on Object {
      terminalId = null;
    }
    await _syncQueue.enqueue(
      id: id,
      type: type,
      scope: 'sales',
      companyId: companyId,
      userId: userId,
      terminalId: terminalId,
      entityType: entityType,
      entityId: entityId,
      idempotencyKey: idempotencyKey,
      payload: {
        ...payload,
        if ((terminalId ?? '').isNotEmpty) 'terminalId': terminalId,
        'occurredAt': occurredAt.toUtc().toIso8601String(),
      },
    );
  }

  Future<_SaleSyncIdentity> _resolveSaleSyncIdentity() async {
    String? deviceId;
    try {
      final headers = await ClientTelemetryHeaders.instance.headers();
      deviceId = headers['x-client-device-id']?.trim();
    } catch (_) {
      deviceId = null;
    }

    List<TerminalWarehouseModel> terminals = const [];
    try {
      terminals = await _warehouseRepository.fetchTerminals();
    } on Object {
      terminals = await _warehouseRepository.cachedTerminals();
    }

    TerminalWarehouseModel? selected;
    for (final terminal in terminals) {
      if (terminal.isActive && terminal.deviceBound) {
        selected = terminal;
        break;
      }
    }
    selected ??= terminals
        .where((terminal) => terminal.isActive && terminal.isDefault)
        .cast<TerminalWarehouseModel?>()
        .firstWhere((terminal) => terminal != null, orElse: () => null);
    selected ??= terminals
        .where((terminal) => terminal.isActive)
        .cast<TerminalWarehouseModel?>()
        .firstWhere((terminal) => terminal != null, orElse: () => null);

    return _SaleSyncIdentity(
      deviceFingerprint: deviceId,
      terminalId: selected?.id,
      warehouseId: selected?.defaultWarehouseId,
    );
  }

  Future<bool> _currentInventoryEnabled() async {
    CompanySettings? settings;
    try {
      settings = await _companySettingsRepository.getSettings();
    } catch (_) {
      settings = CompanySettings.empty();
    }
    return settings.inventoryEnabled;
  }

  Map<String, dynamic> _conflictPayloadFromResponse(dynamic data) {
    if (data is Map) {
      return Map<String, dynamic>.from(data);
    }
    return {
      'code': 'OFFLINE_SYNC_CONFLICT',
      'message':
          'Esta venta necesita revisión. Comprueba el historial y pide ayuda al encargado antes de repetir el cobro.',
    };
  }

  SaleModel _optimisticSale({
    required String id,
    required String userId,
    required String userName,
    String? customerId,
    String? customerName,
    String? customerPhone,
    String? note,
    required String paymentMethod,
    required double paymentCashAmount,
    required double paymentTransferAmount,
    double? cashReceived,
    double? changeAmount,
    required double creditAmount,
    double? optimisticTaxableBase,
    double? optimisticTaxAmount,
    double? optimisticExemptAmount,
    double? optimisticDiscountAmount,
    bool? optimisticFiscalTaxEnabled,
    String? fiscalVoucherType,
    required List<SaleDraftItem> items,
    double? totalSold,
  }) {
    final saleItems = items
        .asMap()
        .entries
        .map((entry) {
          final item = entry.value;
          return SaleItemModel(
            id: '${id}_item_${entry.key}',
            productId: item.productId,
            productNameSnapshot: item.name,
            productImageSnapshot: item.imageUrl,
            qty: item.qty,
            priceSoldUnit: item.priceSoldUnit,
            costUnitSnapshot: item.costUnitSnapshot,
            subtotalSold: item.subtotalSold,
            subtotalCost: item.subtotalCost,
            profit: item.profit,
            category: item.product?.categoriaLabel,
            inventoryTrackedSnapshot: item.inventoryTrackedSnapshot ?? false,
          );
        })
        .toList(growable: false);
    final resolvedTotal =
        totalSold ??
        saleItems.fold<double>(0, (sum, item) => sum + item.subtotalSold);
    final totalCost = saleItems.fold<double>(
      0,
      (sum, item) => sum + item.subtotalCost,
    );
    final totalProfit = resolvedTotal - totalCost;
    final paid = paymentCashAmount + paymentTransferAmount;
    final balance = paymentMethod == 'credit'
        ? (resolvedTotal - paid).clamp(0, double.infinity).toDouble()
        : 0.0;

    return SaleModel(
      id: id,
      userId: userId,
      userName: userName,
      customerId: customerId,
      customerName: customerName,
      customerPhone: customerPhone,
      saleDate: DateTime.now(),
      note: note,
      totalSold: resolvedTotal,
      totalCost: totalCost,
      totalProfit: totalProfit,
      commissionAmount: totalProfit > 0 ? totalProfit * 0.1 : 0,
      paymentMethod: paymentMethod,
      paymentCashAmount: paymentCashAmount,
      paymentTransferAmount: paymentTransferAmount,
      cashReceived: cashReceived,
      changeAmount: changeAmount,
      creditAmount: creditAmount,
      creditPaidAmount: paid,
      creditBalance: balance,
      creditStatus: paymentMethod == 'credit'
          ? (balance > 0 ? 'open' : 'paid')
          : 'none',
      fiscalTaxEnabled: optimisticFiscalTaxEnabled ?? false,
      fiscalVoucherType: fiscalVoucherType,
      taxableBase: optimisticTaxableBase ?? 0,
      taxAmount: optimisticTaxAmount ?? 0,
      exemptAmount: optimisticExemptAmount ?? 0,
      discountAmount: optimisticDiscountAmount ?? 0,
      isDeleted: false,
      deletedAt: null,
      items: saleItems,
    );
  }

  SaleModel _minimalPendingSale(String id, {String status = ''}) {
    return SaleModel(
      id: id,
      status: status,
      userId: '',
      userName: null,
      customerId: null,
      customerName: null,
      customerPhone: null,
      saleDate: DateTime.now(),
      note: null,
      totalSold: 0,
      totalCost: 0,
      totalProfit: 0,
      commissionAmount: 0,
      paymentMethod: '',
      paymentCashAmount: 0,
      paymentTransferAmount: 0,
      creditAmount: 0,
      creditPaidAmount: 0,
      creditBalance: 0,
      creditStatus: '',
      isDeleted: false,
      deletedAt: null,
      items: const [],
    );
  }

  String _displayNameFromUserSnapshot(dynamic user) {
    final name = (user?.nombreCompleto ?? '').toString().trim();
    if (name.isNotEmpty) return name;
    final email = (user?.email ?? '').toString().trim();
    if (email.isNotEmpty) return email;
    return 'No disponible';
  }

  Future<List<ProductModel>> fetchProducts({bool forceRefresh = false}) async {
    try {
      // El backend pagina por defecto (50): se recorren TODAS las paginas para
      // que Venta y Cotizaciones encuentren cualquier producto existente y no
      // solo los de la primera pagina.
      return await loadAllProductPages(
        _dio,
        silent: true,
        extra: const {'skipLoader': true},
      );
    } on DioException catch (e) {
      throw ApiException(
        _extractMessage(
          e.response?.data,
          'No se pudieron cargar los productos',
        ),
        e.response?.statusCode,
      );
    }
  }

  Future<List<ClienteModel>> searchClients(String search) async {
    try {
      const pageSize = 100;
      final normalizedSearch = search.trim();
      final clients = <ClienteModel>[];
      var page = 1;
      var totalPages = 1;

      while (page <= totalPages) {
        final res = await _dio.get(
          ApiRoutes.clients,
          queryParameters: {
            if (normalizedSearch.isNotEmpty) 'search': normalizedSearch,
            'page': page,
            'pageSize': pageSize,
          },
          options: Options(extra: const {'skipLoader': true}),
        );

        final raw = res.data;
        final rows = _extractRows(raw);
        clients.addAll(
          rows.whereType<Map>().map(
            (row) => ClienteModel.fromJson(row.cast<String, dynamic>()),
          ),
        );

        totalPages = raw is Map && raw['totalPages'] is num
            ? (raw['totalPages'] as num).toInt()
            : 1;
        if (rows.isEmpty || totalPages <= page) {
          break;
        }
        page += 1;
      }

      return clients;
    } on DioException catch (e) {
      throw ApiException(
        _extractMessage(e.response?.data, 'No se pudieron cargar clientes'),
        e.response?.statusCode,
      );
    }
  }

  Future<ClienteModel> createQuickClient({
    required String nombre,
    required String telefono,
    String? taxId,
    String? businessName,
  }) async {
    try {
      final res = await _dio.post(
        ApiRoutes.clients,
        data: {
          'nombre': nombre.trim(),
          'telefono': telefono.trim(),
          if ((taxId ?? '').trim().isNotEmpty) 'taxId': taxId!.trim(),
          if ((businessName ?? '').trim().isNotEmpty)
            'businessName': businessName!.trim(),
          if ((taxId ?? '').trim().isNotEmpty) 'taxIdType': 'RNC',
        },
      );
      return ClienteModel.fromJson((res.data as Map).cast<String, dynamic>());
    } on DioException catch (e) {
      throw ApiException(
        _extractMessage(e.response?.data, 'No se pudo crear el cliente'),
        e.response?.statusCode,
      );
    }
  }

  /// Actualiza/completa los datos fiscales de un Cliente existente
  /// (PATCH /clients/:id). Respetado el ownership por empresa en el backend.
  Future<ClienteModel> updateClientFiscal({
    required String id,
    String? taxId,
    String? nombre,
  }) async {
    try {
      final res = await _dio.patch(
        ApiRoutes.clientDetail(id),
        data: {
          if ((taxId ?? '').trim().isNotEmpty) 'taxId': taxId!.trim(),
          if ((nombre ?? '').trim().isNotEmpty) 'nombre': nombre!.trim(),
        },
      );
      return ClienteModel.fromJson((res.data as Map).cast<String, dynamic>());
    } on DioException catch (e) {
      throw ApiException(
        _extractMessage(e.response?.data, 'No se pudo actualizar el cliente'),
        e.response?.statusCode,
      );
    }
  }

  String _dateOnly(DateTime date) {
    final month = date.month.toString().padLeft(2, '0');
    final day = date.day.toString().padLeft(2, '0');
    return '${date.year}-$month-$day';
  }

  String _salesListCacheKey({
    required DateTime from,
    required DateTime to,
    String? userId,
    String? customerId,
    required bool includeDeleted,
    int? limit,
    int? page,
  }) {
    final user = _cacheKeyPart(userId);
    final customer = _cacheKeyPart(customerId);
    final capped = limit != null && limit > 0 ? 'l$limit' : 'all';
    final pagePart = page != null && page > 0 ? 'p$page' : 'p1';
    return 'sales.list.v2.${_dateOnly(from)}.${_dateOnly(to)}.$user.$customer.$includeDeleted.$capped.$pagePart';
  }

  String _salesSummaryCacheKey({
    required DateTime from,
    required DateTime to,
    String? userId,
    String? customerId,
  }) {
    final user = _cacheKeyPart(userId);
    final customer = _cacheKeyPart(customerId);
    return 'sales.summary.v1.${_dateOnly(from)}.${_dateOnly(to)}.$user.$customer';
  }

  String _salesInvoicesCacheKey({
    required DateTime from,
    required DateTime to,
    String? customerId,
    required bool includeDeleted,
    int? limit,
    int? page,
  }) {
    final customer = _cacheKeyPart(customerId);
    final capped = limit != null && limit > 0 ? 'l$limit' : 'all';
    final pagePart = page != null && page > 0 ? 'p$page' : 'p1';
    return 'sales.invoices.v2.${_dateOnly(from)}.${_dateOnly(to)}.$customer.$includeDeleted.$capped.$pagePart';
  }

  /// Escribe en caché sin bloquear/fallar la respuesta de red: un problema
  /// local (p. ej. base SQLite ocupada) NUNCA debe dejar colgada la carga
  /// de ventas recientes.
  Future<void> _tryWriteCache(String key, Map<String, dynamic> value) async {
    try {
      await _cache.writeMap(key, value);
    } catch (error, stackTrace) {
      TraceLog.log(
        'ventas_cache',
        'write fallo key=$key (no bloquea la respuesta)',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  /// Ejecuta GET /sales o /sales/invoices con `limit` opcional, escribe la
  /// caché y mapea a SaleModel. Lanza [DioException] hacia arriba.
  Future<List<SaleModel>> _requestSalesRows({
    required String path,
    required DateTime from,
    required DateTime to,
    String? userId,
    String? customerId,
    required bool includeDeleted,
    int? limit,
    required String cacheKey,
  }) async {
    final page = await _requestSalesPage(
      path: path,
      from: from,
      to: to,
      userId: userId,
      customerId: customerId,
      includeDeleted: includeDeleted,
      limit: limit,
      page: null,
      cacheKey: cacheKey,
    );
    return page.items;
  }

  Future<SalesPageResult> _requestSalesPage({
    required String path,
    required DateTime from,
    required DateTime to,
    String? userId,
    String? customerId,
    required bool includeDeleted,
    int? limit,
    int? page,
    required String cacheKey,
  }) async {
    final requestedLimit = (limit != null && limit > 0) ? limit : null;
    final requestedPage = (page != null && page > 0) ? page : null;
    final query = <String, dynamic>{
      'from': _dateOnly(from),
      'to': _dateOnly(to),
      if ((userId ?? '').trim().isNotEmpty) 'userId': userId!.trim(),
      if ((customerId ?? '').trim().isNotEmpty)
        'customerId': customerId!.trim(),
      if (includeDeleted) 'includeDeleted': 'true',
      if (requestedLimit != null) 'limit': requestedLimit,
      if (requestedPage != null) 'page': requestedPage,
    };
    TraceLog.log('RECENT_SALES', 'request GET $path params=$query');
    final res = await _dio.get(
      path,
      queryParameters: query,
      options: Options(extra: const {'skipLoader': true}),
    );
    final rows = _extractRows(res.data);
    final pageResult = _mapSalesPage(
      res.data,
      requestedPage ?? 1,
      requestedLimit ?? rows.length,
    );
    await _tryWriteCache(cacheKey, {
      'items': rows,
      'page': pageResult.page,
      'limit': pageResult.limit,
      'hasMore': pageResult.hasMore,
      'nextPage': pageResult.nextPage,
    });
    final mapped = pageResult.items;
    TraceLog.log(
      'RECENT_SALES',
      'response GET $path status=${res.statusCode} items=${mapped.length} '
          'page=${pageResult.page} hasMore=${pageResult.hasMore}',
    );
    return pageResult;
  }

  SalesPageResult _mapSalesPage(
    dynamic data,
    int fallbackPage,
    int fallbackLimit,
  ) {
    final rows = _extractRows(data);
    final mapped = rows
        .whereType<Map>()
        .map((e) => SaleModel.fromJson(e.cast<String, dynamic>()))
        .toList(growable: false);
    if (data is Map) {
      final page = _readInt(data['page']) ?? fallbackPage;
      final limit = _readInt(data['limit']) ?? fallbackLimit;
      final hasMore = data['hasMore'] == true;
      final nextPage = _readInt(data['nextPage']);
      return SalesPageResult(
        items: mapped,
        page: page,
        limit: limit,
        hasMore: hasMore,
        nextPage: nextPage,
      );
    }
    return SalesPageResult(
      items: mapped,
      page: fallbackPage,
      limit: fallbackLimit,
      hasMore: false,
      nextPage: null,
    );
  }

  Future<List<SaleModel>> _offlineInvoiceRows({
    required DateTime from,
    required DateTime to,
    String? customerId,
    required bool includeDeleted,
  }) async {
    if (!includeDeleted) {
      // Las ventas offline locales no representan anulaciones/devoluciones;
      // son facturas creadas en este dispositivo y pendientes de sync.
    }
    final user = await _tokenStorage.getUserSnapshot();
    final companyId = user?.companyId?.trim();
    if ((companyId ?? '').isEmpty) return const [];

    try {
      final rows = await _offlineStore.listOfflineSales(
        companyId: companyId!,
        limit: 500,
      );
      final mapped = <SaleModel>[];
      final reviewed = await _offlineStore.reviewedFinancialOperationIds(
        companyId: companyId,
        type: 'sales.create',
        onlyNotPerformed: true,
      );
      for (final row in rows) {
        if (reviewed.contains(row['clientRequestId']?.toString())) continue;
        final sale = _offlineSaleToModel(
          row,
          currentUserName: user?.nombreCompleto,
        );
        if (sale == null) continue;
        if (!_isSaleDateInRange(sale.saleDate, from: from, to: to)) continue;
        final requestedCustomer = (customerId ?? '').trim();
        if (requestedCustomer.isNotEmpty &&
            (sale.customerId ?? '').trim() != requestedCustomer) {
          continue;
        }
        mapped.add(sale);
      }
      mapped.sort((a, b) {
        final bDate = b.saleDate ?? DateTime.fromMillisecondsSinceEpoch(0);
        final aDate = a.saleDate ?? DateTime.fromMillisecondsSinceEpoch(0);
        return bDate.compareTo(aDate);
      });
      return mapped;
    } catch (error, stackTrace) {
      TraceLog.log(
        'RECENT_SALES',
        'offline invoice fallback fallo (no bloquea error remoto)',
        error: error,
        stackTrace: stackTrace,
      );
      return const [];
    }
  }

  SaleModel? _offlineSaleToModel(
    Map<String, dynamic> row, {
    String? currentUserName,
  }) {
    final payloadRaw = row['payload'];
    if (payloadRaw is! Map) return null;
    final payload = payloadRaw.cast<String, dynamic>();
    final saleId = (row['serverId'] ?? row['localId'] ?? '').toString().trim();
    if (saleId.isEmpty) return null;

    final itemRows = ((payload['items'] as List?) ?? const [])
        .whereType<Map>()
        .map((item) => item.cast<String, dynamic>())
        .toList(growable: false);
    final items = itemRows
        .asMap()
        .entries
        .map((entry) {
          final item = entry.value;
          final qty = _nullableDouble(item['qty']) ?? 0;
          final price = _nullableDouble(item['priceSoldUnit']) ?? 0;
          final cost = _nullableDouble(item['costUnitSnapshot']) ?? 0;
          final subtotalSold =
              _nullableDouble(item['subtotalSold']) ?? (qty * price);
          final subtotalCost =
              _nullableDouble(item['subtotalCost']) ?? (qty * cost);
          return SaleItemModel(
            id: '${saleId}_item_${entry.key}',
            productId: item['productId']?.toString(),
            productSource: item['productSource']?.toString(),
            sourceProductId: item['sourceProductId']?.toString(),
            productNameSnapshot:
                (item['productNameSnapshot'] ??
                        item['productName'] ??
                        'Producto')
                    .toString(),
            productImageSnapshot:
                (item['productImageSnapshot'] ?? item['imageUrl'])?.toString(),
            qty: qty,
            priceSoldUnit: price,
            costUnitSnapshot: cost,
            subtotalSold: subtotalSold,
            subtotalCost: subtotalCost,
            profit:
                _nullableDouble(item['profit']) ??
                (subtotalSold - subtotalCost),
            category: item['category']?.toString(),
            unitCodeSnapshot:
                (item['unitCodeSnapshot'] ?? item['unitCode'] ?? 'UNIT')
                    .toString(),
            unitNameSnapshot:
                (item['unitNameSnapshot'] ?? item['unitName'] ?? 'Unidad')
                    .toString(),
            unitSymbolSnapshot:
                (item['unitSymbolSnapshot'] ?? item['unitSymbol'] ?? 'u')
                    .toString(),
            unitPrecisionSnapshot:
                int.tryParse(
                  (item['unitPrecisionSnapshot'] ?? item['unitPrecision'] ?? 0)
                      .toString(),
                ) ??
                0,
            inventoryTrackedSnapshot:
                item['inventoryTrackedSnapshot'] == true ||
                item['inventory_tracked_snapshot'] == true,
            grossAmount: _nullableDouble(item['grossAmount']) ?? 0,
            lineDiscountAmount:
                _nullableDouble(item['lineDiscountAmount']) ?? 0,
            taxableBase: _nullableDouble(item['taxableBase']) ?? 0,
            taxRate: _nullableDouble(item['taxRate']) ?? 0,
            taxAmount: _nullableDouble(item['taxAmount']) ?? 0,
            exemptAmount: _nullableDouble(item['exemptAmount']) ?? 0,
            taxIncluded: item['taxIncluded'] == true,
            taxExempt: item['taxExempt'] != false,
          );
        })
        .toList(growable: false);

    final totalSold =
        _nullableDouble(row['totalSold']) ??
        _nullableDouble(payload['expectedTotalSold']) ??
        items.fold<double>(0, (sum, item) => sum + item.subtotalSold);
    final totalCost = items.fold<double>(
      0,
      (sum, item) => sum + item.subtotalCost,
    );
    final paymentMethod = (payload['paymentMethod'] ?? 'cash').toString();
    final cashAmount =
        _nullableDouble(payload['paymentCashAmount']) ??
        (paymentMethod == 'cash' ? totalSold : 0);
    final transferAmount =
        _nullableDouble(payload['paymentTransferAmount']) ?? 0;
    final creditAmount = _nullableDouble(payload['creditAmount']) ?? 0;
    final paidAmount = cashAmount + transferAmount;
    final creditBalance = paymentMethod == 'credit'
        ? (totalSold - paidAmount).clamp(0, double.infinity).toDouble()
        : 0.0;

    return SaleModel(
      id: saleId,
      userId: (row['userId'] ?? '').toString(),
      userName: (currentUserName ?? '').trim().isEmpty
          ? null
          : currentUserName!.trim(),
      customerId: payload['customerId']?.toString(),
      customerName: payload['customerName']?.toString(),
      customerPhone: payload['customerPhone']?.toString(),
      cashSessionId: payload['originCashSessionId']?.toString(),
      saleDate:
          DateTime.tryParse((row['saleOccurredAt'] ?? '').toString()) ??
          DateTime.tryParse((payload['saleOccurredAt'] ?? '').toString()),
      note: payload['note']?.toString(),
      totalSold: totalSold,
      totalCost: totalCost,
      totalProfit: totalSold - totalCost,
      commissionAmount: 0,
      paymentMethod: paymentMethod,
      paymentCashAmount: cashAmount,
      paymentTransferAmount: transferAmount,
      cashReceived: _nullableDouble(payload['cashReceived']),
      changeAmount: _nullableDouble(payload['changeAmount']),
      creditAmount: creditAmount,
      creditPaidAmount: paidAmount,
      creditBalance: creditBalance,
      creditStatus: paymentMethod == 'credit'
          ? (creditBalance > 0 ? 'open' : 'paid')
          : 'none',
      isDeleted: false,
      deletedAt: null,
      status: (row['status'] ?? 'pending').toString(),
      returnStatus: 'ACTIVE',
      fiscalTaxEnabled: payload['fiscalTaxEnabled'] == true,
      fiscalPriceMode: (payload['fiscalPriceMode'] ?? 'NO_TAX').toString(),
      taxableBase: _nullableDouble(payload['taxableBase']) ?? 0,
      taxAmount: _nullableDouble(payload['taxAmount']) ?? 0,
      exemptAmount: _nullableDouble(payload['exemptAmount']) ?? 0,
      discountAmount: _nullableDouble(payload['globalDiscountAmount']) ?? 0,
      fiscalVoucherType: payload['fiscalVoucherType']?.toString(),
      fiscalCustomerTaxId: payload['fiscalCustomerTaxId']?.toString(),
      fiscalCustomerName: payload['fiscalCustomerName']?.toString(),
      items: items,
    );
  }

  bool _isSaleDateInRange(
    DateTime? saleDate, {
    required DateTime from,
    required DateTime to,
  }) {
    if (saleDate == null) return true;
    final saleDay = _dateOnly(saleDate.toLocal());
    return saleDay.compareTo(_dateOnly(from)) >= 0 &&
        saleDay.compareTo(_dateOnly(to)) <= 0;
  }

  List<SaleModel> _mergeSales(List<SaleModel> primary, List<SaleModel> local) {
    final seen = <String>{};
    final merged = <SaleModel>[];
    for (final sale in [...local, ...primary]) {
      final key = sale.id.trim();
      if (key.isEmpty || !seen.add(key)) continue;
      merged.add(sale);
    }
    merged.sort((a, b) {
      final bDate = b.saleDate ?? DateTime.fromMillisecondsSinceEpoch(0);
      final aDate = a.saleDate ?? DateTime.fromMillisecondsSinceEpoch(0);
      return bDate.compareTo(aDate);
    });
    return merged;
  }

  SalesPageResult _pageLocalSales(
    List<SaleModel> rows, {
    required int page,
    required int limit,
  }) {
    final start = (page - 1) * limit;
    if (start >= rows.length) {
      return SalesPageResult(
        items: const [],
        page: page,
        limit: limit,
        hasMore: false,
        nextPage: null,
      );
    }
    final end = (start + limit).clamp(0, rows.length);
    return SalesPageResult(
      items: rows.sublist(start, end),
      page: page,
      limit: limit,
      hasMore: end < rows.length,
      nextPage: end < rows.length ? page + 1 : null,
    );
  }

  int? _readInt(Object? value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    return int.tryParse('$value');
  }

  /// Detecta SOLO el rechazo específico de la validación NestJS por
  /// whitelist/forbidNonWhitelisted de la propiedad `limit` (version skew:
  /// backend anterior sin el parámetro). NO cubre 401/403/500/timeouts/DB.
  bool _isLimitPropertyRejected(DioException error) {
    if (error.response?.statusCode != 400) return false;
    final data = error.response?.data;
    final messages = <String>[];
    if (data is Map) {
      final msg = data['message'];
      if (msg is String) messages.add(msg);
      if (msg is List) messages.addAll(msg.whereType<String>());
    } else if (data is String) {
      messages.add(data);
    }
    final joined = messages.join(' ').toLowerCase();
    return joined.contains('limit should not exist') ||
        joined.contains('property limit') ||
        joined.contains('unknown property limit') ||
        joined.contains('unknown argument limit') ||
        joined.contains('unknown field limit');
  }

  void _logRecentSalesError(
    String label,
    DioException error,
    StackTrace stackTrace,
  ) {
    var bodyPreview = 'n/a';
    try {
      final raw = error.response?.data;
      if (raw != null) {
        bodyPreview = raw is String ? raw : jsonEncode(raw);
        if (bodyPreview.length > 600) {
          bodyPreview = '${bodyPreview.substring(0, 600)}...';
        }
      }
    } catch (_) {
      bodyPreview = 'n/a';
    }
    TraceLog.log(
      'RECENT_SALES',
      'ERROR $label status=${error.response?.statusCode} '
          'type=${error.type} message=${error.message ?? ''} body=$bodyPreview',
      error: error,
      stackTrace: stackTrace,
    );
  }

  String _cacheKeyPart(String? value) {
    final normalized = (value ?? '').trim();
    return normalized.isEmpty ? 'all' : normalized;
  }

  void _assertEmergencyOfflinePayment({
    required String? paymentMethod,
    required double? paymentCashAmount,
    required double? paymentTransferAmount,
    required double? creditAmount,
    required double? expectedTotalSold,
    required List<SaleDraftItem> items,
    required int? statusCode,
  }) {
    final normalizedMethod = (paymentMethod ?? 'cash').trim().toLowerCase();
    final totalSold = expectedTotalSold ?? _sumItems(items);
    final cashAmount =
        paymentCashAmount ?? (normalizedMethod == 'cash' ? totalSold : 0);
    final transferAmount =
        paymentTransferAmount ??
        (normalizedMethod == 'transfer' ? totalSold : 0);
    final deferredAmount = creditAmount ?? 0;
    const tolerance = 0.01;

    final isCash = normalizedMethod == 'cash';
    final isTransfer = normalizedMethod == 'transfer';
    final isMixed = normalizedMethod == 'mixed' || normalizedMethod == 'mixto';
    final allowedMethod = isCash || isTransfer || isMixed;
    final paidTotal = cashAmount + transferAmount;
    final totalsMatch = (paidTotal - totalSold).abs() <= tolerance;
    final validBreakdown =
        (isCash && cashAmount > 0 && transferAmount.abs() <= tolerance) ||
        (isTransfer && transferAmount > 0 && cashAmount.abs() <= tolerance) ||
        (isMixed && cashAmount > 0 && transferAmount > 0);

    if (!allowedMethod ||
        deferredAmount.abs() > tolerance ||
        !totalsMatch ||
        !validBreakdown) {
      throw ApiException(
        'Offline acepta efectivo, transferencia o mixto con el total completo.',
        statusCode,
      );
    }
  }

  double _sumItems(List<SaleDraftItem> items) {
    return items.fold<double>(0, (sum, item) => sum + item.subtotalSold);
  }
}

double? _nullableDouble(dynamic value) {
  if (value == null) return null;
  if (value is num) return value.toDouble();
  return double.tryParse(value.toString());
}

class _SaleSyncIdentity {
  const _SaleSyncIdentity({
    this.deviceFingerprint,
    this.terminalId,
    this.warehouseId,
  });

  final String? deviceFingerprint;
  final String? terminalId;
  final String? warehouseId;
}
