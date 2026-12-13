import 'dart:convert';

import '../../core/models/product_model.dart';
import '../../core/tax/product_tax_preview_calculator.dart';

class CotizacionItem {
  final bool manualUnitPriceOverride;
  final String? manualItemType;
  final String productId;
  final String? productSource;
  final String? sourceProductId;
  final String nombre;
  final String? imageUrl;
  final double? originalUnitPrice;
  final double unitPrice;
  final double qty;
  final double? costUnit;
  final double? externalCostUnit;
  final double? subtotalCostSnapshot;
  final double? profitSnapshot;
  final String taxTreatment;
  final double taxRate;

  /// Null retains the legacy convention that zero means inherit.
  final bool? taxRateInherited;
  bool get inheritsTaxRate => taxRateInherited ?? taxRate == 0;
  double? get effectiveTaxRate => inheritsTaxRate ? null : taxRate;

  /// Empty means inherit company settings; NO_TAX is an explicit exemption.
  /// Saved fiscal snapshots retain their original values independently.
  final String taxPriceMode;
  final double grossAmount;
  final double lineDiscountAmount;
  final double taxableBase;
  final double taxAmount;
  final double exemptAmount;
  final double? lineTotalSnapshot;
  final bool taxIncluded;
  final bool taxExempt;
  final String unitCodeSnapshot;
  final String unitNameSnapshot;
  final String unitSymbolSnapshot;
  final int unitPrecisionSnapshot;

  const CotizacionItem({
    this.manualUnitPriceOverride = false,
    this.manualItemType,
    required this.productId,
    this.productSource,
    this.sourceProductId,
    required this.nombre,
    required this.imageUrl,
    this.originalUnitPrice,
    required this.unitPrice,
    required this.qty,
    this.costUnit,
    this.externalCostUnit,
    this.subtotalCostSnapshot,
    this.profitSnapshot,
    this.taxTreatment = 'INHERIT',
    this.taxRate = 0,
    this.taxRateInherited,
    this.taxPriceMode = '',
    this.grossAmount = 0,
    this.lineDiscountAmount = 0,
    this.taxableBase = 0,
    this.taxAmount = 0,
    this.exemptAmount = 0,
    this.lineTotalSnapshot,
    this.taxIncluded = false,
    this.taxExempt = false,
    this.unitCodeSnapshot = 'UNIT',
    this.unitNameSnapshot = 'Unidad',
    this.unitSymbolSnapshot = 'u',
    this.unitPrecisionSnapshot = 0,
  });

  bool get isExternal => !_isUuid(productId);

  double get effectiveOriginalUnitPrice => originalUnitPrice ?? unitPrice;

  bool get hasDiscount => unitPrice < effectiveOriginalUnitPrice;

  double get discountUnitAmount {
    final discount = effectiveOriginalUnitPrice - unitPrice;
    return discount > 0 ? discount : 0;
  }

  double get discountAmount => ProductTaxPreviewCalculator.roundUnitPrice(
    (ProductTaxPreviewCalculator.lineAmount(effectiveOriginalUnitPrice, qty) -
      ProductTaxPreviewCalculator.lineAmount(unitPrice, qty)).clamp(0.0, double.infinity).toDouble());

  double get total => lineTotalSnapshot ?? ProductTaxPreviewCalculator.lineAmount(unitPrice, qty);

  double? get tracedCostUnit => costUnit ?? externalCostUnit;

  double get subtotalCost =>
      subtotalCostSnapshot ?? ProductTaxPreviewCalculator.lineAmount(
        ProductTaxPreviewCalculator.roundUnitPrice(tracedCostUnit ?? 0), qty);

  CotizacionItem copyWith({
    bool? manualUnitPriceOverride,
    String? manualItemType,
    String? productId,
    String? productSource,
    String? sourceProductId,
    String? nombre,
    String? imageUrl,
    double? originalUnitPrice,
    double? unitPrice,
    double? qty,
    double? costUnit,
    double? externalCostUnit,
    double? subtotalCostSnapshot,
    double? profitSnapshot,
    String? taxTreatment,
    double? taxRate,
    bool? taxRateInherited,
    String? taxPriceMode,
    double? grossAmount,
    double? lineDiscountAmount,
    double? taxableBase,
    double? taxAmount,
    double? exemptAmount,
    double? lineTotalSnapshot,
    bool? taxIncluded,
    bool? taxExempt,
    String? unitCodeSnapshot,
    String? unitNameSnapshot,
    String? unitSymbolSnapshot,
    int? unitPrecisionSnapshot,
  }) {
    final priceOrQuantityChanged =
        (unitPrice != null && unitPrice != this.unitPrice) ||
        (qty != null && qty != this.qty);
    final costChanged =
        (costUnit != null && costUnit != this.costUnit) ||
        (externalCostUnit != null && externalCostUnit != this.externalCostUnit);
    return CotizacionItem(
      manualUnitPriceOverride:
          manualUnitPriceOverride ?? this.manualUnitPriceOverride,
      manualItemType: manualItemType ?? this.manualItemType,
      productId: productId ?? this.productId,
      productSource: productSource ?? this.productSource,
      sourceProductId: sourceProductId ?? this.sourceProductId,
      nombre: nombre ?? this.nombre,
      imageUrl: imageUrl ?? this.imageUrl,
      originalUnitPrice: originalUnitPrice ?? this.originalUnitPrice,
      unitPrice: unitPrice ?? this.unitPrice,
      qty: qty ?? this.qty,
      costUnit: costUnit ?? this.costUnit,
      externalCostUnit: externalCostUnit ?? this.externalCostUnit,
      subtotalCostSnapshot:
          subtotalCostSnapshot ??
          ((qty != null && qty != this.qty) || costChanged
              ? null
              : this.subtotalCostSnapshot),
      profitSnapshot:
          profitSnapshot ??
          (priceOrQuantityChanged || costChanged ? null : this.profitSnapshot),
      taxTreatment: taxTreatment ?? this.taxTreatment,
      taxRate: taxRate ?? this.taxRate,
      taxRateInherited: taxRateInherited ?? this.taxRateInherited,
      taxPriceMode: taxPriceMode ?? this.taxPriceMode,
      grossAmount:
          grossAmount ?? (priceOrQuantityChanged ? 0 : this.grossAmount),
      lineDiscountAmount:
          lineDiscountAmount ??
          (priceOrQuantityChanged ? 0 : this.lineDiscountAmount),
      taxableBase:
          taxableBase ?? (priceOrQuantityChanged ? 0 : this.taxableBase),
      taxAmount: taxAmount ?? (priceOrQuantityChanged ? 0 : this.taxAmount),
      exemptAmount:
          exemptAmount ?? (priceOrQuantityChanged ? 0 : this.exemptAmount),
      lineTotalSnapshot:
          lineTotalSnapshot ??
          (priceOrQuantityChanged ? null : this.lineTotalSnapshot),
      taxIncluded: taxIncluded ?? this.taxIncluded,
      taxExempt: taxExempt ?? this.taxExempt,
      unitCodeSnapshot: unitCodeSnapshot ?? this.unitCodeSnapshot,
      unitNameSnapshot: unitNameSnapshot ?? this.unitNameSnapshot,
      unitSymbolSnapshot: unitSymbolSnapshot ?? this.unitSymbolSnapshot,
      unitPrecisionSnapshot:
          unitPrecisionSnapshot ?? this.unitPrecisionSnapshot,
    );
  }

  Map<String, dynamic> toMap() => {
    if (manualUnitPriceOverride) 'manualUnitPriceOverride': true,
    if (manualItemType != null) 'manualItemType': manualItemType,
    'productId': productId,
    'productSource': productSource,
    'sourceProductId': sourceProductId,
    'nombre': nombre,
    'imageUrl': imageUrl,
    'originalUnitPrice': originalUnitPrice,
    'unitPrice': unitPrice,
    'qty': qty,
    'costUnit': costUnit,
    'externalCostUnit': externalCostUnit,
    'subtotalCostSnapshot': subtotalCostSnapshot,
    'profitSnapshot': profitSnapshot,
    'taxTreatment': taxTreatment,
    'taxRate': taxRate,
    if (taxRateInherited != null) 'taxRateInherited': taxRateInherited,
    'taxPriceMode': taxPriceMode,
    'grossAmount': grossAmount,
    'lineDiscountAmount': lineDiscountAmount,
    'taxableBase': taxableBase,
    'taxAmount': taxAmount,
    'exemptAmount': exemptAmount,
    'lineTotal': lineTotalSnapshot,
    'taxIncluded': taxIncluded,
    'taxExempt': taxExempt,
    'unitCodeSnapshot': unitCodeSnapshot,
    'unitNameSnapshot': unitNameSnapshot,
    'unitSymbolSnapshot': unitSymbolSnapshot,
    'unitPrecisionSnapshot': unitPrecisionSnapshot,
  };

  Map<String, dynamic> toCreateDto() => {
    if (manualUnitPriceOverride) 'manualUnitPriceOverride': true,
    if (_isUuid(productId)) 'productId': productId,
    if (productSource != null && productSource!.trim().isNotEmpty)
      'productSource': productSource,
    if (sourceProductId != null && sourceProductId!.trim().isNotEmpty)
      'sourceProductId': sourceProductId,
    'productName': nombre,
    if (imageUrl != null && imageUrl!.trim().isNotEmpty)
      'productImageSnapshot': imageUrl,
    if (originalUnitPrice != null)
      'originalUnitPriceSnapshot': originalUnitPrice,
    'qty': qty,
    'unitPrice': unitPrice,
    if ((costUnit ?? externalCostUnit) != null)
      'costUnitSnapshot': costUnit ?? externalCostUnit,
    if (taxTreatment.trim().isNotEmpty) 'taxTreatment': taxTreatment,
    if (!inheritsTaxRate) 'taxRate': taxRate,
    if (taxPriceMode.trim().isNotEmpty) 'taxPriceMode': taxPriceMode,
  };

  UnitOfMeasureModel get unitSnapshot => UnitOfMeasureModel(
    id: unitCodeSnapshot,
    code: unitCodeSnapshot,
    name: unitNameSnapshot,
    symbol: unitSymbolSnapshot,
    category: unitCodeSnapshot == 'UNIT' ? 'COUNT' : 'MEASURE',
    allowDecimals: unitPrecisionSnapshot > 0,
    precision: unitPrecisionSnapshot,
  );

  static bool _isUuid(String? value) {
    final v = (value ?? '').trim();
    if (v.isEmpty) return false;
    return RegExp(
      r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[1-5][0-9a-fA-F]{3}-[89abAB][0-9a-fA-F]{3}-[0-9a-fA-F]{12}$',
    ).hasMatch(v);
  }

  factory CotizacionItem.fromMap(Map<String, dynamic> map) {
    return CotizacionItem(
      manualUnitPriceOverride: map['manualUnitPriceOverride'] == true,
      manualItemType: map['manualItemType'] as String?,
      productId: (map['productId'] ?? '').toString(),
      productSource: map['productSource']?.toString(),
      sourceProductId: map['sourceProductId']?.toString(),
      nombre: (map['nombre'] ?? '').toString(),
      imageUrl: map['imageUrl']?.toString(),
      originalUnitPrice: (map['originalUnitPrice'] as num?)?.toDouble(),
      unitPrice: (map['unitPrice'] as num?)?.toDouble() ?? 0,
      qty: (map['qty'] as num?)?.toDouble() ?? 0,
      costUnit: (map['costUnit'] as num?)?.toDouble(),
      externalCostUnit: (map['externalCostUnit'] as num?)?.toDouble(),
      subtotalCostSnapshot: (map['subtotalCostSnapshot'] as num?)?.toDouble(),
      profitSnapshot: (map['profitSnapshot'] as num?)?.toDouble(),
      taxTreatment: (map['taxTreatment'] ?? 'INHERIT').toString(),
      taxRate: (map['taxRate'] as num?)?.toDouble() ?? 0,
      taxRateInherited: map['taxRateInherited'] is bool
          ? map['taxRateInherited'] as bool
          : null,
      taxPriceMode: (map['taxPriceMode'] ?? '').toString(),
      grossAmount: (map['grossAmount'] as num?)?.toDouble() ?? 0,
      lineDiscountAmount: (map['lineDiscountAmount'] as num?)?.toDouble() ?? 0,
      taxableBase: (map['taxableBase'] as num?)?.toDouble() ?? 0,
      taxAmount: (map['taxAmount'] as num?)?.toDouble() ?? 0,
      exemptAmount: (map['exemptAmount'] as num?)?.toDouble() ?? 0,
      lineTotalSnapshot: (map['lineTotal'] as num?)?.toDouble(),
      taxIncluded: map['taxIncluded'] == true,
      taxExempt: map['taxExempt'] == true,
      unitCodeSnapshot:
          (map['unitCodeSnapshot'] ?? map['unit_code_snapshot'] ?? 'UNIT')
              .toString(),
      unitNameSnapshot:
          (map['unitNameSnapshot'] ?? map['unit_name_snapshot'] ?? 'Unidad')
              .toString(),
      unitSymbolSnapshot:
          (map['unitSymbolSnapshot'] ?? map['unit_symbol_snapshot'] ?? 'u')
              .toString(),
      unitPrecisionSnapshot:
          (map['unitPrecisionSnapshot'] as num?)?.toInt() ?? 0,
    );
  }

  static double _asDouble(dynamic value, [double fallback = 0]) {
    if (value == null) return fallback;
    if (value is num) return value.toDouble();
    final parsed = double.tryParse(value.toString());
    return parsed ?? fallback;
  }

  factory CotizacionItem.fromApi(Map<String, dynamic> map) {
    final rawCostSnapshot = map['costUnitSnapshot'];
    final parsedCostSnapshot = rawCostSnapshot == null
        ? null
        : _asDouble(rawCostSnapshot);
    final rawOriginalUnitPrice =
        map['originalUnitPriceSnapshot'] ?? map['originalUnitPrice'];
    final isExternalItem = !_isUuid((map['productId'] ?? '').toString());
    return CotizacionItem(
      manualUnitPriceOverride:
          map['manualUnitPriceOverride'] == true ||
          (map['appliedPricingSnapshot'] is Map &&
              (map['appliedPricingSnapshot']
                      as Map)['manualUnitPriceOverride'] ==
                  true),
      productId: (map['productId'] ?? '').toString(),
      productSource: (map['productSource'] ?? map['product_source'])
          ?.toString(),
      sourceProductId: (map['sourceProductId'] ?? map['source_product_id'])
          ?.toString(),
      nombre:
          (map['productNameSnapshot'] ??
                  map['productName'] ??
                  map['nombre'] ??
                  '')
              .toString(),
      imageUrl:
          (map['productImageSnapshot'] ?? map['imageUrl'] ?? map['image_url'])
              ?.toString(),
      originalUnitPrice: rawOriginalUnitPrice == null
          ? null
          : _asDouble(rawOriginalUnitPrice),
      unitPrice: _asDouble(map['unitPrice']),
      qty: _asDouble(map['qty']),
      costUnit: parsedCostSnapshot,
      externalCostUnit: isExternalItem ? parsedCostSnapshot : null,
      subtotalCostSnapshot: map['subtotalCost'] == null
          ? null
          : _asDouble(map['subtotalCost']),
      profitSnapshot: map['profit'] == null ? null : _asDouble(map['profit']),
      taxTreatment: (map['taxTreatment'] ?? 'INHERIT').toString(),
      taxRate: _asDouble(map['taxRate']),
      taxRateInherited: map['taxRate'] == null,
      taxPriceMode: (map['taxPriceMode'] ?? '').toString(),
      grossAmount: _asDouble(map['grossAmount']),
      lineDiscountAmount: _asDouble(map['lineDiscountAmount']),
      taxableBase: _asDouble(map['taxableBase']),
      taxAmount: _asDouble(map['taxAmount']),
      exemptAmount: _asDouble(map['exemptAmount']),
      lineTotalSnapshot: map['lineTotal'] == null
          ? null
          : _asDouble(map['lineTotal']),
      taxIncluded: map['taxIncluded'] == true,
      taxExempt: map['taxExempt'] == true,
      unitCodeSnapshot:
          (map['unitCodeSnapshot'] ?? map['unit_code_snapshot'] ?? 'UNIT')
              .toString(),
      unitNameSnapshot:
          (map['unitNameSnapshot'] ?? map['unit_name_snapshot'] ?? 'Unidad')
              .toString(),
      unitSymbolSnapshot:
          (map['unitSymbolSnapshot'] ?? map['unit_symbol_snapshot'] ?? 'u')
              .toString(),
      unitPrecisionSnapshot: _asDouble(
        map['unitPrecisionSnapshot'] ?? map['unit_precision_snapshot'],
      ).toInt(),
    );
  }
}

class CotizacionModel {
  final String id;
  final DateTime createdAt;
  final String? createdByUserId;
  final String? createdByUserName;
  final String? customerId;
  final String customerName;
  final String? customerPhone;
  final String? customerTaxId;
  final String? customerAddress;
  final String? customerEmail;
  final String? priceListId;
  final bool priceListManualOverride;
  final String note;
  final bool includeItbis;
  final double itbisRate;
  final double globalDiscountAmount;
  final bool fiscalTaxEnabled;
  final String fiscalPriceMode;
  final double taxableBase;
  final double taxAmount;
  final double exemptAmount;
  final double fiscalDiscountAmount;
  final double? totalSnapshot;
  final double? totalCost;
  final double? totalProfit;
  final List<CotizacionItem> items;

  const CotizacionModel({
    required this.id,
    required this.createdAt,
    this.createdByUserId,
    this.createdByUserName,
    required this.customerId,
    required this.customerName,
    required this.customerPhone,
    this.customerTaxId,
    this.customerAddress,
    this.customerEmail,
    this.priceListId,
    this.priceListManualOverride = false,
    required this.note,
    required this.includeItbis,
    required this.itbisRate,
    this.globalDiscountAmount = 0,
    this.fiscalTaxEnabled = false,
    this.fiscalPriceMode = 'NO_TAX',
    this.taxableBase = 0,
    this.taxAmount = 0,
    this.exemptAmount = 0,
    this.fiscalDiscountAmount = 0,
    this.totalSnapshot,
    this.totalCost,
    this.totalProfit,
    required this.items,
  });

  bool get hasFiscalSnapshot =>
      fiscalTaxEnabled ||
      taxAmount > 0.0001 ||
      taxableBase > 0.0001 ||
      exemptAmount > 0.0001;

  double get subtotal => hasFiscalSnapshot
      ? taxableBase + exemptAmount
      : items.fold(0, (sum, item) => sum + item.total);
  double get subtotalBeforeDiscount => items.fold(
    0,
    (sum, item) => sum + (item.effectiveOriginalUnitPrice * item.qty),
  );
  double get lineDiscountAmount =>
      items.fold(0, (sum, item) => sum + item.discountAmount);
  double get discountAmount => lineDiscountAmount + globalDiscountAmount;
  bool get hasDiscount => discountAmount > 0.0001;
  double get itbisAmount =>
      hasFiscalSnapshot ? taxAmount : (includeItbis ? subtotal * itbisRate : 0);
  double get totalBeforeGeneralDiscount => subtotal + itbisAmount;
  double get total {
    if (totalSnapshot != null) return totalSnapshot!;
    final nextTotal = totalBeforeGeneralDiscount - globalDiscountAmount;
    return nextTotal > 0 ? nextTotal : 0;
  }

  CotizacionModel copyWith({
    String? id,
    DateTime? createdAt,
    String? createdByUserId,
    String? createdByUserName,
    String? customerId,
    String? customerName,
    String? customerPhone,
    String? customerTaxId,
    String? customerAddress,
    String? customerEmail,
    String? priceListId,
    bool? priceListManualOverride,
    String? note,
    bool? includeItbis,
    double? itbisRate,
    double? globalDiscountAmount,
    bool? fiscalTaxEnabled,
    String? fiscalPriceMode,
    double? taxableBase,
    double? taxAmount,
    double? exemptAmount,
    double? fiscalDiscountAmount,
    double? totalSnapshot,
    double? totalCost,
    double? totalProfit,
    List<CotizacionItem>? items,
  }) {
    return CotizacionModel(
      id: id ?? this.id,
      createdAt: createdAt ?? this.createdAt,
      createdByUserId: createdByUserId ?? this.createdByUserId,
      createdByUserName: createdByUserName ?? this.createdByUserName,
      customerId: customerId ?? this.customerId,
      customerName: customerName ?? this.customerName,
      customerPhone: customerPhone ?? this.customerPhone,
      customerTaxId: customerTaxId ?? this.customerTaxId,
      customerAddress: customerAddress ?? this.customerAddress,
      customerEmail: customerEmail ?? this.customerEmail,
      priceListId: priceListId ?? this.priceListId,
      priceListManualOverride:
          priceListManualOverride ?? this.priceListManualOverride,
      note: note ?? this.note,
      includeItbis: includeItbis ?? this.includeItbis,
      itbisRate: itbisRate ?? this.itbisRate,
      globalDiscountAmount: globalDiscountAmount ?? this.globalDiscountAmount,
      fiscalTaxEnabled: fiscalTaxEnabled ?? this.fiscalTaxEnabled,
      fiscalPriceMode: fiscalPriceMode ?? this.fiscalPriceMode,
      taxableBase: taxableBase ?? this.taxableBase,
      taxAmount: taxAmount ?? this.taxAmount,
      exemptAmount: exemptAmount ?? this.exemptAmount,
      fiscalDiscountAmount: fiscalDiscountAmount ?? this.fiscalDiscountAmount,
      totalSnapshot: totalSnapshot ?? this.totalSnapshot,
      totalCost: totalCost ?? this.totalCost,
      totalProfit: totalProfit ?? this.totalProfit,
      items: items ?? this.items,
    );
  }

  Map<String, dynamic> toMap() => {
    'id': id,
    'createdAt': createdAt.toIso8601String(),
    'createdByUserId': createdByUserId,
    'createdByUserName': createdByUserName,
    'customerId': customerId,
    'customerName': customerName,
    'customerPhone': customerPhone,
    'customerTaxId': customerTaxId,
    'customerAddress': customerAddress,
    'customerEmail': customerEmail,
    'priceListId': priceListId,
    'priceListManualOverride': priceListManualOverride,
    'note': note,
    'includeItbis': includeItbis,
    'itbisRate': itbisRate,
    'globalDiscountAmount': globalDiscountAmount,
    'fiscalTaxEnabled': fiscalTaxEnabled,
    'fiscalPriceMode': fiscalPriceMode,
    'taxableBase': taxableBase,
    'taxAmount': taxAmount,
    'exemptAmount': exemptAmount,
    'discountAmount': fiscalDiscountAmount,
    'total': totalSnapshot,
    'totalCost': totalCost,
    'totalProfit': totalProfit,
    'items': items.map((item) => item.toMap()).toList(),
  };

  factory CotizacionModel.fromMap(Map<String, dynamic> map) {
    final rawItems = (map['items'] as List?) ?? const [];
    return CotizacionModel(
      id: (map['id'] ?? '').toString(),
      createdAt:
          DateTime.tryParse((map['createdAt'] ?? '').toString()) ??
          DateTime.now(),
      createdByUserId: map['createdByUserId']?.toString(),
      createdByUserName: map['createdByUserName']?.toString(),
      customerId: map['customerId']?.toString(),
      customerName: (map['customerName'] ?? '').toString(),
      customerPhone: map['customerPhone']?.toString(),
      customerTaxId:
          (map['customerTaxId'] ??
                  map['fiscalCustomerTaxId'] ??
                  map['rnc'] ??
                  map['taxId'])
              ?.toString(),
      customerAddress:
          (map['customerAddress'] ?? map['customerDireccion'] ?? map['address'])
              ?.toString(),
      customerEmail:
          (map['customerEmail'] ?? map['customerCorreo'] ?? map['email'])
              ?.toString(),
      priceListId: map['priceListId']?.toString(),
      priceListManualOverride: map['priceListManualOverride'] == true,
      note: (map['note'] ?? '').toString(),
      includeItbis: map['includeItbis'] == true,
      itbisRate: (map['itbisRate'] as num?)?.toDouble() ?? 0.18,
      globalDiscountAmount:
          (map['globalDiscountAmount'] as num?)?.toDouble() ?? 0,
      fiscalTaxEnabled: map['fiscalTaxEnabled'] == true,
      fiscalPriceMode: (map['fiscalPriceMode'] ?? 'NO_TAX').toString(),
      taxableBase: (map['taxableBase'] as num?)?.toDouble() ?? 0,
      taxAmount: (map['taxAmount'] as num?)?.toDouble() ?? 0,
      exemptAmount: (map['exemptAmount'] as num?)?.toDouble() ?? 0,
      fiscalDiscountAmount: (map['discountAmount'] as num?)?.toDouble() ?? 0,
      totalSnapshot: (map['total'] as num?)?.toDouble(),
      totalCost: (map['totalCost'] as num?)?.toDouble(),
      totalProfit: (map['totalProfit'] as num?)?.toDouble(),
      items: rawItems
          .whereType<Map>()
          .map((row) => CotizacionItem.fromMap(row.cast<String, dynamic>()))
          .toList(),
    );
  }

  static double _asDouble(dynamic value, [double fallback = 0]) {
    if (value == null) return fallback;
    if (value is num) return value.toDouble();
    final parsed = double.tryParse(value.toString());
    return parsed ?? fallback;
  }

  factory CotizacionModel.fromApi(Map<String, dynamic> map) {
    final rawItems = (map['items'] as List?) ?? const [];
    final createdBy = map['createdBy'];
    final user = map['user'];
    final createdByUserId =
        map['createdByUserId']?.toString() ??
        map['createdById']?.toString() ??
        map['userId']?.toString() ??
        (createdBy is Map ? createdBy['id']?.toString() : null) ??
        (user is Map ? user['id']?.toString() : null);
    final createdByUserName =
        map['createdByUserName']?.toString() ??
        (createdBy is Map
            ? (createdBy['nombreCompleto'] ?? createdBy['email'])?.toString()
            : null) ??
        (user is Map
            ? (user['nombreCompleto'] ?? user['email'])?.toString()
            : null);
    return CotizacionModel(
      id: (map['id'] ?? '').toString(),
      createdAt:
          DateTime.tryParse((map['createdAt'] ?? '').toString()) ??
          DateTime.now(),
      createdByUserId: createdByUserId,
      createdByUserName: createdByUserName,
      customerId: map['customerId']?.toString(),
      customerName: (map['customerName'] ?? '').toString(),
      customerPhone: map['customerPhone']?.toString(),
      customerTaxId:
          (map['customerTaxId'] ??
                  map['fiscalCustomerTaxId'] ??
                  map['customerRnc'] ??
                  map['rnc'] ??
                  map['taxId'])
              ?.toString(),
      customerAddress:
          (map['customerAddress'] ??
                  map['customerDireccion'] ??
                  map['direccion'] ??
                  map['address'])
              ?.toString(),
      customerEmail:
          (map['customerEmail'] ??
                  map['customerCorreo'] ??
                  map['correo'] ??
                  map['email'])
              ?.toString(),
      priceListId: map['priceListId']?.toString(),
      priceListManualOverride: map['priceListManualOverride'] == true,
      note: (map['note'] ?? '').toString(),
      includeItbis: map['includeItbis'] == true,
      itbisRate: _asDouble(map['itbisRate'], 0.18),
      globalDiscountAmount: _asDouble(map['globalDiscountAmount']),
      fiscalTaxEnabled: map['fiscalTaxEnabled'] == true,
      fiscalPriceMode: (map['fiscalPriceMode'] ?? 'NO_TAX').toString(),
      taxableBase: _asDouble(map['taxableBase']),
      taxAmount: _asDouble(map['taxAmount']),
      exemptAmount: _asDouble(map['exemptAmount']),
      fiscalDiscountAmount: _asDouble(map['discountAmount']),
      totalSnapshot: map['total'] == null ? null : _asDouble(map['total']),
      totalCost: map['totalCost'] == null ? null : _asDouble(map['totalCost']),
      totalProfit: map['totalProfit'] == null
          ? null
          : _asDouble(map['totalProfit']),
      items: rawItems
          .whereType<Map>()
          .map((row) => CotizacionItem.fromApi(row.cast<String, dynamic>()))
          .toList(),
    );
  }

  Map<String, dynamic> toCreateDto() => {
    if (_isUuid(customerId)) 'customerId': customerId!.trim(),
    'customerName': customerName,
    'customerPhone': (customerPhone ?? '').trim(),
    if (priceListId != null && priceListId!.trim().isNotEmpty)
      'priceListId': priceListId,
    if (priceListManualOverride) 'priceListManualOverride': true,
    if (note.trim().isNotEmpty) 'note': note.trim(),
    'includeItbis': includeItbis,
    'itbisRate': itbisRate,
    if (globalDiscountAmount > 0) 'globalDiscountAmount': globalDiscountAmount,
    'items': items.map((item) => item.toCreateDto()).toList(),
  };

  String toJsonString() => jsonEncode(toMap());

  static bool _isUuid(String? value) {
    final text = value?.trim();
    if (text == null || text.isEmpty) return false;
    return RegExp(
      r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[1-5][0-9a-fA-F]{3}-[89abAB][0-9a-fA-F]{3}-[0-9a-fA-F]{12}$',
    ).hasMatch(text);
  }

  factory CotizacionModel.fromJsonString(String source) {
    return CotizacionModel.fromMap(
      (jsonDecode(source) as Map).cast<String, dynamic>(),
    );
  }
}

class CotizacionEditorPayload {
  final CotizacionModel source;
  final bool duplicate;

  const CotizacionEditorPayload({
    required this.source,
    required this.duplicate,
  });
}
