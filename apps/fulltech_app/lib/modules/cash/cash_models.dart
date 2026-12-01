import '../../core/time/business_time.dart';

double _asDouble(dynamic value) {
  if (value is num) return value.toDouble();
  return double.tryParse((value ?? '').toString()) ?? 0;
}

DateTime? _asDate(dynamic value) {
  return parseServerInstant(value);
}

class ActiveCashSession {
  const ActiveCashSession({
    required this.userId,
    required this.shiftId,
    required this.openedAt,
    required this.status,
    required this.userName,
    required this.businessDate,
    this.cashId,
  });

  final String userId;
  final String? cashId;
  final String shiftId;
  final DateTime openedAt;
  final String status;
  final String userName;
  final String businessDate;

  bool get isOpen => status == 'OPEN';

  /// Espejo local de la ventana del backend para impedir cobros vencidos,
  /// incluso si el último estado confirmado sigue en caché.
  bool isWithinOperationWindow({DateTime? now}) {
    final elapsed = (now ?? DateTime.now()).difference(openedAt);
    return elapsed >= const Duration(minutes: -5) &&
        elapsed < const Duration(hours: 24);
  }

  factory ActiveCashSession.fromJson(Map<String, dynamic> json) {
    return ActiveCashSession(
      userId: (json['userId'] ?? '').toString(),
      cashId: json['cashId']?.toString(),
      shiftId: (json['shiftId'] ?? '').toString(),
      openedAt: _asDate(json['openedAt']) ??
          DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
      status: (json['status'] ?? '').toString(),
      userName: (json['userName'] ?? 'Usuario').toString(),
      businessDate: (json['businessDate'] ?? '').toString(),
    );
  }
}

class CashGateState {
  const CashGateState({
    required this.businessDate,
    required this.canOperate,
    this.activeSession,
    this.fromCache = false,
    this.pendingClose = false,
    this.requiresReview = false,
    this.reviewMessage,
    this.staleBusinessDate = false,
    this.requiresClosure = false,
  });

  final String businessDate;
  final bool canOperate;
  final ActiveCashSession? activeSession;

  /// `true` cuando este estado provino de la caché local (no verificado contra
  /// el backend, p. ej. fallo de red transitorio). La UI debe mostrarlo como
  /// "estado no sincronizado", NUNCA como un turno confirmado.
  final bool fromCache;
  final bool pendingClose;

  /// `true` cuando el backend RESPONDIÓ rechazando el estado (409
  /// `CASH_SESSION_REQUIRES_REVIEW`): existe un turno abierto legacy/ambiguo
  /// que exige revisión humana antes de operar. NO es un problema de conexión y
  /// no debe presentarse como "sin conexión".
  final bool requiresReview;

  /// Mensaje seguro enviado por el servidor para el caso [requiresReview].
  final String? reviewMessage;

  /// Campo legacy: indica turno vencido por la ventana de 24 horas.
  /// El turno sigue disponible para consultar y cerrar.
  final bool staleBusinessDate;

  /// `true` cuando el servidor exige cerrar ese turno antes de abrir otro.
  final bool requiresClosure;

  /// Sale checkout must honor the operating verdict, not just an open row.
  /// La ventana local impide que un snapshot autorice cobros tras las 24 horas.
  String? checkoutBlockReason({DateTime? now}) {
    if (requiresReview) {
      return reviewMessage ?? 'Revisa el turno de caja antes de cobrar.';
    }
    if (pendingClose) return 'Termina el cierre de caja antes de cobrar.';
    final active = activeSession;
    if (active == null || !active.isOpen || active.shiftId.trim().isEmpty) {
      return 'Abre un turno de caja antes de cobrar.';
    }
    if (staleBusinessDate || requiresClosure) {
      return 'Cierra el turno vencido y abre uno nuevo antes de cobrar.';
    }
    if (!canOperate) return 'El turno de caja no está habilitado para cobrar.';
    if (!active.isWithinOperationWindow(now: now)) {
      return 'Cierra el turno vencido y abre uno nuevo antes de cobrar.';
    }
    return null;
  }

  factory CashGateState.fromJson(Map<String, dynamic> json) {
    final active = json['activeSession'];
    return CashGateState(
      businessDate: (json['businessDate'] ?? '').toString(),
      canOperate: json['canOperate'] == true,
      activeSession: active is Map
          ? ActiveCashSession.fromJson(active.cast<String, dynamic>())
          : null,
      fromCache: json['fromCache'] == true,
      pendingClose: json['pendingClose'] == true,
      requiresReview: json['requiresReview'] == true,
      reviewMessage: json['reviewMessage'] is String ? json['reviewMessage'] as String : null,
      staleBusinessDate: json['staleBusinessDate'] == true,
      requiresClosure: json['requiresClosure'] == true,
    );
  }
}

class CashSummaryModel {
  const CashSummaryModel({
    required this.openingAmount,
    required this.totalSales,
    required this.totalExpenses,
    required this.totalWithdrawals,
    required this.cashInManual,
    required this.cashOutManual,
    required this.creditAbonos,
    required this.creditSalesTotal,
    required this.creditInitialCash,
    required this.creditInitialTransfer,
    required this.creditBalanceTotal,
    required this.creditPaymentCash,
    required this.creditPaymentTransfer,
    required this.salesCashTotal,
    required this.salesTransferTotal,
    required this.refundsCash,
    required this.expectedCash,
    required this.totalTickets,
    required this.totalRefunds,
    required this.categorySummary,
  });

  final double openingAmount;
  final double totalSales;
  final double totalExpenses;
  final double totalWithdrawals;
  final double cashInManual;
  final double cashOutManual;
  final double creditAbonos;
  final double creditSalesTotal;
  final double creditInitialCash;
  final double creditInitialTransfer;
  final double creditBalanceTotal;
  final double creditPaymentCash;
  final double creditPaymentTransfer;
  final double salesCashTotal;
  final double salesTransferTotal;
  final double refundsCash;
  final double expectedCash;
  final int totalTickets;
  final int totalRefunds;
  final List<CashCategorySummaryModel> categorySummary;

  double difference(double closingAmount) => closingAmount - expectedCash;

  factory CashSummaryModel.fromJson(Map<String, dynamic> json) {
    return CashSummaryModel(
      openingAmount: _asDouble(json['openingAmount']),
      totalSales: _asDouble(json['totalSales']),
      totalExpenses: _asDouble(json['totalExpenses']),
      totalWithdrawals: _asDouble(json['totalWithdrawals']),
      cashInManual: _asDouble(json['cashInManual']),
      cashOutManual: _asDouble(json['cashOutManual']),
      creditAbonos: _asDouble(json['creditAbonos']),
      creditSalesTotal: _asDouble(json['creditSalesTotal']),
      creditInitialCash: _asDouble(json['creditInitialCash']),
      creditInitialTransfer: _asDouble(json['creditInitialTransfer']),
      creditBalanceTotal: _asDouble(json['creditBalanceTotal']),
      creditPaymentCash: _asDouble(json['creditPaymentCash']),
      creditPaymentTransfer: _asDouble(json['creditPaymentTransfer']),
      salesCashTotal: _asDouble(json['salesCashTotal']),
      salesTransferTotal: _asDouble(json['salesTransferTotal']),
      refundsCash: _asDouble(json['refundsCash']),
      expectedCash: _asDouble(json['expectedCash']),
      totalTickets: (json['totalTickets'] as num?)?.toInt() ?? 0,
      totalRefunds: (json['totalRefunds'] as num?)?.toInt() ?? 0,
      categorySummary: ((json['categorySummary'] as List?) ?? const [])
          .whereType<Map>()
          .map(
            (item) =>
                CashCategorySummaryModel.fromJson(item.cast<String, dynamic>()),
          )
          .toList(growable: false),
    );
  }
}

class CashCategorySummaryModel {
  const CashCategorySummaryModel({
    required this.category,
    required this.totalSold,
    required this.totalProfit,
    required this.items,
  });

  final String category;
  final double totalSold;
  final double totalProfit;
  final int items;

  factory CashCategorySummaryModel.fromJson(Map<String, dynamic> json) {
    return CashCategorySummaryModel(
      category: (json['category'] ?? 'Sin categoria').toString(),
      totalSold: _asDouble(json['totalSold']),
      totalProfit: _asDouble(json['totalProfit']),
      items: (json['items'] as num?)?.toInt() ?? 0,
    );
  }
}

class CashMovementModel {
  const CashMovementModel({
    required this.id,
    required this.sessionId,
    required this.type,
    required this.amount,
    required this.reason,
    required this.movementType,
    required this.affectsProfit,
    required this.createdAt,
    this.userName,
    this.businessDate,
    this.sessionStatus,
  });

  final String id;
  final String sessionId;
  final String type;
  final double amount;
  final String reason;
  final String movementType;
  final bool affectsProfit;
  final DateTime createdAt;
  final String? userName;
  final String? businessDate;
  final String? sessionStatus;

  bool get isIn => type == 'IN';

  factory CashMovementModel.fromJson(Map<String, dynamic> json) {
    return CashMovementModel(
      id: (json['id'] ?? '').toString(),
      sessionId: (json['sessionId'] ?? '').toString(),
      type: (json['type'] ?? '').toString(),
      amount: _asDouble(json['amount']),
      reason: (json['reason'] ?? '').toString(),
      movementType: (json['movementType'] ?? 'expense').toString(),
      affectsProfit: json['affectsProfit'] != false,
      createdAt: _asDate(json['createdAt']) ?? DateTime.now(),
      userName: json['userName']?.toString(),
      businessDate: json['businessDate']?.toString(),
      sessionStatus: json['sessionStatus']?.toString(),
    );
  }
}

class CashPage<T> {
  const CashPage({
    required this.items,
    required this.page,
    required this.limit,
    required this.hasMore,
    this.nextPage,
    this.total,
  });

  final List<T> items;
  final int page;
  final int limit;
  final bool hasMore;
  final int? nextPage;
  final int? total;

  factory CashPage.fromJson(
    dynamic data,
    T Function(Map<String, dynamic> json) decode,
  ) {
    if (data is List) {
      return CashPage<T>(
        items: data
            .whereType<Map>()
            .map((row) => decode(row.cast<String, dynamic>()))
            .toList(growable: false),
        page: 1,
        limit: data.length,
        hasMore: false,
      );
    }
    if (data is Map) {
      final items = ((data['items'] as List?) ?? const [])
          .whereType<Map>()
          .map((row) => decode(row.cast<String, dynamic>()))
          .toList(growable: false);
      return CashPage<T>(
        items: items,
        page: (data['page'] as num?)?.toInt() ?? 1,
        limit: (data['limit'] as num?)?.toInt() ?? items.length,
        total: (data['total'] as num?)?.toInt(),
        hasMore: data['hasMore'] == true,
        nextPage: (data['nextPage'] as num?)?.toInt(),
      );
    }
    return CashPage<T>(items: [], page: 1, limit: 0, hasMore: false);
  }
}

class CashSessionHistoryModel {
  const CashSessionHistoryModel({
    required this.id,
    required this.userName,
    required this.businessDate,
    required this.openedAt,
    this.closedAt,
    required this.initialAmount,
    required this.closingAmount,
    required this.expectedAmount,
    required this.difference,
    required this.status,
  });

  final String id;
  final String userName;
  final String businessDate;
  final DateTime openedAt;
  final DateTime? closedAt;
  final double initialAmount;
  final double closingAmount;
  final double expectedAmount;
  final double difference;
  final String status;

  factory CashSessionHistoryModel.fromJson(Map<String, dynamic> json) {
    return CashSessionHistoryModel(
      id: (json['id'] ?? '').toString(),
      userName: (json['userName'] ?? 'Usuario').toString(),
      businessDate: (json['businessDate'] ?? '').toString(),
      openedAt: _asDate(json['openedAt']) ?? DateTime.now(),
      closedAt: _asDate(json['closedAt']),
      initialAmount: _asDouble(json['initialAmount']),
      closingAmount: _asDouble(json['closingAmount']),
      expectedAmount: _asDouble(json['expectedAmount']),
      difference: _asDouble(json['difference']),
      status: (json['status'] ?? '').toString(),
    );
  }
}

class CashSessionDetailModel {
  const CashSessionDetailModel({
    required this.id,
    required this.userName,
    required this.businessDate,
    required this.openedAt,
    this.closedAt,
    required this.initialAmount,
    required this.closingAmount,
    required this.expectedAmount,
    required this.difference,
    required this.status,
    this.note,
    required this.summary,
    required this.movements,
  });

  final String id;
  final String userName;
  final String businessDate;
  final DateTime openedAt;
  final DateTime? closedAt;
  final double initialAmount;
  final double closingAmount;
  final double expectedAmount;
  final double difference;
  final String status;
  final String? note;
  final CashSummaryModel summary;
  final List<CashMovementModel> movements;

  factory CashSessionDetailModel.fromJson(Map<String, dynamic> json) {
    return CashSessionDetailModel(
      id: (json['id'] ?? '').toString(),
      userName: (json['userName'] ?? 'Usuario').toString(),
      businessDate: (json['businessDate'] ?? '').toString(),
      openedAt: _asDate(json['openedAt']) ?? DateTime.now(),
      closedAt: _asDate(json['closedAt']),
      initialAmount: _asDouble(json['initialAmount']),
      closingAmount: _asDouble(json['closingAmount']),
      expectedAmount: _asDouble(json['expectedAmount']),
      difference: _asDouble(json['difference']),
      status: (json['status'] ?? '').toString(),
      note: json['note']?.toString(),
      summary: json['summary'] is Map
          ? CashSummaryModel.fromJson(
              (json['summary'] as Map).cast<String, dynamic>(),
            )
          : _emptySummary(),
      movements: ((json['movements'] as List?) ?? const [])
          .whereType<Map>()
          .map(
            (movement) =>
                CashMovementModel.fromJson(movement.cast<String, dynamic>()),
          )
          .toList(growable: false),
    );
  }
}

CashSummaryModel _emptySummary() {
  return CashSummaryModel(
    openingAmount: 0,
    totalSales: 0,
    totalExpenses: 0,
    totalWithdrawals: 0,
    cashInManual: 0,
    cashOutManual: 0,
    creditAbonos: 0,
    creditSalesTotal: 0,
    creditInitialCash: 0,
    creditInitialTransfer: 0,
    creditBalanceTotal: 0,
    creditPaymentCash: 0,
    creditPaymentTransfer: 0,
    salesCashTotal: 0,
    salesTransferTotal: 0,
    refundsCash: 0,
    expectedCash: 0,
    totalTickets: 0,
    totalRefunds: 0,
    categorySummary: const [],
  );
}
