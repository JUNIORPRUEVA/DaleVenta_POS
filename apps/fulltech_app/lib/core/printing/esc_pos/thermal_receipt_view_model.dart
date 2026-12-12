import '../models/company_info.dart';
import '../models/receipt_text_utils.dart';
import '../models/ticket_data.dart';
import '../../../features/ecf/ecf_print_document.dart';

class ThermalReceiptViewModel {
  const ThermalReceiptViewModel({
    required this.ticketNumber,
    required this.dateTime,
    required this.documentTitle,
    required this.company,
    required this.items,
    required this.subtotal,
    required this.productDiscount,
    required this.generalDiscount,
    required this.taxableBase,
    required this.exemptAmount,
    required this.taxAmount,
    required this.total,
    required this.fiscalTaxEnabled,
    required this.taxIncluded,
    this.client,
    this.cashierName,
    this.paymentMethod,
    this.cashReceived,
    this.changeAmount,
    this.ncf,
    this.fiscalVoucherType,
    this.ncfExpirationDate,
    this.note,
    this.originalNote,
    this.isCopy = false,
    this.ecf,
    this.credit,
  });

  final String ticketNumber;
  final EcfPrintDocument? ecf;
  final TicketCreditSummary? credit;
  final DateTime dateTime;
  final String documentTitle;
  final CompanyInfo company;
  final List<ThermalReceiptItemViewModel> items;
  final double subtotal;
  final double productDiscount;
  final double generalDiscount;
  final double taxableBase;
  final double exemptAmount;
  final double taxAmount;
  final double total;
  final bool fiscalTaxEnabled;
  // An exemptAmount alone is also stored when taxes are disabled. It must
  // not turn an ordinary receipt into a tax breakdown. Preserve real legacy
  // tax amounts and the frozen electronic fiscal representation.
  bool get showTaxBreakdown =>
      fiscalTaxEnabled || ecf != null || taxAmount > 0 || taxableBase > 0;
  final bool taxIncluded;
  final ThermalReceiptClientViewModel? client;
  final String? cashierName;
  final String? paymentMethod;
  final double? cashReceived;
  final double? changeAmount;
  final String? ncf;
  final String? fiscalVoucherType;
  final DateTime? ncfExpirationDate;
  final String? note;
  // Keep line boundaries for the 80mm template's duplicate metadata filter.
  final String? originalNote;
  final bool isCopy;

  /// Keep fiscal units outside the item table, without shrinking descriptions.
  String? get unitLegend {
    if (ecf == null) return null;
    final units = items.map((item) => (item.unitLabel ?? '').trim()).toList();
    if (units.every((unit) => unit.isEmpty)) return null;
    if (units.every((unit) => unit == units.first)) {
      return 'Unidad de medida: ${units.first}';
    }
    return 'Unidades por ítem: ${[for (var index = 0; index < units.length; index++)
      if (units[index].isNotEmpty) '${index + 1}: ${units[index]}'].join(' · ')}';
  }

  factory ThermalReceiptViewModel.fromTicketData({
    required TicketData data,
    required CompanyInfo company,
  }) {
    return ThermalReceiptViewModel(
      ecf: data.ecf,
      credit: data.credit,
      ticketNumber: data.ticketNumber,
      dateTime: data.dateTime,
      documentTitle: _titleFor(data),
      company: data.ecf == null
          ? company
          : CompanyInfo(
              name: data.ecf!.issuerName,
              rnc: data.ecf!.issuerRnc,
              address: data.ecf!.issuerAddress ?? '',
              phone: data.issuerPhone ?? company.phone,
              logoBytes: company.logoBytes,
            ),
      items: data.items
          .map(
            (item) => ThermalReceiptItemViewModel(
              name: item.name,
              unitLabel: item.unitLabel,
              qty: item.qty,
              unitPrice: item.unitPrice,
              total: item.total,
              discount: item.discount,
              taxableBase: item.taxableBase,
              exemptAmount: item.exemptAmount,
              taxAmount: item.taxAmount,
            ),
          )
          .toList(growable: false),
      subtotal: data.resolvedSubtotal,
      productDiscount: data.productDiscount,
      generalDiscount: data.generalDiscount,
      taxableBase: data.taxableBase,
      exemptAmount: data.exemptAmount,
      taxAmount: data.itbis,
      total: data.total,
      fiscalTaxEnabled: data.fiscalTaxEnabled,
      taxIncluded: data.taxIncluded,
      client: ThermalReceiptClientViewModel.fromClientInfo(data.client),
      cashierName: _cleanOrNull(data.cashierName),
      paymentMethod: _cleanOrNull(data.paymentMethod),
      cashReceived: data.cashReceived,
      changeAmount: data.changeAmount,
      ncf: _cleanOrNull(data.ncf),
      fiscalVoucherType: _cleanOrNull(data.fiscalVoucherType),
      ncfExpirationDate: data.ncfExpirationDate,
      note: _cleanOrNull(data.note),
      originalNote: data.note,
      isCopy: data.isCopy,
    );
  }

  static String _titleFor(TicketData data) {
    return switch (data.type) {
      TicketType.refund => 'DEVOLUCION',
      TicketType.quote => 'COTIZACION',
      TicketType.credit => 'CREDITO',
      TicketType.copy => 'COPIA',
      _ => data.isCopy ? 'COPIA FACTURA' : 'FACTURA',
    };
  }

  static String? _cleanOrNull(String? value) {
    final clean = (value ?? '').replaceAll(RegExp(r'\s+'), ' ').trim();
    return clean.isEmpty ? null : clean;
  }
}

class ThermalReceiptItemViewModel {
  const ThermalReceiptItemViewModel({
    required this.name,
    required this.qty,
    required this.unitPrice,
    required this.total,
    required this.discount,
    required this.taxableBase,
    required this.exemptAmount,
    required this.taxAmount,
    this.unitLabel,
  });

  final String name;
  final double qty;
  final double unitPrice;
  final double total;
  final double discount;
  final double taxableBase;
  final double exemptAmount;
  final double taxAmount;
  final String? unitLabel;

  String get qtyText => ReceiptTextUtils.qty(qty);
}

class ThermalReceiptClientViewModel {
  const ThermalReceiptClientViewModel({
    required this.name,
    this.phone,
    this.document,
  });

  final String name;
  final String? phone;
  final String? document;

  factory ThermalReceiptClientViewModel.fromClientInfo(ClientInfo? client) {
    final name = _clean(client?.name);
    return ThermalReceiptClientViewModel(
      name: name.isEmpty ? 'Consumidor Final' : name,
      phone: _cleanOrNull(client?.phone),
      document: _cleanOrNull(client?.document),
    );
  }

  static String _clean(String? value) {
    return (value ?? '').replaceAll(RegExp(r'\s+'), ' ').trim();
  }

  static String? _cleanOrNull(String? value) {
    final clean = _clean(value);
    return clean.isEmpty || clean == '-' ? null : clean;
  }
}
