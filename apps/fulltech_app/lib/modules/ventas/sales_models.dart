import '../../core/models/product_model.dart';
import '../../core/tax/product_tax_preview_calculator.dart';
import '../../core/time/business_time.dart';

class SalesSummaryModel {
  final int totalSales;
  final double totalSold;
  final double totalCost;
  final double totalProfit;
  final double totalCommission;

  const SalesSummaryModel({
    required this.totalSales,
    required this.totalSold,
    required this.totalCost,
    required this.totalProfit,
    required this.totalCommission,
  });

  factory SalesSummaryModel.empty() => const SalesSummaryModel(
    totalSales: 0,
    totalSold: 0,
    totalCost: 0,
    totalProfit: 0,
    totalCommission: 0,
  );

  factory SalesSummaryModel.fromJson(Map<String, dynamic> json) {
    return SalesSummaryModel(
      totalSales: (json['totalSales'] as num?)?.toInt() ?? 0,
      totalSold: _toDouble(json['totalSold']),
      totalCost: _toDouble(json['totalCost']),
      totalProfit: _toDouble(json['totalProfit']),
      totalCommission: _toDouble(json['totalCommission']),
    );
  }
}

/// Nota de crédito electrónica (E34) que respalda una devolución.
///
/// Solo existe cuando la venta original tenía un comprobante E31/E32 aceptado
/// por la DGII; en cualquier otro caso la devolución no trae nota.
class EcfReturnCreditNote {
  const EcfReturnCreditNote({
    required this.documentId,
    required this.encf,
    required this.status,
  });

  final String documentId;
  final String encf;
  final String status;

  bool get hasEncf => encf.isNotEmpty;

  /// Devuelve `null` si la respuesta no trae nota: nunca se inventa una.
  static EcfReturnCreditNote? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final json = raw.cast<String, dynamic>();
    final documentId = (json['documentId'] as String?)?.trim() ?? '';
    final encf = (json['encf'] as String?)?.trim() ?? '';
    if (documentId.isEmpty && encf.isEmpty) return null;
    return EcfReturnCreditNote(
      documentId: documentId,
      encf: encf,
      status: (json['status'] as String?)?.trim() ?? '',
    );
  }
}

/// Resultado de una devolución: la venta de reembolso y su nota de crédito
/// electrónica cuando corresponde.
class SaleReturnResult {
  const SaleReturnResult({required this.sale, this.creditNote, this.pendingSync = false, this.fiscalPending = false, this.fiscalPendingMessage});

  final SaleModel sale;
  final EcfReturnCreditNote? creditNote;
  final bool pendingSync;
  final bool fiscalPending;
  final String? fiscalPendingMessage;

  bool get hasCreditNote => creditNote?.hasEncf == true;
}

class AdminSalesUserSummary {
  final String userId;
  final String userName;
  final String userEmail;
  final int totalSales;
  final double totalSold;
  final double totalProfit;
  final double totalCommission;
  const AdminSalesUserSummary({
    required this.userId,
    required this.userName,
    required this.userEmail,
    required this.totalSales,
    required this.totalSold,
    required this.totalProfit,
    required this.totalCommission,
  });

  String get displayName {
    final normalizedName = userName.trim();
    if (normalizedName.isNotEmpty) return normalizedName;
    final normalizedEmail = userEmail.trim();
    if (normalizedEmail.isNotEmpty) return normalizedEmail;
    return userId;
  }

  factory AdminSalesUserSummary.fromJson(Map<String, dynamic> json) {
    return AdminSalesUserSummary(
      userId: (json['userId'] ?? '').toString(),
      userName: (json['userName'] ?? '').toString(),
      userEmail: (json['userEmail'] ?? '').toString(),
      totalSales: (json['totalSales'] as num?)?.toInt() ?? 0,
      totalSold: _toDouble(json['totalSold']),
      totalProfit: _toDouble(json['totalProfit']),
      totalCommission: _toDouble(json['totalCommission']),
    );
  }
}

class AdminSalesUsersSummary {
  final List<AdminSalesUserSummary> items;
  final SalesSummaryModel totals;
  final double commissionRate;

  const AdminSalesUsersSummary({
    required this.items,
    required this.totals,
    required this.commissionRate,
  });

  factory AdminSalesUsersSummary.empty() => AdminSalesUsersSummary(
    items: const <AdminSalesUserSummary>[],
    totals: SalesSummaryModel.empty(),
    commissionRate: 0,
  );

  factory AdminSalesUsersSummary.fromJson(Map<String, dynamic> json) {
    final rawItems = (json['items'] as List?) ?? const [];
    return AdminSalesUsersSummary(
      items: rawItems
          .whereType<Map>()
          .map(
            (item) =>
                AdminSalesUserSummary.fromJson(item.cast<String, dynamic>()),
          )
          .toList(growable: false),
      totals: SalesSummaryModel.fromJson(
        ((json['totals'] as Map?) ?? const <String, dynamic>{})
            .cast<String, dynamic>(),
      ),
      commissionRate: _toDouble(json['commissionRate']),
    );
  }
}

class SaleItemModel {
  final String id;
  final String? productId;
  final String? productSource;
  final String? sourceProductId;
  final String productNameSnapshot;
  final String? productImageSnapshot;
  final double qty;
  final double priceSoldUnit;
  final double costUnitSnapshot;
  final double subtotalSold;
  final double subtotalCost;
  final double profit;
  final String? category;
  final String unitCodeSnapshot;
  final String unitNameSnapshot;
  final String unitSymbolSnapshot;
  final int unitPrecisionSnapshot;
  final bool inventoryTrackedSnapshot;
  final double grossAmount;
  final double lineDiscountAmount;
  final double taxableBase;
  final double taxRate;
  final double taxAmount;
  final double exemptAmount;
  final bool taxIncluded;
  final bool taxExempt;

  const SaleItemModel({
    required this.id,
    required this.productId,
    this.productSource,
    this.sourceProductId,
    required this.productNameSnapshot,
    required this.productImageSnapshot,
    required this.qty,
    required this.priceSoldUnit,
    required this.costUnitSnapshot,
    required this.subtotalSold,
    required this.subtotalCost,
    required this.profit,
    required this.category,
    this.unitCodeSnapshot = 'UNIT',
    this.unitNameSnapshot = 'Unidad',
    this.unitSymbolSnapshot = 'u',
    this.unitPrecisionSnapshot = 0,
    this.inventoryTrackedSnapshot = true,
    this.grossAmount = 0,
    this.lineDiscountAmount = 0,
    this.taxableBase = 0,
    this.taxRate = 0,
    this.taxAmount = 0,
    this.exemptAmount = 0,
    this.taxIncluded = false,
    this.taxExempt = true,
  });

  factory SaleItemModel.fromJson(Map<String, dynamic> json) {
    final product = json['product'];
    String? category;
    if (product is Map) {
      category =
          product['categoria']?.toString() ??
          product['categoriaNombre']?.toString() ??
          product['category']?.toString();
    }
    category ??=
        json['categoria']?.toString() ??
        json['categoriaNombre']?.toString() ??
        json['category']?.toString();
    return SaleItemModel(
      id: (json['id'] ?? '').toString(),
      productId: json['productId']?.toString(),
      productSource: (json['productSource'] ?? json['product_source'])
          ?.toString(),
      sourceProductId: (json['sourceProductId'] ?? json['source_product_id'])
          ?.toString(),
      productNameSnapshot: (json['productNameSnapshot'] ?? '').toString(),
      productImageSnapshot: json['productImageSnapshot']?.toString(),
      qty: _toDouble(json['qty']),
      priceSoldUnit: _toDouble(json['priceSoldUnit']),
      costUnitSnapshot: _toDouble(json['costUnitSnapshot']),
      subtotalSold: _toDouble(json['subtotalSold']),
      subtotalCost: _toDouble(json['subtotalCost']),
      profit: _toDouble(json['profit']),
      category: category?.trim().isEmpty ?? true ? null : category!.trim(),
      unitCodeSnapshot:
          (json['unitCodeSnapshot'] ?? json['unit_code_snapshot'] ?? 'UNIT')
              .toString(),
      unitNameSnapshot:
          (json['unitNameSnapshot'] ?? json['unit_name_snapshot'] ?? 'Unidad')
              .toString(),
      unitSymbolSnapshot:
          (json['unitSymbolSnapshot'] ?? json['unit_symbol_snapshot'] ?? 'u')
              .toString(),
      unitPrecisionSnapshot: _toInt(
        json['unitPrecisionSnapshot'] ?? json['unit_precision_snapshot'],
      ),
      inventoryTrackedSnapshot: _saleItemInventorySnapshot(json),
      grossAmount: _toDouble(json['grossAmount']),
      lineDiscountAmount: _toDouble(json['lineDiscountAmount']),
      taxableBase: _toDouble(json['taxableBase']),
      taxRate: _toDouble(json['taxRate']),
      taxAmount: _toDouble(json['taxAmount']),
      exemptAmount: _toDouble(json['exemptAmount']),
      taxIncluded: json['taxIncluded'] == true,
      taxExempt: json['taxExempt'] != false,
    );
  }

  String get categoryLabel => category ?? 'Sin categoria';

  UnitOfMeasureModel get unitSnapshot => UnitOfMeasureModel(
    id: unitCodeSnapshot,
    code: unitCodeSnapshot,
    name: unitNameSnapshot,
    symbol: unitSymbolSnapshot,
    category: unitCodeSnapshot == 'UNIT' ? 'COUNT' : 'MEASURE',
    allowDecimals: unitPrecisionSnapshot > 0,
    precision: unitPrecisionSnapshot,
  );
}

bool _saleItemInventorySnapshot(Map<String, dynamic> json) {
  final explicit = json.containsKey('inventoryTrackedSnapshot')
      ? json['inventoryTrackedSnapshot']
      : json['inventory_tracked_snapshot'];
  if (explicit != null) return _toBool(explicit);
  final productId = json['productId'] ?? json['product_id'];
  final source = (json['productSource'] ?? json['product_source'])
      ?.toString()
      .trim()
      .toUpperCase();
  return productId != null &&
      productId.toString().trim().isNotEmpty &&
      (source == null || source.isEmpty || source == 'LOCAL');
}

class SaleModel {
  final String id;
  final String userId;
  final String? userName;
  final String? customerId;
  final String? customerName;
  final String? customerPhone;
  final String? cashSessionId;
  final DateTime? saleDate;
  final String? note;
  final double totalSold;
  final double totalCost;
  final double totalProfit;
  final double commissionAmount;
  final String paymentMethod;
  final double paymentCashAmount;
  final double paymentTransferAmount;

  /// Efectivo real entregado por el cliente (tender). NULL = tender histórico
  /// no almacenado (ventas legadas); 0 = no hubo efectivo.
  final double? cashReceived;

  /// Devuelta entregada al cliente. NULL cuando el tender es desconocido.
  final double? changeAmount;
  final double creditAmount;
  final double creditPaidAmount;
  final double creditBalance;
  final String creditStatus;
  final String kind;
  final String status;
  final bool isDeleted;
  final DateTime? deletedAt;
  final String returnStatus;
  final double returnedAmount;
  final double returnableAmount;
  final bool contributesToInvoiceCount;
  final bool canReturn;
  final bool fiscalTaxEnabled;
  final String fiscalPriceMode;
  final double taxableBase;
  final double taxAmount;
  final double exemptAmount;
  final double discountAmount;
  final String? fiscalVoucherType;
  final bool hasElectronicFiscalDocument;
  final String? ncf;
  final DateTime? ncfExpirationDate;
  final String? issuerNameSnapshot;
  final String? issuerTaxIdSnapshot;
  final String? issuerAddressSnapshot;
  final String? issuerPhoneSnapshot;
  final String? issuerEmailSnapshot;
  final String? fiscalCustomerTaxId;
  final String? fiscalCustomerName;
  final String? customerAddressSnapshot;
  final String? customerPhoneSnapshot;
  final List<SaleItemModel> items;

  const SaleModel({
    required this.id,
    required this.userId,
    required this.userName,
    required this.customerId,
    required this.customerName,
    required this.customerPhone,
    this.cashSessionId,
    required this.saleDate,
    required this.note,
    required this.totalSold,
    required this.totalCost,
    required this.totalProfit,
    required this.commissionAmount,
    required this.paymentMethod,
    required this.paymentCashAmount,
    required this.paymentTransferAmount,
    this.cashReceived,
    this.changeAmount,
    required this.creditAmount,
    required this.creditPaidAmount,
    required this.creditBalance,
    required this.creditStatus,
    required this.isDeleted,
    required this.deletedAt,
    this.kind = 'invoice',
    this.status = '',
    this.returnStatus = 'ACTIVE',
    this.returnedAmount = 0,
    this.returnableAmount = 0,
    this.contributesToInvoiceCount = true,
    this.canReturn = true,
    this.fiscalTaxEnabled = false,
    this.fiscalPriceMode = 'NO_TAX',
    this.taxableBase = 0,
    this.taxAmount = 0,
    this.exemptAmount = 0,
    this.discountAmount = 0,
    this.fiscalVoucherType,
    this.hasElectronicFiscalDocument = false,
    this.ncf,
    this.ncfExpirationDate,
    this.issuerNameSnapshot,
    this.issuerTaxIdSnapshot,
    this.issuerAddressSnapshot,
    this.issuerPhoneSnapshot,
    this.issuerEmailSnapshot,
    this.fiscalCustomerTaxId,
    this.fiscalCustomerName,
    this.customerAddressSnapshot,
    this.customerPhoneSnapshot,
    required this.items,
  });

  factory SaleModel.fromJson(Map<String, dynamic> json) {
    final rawItems = (json['items'] as List?) ?? const [];
    final customer = json['customer'];
    String? customerName;
    String? customerId;
    String? customerPhone;
    if (customer is Map) {
      customerName = customer['nombre']?.toString();
      customerId = customer['id']?.toString();
      customerPhone =
          customer['telefono']?.toString() ??
          customer['phone']?.toString() ??
          customer['celular']?.toString();
    }
    final user = json['user'];
    String? userName;
    if (user is Map) {
      userName =
          user['nombreCompleto']?.toString() ??
          user['fullName']?.toString() ??
          user['name']?.toString() ??
          user['email']?.toString();
    }
    userName ??=
        json['userName']?.toString() ??
        json['cashierName']?.toString() ??
        json['cashierNameSnapshot']?.toString() ??
        json['sellerName']?.toString() ??
        json['createdByUserName']?.toString() ??
        json['createdByName']?.toString();

    return SaleModel(
      id: (json['id'] ?? '').toString(),
      userId: (json['userId'] ?? '').toString(),
      userName: userName,
      customerId: json['customerId']?.toString() ?? customerId,
      customerName: customerName,
      customerPhone:
          json['customerPhone']?.toString() ??
          json['customerTelefono']?.toString() ??
          json['telefono']?.toString() ??
          customerPhone,
      cashSessionId: json['cashSessionId']?.toString(),
      saleDate: parseServerInstant(json['saleDate']),
      note: json['note']?.toString(),
      totalSold: _toDouble(json['totalSold']),
      totalCost: _toDouble(json['totalCost']),
      totalProfit: _toDouble(json['totalProfit']),
      commissionAmount: _toDouble(json['commissionAmount']),
      paymentMethod: (json['paymentMethod'] ?? '').toString(),
      paymentCashAmount: _toDouble(json['paymentCashAmount']),
      paymentTransferAmount: _toDouble(json['paymentTransferAmount']),
      cashReceived: json['cashReceived'] != null
          ? _toDouble(json['cashReceived'])
          : null,
      changeAmount: json['changeAmount'] != null
          ? _toDouble(json['changeAmount'])
          : null,
      creditAmount: _toDouble(json['creditAmount']),
      creditPaidAmount: _toDouble(json['creditPaidAmount']),
      creditBalance: _toDouble(json['creditBalance']),
      creditStatus: (json['creditStatus'] ?? '').toString(),
      kind: (json['kind'] ?? 'invoice').toString(),
      status: (json['status'] ?? '').toString(),
      isDeleted: json['isDeleted'] == true,
      deletedAt: parseServerInstant(json['deletedAt']),
      returnStatus: (json['returnStatus'] ?? '').toString().trim().isEmpty
          ? (json['isDeleted'] == true ? 'CANCELLED' : 'ACTIVE')
          : json['returnStatus'].toString(),
      returnedAmount: _toDouble(json['returnedAmount']),
      returnableAmount: _toDouble(json['returnableAmount']),
      contributesToInvoiceCount: json.containsKey('contributesToInvoiceCount')
          ? _toBool(json['contributesToInvoiceCount'])
          : _legacyContributesToInvoiceCount(json),
      canReturn: json.containsKey('canReturn')
          ? _toBool(json['canReturn'])
          : (json['kind'] ?? 'invoice').toString() == 'invoice' &&
                json['isDeleted'] != true,
      fiscalTaxEnabled: json['fiscalTaxEnabled'] == true,
      fiscalPriceMode: (json['fiscalPriceMode'] ?? 'NO_TAX').toString(),
      taxableBase: _toDouble(json['taxableBase']),
      taxAmount: _toDouble(json['taxAmount']),
      exemptAmount: _toDouble(json['exemptAmount']),
      discountAmount: _toDouble(json['discountAmount']),
      fiscalVoucherType: json['fiscalVoucherType']?.toString(),
      hasElectronicFiscalDocument: json['hasElectronicFiscalDocument'] == true,
      ncf: json['ncf']?.toString(),
      ncfExpirationDate: json['ncfExpirationDate'] != null
          ? DateTime.tryParse(json['ncfExpirationDate'].toString())
          : json['ncf_expiration_date'] != null
          ? DateTime.tryParse(json['ncf_expiration_date'].toString())
          : null,
      issuerNameSnapshot: json['issuerNameSnapshot']?.toString(),
      issuerTaxIdSnapshot: json['issuerTaxIdSnapshot']?.toString(),
      issuerAddressSnapshot: json['issuerAddressSnapshot']?.toString(),
      issuerPhoneSnapshot: json['issuerPhoneSnapshot']?.toString(),
      issuerEmailSnapshot: json['issuerEmailSnapshot']?.toString(),
      fiscalCustomerTaxId: json['fiscalCustomerTaxId']?.toString(),
      fiscalCustomerName: json['fiscalCustomerName']?.toString(),
      customerAddressSnapshot: json['customerAddressSnapshot']?.toString(),
      customerPhoneSnapshot: json['customerPhoneSnapshot']?.toString(),
      items: rawItems
          .whereType<Map>()
          .map((item) => SaleItemModel.fromJson(item.cast<String, dynamic>()))
          .toList(),
    );
  }

  bool get isRefundDocument => kind == 'refund';
  bool get isExplicitNormal => fiscalVoucherType?.trim().toUpperCase() == 'NORMAL';
  bool get requiresElectronicPrint => !isExplicitNormal && !isRefundDocument &&
      (hasElectronicFiscalDocument || const {'E31', 'E32'}.contains(fiscalVoucherType));
  bool get isCancelled => returnStatus == 'CANCELLED' || isDeleted;
  bool get isReturned => returnStatus == 'RETURNED';
  bool get isPartiallyReturned => returnStatus == 'PARTIALLY_RETURNED';
  bool get isCommerciallyActive =>
      returnStatus == 'ACTIVE' && !isRefundDocument;
  bool get canCancel =>
      kind == 'invoice' && !isCancelled && !isReturned && !isRefundDocument;

  /// Una venta solo afectó inventario si alguna de sus lineas se vendió con
  /// control de existencias. Las ventas fuera de inventario (productos con
  /// trackInventory=false o lineas sin producto) no mueven stock.
  bool get hasInventoryTrackedItems =>
      items.any((item) => item.inventoryTrackedSnapshot);
  double get netActiveAmount {
    if (isCancelled || isRefundDocument) return 0;
    final value = totalSold - returnedAmount;
    return value < 0 ? 0 : value;
  }
}

class SaleDraftItem {
  final bool manualUnitPriceOverride;
  final String? manualItemType;
  final ProductModel? product;
  final String? productId;
  final String? productSource;
  final String? sourceProductId;
  final String name;
  final String? imageUrl;
  final bool isExternal;
  final double qty;
  final double priceSoldUnit;
  final double? originalUnitPrice;
  final double costUnitSnapshot;
  final String unitCodeSnapshot;
  final String unitNameSnapshot;
  final String unitSymbolSnapshot;
  final int unitPrecisionSnapshot;
  final String? taxTreatment;
  final double? taxRate;
  final String? taxPriceMode;
  final bool? inventoryTrackedSnapshot;

  const SaleDraftItem({
    this.manualUnitPriceOverride = false,
    this.manualItemType,
    this.product,
    this.productId,
    this.productSource,
    this.sourceProductId,
    required this.name,
    required this.imageUrl,
    required this.isExternal,
    required this.qty,
    required this.priceSoldUnit,
    this.originalUnitPrice,
    required this.costUnitSnapshot,
    this.unitCodeSnapshot = 'UNIT',
    this.unitNameSnapshot = 'Unidad',
    this.unitSymbolSnapshot = 'u',
    this.unitPrecisionSnapshot = 0,
    this.taxTreatment,
    this.taxRate,
    this.taxPriceMode,
    this.inventoryTrackedSnapshot,
  });

  double get subtotalSold => ProductTaxPreviewCalculator.lineAmount(priceSoldUnit, qty);
  double get subtotalCost => ProductTaxPreviewCalculator.lineAmount(
    ProductTaxPreviewCalculator.roundUnitPrice(costUnitSnapshot), qty);
  double get profit => subtotalSold - subtotalCost;
  String get effectiveTaxTreatment =>
      product?.taxTreatment ?? taxTreatment ?? 'INHERIT';
  double? get effectiveTaxRate => product?.taxRate ?? taxRate;
  String? get effectiveTaxPriceMode => product?.taxPriceMode ?? taxPriceMode;
  UnitOfMeasureModel get unitSnapshot =>
      product?.unitOfMeasure ??
      UnitOfMeasureModel(
        id: unitCodeSnapshot,
        code: unitCodeSnapshot,
        name: unitNameSnapshot,
        symbol: unitSymbolSnapshot,
        category: unitCodeSnapshot == 'UNIT' ? 'COUNT' : 'MEASURE',
        allowDecimals: unitPrecisionSnapshot > 0,
        precision: unitPrecisionSnapshot,
      );

  SaleDraftItem copyWith({
    bool? manualUnitPriceOverride,
    String? manualItemType,
    ProductModel? product,
    String? productId,
    String? productSource,
    String? sourceProductId,
    String? name,
    String? imageUrl,
    bool? isExternal,
    double? qty,
    double? priceSoldUnit,
    double? originalUnitPrice,
    bool clearOriginalUnitPrice = false,
    double? costUnitSnapshot,
    String? unitCodeSnapshot,
    String? unitNameSnapshot,
    String? unitSymbolSnapshot,
    int? unitPrecisionSnapshot,
    String? taxTreatment,
    double? taxRate,
    String? taxPriceMode,
    bool? inventoryTrackedSnapshot,
  }) {
    return SaleDraftItem(
      manualUnitPriceOverride:
          manualUnitPriceOverride ?? this.manualUnitPriceOverride,
      manualItemType: manualItemType ?? this.manualItemType,
      product: product ?? this.product,
      productId: productId ?? this.productId,
      productSource: productSource ?? this.productSource,
      sourceProductId: sourceProductId ?? this.sourceProductId,
      name: name ?? this.name,
      imageUrl: imageUrl ?? this.imageUrl,
      isExternal: isExternal ?? this.isExternal,
      qty: qty ?? this.qty,
      priceSoldUnit: priceSoldUnit ?? this.priceSoldUnit,
      originalUnitPrice: clearOriginalUnitPrice
          ? null
          : (originalUnitPrice ?? this.originalUnitPrice),
      costUnitSnapshot: costUnitSnapshot ?? this.costUnitSnapshot,
      unitCodeSnapshot: unitCodeSnapshot ?? this.unitCodeSnapshot,
      unitNameSnapshot: unitNameSnapshot ?? this.unitNameSnapshot,
      unitSymbolSnapshot: unitSymbolSnapshot ?? this.unitSymbolSnapshot,
      unitPrecisionSnapshot:
          unitPrecisionSnapshot ?? this.unitPrecisionSnapshot,
      taxTreatment: taxTreatment ?? this.taxTreatment,
      taxRate: taxRate ?? this.taxRate,
      taxPriceMode: taxPriceMode ?? this.taxPriceMode,
      inventoryTrackedSnapshot:
          inventoryTrackedSnapshot ?? this.inventoryTrackedSnapshot,
    );
  }

  SaleDraftItem captureInventoryDecision({required bool inventoryEnabled}) {
    return copyWith(
      inventoryTrackedSnapshot: _draftItemInventoryTracked(
        product: product,
        productId: productId,
        productSource: productSource,
        inventoryEnabled: inventoryEnabled,
      ),
    );
  }

  Map<String, dynamic> toPayload() {
    return {
      if (manualUnitPriceOverride) 'manualUnitPriceOverride': true,
      if (productId == null && manualItemType != null)
        'manualItemType': manualItemType,
      if (productId != null) 'productId': productId,
      if (productSource != null) 'productSource': productSource,
      if (sourceProductId != null) 'sourceProductId': sourceProductId,
      if (productId == null) 'productName': name,
      'qty': qty,
      'priceSoldUnit': priceSoldUnit,
      if (originalUnitPrice != null && originalUnitPrice != priceSoldUnit)
        'originalUnitPriceSnapshot': originalUnitPrice,
      if (productId == null) 'costUnitSnapshot': costUnitSnapshot,
      'unitCodeSnapshot': unitSnapshot.code,
      'unitNameSnapshot': unitSnapshot.name,
      'unitSymbolSnapshot': unitSnapshot.symbol,
      'unitPrecisionSnapshot': unitSnapshot.precision,
      if (inventoryTrackedSnapshot != null)
        'inventoryTrackedSnapshot': inventoryTrackedSnapshot,
    };
  }

  factory SaleDraftItem.fromPayload(Map<String, dynamic> json) {
    final productId = json['productId']?.toString();
    final productSource = json['productSource']?.toString();
    final sourceProductId = json['sourceProductId']?.toString();
    return SaleDraftItem(
      manualUnitPriceOverride: json['manualUnitPriceOverride'] == true,
      productId: productId?.trim().isEmpty == true ? null : productId,
      productSource: productSource?.trim().isEmpty == true
          ? null
          : productSource,
      sourceProductId: sourceProductId?.trim().isEmpty == true
          ? null
          : sourceProductId,
      name: (json['productName'] ?? json['productNameSnapshot'] ?? 'Producto')
          .toString(),
      imageUrl: json['productImageSnapshot']?.toString(),
      isExternal: productId == null || productId.trim().isEmpty,
      qty: _toDouble(json['qty']),
      priceSoldUnit: _toDouble(json['priceSoldUnit']),
      originalUnitPrice: _nullableDouble(
        json['originalUnitPriceSnapshot'] ?? json['originalUnitPrice'],
      ),
      costUnitSnapshot: _toDouble(json['costUnitSnapshot']),
      unitCodeSnapshot:
          (json['unitCodeSnapshot'] ?? json['unit_code_snapshot'] ?? 'UNIT')
              .toString(),
      unitNameSnapshot:
          (json['unitNameSnapshot'] ?? json['unit_name_snapshot'] ?? 'Unidad')
              .toString(),
      unitSymbolSnapshot:
          (json['unitSymbolSnapshot'] ?? json['unit_symbol_snapshot'] ?? 'u')
              .toString(),
      unitPrecisionSnapshot: _toInt(
        json['unitPrecisionSnapshot'] ?? json['unit_precision_snapshot'],
      ),
      taxTreatment: json['taxTreatment']?.toString(),
      manualItemType: json['manualItemType'] as String?,
      taxRate: _nullableDouble(json['taxRate']),
      taxPriceMode: json['taxPriceMode']?.toString(),
      inventoryTrackedSnapshot: json.containsKey('inventoryTrackedSnapshot')
          ? _toBool(json['inventoryTrackedSnapshot'])
          : json.containsKey('inventory_tracked_snapshot')
          ? _toBool(json['inventory_tracked_snapshot'])
          : null,
    );
  }
}

bool _draftItemInventoryTracked({
  required ProductModel? product,
  required String? productId,
  required String? productSource,
  required bool inventoryEnabled,
}) {
  final cleanProductId = productId?.trim();
  if (cleanProductId == null || cleanProductId.isEmpty) return false;
  final source = (productSource ?? product?.productSource ?? 'LOCAL')
      .trim()
      .toUpperCase();
  if (source != 'LOCAL') return false;
  if (!inventoryEnabled) return false;
  if (product?.itemType == 'SERVICE') return false;
  if (product?.trackInventory == false) return false;
  return true;
}

class SalesDateRange {
  final DateTime from;
  final DateTime to;

  const SalesDateRange({required this.from, required this.to});
}

double _toDouble(dynamic value) {
  if (value is num) return value.toDouble();
  if (value == null) return 0;
  return double.tryParse(value.toString()) ?? 0;
}

int _toInt(dynamic value) {
  if (value is num) return value.toInt();
  if (value == null) return 0;
  return int.tryParse(value.toString()) ?? 0;
}

bool _toBool(dynamic value) {
  if (value is bool) return value;
  if (value is num) return value != 0;
  final text = value?.toString().trim().toLowerCase();
  return text == 'true' || text == '1' || text == 'yes' || text == 'si';
}

bool _legacyContributesToInvoiceCount(Map<String, dynamic> json) {
  final kind = (json['kind'] ?? 'invoice').toString();
  final status = (json['returnStatus'] ?? '').toString().trim().isEmpty
      ? (json['isDeleted'] == true ? 'CANCELLED' : 'ACTIVE')
      : json['returnStatus'].toString();
  return kind == 'invoice' &&
      json['isDeleted'] != true &&
      status != 'RETURNED' &&
      status != 'CANCELLED';
}

double? _nullableDouble(dynamic value) {
  if (value == null) return null;
  if (value is num) return value.toDouble();
  return double.tryParse(value.toString());
}
