import 'package:daleventa_pos/core/widgets/mobile_action_icon.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import '../../core/offline/pending_sync_action.dart';
import '../../core/offline/recovery_sale_draft.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:permission_handler/permission_handler.dart' as permissions;

import '../../core/auth/admin_authorization.dart';
import '../../core/auth/admin_authorization_session.dart';
import '../../core/auth/app_permissions.dart';
import '../../core/auth/auth_provider.dart';
import '../../core/auth/auth_repository.dart';
import '../../core/auth/app_role.dart';
import '../../core/cache/fulltech_cache_manager.dart';
import '../../core/cache/local_json_cache.dart';
import '../../core/company/company_settings_model.dart';
import '../../core/company/company_settings_repository.dart';
import '../../core/design_system/icons/app_icon.dart';
import '../../core/design_system/icons/app_icons.dart';
import '../../core/debug/trace_log.dart';
import '../../core/errors/api_exception.dart';
import '../../features/onboarding/presentation/widgets/activation_tour_overlay.dart';
import '../../core/errors/user_safe_error_text.dart';
import '../../core/license/license_repository.dart';
import '../../features/plans/data/plans_repository.dart';
import '../../core/models/user_model.dart';
import '../../core/models/product_model.dart';
import '../../core/offline/sync_status_menu_button.dart';
import '../../core/pagination/infinite_scroll_load_more_trigger.dart';
import '../../core/pagination/paged_list_controller.dart';
import '../../core/perf/perf_trace.dart';
import '../../core/printing/unified_ticket_printer.dart';
import '../../core/realtime/catalog_realtime_service.dart';
import '../../core/routing/app_route_observer.dart';
import '../../core/routing/route_access.dart';
import '../../core/routing/routes.dart';
import '../../core/tax/product_tax_preview_calculator.dart';
import '../../core/tax/product_tax_options_provider.dart';
import '../../core/theme/app_colors.dart';
import '../../features/plans/presentation/widgets/plan_ui.dart';
import '../../core/time/business_time.dart';
import '../../core/uom/uom_formatters.dart';
import '../../core/utils/build_phase.dart';
import '../../core/utils/app_feedback.dart';
import '../../core/utils/money_formatters.dart';
import '../../core/utils/native_phone_layout.dart';
import '../../core/utils/safe_url_launcher.dart';
import '../../core/widgets/app_drawer.dart';
import '../../core/widgets/branded_menu_button.dart';
import '../../core/widgets/web_session_actions.dart';
import '../../features/onboarding/application/activation_controller.dart';
import '../../features/onboarding/presentation/widgets/activation_steps.dart';
import '../../core/widgets/refined_topbar_controls.dart';
import 'presentation/widgets/sales_ticket_bar.dart';
import 'presentation/widgets/mobile_sales_controls.dart';
import 'presentation/widgets/sales_detail_shortcut.dart';
import 'presentation/widgets/sales_detail_header.dart';
import 'presentation/widgets/sales_client_selector.dart';
import 'presentation/widgets/sales_catalog_command_bar.dart';
import 'presentation/widgets/sales_auxiliary_dock.dart';
import '../../core/widgets/fulltech_dialog.dart';
import '../../core/widgets/square_pos_dialog.dart';
import '../../core/widgets/fulltech_page_header.dart';
import '../../core/widgets/pdf_action_menu.dart';
import '../../core/widgets/pdf_preview_panel.dart';
import '../../core/utils/pdf_share.dart';
import '../../core/utils/pdf_document_file_name.dart';
import '../../core/utils/pdf_file_actions.dart';
import '../../core/widgets/responsive_shell.dart';
import '../../core/widgets/product_network_image.dart';
import '../../core/widgets/user_avatar.dart';
import '../../features/catalogo/application/catalog_controller.dart';
import '../../features/catalogo/application/product_search_controller.dart';
import '../../features/catalogo/data/catalog_repository.dart';
import '../../features/catalogo/data/catalog_sync_utils.dart';
import '../../features/catalogo/data/product_pages_loader.dart';
import '../../features/ecf/data/ecf_repository.dart';
import '../../features/ecf/data/ecf_connection_guard.dart';
import '../../features/ecf/ecf_models.dart';
import '../../features/account/apps_downloads_panel.dart';
import '../../features/account/delete_account_dialog.dart';
import '../../features/price_lists/data/price_lists_repository.dart';
import '../../features/products/ui/inventory_module_pages.dart';
import '../cash/cash_repository.dart';
import '../cash/cash_models.dart';
import '../cash/cash_turn_menu_button.dart';
import '../clientes/data/clientes_repository.dart';
import '../clientes/cliente_model.dart';
import '../clientes/cliente_form_screen.dart';
import '../ventas/ecf_pos_fiscal.dart';
import '../ventas/ecf_pos_fiscal_selector.dart';
import '../ventas/data/ventas_repository.dart';
import '../ventas/application/ventas_controller.dart';
import '../ventas/sales_credit_screen.dart';
import '../ventas/sales_models.dart';
import '../ventas/widgets/recent_sales_panel.dart';
import 'ai/application/quotation_ai_controller.dart';
import 'ai/domain/models/ai_warning.dart';
import 'ai/domain/models/quotation_context.dart';
import 'ai/presentation/widgets/ai_chat_sheet.dart';
import 'ai/presentation/widgets/ai_warning_banner.dart';
import 'ai/presentation/widgets/quotation_rule_detail_sheet.dart';
import '../../core/ai_assistant/application/ai_assistant_controller.dart';
import '../../core/ai_assistant/presentation/widgets/ai_assistant_dock_button.dart';
import '../../core/ai_assistant/presentation/ai_chat_context_resolver.dart';
import '../../core/ai_assistant/presentation/widgets/global_ai_assistant_entry_point.dart';
import '../../core/widgets/app_navigation.dart';
import 'cotizacion_models.dart';
import 'data/billing_ticket_sync.dart';
import 'data/cotizaciones_repository.dart';
import 'data/open_sales_tickets_repository.dart';
import 'utils/cotizacion_pdf_service.dart';

enum _CheckoutPaymentMethod {
  cash('Efectivo', Icons.payments_outlined),
  transfer('Transferencia', Icons.account_balance_outlined),
  mixed('Mixto', Icons.call_split_rounded),
  credit('Crédito', Icons.credit_score_outlined);

  const _CheckoutPaymentMethod(this.label, this.icon);
  final String label;
  final IconData icon;
}

@visibleForTesting
Map<String, dynamic>? selectBillingDraftSnapshotForRestore({
  required Map<String, dynamic>? remote,
  required Map<String, dynamic>? local,
}) {
  if (remote == null) return local;
  if (local == null) return remote;
  // Fusión POR TICKET: cada equipo conserva lo que el otro no conoce y gana la
  // versión más reciente. Antes se elegía una lista completa, así que el equipo
  // con menos tickets borraba los de los demás dispositivos.
  return mergeBillingDraftSnapshots(
    remote: remote,
    local: local,
    retainLocalPristineTickets: true,
  );
}

class _QuoteTaxSummary {
  const _QuoteTaxSummary({
    required this.taxEnabled,
    required this.taxableBase,
    required this.taxAmount,
    required this.exemptAmount,
    required this.total,
    required this.defaultRate,
  });

  final bool taxEnabled;
  final double taxableBase;
  final double taxAmount;
  final double exemptAmount;
  final double total;
  final double defaultRate;
}

enum _QuotePdfShareAction {
  sharePdf('Compartir PDF', Icons.picture_as_pdf_outlined),
  shareClient('Compartir con cliente', Icons.person_outline),
  save('Guardar en descargas', Icons.download_outlined),
  admin('Enviar admin', Icons.verified_user_outlined);

  const _QuotePdfShareAction(this.label, this.icon);
  final String label;
  final IconData icon;
}

class _CheckoutResult {
  const _CheckoutResult({
    required this.method,
    required this.cashAmount,
    required this.transferAmount,
    required this.creditAmount,
    this.cashReceived = 0,
    this.changeAmount = 0,
    this.ecfMode,
  });

  final _CheckoutPaymentMethod method;

  /// Efectivo NETO aplicado/retenido por la venta (paymentCashAmount).
  final double cashAmount;
  final double transferAmount;
  final double creditAmount;

  /// Efectivo real entregado por el cliente (tender), p.ej. 1000 en un total de 850.
  final double cashReceived;

  /// Devuelta entregada al cliente, p.ej. 150 en un total de 850 con 1000 recibidos.
  final double changeAmount;

  /// Comprobante electrónico elegido en el cobro. `null` cuando la empresa no
  /// factura electrónicamente.
  final EcfPosFiscalMode? ecfMode;
}

class _ManualItemMetric extends StatelessWidget {
  const _ManualItemMetric({
    required this.label,
    required this.value,
    this.alignEnd = false,
  });

  final String label;
  final String value;
  final bool alignEnd;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: alignEnd
          ? CrossAxisAlignment.end
          : CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: const TextStyle(
            color: Color(0xFF64748B),
            fontSize: 11,
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 2),
        Text(
          value,
          style: const TextStyle(
            color: Color(0xFF0F172A),
            fontSize: 15,
            fontWeight: FontWeight.w900,
          ),
        ),
      ],
    );
  }
}

class CotizacionesScreen extends ConsumerStatefulWidget {
  const CotizacionesScreen({
    super.key,
    this.initialClient,
    this.initialQuotation,
    this.initialRecoveryAction,
    this.returnSavedQuotation = false,
  });

  final ClienteModel? initialClient;
  final CotizacionModel? initialQuotation;
  final PendingSyncAction? initialRecoveryAction;
  final bool returnSavedQuotation;

  @override
  ConsumerState<CotizacionesScreen> createState() => _CotizacionesScreenState();
}

CotizacionItem buildBillingItemFromProduct(ProductModel product) {
  return CotizacionItem(
    productId: product.id,
    productSource: product.productSource,
    sourceProductId: product.sourceProductId,
    nombre: product.nombre,
    imageUrl: product.displayFotoUrl,
    originalUnitPrice: product.precio,
    unitPrice: product.precio,
    qty: 1,
    costUnit: product.costo,
    taxTreatment: product.taxTreatment,
    taxRate: product.taxRate ?? 0,
    taxRateInherited: product.taxRate == null,
    taxPriceMode: product.taxPriceMode ?? '',
    unitCodeSnapshot: product.unitOfMeasure.code,
    unitNameSnapshot: product.unitOfMeasure.name,
    unitSymbolSnapshot: product.unitOfMeasure.symbol,
    unitPrecisionSnapshot: product.unitOfMeasure.precision,
  );
}

bool shouldShowBillingStockState({
  required bool companyInventoryEnabled,
  required ProductModel product,
}) {
  return companyInventoryEnabled && product.isInventoryTracked;
}

CotizacionItem syncBillingItemFiscalFromProduct(
  CotizacionItem item,
  ProductModel product,
) {
  return item.copyWith(
    taxTreatment: product.taxTreatment,
    taxRate: product.taxRate ?? 0,
    taxRateInherited: product.taxRate == null,
    taxPriceMode: product.taxPriceMode ?? '',
  );
}

List<CotizacionItem> syncBillingItemsFiscalFromProducts({
  required Iterable<CotizacionItem> items,
  required Map<String, ProductModel> productsById,
}) {
  return items
      .map((item) {
        final product = productsById[item.productId];
        if (product == null) return item;
        return syncBillingItemFiscalFromProduct(item, product);
      })
      .toList(growable: false);
}

bool _areBillingItemsFiscalEquivalent(
  List<CotizacionItem> previous,
  List<CotizacionItem> next,
) {
  if (previous.length != next.length) return false;
  for (var index = 0; index < previous.length; index++) {
    final left = previous[index];
    final right = next[index];
    if (left.taxTreatment != right.taxTreatment ||
        left.taxRate != right.taxRate ||
        left.taxPriceMode != right.taxPriceMode) {
      return false;
    }
  }
  return true;
}

bool shouldShowBillingItbis({
  required bool taxEnabled,
  required double taxAmount,
}) {
  return taxEnabled && taxAmount > 0;
}

@visibleForTesting
String? mobileExternalItemInputError({
  required String name,
  required double? qty,
  required UnitOfMeasureModel unit,
  required double? unitPrice,
  required double? externalCost,
  required bool costProvided,
}) {
  if (name.trim().isEmpty) return 'Completa el nombre del producto o servicio.';
  if (qty == null || !qty.isFinite || qty <= 0) {
    return 'La cantidad debe ser mayor que cero.';
  }
  final quantityError = validateQuantityForUnit(qty, unit: unit);
  if (quantityError != null) return quantityError;
  if (unitPrice == null || !unitPrice.isFinite || unitPrice < 0 ||
      !(qty * unitPrice).isFinite) {
    return 'Introduce un precio unitario válido, igual o mayor que cero.';
  }
  if (costProvided && (externalCost == null || !externalCost.isFinite ||
      externalCost < 0 || !(qty * externalCost).isFinite)) {
    return 'Introduce un costo unitario válido, igual o mayor que cero.';
  }
  return null;
}

@visibleForTesting
bool submitMobileExternalItemDialog(BuildContext context, {
  String? Function()? validate,
  ValueChanged<String>? onInvalid,
}) {
  if (validate != null && ModalRoute.of(context)?.isCurrent != true) return false;
  final error = validate?.call();
  if (error != null) {
    onInvalid?.call(error);
    return false;
  }
  FocusScope.of(context).unfocus();
  Navigator.pop(context, true);
  return true;
}

/// Envuelve el contenido de la pantalla con el scope de atajos de Windows.
///
/// Usa un [FocusScope] (y no un [Focus] simple) a propósito: `unfocus()` mueve
/// el foco al scope envolvente más cercano, por lo que con un [Focus] el foco
/// terminaba en el scope de la ruta — ancestro del [CallbackShortcuts] — y los
/// atajos dejaban de entregarse por completo (Escape al salir de un campo de
/// texto, cierre del diálogo de nota, etc.).
@visibleForTesting
Widget buildWindowsBillingShortcutScope({
  required Map<ShortcutActivator, VoidCallback> bindings,
  required Widget child,
}) {
  return CallbackShortcuts(
    bindings: bindings,
    child: FocusScope(autofocus: true, child: child),
  );
}

/// Regla de habilitación de los atajos F1..F6.
///
/// Los F-keys no escriben texto, así que no deben depender de que el foco esté
/// fuera de un campo de texto: bloquearlos ahí hacía que usar F2 (buscar)
/// desactivara en silencio F1 y F3..F6. Las teclas que sí compiten con la
/// edición (Enter, Delete, +, - y Escape) siguen usando la regla estricta.
@visibleForTesting
bool canRunBillingFunctionKeyShortcut({
  required bool shortcutsEnabled,
  required bool textInputFocused,
}) {
  return shortcutsEnabled;
}

typedef _CatalogProductAddCallback =
    void Function(ProductModel product, Offset? globalStart);

const Color _billingBorderColor = Color(0xFFD3E0E7);
const String _billingDeleteIconAsset = 'assets/image/billing/delete.png';
const String _billingMobileAppBarActionsIconAsset =
    'assets/image/billing/spark_actions.png';
// Iconografía del panel de cliente (línea negra sobre transparente; se tinta
// con `color` para que encaje en cualquier fondo).
const String _billingSearchIconAsset = 'assets/image/billing/search.png';
const String _billingClientAddIconAsset = 'assets/image/billing/client_add.png';
const String _billingClientViewIconAsset =
    'assets/image/billing/client_view.png';
const String _billingClientEditIconAsset =
    'assets/image/billing/client_edit.png';

/// Devuelve el id del ticket que debe quedar ACTIVO después de retirar el
/// ticket completado [removedId] de la lista de tickets abiertos
/// ([orderedTicketIds], en el orden visual actual de la barra inferior).
///
/// Reutiliza la convención existente de `_deleteDesktopTicket`: tras retirar,
/// se activa el ticket vecino en la misma posición (clamp). Los tickets
/// hermanos conservan exactamente su orden y contenido (nunca se mutan).
///
/// Devuelve `null` cuando no queda ningún ticket después de la remoción;
/// en ese caso el llamador debe crear un ticket vacío nuevo.
/// Si [removedId] no existe en la lista (nada que retirar), la lista se
/// conserva intacta y se devuelve el primer ticket como activo.
String? nextActiveTicketIdAfterRemoval(
  List<String> orderedTicketIds,
  String removedId,
) {
  final remaining = orderedTicketIds
      .where((id) => id != removedId)
      .toList(growable: false);
  if (remaining.isEmpty) return null;
  final originalIndex = orderedTicketIds.indexOf(removedId);
  final nextIndex = originalIndex < 0
      ? 0
      : originalIndex.clamp(0, remaining.length - 1);
  return remaining[nextIndex];
}

/// Indexa el catálogo por `id` una sola vez.
///
/// `_findOfficialProduct` recorre `_productos` de forma lineal, así que buscar
/// el producto oficial de cada línea del ticket dentro de un bucle es
/// O(líneas × catálogo). Este índice lo convierte en O(catálogo + líneas).
Map<String, ProductModel> indexProductsById(List<ProductModel> products) {
  if (products.isEmpty) return const <String, ProductModel>{};
  return <String, ProductModel>{
    for (final product in products) product.id: product,
  };
}

@visibleForTesting
String formatRecentSaleDateLabel(DateTime? date) {
  if (date == null) return 'Sin fecha';
  return formatBusinessDateTime(date);
}

@visibleForTesting
List<ProductModel> sortBillingProductsWithPinnedFirst(
  List<ProductModel> products,
  Set<String> pinnedProductIds,
) {
  if (products.length < 2 || pinnedProductIds.isEmpty) {
    return List<ProductModel>.of(products);
  }
  final indexed = products.asMap().entries.toList(growable: false);
  indexed.sort((left, right) {
    final leftPinned = pinnedProductIds.contains(left.value.id.trim());
    final rightPinned = pinnedProductIds.contains(right.value.id.trim());
    if (leftPinned == rightPinned) return left.key.compareTo(right.key);
    return leftPinned ? -1 : 1;
  });
  return indexed.map((entry) => entry.value).toList(growable: false);
}

class _CotizacionesScreenState extends ConsumerState<CotizacionesScreen>
    with WidgetsBindingObserver, TickerProviderStateMixin
    implements RouteAware {
  static const double _desktopBreakpoint = 900;
  static const double _mobileActionsSwipeEdgeWidth = 28;
  static const double _mobileActionsSwipeTriggerDistance = 54;
  static const String _editorDraftCachePrefix = 'cotizaciones:editorDraft:';
  static const String _pinnedProductsCacheKey =
      'cotizaciones:billingPinnedProducts:v1';
  static const Duration _mobileSearchRestoreTimeout = Duration(minutes: 10);

  final LocalJsonCache _editorDraftCache = LocalJsonCache();
  final LocalJsonCache _pinnedProductsCache = LocalJsonCache();
  Timer? _persistEditorDraftTimer;
  Timer? _salesNoticeTimer;
  OverlayEntry? _salesNoticeEntry;
  String? _lastSalesNoticeKey;
  int _salesNoticeCount = 0;
  bool _restoringEditorDraft = false;
  bool _mobileActionsDrawerOpen = false;
  bool _phoneQuickSaleOpen = false;
  bool _mobileActionsSwipeTriggered = false;
  double _mobileActionsSwipeDx = 0;
  // Caché del valor de productTaxUiConfigProvider para que los getters fiscales
  // NO lean `ref`. Se refresca por listener de ciclo de vida, fuera de build.
  ProductTaxUiConfig? _taxConfigCache;
  String? _taxConfigCacheSignature;
  ProviderSubscription<AsyncValue<ProductTaxUiConfig>>? _taxConfigSubscription;
  CompanySettings? _companySettingsCache;
  bool _inventoryEnabledCache = false;
  ProviderSubscription<AsyncValue<CompanySettings>>?
  _companySettingsSubscription;
  ProviderSubscription<AsyncValue<EcfCapabilities>>?
  _ecfCapabilitiesSubscription;
  EcfCapabilities? _ecfCapabilitiesCache;
  ProviderSubscription<AuthState>? _authStateSubscription;
  ProviderSubscription<CatalogState>? _catalogSubscription;

  final TextEditingController _searchCtrl = TextEditingController();
  final FocusNode _mobileSearchFocusNode = FocusNode();
  final FocusNode _desktopSearchFocusNode = FocusNode();
  final GlobalKey _desktopCartAnimationTargetKey = GlobalKey();
  late final ProductSearchController _productSearch;
  void Function()? _removeProductSearchListener;
  Map<String, int> _serverCategoryCounts = const <String, int>{};
  bool _loadingServerCategories = false;

  final List<CotizacionItem> _items = [];
  // Snapshot auxiliar para productos ya vistos/seleccionados, fiscal sync,
  // PDF y herramientas legacy. El selector interactivo usa _productSearch.
  List<ProductModel> _productos = const [];
  List<UnitOfMeasureModel> _quickSaleUnitOptions = const [
    UnitOfMeasureModel.unit,
  ];
  bool _quickSaleUnitsLoaded = false;
  bool _quickSaleUnitsLoading = false;

  bool _loadingProducts = false;
  String? _error;
  final Set<String> _selectedCategories = <String>{};
  Set<String> _pinnedProductIds = <String>{};

  bool _showDesktopManualItemForm = false;
  int? _desktopManualEditIndex;

  String? _selectedClientId;
  String _selectedClientName = 'Sin cliente';
  String? _selectedClientPhone;
  String? _manualPriceListId;
  String? _lastWholesaleManualPriceListId;
  String? _lastWholesaleClientId;
  String _lastWholesaleClientName = 'Sin cliente';
  String? _lastWholesaleClientPhone;
  String _lastWholesaleFiscalCustomerTaxId = '';
  String _lastWholesaleFiscalCustomerName = '';
  List<CotizacionItem> _lastWholesaleItems = const [];
  int _wholesalePricingRequest = 0;
  bool _wholesalePricingBusy = false;
  String _note = '';

  String _fiscalCustomerTaxId = '';
  String _fiscalCustomerName = '';
  String _fiscalVoucherType = '';
  double _generalDiscountAmount = 0;

  // ── Comprobante electrónico (e-CF) elegido al cobrar ──────────────────────
  // El e-NCF no se elige al cotizar: se decide en el momento del cobro, que es
  // cuando existe la venta. `_ecfModeChosenByUser` protege la decisión manual
  // del vendedor frente a la preselección automática por cliente.
  EcfPosFiscalMode? _selectedEcfMode;
  bool _ecfModeChosenByUser = false;
  String? _ecfSequenceDueDate;

  String? _editingId;
  DateTime? _editingCreatedAt;

  List<_DesktopTicketDraft> _desktopTickets = [];
  /// Tickets eliminados en este equipo, para que el borrado llegue a los demás
  /// y no los resucite la fusión. Se podan a los 30 días.
  final Map<String, DateTime> _ticketTombstones = <String, DateTime>{};
  bool _ticketRefreshInFlight = false;
  String? _activeDesktopTicketId;
  String? _lastPublishedDesktopFooterSignature;
  bool _desktopShellFooterPublishScheduled = false;
  int _lifecycleGeneration = 0;
  bool _showDesktopCalculator = false;
  bool _showMobileTicketDropdown = false;
  int? _desktopSelectedCartIndex;
  bool _openingBarcodeScanner = false;
  bool _finalizingCheckout = false;
  String? _checkoutFinancialSnapshot;
  bool _shortcutCheckoutOpening = false;
  double _mobileCartExtent = 0;
  bool _mobileCartExtentInitialized = false;

  String? _lastRoutePrefillUri;
  bool _routeObserverSubscribed = false;
  RouteObserver<ModalRoute<dynamic>>? _routeObserver;
  String? _lastLoadedRouteQuotationId;
  bool _loadingRouteQuotation = false;
  bool _remoteRefreshInFlight = false;
  DateTime? _lastSuccessfulRemoteSyncAt;
  DateTime? _lastAutoSyncAt;
  DateTime? _mobileSearchBackgroundedAt;
  Timer? _liveSyncTimer;
  StreamSubscription<CatalogRealtimeMessage>? _realtimeSubscription;
  late final OpenSalesTicketsRepository _openTicketsRepository;
  late final StateController<DesktopShellFooterContent?>
  _desktopShellFooterNotifier;
  UserModel? _sessionUser;
  String _sessionCompanyId = '';
  String? _sessionUserId;
  String? _sessionUserName;
  static const Duration _liveSyncInterval = Duration(minutes: 2);
  static const Duration _silentRefreshMinInterval = Duration(seconds: 20);
  late final String _desktopShellFooterOwnerId =
      'cotizaciones:${identityHashCode(this)}';

  @override
  void initState() {
    super.initState();
    _desktopShellFooterNotifier = ref.read(
      desktopShellFooterContentProvider.notifier,
    );
    _taxConfigCache = ref.read(productTaxUiConfigProvider).valueOrNull;
    _taxConfigCacheSignature = _taxConfigCache == null
        ? null
        : _taxConfigSignature(_taxConfigCache!);
    _taxConfigSubscription = ref.listenManual<AsyncValue<ProductTaxUiConfig>>(
      productTaxUiConfigProvider,
      (previous, next) => _applyTaxConfigFromProvider(next),
    );
    _companySettingsCache = ref.read(companySettingsProvider).valueOrNull;
    _inventoryEnabledCache = _companySettingsCache?.inventoryEnabled ?? false;
    _companySettingsSubscription = ref
        .listenManual<AsyncValue<CompanySettings>>(
          companySettingsProvider,
          (previous, next) => _applyCompanySettingsFromProvider(next),
        );
    // Las capacidades e-CF son un `autoDispose`: sin esta suscripción se
    // destruyen antes de resolver y el carrito se queda sin comprobantes,
    // bloqueando el cobro aunque la empresa facture electrónicamente.
    _ecfCapabilitiesCache = ref.read(ecfCapabilitiesProvider).valueOrNull;
    _ecfCapabilitiesSubscription = ref
        .listenManual<AsyncValue<EcfCapabilities>>(
          ecfCapabilitiesProvider,
          (previous, next) => _applyEcfCapabilitiesFromProvider(next),
        );
    _openTicketsRepository = ref.read(openSalesTicketsRepositoryProvider);
    final user = ref.read(authStateProvider).user;
    _sessionUser = user;
    _sessionCompanyId = (user?.companyId ?? '').trim();
    _sessionUserId = user?.id;
    _sessionUserName = user?.nombreCompleto;
    final initialDraft = _DesktopTicketDraft.empty(
      id: _newId(),
      title: 'Ticket 1',
      companyId: _sessionCompanyId.isEmpty ? null : _sessionCompanyId,
      createdByUserId: _sessionUserId,
      createdByUserName: _sessionUserName,
    );
    _desktopTickets = [initialDraft];
    _activeDesktopTicketId = initialDraft.id;
    _authStateSubscription = ref.listenManual<AuthState>(authStateProvider, (
      previous,
      next,
    ) {
      final previousCompanyId = (previous?.user?.companyId ?? '').trim();
      final nextCompanyId = (next.user?.companyId ?? '').trim();
      if (previousCompanyId == nextCompanyId) return;
      _handleCompanyChanged(nextCompanyId, next.user);
    });
    _catalogSubscription = ref.listenManual<CatalogState>(
      catalogControllerProvider,
      (previous, next) {
        _applyCatalogControllerProducts(next.items);
      },
    );
    _productSearch = ProductSearchController(
      dio: ref.read(dioProvider),
      offlineSnapshot: () =>
          ref.read(catalogRepositoryProvider).getCachedProducts(),
    );
    _removeProductSearchListener = _productSearch.addListener(
      _onProductSearchChanged,
    );
    _searchCtrl.addListener(_onSearchTextChanged);
    WidgetsBinding.instance.addObserver(this);
    _subscribeRealtime();
    _applyInitialClient();
    _applyInitialQuotation();
    ref.listenManual(recoverySaleDraftProvider, (previous, next) {
      if (next != null) WidgetsBinding.instance.addPostFrameCallback((_) => _applyPendingRecoveryDraft());
    });
    unawaited(_loadPinnedProducts());
    unawaited(
      _seedProductsFromLocalSources(
        companyId: _activeCompanyId(),
        generation: _lifecycleGeneration,
      ),
    );
    unawaited(_bootstrapCatalog());
    _startLiveSync();
    if (!widget.returnSavedQuotation) {
      unawaited(_restorePersistedEditorDraftIfAny());
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _scheduleDesktopShellFooterPublish();
      unawaited(_syncQuotationAi(triggerAi: false));
    });
  }

  void _applyTaxConfigFromProvider(AsyncValue<ProductTaxUiConfig> next) {
    final config = next.valueOrNull;
    if (config == null) return;
    final requestCompanyId = _activeCompanyId();
    final requestGeneration = _lifecycleGeneration;
    final signature = _taxConfigSignature(config);
    if (signature == _taxConfigCacheSignature) return;

    void apply() {
      if (!_isCurrentTenantGeneration(
        companyId: requestCompanyId,
        generation: requestGeneration,
      )) {
        if (mounted && _activeCompanyId().isNotEmpty) {
          _scheduleDesktopShellFooterPublish();
        }
        return;
      }
      setState(() {
        _taxConfigCache = config;
        _taxConfigCacheSignature = signature;
        _syncEditorItemsFiscalWithLoadedProducts();
        _writeActiveDesktopDraft();
      });
      _scheduleDesktopShellFooterPublish();
    }

    final phase = SchedulerBinding.instance.schedulerPhase;
    if (phase == SchedulerPhase.persistentCallbacks) {
      WidgetsBinding.instance.addPostFrameCallback((_) => apply());
      return;
    }
    apply();
  }

  void _applyCompanySettingsFromProvider(AsyncValue<CompanySettings> next) {
    final settings = next.valueOrNull;
    if (settings == null) return;
    final inventoryEnabled = settings.inventoryEnabled;
    if (identical(settings, _companySettingsCache) &&
        inventoryEnabled == _inventoryEnabledCache) {
      return;
    }

    void apply() {
      if (!mounted) return;
      if (identical(settings, _companySettingsCache) &&
          inventoryEnabled == _inventoryEnabledCache) {
        return;
      }
      setState(() {
        _companySettingsCache = settings;
        _inventoryEnabledCache = inventoryEnabled;
      });
      _scheduleDesktopShellFooterPublish();
    }

    final phase = SchedulerBinding.instance.schedulerPhase;
    if (phase == SchedulerPhase.persistentCallbacks) {
      WidgetsBinding.instance.addPostFrameCallback((_) => apply());
      return;
    }
    apply();
  }

  /// Refresca los tipos de comprobante en cuanto el servidor los devuelve.
  void _applyEcfCapabilitiesFromProvider(AsyncValue<EcfCapabilities> next) {
    final capabilities = next.valueOrNull;
    if (capabilities == null) return;
    if (identical(capabilities, _ecfCapabilitiesCache)) return;

    void apply() {
      if (!mounted) return;
      if (identical(capabilities, _ecfCapabilitiesCache)) return;
      setState(() => _ecfCapabilitiesCache = capabilities);
    }

    final phase = SchedulerBinding.instance.schedulerPhase;
    if (phase == SchedulerPhase.persistentCallbacks) {
      WidgetsBinding.instance.addPostFrameCallback((_) => apply());
      return;
    }
    apply();
  }

  String _taxConfigSignature(ProductTaxUiConfig config) {
    final settings = config.settings;
    final buffer = StringBuffer()
      ..write(settings.taxEnabled)
      ..write('|')
      ..write(settings.ncfEnabled)
      ..write('|')
      ..write(settings.defaultTaxId ?? '')
      ..write('|')
      ..write(settings.defaultTaxRate)
      ..write('|')
      ..write(settings.pricesIncludeTax);
    for (final tax in config.activeTaxes) {
      buffer
        ..write('|')
        ..write(tax.id)
        ..write(':')
        ..write(tax.rate)
        ..write(':')
        ..write(tax.isDefault);
    }
    return buffer.toString();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _subscribeRouteObserver();
    _scheduleAutoSync();

    if (widget.returnSavedQuotation) {
      return;
    }

    final routeUri = _safeRouteUri()?.toString() ?? '';
    if (_lastRoutePrefillUri == routeUri) return;
    _lastRoutePrefillUri = routeUri;

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _applyClientPrefillFromRoute();
      unawaited(_applyQuotationPrefillFromRoute());
    });
  }

  void _applyInitialClient() {
    final client = widget.initialClient;
    if (client == null) return;
    _selectedClientId = client.id;
    _selectedClientName = client.nombre;
    _selectedClientPhone = client.telefono;
    _applyClientFiscalPrefill(client);
  }

  void _handleCompanyChanged(String companyId, UserModel? user) {
    if (!mounted) return;
    final previousCompanyId = _sessionCompanyId.trim();
    final previousUserId = _sessionUserId;
    final previousActiveId = _activeDesktopTicketId;
    if (previousCompanyId.isNotEmpty && _desktopTickets.isNotEmpty) {
      _writeActiveDesktopDraft();
    }
    final previousTickets = [..._desktopTickets]..sort(_compareDesktopTickets);
    if (previousCompanyId.isNotEmpty && previousTickets.isNotEmpty) {
      unawaited(
        _persistEditorDraftSnapshot(
          companyId: previousCompanyId,
          userId: previousUserId,
          activeId: previousActiveId,
          tickets: previousTickets,
          allowRemoteReplace: false,
        ),
      );
    }

    _lifecycleGeneration += 1;
    _sessionUser = user;
    _sessionCompanyId = companyId;
    _sessionUserId = user?.id;
    _sessionUserName = user?.nombreCompleto;
    _restoringEditorDraft = true;
    _taxConfigCache = null;
    _taxConfigCacheSignature = null;
    _companySettingsCache = null;
    _ecfCapabilitiesCache = null;
    _inventoryEnabledCache = false;
    _lastPublishedDesktopFooterSignature = null;
    _remoteRefreshInFlight = false;
    _lastSuccessfulRemoteSyncAt = null;
    _serverCategoryCounts = const <String, int>{};
    final initialDraft = _DesktopTicketDraft.empty(
      id: _newId(),
      title: 'Ticket 1',
      companyId: companyId.isEmpty ? null : companyId,
      createdByUserId: _sessionUserId,
      createdByUserName: _sessionUserName,
    );
    setState(() {
      _pinnedProductIds = <String>{};
      _desktopTickets = [initialDraft];
      _ticketTombstones.clear();
      _activeDesktopTicketId = initialDraft.id;
      _resetEditorState();
    });
    ref.invalidate(productTaxUiConfigProvider);
    ref.invalidate(catalogControllerProvider);
    ref.invalidate(cotizacionesRepositoryProvider);
    ref.invalidate(ventasControllerProvider);
    unawaited(_loadPinnedProducts(companyId: companyId));
    if (companyId.trim().isNotEmpty) {
      unawaited(
        _seedProductsFromLocalSources(
          companyId: companyId,
          generation: _lifecycleGeneration,
        ),
      );
      unawaited(_productSearch.reset());
      unawaited(_loadServerCategories());
    }
    if (!widget.returnSavedQuotation && companyId.trim().isNotEmpty) {
      unawaited(_restorePersistedEditorDraftIfAny());
    } else {
      _restoringEditorDraft = false;
    }
    _scheduleDesktopShellFooterPublish();
  }

  bool _isCurrentTenantGeneration({
    required String companyId,
    required int generation,
  }) {
    return mounted &&
        _lifecycleGeneration == generation &&
        _activeCompanyId() == companyId.trim();
  }

  void _applyInitialQuotation() {
    final quotation = widget.initialQuotation;
    if (quotation == null) return;
    _applyQuotationToEditor(quotation);
  }

  bool _initialRecoveryDraftApplied = false;

  void _applyPendingRecoveryDraft() {
    if (!mounted || _restoringEditorDraft) return;
    final action = ref.read(recoverySaleDraftProvider) ??
        (_initialRecoveryDraftApplied ? null : widget.initialRecoveryAction);
    final user = ref.read(authStateProvider).user;
    if (action == null || user?.role != 'ADMIN' || action.companyId != user?.companyId || action.userId != user?.id) return;
    if (!recoverySaleItemsAreValid(action)) return;
    if (_showWholesalePricingPending()) return;
    setState(() {
      _writeActiveDesktopDraft();
      final ticket = _DesktopTicketDraft.empty(id: _newId(), title: _nextDesktopTicketTitle(),
        companyId: user?.companyId, createdByUserId: user?.id, createdByUserName: user?.nombreCompleto);
      _desktopTickets = [ticket, ..._desktopTickets];
      _activeDesktopTicketId = ticket.id;
      _replaceEditorStateFromDraft(ticket);
      _applyRecoveryAction(action);
      _writeActiveDesktopDraft();
    });
    _initialRecoveryDraftApplied = true;
    ref.read(recoverySaleDraftProvider.notifier).state = null;
    _schedulePersistEditorDraft(immediate: true);
  }

  void _applyRecoveryAction(PendingSyncAction action) {
    final user = ref.read(authStateProvider).user;
    if (user?.role != 'ADMIN' || action.companyId != user?.companyId || action.userId != user?.id) return;
    final raw = action.payload['items'];
    if (raw is! List) return;
    final restored = <CotizacionItem>[];
    for (final value in raw) {
      if (value is! Map) continue;
      final qty = num.tryParse('${value['qty']}')?.toDouble();
      final price = num.tryParse('${value['priceSoldUnit']}')?.toDouble();
      if (qty == null || !qty.isFinite || qty <= 0 || price == null || !price.isFinite || price < 0) continue;
      restored.add(CotizacionItem(
        manualUnitPriceOverride: value['manualUnitPriceOverride'] == true,
        manualItemType: value['manualItemType'] as String?,
        productId: '${value['productId'] ?? ''}',
        nombre: '${value['productName'] ?? value['name'] ?? 'Artículo recuperado'}',
        imageUrl: value['imageUrl'] as String?,
        originalUnitPrice:
            num.tryParse('${value['originalUnitPriceSnapshot']}')?.toDouble(),
        qty: qty, unitPrice: price,
        costUnit: num.tryParse('${value['costUnitSnapshot']}')?.toDouble(),
        unitCodeSnapshot: '${value['unitCodeSnapshot'] ?? 'UNIT'}',
        unitNameSnapshot: '${value['unitNameSnapshot'] ?? 'Unidad'}',
        unitSymbolSnapshot: '${value['unitSymbolSnapshot'] ?? 'u'}',
        unitPrecisionSnapshot: int.tryParse('${value['unitPrecisionSnapshot']}') ?? 0,
      ));
    }
    _items..clear()..addAll(restored);
    _selectedClientId = action.payload['customerId'] as String?;
    _note = '${action.payload['note'] ?? ''}';
    _generalDiscountAmount = num.tryParse('${action.payload['globalDiscountAmount']}')?.toDouble() ?? 0;
    // A new request identity must never change the customer's fiscal choice.
    final voucher = (action.payload['fiscalVoucherType'] ?? '').toString().trim().toUpperCase();
    _selectedEcfMode = ecfPosFiscalModeFromCode(voucher);
    _ecfModeChosenByUser = true;
    _fiscalVoucherType = voucher;
    _ecfSequenceDueDate = action.payload['sequenceDueDate'] as String?;
    _fiscalCustomerTaxId = action.payload['fiscalCustomerTaxId'] as String? ?? '';
    _fiscalCustomerName = action.payload['fiscalCustomerName'] as String? ?? '';
    // This is an editable NEW ticket: no original sale/request/session ID,
    // payment, fiscal number or confirmation is copied or submitted.
    _rememberWholesalePricingContext();
  }

  void _applyQuotationToEditor(CotizacionModel quotation) {
    ++_wholesalePricingRequest;
    _wholesalePricingBusy = false;
    _manualPriceListId = quotation.priceListManualOverride
        ? quotation.priceListId
        : null;
    _items
      ..clear()
      ..addAll(quotation.items.map((item) => item.copyWith()));
    _selectedClientId = quotation.customerId;
    _selectedClientName = quotation.customerName;
    _selectedClientPhone = quotation.customerPhone;
    _note = quotation.note;
    _generalDiscountAmount = quotation.globalDiscountAmount;
    _editingId = quotation.id;
    _editingCreatedAt = quotation.createdAt;
    _rememberWholesalePricingContext();
  }

  _DesktopTicketDraft _ticketDraftFromQuotation(
    CotizacionModel quotation, {
    required bool duplicate,
  }) {
    final user = ref.read(authStateProvider).user;
    final cleanCustomer = quotation.customerName.trim();
    return _DesktopTicketDraft.empty(
      id: _newId(),
      title: cleanCustomer.isEmpty || cleanCustomer == 'Sin cliente'
          ? _nextDesktopTicketTitle()
          : cleanCustomer,
      companyId: user?.companyId,
      createdByUserId: user?.id,
      createdByUserName: user?.nombreCompleto,
    ).copyWith(
      items: quotation.items.map((item) => item.copyWith()).toList(),
      selectedClientId: quotation.customerId,
      selectedClientName: cleanCustomer.isEmpty ? 'Sin cliente' : cleanCustomer,
      selectedClientPhone: quotation.customerPhone,
      manualPriceListId: quotation.priceListManualOverride
          ? quotation.priceListId
          : null,
      note: quotation.note,
      includeItbis: quotation.includeItbis,
      globalDiscountAmount: quotation.globalDiscountAmount,
      editingId: duplicate ? null : quotation.id,
      editingCreatedAt: duplicate ? null : quotation.createdAt,
    );
  }

  void _subscribeRouteObserver() {
    if (_routeObserverSubscribed) return;
    final route = ModalRoute.of(context);
    if (route == null) return;
    final observer = ref.read(appRouteObserverProvider);
    observer.subscribe(this, route);
    _routeObserver = observer;
    _routeObserverSubscribed = true;
  }

  void _subscribeRealtime() {
    _realtimeSubscription?.cancel();
    _realtimeSubscription = ref
        .read(catalogRealtimeServiceProvider)
        .stream
        .listen((_) => _loadProducts(forceRemote: true, silent: true));
  }

  void _applyCatalogControllerProducts(List<ProductModel> rows) {
    if (!mounted || rows.isEmpty) return;
    final catalogVersion = buildCatalogSyncVersion(rows);
    final syncedRows = applyCatalogSyncVersion(rows, catalogVersion);
    final productsChanged = !areCatalogProductsEquivalent(
      _productos,
      syncedRows,
    );
    final productsById = {
      for (final product in syncedRows) product.id: product,
    };
    var itemsChanged = false;
    final nextItems = syncBillingItemsFiscalFromProducts(
      items: _items,
      productsById: productsById,
    );
    itemsChanged = !_areBillingItemsFiscalEquivalent(_items, nextItems);

    if (!productsChanged && !itemsChanged && !_loadingProducts) return;

    setState(() {
      if (productsChanged) {
        _productos = syncedRows;
      }
      if (itemsChanged) {
        _items
          ..clear()
          ..addAll(nextItems);
        _writeActiveDesktopDraft();
      }
      _loadingProducts = false;
      _error = null;
    });
    if (itemsChanged) {
      _schedulePersistEditorDraft();
      unawaited(_syncQuotationAi());
    }
  }

  void _onProductSearchChanged(PagedListState<ProductModel> next) {
    if (!mounted) return;
    final syncedRows = _mergeProductSnapshot(_productos, next.items);
    final productsChanged = !areCatalogProductsEquivalent(
      _productos,
      syncedRows,
    );
    final productsById = {
      for (final product in syncedRows) product.id: product,
    };
    final nextItems = syncBillingItemsFiscalFromProducts(
      items: _items,
      productsById: productsById,
    );
    final itemsChanged = !_areBillingItemsFiscalEquivalent(_items, nextItems);

    setState(() {
      if (productsChanged) _productos = syncedRows;
      if (itemsChanged) {
        _items
          ..clear()
          ..addAll(nextItems);
        _writeActiveDesktopDraft();
      }
      _loadingProducts =
          next.isInitialLoading && next.items.isEmpty && _productos.isEmpty;
      _error = next.error == null
          ? null
          : userSafeErrorMessage(
              next.error,
              fallback: 'No se pudieron cargar los productos.',
            );
    });
    if (itemsChanged) {
      _schedulePersistEditorDraft();
      unawaited(_syncQuotationAi());
    }
    if (next.items.isNotEmpty) {
      Future<void>.microtask(
        () => FulltechImageCacheManager.warmImageUrls(
          next.items.map((item) => item.displayFotoUrl),
        ),
      );
    }
  }

  List<ProductModel> _mergeProductSnapshot(
    List<ProductModel> current,
    List<ProductModel> incoming,
  ) {
    if (incoming.isEmpty) return current;
    final byId = <String, ProductModel>{
      for (final product in current) product.id: product,
    };
    for (final product in incoming) {
      byId[product.id] = product;
    }
    final merged = byId.values.toList(growable: false);
    final catalogVersion = buildCatalogSyncVersion(merged);
    return applyCatalogSyncVersion(merged, catalogVersion);
  }

  void _onSearchTextChanged() {
    _productSearch.setQuery(_searchCtrl.text);
  }

  bool get _shouldRestoreMobileSearchOnResume {
    if (kIsWeb) return false;
    return defaultTargetPlatform == TargetPlatform.android ||
        defaultTargetPlatform == TargetPlatform.iOS;
  }

  void _clearSearchQuery() {
    if (_searchCtrl.text.isEmpty) return;
    _commitEditorChange(() => _searchCtrl.clear());
  }

  void _clearStaleMobileSearchIfNeeded() {
    if (!_shouldRestoreMobileSearchOnResume) return;
    final backgroundedAt = _mobileSearchBackgroundedAt;
    _mobileSearchBackgroundedAt = null;
    if (backgroundedAt == null || _searchCtrl.text.trim().isEmpty) return;
    final elapsed = DateTime.now().difference(backgroundedAt);
    if (elapsed < _mobileSearchRestoreTimeout) return;
    _clearSearchQuery();
    _clearMobileSearchFocus();
  }

  bool _syncEditorItemsFiscalWithLoadedProducts() {
    if (_productos.isEmpty || _items.isEmpty) return false;
    final productsById = {
      for (final product in _productos) product.id: product,
    };
    final nextItems = syncBillingItemsFiscalFromProducts(
      items: _items,
      productsById: productsById,
    );
    if (_areBillingItemsFiscalEquivalent(_items, nextItems)) return false;
    _items
      ..clear()
      ..addAll(nextItems);
    _writeActiveDesktopDraft();
    return true;
  }

  void _startLiveSync() {
    _liveSyncTimer?.cancel();
    _liveSyncTimer = Timer.periodic(_liveSyncInterval, (_) {
      if (!mounted) return;
      _loadProducts(silent: true);
      unawaited(_refreshOpenTicketsFromServer());
    });
  }

  void _stopLiveSync() {
    _liveSyncTimer?.cancel();
    _liveSyncTimer = null;
  }

  void _scheduleAutoSync() {
    final now = DateTime.now();
    final last = _lastAutoSyncAt;
    if (last != null && now.difference(last).inMilliseconds < 1200) return;
    _lastAutoSyncAt = now;

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _loadProducts(silent: true);
    });
  }

  void _syncProductsOnEnter() {
    if (!mounted) return;
    // Este método se invoca desde `RouteAware.didPush()`/`didPopNext()`, y
    // Flutter ejecuta `didPush()` de forma sincrónica dentro de
    // `RouteObserver.subscribe()`, el cual se llama en
    // `didChangeDependencies()` → fase de BUILD.
    //
    // Invalidar `companySettingsProvider` en fase de build hace que el primer
    // `ref.watch` del mismo frame reconstruya el provider y notifique a todos
    // sus listeners → `setState() or markNeedsBuild() called during build`
    // (p. ej. AccountSettingsScreen / AppDrawer).
    runOutsideBuildPhase(() {
      if (!mounted) return;
      _clearMobileSearchFocus();
      ref.invalidate(companySettingsProvider);
      ref.invalidate(productTaxUiConfigProvider);
      _loadProducts(silent: true);
      unawaited(_refreshOpenTicketsFromServer());
    });
  }

  void _clearMobileSearchFocus() {
    final width = MediaQuery.maybeSizeOf(context)?.width;
    if (width == null || width >= _desktopBreakpoint) return;
    _mobileSearchFocusNode.unfocus();
    FocusManager.instance.primaryFocus?.unfocus();
  }

  @override
  void didPush() {
    _syncProductsOnEnter();
  }

  @override
  void didPopNext() {
    _syncProductsOnEnter();
  }

  @override
  void didPushNext() {}

  @override
  void didPop() {}

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && mounted) {
      // El resume puede dispararse con un frame de build en curso: mismo riesgo
      // que el resto de entradas de ruta (ver `_syncProductsOnEnter`).
      runOutsideBuildPhase(() {
        if (!mounted) return;
        _clearStaleMobileSearchIfNeeded();
        _startLiveSync();
        ref.invalidate(companySettingsProvider);
        ref.invalidate(productTaxUiConfigProvider);
        _loadProducts(silent: true);
        unawaited(_refreshOpenTicketsFromServer());
      });
      return;
    }

    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive ||
        state == AppLifecycleState.detached) {
      if (_shouldRestoreMobileSearchOnResume &&
          _searchCtrl.text.trim().isNotEmpty) {
        _mobileSearchBackgroundedAt = DateTime.now();
      }
      _writeActiveDesktopDraft();
      _schedulePersistEditorDraft(immediate: true);
      _stopLiveSync();
    }
  }

  void _applyClientPrefillFromRoute({bool force = false}) {
    if (!mounted) return;
    final qp = _safeRouteUri()?.queryParameters;
    if (qp == null) return;
    final id = (qp['customerId'] ?? '').trim();
    final name = (qp['customerName'] ?? '').trim();
    final phone = (qp['customerPhone'] ?? '').trim();

    if (id.isEmpty && name.isEmpty && phone.isEmpty) return;

    final hasSelection =
        (_selectedClientId ?? '').trim().isNotEmpty ||
        _selectedClientName.trim() != 'Sin cliente';
    if (hasSelection && !force) return;

    setState(() {
      if (force) {
        _selectedClientId = id.isEmpty ? null : id;
        _selectedClientName = name.isEmpty ? 'Sin cliente' : name;
        _selectedClientPhone = phone.isEmpty ? null : phone;
      } else {
        if (id.isNotEmpty) _selectedClientId = id;
        if (name.isNotEmpty) _selectedClientName = name;
        if (phone.isNotEmpty) _selectedClientPhone = phone;
      }
      _writeActiveDesktopDraft();
    });
    _schedulePersistEditorDraft();
    unawaited(_syncQuotationAi(triggerAi: false));

    if ((_selectedClientId ?? '').trim().isEmpty && phone.isNotEmpty) {
      _resolveClientIdByPhone(phone);
    }
  }

  Future<void> _applyQuotationPrefillFromRoute() async {
    if (_loadingRouteQuotation) return;

    final qp = _safeRouteUri()?.queryParameters;
    if (qp == null) return;
    final quotationId = (qp['quotationId'] ?? '').trim();
    final duplicate = (qp['duplicate'] ?? '').trim() == '1';
    final openInNewTicket = (qp['newTicket'] ?? '').trim() == '1';
    final ticketSeed = (qp['ticketSeed'] ?? '').trim();
    if (quotationId.isEmpty) return;
    final routeQuotationKey =
        '$quotationId:${duplicate ? 'duplicate' : 'source'}:${openInNewTicket ? 'new' : 'current'}:$ticketSeed';
    if (!openInNewTicket &&
        !duplicate &&
        (_editingId ?? '').trim() == quotationId) {
      return;
    }
    if (_lastLoadedRouteQuotationId == routeQuotationKey) return;

    _loadingRouteQuotation = true;
    try {
      final repository = ref.read(cotizacionesRepositoryProvider);
      final cached = await repository.getCachedById(quotationId);
      final quotation = cached ?? await repository.getByIdAndCache(quotationId);
      if (!mounted) return;

      setState(() {
        if (openInNewTicket) {
          _writeActiveDesktopDraft();
          final ticket = _ticketDraftFromQuotation(
            quotation,
            duplicate: duplicate,
          );
          _desktopTickets = [ticket, ..._desktopTickets];
          _activeDesktopTicketId = ticket.id;
          _showMobileTicketDropdown = false;
          _replaceEditorStateFromDraft(ticket);
          _writeActiveDesktopDraft();
        } else {
          _applyQuotationToEditor(quotation);
          if (duplicate) {
            _editingId = null;
            _editingCreatedAt = null;
          }
          _writeActiveDesktopDraft();
        }
      });
      _lastLoadedRouteQuotationId = routeQuotationKey;
      _schedulePersistEditorDraft(immediate: true);
      unawaited(_syncQuotationAi(triggerAi: false));
    } catch (_) {
      _lastLoadedRouteQuotationId = routeQuotationKey;
    } finally {
      _loadingRouteQuotation = false;
    }
  }

  Future<void> _resolveClientIdByPhone(String phone) async {
    try {
      final clients = await _searchBillingClients(phone);
      if (!mounted) return;

      ClienteModel? match;
      for (final c in clients) {
        if (c.telefono.trim() == phone.trim()) {
          match = c;
          break;
        }
      }
      match ??= clients.isEmpty ? null : clients.first;
      if (match == null) return;

      final matchId = match.id;
      final matchName = match.nombre;
      final matchPhone = match.telefono;
      final matchModel = match;

      setState(() {
        _selectedClientId = matchId;
        _selectedClientName = matchName;
        _selectedClientPhone = matchPhone;
        _applyClientFiscalPrefill(matchModel);
        _writeActiveDesktopDraft();
      });
      _schedulePersistEditorDraft();
      unawaited(_syncQuotationAi(triggerAi: false));
    } catch (_) {
      // Silencioso: si no se puede resolver, el usuario puede escoger cliente.
    }
  }

  String _billingClientsOwnerId() {
    final userId = (_sessionUserId ?? '').trim();
    return userId.isEmpty ? 'default_owner' : userId;
  }

  Future<List<ClienteModel>> _searchBillingClients(String search) async {
    final ownerId = _billingClientsOwnerId();
    final repo = ref.read(clientesRepositoryProvider);
    final page = await repo.listClientsPage(
      ownerId: ownerId,
      search: search,
      order: ClientesOrder.az,
      correoFilter: CorreoFilter.todos,
      estadoFilter: EstadoFilter.activos,
      ownerFilter: OwnerFilter.todos,
      page: 1,
      pageSize: 100,
      skipLoader: true,
    );
    if (page.items.isNotEmpty) {
      await repo.saveClientsSnapshot(
        ownerId: ownerId,
        search: search,
        order: ClientesOrder.az,
        correoFilter: CorreoFilter.todos,
        estadoFilter: EstadoFilter.activos,
        ownerFilter: OwnerFilter.todos,
        items: page.items,
      );
    }
    return page.items;
  }

  Future<void> _rememberBillingClient(ClienteModel client) async {
    final ownerId = _billingClientsOwnerId();
    final repo = ref.read(clientesRepositoryProvider);
    final cached = await repo.getCachedClients(ownerId: ownerId);
    final normalizedClient = client.ownerId.isEmpty
        ? client.copyWith(ownerId: ownerId)
        : client;
    final byId = <String, ClienteModel>{
      for (final item in cached) item.id: item,
      normalizedClient.id: normalizedClient,
    };
    final items = byId.values.toList(
      growable: false,
    )..sort((a, b) => a.nombre.toLowerCase().compareTo(b.nombre.toLowerCase()));
    await repo.saveClientsSnapshot(
      ownerId: ownerId,
      search: '',
      order: ClientesOrder.az,
      correoFilter: CorreoFilter.todos,
      estadoFilter: EstadoFilter.activos,
      ownerFilter: OwnerFilter.todos,
      items: items,
    );
  }

  @override
  void dispose() {
    _lifecycleGeneration += 1;
    _hideSalesNotice();
    _clearDesktopShellFooter();
    _taxConfigSubscription?.close();
    _taxConfigSubscription = null;
    _companySettingsSubscription?.close();
    _companySettingsSubscription = null;
    _ecfCapabilitiesSubscription?.close();
    _ecfCapabilitiesSubscription = null;
    _authStateSubscription?.close();
    _authStateSubscription = null;
    _catalogSubscription?.close();
    _catalogSubscription = null;
    _removeProductSearchListener?.call();
    _removeProductSearchListener = null;
    _searchCtrl.removeListener(_onSearchTextChanged);
    _productSearch.dispose();
    _persistEditorDraftTimer?.cancel();
    _persistEditorDraftTimer = null;
    _writeActiveDesktopDraft(readTaxProvider: false);
    unawaited(_persistEditorDraft());
    WidgetsBinding.instance.removeObserver(this);
    if (_routeObserverSubscribed) {
      _routeObserver?.unsubscribe(this);
      _routeObserverSubscribed = false;
      _routeObserver = null;
    }
    _stopLiveSync();
    _realtimeSubscription?.cancel();
    _searchCtrl.dispose();
    _mobileSearchFocusNode.dispose();
    _desktopSearchFocusNode.dispose();
    super.dispose();
  }

  String _editorDraftCacheKeyForCompany({
    required String companyId,
    required String? userId,
  }) {
    final normalizedCompanyId = companyId.trim();
    if (normalizedCompanyId.isNotEmpty) {
      return '${_editorDraftCachePrefix}company:$normalizedCompanyId';
    }
    final ownerId = (userId ?? 'anon').trim();
    return '${_editorDraftCachePrefix}user:$ownerId';
  }

  String _activeCompanyId() => _sessionCompanyId.trim();

  Future<void> _loadPinnedProducts({String? companyId}) async {
    final requestCompanyId = (companyId ?? _activeCompanyId()).trim();
    if (requestCompanyId.isEmpty) {
      if (!mounted) return;
      setState(() => _pinnedProductIds = <String>{});
      return;
    }

    try {
      final cached = await _pinnedProductsCache.readMap(
        _pinnedProductsCacheKey,
      );
      if (!mounted || _activeCompanyId() != requestCompanyId) return;
      final rawIds = cached?['productIds'];
      final ids = rawIds is List
          ? rawIds
                .map((value) => value.toString().trim())
                .where((value) => value.isNotEmpty)
                .toSet()
          : <String>{};
      setState(() => _pinnedProductIds = ids);
    } catch (_) {
      if (!mounted || _activeCompanyId() != requestCompanyId) return;
      setState(() => _pinnedProductIds = <String>{});
    }
  }

  Future<void> _persistPinnedProducts() async {
    final companyId = _activeCompanyId();
    if (companyId.isEmpty) return;
    final ids = _pinnedProductIds.toList(growable: false)..sort();
    await _pinnedProductsCache.writeMap(_pinnedProductsCacheKey, {
      'v': 1,
      'companyId': companyId,
      'productIds': ids,
      'updatedAt': DateTime.now().toUtc().toIso8601String(),
    });
  }

  void _togglePinnedProduct(ProductModel product) {
    final productId = product.id.trim();
    if (productId.isEmpty) return;
    setState(() {
      final next = Set<String>.of(_pinnedProductIds);
      if (!next.remove(productId)) {
        next.add(productId);
      }
      _pinnedProductIds = next;
    });
    unawaited(_persistPinnedProducts());
  }

  bool _belongsToActiveCompany(_DesktopTicketDraft ticket) {
    final companyId = _activeCompanyId();
    final ticketCompanyId = (ticket.companyId ?? '').trim();
    if (companyId.isEmpty) return false;
    return ticketCompanyId == companyId;
  }

  int _compareDesktopTickets(
    _DesktopTicketDraft left,
    _DesktopTicketDraft right,
  ) {
    final byDate = right.createdAt.compareTo(left.createdAt);
    if (byDate != 0) return byDate;
    return right.id.compareTo(left.id);
  }

  void _schedulePersistEditorDraft({bool immediate = false}) {
    if (_restoringEditorDraft) return;
    _persistEditorDraftTimer?.cancel();
    _persistEditorDraftTimer = null;

    if (immediate) {
      unawaited(_persistEditorDraft());
      return;
    }

    _persistEditorDraftTimer = Timer(const Duration(milliseconds: 450), () {
      _persistEditorDraftTimer = null;
      unawaited(_persistEditorDraft());
    });
  }

  Future<void> _persistEditorDraft() async {
    final companyId = _activeCompanyId();
    if (companyId.isEmpty) return;
    await _persistEditorDraftSnapshot(
      companyId: companyId,
      userId: _sessionUserId,
      activeId: _activeDesktopTicketId,
      tickets: ([..._desktopTickets]..sort(_compareDesktopTickets)),
      allowRemoteReplace: true,
      generation: _lifecycleGeneration,
    );
  }

  Future<void> _persistEditorDraftSnapshot({
    required String companyId,
    required String? userId,
    required String? activeId,
    required List<_DesktopTicketDraft> tickets,
    required bool allowRemoteReplace,
    int? generation,
  }) async {
    final normalizedCompanyId = companyId.trim();
    if (normalizedCompanyId.isEmpty) return;
    try {
      final ticketRows = <Map<String, dynamic>>[
        for (final ticket in tickets) ticket.toMap(),
        ..._tombstoneTicketRows(),
      ];
      final map = <String, dynamic>{
        'v': 3,
        'companyId': normalizedCompanyId,
        'activeId': activeId,
        'updatedAt': DateTime.now().toUtc().toIso8601String(),
        'tickets': ticketRows,
      };
      await _editorDraftCache.writeMap(
        _editorDraftCacheKeyForCompany(
          companyId: normalizedCompanyId,
          userId: userId,
        ),
        map,
      );
      if (!allowRemoteReplace) return;
      if (generation != null &&
          !_isCurrentTenantGeneration(
            companyId: normalizedCompanyId,
            generation: generation,
          )) {
        return;
      }
      // Fusión en el servidor: agrega y actualiza, pero nunca borra los
      // tickets que otro equipo tenga guardados.
      final merged = await _openTicketsRepository.merge(
        activeId: activeId,
        tickets: ticketRows,
      );
      if (merged != null) {
        _applyRemoteTicketState(merged, generation: generation);
      }
    } catch (_) {
      // Best-effort.
    }
  }

  List<Map<String, dynamic>> _tombstoneTicketRows() {
    final now = DateTime.now().toUtc();
    _ticketTombstones.removeWhere(
      (_, deletedAt) =>
          now.difference(deletedAt.toUtc()) > billingTicketTombstoneRetention,
    );
    return [
      for (final entry in _ticketTombstones.entries)
        <String, dynamic>{
          'id': entry.key,
          'deletedAt': entry.value.toUtc().toIso8601String(),
          'updatedAt': entry.value.toUtc().toIso8601String(),
        },
    ];
  }

  ({List<_DesktopTicketDraft> tickets, Map<String, DateTime> tombstones})
  _parseTicketSnapshotRows(Map<String, dynamic> snapshot) {
    final rawTickets = (snapshot['tickets'] as List?) ?? const [];
    final active = <_DesktopTicketDraft>[];
    final tombstones = <String, DateTime>{};
    for (final row in rawTickets.whereType<Map>()) {
      final map = row.cast<String, dynamic>();
      if (billingTicketIsTombstone(map)) {
        final id = billingTicketId(map);
        final deletedAt = billingTicketTime(map['deletedAt']);
        if (id != null && deletedAt != null) tombstones[id] = deletedAt;
        continue;
      }
      final ticket = _DesktopTicketDraft.fromMap(map);
      if (!_belongsToActiveCompany(ticket)) continue;
      active.add(ticket);
    }
    active.sort(_compareDesktopTickets);
    return (tickets: active, tombstones: tombstones);
  }

  /// Trae los tickets de otros equipos y los fusiona sin reemplazar la lista.
  Future<void> _refreshOpenTicketsFromServer() async {
    final companyId = _activeCompanyId();
    if (companyId.isEmpty || _restoringEditorDraft || _ticketRefreshInFlight || _finalizingCheckout) {
      return;
    }
    _ticketRefreshInFlight = true;
    final generation = _lifecycleGeneration;
    try {
      final remote = await ref
          .read(openSalesTicketsRepositoryProvider)
          .fetch();
      if (remote == null || !mounted) return;
      final remoteCompanyId = (remote['companyId'] ?? '').toString().trim();
      if (remoteCompanyId.isNotEmpty && remoteCompanyId != companyId) return;
      if (!_isCurrentTenantGeneration(
        companyId: companyId,
        generation: generation,
      )) {
        return;
      }
      _applyRemoteTicketState(remote, generation: generation);
    } catch (_) {
      // Best-effort: un refresco fallido no puede romper el POS.
    } finally {
      _ticketRefreshInFlight = false;
    }
  }

  /// Adopta un estado del servidor (o de la fusión) sin perder trabajo local.
  ///
  /// Solo reemplaza el editor si el ticket activo cambió de versión; si no, se
  /// conserva tal cual lo que el usuario está escribiendo.
  void _applyRemoteTicketState(
    Map<String, dynamic> remote, {
    int? generation,
  }) {
    if (!mounted || _finalizingCheckout) return;
    final companyId = _activeCompanyId();
    if (companyId.isEmpty) return;
    if (generation != null &&
        !_isCurrentTenantGeneration(
          companyId: companyId,
          generation: generation,
        )) {
      return;
    }
    // Una respuesta de otra empresa nunca se aplica a esta pantalla.
    final remoteCompanyId = (remote['companyId'] ?? '').toString().trim();
    if (remoteCompanyId.isNotEmpty && remoteCompanyId != companyId) return;
    final localSnapshot = <String, dynamic>{
      'activeId': _activeDesktopTicketId,
      'tickets': <Map<String, dynamic>>[
        for (final ticket in _desktopTickets) ticket.toMap(),
        ..._tombstoneTicketRows(),
      ],
    };
    final merged = mergeBillingDraftSnapshots(
      remote: remote,
      local: localSnapshot,
      companyId: companyId,
      retainLocalPristineTickets: true,
    );
    final parsed = _parseTicketSnapshotRows(merged);
    if (parsed.tickets.isEmpty) {
      // Empty/pristine snapshots do not authorize replacing an editor that is
      // still opening a quotation. Only an explicit deletion of its identity
      // can clear the live editor.
      if (!parsed.tombstones.containsKey(_activeDesktopTicketId)) return;
      // The final shared ticket can also be deleted remotely. Keep its
      // tombstone, but give the editor a new local empty ticket identity.
      parsed.tickets.add(_DesktopTicketDraft.empty(
        id: _newId(),
        title: 'Ticket 1',
        companyId: companyId,
        createdByUserId: _sessionUserId,
        createdByUserName: _sessionUserName,
      ));
    }
    final preferredActiveId = (merged['activeId'] ?? '').toString().trim();
    final nextActiveId = parsed.tickets.any(
      (ticket) => ticket.id == preferredActiveId,
    )
        ? preferredActiveId
        : parsed.tickets.first.id;
    final currentActiveId = _activeDesktopTicketId;
    final currentActive = currentActiveId == null
        ? null
        : _findDesktopTicket(currentActiveId);
    final nextActive = parsed.tickets.firstWhere(
      (ticket) => ticket.id == nextActiveId,
    );
    final activeVersionChanged =
        currentActive == null ||
        currentActive.id != nextActive.id ||
        jsonEncode(currentActive.toMap()) != jsonEncode(nextActive.toMap());
    final ticketsChanged =
        jsonEncode(_desktopTickets.map((ticket) => ticket.toMap()).toList()) !=
        jsonEncode(parsed.tickets.map((ticket) => ticket.toMap()).toList());
    final tombstonesChanged = !_sameTombstones(
      _ticketTombstones,
      parsed.tombstones,
    );
    if (!activeVersionChanged && !ticketsChanged && !tombstonesChanged) {
      return;
    }
    setState(() {
      _desktopTickets = parsed.tickets;
      _ticketTombstones
        ..clear()
        ..addAll(parsed.tombstones);
      _activeDesktopTicketId = nextActiveId;
      if (activeVersionChanged) {
        _replaceEditorStateFromDraft(nextActive);
        _syncEditorItemsFiscalWithLoadedProducts();
      }
      _writeActiveDesktopDraft();
    });
    unawaited(_persistLocalDraftCacheOnly());
  }

  bool _sameTombstones(
    Map<String, DateTime> left,
    Map<String, DateTime> right,
  ) {
    if (left.length != right.length) return false;
    for (final entry in left.entries) {
      final other = right[entry.key];
      if (other == null || other.toUtc() != entry.value.toUtc()) return false;
    }
    return true;
  }

  Future<void> _persistLocalDraftCacheOnly() async {
    final companyId = _activeCompanyId();
    if (companyId.isEmpty) return;
    await _persistEditorDraftSnapshot(
      companyId: companyId,
      userId: _sessionUserId,
      activeId: _activeDesktopTicketId,
      tickets: ([..._desktopTickets]..sort(_compareDesktopTickets)),
      allowRemoteReplace: false,
      generation: _lifecycleGeneration,
    );
  }

  Future<void> _restorePersistedEditorDraftIfAny() async {
    if (!mounted) return;
    final requestCompanyId = _activeCompanyId();
    if (requestCompanyId.isEmpty) return;
    final requestUserId = _sessionUserId;
    final requestGeneration = _lifecycleGeneration;
    _restoringEditorDraft = true;
    try {
      final remote = await ref.read(openSalesTicketsRepositoryProvider).fetch();
      if (!_isCurrentTenantGeneration(
        companyId: requestCompanyId,
        generation: requestGeneration,
      )) {
        if (mounted && _activeCompanyId().isNotEmpty) {
          _scheduleDesktopShellFooterPublish();
        }
        return;
      }
      final local = await _editorDraftCache.readMap(
        _editorDraftCacheKeyForCompany(
          companyId: requestCompanyId,
          userId: requestUserId,
        ),
      );
      // Una respuesta de otra empresa nunca se mezcla con este borrador.
      final remoteCompanyId = (remote?['companyId'] ?? '').toString().trim();
      final usableRemote =
          remote != null &&
              (remoteCompanyId.isEmpty ||
                  remoteCompanyId == requestCompanyId)
          ? remote
          : null;
      final cached = selectBillingDraftSnapshotForRestore(
        remote: usableRemote,
        local: local,
      );
      if (!_isCurrentTenantGeneration(
        companyId: requestCompanyId,
        generation: requestGeneration,
      )) {
        return;
      }
      if (cached == null) return;

      final parsed = _parseTicketSnapshotRows(cached);
      final tickets = parsed.tickets;

      if (tickets.isEmpty) return;

      final cachedActive = (cached['activeId'] ?? '').toString().trim();
      final activeId = tickets.any((t) => t.id == cachedActive)
          ? cachedActive
          : tickets.first.id;
      final activeTicket = tickets.firstWhere((t) => t.id == activeId);

      setState(() {
        _desktopTickets = tickets;
        _ticketTombstones
          ..clear()
          ..addAll(parsed.tombstones);
        _activeDesktopTicketId = activeId;
        _replaceEditorStateFromDraft(activeTicket);
        _syncEditorItemsFiscalWithLoadedProducts();
        _writeActiveDesktopDraft();
      });
      _applyClientPrefillFromRoute(force: true);
      unawaited(_applyQuotationPrefillFromRoute());
      if (identical(cached, local)) {
        _schedulePersistEditorDraft(immediate: true);
      }
      unawaited(_syncQuotationAi(triggerAi: false));
    } catch (_) {
      try {
        final cached = await _editorDraftCache.readMap(
          _editorDraftCacheKeyForCompany(
            companyId: requestCompanyId,
            userId: requestUserId,
          ),
        );
        if (!_isCurrentTenantGeneration(
              companyId: requestCompanyId,
              generation: requestGeneration,
            ) ||
            cached == null) {
          return;
        }
        final parsed = _parseTicketSnapshotRows(cached);
        final tickets = parsed.tickets;
        if (tickets.isEmpty) return;
        final activeId = tickets.first.id;
        setState(() {
          _desktopTickets = tickets;
          _ticketTombstones
            ..clear()
            ..addAll(parsed.tombstones);
          _activeDesktopTicketId = activeId;
          _replaceEditorStateFromDraft(tickets.first);
          _syncEditorItemsFiscalWithLoadedProducts();
          _writeActiveDesktopDraft();
        });
        unawaited(_applyQuotationPrefillFromRoute());
      } catch (_) {
        // Ignore invalid cache entries.
      }
    } finally {
      if (mounted && _lifecycleGeneration == requestGeneration) {
        _restoringEditorDraft = false;
        _applyPendingRecoveryDraft();
      }
    }
  }

  Future<void> _loadProducts({
    bool forceRemote = false,
    bool silent = false,
  }) async {
    final requestCompanyId = _activeCompanyId();
    if (requestCompanyId.isEmpty) return;
    final requestGeneration = _lifecycleGeneration;
    if (silent && forceRemote && _remoteRefreshInFlight) return;
    if (silent &&
        forceRemote &&
        _productos.isNotEmpty &&
        _lastSuccessfulRemoteSyncAt != null &&
        DateTime.now().difference(_lastSuccessfulRemoteSyncAt!) <
            _silentRefreshMinInterval) {
      return;
    }
    if (silent && forceRemote) {
      _remoteRefreshInFlight = true;
    }

    await _seedProductsFromLocalSources(
      companyId: requestCompanyId,
      generation: requestGeneration,
    );
    if (!_isCurrentTenantGeneration(
      companyId: requestCompanyId,
      generation: requestGeneration,
    )) {
      return;
    }

    if (!silent &&
        _productSearch.snapshot.items.isEmpty &&
        _productos.isEmpty) {
      setState(() {
        _loadingProducts = true;
        _error = null;
      });
    }

    try {
      if (forceRemote) {
        if (!silent || _productSearch.snapshot.page <= 1) {
          await _productSearch.refresh();
        }
      } else {
        await _productSearch.loadInitial();
      }
      if (!_isCurrentTenantGeneration(
        companyId: requestCompanyId,
        generation: requestGeneration,
      )) {
        return;
      }
      final syncedAt = DateTime.now();
      final searchError = _productSearch.snapshot.error;
      if (searchError == null) {
        if (_loadingProducts || _error != null) {
          setState(() {
            _loadingProducts = false;
            _error = null;
          });
        }
        unawaited(_syncQuotationAi(triggerAi: false));
        _lastSuccessfulRemoteSyncAt = syncedAt;
      } else if (!silent) {
        setState(() {
          _loadingProducts = false;
          _error = userSafeErrorMessage(
            searchError,
            fallback: 'No se pudieron cargar los productos.',
          );
        });
      }
    } catch (e) {
      if (!_isCurrentTenantGeneration(
        companyId: requestCompanyId,
        generation: requestGeneration,
      )) {
        return;
      }
      if (silent) return;
      setState(() {
        _loadingProducts = false;
        _error = userSafeErrorMessage(
          e,
          fallback: 'No se pudieron cargar los productos.',
        );
      });
    } finally {
      if (silent && forceRemote) {
        _remoteRefreshInFlight = false;
      }
    }
  }

  Future<void> _seedProductsFromLocalSources({
    required String companyId,
    required int generation,
  }) async {
    final requestCompanyId = companyId.trim();
    if (requestCompanyId.isEmpty) return;

    final controllerRows = ref.read(catalogControllerProvider).items;
    if (controllerRows.isNotEmpty) {
      _applyLocalProductsSnapshot(
        controllerRows,
        companyId: requestCompanyId,
        generation: generation,
      );
    }

    final cached = await ref
        .read(catalogRepositoryProvider)
        .getCachedProducts();
    if (cached.isEmpty) return;
    _applyLocalProductsSnapshot(
      cached,
      companyId: requestCompanyId,
      generation: generation,
    );
  }

  void _applyLocalProductsSnapshot(
    List<ProductModel> rows, {
    required String companyId,
    required int generation,
  }) {
    if (rows.isEmpty ||
        !mounted ||
        !_isCurrentTenantGeneration(
          companyId: companyId,
          generation: generation,
        )) {
      return;
    }
    final syncedRows = applyCatalogSyncVersion(
      rows,
      buildCatalogSyncVersion(rows),
    );
    if (areCatalogProductsEquivalent(_productos, syncedRows) &&
        !_loadingProducts &&
        _error == null) {
      return;
    }
    setState(() {
      _productos = syncedRows;
      _loadingProducts = false;
      _error = null;
    });
    Future<void>.microtask(
      () => FulltechImageCacheManager.warmImageUrls(
        syncedRows.map((item) => item.displayFotoUrl),
      ),
    );
  }

  Future<void> _bootstrapCatalog() async {
    await _loadProducts();
    if (!mounted) return;
    await _loadServerCategories();
  }

  Future<void> _loadServerCategories() async {
    if (_loadingServerCategories) return;
    _loadingServerCategories = true;
    try {
      final counts = await ref
          .read(catalogRepositoryProvider)
          .fetchProductCategories();
      if (!mounted) return;
      setState(() => _serverCategoryCounts = counts);
    } catch (_) {
      // Offline: el selector conserva las categorías vistas/locales.
    } finally {
      _loadingServerCategories = false;
    }
  }

  void _persistCatalogUiState() {}

  Future<void> _disposeControllersSafely(
    Iterable<TextEditingController> controllers,
  ) async {
    await WidgetsBinding.instance.endOfFrame;
    for (final controller in controllers) {
      controller.dispose();
    }
  }

  List<String> get _categories {
    return _catalogCategories(ref.read(inventoryCategoriesProvider).items);
  }

  List<String> _catalogCategories(
    List<InventoryCategoryModel> managedCategories,
  ) {
    final byKey = <String, String>{};
    void addCategory(String value) {
      final label = value.trim();
      if (label.isEmpty) return;
      byKey.putIfAbsent(label.toLowerCase(), () => label);
    }

    for (final product in _productos) {
      addCategory(product.categoriaLabel);
    }
    for (final category in _serverCategoryCounts.keys) {
      addCategory(category);
    }
    for (final category in managedCategories) {
      addCategory(category.name);
    }
    final unique = byKey.values.toList();
    unique.sort((left, right) => left.compareTo(right));
    return unique;
  }

  bool get _hasCategoryFilter => _selectedCategories.isNotEmpty;

  bool _setEquals(Set<String> left, Set<String> right) {
    if (left.length != right.length) return false;
    for (final value in left) {
      if (!right.contains(value)) return false;
    }
    return true;
  }

  String? get _selectedCategoryLabel {
    if (_selectedCategories.isEmpty) return null;
    return _selectedCategories.join(', ');
  }

  List<ProductModel> get _visibleProducts {
    final snapshot = _productSearch.snapshot;
    final snapshotItems = snapshot.items;
    final shouldUseStableLocalSnapshot =
        snapshotItems.isEmpty &&
        _productos.isNotEmpty &&
        (snapshot.isOffline ||
            snapshot.error != null ||
            snapshot.isInitialLoading ||
            snapshot.isRefreshing);
    final source = shouldUseStableLocalSnapshot
        ? filterProductSnapshot(
            _productos,
            query: snapshot.query,
            categories: _selectedCategories.toList(growable: false),
          )
        : snapshotItems;
    return sortBillingProductsWithPinnedFirst(source, _pinnedProductIds);
  }

  bool get _companyInventoryEnabled =>
      ref.read(companySettingsProvider).valueOrNull?.inventoryEnabled == true;

  bool _productUsesPhysicalInventory(ProductModel? product) {
    return product != null &&
        shouldShowBillingStockState(
          companyInventoryEnabled: _companyInventoryEnabled,
          product: product,
        );
  }

  ProductModel? _findProductByExactCode(
    Iterable<ProductModel> products,
    String rawCode,
  ) {
    final code = rawCode.trim();
    if (code.isEmpty) return null;
    for (final product in products) {
      if (!product.activo) continue;
      final productCode = (product.codigo ?? '').trim();
      if (productCode.isNotEmpty && productCode == code) return product;
    }
    return null;
  }

  Future<ProductModel?> _resolveProductByBarcode(String rawCode) async {
    final code = rawCode.trim();
    if (code.isEmpty) return null;

    if (!_productSearch.snapshot.isOffline) {
      final remoteMatch = await _productSearch.findByCode(code);
      if (remoteMatch != null) return remoteMatch;
      if (!mounted) return null;
    }

    return _findProductByExactCode(_visibleProducts, code) ??
        _findProductByExactCode(_productos, code);
  }

  Future<_BarcodeScanResult> _handleScannedBarcode(String rawCode) async {
    final code = rawCode.trim();
    if (code.isEmpty) {
      return const _BarcodeScanResult.ignored();
    }

    try {
      final product = await _resolveProductByBarcode(code);
      if (product == null) {
        return _BarcodeScanResult.notFound(code);
      }

      if (!mounted) {
        return const _BarcodeScanResult.ignored();
      }
      _addProduct(product);
      await HapticFeedback.lightImpact();
      return _BarcodeScanResult.added(product.nombre);
    } catch (_) {
      return _BarcodeScanResult.error(code);
    }
  }

  Future<void> _openBarcodeScanner() async {
    if (_openingBarcodeScanner) return;
    _openingBarcodeScanner = true;
    try {
      if (kIsWeb ||
          !(defaultTargetPlatform == TargetPlatform.android ||
              defaultTargetPlatform == TargetPlatform.iOS)) {
        _showSalesNotice(
          title: 'Scanner no disponible',
          message:
              'El scanner con cámara está disponible en teléfonos Android o iPhone.',
          icon: Icons.qr_code_scanner_rounded,
          accent: const Color(0xFFF59E0B),
        );
        return;
      }

      FocusScope.of(context).unfocus();
      await Navigator.of(context).push<void>(
        MaterialPageRoute(
          fullscreenDialog: true,
          builder: (_) =>
              _MobileBarcodeScannerPage(onBarcode: _handleScannedBarcode),
        ),
      );
    } finally {
      _openingBarcodeScanner = false;
    }
  }

  Future<void> _submitSearchAndAddFirstVisibleProduct() async {
    final query = _searchCtrl.text.trim();
    if (query.isNotEmpty && !_productSearch.snapshot.isOffline) {
      final product = await _productSearch.findByCode(query);
      if (!mounted) return;
      if (product != null) {
        _addProduct(product);
        _searchCtrl.clear();
        _commitEditorChange(() {});
        return;
      }
    }

    final visible = _visibleProducts;
    if (visible.isEmpty) {
      return;
    }
    _addProduct(visible.first);
    _searchCtrl.clear();
    _commitEditorChange(() {});
  }

  bool get _billingShortcutsEnabled {
    if (kIsWeb) return false;
    return defaultTargetPlatform == TargetPlatform.windows;
  }

  bool get _isTextInputFocused {
    final context = FocusManager.instance.primaryFocus?.context;
    if (context == null) return false;
    if (context.widget is EditableText) return true;
    return context.findAncestorWidgetOfExactType<EditableText>() != null;
  }

  bool _canRunBillingShortcut() {
    if (!_billingShortcutsEnabled) return false;
    if (!mounted) return false;
    if (_isTextInputFocused) return false;
    return true;
  }

  bool _canRunBillingFunctionKeyShortcut() {
    final enabled = canRunBillingFunctionKeyShortcut(
      shortcutsEnabled: _billingShortcutsEnabled,
      textInputFocused: _isTextInputFocused,
    );
    if (!enabled) return false;
    return mounted;
  }

  int? get _validDesktopSelectedCartIndex {
    final index = _desktopSelectedCartIndex;
    if (index == null || index < 0 || index >= _items.length) return null;
    return index;
  }

  void _requestDesktopSearchFocus() {
    if (!_billingShortcutsEnabled || !mounted) return;
    _desktopSearchFocusNode.requestFocus();
  }

  Future<void> _openCheckoutDialogFromShortcut() async {
    if (!_canRunBillingFunctionKeyShortcut()) return;
    if (_shortcutCheckoutOpening) return;
    _shortcutCheckoutOpening = true;
    try {
      await _openCheckoutDialog();
    } finally {
      _shortcutCheckoutOpening = false;
    }
  }

  void _handleBillingShortcutEscape() {
    if (!_billingShortcutsEnabled || !mounted) return;
    if (_isTextInputFocused) {
      FocusManager.instance.primaryFocus?.unfocus();
      return;
    }
    if (_showDesktopCalculator ||
        _showDesktopManualItemForm ||
        _desktopSelectedCartIndex != null) {
      setState(() {
        _showDesktopCalculator = false;
        _showDesktopManualItemForm = false;
        _desktopManualEditIndex = null;
        _desktopSelectedCartIndex = null;
      });
    }
  }

  void _removeSelectedCartLineFromShortcut() {
    if (!_canRunBillingShortcut()) return;
    final index = _validDesktopSelectedCartIndex;
    if (index == null) return;
    _commitEditorChange(() {
      _items.removeAt(index);
      if (_items.isEmpty) {
        _desktopSelectedCartIndex = null;
      } else if (index >= _items.length) {
        _desktopSelectedCartIndex = _items.length - 1;
      }
    });
    unawaited(_repriceCartForWholesale());
  }

  void _adjustSelectedCartLineFromShortcut(double delta) {
    if (!_canRunBillingShortcut()) return;
    final index = _validDesktopSelectedCartIndex;
    if (index == null) return;
    _setQty(index, _items[index].qty + delta);
    if (_items.isEmpty || index >= _items.length) {
      _desktopSelectedCartIndex = null;
    }
  }

  void _submitSearchFromShortcut() {
    if (!_billingShortcutsEnabled || !_desktopSearchFocusNode.hasFocus) return;
    unawaited(_submitSearchAndAddFirstVisibleProduct());
  }

  Map<ShortcutActivator, VoidCallback> _windowsBillingShortcutBindings() {
    if (!_billingShortcutsEnabled) {
      return const <ShortcutActivator, VoidCallback>{};
    }
    return <ShortcutActivator, VoidCallback>{
      const SingleActivator(LogicalKeyboardKey.f1): () =>
          unawaited(_openCheckoutDialogFromShortcut()),
      const SingleActivator(LogicalKeyboardKey.f2): _requestDesktopSearchFocus,
      const SingleActivator(LogicalKeyboardKey.f3): () {
        if (_canRunBillingFunctionKeyShortcut()) {
          unawaited(_openClientDialog());
        }
      },
      const SingleActivator(LogicalKeyboardKey.f4): () {
        if (_canRunBillingFunctionKeyShortcut()) {
          unawaited(_openExternalItemDialog());
        }
      },
      const SingleActivator(LogicalKeyboardKey.f5): () {
        if (_canRunBillingFunctionKeyShortcut()) _createNewDesktopTicket();
      },
      const SingleActivator(LogicalKeyboardKey.f6): () {
        if (_canRunBillingFunctionKeyShortcut()) {
          unawaited(_openRecentSalesPanel());
        }
      },
      const SingleActivator(LogicalKeyboardKey.escape):
          _handleBillingShortcutEscape,
      const SingleActivator(LogicalKeyboardKey.delete):
          _removeSelectedCartLineFromShortcut,
      const SingleActivator(LogicalKeyboardKey.equal): () =>
          _adjustSelectedCartLineFromShortcut(1),
      const SingleActivator(LogicalKeyboardKey.add): () =>
          _adjustSelectedCartLineFromShortcut(1),
      const SingleActivator(LogicalKeyboardKey.numpadAdd): () =>
          _adjustSelectedCartLineFromShortcut(1),
      const SingleActivator(LogicalKeyboardKey.minus): () =>
          _adjustSelectedCartLineFromShortcut(-1),
      const SingleActivator(LogicalKeyboardKey.numpadSubtract): () =>
          _adjustSelectedCartLineFromShortcut(-1),
      const SingleActivator(LogicalKeyboardKey.enter):
          _submitSearchFromShortcut,
      const SingleActivator(LogicalKeyboardKey.numpadEnter):
          _submitSearchFromShortcut,
    };
  }

  ProductTaxUiConfig? get _currentTaxConfig => _taxConfigCache;

  ProductCartTaxSummary get _currentCartTaxSummary {
    final config = _currentTaxConfig;
    final settings = config?.settings;
    final taxEnabled = settings?.taxEnabled == true;
    final defaultRate = config?.defaultRate ?? settings?.defaultTaxRate ?? 0.18;
    final pricesIncludeTax = settings?.pricesIncludeTax ?? true;

    return ProductTaxPreviewCalculator.calculateCart(
      lines: [
        for (final item in _items)
          ProductCartTaxLineInput(
            price: item.unitPrice,
            quantity: item.qty,
            taxTreatment: item.taxTreatment,
            taxRate: item.effectiveTaxRate,
            taxPriceMode: item.taxPriceMode,
          ),
      ],
      companyTaxEnabled: taxEnabled,
      companyPricesIncludeTax: pricesIncludeTax,
      companyDefaultTaxRate: defaultRate,
      globalDiscountAmount: _effectiveGeneralDiscountAmount,
    );
  }

  List<CotizacionItem> get _editableCartPresentationItems {
    final summary = _currentCartTaxSummary;
    return [
      for (var index = 0; index < _items.length; index++)
        _items[index].copyWith(
          lineTotalSnapshot: summary.lines[index].preview.finalAmount,
        ),
    ];
  }

  _QuoteTaxSummary get _quoteTaxSummary {
    final summary = _currentCartTaxSummary;
    final config = _currentTaxConfig;
    return _QuoteTaxSummary(
      taxEnabled: summary.taxEnabled,
      taxableBase: summary.taxableBase,
      taxAmount: summary.taxAmount,
      exemptAmount: summary.exemptAmount,
      total: summary.total,
      defaultRate: config?.defaultRate ?? config?.settings.defaultTaxRate ?? 0.18,
    );
  }

  bool get _quoteTaxEnabled => _quoteTaxSummary.taxEnabled;

  // ── Comprobante electrónico en el cobro ───────────────────────────────────

  /// La empresa factura electrónicamente. Se lee de la configuración de
  /// empresa que esta pantalla ya carga, no de las capacidades: así un cajero
  /// sin permiso de administración no cae en un cobro sin comprobante.
  bool get _ecfActive =>
      ref.read(companySettingsProvider).valueOrNull?.ecfEnabled == true;

  EcfCapabilities? get _ecfCaps =>
      _ecfCapabilitiesCache ?? ref.read(ecfCapabilitiesProvider).valueOrNull;

  /// Tipos que se pueden ofrecer con la numeración autorizada de hoy.
  List<EcfPosFiscalMode> get _ecfModes =>
      ecfPosCheckoutModesFromCapabilities(_ecfCaps);

  /// El receptor solo cuenta si hay un cliente seleccionado: el nombre fiscal
  /// puede haber quedado de un cliente anterior.
  String? get _ecfBuyerTaxId =>
      (_selectedClientId ?? '').trim().isEmpty ? null : _fiscalCustomerTaxId;

  String? get _ecfBuyerName =>
      (_selectedClientId ?? '').trim().isEmpty ? null : _fiscalCustomerName;

  /// Selector del comprobante dentro del carrito.
  ///
  /// Si la empresa factura electrónicamente pero el servidor no devuelve tipos
  /// con numeración asignable, se dice en el propio carrito en lugar de dejar
  /// un hueco vacío: un espacio en blanco no explica nada y el cobro se bloquea
  /// igualmente.
  Widget _buildCartEcfSelector() {
    final modes = _ecfModes;
    if (modes.isEmpty) {
      return Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: const Color(0xFFFFF7E8),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: const Color(0xFFFFDFA8)),
        ),
        child: const Text(
          'Comprobante electrónico no disponible: revisa la numeración '
          'autorizada por la DGII antes de cobrar.',
          style: TextStyle(
            fontSize: 11.5,
            height: 1.35,
            color: Color(0xFF8A5A00),
          ),
        ),
      );
    }
    return EcfPosFiscalSelector(
      embedded: true,
      modes: modes,
      selected: _ecfModeForCheckout(),
      missingBuyer:
          _ecfModeForCheckout() == EcfPosFiscalMode.e31 &&
          !ecfBuyerIdentityComplete(_ecfBuyerTaxId, _ecfBuyerName),
      compact: true,
      onSelected: _selectEcfModeInCart,
    );
  }

  void _selectEcfModeInCart(EcfPosFiscalMode mode) {
    setState(() {
      _ecfModeChosenByUser = true;
      _selectedEcfMode = mode;
    });
    _schedulePersistEditorDraft();
  }

  /// Comprobante propuesto para este cobro.
  ///
  /// Respeta lo que el vendedor ya eligió y, si no eligió nada, deduce E31
  /// cuando el cliente tiene RNC/Cédula y nombre, o E32 en su defecto. Si no
  /// hay ninguno disponible devuelve `null` y el cobro se detiene: antes que
  /// inventar un comprobante, no se cobra.
  EcfPosFiscalMode? _ecfModeForCheckout() {
    final modes = _ecfModes;
    if (modes.isEmpty) return null;
    return ecfResolvePreselection(
      current: _selectedEcfMode,
      chosenByUser: _ecfModeChosenByUser,
      available: modes,
      clientTaxId: _ecfBuyerTaxId,
      clientLegalName: _ecfBuyerName,
    );
  }

  /// El comprobante fiscal electrónico (E31/E32) se decide al FACTURAR la
  /// venta, no al cotizar. El motor NCF tradicional se retiró, así que una
  /// cotización ya no selecciona talonario y este flujo queda apagado.
  bool get _fiscalFlowEnabled => false;

  /// Tipo de comprobante fiscal EFECTIVO del ticket. Si la empresa tiene
  /// impuestos/comprobantes OFF (Utilizar impuestos = OFF), el ticket se
  /// comporta SIEMPRE como Normal: se ignora y se limpia cualquier estado
  /// fiscal obsoleto del draft, y NO se reserva ni consume NCF al cobrar.
  String get _effectiveFiscalVoucherType {
    if (!_fiscalFlowEnabled) return '';
    return _fiscalVoucherType.trim().toUpperCase();
  }

  double get _subtotal {
    final summary = _quoteTaxSummary;
    if (!summary.taxEnabled) {
      return _subtotalAfterLineDiscount;
    }
    return _subtotalAfterLineDiscount;
  }

  double get _subtotalBeforeDiscount => _items.fold(
    0,
    (sum, item) => sum + ProductTaxPreviewCalculator.lineAmount(item.effectiveOriginalUnitPrice, item.qty),
  );
  double get _lineDiscountAmount =>
      _items.fold(0, (sum, item) => sum + item.discountAmount);
  double get _subtotalAfterLineDiscount =>
      ProductTaxPreviewCalculator.calculateCart(
        lines: [for (final item in _items) ProductCartTaxLineInput(price: item.unitPrice, quantity: item.qty)],
        companyTaxEnabled: false, companyPricesIncludeTax: false, companyDefaultTaxRate: 0,
      ).total;
  double get _grossTotalBeforeGeneralDiscount =>
      _roundCurrency(_subtotalAfterLineDiscount + _quoteTaxSummary.taxAmount);
  double get _effectiveGeneralDiscountAmount {
    final maxDiscount = _subtotalAfterLineDiscount;
    if (_generalDiscountAmount <= 0) return 0;
    return _generalDiscountAmount > maxDiscount
        ? maxDiscount
        : _generalDiscountAmount;
  }

  double get _discountAmount =>
      _lineDiscountAmount + _effectiveGeneralDiscountAmount;
  double get _taxAmount => _quoteTaxSummary.taxAmount;
  bool get _shouldShowItbis => shouldShowBillingItbis(
    taxEnabled: _quoteTaxEnabled,
    taxAmount: _taxAmount,
  );
  double get _totalCost =>
      _items.fold(0, (sum, item) => sum + item.subtotalCost);
  double get _total => _quoteTaxSummary.total;
  double get _netRevenueForProfit => _roundCurrency(
    _quoteTaxSummary.taxableBase + _quoteTaxSummary.exemptAmount,
  );
  double get _utilityAmount =>
      _roundCurrency(_netRevenueForProfit - _totalCost);

  String _money(double value) => formatRdCurrencyAccounting(value);

  double _roundCurrency(double value) => double.parse(value.toStringAsFixed(2));

  double _roundUnitPrice(double value) =>
      ProductTaxPreviewCalculator.roundUnitPrice(value);

  bool get _measurementUnitsEnabled =>
      ref.read(companySettingsProvider).valueOrNull?.measurementUnitsEnabled ==
      true;

  Future<List<UnitOfMeasureModel>> _loadQuickSaleUnitOptions() async {
    if (!_measurementUnitsEnabled) return const [UnitOfMeasureModel.unit];
    if (_quickSaleUnitsLoaded) return _quickSaleUnitOptions;
    if (_quickSaleUnitsLoading) return _quickSaleUnitOptions;
    _quickSaleUnitsLoading = true;
    try {
      final loaded = await ref
          .read(catalogRepositoryProvider)
          .fetchUnitOfMeasures();
      final units = loaded.isEmpty ? const [UnitOfMeasureModel.unit] : loaded;
      if (!mounted) return units;
      final hasCanonicalUnit = units.any(
        (unit) => unit.id == UnitOfMeasureModel.unit.id,
      );
      setState(() {
        _quickSaleUnitOptions = hasCanonicalUnit
            ? units
            : [UnitOfMeasureModel.unit, ...units];
        _quickSaleUnitsLoaded = true;
        _quickSaleUnitsLoading = false;
      });
      return _quickSaleUnitOptions;
    } catch (_) {
      if (mounted) {
        setState(() {
          _quickSaleUnitOptions = const [UnitOfMeasureModel.unit];
          _quickSaleUnitsLoaded = true;
          _quickSaleUnitsLoading = false;
        });
      } else {
        _quickSaleUnitsLoading = false;
      }
      return const [UnitOfMeasureModel.unit];
    }
  }

  UnitOfMeasureModel _quickSaleInitialUnit(CotizacionItem? editingItem) {
    if (!_measurementUnitsEnabled) return UnitOfMeasureModel.unit;
    return editingItem?.unitSnapshot ?? UnitOfMeasureModel.unit;
  }

  List<SaleDraftItem> _buildCheckoutSaleItems() {
    return [for (final item in _items) _saleDraftItemFromBillingItem(item)];
  }

  SaleDraftItem _saleDraftItemFromBillingItem(CotizacionItem item) {
    final official = item.isExternal
        ? null
        : _findOfficialProduct(item.productId);
    return SaleDraftItem(
      manualItemType: item.manualItemType,
      product: official,
      productId: item.isExternal ? null : item.productId,
      productSource: item.productSource ?? official?.productSource,
      sourceProductId: item.sourceProductId ?? official?.sourceProductId,
      name: item.nombre,
      imageUrl: item.imageUrl,
      isExternal: item.isExternal,
      qty: item.qty,
      priceSoldUnit: _roundUnitPrice(item.unitPrice),
      manualUnitPriceOverride: item.manualUnitPriceOverride,
      originalUnitPrice: item.originalUnitPrice,
      costUnitSnapshot: item.tracedCostUnit ?? 0,
      unitCodeSnapshot: item.unitSnapshot.code,
      unitNameSnapshot: item.unitSnapshot.name,
      unitSymbolSnapshot: item.unitSnapshot.symbol,
      unitPrecisionSnapshot: item.unitSnapshot.precision,
      taxTreatment: item.taxTreatment,
      taxRate: item.effectiveTaxRate,
      taxPriceMode: item.taxPriceMode,
    );
  }

  String _newId() => DateTime.now().microsecondsSinceEpoch.toString();

  _DesktopTicketDraft _snapshotCurrentDesktopDraft({
    required String id,
    required String title,
    _DesktopTicketDraft? base,
    bool? includeItbis,
    bool touchUpdatedAt = false,
  }) {
    final created = base?.createdAt ?? DateTime.now();
    return _DesktopTicketDraft(
      id: id,
      title: title,
      createdAt: created,
      updatedAt: touchUpdatedAt
          ? DateTime.now().toUtc()
          : (base?.updatedAt ?? created),
      companyId:
          base?.companyId ??
          (_sessionCompanyId.isEmpty ? null : _sessionCompanyId),
      createdByUserId: base?.createdByUserId ?? _sessionUserId,
      createdByUserName: base?.createdByUserName ?? _sessionUserName,
      items: _items.map((item) => item.copyWith()).toList(),
      selectedClientId: _selectedClientId,
      selectedClientName: _selectedClientName,
      selectedClientPhone: _selectedClientPhone,
      manualPriceListId: _effectiveManualPriceListId,
      note: _note,
      includeItbis: includeItbis ?? _quoteTaxEnabled,
      // Persiste el tipo EFECTIVO: si impuestos/comprobantes están OFF, se
      // guarda como Normal y no se conserva estado fiscal obsoleto en el draft.
      fiscalVoucherType: _effectiveFiscalVoucherType,
      fiscalVoucherNumber: '',
      fiscalVoucherDueDate: null,
      fiscalCustomerTaxId: _fiscalCustomerTaxId,
      fiscalCustomerName: _fiscalCustomerName,
      globalDiscountAmount: _generalDiscountAmount,
      editingId: _editingId,
      editingCreatedAt: _editingCreatedAt,
      selectedCategories: _selectedCategories.toList(growable: false),
      searchQuery: _searchCtrl.text,
      ecfMode: _selectedEcfMode?.code,
      ecfModeChosenByUser: _ecfModeChosenByUser,
      ecfSequenceDueDate: _ecfSequenceDueDate,
    );
  }

  _DesktopTicketDraft? _findDesktopTicket(String? id) {
    if (id == null) return null;
    for (final ticket in _desktopTickets) {
      if (ticket.id == id) return ticket;
    }
    return null;
  }

  void _writeActiveDesktopDraft({
    bool readTaxProvider = true,
    bool touchUpdatedAt = false,
  }) {
    final activeId = _activeDesktopTicketId;
    if (activeId == null || _desktopTickets.isEmpty) return;
    final index = _desktopTickets.indexWhere((ticket) => ticket.id == activeId);
    if (index < 0) return;
    final current = _desktopTickets[index];
    _desktopTickets[index] = _snapshotCurrentDesktopDraft(
      id: current.id,
      title: current.title,
      base: current,
      includeItbis: readTaxProvider ? null : current.includeItbis,
      touchUpdatedAt: touchUpdatedAt,
    );
  }

  void _replaceEditorStateFromDraft(_DesktopTicketDraft draft) {
    _selectedEcfMode = ecfPosFiscalModeFromCode(draft.ecfMode);
    _ecfModeChosenByUser = draft.ecfModeChosenByUser;
    _ecfSequenceDueDate = draft.ecfSequenceDueDate;
    ++_wholesalePricingRequest;
    _wholesalePricingBusy = false;
    _manualPriceListId = draft.manualPriceListId;
    _items
      ..clear()
      ..addAll(draft.items.map((item) => item.copyWith()));
    _selectedClientId = draft.selectedClientId;
    _selectedClientName = draft.selectedClientName;
    _selectedClientPhone = draft.selectedClientPhone;
    _note = draft.note;
    _fiscalCustomerTaxId = draft.fiscalCustomerTaxId;
    _fiscalCustomerName = draft.fiscalCustomerName;
    // Fuente de verdad = configuración de empresa. Si la empresa tiene
    // impuestos/comprobantes OFF, un draft fiscal obsoleto (B01) se limpia:
    // el ticket queda como venta Normal (sin NCF ni RNC fiscal obligatorio).
    _fiscalVoucherType = _fiscalFlowEnabled
        ? draft.fiscalVoucherType.trim().toUpperCase()
        : '';
    _generalDiscountAmount = draft.globalDiscountAmount;
    _editingId = draft.editingId;
    _editingCreatedAt = draft.editingCreatedAt;
    _selectedCategories
      ..clear()
      ..addAll(draft.selectedCategories);
    _searchCtrl.text = draft.searchQuery;
    _rememberWholesalePricingContext();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _applyProductCategoryFilter();
    });
  }

  void _resetEditorState() {
    ++_wholesalePricingRequest;
    _items.clear();
    _searchCtrl.clear();
    _selectedCategories.clear();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _applyProductCategoryFilter();
    });
    _selectedClientId = null;
    _selectedClientName = 'Sin cliente';
    _selectedClientPhone = null;
    _manualPriceListId = null;
    _wholesalePricingBusy = false;
    _note = '';
    _fiscalCustomerTaxId = '';
    _fiscalCustomerName = '';
    _fiscalVoucherType = '';
    _generalDiscountAmount = 0;
    // El comprobante electrónico pertenece al ticket, no a la sesión: al cerrar
    // o cancelar la venta se vuelve a proponer según el cliente del próximo.
    _selectedEcfMode = null;
    _ecfModeChosenByUser = false;
    _ecfSequenceDueDate = null;
    _editingId = null;
    _editingCreatedAt = null;
    _rememberWholesalePricingContext();
  }

  Future<void> _confirmAndClearSale() async {
    if (_items.isEmpty) {
      _commitEditorChange(_resetEditorState);
      return;
    }
    final confirmed = await FullTechConfirmDialog.show(
      context,
      title: 'Cancelar venta',
      message:
          'Los productos serán eliminados de la venta actual.\n¿Desea continuar?',
      confirmText: 'Aceptar',
      cancelText: 'Cancelar',
      icon: Icons.delete_sweep_outlined,
      iconColor: const Color(0xFF1957E6),
      isDestructive: false,
    );
    if (confirmed != true || !mounted) return;
    _commitEditorChange(_resetEditorState);
  }

  bool get _hasEditorContent {
    return _items.isNotEmpty ||
        _searchCtrl.text.trim().isNotEmpty ||
        (_selectedClientId ?? '').trim().isNotEmpty ||
        _selectedClientName.trim() != 'Sin cliente' ||
        (_selectedClientPhone ?? '').trim().isNotEmpty ||
        _note.trim().isNotEmpty ||
        _fiscalCustomerTaxId.trim().isNotEmpty ||
        _fiscalCustomerName.trim().isNotEmpty ||
        _effectiveFiscalVoucherType.trim().isNotEmpty ||
        _generalDiscountAmount != 0 ||
        (_editingId ?? '').trim().isNotEmpty ||
        _selectedCategories.isNotEmpty;
  }

  bool get _hasFiscalVoucherReady {
    return _fiscalVoucherValidationMessage == null;
  }

  /// Ya no hay comprobante NCF que validar: la cotización no emite documento
  /// fiscal. Se conserva el getter para no cambiar el contrato de la pantalla.
  String? get _fiscalVoucherValidationMessage => null;

  String get _fiscalInvoiceLabel {
    final type = _effectiveFiscalVoucherType;
    return type.isEmpty ? 'Factura normal' : 'Fiscal · $type';
  }

  /// Ningún comprobante de cotización exige hoy identificación fiscal del
  /// cliente: el e-CF se emite al facturar y allí se valida el receptor.
  bool get _activeTicketRequiresFiscalCustomer => false;

  Future<bool> _ensurePosActionPermission(
    AppPermission permission,
    String reason,
  ) {
    return ensureAdminAuthorization(
      context,
      ref,
      permission: permission,
      reason: reason,
    );
  }

  Future<bool> _ensureFiscalInvoicePermission() {
    return _ensurePosActionPermission(
      AppPermission.createFiscalInvoices,
      'Completar datos fiscales de la cotización',
    );
  }

  Future<bool> _ensureDiscountPermission({bool retainForDocument = false}) async {
    final user = ref.read(authStateProvider).user;
    if (user == null) return false;
    if (user.appRole == AppRole.admin ||
        hasUserPermission(user, AppPermission.applyDiscounts)) {
      return true;
    }
    final authorization = ref.read(adminAuthorizationProvider.notifier);
    if (retainForDocument && authorization.hasActionAuthorizationFor('applyDiscounts')) {
      return true;
    }
    final allowed = await ensureAdminAuthorization(
      context,
      ref,
      permission: AppPermission.applyDiscounts,
      forceAdminAuthorization: true,
      reason: 'Aplicar descuento a la venta',
    );
    if (allowed && mounted && !retainForDocument) {
      ref
          .read(adminAuthorizationProvider.notifier)
          .consumeActionAuthorization(permissionName: 'applyDiscounts');
    }
    return allowed;
  }

  bool get _hasPersistentDiscountPermission {
    final user = ref.read(authStateProvider).user;
    return user != null && (user.appRole == AppRole.admin ||
        hasUserPermission(user, AppPermission.applyDiscounts));
  }

  bool get _needsDocumentDiscountAuthorization =>
      _items.any((item) => item.manualUnitPriceOverride);

  void _commitEditorChange(VoidCallback changes) {
    setState(() {
      changes();
      _writeActiveDesktopDraft(touchUpdatedAt: true);
    });
    _schedulePersistEditorDraft();
    _persistCatalogUiState();
    unawaited(_syncQuotationAi());
  }

  /// El banner de advertencias de IA está DESACTIVADO en Facturación.
  ///
  /// Se mantiene el interruptor explícito (en lugar de dejar el `false` suelto)
  /// porque de él dependen dos decisiones de rendimiento con impacto real en el
  /// flujo de caja:
  ///
  /// 1. `build()` no se suscribe al estado de IA mientras esté apagado (ver el
  ///    `select` del `build`), evitando reconstruir todo el POS en cada edición
  ///    del carrito o cambio de ticket.
  /// 2. `_syncQuotationAi()` no dispara el análisis remoto mientras esté apagado
  ///    (evita `POST /cotizaciones/ai/analyze` tras cada cambio de carrito).
  ///
  /// Al reactivarlo, ambos comportamientos vuelven solos: no hay que tocar nada
  /// más.
  static const bool _aiBannerEnabled = false;

  bool _shouldShowAiBanner(QuotationAiState aiState) {
    return _aiBannerEnabled;
  }

  void _hideSalesNotice() {
    _salesNoticeTimer?.cancel();
    _salesNoticeTimer = null;
    _salesNoticeEntry?.remove();
    _salesNoticeEntry = null;
  }

  void _showSalesNotice({
    required String title,
    required String message,
    IconData icon = Icons.info_outline_rounded,
    Color accent = const Color(0xFF1957E6),
    Duration duration = const Duration(milliseconds: 2800),
  }) {
    if (!mounted) return;
    final overlay = Overlay.maybeOf(context);
    if (overlay == null) return;

    final noticeKey = '$title|$message';
    _salesNoticeCount = _lastSalesNoticeKey == noticeKey
        ? _salesNoticeCount + 1
        : 1;
    _lastSalesNoticeKey = noticeKey;

    _hideSalesNotice();
    final media = MediaQuery.of(context);
    // En pantallas angostas la tarjeta se ajusta al ancho real disponible
    // (margen 12 + safe area) para que nunca quede recortada; en pantallas
    // anchas conserva el ancho y la posicion originales.
    final isNarrow = media.size.width < 640;
    final topPadding = media.viewPadding.top + (isNarrow ? 12.0 : 20.0);
    final leftMargin = 12.0 + media.padding.left;
    final rightMargin = isNarrow ? 12.0 + media.padding.right : 18.0;
    final count = _salesNoticeCount;
    late final OverlayEntry entry;
    entry = OverlayEntry(
      builder: (context) {
        return Positioned(
          top: topPadding,
          left: isNarrow ? leftMargin : null,
          right: rightMargin,
          child: SalesNoticeToast(
            title: title,
            message: message,
            icon: icon,
            accent: accent,
            repeatCount: count,
            onClose: _hideSalesNotice,
          ),
        );
      },
    );
    _salesNoticeEntry = entry;
    overlay.insert(entry);
    _salesNoticeTimer = Timer(duration, _hideSalesNotice);
  }

  void _closeAiBanner() {
    if (!mounted) return;
    setState(() {});
  }

  String _nextDesktopTicketTitle() => 'Ticket ${_desktopTickets.length + 1}';

  /// Cierra una traza de interacción cuando el frame disparado por el
  /// `setState` asociado ya se pintó. Con la instrumentación apagada
  /// (`trace == null`) no se programa ningún callback: coste cero en release.
  void _traceNextFrame(PerfTrace? trace) {
    if (trace == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) => trace.finish());
  }

  void _createNewDesktopTicket() {
    if (_showWholesalePricingPending()) return;
    final trace = PerfTrace.begin('ticket.create');
    trace?.step('handler_start');
    setState(() {
      _writeActiveDesktopDraft();
      final user = ref.read(authStateProvider).user;
      final ticket = _DesktopTicketDraft.empty(
        id: _newId(),
        title: _nextDesktopTicketTitle(),
        companyId: user?.companyId,
        createdByUserId: user?.id,
        createdByUserName: user?.nombreCompleto,
      );
      _desktopTickets = [ticket, ..._desktopTickets];
      _activeDesktopTicketId = ticket.id;
      _showMobileTicketDropdown = false;
      _replaceEditorStateFromDraft(ticket);
      _writeActiveDesktopDraft();
    });
    trace?.step('local_state_set');
    _publishDesktopShellFooterImmediately(trace);
    _schedulePersistEditorDraft(immediate: true);
    trace?.step('persist_scheduled');
    _traceNextFrame(trace);
  }

  void _switchDesktopTicket(String id) {
    if (_showWholesalePricingPending()) return;
    if (id == _activeDesktopTicketId) return;
    final trace = PerfTrace.begin('ticket.select');
    trace?.step('handler_start');
    final next = _findDesktopTicket(id);
    if (next == null) {
      trace?.finish(outcome: 'missing_ticket');
      return;
    }
    setState(() {
      _writeActiveDesktopDraft();
      _activeDesktopTicketId = next.id;
      _showMobileTicketDropdown = false;
      _replaceEditorStateFromDraft(next);
      _syncEditorItemsFiscalWithLoadedProducts();
    });
    trace?.step('state_set');
    _publishDesktopShellFooterImmediately(trace);
    _schedulePersistEditorDraft();
    trace?.step('persist_scheduled');
    unawaited(_syncQuotationAi());
    trace?.step('ai_scheduled');
    _traceNextFrame(trace);
  }

  Future<void> _renameDesktopTicket(String id) async {
    final ticket = _findDesktopTicket(id);
    if (ticket == null) return;
    if (_showMobileTicketDropdown) {
      setState(() => _showMobileTicketDropdown = false);
      await Future<void>.delayed(Duration.zero);
      if (!mounted) return;
    }
    final controller = TextEditingController(text: ticket.title);
    final nextTitle = await showDialog<String>(
      context: context,
      barrierColor: FullTechDialogTokens.overlayColor,
      builder: (dialogContext) {
        return SquarePosDialog(child: FullTechDialog(
          title: 'Editar ticket',
          maxWidth: 420,
          showCloseButton: true,
          onClose: () => Navigator.of(dialogContext).pop(),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                controller: controller,
                autofocus: true,
                decoration: const InputDecoration(
                  labelText: 'Nombre del ticket',
                  border: OutlineInputBorder(borderRadius: SquarePosDialog.corners),
                ),
                textInputAction: TextInputAction.done,
                onSubmitted: (value) => Navigator.of(dialogContext).pop(value),
              ),
              const SizedBox(height: 22),
              Row(
                children: [
                  Expanded(
                    child: DialogSecondaryButton(
                      label: 'Cancelar',
                      onPressed: () => Navigator.of(dialogContext).pop(),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: DialogPrimaryButton(
                      label: 'Guardar',
                      onPressed: () =>
                          Navigator.of(dialogContext).pop(controller.text),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ));
      },
    );
    controller.dispose();

    final cleanTitle = (nextTitle ?? '').trim();
    if (cleanTitle.isEmpty) return;
    setState(() {
      _writeActiveDesktopDraft();
      final index = _desktopTickets.indexWhere((row) => row.id == id);
      if (index < 0) return;
      final current = _desktopTickets[index];
      _desktopTickets[index] = current.copyWith(
        title: cleanTitle,
        updatedAt: DateTime.now().toUtc(),
      );
      if (_activeDesktopTicketId == id) {
        _replaceEditorStateFromDraft(_desktopTickets[index]);
      }
    });
    _schedulePersistEditorDraft();
  }

  Future<void> _deleteDesktopTicket(String id) async {
    final ticket = _findDesktopTicket(id);
    if (ticket == null) return;
    if (_showMobileTicketDropdown) {
      setState(() => _showMobileTicketDropdown = false);
      await Future<void>.delayed(Duration.zero);
      if (!mounted) return;
    }
    final confirmed = await FullTechConfirmDialog.show(
      context,
      title: 'Eliminar ticket',
      message: _desktopTickets.length <= 1
          ? 'Este ticket será vaciado por completo.\n¿Desea continuar?'
          : 'El ticket "${ticket.title.trim().isEmpty ? 'Ticket' : ticket.title.trim()}" será eliminado.\n¿Desea continuar?',
      confirmText: 'Aceptar',
      cancelText: 'Cancelar',
      square: true,
      iconWidget: Padding(padding: const EdgeInsets.all(12), child: Image.asset('assets/image/product_delete.png', color: const Color(0xFFDC2626))),
      iconColor: const Color(0xFFDC2626),
      isDestructive: true,
    );
    if (confirmed != true || !mounted) return;

    if (_desktopTickets.length <= 1) {
      _commitEditorChange(() {
        _showMobileTicketDropdown = false;
        _resetEditorState();
      });
      return;
    }

    setState(() {
      _writeActiveDesktopDraft();
      final index = _desktopTickets.indexWhere((ticket) => ticket.id == id);
      if (index < 0) return;
      final nextTickets = [..._desktopTickets]..removeAt(index);
      _desktopTickets = nextTickets;
      _ticketTombstones[id] = DateTime.now().toUtc();
      _showMobileTicketDropdown = nextTickets.length > 1
          ? _showMobileTicketDropdown
          : false;
      if (_activeDesktopTicketId == id) {
        final nextIndex = index.clamp(0, nextTickets.length - 1);
        final next = nextTickets[nextIndex];
        _activeDesktopTicketId = next.id;
        _replaceEditorStateFromDraft(next);
      }
    });
    _schedulePersistEditorDraft();
    unawaited(_syncQuotationAi());
  }

  /// Elimina el ticket COBRADO de la lista de tickets abiertos y deja activo
  /// el ticket vecino (misma lógica que `_deleteDesktopTicket`).
  ///
  /// Se invoca EXCLUSIVAMENTE después de confirmar que la venta quedó
  /// persistida (cobro exitoso); nunca ante fallos del backend/validación.
  /// La venta finalizada permanece intacta en Ventas/historial/NCF; solo se
  /// descarta el DRAFT abierto de Facturación.
  ///
  /// Si era el último ticket abierto, se crea un ticket nuevo vacío funcional
  /// (nuevo id, sin cliente/fiscal del ticket cobrado). Los tickets hermanos
  /// conservan exactamente sus productos/clientes/estado fiscal.
  void _removeCompletedDesktopTicket(String completedTicketId) {
    final activeId = completedTicketId;
    if (_desktopTickets.isEmpty) return;
    if (!_desktopTickets.any((ticket) => ticket.id == activeId)) return;

    final orderedIds = _desktopTickets
        .map((ticket) => ticket.id)
        .toList(growable: false);
    final nextActiveId = nextActiveTicketIdAfterRemoval(orderedIds, activeId);
    final remainingTickets = _desktopTickets
        .where((ticket) => ticket.id != activeId)
        .toList(growable: false);
    _ticketTombstones[activeId] = DateTime.now().toUtc();
    if (_activeDesktopTicketId != activeId) {
      _desktopTickets = remainingTickets;
      return; // Never clear a different editor selected during the request.
    }

    _DesktopTicketDraft next;
    if (nextActiveId == null) {
      // Era el único ticket abierto: la venta ya quedó persistida, así que el
      // draft completado se descarta y se abre un ticket vacío nuevo.
      final user = ref.read(authStateProvider).user;
      next = _DesktopTicketDraft.empty(
        id: _newId(),
        title: 'Ticket 1',
        companyId: user?.companyId,
        createdByUserId: user?.id,
        createdByUserName: user?.nombreCompleto,
      );
      _desktopTickets = [next];
    } else {
      _desktopTickets = remainingTickets;
      next = _findDesktopTicket(nextActiveId)!;
    }

    _activeDesktopTicketId = next.id;
    _replaceEditorStateFromDraft(next);
    _syncEditorItemsFiscalWithLoadedProducts();
    _writeActiveDesktopDraft();
    _showMobileTicketDropdown = false;
  }

  String get _activeTicketLabel {
    final active = _findDesktopTicket(_activeDesktopTicketId);
    if (active == null) return 'Ticket';
    final index = _desktopTickets.indexWhere(
      (ticket) => ticket.id == active.id,
    );
    return active.label(index < 0 ? 0 : index);
  }

  void _toggleDesktopCalculator() {
    setState(() {
      final next = !_showDesktopCalculator;
      _showDesktopCalculator = next;
      if (next) {
        _showDesktopManualItemForm = false;
        _desktopManualEditIndex = null;
      }
    });
  }

  /// Abre el panel del asistente de IA desde la columna de detalle.
  ///
  /// Publica el contexto de la pantalla actual para que el asistente sepa
  /// dónde está el usuario antes de abrirse.
  void _openDesktopAiAssistant() {
    final location = safeCurrentLocation(context);
    ref
        .read(aiAssistantControllerProvider.notifier)
        .setContext(buildAiChatContextFromLocation(location));
    GlobalAiAssistantEntryPoint.showDesktopPanel(context, ref);
  }

  void _scheduleDesktopShellFooterPublish() {
    if (_desktopShellFooterPublishScheduled) return;
    final requestCompanyId = _activeCompanyId();
    final requestGeneration = _lifecycleGeneration;
    _desktopShellFooterPublishScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _desktopShellFooterPublishScheduled = false;
      if (!_isCurrentTenantGeneration(
        companyId: requestCompanyId,
        generation: requestGeneration,
      )) {
        if (mounted && _activeCompanyId().isNotEmpty) {
          _scheduleDesktopShellFooterPublish();
        }
        return;
      }
      final width = MediaQuery.maybeSizeOf(context)?.width;
      if (width == null || width < _desktopBreakpoint) return;
      _publishDesktopShellFooter(ownerCompanyId: requestCompanyId);
    });
  }

  void _publishDesktopShellFooterImmediately(PerfTrace? trace) {
    final width = MediaQuery.maybeSizeOf(context)?.width;
    if (width == null || width < _desktopBreakpoint) {
      trace?.step('footer_skipped_mobile');
      return;
    }
    _publishDesktopShellFooter(ownerCompanyId: _activeCompanyId());
    trace?.step('footer_published');
  }

  void _publishDesktopShellFooter({required String ownerCompanyId}) {
    if (_activeCompanyId() != ownerCompanyId.trim()) return;
    final signature = _desktopFooterSignature();
    if (_lastPublishedDesktopFooterSignature == signature) return;
    final route = _safeRouteUri()?.toString();
    if (route == null) return;
    setDesktopShellFooterContent(
      _desktopShellFooterNotifier,
      DesktopShellFooterContent(
        route: route,
        ownerId: _desktopShellFooterOwnerId,
        signature: signature,
        builder: (_) => _DesktopSalesTicketFooter(
          tickets: _desktopTickets,
          activeTicketId: _activeDesktopTicketId,
          onCreateTicket: _createNewDesktopTicket,
          onSwitchTicket: _switchDesktopTicket,
          onRenameTicket: (id) => unawaited(_renameDesktopTicket(id)),
          onDeleteTicket: (id) => unawaited(_deleteDesktopTicket(id)),
        ),
      ),
    );
    _lastPublishedDesktopFooterSignature = signature;
  }

  Uri? _safeRouteUri() {
    try {
      return GoRouterState.of(context).uri;
    } catch (_) {
      return null;
    }
  }

  String _desktopFooterSignature() {
    final buffer = StringBuffer(_activeCompanyId())
      ..write('|')
      ..write(_activeDesktopTicketId ?? '');
    for (final ticket in _desktopTickets) {
      final total = ticket.items.fold<double>(
        0,
        (sum, item) => sum + item.total,
      );
      buffer
        ..write('|')
        ..write(ticket.id)
        ..write(':')
        ..write(ticket.title)
        ..write(':')
        ..write(ticket.selectedClientName)
        ..write(':')
        ..write(ticket.items.length)
        ..write(':')
        ..write(total.toStringAsFixed(2));
    }
    return buffer.toString();
  }

  void _clearDesktopShellFooter() {
    try {
      clearDesktopShellFooterContent(
        notifier: _desktopShellFooterNotifier,
        ownerId: _desktopShellFooterOwnerId,
        when: (current) {
          final currentRoute = current.route;
          return currentRoute == Routes.cotizaciones ||
              currentRoute.startsWith('${Routes.cotizaciones}?');
        },
      );
      _lastPublishedDesktopFooterSignature = null;
    } catch (_) {
      // The provider may already be disposed while the app is closing.
    }
  }

  Future<void> _openMobileActionsDrawer() async {
    if (_mobileActionsDrawerOpen) return;
    _mobileActionsDrawerOpen = true;
    _MobileQuickAction? action;
    var phoneDetailsBusy = false;
    try {
      action = await showGeneralDialog<_MobileQuickAction>(
        context: context,
        barrierDismissible: true,
        barrierLabel: 'Menu de acciones',
        barrierColor: Colors.black.withValues(alpha: 0.40),
        transitionDuration: const Duration(milliseconds: 260),
        pageBuilder: (context, animation, secondaryAnimation) {
          Widget actionTile({
            required IconData icon,
            required String title,
            required String subtitle,
            required _MobileQuickAction value,
          }) {
            if (usesNativePhoneLayout(this.context)) {
              return MobileSalesActionRow(
                title: title,
                icon: Icon(icon, color: AppColors.primary, size: 20),
                onTap: () => Navigator.of(context).pop(value),
              );
            }
            return Material(
              color: Colors.white,
              borderRadius: BorderRadius.circular(18),
              child: InkWell(
                borderRadius: BorderRadius.circular(18),
                onTap: () => Navigator.of(context).pop(value),
                child: Container(
                  height: 84,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(18),
                    border: Border.all(color: const Color(0xFFE8EEF5)),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.025),
                        blurRadius: 8,
                        offset: const Offset(0, 2),
                      ),
                    ],
                  ),
                  child: Row(
                    children: [
                      Container(
                        width: 50,
                        height: 50,
                        decoration: BoxDecoration(
                          color: const Color(0xFFEEF4FF),
                          borderRadius: BorderRadius.circular(14),
                        ),
                        child: Icon(
                          icon,
                          color: const Color(0xFF2563EB),
                          size: 24,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: Color(0xFF0F172A),
                                fontSize: 16,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              subtitle,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: Color(0xFF64748B),
                                fontSize: 13,
                                fontWeight: FontWeight.w400,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const Icon(
                        Icons.chevron_right_rounded,
                        color: Color(0xFF2563EB),
                        size: 24,
                      ),
                    ],
                  ),
                ),
              ),
            );
          }

          final phone = usesNativePhoneLayout(this.context);
          final panelWidth = phone
              ? MediaQuery.sizeOf(context).width * 0.75
              : (MediaQuery.sizeOf(context).width * 0.72).clamp(
            268.0,
            330.0,
          );
          final hasNote = _note.trim().isNotEmpty;

          return Consumer(builder: (dialogContext, panelRef, _) {
            if (phone) {
              panelRef.watch(companySettingsProvider);
              if (_ecfActive) panelRef.watch(ecfCapabilitiesProvider);
            }
            final priceLists = phone && _wholesalePriceListsEnabled
                ? panelRef.watch(priceListsProvider)
                : const AsyncData<List<PriceListModel>>([]);
            return StatefulBuilder(builder: (panelContext, refreshPanel) {
              Future<void> runPhoneAction(Future<void> Function() operation) async {
                if (phoneDetailsBusy) return;
                refreshPanel(() => phoneDetailsBusy = true);
                try { await operation(); }
                finally {
                  if (panelContext.mounted) refreshPanel(() => phoneDetailsBusy = false);
                }
              }
          return Align(
            alignment: Alignment.centerRight,
            child: SafeArea(
              child: Material(
                color: Colors.transparent,
                child: SizedBox(
                  width: panelWidth,
                  height: double.infinity,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: phone ? BorderRadius.zero : const BorderRadius.only(
                        topLeft: Radius.circular(8),
                        bottomLeft: Radius.circular(8),
                      ),
                      border: phone ? null : const Border(
                        left: BorderSide(color: Color(0xFFE2E8F0), width: 0.8),
                      ),
                      boxShadow: phone ? null : const [
                        BoxShadow(
                          color: Color(0x260B2A3A),
                          blurRadius: 28,
                          offset: Offset(-10, 0),
                        ),
                      ],
                    ),
                    child: ClipRRect(
                      borderRadius: phone ? BorderRadius.zero : const BorderRadius.only(
                        topLeft: Radius.circular(8),
                        bottomLeft: Radius.circular(8),
                      ),
                      child: Stack(
                        children: [
                          Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              SizedBox(
                                height: 58,
                                child: Padding(
                                  padding: const EdgeInsets.fromLTRB(
                                    18,
                                    0,
                                    8,
                                    0,
                                  ),
                                  child: Row(
                                    children: [
                                      const Expanded(
                                        child: Center(
                                          child: Text(
                                            'Acciones',
                                            style: TextStyle(
                                              color: Color(0xFF0F172A),
                                              fontSize: 20,
                                              fontWeight: FontWeight.w700,
                                            ),
                                          ),
                                        ),
                                      ),
                                      IconButton(
                                        tooltip: 'Cerrar',
                                        onPressed: () =>
                                            Navigator.of(context).pop(),
                                        icon: const Icon(
                                          Icons.close_rounded,
                                          color: Color(0xFF334155),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                              Expanded(
                                child: ListView(
                                  padding: EdgeInsets.fromLTRB(
                                    16,
                                    12,
                                    16,
                                    usesNativePhoneLayout(this.context) ? 180 : 84,
                                  ),
                                  children: [
                                    if (phone) ...[
                                      _buildPhoneSaleDetails(
                                        priceLists: priceLists,
                                        busy: phoneDetailsBusy,
                                        onClient: () => unawaited(runPhoneAction(_openClientDialog)),
                                        onFiscal: (mode) {
                                          _selectEcfModeInCart(mode);
                                          refreshPanel(() {});
                                        },
                                        onPrice: (id) => unawaited(runPhoneAction(() => _selectManualPriceList(id))),
                                      ),
                                      actionTile(
                                        icon: Icons.receipt_long_outlined,
                                        title: 'Tickets', subtitle: '',
                                        value: _MobileQuickAction.tickets,
                                      ),
                                      actionTile(
                                        icon: Icons.qr_code_scanner_rounded,
                                        title: 'Escanear producto', subtitle: '',
                                        value: _MobileQuickAction.scan,
                                      ),
                                    ],
                                    if (!usesNativePhoneLayout(
                                      this.context,
                                    )) ...[
                                      actionTile(
                                        icon: Icons.add_circle_outline_rounded,
                                        title: 'Nuevo ticket',
                                        subtitle: 'Crear otra venta',
                                        value: _MobileQuickAction.newTicket,
                                      ),
                                      const SizedBox(height: 11),
                                    ],
                                    if (!phone) actionTile(
                                      icon: Icons.storefront_outlined,
                                      title: 'Venta rápida',
                                      subtitle: 'Cobro rápido',
                                      value: _MobileQuickAction.externalItem,
                                    ),
                                    if (!usesNativePhoneLayout(this.context))
                                      const SizedBox(height: 11),
                                    actionTile(
                                      icon: Icons.picture_as_pdf_outlined,
                                      title: 'Ver PDF',
                                      subtitle: 'Abrir documento actual',
                                      value: _MobileQuickAction.pdf,
                                    ),
                                    if (!usesNativePhoneLayout(this.context))
                                      const SizedBox(height: 11),
                                    actionTile(
                                      icon: hasNote
                                          ? Icons.sticky_note_2_outlined
                                          : Icons.note_alt_outlined,
                                      title: 'Agregar nota',
                                      subtitle: hasNote
                                          ? 'Nota agregada'
                                          : 'Añadir nota a la factura',
                                      value: _MobileQuickAction.note,
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                          Positioned(
                            right: 16,
                            bottom: 16,
                            child: usesNativePhoneLayout(this.context)
                              ? MobileSalesFloatingTools(
                                  assistantAsset: AiAssistantDockButton.imageAsset,
                                  onAssistant: () => Navigator.of(context).pop(_MobileQuickAction.assistant),
                                  onCalculator: () => Navigator.of(context).pop(_MobileQuickAction.calculator),
                                )
                              : _AnimatedCalculatorFab(
                              compact: true,
                              filled: true,
                              open: false,
                              onTap: () => Navigator.of(
                                context,
                              ).pop(_MobileQuickAction.calculator),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
            });
          });
        },
        transitionBuilder: (context, animation, secondaryAnimation, child) {
          final curved = CurvedAnimation(
            parent: animation,
            curve: Curves.easeOutCubic,
            reverseCurve: Curves.easeInCubic,
          );
          return SlideTransition(
            position: Tween<Offset>(
              begin: const Offset(1, 0),
              end: Offset.zero,
            ).animate(curved),
            child: child,
          );
        },
      );
    } finally {
      _mobileActionsDrawerOpen = false;
    }

    if (action == null || !mounted) return;
    await _handleMobileQuickAction(action);
  }

  void _startMobileActionsEdgeSwipe(DragStartDetails details) {
    _mobileActionsSwipeDx = 0;
    _mobileActionsSwipeTriggered = false;
  }

  void _updateMobileActionsEdgeSwipe(DragUpdateDetails details) {
    if (_mobileActionsDrawerOpen || _mobileActionsSwipeTriggered) return;
    _mobileActionsSwipeDx += details.delta.dx;
    if (_mobileActionsSwipeDx > 0) {
      _mobileActionsSwipeDx = 0;
      return;
    }
    if (_mobileActionsSwipeDx <= -_mobileActionsSwipeTriggerDistance) {
      _mobileActionsSwipeTriggered = true;
      _openMobileActionsDrawer();
    }
  }

  void _endMobileActionsEdgeSwipe() {
    _mobileActionsSwipeDx = 0;
    _mobileActionsSwipeTriggered = false;
  }

  Widget _buildMobileActionsSwipeRegion() {
    final phone = usesNativePhoneLayout(context);
    final navigationInset = phone ? MediaQuery.systemGestureInsetsOf(context).right : 0.0;
    return Positioned(
      top: 0,
      right: 0,
      bottom: 0,
      width: _mobileActionsSwipeEdgeWidth + navigationInset,
      child: GestureDetector(
        behavior: HitTestBehavior.translucent,
        onHorizontalDragStart: _startMobileActionsEdgeSwipe,
        onHorizontalDragUpdate: _updateMobileActionsEdgeSwipe,
        onHorizontalDragEnd: (_) => _endMobileActionsEdgeSwipe(),
        onHorizontalDragCancel: _endMobileActionsEdgeSwipe,
        child: phone ? Align(
          alignment: Alignment.centerRight,
          child: MobileSalesEdgeHint(onTap: _openMobileActionsDrawer),
        ) : null,
      ),
    );
  }

  Widget _withMobileActionsEdgeSwipe(Widget child) {
    return Stack(children: [child, _buildMobileActionsSwipeRegion()]);
  }

  Future<void> _openMobileCalculator() async {
    await showGeneralDialog<void>(
      context: context,
      barrierDismissible: true,
      barrierLabel: 'Calculadora',
      barrierColor: Colors.black.withValues(alpha: 0.24),
      transitionDuration: const Duration(milliseconds: 240),
      pageBuilder: (dialogContext, animation, secondaryAnimation) {
        final width = (MediaQuery.sizeOf(dialogContext).width * 0.92).clamp(
          320.0,
          420.0,
        );
        return SafeArea(
          child: Align(
            alignment: Alignment.centerRight,
            child: SizedBox(
              width: width,
              height: double.infinity,
              child: DesktopCalculatorPane(
                onClose: () => Navigator.of(dialogContext).pop(),
              ),
            ),
          ),
        );
      },
      transitionBuilder: (context, animation, secondaryAnimation, child) {
        final curved = CurvedAnimation(
          parent: animation,
          curve: Curves.easeOutCubic,
          reverseCurve: Curves.easeInCubic,
        );
        return SlideTransition(
          position: Tween<Offset>(
            begin: const Offset(1, 0),
            end: Offset.zero,
          ).animate(curved),
          child: child,
        );
      },
    );
  }

  /// Sincroniza los datos fiscales del ticket (RNC y nombre) con el cliente
  /// seleccionado. El RNC/Nombre fiscal SIEMPRE refleja el campo real del
  /// cliente actual (fuente de verdad), de modo que una edición del cliente
  /// se refleja de inmediato y no se conservan snapshots viejos.
  void _applyClientFiscalPrefill(ClienteModel client) {
    final taxId = client.taxId?.trim() ?? '';
    final businessName = client.businessName?.trim() ?? '';
    final clientName = client.nombre.trim();
    // El RNC/Nombre fiscal del ticket refleja SIEMPRE al cliente seleccionado
    // (fuente de verdad = campo real del cliente), evitando snapshots viejos o
    // copias desactualizadas tras editar el cliente.
    _fiscalCustomerTaxId = taxId;
    if (clientName.isNotEmpty && clientName != 'Sin cliente') {
      _fiscalCustomerName = clientName;
    } else if (businessName.isNotEmpty) {
      _fiscalCustomerName = businessName;
    } else {
      _fiscalCustomerName = '';
    }
  }

  Future<void> _openMobileFiscalInvoicePanel({bool authorized = false}) async {
    if (!_quoteTaxEnabled) return;
    if (!authorized) {
      final allowed = await _ensureFiscalInvoicePermission();
      if (!allowed || !mounted) return;
    }
    final initialVoucherType = _effectiveFiscalVoucherType;
    await showGeneralDialog<void>(
      context: context,
      barrierDismissible: true,
      barrierLabel: 'Datos fiscales',
      barrierColor: Colors.black.withValues(alpha: 0.24),
      transitionDuration: const Duration(milliseconds: 240),
      pageBuilder: (dialogContext, animation, secondaryAnimation) {
        final width = (MediaQuery.sizeOf(dialogContext).width * 0.92).clamp(
          320.0,
          430.0,
        );
        return SafeArea(
          child: Align(
            alignment: Alignment.centerRight,
            child: Material(
              color: Colors.white,
              child: SizedBox(
                width: width,
                height: double.infinity,
                child: Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 14, 10, 12),
                      child: Row(
                        children: [
                          const Icon(
                            Icons.receipt_long_outlined,
                            color: Color(0xFF1957E6),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              'ITBIS y factura fiscal',
                              style: Theme.of(dialogContext)
                                  .textTheme
                                  .titleMedium
                                  ?.copyWith(fontWeight: FontWeight.w900),
                            ),
                          ),
                          IconButton(
                            tooltip: 'Cerrar sin guardar',
                            onPressed: () => Navigator.of(dialogContext).pop(),
                            icon: const Icon(Icons.close),
                          ),
                        ],
                      ),
                    ),
                    const Divider(height: 1),
                    Expanded(
                      child: _DesktopFiscalInvoicePanel(
                        initialVoucherType: initialVoucherType,
                        onSave: (result) => _applyFiscalPanelResult(result),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
      transitionBuilder: (context, animation, secondaryAnimation, child) {
        final curved = CurvedAnimation(
          parent: animation,
          curve: Curves.easeOutCubic,
          reverseCurve: Curves.easeInCubic,
        );
        return SlideTransition(
          position: Tween<Offset>(
            begin: const Offset(1, 0),
            end: Offset.zero,
          ).animate(curved),
          child: child,
        );
      },
    );
  }

  /// Aplica el resultado del panel fiscal al ticket activo (fuente única) y
  /// persiste en el draft. El panel solo define el tipo de comprobante.
  void _applyFiscalPanelResult(_FiscalPanelResult result) {
    _commitEditorChange(() {
      _fiscalVoucherType = result.voucherType;
    });
  }

  Future<void> _handleMobileQuickAction(_MobileQuickAction action) async {
    switch (action) {
      case _MobileQuickAction.client:
        await _openClientDialog();
        return;
      case _MobileQuickAction.assistant:
        ref
            .read(aiAssistantControllerProvider.notifier)
            .setContext(
              buildAiChatContextFromLocation(safeCurrentLocation(context)),
            );
        GlobalAiAssistantEntryPoint.showMobilePanel(context, ref);
        return;
      case _MobileQuickAction.note:
        await _openNoteDialog();
        return;
      case _MobileQuickAction.externalItem:
        await _openExternalItemDialog();
        return;
      case _MobileQuickAction.calculator:
        await _openMobileCalculator();
        return;
      case _MobileQuickAction.newTicket:
        _createNewDesktopTicket();
        return;
      case _MobileQuickAction.tickets:
        await _openPhoneTickets();
        return;
      case _MobileQuickAction.scan:
        await _openBarcodeScanner();
        return;
      case _MobileQuickAction.pdf:
        await _openPdfPreview();
        return;
      case _MobileQuickAction.quote:
        await _saveCurrentAsQuotation();
        return;
      case _MobileQuickAction.quoteHistory:
        await _openQuotationHistory();
        return;
      case _MobileQuickAction.inventory:
        await _openInventoryFloatingActions();
        return;
      case _MobileQuickAction.clear:
        if (!_hasEditorContent) return;
        await _confirmAndClearSale();
        return;
    }
  }

  bool _isPermissionDenied(Object error) {
    if (error is ApiException) {
      return error.type == ApiErrorType.forbidden ||
          error.code == 403 ||
          error.message.toLowerCase().contains('no tienes permiso');
    }
    return error.toString().toLowerCase().contains('no tienes permiso');
  }

  Future<bool> _ensureQuotePermission(String reason, {String? route}) {
    return ensureAdminAuthorization(
      context,
      ref,
      permission: AppPermission.viewQuotes,
      reason: reason,
      routeLocation: route,
    );
  }

  Future<bool> _requestQuoteAdminOverride(String reason) async {
    final shouldAuthorize = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('No tienes permiso'),
        content: const Text(
          'No tienes permiso para esta acción. Puedes pedir autorización administrativa para continuar.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancelar'),
          ),
          FilledButton.icon(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            icon: const Icon(Icons.admin_panel_settings_outlined),
            label: const Text('Autorizar'),
          ),
        ],
      ),
    );
    if (shouldAuthorize != true || !mounted) return false;
    return ensureAdminAuthorization(
      context,
      ref,
      permission: AppPermission.viewQuotes,
      reason: reason,
      forceAdminAuthorization: true,
    );
  }

  Future<T> _runQuoteApiAction<T>(
    String reason,
    Future<T> Function() action,
  ) async {
    try {
      return await action();
    } catch (error) {
      if (!_isPermissionDenied(error) || !mounted) rethrow;
      final authorized = await _requestQuoteAdminOverride(reason);
      if (!authorized || !mounted) {
        throw ApiException('No tienes permiso para esta acción.', 403);
      }
      return action();
    }
  }

  Future<void> _openQuotationHistory() async {
    final allowed = await _ensureQuotePermission(
      'Entrar a lista de cotizaciones',
      route: Routes.cotizacionesHistorial,
    );
    if (!allowed || !mounted) return;
    context.go(Routes.cotizacionesHistorial);
  }

  Future<void> _saveCurrentAsQuotation() async {
    if (_showWholesalePricingPending()) return;
    if (_items.isEmpty) {
      _showSalesNotice(
        title: 'Ticket vacío',
        message: 'Agrega al menos un producto al ticket.',
        icon: Icons.shopping_cart_outlined,
        accent: const Color(0xFFF59E0B),
      );
      return;
    }
    final allowed = await _ensureQuotePermission('Guardar cotización');
    if (!allowed || !mounted) return;
    if (_needsDocumentDiscountAuthorization &&
        !await _ensureDiscountPermission(retainForDocument: true)) {
      return;
    }
    if (!mounted) return;

    final repository = ref.read(cotizacionesRepositoryProvider);
    if (_showWholesalePricingPending()) return;
    final baseDraft = _buildDraftCotizacion();
    final hasClient =
        baseDraft.customerName.trim().isNotEmpty &&
        baseDraft.customerName.trim() != 'Sin cliente';
    final draft = hasClient
        ? baseDraft
        : baseDraft.copyWith(customerName: 'Consumidor Final');
    final editingId = (_editingId ?? '').trim();

    try {
      if (widget.returnSavedQuotation) {
        final savedQuotation = editingId.isNotEmpty && _isUuid(editingId)
            ? await _runQuoteApiAction(
                'Guardar cotización',
                () => repository.update(editingId, draft),
              )
            : await _runQuoteApiAction(
                'Guardar cotización',
                () => repository.create(draft.copyWith(id: '')),
              );

        if (!mounted) return;
        Navigator.of(context).pop(savedQuotation);
        return;
      }

      final pinOnly = _needsDocumentDiscountAuthorization && !_hasPersistentDiscountPermission;
      final wasQueued = pinOnly
          ? await _runQuoteApiAction('Guardar cotización', () async {
              if (editingId.isNotEmpty && _isUuid(editingId)) {
                await repository.update(editingId, draft);
              } else {
                await repository.create(draft.copyWith(id: ''));
              }
              return false;
            })
          : editingId.isNotEmpty && _isUuid(editingId)
          ? await _runQuoteApiAction(
              'Guardar cotización',
              () => repository.updateOrQueue(editingId, draft),
            )
          : await _runQuoteApiAction(
              'Guardar cotización',
              () => repository.createOrQueue(draft.copyWith(id: '')),
            );

      if (!mounted) return;
      _commitEditorChange(_resetEditorState);
      _schedulePersistEditorDraft(immediate: true);

      _showSalesNotice(
        title: 'Cotización guardada',
        message: wasQueued
            ? 'Guardada localmente y pendiente de sincronizar.'
            : 'La cotización se guardó correctamente.',
        icon: Icons.request_quote_outlined,
        accent: const Color(0xFF1957E6),
      );
    } catch (error) {
      if (!mounted) return;
      _showSalesNotice(
        title: 'No se pudo guardar',
        message: error is ApiException
            ? error.message
            : 'No se pudo guardar la cotización.',
        icon: Icons.error_outline_rounded,
        accent: const Color(0xFFDC2626),
      );
    }
  }

  Future<void> _syncQuotationAi({bool triggerAi = true}) {
    // Con el banner de IA apagado, el resultado del análisis remoto no tiene
    // ningún consumidor visible: dispararlo solo añadía un POST
    // `/cotizaciones/ai/analyze` (backend → OpenAI) 1,1 s después de cada
    // cambio del carrito, compitiendo por red y servidor con `POST /sales`.
    // El contexto local se sigue publicando (barato) para que el asistente
    // funcione sin cambios si se reactiva el banner.
    final effectiveTriggerAi = triggerAi && _aiBannerEnabled;
    return ref
        .read(quotationAiControllerProvider.notifier)
        .setContext(_buildQuotationAiContext(), triggerAi: effectiveTriggerAi);
  }

  QuotationContext _buildQuotationAiContext({String? noteOverride}) {
    final effectiveNote = (noteOverride ?? _note).trim();
    final totalQuantity = _items.fold<double>(0, (sum, item) => sum + item.qty);
    final productName = _items.length == 1
        ? _items.first.nombre
        : _items.isNotEmpty
        ? '${_items.length} productos seleccionados'
        : null;

    // `_findOfficialProduct` recorre el catálogo completo de forma lineal. Este
    // contexto se reconstruye en cada edición del ticket, así que se indexa el
    // catálogo una sola vez por contexto en lugar de una vez por línea.
    final officialById = indexProductsById(_productos);

    final contextItems = _items
        .map((item) {
          final official = officialById[item.productId];
          return QuotationContextItem(
            productId: item.productId,
            productName: item.nombre,
            category:
                official?.categoriaLabel ??
                _selectedCategoryLabel ??
                'Sin categoría',
            qty: item.qty,
            unitPrice: item.unitPrice,
            officialUnitPrice: official?.precio,
            lineTotal: item.total,
            notes: effectiveNote.isEmpty ? null : effectiveNote,
          );
        })
        .toList(growable: false);

    final normalPrice = contextItems.fold<double>(0, (sum, item) {
      return sum + ((item.officialUnitPrice ?? item.unitPrice) * item.qty);
    });

    return QuotationContext(
      quotationId: (_editingId ?? '').trim().isEmpty ? null : _editingId,
      module: 'cotizaciones',
      productType: _selectedCategoryLabel,
      productName: productName,
      brand: null,
      quantity: totalQuantity,
      installationType: _detectInstallationType(),
      selectedPriceType: _detectSelectedPriceType(contextItems),
      selectedUnitPrice: _items.length == 1 ? _items.first.unitPrice : null,
      selectedTotal: _total,
      minimumPrice: null,
      offerPrice: null,
      normalPrice: normalPrice,
      components: _items.map((item) => item.nombre).toList(growable: false),
      notes: effectiveNote.isEmpty ? null : effectiveNote,
      extraCharges: _detectExtraCharges(),
      currentDvrType: _detectCurrentDvrType(),
      requiredDvrType: _detectRequiredDvrType(totalQuantity: totalQuantity),
      screenName: 'Cotización',
      items: contextItems,
      metadata: {
        'clientId': _selectedClientId,
        'clientName': _selectedClientName,
        'clientPhone': _selectedClientPhone,
        'taxEnabled': _quoteTaxEnabled,
        'subtotal': _subtotal,
        'taxAmount': _taxAmount,
        'activeDesktopTicketId': _activeDesktopTicketId,
      },
    );
  }

  ProductModel? _findOfficialProduct(String productId) {
    for (final product in _productos) {
      if (product.id == productId) return product;
    }
    return null;
  }

  String? _detectInstallationType() {
    final text = _note.toLowerCase();
    if (text.contains('complej')) return 'compleja';
    if (text.contains('simple')) return 'simple';
    return null;
  }

  String? _detectSelectedPriceType(List<QuotationContextItem> items) {
    if (items.isEmpty) return null;
    var hasDiscount = false;
    var hasIncrease = false;
    for (final item in items) {
      final official = item.officialUnitPrice;
      if (official == null) continue;
      if (item.unitPrice < official) hasDiscount = true;
      if (item.unitPrice > official) hasIncrease = true;
    }
    if (hasDiscount && !hasIncrease) return 'descuento';
    if (hasIncrease && !hasDiscount) return 'ajuste';
    if (!hasDiscount && !hasIncrease) return 'normal';
    return 'mixto';
  }

  List<String> _detectExtraCharges() {
    final charges = <String>[];
    for (final item in _items) {
      final text = item.nombre.toLowerCase();
      if (text.contains('instal') ||
          text.contains('recargo') ||
          text.contains('cargo')) {
        charges.add(item.nombre);
      }
    }
    return charges;
  }

  String? _detectCurrentDvrType() {
    final text = _items.map((item) => item.nombre).join(' ');
    final match = RegExp(
      r'(\d{1,2})\s*(canales|canal)',
      caseSensitive: false,
    ).firstMatch(text);
    if (match == null) return null;
    return '${match.group(1)} canales';
  }

  String? _detectRequiredDvrType({required double totalQuantity}) {
    final totalCameras = _items
        .where((item) => item.nombre.toLowerCase().contains('camara'))
        .fold<double>(0, (sum, item) => sum + item.qty);
    if (totalCameras <= 0) return null;
    if (totalCameras <= 4) return '4 canales';
    if (totalCameras <= 8) return '8 canales';
    if (totalCameras <= 16) return '16 canales';
    if (totalQuantity > 16) return '32 canales';
    return null;
  }

  Future<void> _openAiAssistantSheet({String? initialPrompt}) async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      builder: (_) => AiChatSheet(initialPrompt: initialPrompt),
    );
  }

  Future<void> _openAiRelatedRule(String? ruleId, String? title) {
    return openQuotationRuleDetailSheet(
      context,
      ref,
      ruleId: ruleId,
      title: title,
    );
  }

  Future<void> _askAiAboutWarning(AiWarning warning) {
    return _openAiAssistantSheet(
      initialPrompt:
          'Explícame la advertencia "${warning.title}" usando únicamente la regla oficial relacionada.',
    );
  }

  Future<void> _applyGeneralDiscount() async {
    if (_items.isEmpty || _grossTotalBeforeGeneralDiscount <= 0) return;
    final allowed = await _ensureDiscountPermission();
    if (!allowed || !mounted) return;
    var type = _DiscountType.fixed;
    final amountCtrl = TextEditingController(
      text: _effectiveGeneralDiscountAmount > 0
          ? _formatAccountingInput(_effectiveGeneralDiscountAmount)
          : '',
    );

    try {
      await showDialog<void>(
        context: context,
        builder: (dialogContext) => StatefulBuilder(
          builder: (context, setDialogState) {
            void apply() {
              final amount = type == _DiscountType.percent
                  ? double.tryParse(amountCtrl.text.trim().replaceAll(',', '.'))
                  : _parseAccountingInput(amountCtrl.text);
              if (amount == null || amount <= 0) {
                _showSalesNotice(
                  title: 'Valor inválido',
                  message: 'Ingresa un valor válido.',
                  icon: Icons.warning_amber_rounded,
                  accent: const Color(0xFFF59E0B),
                );
                return;
              }
              final nextDiscount = type == _DiscountType.percent
                  ? ProductTaxPreviewCalculator.generalDiscountAmountFromPercent(
                      lines: [
                        for (final item in _items)
                          ProductCartTaxLineInput(
                            price: item.unitPrice,
                            quantity: item.qty,
                            taxTreatment: item.taxTreatment,
                            taxRate: item.effectiveTaxRate,
                            taxPriceMode: item.taxPriceMode,
                          ),
                      ],
                      percent: amount,
                    )
                  : amount;
              final boundedDiscount = nextDiscount
                  .clamp(0, _subtotalAfterLineDiscount)
                  .toDouble();
              _commitEditorChange(() {
                _generalDiscountAmount = boundedDiscount;
              });
              Navigator.pop(dialogContext);
            }

            return SquarePosDialog(child: Dialog(
              insetPadding: const EdgeInsets.symmetric(
                horizontal: 24,
                vertical: 24,
              ),
              shape: RoundedRectangleBorder(
                borderRadius: SquarePosDialog.corners,
              ),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 420),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(24, 22, 24, 20),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          const Expanded(
                            child: Text(
                              'Descuento general',
                              style: TextStyle(
                                color: Color(0xFF0F172A),
                                fontSize: 20,
                                fontWeight: FontWeight.w900,
                              ),
                            ),
                          ),
                          IconButton(
                            tooltip: 'Cerrar',
                            onPressed: () => Navigator.pop(dialogContext),
                            icon: const Icon(Icons.close_rounded),
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      const Text(
                        'Aplica una rebaja al total completo de la venta.',
                        style: TextStyle(
                          color: Color(0xFF64748B),
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 18),
                      SizedBox(height: 44, child: SegmentedButton<_DiscountType>(
                        segments: const [
                          ButtonSegment(
                            value: _DiscountType.fixed,
                            label: Text(r'RD$'),
                          ),
                          ButtonSegment(
                            value: _DiscountType.percent,
                            label: Text('%'),
                          ),
                        ],
                        selected: {type},
                        onSelectionChanged: (value) =>
                            setDialogState(() => type = value.first),
                      )),
                      const SizedBox(height: 14),
                      TextField(
                        controller: amountCtrl,
                        autofocus: true,
                        keyboardType: const TextInputType.numberWithOptions(
                          decimal: true,
                        ),
                        textInputAction: TextInputAction.done,
                        onSubmitted: (_) => apply(),
                        decoration: InputDecoration(
                          labelText: type == _DiscountType.fixed
                              ? 'Monto de descuento'
                              : 'Porcentaje de descuento',
                          prefixText: type == _DiscountType.fixed
                              ? r'RD$ '
                              : null,
                          suffixText: type == _DiscountType.percent
                              ? '%'
                              : null,
                          filled: true,
                          fillColor: const Color(0xFFF8FAFC),
                          border: OutlineInputBorder(
                            borderRadius: SquarePosDialog.corners,
                          ),
                        ),
                      ),
                      const SizedBox(height: 18),
                      Row(
                        children: [
                          if (_effectiveGeneralDiscountAmount > 0)
                            Expanded(
                              child: OutlinedButton.icon(
                                onPressed: () {
                                  _commitEditorChange(() {
                                    _generalDiscountAmount = 0;
                                  });
                                  Navigator.pop(dialogContext);
                                },
                                icon: const Icon(Icons.undo_rounded, size: 18),
                                label: const Text('Quitar'),
                              ),
                            ),
                          if (_effectiveGeneralDiscountAmount > 0)
                            const SizedBox(width: 10),
                          Expanded(
                            child: FilledButton(
                              onPressed: apply,
                              style: FilledButton.styleFrom(
                                backgroundColor: const Color(0xFF1957E6),
                                foregroundColor: Colors.white,
                                minimumSize: const Size.fromHeight(44),
                              ),
                              child: const Text('Aplicar descuento'),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ));
          },
        ),
      );
    } finally {
      await _disposeControllersSafely([amountCtrl]);
    }
  }

  void _addProduct(ProductModel product) {
    final index = _items.indexWhere((item) => item.productId == product.id);
    final addingNewLine = index < 0;
    final nextQty = index >= 0 ? _items[index].qty + 1 : 1.0;
    final stock = product.stock;
    if (_productUsesPhysicalInventory(product) &&
        stock != null &&
        nextQty > stock) {
      _showSalesNotice(
        title: stock <= 0 ? 'Producto sin stock' : 'Stock insuficiente',
        message:
            '${product.nombre} se agregará al detalle marcado como fuera de stock.',
        icon: Icons.warning_amber_rounded,
        accent: const Color(0xFFF59E0B),
      );
    }
    _commitEditorChange(() {
      if (index >= 0) {
        final current = _items[index];
        _items[index] = syncBillingItemFiscalFromProduct(
          current.copyWith(qty: current.qty + 1),
          product,
        );
      } else {
        _items.add(buildBillingItemFromProduct(product));
      }
    });
    final isMobile =
        MediaQuery.maybeSizeOf(context)?.width != null &&
        MediaQuery.maybeSizeOf(context)!.width < _desktopBreakpoint;
    if (isMobile && addingNewLine && _items.length <= 2) {
      setState(() => _mobileCartExtentInitialized = false);
    }
    unawaited(_repriceCartForWholesale());
  }

  void _addProductFromDesktopCatalog(
    ProductModel product,
    Offset? globalStart,
  ) {
    _playAddToCartAnimation(product, globalStart);
    _addProduct(product);
  }

  void _playAddToCartAnimation(ProductModel product, Offset? globalStart) {
    final size = MediaQuery.maybeSizeOf(context);
    if (size == null || size.width < _desktopBreakpoint) return;

    final overlay = Overlay.maybeOf(context);
    final overlayBox = overlay?.context.findRenderObject() as RenderBox?;
    final targetBox =
        _desktopCartAnimationTargetKey.currentContext?.findRenderObject()
            as RenderBox?;
    if (overlay == null ||
        overlayBox == null ||
        targetBox == null ||
        !targetBox.hasSize) {
      return;
    }

    final fallbackStart = Offset(size.width * 0.42, size.height * 0.42);
    final start = overlayBox.globalToLocal(globalStart ?? fallbackStart);
    final targetGlobal = targetBox.localToGlobal(
      Offset(34, targetBox.size.height * 0.18),
    );
    final end = overlayBox.globalToLocal(targetGlobal);
    final controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 560),
    );
    final curve = CurvedAnimation(
      parent: controller,
      curve: Curves.easeOutCubic,
    );

    late final OverlayEntry entry;
    entry = OverlayEntry(
      builder: (context) {
        return AnimatedBuilder(
          animation: curve,
          builder: (context, child) {
            final t = curve.value;
            final position = Offset.lerp(start, end, t)!;
            final lift = ui.lerpDouble(0, -46, (1 - (2 * t - 1).abs()))!;
            final scale = ui.lerpDouble(0.92, 0.56, t)!;
            final opacity = t < 0.76 ? 1.0 : (1 - ((t - 0.76) / 0.24));

            return Positioned(
              left: position.dx - 20,
              top: position.dy + lift - 20,
              child: IgnorePointer(
                child: Opacity(
                  opacity: opacity.clamp(0.0, 1.0),
                  child: Transform.scale(scale: scale, child: child),
                ),
              ),
            );
          },
          child: _AddToCartFlightBadge(product: product),
        );
      },
    );

    overlay.insert(entry);
    controller.forward().whenComplete(() {
      entry.remove();
      curve.dispose();
      controller.dispose();
    });
  }

  Future<void> _openPhoneQuickSale() async {
    if (_phoneQuickSaleOpen) return;
    _phoneQuickSaleOpen = true;
    try {
      await _openExternalItemDialog();
    } finally {
      _phoneQuickSaleOpen = false;
    }
  }

  Future<void> _openExternalItemDialog({int? editIndex}) async {
    final editingItem =
        editIndex != null &&
            editIndex >= 0 &&
            editIndex < _items.length &&
            _items[editIndex].isExternal
        ? _items[editIndex]
        : null;
    final measurementUnitsEnabled = _measurementUnitsEnabled;
    final unitOptions = measurementUnitsEnabled
        ? await _loadQuickSaleUnitOptions()
        : const [UnitOfMeasureModel.unit];
    if (!mounted) return;
    var selectedUnit = _quickSaleInitialUnit(editingItem);
    // En el formulario la partida arranca como Producto (el vendedor puede
    // cambiarla a Servicio); el cobro de partidas antiguas no preselecciona.
    String? manualItemType = editingItem?.manualItemType ?? 'PRODUCT';
    if (!unitOptions.any((unit) => unit.id == selectedUnit.id)) {
      selectedUnit = UnitOfMeasureModel.unit;
    }

    final isDesktop = MediaQuery.sizeOf(context).width >= _desktopBreakpoint;
    if (isDesktop) {
      setState(() {
        _showDesktopManualItemForm = true;
        _showDesktopCalculator = false;
        _desktopManualEditIndex = editIndex;
      });
      return;
    }
    final nameCtrl = TextEditingController(text: editingItem?.nombre ?? '');
    final qtyCtrl = TextEditingController(
      text: formatQuantityValue(editingItem?.qty ?? 1, unit: selectedUnit),
    );
    final costCtrl = TextEditingController(
      text: editingItem?.externalCostUnit == null
          ? ''
          : _formatAccountingInput(editingItem!.externalCostUnit!),
    );
    final priceCtrl = TextEditingController(
      text: editingItem == null
          ? ''
          : _formatAccountingInput(editingItem.unitPrice),
    );
    final isAdmin = ref.read(authStateProvider).user?.appRole == AppRole.admin;

    final phone = usesNativePhoneLayout(context);
    String? mobileError;
    var mobileSubmitted = false;
    ModalRoute<bool>? mobileRoute;

    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) {
          if (phone) mobileRoute = ModalRoute.of<bool>(dialogContext);
          void submit() {
            if (phone && mobileSubmitted) return;
            final accepted = submitMobileExternalItemDialog(
              dialogContext,
              validate: phone ? () => mobileExternalItemInputError(
                name: nameCtrl.text,
                qty: _parseAccountingInput(qtyCtrl.text),
                unit: selectedUnit,
                unitPrice: _parseAccountingInput(priceCtrl.text),
                externalCost: _parseAccountingInput(costCtrl.text),
                costProvided: costCtrl.text.trim().isNotEmpty,
              ) : null,
              onInvalid: (error) => setDialogState(() => mobileError = error),
            );
            if (phone && accepted) mobileSubmitted = true;
          }

          InputDecoration decoration(String label, {String? hint}) {
            return InputDecoration(
              labelText: label,
              hintText: hint,
              filled: true,
              fillColor: const Color(0xFFF8FAFC),
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 14,
                vertical: 13,
              ),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(8),
                borderSide: const BorderSide(color: Color(0xFFCBD5E1)),
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(8),
                borderSide: const BorderSide(color: Color(0xFFCBD5E1)),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(8),
                borderSide: const BorderSide(
                  color: Color(0xFF1957E6),
                  width: 1.4,
                ),
              ),
            );
          }

          final qty = _parseAccountingInput(qtyCtrl.text) ?? 0;
          final cost = _parseAccountingInput(costCtrl.text) ?? 0;
          final price = _parseAccountingInput(priceCtrl.text) ?? 0;
          final total = qty * price;
          final profit = qty * (price - cost);

          return Dialog(
            insetPadding: const EdgeInsets.symmetric(
              horizontal: 24,
              vertical: 24,
            ),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(10),
            ),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 520),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(22, 20, 22, 18),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Container(
                          width: 42,
                          height: 42,
                          decoration: BoxDecoration(
                            color: const Color(0xFFE0F2FE),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: const Icon(
                            Icons.add_shopping_cart_outlined,
                            color: Color(0xFF075985),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                editingItem == null
                                    ? 'Producto fuera de inventario'
                                    : 'Editar producto manual',
                                style: Theme.of(dialogContext)
                                    .textTheme
                                    .titleLarge
                                    ?.copyWith(
                                      fontWeight: FontWeight.w800,
                                      color: const Color(0xFF0F172A),
                                    ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                'Agrega un servicio o producto puntual a esta venta.',
                                style: Theme.of(dialogContext)
                                    .textTheme
                                    .bodySmall
                                    ?.copyWith(
                                      color: const Color(0xFF64748B),
                                      fontWeight: FontWeight.w600,
                                    ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 18),
                    if (_ecfActive)
                      _ManualFiscalTypeSwitch(
                        value: manualItemType,
                        onChanged: (value) => setDialogState(() => manualItemType = value),
                      ),
                    TextField(
                      controller: nameCtrl,
                      textInputAction: TextInputAction.next,
                      onSubmitted: (_) =>
                          FocusScope.of(dialogContext).nextFocus(),
                      decoration: decoration('Nombre producto o servicio'),
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: qtyCtrl,
                            keyboardType: const TextInputType.numberWithOptions(
                              decimal: true,
                            ),
                            textInputAction: TextInputAction.next,
                            onChanged: (_) => setDialogState(() {}),
                            onSubmitted: (_) =>
                                FocusScope.of(dialogContext).nextFocus(),
                            decoration: decoration('Cantidad'),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: TextField(
                            controller: costCtrl,
                            keyboardType: const TextInputType.numberWithOptions(
                              decimal: true,
                            ),
                            textInputAction: TextInputAction.next,
                            onChanged: (_) => setDialogState(() {}),
                            onSubmitted: (_) =>
                                FocusScope.of(dialogContext).nextFocus(),
                            decoration: decoration('Costo unitario'),
                          ),
                        ),
                      ],
                    ),
                    if (measurementUnitsEnabled) ...[
                      const SizedBox(height: 12),
                      DropdownButtonFormField<String>(
                        initialValue: selectedUnit.id,
                        isExpanded: true,
                        decoration: decoration('Unidad de medida'),
                        items: [
                          for (final unit in unitOptions)
                            DropdownMenuItem<String>(
                              value: unit.id,
                              child: Text('${unit.name} (${unit.symbol})'),
                            ),
                        ],
                        onChanged: (value) {
                          final next = unitOptions.firstWhere(
                            (unit) => unit.id == value,
                            orElse: () => UnitOfMeasureModel.unit,
                          );
                          selectedUnit = next;
                          setDialogState(() {});
                        },
                      ),
                    ],
                    const SizedBox(height: 12),
                    TextField(
                      controller: priceCtrl,
                      keyboardType: const TextInputType.numberWithOptions(
                        decimal: true,
                      ),
                      textInputAction: TextInputAction.done,
                      onChanged: (_) => setDialogState(() {}),
                      onSubmitted: (_) => submit(),
                      decoration: decoration('Precio unitario'),
                    ),
                    const SizedBox(height: 14),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 12,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xFFF1F5F9),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: const Color(0xFFE2E8F0)),
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: _ManualItemMetric(
                              label: 'Total',
                              value: _money(total),
                            ),
                          ),
                          if (isAdmin) ...[
                            Container(
                              width: 1,
                              height: 30,
                              color: const Color(0xFFE2E8F0),
                            ),
                            Expanded(
                              child: _ManualItemMetric(
                                label: 'Utilidad',
                                value: _money(profit),
                                alignEnd: true,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                    if (phone && mobileError != null) ...[
                      const SizedBox(height: 10),
                      Semantics(
                        liveRegion: true,
                        child: Text(mobileError!,
                          style: Theme.of(dialogContext).textTheme.bodySmall
                              ?.copyWith(color: AppColors.textSecondary)),
                      ),
                    ],
                    const SizedBox(height: 18),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: [
                        TextButton(
                          onPressed: () => Navigator.pop(dialogContext, false),
                          child: const Text('Cancelar'),
                        ),
                        const SizedBox(width: 8),
                        FilledButton(
                          onPressed: submit,
                          style: FilledButton.styleFrom(
                            backgroundColor: const Color(0xFF1957E6),
                            foregroundColor: Colors.white,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(8),
                            ),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 22,
                              vertical: 13,
                            ),
                          ),
                          child: Text(
                            editingItem == null ? 'Agregar' : 'Guardar',
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );

    final name = nameCtrl.text.trim();
    final qty = _parseAccountingInput(qtyCtrl.text) ?? 0;
    final externalCost = costCtrl.text.trim().isEmpty
        ? null
        : _parseAccountingInput(costCtrl.text);
    final unitPrice = _parseAccountingInput(priceCtrl.text) ?? -1;

    if (!phone) {
      await _disposeControllersSafely([nameCtrl, qtyCtrl, costCtrl, priceCtrl]);
    }

    try {
      if (ok != true || !mounted) return;

      if (!_validateExternalItemInput(
        name: name,
        qty: qty,
        unit: selectedUnit,
        unitPrice: unitPrice,
        externalCost: externalCost,
      )) {
        _showExternalItemInputNotice();
        return;
      }

      _commitExternalItem(
        name: name,
        manualItemType: _ecfActive ? manualItemType : editingItem?.manualItemType,
        qty: qty,
        unit: selectedUnit,
        unitPrice: unitPrice,
        externalCost: externalCost,
        editIndex: editIndex,
      );
    } finally {
      if (phone) {
        await mobileRoute?.completed;
        await _disposeControllersSafely([nameCtrl, qtyCtrl, costCtrl, priceCtrl]);
      }
    }
  }

  bool _validateExternalItemInput({
    required String name,
    required double qty,
    required UnitOfMeasureModel unit,
    required double unitPrice,
    required double? externalCost,
  }) {
    return name.isNotEmpty &&
        validateQuantityForUnit(qty, unit: unit) == null &&
        unitPrice >= 0 &&
        (externalCost ?? 0) >= 0;
  }

  void _showExternalItemInputNotice() {
    _showSalesNotice(
      title: 'Datos incompletos',
      message:
          'Completa datos válidos: nombre, cantidad mayor que 0, costo y precio no negativos.',
      icon: Icons.warning_amber_rounded,
      accent: const Color(0xFFF59E0B),
    );
  }

  void _commitExternalItem({
    String? manualItemType,
    required String name,
    required double qty,
    required UnitOfMeasureModel unit,
    required double unitPrice,
    required double? externalCost,
    int? editIndex,
  }) {
    final editingItem =
        editIndex != null &&
            editIndex >= 0 &&
            editIndex < _items.length &&
            _items[editIndex].isExternal
        ? _items[editIndex]
        : null;

    final commercialPrice = _roundUnitPrice(unitPrice);
    _commitEditorChange(() {
      final next = CotizacionItem(
        manualItemType: manualItemType ?? editingItem?.manualItemType,
        productId: '',
        nombre: name,
        imageUrl: null,
        originalUnitPrice: math.max(editingItem?.effectiveOriginalUnitPrice ?? commercialPrice, commercialPrice),
        unitPrice: commercialPrice,
        qty: qty,
        externalCostUnit: externalCost == null ? null : _roundUnitPrice(externalCost),
        unitCodeSnapshot: unit.code,
        unitNameSnapshot: unit.name,
        unitSymbolSnapshot: unit.symbol,
        unitPrecisionSnapshot: unit.precision,
      );
      if (editingItem != null && editIndex != null) {
        _items[editIndex] = next;
      } else {
        _items.add(next);
      }
      _showDesktopManualItemForm = false;
      _desktopManualEditIndex = null;
    });
  }

  void _setQty(int index, double qty) {
    if (qty <= 0) {
      _commitEditorChange(() => _items.removeAt(index));
      unawaited(_repriceCartForWholesale());
      return;
    }
    _commitEditorChange(() => _items[index] = _items[index].copyWith(qty: qty));
    unawaited(_repriceCartForWholesale());
  }

  Future<void> _setUnitPrice(int index, double price) async {
    if (price < 0) return;
    final manualOverride = _wholesalePriceListsEnabled && !_items[index].isExternal;
    if (manualOverride && !await _ensureDiscountPermission(retainForDocument: true)) return;
    if (!mounted || index >= _items.length) return;
    final roundedPrice = _roundUnitPrice(price);
    ++_wholesalePricingRequest;
    _commitEditorChange(() {
      final current = _items[index];
      _items[index] = current.copyWith(
        originalUnitPrice: _nextOriginalUnitPrice(current, roundedPrice),
        unitPrice: roundedPrice,
        manualUnitPriceOverride: manualOverride || current.manualUnitPriceOverride,
      );
    });
    await _repriceCartForWholesale();
  }

  bool get _wholesalePriceListsEnabled =>
      ref
          .read(companySettingsProvider)
          .valueOrNull
          ?.wholesalePriceListsEnabled ==
      true;

  String? get _effectiveManualPriceListId {
    final value = _manualPriceListId?.trim();
    return value == null || value.isEmpty ? null : value;
  }

  bool get _hasManualPriceListOverride => _effectiveManualPriceListId != null;

  void _rememberWholesalePricingContext() {
    _lastWholesaleManualPriceListId = _effectiveManualPriceListId;
    _lastWholesaleClientId = _selectedClientId;
    _lastWholesaleClientName = _selectedClientName;
    _lastWholesaleClientPhone = _selectedClientPhone;
    _lastWholesaleFiscalCustomerTaxId = _fiscalCustomerTaxId;
    _lastWholesaleFiscalCustomerName = _fiscalCustomerName;
    _lastWholesaleItems = List.of(_items);
  }

  void _restoreWholesalePricingContext() {
    _manualPriceListId = _lastWholesaleManualPriceListId;
    _selectedClientId = _lastWholesaleClientId;
    _selectedClientName = _lastWholesaleClientName;
    _selectedClientPhone = _lastWholesaleClientPhone;
    _fiscalCustomerTaxId = _lastWholesaleFiscalCustomerTaxId;
    _fiscalCustomerName = _lastWholesaleFiscalCustomerName;
    _items
      ..clear()
      ..addAll(_lastWholesaleItems);
  }

  Future<void> _selectManualPriceList(String? priceListId) async {
    if (!_wholesalePriceListsEnabled) return;
    final normalized = priceListId?.trim();
    final next = normalized == null || normalized.isEmpty ? null : normalized;
    if (next != null) {
      final allowed = await ensureAdminAuthorization(
        context,
        ref,
        permission: AppPermission.selectManualPriceList,
        forceAdminAuthorization: true,
        reason: 'Autorizar selección manual de lista de precios',
      );
      if (!allowed || !mounted) return;
    }
    setState(() => _manualPriceListId = next);
    await _repriceCartForWholesale();
  }

  Future<CotizacionItem> _withWholesalePrice(
    CotizacionItem item, {
    required int requestId,
    required String? clientId,
    required String? priceListId,
  }) async {
    if (!_wholesalePriceListsEnabled || item.isExternal) return item;
    final productId = item.productId.trim();
    if (productId.isEmpty) return item;
    final resolved = await ref
        .read(priceListsRepositoryProvider)
        .resolveLine(
          productId: productId,
          qty: item.qty,
          priceListId: priceListId,
          clientId: clientId,
        );
    if (requestId != _wholesalePricingRequest) return item;
    if (resolved.applied) {
      final price = item.manualUnitPriceOverride ? item.unitPrice : resolved.unitPrice;
      return item.copyWith(
        unitPrice: price,
        originalUnitPrice: math.max(resolved.originalUnitPrice, price),
        lineTotalSnapshot: ProductTaxPreviewCalculator.lineAmount(price, item.qty),
      );
    }
    final official = _findOfficialProduct(productId);
    if (official == null) return item;
    final price = item.manualUnitPriceOverride ? item.unitPrice : official.precio;
    return syncBillingItemFiscalFromProduct(
      item.copyWith(
        unitPrice: price,
        originalUnitPrice: math.max(official.precio, price),
        lineTotalSnapshot: ProductTaxPreviewCalculator.lineAmount(price, item.qty),
      ),
      official,
    );
  }

  Future<bool> _repriceCartForWholesale() async {
    final requestId = ++_wholesalePricingRequest;
    if (!_wholesalePriceListsEnabled || _items.isEmpty) {
      _wholesalePricingBusy = false;
      _rememberWholesalePricingContext();
      return true;
    }
    final sourceItems = List<CotizacionItem>.of(_items);
    final clientId = _selectedClientId;
    final priceListId = _effectiveManualPriceListId;
    setState(() => _wholesalePricingBusy = true);
    try {
      final repriced = <CotizacionItem>[];
      for (final item in sourceItems) {
        repriced.add(
          await _withWholesalePrice(
            item,
            requestId: requestId,
            clientId: clientId,
            priceListId: priceListId,
          ),
        );
        if (!mounted || requestId != _wholesalePricingRequest) return false;
      }
      if (!mounted || requestId != _wholesalePricingRequest) return false;
      _commitEditorChange(() {
        _items
          ..clear()
          ..addAll(repriced);
        _wholesalePricingBusy = false;
        _rememberWholesalePricingContext();
      });
      return true;
    } catch (error, stackTrace) {
      debugPrint('Wholesale quotation repricing failed: $error\n$stackTrace');
      if (!mounted || requestId != _wholesalePricingRequest) return false;
      _commitEditorChange(() {
        _restoreWholesalePricingContext();
        _wholesalePricingBusy = false;
      });
      _showSalesNotice(
        title: 'No se actualizaron los precios mayoristas',
        message:
            'Se restauró el último carrito calculado. Verifica la conexión e inténtalo de nuevo.',
        icon: Icons.warning_amber_rounded,
        accent: const Color(0xFFDC2626),
      );
      return false;
    }
  }

  Widget _buildWholesalePriceListSelector({bool compact = false}) {
    if (!_wholesalePriceListsEnabled) return const SizedBox.shrink();
    final listsAsync = ref.watch(priceListsProvider);
    return listsAsync.when(
      loading: () => compact
          ? const LinearProgressIndicator(minHeight: 2)
          : const SizedBox(
              height: 34,
              child: Center(child: LinearProgressIndicator(minHeight: 2)),
            ),
      error: (_, __) => const SizedBox.shrink(),
      data: (lists) {
        final activeLists = lists.where((list) => list.active).toList();
        if (activeLists.isEmpty) return const SizedBox.shrink();
        final selected =
            activeLists.any((list) => list.id == _effectiveManualPriceListId)
            ? _effectiveManualPriceListId
            : null;
        return _QuotePriceListSelector(
          compact: compact,
          selectedId: selected,
          clientListName: null,
          busy: _wholesalePricingBusy,
          lists: activeLists,
          onChanged: _selectManualPriceList,
          phoneCompact: usesNativePhoneLayout(context),
        );
      },
    );
  }

  double? _nextOriginalUnitPrice(CotizacionItem item, double nextUnitPrice) {
    final currentBase = item.originalUnitPrice;
    if (currentBase != null) return math.max(currentBase, nextUnitPrice);
    if (nextUnitPrice < item.unitPrice) return item.unitPrice;
    return null;
  }

  Future<void> _openLineEditor(int index) async {
    if (index < 0 || index >= _items.length) return;
    final item = _items[index];
    final result = await showDialog<_LineEditResult>(
      context: context,
      barrierColor: Colors.black.withValues(alpha: 0.18),
      builder: (dialogContext) => _LineEditDialog(
        item: item,
        money: _money,
        parseAmount: _parseAccountingInput,
        formatAmount: _formatAccountingInput,
      ),
    );
    if (result == null || !mounted) return;
    final manualOverride = _wholesalePriceListsEnabled && !item.isExternal;
    if (result.discountEdited) {
      final allowed = await _ensureDiscountPermission(retainForDocument: manualOverride);
      if (!allowed || !mounted) return;
    }
    ++_wholesalePricingRequest;
    _commitEditorChange(() {
      if (index < 0 || index >= _items.length) return;
      final current = _items[index];
      final base = current.effectiveOriginalUnitPrice;
      final nextPrice = ProductTaxPreviewCalculator.discountedUnitPrice(
        originalPrice: base, discountValue: result.discountValue,
        percentage: result.discountMode == _LineDiscountMode.percent,
      );
      _items[index] = current.copyWith(
        qty: result.qty,
        originalUnitPrice: current.originalUnitPrice ?? base,
        unitPrice: result.discountEdited ? nextPrice : current.unitPrice,
        manualUnitPriceOverride: result.discountEdited
            ? manualOverride && result.discountValue > 0
            : current.manualUnitPriceOverride,
      );
    });
    await _repriceCartForWholesale();
  }

  Future<void> _pickCategory() async {
    final selected = await showGeneralDialog<Set<String>>(
      context: context,
      barrierDismissible: true,
      barrierLabel: 'Filtros de categorias',
      barrierColor: Colors.black.withValues(alpha: 0.22),
      transitionDuration: const Duration(milliseconds: 240),
      pageBuilder: (context, animation, secondaryAnimation) {
        final categories = _categories;
        final theme = Theme.of(context);
        final draft = Set<String>.from(_selectedCategories);

        return Align(
          alignment: Alignment.centerRight,
          child: StatefulBuilder(
            builder: (context, setModalState) {
              void toggleCategory(String category) {
                setModalState(() {
                  if (!draft.remove(category)) draft.add(category);
                });
              }

              return SafeArea(
                child: Material(
                  color: theme.colorScheme.surface,
                  child: SizedBox(
                    width: (MediaQuery.sizeOf(context).width * 0.84).clamp(
                      292.0,
                      380.0,
                    ),
                    height: double.infinity,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 14, 10, 12),
                          child: Row(
                            children: [
                              MobileActionIcon(
                                Icons.filter_alt_outlined,
                                color: theme.colorScheme.primary,
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Text(
                                  'Categorias',
                                  style: theme.textTheme.titleMedium?.copyWith(
                                    fontWeight: FontWeight.w900,
                                  ),
                                ),
                              ),
                              IconButton(
                                tooltip: 'Cerrar',
                                onPressed: () => Navigator.pop(context),
                                icon: const Icon(Icons.close),
                              ),
                            ],
                          ),
                        ),
                        const Divider(height: 1),
                        ListTile(
                          leading: Icon(
                            draft.isEmpty
                                ? Icons.check_box
                                : Icons.check_box_outline_blank,
                            color: draft.isEmpty
                                ? theme.colorScheme.primary
                                : null,
                          ),
                          title: const Text('Todas las categorias'),
                          onTap: () => setModalState(draft.clear),
                        ),
                        Expanded(
                          child: ListView.separated(
                            padding: const EdgeInsets.only(bottom: 10),
                            itemCount: categories.length,
                            separatorBuilder: (_, __) =>
                                const Divider(height: 1),
                            itemBuilder: (context, index) {
                              final category = categories[index];
                              final selectedOption = draft.contains(category);
                              return CheckboxListTile(
                                value: selectedOption,
                                controlAffinity:
                                    ListTileControlAffinity.leading,
                                title: Text(
                                  category,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.bodyMedium?.copyWith(
                                    fontWeight: selectedOption
                                        ? FontWeight.w800
                                        : FontWeight.w600,
                                  ),
                                ),
                                onChanged: (_) => toggleCategory(category),
                              );
                            },
                          ),
                        ),
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                          child: Row(
                            children: [
                              Expanded(
                                child: OutlinedButton(
                                  onPressed: () =>
                                      Navigator.pop(context, <String>{}),
                                  style: OutlinedButton.styleFrom(
                                    shape: const RoundedRectangleBorder(
                                      borderRadius: BorderRadius.zero,
                                    ),
                                  ),
                                  child: const Text('Todas'),
                                ),
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: FilledButton(
                                  onPressed: () => Navigator.pop(
                                    context,
                                    Set<String>.from(draft),
                                  ),
                                  style: FilledButton.styleFrom(
                                    shape: const RoundedRectangleBorder(
                                      borderRadius: BorderRadius.zero,
                                    ),
                                  ),
                                  child: Text(
                                    draft.isEmpty
                                        ? 'Aplicar'
                                        : 'Aplicar (${draft.length})',
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
        );
      },
      transitionBuilder: (context, animation, secondaryAnimation, child) {
        final curved = CurvedAnimation(
          parent: animation,
          curve: Curves.easeOutCubic,
          reverseCurve: Curves.easeInCubic,
        );
        return SlideTransition(
          position: Tween<Offset>(
            begin: const Offset(1, 0),
            end: Offset.zero,
          ).animate(curved),
          child: child,
        );
      },
    );

    if (!mounted || selected == null) return;
    if (_setEquals(selected, _selectedCategories)) return;
    _commitEditorChange(() {
      _selectedCategories
        ..clear()
        ..addAll(selected);
    });
    _applyProductCategoryFilter();
  }

  void _applyProductCategoryFilter() {
    _productSearch.patchFilter(
      'categories',
      _selectedCategories.isEmpty
          ? null
          : _selectedCategories.toList(growable: false),
    );
  }

  Future<void> _openNoteDialog() async {
    final controller = TextEditingController(text: _note);

    String? nextNote;
    try {
      nextNote = await showDialog<String>(
        context: context,
        barrierColor: Colors.black.withValues(alpha: 0.38),
        builder: (dialogContext) {
          final size = MediaQuery.sizeOf(dialogContext);
          final insets = MediaQuery.viewInsetsOf(dialogContext);
          final hasNote = _note.trim().isNotEmpty;
          final isMobile = size.width < 640;
          final horizontalInset = isMobile ? 12.0 : 24.0;
          final verticalInset = isMobile ? 12.0 : 24.0;
          final availableHeight =
              size.height - insets.bottom - (verticalInset * 2);
          final dialogMaxHeight = availableHeight >= 220.0
              ? availableHeight
              : (size.height - insets.bottom - 8.0).clamp(
                  180.0,
                  double.infinity,
                );

          return AnimatedPadding(
            duration: const Duration(milliseconds: 180),
            curve: Curves.easeOutCubic,
            padding: EdgeInsets.only(bottom: insets.bottom),
            child: Dialog(
              insetPadding: EdgeInsets.symmetric(
                horizontal: horizontalInset,
                vertical: verticalInset,
              ),
              backgroundColor: Colors.transparent,
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: 520,
                  maxHeight: dialogMaxHeight.toDouble(),
                ),
                child: Material(
                  color: Colors.white,
                  elevation: 24,
                  shadowColor: Colors.black26,
                  borderRadius: BorderRadius.circular(18),
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(20, 18, 20, 18),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          children: [
                            const Expanded(
                              child: Text(
                                'Agregar nota',
                                style: TextStyle(
                                  color: Color(0xFF0F172A),
                                  fontSize: 20,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                            IconButton(
                              tooltip: 'Cerrar',
                              onPressed: () => Navigator.pop(dialogContext),
                              icon: const Icon(
                                Icons.close_rounded,
                                color: Color(0xFF334155),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        const Text(
                          'Nota para esta factura',
                          style: TextStyle(
                            color: Color(0xFF334155),
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 10),
                        TextField(
                          controller: controller,
                          autofocus: true,
                          minLines: 3,
                          maxLines: 5,
                          maxLength: 500,
                          keyboardType: TextInputType.multiline,
                          textInputAction: TextInputAction.newline,
                          textCapitalization: TextCapitalization.sentences,
                          autocorrect: true,
                          enableSuggestions: true,
                          decoration: InputDecoration(
                            hintText: 'Escribe una nota para esta factura...',
                            filled: true,
                            fillColor: const Color(0xFFF8FAFC),
                            contentPadding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 13,
                            ),
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(12),
                              borderSide: const BorderSide(
                                color: Color(0xFFD7E2EE),
                              ),
                            ),
                            enabledBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(12),
                              borderSide: const BorderSide(
                                color: Color(0xFFD7E2EE),
                              ),
                            ),
                            focusedBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(12),
                              borderSide: const BorderSide(
                                color: Color(0xFF1957E6),
                                width: 1.35,
                              ),
                            ),
                            hintStyle: const TextStyle(
                              color: Color(0xFF94A3B8),
                            ),
                          ),
                        ),
                        const SizedBox(height: 14),
                        Row(
                          children: [
                            if (hasNote)
                              TextButton(
                                onPressed: () =>
                                    Navigator.pop(dialogContext, ''),
                                style: TextButton.styleFrom(
                                  foregroundColor: const Color(0xFFDC2626),
                                ),
                                child: const Text('Eliminar nota'),
                              ),
                            const Spacer(),
                            TextButton(
                              onPressed: () => Navigator.pop(dialogContext),
                              child: const Text('Cancelar'),
                            ),
                            const SizedBox(width: 8),
                            FilledButton(
                              onPressed: () => Navigator.pop(
                                dialogContext,
                                _autocorrectNoteText(controller.text),
                              ),
                              style: FilledButton.styleFrom(
                                backgroundColor: const Color(0xFF1957E6),
                                foregroundColor: Colors.white,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 18,
                                  vertical: 12,
                                ),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(12),
                                ),
                              ),
                              child: const Text('Guardar nota'),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      );
    } finally {
      FocusManager.instance.primaryFocus?.unfocus();
      await _disposeControllersSafely([controller]);
    }

    if (nextNote == null || !mounted) return;
    _commitEditorChange(() => _note = _autocorrectNoteText(nextNote!));
  }

  String _autocorrectNoteText(String input) {
    var text = input.trim();
    if (text.isEmpty) return text;

    const typoFixes = <String, String>{
      'porfavor': 'por favor',
      'insteligencia': 'inteligencia',
      'profeiconal': 'profesional',
      'camara': 'cámara',
      'camaras': 'cámaras',
    };

    typoFixes.forEach((wrong, right) {
      text = text.replaceAll(
        RegExp('\\b${RegExp.escape(wrong)}\\b', caseSensitive: false),
        right,
      );
    });

    text = text.replaceAll(RegExp(r'\s+'), ' ').trim();

    final punctuation = RegExp(r'([.,;:!?])([^\s])');
    text = text.replaceAllMapped(
      punctuation,
      (match) => '${match.group(1)} ${match.group(2)}',
    );

    if (!RegExp(r'[.!?]$').hasMatch(text)) {
      text = '$text.';
    }

    final first = text[0].toUpperCase();
    return '$first${text.substring(1)}';
  }

  Future<void> _createBillingClient() async {
    final created = await openClienteFormAdaptive(
      context,
      useRootNavigator: true,
      requireFiscalData: _activeTicketRequiresFiscalCustomer,
    );
    if (!mounted || created == null) return;
    _commitEditorChange(() {
      _selectedClientId = created.id;
      _selectedClientName = created.nombre;
      _selectedClientPhone = created.telefono;
      _applyClientFiscalPrefill(created);
    });
    unawaited(_repriceCartForWholesale());
    unawaited(_rememberBillingClient(created));
  }

  Future<void> _openClientDialog() async {
    final searchCtrl = TextEditingController();

    List<ClienteModel> clients = const [];
    Timer? searchDebounce;
    int requestId = 0;
    bool loading = true;
    bool dialogOpen = true;
    bool initialLoadQueued = false;
    ClienteModel? detailClient;
    String? error;

    try {
      await showGeneralDialog<void>(
        context: context,
        barrierDismissible: true,
        barrierLabel: 'Seleccionar cliente',
        barrierColor: Colors.transparent,
        transitionDuration: const Duration(milliseconds: 240),
        pageBuilder: (dialogContext, animation, secondaryAnimation) {
          final size = MediaQuery.sizeOf(dialogContext);
          final isDesktop = size.width >= _desktopBreakpoint;
          final panelWidth = isDesktop
              ? size.width >= 1600
                    ? 560.0
                    : size.width >= 1280
                    ? 520.0
                    : (size.width * 0.42).clamp(440.0, 540.0)
              : (size.width * 0.90).clamp(320.0, 430.0);

          return StatefulBuilder(
            builder: (context, setStateDialog) {
              Future<ClienteModel?> openClientFormDrawer({
                String? clienteId,
              }) async {
                if (isDesktop) {
                  return openClienteFormAdaptive(
                    context,
                    clienteId: clienteId,
                    useRootNavigator: true,
                    requireFiscalData: _activeTicketRequiresFiscalCustomer,
                    ecfDocumentType: clienteId == null
                        ? _ecfModeForCheckout()?.code
                        : null,
                  );
                }

                return showGeneralDialog<ClienteModel>(
                  context: context,
                  barrierDismissible: true,
                  barrierLabel: clienteId == null
                      ? 'Crear cliente'
                      : 'Editar cliente',
                  barrierColor: Colors.black.withValues(alpha: 0.22),
                  transitionDuration: const Duration(milliseconds: 240),
                  pageBuilder:
                      (formContext, formAnimation, formSecondaryAnimation) {
                        final width =
                            (MediaQuery.sizeOf(formContext).width * 0.92).clamp(
                              320.0,
                              430.0,
                            );
                        return SafeArea(
                          child: Align(
                            alignment: Alignment.centerRight,
                            child: SizedBox(
                              width: width,
                              height: double.infinity,
                              child: ClienteFormScreen(
                                clienteId: clienteId,
                                returnSavedClient: true,
                                compactDialog: true,
                                requireFiscalData:
                                    _activeTicketRequiresFiscalCustomer,
                                ecfDocumentType: clienteId == null
                                    ? _ecfModeForCheckout()?.code
                                    : null,
                              ),
                            ),
                          ),
                        );
                      },
                  transitionBuilder:
                      (context, animation, secondaryAnimation, child) {
                        final curved = CurvedAnimation(
                          parent: animation,
                          curve: Curves.easeOutCubic,
                          reverseCurve: Curves.easeInCubic,
                        );
                        return SlideTransition(
                          position: Tween<Offset>(
                            begin: const Offset(1, 0),
                            end: Offset.zero,
                          ).animate(curved),
                          child: child,
                        );
                      },
                );
              }

              Future<void> loadClients() async {
                final currentRequest = ++requestId;
                setStateDialog(() {
                  loading = true;
                  error = null;
                });
                try {
                  final rows = await _searchBillingClients(
                    searchCtrl.text.trim(),
                  );
                  if (!mounted || !dialogOpen) return;
                  if (currentRequest != requestId) return;
                  setStateDialog(() {
                    clients = rows;
                    loading = false;
                  });
                } catch (e) {
                  if (!mounted || !dialogOpen) return;
                  if (currentRequest != requestId) return;
                  setStateDialog(() {
                    loading = false;
                    error = userSafeErrorMessage(
                      e,
                      fallback: 'No se pudieron cargar los clientes.',
                    );
                  });
                }
              }

              /// Abre el formulario del cliente en modo edición (mismo id) y,
              /// al guardar, refresca la fila del panel con los datos actualizados
              /// sin crear ni duplicar el cliente. Respeta el owner/companyId
              /// activo porque reutiliza `openClientFormDrawer`/`ClienteFormScreen`.
              Future<void> editClientFromRow(ClienteModel client) async {
                final updated = await openClientFormDrawer(
                  clienteId: client.id,
                );
                if (!mounted ||
                    !dialogOpen ||
                    !context.mounted ||
                    updated == null) {
                  return;
                }
                setStateDialog(() {
                  final idx = clients.indexWhere((c) => c.id == updated.id);
                  if (idx >= 0) {
                    clients = [...clients]..[idx] = updated;
                  } else {
                    clients = [updated, ...clients];
                  }
                  detailClient = null;
                });
                unawaited(_rememberBillingClient(updated));
                if ((_selectedClientId ?? '').trim() == updated.id) {
                  _commitEditorChange(() {
                    _selectedClientName = updated.nombre;
                    _selectedClientPhone = updated.telefono;
                    _applyClientFiscalPrefill(updated);
                  });
                  unawaited(_repriceCartForWholesale());
                }
              }

              void scheduleLoadClients() {
                searchDebounce?.cancel();
                searchDebounce = Timer(
                  const Duration(milliseconds: 220),
                  loadClients,
                );
              }

              if (!initialLoadQueued &&
                  loading &&
                  clients.isEmpty &&
                  error == null) {
                initialLoadQueued = true;
                WidgetsBinding.instance.addPostFrameCallback(
                  (_) => loadClients(),
                );
              }

              // Orden alfabético legible: se ignoran acentos y mayúsculas para
              // que «Ámbar» quede junto a «ambar» y no al final de la lista.
              final filteredClients = List<ClienteModel>.of(clients)
                ..sort(
                  (a, b) => _clientSortKey(
                    a.nombre,
                  ).compareTo(_clientSortKey(b.nombre)),
                );

              final selectedDetailClient = detailClient;
              final content = selectedDetailClient != null
                  ? _QuoteClientInlineDetail(
                      client: selectedDetailClient,
                      onBack: () => setStateDialog(() {
                        detailClient = null;
                      }),
                      onUse: () {
                        _commitEditorChange(() {
                          _selectedClientId = selectedDetailClient.id;
                          _selectedClientName = selectedDetailClient.nombre;
                          _selectedClientPhone = selectedDetailClient.telefono;
                          _applyClientFiscalPrefill(selectedDetailClient);
                        });
                        unawaited(_repriceCartForWholesale());
                        Navigator.pop(context);
                      },
                    )
                  : Column(
                      mainAxisSize: MainAxisSize.max,
                      children: [
                        // Buscador a sangre: ocupa todo el ancho del panel y
                        // queda pegado al título, sin aire lateral.
                        Container(
                          decoration: const BoxDecoration(
                            color: Colors.white,
                            border: Border(
                              bottom: BorderSide(color: Color(0xFFE8EEF5)),
                            ),
                          ),
                          padding: EdgeInsets.fromLTRB(
                            isDesktop ? 16 : 12,
                            8,
                            8,
                            8,
                          ),
                          child: Row(
                            children: [
                              const _BillingPngIcon(
                                asset: _billingSearchIconAsset,
                                size: 18,
                                color: Color(0xFF94A3B8),
                              ),
                              const SizedBox(width: 9),
                              Expanded(
                                child: TextField(
                                  controller: searchCtrl,
                                  textInputAction: TextInputAction.search,
                                  style: const TextStyle(
                                    fontSize: 14,
                                    fontWeight: FontWeight.w600,
                                    color: Color(0xFF0F172A),
                                  ),
                                  cursorColor: const Color(0xFF1957E6),
                                  cursorHeight: 18,
                                  decoration: const InputDecoration(
                                    hintText: 'Buscar cliente',
                                    hintStyle: TextStyle(
                                      fontSize: 13.5,
                                      fontWeight: FontWeight.w500,
                                      color: Color(0xFF94A3B8),
                                    ),
                                    border: InputBorder.none,
                                    enabledBorder: InputBorder.none,
                                    focusedBorder: InputBorder.none,
                                    isDense: true,
                                    contentPadding: EdgeInsets.symmetric(
                                      vertical: 11,
                                    ),
                                  ),
                                  onChanged: (_) {
                                    detailClient = null;
                                    setStateDialog(() {});
                                    scheduleLoadClients();
                                  },
                                  onSubmitted: (_) {
                                    unawaited(loadClients());
                                  },
                                ),
                              ),
                              if (searchCtrl.text.trim().isNotEmpty)
                                IconButton(
                                  tooltip: 'Limpiar búsqueda',
                                  visualDensity: VisualDensity.compact,
                                  iconSize: 18,
                                  color: const Color(0xFF94A3B8),
                                  onPressed: () {
                                    searchCtrl.clear();
                                    detailClient = null;
                                    scheduleLoadClients();
                                    setStateDialog(() {});
                                  },
                                  icon: const Icon(Icons.close_rounded),
                                ),
                              // Crear cliente desde dentro del propio buscador.
                              Tooltip(
                                message: 'Crear cliente',
                                child: Material(
                                  color: const Color(0xFF1957E6),
                                  borderRadius: BorderRadius.circular(9),
                                  child: InkWell(
                                    borderRadius: BorderRadius.circular(9),
                                    onTap: () async {
                                      final overlay = Navigator.of(
                                        context,
                                        rootNavigator: true,
                                      ).overlay;
                                      final created =
                                          await openClientFormDrawer();
                                      if (!mounted ||
                                          !dialogOpen ||
                                          !context.mounted ||
                                          created == null) {
                                        return;
                                      }
                                      _commitEditorChange(() {
                                        _selectedClientId = created.id;
                                        _selectedClientName = created.nombre;
                                        _selectedClientPhone = created.telefono;
                                        _applyClientFiscalPrefill(created);
                                      });
                                      unawaited(_repriceCartForWholesale());
                                      unawaited(
                                        _rememberBillingClient(created),
                                      );
                                      Navigator.pop(context);
                                      // Aviso corto arriba a la derecha: se va
                                      // solo y no tapa el carrito.
                                      AppFeedback.showToastOnOverlay(
                                        overlay,
                                        title: 'Cliente creado',
                                        body:
                                            'Cliente creado y agregado a la factura.',
                                        kind: AppFeedbackKind.success,
                                        duration: const Duration(seconds: 3),
                                      );
                                    },
                                    child: const SizedBox(
                                      width: 34,
                                      height: 34,
                                      child: Center(
                                        child: _BillingPngIcon(
                                          asset: _billingClientAddIconAsset,
                                          size: 17,
                                          color: Colors.white,
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 10),
                        if ((_selectedClientId ?? '').trim().isNotEmpty) ...[
                          Padding(
                            padding: const EdgeInsets.fromLTRB(16, 10, 16, 2),
                            child: Container(
                              padding: const EdgeInsets.fromLTRB(10, 8, 6, 8),
                              decoration: BoxDecoration(
                                color: const Color(0xFFF8FAFC),
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(
                                  color: const Color(0xFFE8EEF5),
                                ),
                              ),
                              child: Row(
                                children: [
                                  _clientInitialsAvatar(_selectedClientName),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    child: Column(
                                      mainAxisSize: MainAxisSize.min,
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        const Text(
                                          'Cliente en esta factura',
                                          style: TextStyle(
                                            fontSize: 10.5,
                                            fontWeight: FontWeight.w600,
                                            letterSpacing: 0.2,
                                            color: Color(0xFF64748B),
                                          ),
                                        ),
                                        const SizedBox(height: 1),
                                        Text(
                                          _selectedClientName,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(
                                            fontSize: 13,
                                            fontWeight: FontWeight.w800,
                                            color: Color(0xFF0F172A),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  TextButton(
                                    onPressed: () {
                                      _commitEditorChange(() {
                                        _selectedClientId = null;
                                        _selectedClientName = 'Sin cliente';
                                        _selectedClientPhone = null;
                                        _fiscalCustomerTaxId = '';
                                        _fiscalCustomerName = '';
                                      });
                                      unawaited(_repriceCartForWholesale());
                                      Navigator.pop(context);
                                    },
                                    style: TextButton.styleFrom(
                                      foregroundColor: const Color(0xFFB91C1C),
                                      textStyle: const TextStyle(
                                        fontSize: 12,
                                        fontWeight: FontWeight.w700,
                                      ),
                                      minimumSize: const Size(0, 30),
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 10,
                                      ),
                                      tapTargetSize:
                                          MaterialTapTargetSize.shrinkWrap,
                                    ),
                                    child: const Text('Quitar'),
                                  ),
                                ],
                              ),
                            ),
                          ),
                          const SizedBox(height: 6),
                        ],
                        if (loading)
                          const LinearProgressIndicator()
                        else if (error != null)
                          Padding(
                            padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                            child: Text(
                              error!,
                              style: TextStyle(
                                color: Theme.of(context).colorScheme.error,
                                fontSize: 12.5,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          )
                        else if (isDesktop)
                          Expanded(
                            child: filteredClients.isEmpty
                                ? _emptyClientsState(clients.isNotEmpty)
                                : ListView.separated(
                                    padding: const EdgeInsets.fromLTRB(
                                      8,
                                      6,
                                      8,
                                      8,
                                    ),
                                    itemCount: filteredClients.length,
                                    separatorBuilder: (context, index) =>
                                        const Divider(
                                          height: 1,
                                          color: Color(0xFFEEF2F7),
                                        ),
                                    itemBuilder: (context, index) {
                                      final client = filteredClients[index];
                                      final createdAt = client.createdAt
                                          ?.toLocal();
                                      final createdLabel = createdAt == null
                                          ? null
                                          : DateFormat(
                                              'dd/MM/yyyy',
                                            ).format(createdAt);
                                      return ListTile(
                                        dense: true,
                                        shape: RoundedRectangleBorder(
                                          borderRadius: BorderRadius.circular(
                                            10,
                                          ),
                                        ),
                                        contentPadding:
                                            const EdgeInsets.symmetric(
                                              horizontal: 10,
                                            ),
                                        leading: _clientInitialsAvatar(
                                          client.nombre,
                                        ),
                                        title: Text(
                                          client.nombre,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(
                                            fontSize: 13.5,
                                            fontWeight: FontWeight.w700,
                                            color: Color(0xFF0F172A),
                                          ),
                                        ),
                                        subtitle: Text(
                                          [
                                            client.telefono,
                                            if (createdLabel != null)
                                              'Creado $createdLabel',
                                          ].join(' · '),
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(
                                            fontSize: 11.5,
                                            color: Color(0xFF64748B),
                                          ),
                                        ),
                                        onTap: () {
                                          _commitEditorChange(() {
                                            _selectedClientId = client.id;
                                            _selectedClientName = client.nombre;
                                            _selectedClientPhone =
                                                client.telefono;
                                            _applyClientFiscalPrefill(client);
                                          });
                                          unawaited(_repriceCartForWholesale());
                                          Navigator.pop(context);
                                        },
                                        trailing: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            TextButton.icon(
                                              onPressed: () =>
                                                  setStateDialog(() {
                                                    detailClient = client;
                                                  }),
                                              style: TextButton.styleFrom(
                                                padding:
                                                    const EdgeInsets.symmetric(
                                                      horizontal: 8,
                                                    ),
                                                minimumSize: const Size(0, 36),
                                                tapTargetSize:
                                                    MaterialTapTargetSize
                                                        .shrinkWrap,
                                              ),
                                              icon: const _BillingPngIcon(
                                                asset:
                                                    _billingClientViewIconAsset,
                                                size: 15,
                                                color: Color(0xFF2563EB),
                                              ),
                                              label: const Text('Ver'),
                                            ),
                                            const SizedBox(width: 2),
                                            TextButton.icon(
                                              onPressed: () =>
                                                  editClientFromRow(client),
                                              style: TextButton.styleFrom(
                                                padding:
                                                    const EdgeInsets.symmetric(
                                                      horizontal: 8,
                                                    ),
                                                minimumSize: const Size(0, 36),
                                                tapTargetSize:
                                                    MaterialTapTargetSize
                                                        .shrinkWrap,
                                              ),
                                              icon: const _BillingPngIcon(
                                                asset:
                                                    _billingClientEditIconAsset,
                                                size: 15,
                                                color: Color(0xFF2563EB),
                                              ),
                                              label: const Text('Editar'),
                                            ),
                                          ],
                                        ),
                                      );
                                    },
                                  ),
                          )
                        else
                          Expanded(
                            child: filteredClients.isEmpty
                                ? _emptyClientsState(clients.isNotEmpty)
                                : ListView.separated(
                                    padding: const EdgeInsets.fromLTRB(
                                      4,
                                      6,
                                      4,
                                      8,
                                    ),
                                    itemCount: filteredClients.length,
                                    separatorBuilder: (context, index) =>
                                        const Divider(
                                          height: 1,
                                          color: Color(0xFFEEF2F7),
                                        ),
                                    itemBuilder: (context, index) {
                                      final client = filteredClients[index];
                                      final createdAt = client.createdAt
                                          ?.toLocal();
                                      final createdLabel = createdAt == null
                                          ? null
                                          : DateFormat(
                                              'dd/MM/yyyy',
                                            ).format(createdAt);
                                      return ListTile(
                                        dense: true,
                                        visualDensity: VisualDensity.compact,
                                        minVerticalPadding: 5,
                                        shape: RoundedRectangleBorder(
                                          borderRadius: BorderRadius.circular(
                                            10,
                                          ),
                                        ),
                                        contentPadding:
                                            const EdgeInsets.symmetric(
                                              horizontal: 6,
                                            ),
                                        leading: _clientInitialsAvatar(
                                          client.nombre,
                                        ),
                                        title: Text(
                                          client.nombre,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(
                                            fontSize: 13.5,
                                            fontWeight: FontWeight.w700,
                                            color: Color(0xFF0F172A),
                                          ),
                                        ),
                                        subtitle: Text(
                                          [
                                            client.telefono,
                                            if (createdLabel != null)
                                              'Creado $createdLabel',
                                          ].join(' · '),
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(
                                            fontSize: 11.5,
                                            color: Color(0xFF64748B),
                                          ),
                                        ),
                                        onTap: () {
                                          _commitEditorChange(() {
                                            _selectedClientId = client.id;
                                            _selectedClientName = client.nombre;
                                            _selectedClientPhone =
                                                client.telefono;
                                            _applyClientFiscalPrefill(client);
                                          });
                                          unawaited(_repriceCartForWholesale());
                                          Navigator.pop(context);
                                        },
                                        trailing: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            IconButton(
                                              tooltip: 'Ver cliente',
                                              onPressed: () =>
                                                  setStateDialog(() {
                                                    detailClient = client;
                                                  }),
                                              visualDensity:
                                                  VisualDensity.compact,
                                              icon: const _BillingPngIcon(
                                                asset:
                                                    _billingClientViewIconAsset,
                                                size: 18,
                                                color: Color(0xFF2563EB),
                                              ),
                                            ),
                                            IconButton(
                                              tooltip: 'Editar cliente',
                                              onPressed: () =>
                                                  editClientFromRow(client),
                                              visualDensity:
                                                  VisualDensity.compact,
                                              icon: const _BillingPngIcon(
                                                asset:
                                                    _billingClientEditIconAsset,
                                                size: 18,
                                                color: Color(0xFF2563EB),
                                              ),
                                            ),
                                          ],
                                        ),
                                      );
                                    },
                                  ),
                          ),
                      ],
                    );

              final actions = [
                if ((_selectedClientId ?? '').trim().isNotEmpty)
                  TextButton.icon(
                    onPressed: () async {
                      final clientId = (_selectedClientId ?? '').trim();
                      if (clientId.isEmpty) return;
                      final updated = await openClientFormDrawer(
                        clienteId: clientId,
                      );
                      if (!mounted ||
                          !dialogOpen ||
                          !context.mounted ||
                          updated == null) {
                        return;
                      }
                      _commitEditorChange(() {
                        _selectedClientId = updated.id;
                        _selectedClientName = updated.nombre;
                        _selectedClientPhone = updated.telefono;
                        _applyClientFiscalPrefill(updated);
                      });
                      unawaited(_repriceCartForWholesale());
                      unawaited(_rememberBillingClient(updated));
                      Navigator.pop(context);
                    },
                    style: TextButton.styleFrom(
                      foregroundColor: const Color(0xFF475569),
                      textStyle: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                      ),
                      minimumSize: const Size(0, 40),
                    ),
                    icon: const Icon(Icons.edit_outlined, size: 16),
                    label: const Text('Editar actual'),
                  ),
              ];

              Widget closeOnEscape({required Widget child}) {
                return CallbackShortcuts(
                  bindings: {
                    const SingleActivator(LogicalKeyboardKey.escape): () =>
                        Navigator.maybePop(context),
                  },
                  child: Focus(autofocus: true, child: child),
                );
              }

              final panel = SizedBox(
                width: panelWidth,
                height: size.height,
                child: Container(
                  decoration: const BoxDecoration(
                    color: Colors.white,
                    boxShadow: [
                      BoxShadow(
                        color: Color(0x260B2A3A),
                        blurRadius: 28,
                        offset: Offset(-10, 0),
                      ),
                    ],
                  ),
                  child: SafeArea(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Padding(
                          padding: const EdgeInsets.fromLTRB(18, 16, 18, 4),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text(
                                'Cliente',
                                style: TextStyle(
                                  fontSize: 15.5,
                                  fontWeight: FontWeight.w800,
                                  letterSpacing: -0.2,
                                  color: Color(0xFF0F172A),
                                ),
                              ),
                              const SizedBox(height: 2),
                              const Text(
                                'Selecciona o crea un cliente',
                                style: TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w500,
                                  color: Color(0xFF64748B),
                                ),
                              ),
                            ],
                          ),
                        ),
                        Expanded(child: content),
                        Padding(
                          padding: const EdgeInsets.fromLTRB(12, 2, 12, 8),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              TextButton(
                                onPressed: () => Navigator.pop(context),
                                style: TextButton.styleFrom(
                                  foregroundColor: const Color(0xFF1957E6),
                                  textStyle: const TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w700,
                                  ),
                                  minimumSize: const Size(0, 40),
                                ),
                                child: const Text('Cerrar'),
                              ),
                              if (actions.isNotEmpty) ...[
                                Container(
                                  width: 1,
                                  height: 14,
                                  color: const Color(0xFFE2E8F0),
                                ),
                                actions.last,
                              ],
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              );

              return Material(
                color: Colors.transparent,
                child: closeOnEscape(
                  child: Stack(
                    children: [
                      Positioned.fill(
                        right: panelWidth,
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: () => Navigator.maybePop(context),
                          child: ClipRect(
                            child: BackdropFilter(
                              filter: ui.ImageFilter.blur(
                                sigmaX: 1.1,
                                sigmaY: 1.1,
                              ),
                              child: Container(
                                color: Colors.white.withValues(alpha: 0.06),
                              ),
                            ),
                          ),
                        ),
                      ),
                      Align(alignment: Alignment.centerRight, child: panel),
                    ],
                  ),
                ),
              );
            },
          );
        },
        transitionBuilder: (context, animation, secondaryAnimation, child) {
          final curved = CurvedAnimation(
            parent: animation,
            curve: Curves.easeOutCubic,
            reverseCurve: Curves.easeInCubic,
          );
          return FadeTransition(
            opacity: Tween<double>(begin: 0, end: 1).animate(curved),
            child: SlideTransition(
              position: Tween<Offset>(
                begin: const Offset(0.08, 0),
                end: Offset.zero,
              ).animate(curved),
              child: child,
            ),
          );
        },
      );
    } finally {
      dialogOpen = false;
      searchDebounce?.cancel();
      await WidgetsBinding.instance.endOfFrame;
      searchCtrl.dispose();
    }
  }

  CotizacionModel _buildDraftCotizacion() {
    final user = ref.read(authStateProvider).user;
    return CotizacionModel(
      id: _editingId ?? _newId(),
      createdAt: _editingCreatedAt ?? DateTime.now(),
      createdByUserId: user?.id,
      createdByUserName: user?.nombreCompleto,
      customerId: _selectedClientId,
      customerName: _selectedClientName,
      customerPhone: _selectedClientPhone,
      priceListId: _effectiveManualPriceListId,
      priceListManualOverride: _hasManualPriceListOverride,
      note: _note,
      includeItbis: _shouldShowItbis,
      itbisRate: _quoteTaxSummary.defaultRate,
      fiscalTaxEnabled: _quoteTaxEnabled,
      fiscalPriceMode: _quoteTaxEnabled
          ? (_currentTaxConfig?.settings.pricesIncludeTax == true
                ? 'TAX_INCLUDED'
                : 'TAX_ADDED')
          : 'NO_TAX',
      taxableBase: _quoteTaxSummary.taxableBase,
      taxAmount: _quoteTaxSummary.taxAmount,
      exemptAmount: _quoteTaxSummary.exemptAmount,
      fiscalDiscountAmount: _effectiveGeneralDiscountAmount,
      totalSnapshot: _total,
      globalDiscountAmount: _effectiveGeneralDiscountAmount,
      items: [..._items],
    );
  }

  /// Clave de orden del nombre: minúsculas y sin acentos, para que la lista de
  /// clientes quede alfabética de verdad («Ángel» antes que «Beatriz»).
  static String _clientSortKey(String value) {
    const from = 'áàäâãéèëêíìïîóòöôõúùüûñç';
    const to = 'aaaaaeeeeiiiiooooouuuunc';
    final buffer = StringBuffer();
    for (final rune in value.toLowerCase().runes) {
      final char = String.fromCharCode(rune);
      final index = from.indexOf(char);
      buffer.write(index >= 0 ? to[index] : char);
    }
    return buffer.toString().trim();
  }

  /// Iniciales del cliente en un círculo neutro: da jerarquía a la fila sin
  /// repetir el mismo icono genérico en todas.
  static Widget _clientInitialsAvatar(String name) {
    final parts = name
        .trim()
        .split(RegExp(r'\s+'))
        .where((part) => part.isNotEmpty)
        .toList();
    final String initials;
    if (parts.isEmpty) {
      initials = '?';
    } else if (parts.length == 1) {
      initials = parts.first.characters.take(2).toString();
    } else {
      initials = parts.first.characters.first + parts[1].characters.first;
    }
    return Container(
      width: 30,
      height: 30,
      alignment: Alignment.center,
      decoration: const BoxDecoration(
        color: Color(0xFFEEF2F7),
        shape: BoxShape.circle,
      ),
      child: Text(
        initials.toUpperCase(),
        style: const TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w800,
          color: Color(0xFF475569),
        ),
      ),
    );
  }

  /// Estado vacío del panel de clientes, con salida clara hacia la creación.
  Widget _emptyClientsState(bool hasClients) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 46,
              height: 46,
              alignment: Alignment.center,
              decoration: const BoxDecoration(
                color: Color(0xFFF1F5F9),
                shape: BoxShape.circle,
              ),
              child: const Icon(
                Icons.person_search_outlined,
                size: 22,
                color: Color(0xFF94A3B8),
              ),
            ),
            const SizedBox(height: 10),
            Text(
              hasClients ? 'Sin coincidencias' : 'Aún no hay clientes',
              style: const TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w700,
                color: Color(0xFF0F172A),
              ),
            ),
            const SizedBox(height: 3),
            Text(
              hasClients
                  ? 'Prueba con otro nombre o teléfono.'
                  : 'Crea el primero con el botón + del buscador.',
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontSize: 11.5,
                height: 1.35,
                color: Color(0xFF64748B),
              ),
            ),
          ],
        ),
      ),
    );
  }

  String _formatWhatsAppSendError(ApiException error, {required bool toAdmin}) {
    final message = error.message.trim();
    final lower = message.toLowerCase();
    final target = toAdmin ? 'a administradores' : 'al cliente';

    if (lower.contains('error interno') ||
        (error.code != null && error.code! >= 500)) {
      return 'No se pudo enviar $target porque el proveedor de WhatsApp reportó un fallo interno temporal. Intenta nuevamente en unos minutos.';
    }

    if (lower.contains('timeout') || lower.contains('tardó')) {
      return 'No se pudo enviar $target porque el servicio de WhatsApp tardó demasiado en responder. Verifica tu conexión e intenta otra vez.';
    }

    if (lower.contains('instancia') ||
        lower.contains('api key') ||
        lower.contains('credenciales')) {
      return 'No se pudo enviar $target por un problema de conexión con la instancia de WhatsApp. Revisa que la sesión esté conectada e intenta nuevamente.';
    }

    if (lower.contains('pdf') && lower.contains('pes')) {
      return 'No se pudo enviar $target porque el PDF es demasiado pesado para WhatsApp. Reduce el tamaño del archivo e intenta de nuevo.';
    }

    return message.isNotEmpty
        ? message
        : 'No se pudo enviar $target por un error inesperado. Intenta nuevamente.';
  }

  Future<void> enviarPdfCotizacionAAdmin({
    required CotizacionModel cotizacion,
    Uint8List? pdfBytes,
  }) async {
    final company = await _getCompanySettingsForPdf();
    final bytes =
        pdfBytes ??
        await buildCotizacionPdf(cotizacion: cotizacion, company: company);
    final dateFmt = DateFormat('yyyyMMdd_HHmm');
    final fileName =
        'cotizacion_${dateFmt.format(cotizacion.createdAt)}_${cotizacion.id.substring(0, 6)}.pdf';

    await _runQuoteApiAction(
      'Enviar PDF de cotización',
      () => ref
          .read(cotizacionesRepositoryProvider)
          .sendWhatsAppQuotation(
            quotationId: cotizacion.id,
            destinationType: 'admin',
            pdfBytes: bytes,
            fileName: fileName,
            messageText: _buildAdminApprovalMessage(cotizacion),
          ),
    );
  }

  Future<void> enviarPdfCotizacionACliente({
    required CotizacionModel cotizacion,
    required Uint8List pdfBytes,
    required BuildContext launchContext,
  }) async {
    final phone = _normalizeWhatsAppLinkPhone(cotizacion.customerPhone);
    if (phone.isEmpty) {
      throw ApiException(
        'El cliente no tiene teléfono válido para abrir WhatsApp.',
      );
    }

    final pdfUrl = await _runQuoteApiAction(
      'Crear enlace PDF de cotización',
      () => ref
          .read(cotizacionesRepositoryProvider)
          .createPdfShareLink(
            quotationId: cotizacion.id,
            pdfBytes: pdfBytes,
            fileName: buildCotizacionPdfFileName(cotizacion),
          ),
    );

    final uri = Uri.https('wa.me', '/$phone', {
      'text': _buildClientWhatsAppLinkMessage(cotizacion, pdfUrl),
    });

    if (!launchContext.mounted) return;
    await safeOpenWhatsApp(
      launchContext,
      uri,
      copiedMessage: 'No se pudo abrir WhatsApp. Enlace de cotización copiado.',
    );
  }

  String _buildAdminApprovalMessage(CotizacionModel cotizacion) {
    final sellerName = (cotizacion.createdByUserName ?? '').trim();
    final safeSellerName = sellerName.isEmpty ? 'El vendedor' : sellerName;
    return '$safeSellerName quiere que confirme esta cotización y que esté en orden.';
  }

  String _normalizeWhatsAppLinkPhone(String? value) {
    var digits = (value ?? '').replaceAll(RegExp(r'[^0-9]'), '').trim();
    if (digits.length == 10 && digits.startsWith(RegExp(r'[268]'))) {
      digits = '1$digits';
    }
    if (digits.length == 11 && digits.startsWith('1')) return digits;
    if (digits.length >= 11 && digits.length <= 15) return digits;
    return '';
  }

  String _buildClientWhatsAppLinkMessage(
    CotizacionModel cotizacion,
    String pdfUrl,
  ) {
    final customerName = cotizacion.customerName.trim().isEmpty
        ? 'cliente'
        : cotizacion.customerName.trim();
    return 'Hola $customerName, te compartimos tu cotización/factura en PDF.\n'
        'Este documento corresponde a tu compra o solicitud en FULLTECH.\n'
        'Puedes abrir el enlace para ver o descargar tu PDF.\n'
        'Cotización: ${cotizacion.id}\n'
        'Total: ${_money(cotizacion.total)}\n'
        'PDF: $pdfUrl';
  }

  String _buildClientInvoiceWhatsAppMessage(SaleModel sale, String pdfUrl) {
    final customerName = (sale.customerName ?? '').trim().isEmpty
        ? 'cliente'
        : sale.customerName!.trim();
    return 'Hola $customerName, te compartimos tu factura en PDF.\n'
        'Este documento corresponde a tu compra en FULLTECH.\n'
        'Puedes abrir el enlace para ver o descargar tu factura.\n'
        'Factura: ${_saleShortId(sale)}\n'
        'Total: ${_money(sale.totalSold)}\n'
        'PDF: $pdfUrl';
  }

  Future<void> _shareRecentSaleInvoiceWithClient({
    required BuildContext launchContext,
    required SaleModel sale,
    required List<int> bytes,
    required String filename,
  }) async {
    try {
      final pdfUrl = await ref
          .read(ventasRepositoryProvider)
          .createInvoicePdfShareLink(
            saleId: sale.id,
            pdfBytes: bytes,
            fileName: filename,
          );

      final uri = Uri(
        scheme: 'whatsapp',
        host: 'send',
        queryParameters: {
          'text': _buildClientInvoiceWhatsAppMessage(sale, pdfUrl),
        },
      );
      if (!launchContext.mounted) return;
      await safeOpenWhatsApp(
        launchContext,
        uri,
        copiedMessage: 'No se pudo abrir WhatsApp. Enlace de factura copiado.',
      );
      if (!launchContext.mounted) return;
      AppFeedback.showToast(
        launchContext,
        title: 'Factura',
        body: 'WhatsApp abierto con la factura.',
      );
    } catch (e) {
      if (!launchContext.mounted) return;
      AppFeedback.showToast(
        launchContext,
        title: 'Factura',
        kind: AppFeedbackKind.error,
        body: userSafeErrorMessage(
          e,
          fallback:
              'No se pudo preparar la factura para WhatsApp. Inténtalo nuevamente.',
        ),
      );
    }
  }

  Future<CompanySettings> _getCompanySettingsForPdf() async {
    final repository = ref.read(companySettingsRepositoryProvider);
    try {
      return await repository.getSettings();
    } catch (error, stackTrace) {
      debugPrint(
        'CotizacionesScreen: usando respaldo de configuración para PDF: $error\n$stackTrace',
      );
      final cached = await repository.getCachedSettings();
      return cached ?? CompanySettings.empty();
    }
  }

  bool _isUuid(String? value) {
    final v = (value ?? '').trim();
    if (v.isEmpty) return false;
    return RegExp(
      r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[1-5][0-9a-fA-F]{3}-[89abAB][0-9a-fA-F]{3}-[0-9a-fA-F]{12}$',
    ).hasMatch(v);
  }

  Future<CotizacionModel> _ensurePersistedQuotationForSend(
    CotizacionModel draft,
  ) async {
    if (_isUuid(draft.id)) return draft;

    final repository = ref.read(cotizacionesRepositoryProvider);
    final saved = _isUuid(_editingId)
        ? await _runQuoteApiAction(
            'Preparar PDF de cotización',
            () => repository.update(_editingId!, draft),
          )
        : await _runQuoteApiAction(
            'Preparar PDF de cotización',
            () => repository.create(draft),
          );

    if (mounted) {
      _commitEditorChange(() {
        _editingId = saved.id;
        _editingCreatedAt = saved.createdAt;
        _selectedClientId = saved.customerId;
        _selectedClientName = saved.customerName;
        _selectedClientPhone = saved.customerPhone;
      });
      _schedulePersistEditorDraft(immediate: true);
    }

    return saved;
  }

  /// Construye el PDF en segundo plano para que el panel se abra al instante.
  Future<Uint8List> _buildQuotePdfBytes(CotizacionModel cotizacion) async {
    final company = await _getCompanySettingsForPdf();
    return buildCotizacionPdf(cotizacion: cotizacion, company: company);
  }

  Future<void> _openPdfPreview() async {
    if (_showWholesalePricingPending()) return;
    if (_items.isEmpty) {
      _showSalesNotice(
        title: 'Ticket vac├¡o',
        message: 'Agrega productos para generar PDF.',
        icon: Icons.picture_as_pdf_outlined,
        accent: const Color(0xFFF59E0B),
      );
      return;
    }
    final allowed = await _ensureQuotePermission('Ver PDF de cotizaci├│n');
    if (!allowed || !mounted) return;

    final cotizacion = _buildDraftCotizacion();
    final fileName = buildCotizacionPdfFileName(cotizacion);
    // La construcción del PDF arranca antes de abrir el panel: la columna
    // aparece al instante y el documento se muestra en cuanto está listo.
    final pdfBytesFuture = _buildQuotePdfBytes(cotizacion);

    if (!mounted) return;

    await showPdfPreviewPanel<void>(
      context: context,
      barrierLabel: 'Vista previa de la cotización',
      builder: (context) {
        var sendingAdminApproval = false;
        var downloadingPdf = false;
        var sharingPdf = false;
        String? dialogNotification;
        bool dialogNotificationIsError = false;
        return StatefulBuilder(
          builder: (context, setDialogState) {
            void showDialogNotification(
              String message, {
              bool isError = false,
            }) {
              if (!context.mounted) return;
              setDialogState(() {
                dialogNotification = message;
                dialogNotificationIsError = isError;
              });
            }

            Future<void> sendAdminApproval() async {
              setDialogState(() => sendingAdminApproval = true);
              try {
                showDialogNotification(
                  'Enviando cotizaci├│n a administradores...',
                );
                final bytes = await pdfBytesFuture;
                final persisted = await _ensurePersistedQuotationForSend(
                  cotizacion,
                );
                await enviarPdfCotizacionAAdmin(
                  cotizacion: persisted,
                  pdfBytes: bytes,
                ).timeout(const Duration(seconds: 25));
                showDialogNotification(
                  'Cotizaci├│n enviada a administradores correctamente.',
                );
              } on TimeoutException {
                showDialogNotification(
                  'Tiempo de espera agotado enviando a administradores.',
                  isError: true,
                );
              } on ApiException catch (e) {
                showDialogNotification(
                  _formatWhatsAppSendError(e, toAdmin: true),
                  isError: true,
                );
              } catch (e) {
                showDialogNotification(
                  userSafeErrorMessage(
                    e,
                    fallback:
                        'No se pudo enviar a administradores. Int├®ntalo nuevamente.',
                  ),
                  isError: true,
                );
              } finally {
                if (context.mounted) {
                  setDialogState(() => sendingAdminApproval = false);
                }
              }
            }

            Future<void> downloadPdf() async {
              setDialogState(() => downloadingPdf = true);
              try {
                final bytes = await pdfBytesFuture;
                final saved = await saveCotizacionPdfToDownloads(
                  bytes: bytes,
                  cotizacion: cotizacion,
                );
                showDialogNotification(
                  saved
                      ? 'Cotización guardada en Descargas como «$fileName».'
                      : 'No se pudo guardar la cotización en Descargas.',
                  isError: !saved,
                );
              } catch (e) {
                showDialogNotification(
                  userSafeErrorMessage(
                    e,
                    fallback:
                        'No se pudo descargar la cotizaci├│n. Int├®ntalo nuevamente.',
                  ),
                  isError: true,
                );
              } finally {
                if (context.mounted) {
                  setDialogState(() => downloadingPdf = false);
                }
              }
            }

            Future<void> runShareAction(_QuotePdfShareAction action) async {
              if (!context.mounted) return;
              switch (action) {
                case _QuotePdfShareAction.sharePdf:
                  setDialogState(() => sharingPdf = true);
                  try {
                    final bytes = await pdfBytesFuture;
                    final outcome = await shareCotizacionPdf(
                      bytes: bytes,
                      cotizacion: cotizacion,
                    );
                    if (outcome == PdfShareOutcome.savedToDownloads) {
                      showDialogNotification(
                        'No se pudo abrir Compartir. El PDF se guardó en la carpeta Descargas.',
                      );
                    } else if (outcome == PdfShareOutcome.failed) {
                      showDialogNotification(
                        'No se pudo compartir el PDF. Inténtalo nuevamente.',
                        isError: true,
                      );
                    }
                  } finally {
                    if (context.mounted) {
                      setDialogState(() => sharingPdf = false);
                    }
                  }
                  break;
                case _QuotePdfShareAction.shareClient:
                  try {
                    showDialogNotification(
                      'Preparando enlace PDF para WhatsApp...',
                    );
                    final bytes = await pdfBytesFuture;
                    final persisted = await _ensurePersistedQuotationForSend(
                      cotizacion,
                    );
                    if (!context.mounted) return;
                    await enviarPdfCotizacionACliente(
                      cotizacion: persisted,
                      pdfBytes: bytes,
                      launchContext: context,
                    ).timeout(const Duration(seconds: 25));
                    showDialogNotification(
                      'WhatsApp abierto con el enlace del PDF.',
                    );
                  } on TimeoutException {
                    showDialogNotification(
                      'Tiempo de espera agotado preparando el enlace del PDF.',
                      isError: true,
                    );
                  } on ApiException catch (e) {
                    showDialogNotification(
                      _formatWhatsAppSendError(e, toAdmin: false),
                      isError: true,
                    );
                  } catch (e) {
                    showDialogNotification(
                      userSafeErrorMessage(
                        e,
                        fallback:
                            'No se pudo enviar el PDF al cliente. Inténtalo nuevamente.',
                      ),
                      isError: true,
                    );
                  }
                  break;
                case _QuotePdfShareAction.save:
                  await downloadPdf();
                  break;
                case _QuotePdfShareAction.admin:
                  await sendAdminApproval();
                  break;
              }
            }

            return Column(
              children: [
                PdfPreviewPanelHeader(
                  title: 'PDF de cotización',
                  onClose: () => Navigator.pop(context),
                ),
                if (dialogNotification != null)
                  Container(
                    width: double.infinity,
                    margin: const EdgeInsets.fromLTRB(10, 0, 10, 8),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: dialogNotificationIsError
                          ? const Color(0xFFFFEBEE)
                          : const Color(0xFFE8F5E9),
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(
                        color: dialogNotificationIsError
                            ? const Color(0xFFE57373)
                            : const Color(0xFF81C784),
                      ),
                    ),
                    child: Text(
                      dialogNotification!,
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: dialogNotificationIsError
                            ? const Color(0xFFB71C1C)
                            : const Color(0xFF1B5E20),
                      ),
                    ),
                  ),
                Expanded(
                  child: FutureBuilder(
                    future: pdfBytesFuture,
                    builder: (context, snapshot) {
                      final ready = snapshot.hasData && !sendingAdminApproval;
                      return PdfPreviewStage(
                        bytes: snapshot.data,
                        errorMessage: snapshot.hasError
                            ? userSafeErrorMessage(
                                snapshot.error!,
                                fallback:
                                    'No se pudo preparar la cotización. Inténtalo nuevamente.',
                              )
                            : null,
                        actions: [
                          PdfPanelActionButton(
                            iconAsset: PdfPanelIcons.share,
                            label: 'Compartir la cotización',
                            busy: sharingPdf,
                            onPressed: ready
                                ? () => unawaited(
                                    runShareAction(
                                      _QuotePdfShareAction.sharePdf,
                                    ),
                                  )
                                : null,
                          ),
                          PdfPanelActionButton(
                            iconAsset: PdfPanelIcons.download,
                            label: 'Descargar la cotización',
                            busy: downloadingPdf,
                            onPressed: ready
                                ? () => unawaited(downloadPdf())
                                : null,
                          ),
                        ],
                      );
                    },
                  ),
                ),
              ],
            );
          },
        );
      },
    );
  }

  List<String> _inventoryCategories() {
    return _catalogCategories(ref.read(inventoryCategoriesProvider).items);
  }

  Future<void> _openInventoryCatalog() async {
    final allowed = await _ensurePosActionPermission(
      AppPermission.editProducts,
      'Crear nuevo producto',
    );
    if (!allowed || !mounted) return;
    final result = await showInventoryProductEditor(
      context,
      categories: _inventoryCategories(),
    );
    if (!mounted || result?.saved != true) return;
    await _loadProducts(forceRemote: true);
    if (!mounted) return;
    _showSalesNotice(
      title: 'Producto creado',
      message: 'El producto se agregó al catálogo y ya está disponible aquí.',
      icon: Icons.check_circle_rounded,
      accent: const Color(0xFF059669),
    );
  }

  Future<void> _openStockAdjustments() async {
    final allowed = await _ensurePosActionPermission(
      AppPermission.addStock,
      'Agregar o ajustar stock',
    );
    if (!allowed || !mounted) return;
    if (_productos.isEmpty) {
      _showSalesNotice(
        title: 'Sin productos',
        message: 'Carga productos antes de ajustar stock.',
        icon: Icons.inventory_2_outlined,
        accent: const Color(0xFFF59E0B),
      );
      return;
    }

    await showInventoryStockAdjustmentsPanel(
      context,
      products: _productos,
      onRefresh: () => _loadProducts(forceRemote: true),
      onSetStock: (product, stock, {warehouseId, currentWarehouseStock}) async {
        await ref
            .read(catalogControllerProvider.notifier)
            .adjustStock(
              product: product,
              stock: stock,
              warehouseId: warehouseId,
              currentWarehouseStock: currentWarehouseStock,
            );
        await _loadProducts(forceRemote: true);
      },
      canAddStock: true,
      showMeasurementUnits:
          ref
              .read(companySettingsProvider)
              .valueOrNull
              ?.measurementUnitsEnabled ==
          true,
    );
    if (!mounted) return;
    await _loadProducts(forceRemote: true);
  }

  Future<void> _openInventoryFloatingActions() async {
    final action = await showGeneralDialog<_InventoryFloatingAction>(
      context: context,
      barrierDismissible: true,
      barrierLabel: 'Acciones de inventario',
      barrierColor: Colors.black.withValues(alpha: 0.16),
      transitionDuration: const Duration(milliseconds: 190),
      pageBuilder: (dialogContext, animation, secondaryAnimation) {
        final width = MediaQuery.sizeOf(dialogContext).width;
        final panelWidth = (width * 0.74).clamp(252.0, 320.0);
        return Align(
          alignment: Alignment.centerRight,
          child: SafeArea(
            child: Material(
              color: Colors.white,
              child: SizedBox(
                width: panelWidth,
                height: double.infinity,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 14, 8, 10),
                      child: Row(
                        children: [
                          const Icon(
                            Icons.inventory_2_outlined,
                            color: Color(0xFF0E5261),
                          ),
                          const SizedBox(width: 10),
                          const Expanded(
                            child: Text(
                              'Inventario',
                              style: TextStyle(
                                fontSize: 18,
                                fontWeight: FontWeight.w900,
                              ),
                            ),
                          ),
                          IconButton(
                            tooltip: 'Cerrar',
                            onPressed: () => Navigator.of(dialogContext).pop(),
                            icon: const Icon(Icons.close_rounded),
                          ),
                        ],
                      ),
                    ),
                    const Divider(height: 1),
                    _InventoryActionDrawerTile(
                      icon: Icons.add_box_outlined,
                      title: 'Agregar producto',
                      subtitle: 'Crear producto nuevo',
                      onTap: () => Navigator.of(
                        dialogContext,
                      ).pop(_InventoryFloatingAction.addProduct),
                    ),
                    _InventoryActionDrawerTile(
                      icon: Icons.tune_outlined,
                      title: 'Ajustar stock',
                      subtitle: 'Sumar o disminuir existencia',
                      onTap: () => Navigator.of(
                        dialogContext,
                      ).pop(_InventoryFloatingAction.adjustStock),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
      transitionBuilder: (context, animation, secondaryAnimation, child) {
        final curved = CurvedAnimation(
          parent: animation,
          curve: Curves.easeOutCubic,
          reverseCurve: Curves.easeInCubic,
        );
        return SlideTransition(
          position: Tween<Offset>(
            begin: const Offset(1, 0),
            end: Offset.zero,
          ).animate(curved),
          child: FadeTransition(opacity: curved, child: child),
        );
      },
    );

    if (!mounted || action == null) return;
    await Future<void>.delayed(const Duration(milliseconds: 120));
    if (!mounted) return;
    switch (action) {
      case _InventoryFloatingAction.addProduct:
        await _openInventoryCatalog();
      case _InventoryFloatingAction.adjustStock:
        await _openStockAdjustments();
    }
  }

  void _openSalesList() {
    context.go(Routes.ventasLista);
  }

  String _saleDateLabel(DateTime? date) {
    return formatRecentSaleDateLabel(date);
  }

  String _saleShortId(SaleModel sale) {
    final id = sale.id.trim();
    if (id.length <= 8) return id;
    return '${id.substring(0, 8)}...';
  }

  String _formatSaleItemQty(SaleItemModel item) => formatQuantityForFeature(
    item.qty,
    unit: item.unitSnapshot,
    showMeasurementUnit:
        ref
            .read(companySettingsProvider)
            .valueOrNull
            ?.measurementUnitsEnabled ==
        true,
    includeUnitForUnit: true,
  );

  Future<void> _openRecentSalesPanel() async {
    final repo = ref.read(ventasRepositoryProvider);
    final now = DateTime.now();
    final from = DateTime(
      now.year,
      now.month,
      now.day,
    ).subtract(const Duration(days: 30));
    final to = DateTime(now.year, now.month, now.day);

    await showGeneralDialog<void>(
      context: context,
      barrierDismissible: true,
      barrierLabel: 'Ventas recientes',
      barrierColor: Colors.black.withValues(alpha: 0.08),
      transitionDuration: const Duration(milliseconds: 180),
      pageBuilder: (dialogContext, animation, secondaryAnimation) {
        return Align(
          alignment: Alignment.centerRight,
          child: RecentSalesPanel(
            loadSales: () async {
              final invoices = await repo.listInvoices(
                from: from,
                to: to,
                includeDeleted: true,
                limit: 20,
              );
              if (invoices.isNotEmpty) return invoices;
              return repo.listSales(
                from: from,
                to: to,
                includeDeleted: true,
                limit: 20,
              );
            },
            money: _money,
            dateLabel: _saleDateLabel,
            shortId: _saleShortId,
            onViewSale: _showRecentSaleDetails,
            onOpenPdf: _openRecentSalePdf,
            onReprintTicket: _reprintRecentSaleTicket,
            onClose: () => Navigator.of(dialogContext).pop(),
            onOpenFullHistory: () {
              Navigator.of(dialogContext).pop();
              _openSalesList();
            },
          ),
        );
      },
      transitionBuilder: (context, animation, secondaryAnimation, child) {
        final curved = CurvedAnimation(
          parent: animation,
          curve: Curves.easeOutCubic,
        );
        return SlideTransition(
          position: Tween<Offset>(
            begin: const Offset(0.08, 0),
            end: Offset.zero,
          ).animate(curved),
          child: FadeTransition(opacity: curved, child: child),
        );
      },
    );
  }

  Future<void> _openRecentSalePdf(SaleModel sale) async {
    final current = sale.paymentMethod == 'credit'
        ? await ref.read(ventasRepositoryProvider).getById(sale.id) : sale;
    final bytes = await ref.read(unifiedTicketPrinterProvider).buildSaleInvoicePdf(sale: current);
    if (!mounted) return;
    final filename = 'factura_${_saleShortId(sale).replaceAll('...', '')}.pdf';
    final downloadFileName = buildPdfDocumentFileName(
      documentKind: 'Factura',
      customerName: sale.customerName,
      fallbackCode: _saleShortId(sale),
    );

    await showPdfPreviewPanel<void>(
      context: context,
      barrierLabel: 'Vista previa de la factura',
      builder: (dialogContext) {
        return Column(
          children: [
            PdfPreviewPanelHeader(
              title: 'PDF factura · ${sale.customerName ?? 'Consumidor Final'}',
              onClose: () => Navigator.of(dialogContext).pop(),
            ),
            Expanded(
              child: PdfPreviewStage(
                bytes: bytes,
                actions: [
                  PdfActionMenu(
                    bytes: bytes,
                    fileName: filename,
                    circular: true,
                    iconAsset: PdfPanelIcons.share,
                    onShareWithClient: (menuContext) =>
                        _shareRecentSaleInvoiceWithClient(
                          launchContext: menuContext,
                          sale: sale,
                          bytes: bytes,
                          filename: filename,
                        ),
                  ),
                  PdfPanelActionButton(
                    iconAsset: PdfPanelIcons.download,
                    label: 'Descargar la factura',
                    onPressed: () async {
                      final saved = await savePdfBytes(
                        bytes: bytes,
                        fileName: downloadFileName,
                      );
                      if (!dialogContext.mounted) return;
                      AppFeedback.showToast(
                        dialogContext,
                        title: 'Factura',
                        body: saved
                            ? 'Factura guardada en Descargas como «$downloadFileName».'
                            : 'No se pudo guardar la factura en Descargas.',
                      );
                    },
                  ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }

  Future<void> _reprintRecentSaleTicket(SaleModel sale) async {
    final result = await ref
        .read(unifiedTicketPrinterProvider)
        .reprintSale(sale: sale, items: sale.items);
    if (!mounted) return;
    AppFeedback.showToast(context, title: 'Impresión', body: result.message);
  }

  void _showRecentSaleDetails(SaleModel sale) {
    showDialog<void>(
      context: context,
      builder: (context) {
        final returned = sale.isDeleted;
        return AlertDialog(
          title: Text('Factura ${_saleShortId(sale)}'),
          content: SizedBox(
            width: 420,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    sale.customerName ?? 'Sin cliente',
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w900,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(_saleDateLabel(sale.saleDate)),
                  const SizedBox(height: 10),
                  Chip(
                    label: Text(returned ? 'Devuelta' : 'Activa'),
                    backgroundColor:
                        (returned
                                ? const Color(0xFFB45309)
                                : const Color(0xFF1957E6))
                            .withValues(alpha: 0.10),
                  ),
                  const Divider(height: 20),
                  for (final item in sale.items)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              '${item.productNameSnapshot} x${_formatSaleItemQty(item)}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          Text(
                            _money(item.subtotalSold),
                            style: const TextStyle(fontWeight: FontWeight.w900),
                          ),
                        ],
                      ),
                    ),
                  const Divider(height: 20),
                  Row(
                    children: [
                      const Text(
                        'Total',
                        style: TextStyle(fontWeight: FontWeight.w900),
                      ),
                      const Spacer(),
                      Text(
                        _money(sale.totalSold),
                        style: const TextStyle(fontWeight: FontWeight.w900),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cerrar'),
            ),
            FilledButton.icon(
              onPressed: () {
                Navigator.pop(context);
                _openSalesList();
              },
              icon: const Icon(Icons.open_in_new_rounded),
              label: const Text('Abrir historial'),
            ),
          ],
        );
      },
    );
  }

  bool _validateCheckoutReady() {
    if (_showWholesalePricingPending()) return false;
    if (_items.isEmpty) {
      _showSalesNotice(
        title: 'Ticket vacío',
        message: 'Agrega al menos un producto al ticket.',
        icon: Icons.shopping_cart_outlined,
        accent: const Color(0xFFF59E0B),
      );
      return false;
    }

    if (!_hasFiscalVoucherReady) {
      _showSalesNotice(
        title: 'Comprobante requerido',
        message:
            _fiscalVoucherValidationMessage ??
            'Revisa los datos fiscales informativos antes de cobrar con ITBIS.',
        icon: Icons.fact_check_outlined,
        accent: const Color(0xFFF59E0B),
      );
      return false;
    }

    return true;
  }

  bool _showWholesalePricingPending() {
    if (!_wholesalePricingBusy) return false;
    _showSalesNotice(
      title: 'Calculando precios',
      message:
          'Espera a que termine el cálculo de precios antes de guardar o cobrar.',
      icon: Icons.hourglass_top_rounded,
      accent: const Color(0xFFF59E0B),
    );
    return true;
  }

  String _checkoutPaymentLabel(_CheckoutPaymentMethod method) => method.label;

  bool _isLocalSale(SaleModel sale) => sale.id.startsWith('local_');

  String _saleSavedNoticeTitle(SaleModel sale) =>
      _isLocalSale(sale) ? 'Venta local' : 'Venta guardada';

  String _saleSavedNoticeMessage(SaleModel sale) => _isLocalSale(sale)
      ? 'Guardada en este equipo. Pendiente de sincronizar.'
      : 'La venta fue guardada y el stock quedó actualizado.';

  // ── Cobro con comprobante electrónico ─────────────────────────────────────

  /// ¿Se puede cobrar con e-CF? Se comprueba ANTES de abrir el cobro.
  ///
  /// Sin tipos disponibles no tiene sentido abrir el diálogo: el cobro
  /// terminaría en un error del backend. Antes que inventar un comprobante, se
  /// avisa y no se cobra.
  Future<bool> _ensureEcfReadyBeforeCheckout() async {
    if (!_ecfActive) return true;
    if (_ecfModeForCheckout() != null) return true;
    _showSalesNotice(
      title: 'Comprobante no disponible',
      message:
          'Esta empresa factura electrónicamente y el punto de venta no pudo '
          'determinar qué comprobante corresponde. Revisa la configuración '
          'e-CF y la numeración autorizada por la DGII antes de cobrar.',
      icon: Icons.receipt_long_outlined,
      accent: const Color(0xFFF59E0B),
    );
    return false;
  }

  /// Confirma el comprobante elegido en el cobro, ya con la venta por cerrar.
  ///
  /// El vencimiento E31 viene de la autorización de la empresa. Normal no pide
  /// datos fiscales ni genera una operación e-CF.
  Future<bool> _confirmEcfModeForSale(EcfPosFiscalMode mode) async {
    if (!_validateElectronicQuantities(mode)) return false;
    if (mode != EcfPosFiscalMode.normal) {
      // Solo las partidas manuales sin clasificar. Las demás no se vuelven a
      // preguntar ni se modifican.
      final pending = <int>[
        for (var index = 0; index < _items.length; index++)
          if (_items[index].isExternal &&
              !const ['PRODUCT', 'SERVICE'].contains(
                _items[index].manualItemType,
              ))
            index,
      ];
      for (var position = 0; position < pending.length; position++) {
        if (!mounted) return false;
        final index = pending[position];
        final item = _items[index];
        String? selection = item.manualItemType;
        final accepted = await showDialog<bool>(
          context: context,
          barrierDismissible: false,
          builder: (dialogContext) => StatefulBuilder(
            builder: (dialogContext, setDialogState) => AlertDialog(
              title: Text(
                pending.length == 1
                    ? 'Producto o servicio'
                    : 'Producto o servicio (${position + 1} de ${pending.length})',
              ),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    item.nombre,
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: 4),
                  const Text(
                    'El comprobante electrónico declara cada partida como bien '
                    'o servicio. Esta selección no controla inventario.',
                    style: TextStyle(
                      fontSize: 12,
                      color: Color(0xFF64748B),
                    ),
                  ),
                  const SizedBox(height: 12),
                  _ManualFiscalTypeSwitch(
                    value: selection,
                    allowUnselected: true,
                    onChanged: (value) =>
                        setDialogState(() => selection = value),
                  ),
                ],
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(dialogContext, false),
                  child: const Text('Cancelar'),
                ),
                FilledButton(
                  onPressed: selection == null
                      ? null
                      : () => Navigator.pop(dialogContext, true),
                  child: const Text('Confirmar'),
                ),
              ],
            ),
          ),
        );
        if (accepted != true || !mounted) return false;
        final chosenType = selection;
        if (chosenType == null) return false;
        _commitEditorChange(
          () => _items[index] = _items[index].copyWith(
            manualItemType: chosenType,
          ),
        );
      }
    }
    if (mode.requiresBuyer &&
        !ecfBuyerIdentityComplete(_ecfBuyerTaxId, _ecfBuyerName)) {
      _showSalesNotice(
        title: 'E31 exige cliente identificado',
        message:
            'La factura de crédito fiscal exige un cliente con RNC/Cédula y '
            'nombre. Selecciona el cliente o cobra como E32 de consumo.',
        icon: Icons.person_off_outlined,
        accent: const Color(0xFFF59E0B),
      );
      return false;
    }
    if (mode == EcfPosFiscalMode.e31 &&
        (_ecfCaps?.e31SequenceDueDate ?? '').isNotEmpty) {
      setState(() => _ecfSequenceDueDate = _ecfCaps!.e31SequenceDueDate);
    } else if (mode == EcfPosFiscalMode.e31 &&
        (_ecfSequenceDueDate ?? '').trim().isEmpty) {
      // Compatibilidad con servidores anteriores que aún no proyectan la fecha.
      final dueDate = await _askEcfSequenceDueDate();
      if (dueDate == null || !mounted) return false;
      setState(() => _ecfSequenceDueDate = dueDate);
    }
    return true;
  }

  /// Pide el vencimiento de la secuencia del E31 (exigido por el contrato).
  Future<String?> _askEcfSequenceDueDate() async {
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: now,
      firstDate: now,
      lastDate: DateTime(now.year + 2, 12, 31),
      helpText: 'Vencimiento de la secuencia (E31)',
    );
    if (picked == null) return null;
    final month = picked.month.toString().padLeft(2, '0');
    final day = picked.day.toString().padLeft(2, '0');
    return '${picked.year}-$month-$day';
  }

  /// Asigna el comprobante electrónico DESPUÉS de guardar la venta.
  ///
  /// La venta ya existe y no se deshace: si la preparación falla se informa con
  /// claridad y el comprobante se puede resolver desde Comprobantes
  /// electrónicos. Nunca se
  /// degrada la venta a «sin comprobante» por un error.
  Future<({String title, String message})?> _applyEcfFiscalMode(
    SaleModel sale,
    EcfPosFiscalMode? mode,
    String? sequenceDueDate,
  ) async {
    if (mode == null || mode == EcfPosFiscalMode.normal) return null;
    // El modo electrónico nunca se convierte en una venta offline.
    if (_isLocalSale(sale)) return (title: 'Comprobante pendiente', message: 'La factura electrónica requiere conexión y una venta confirmada.');
    final repository = ref.read(ecfRepositoryProvider);
    try {
      // La forma de pago fiscal conserva si la venta fue a crédito o al contado.
      final outcome = mode == EcfPosFiscalMode.e31
          ? await repository.prepareFromSale(
              saleId: sale.id,
              paymentType: sale.paymentMethod == 'credit' ? 2 : 1,
              incomeType: 1,
              sequenceDueDate: sequenceDueDate ?? '',
            )
          : await repository.prepareConsumoFromSale(
              saleId: sale.id,
              paymentType: sale.paymentMethod == 'credit' ? 2 : 1,
              incomeType: 1,
            );
      if (!outcome.ok) {
        return (title: 'Comprobante pendiente', message: outcome.message);
      }
      // Emisión automática: si la empresa está autorizada a emitir, el
      // comprobante no se queda preparado. La compuerta fiscal la decide el
      // backend; si bloquea, el documento queda pendiente y recuperable sin
      // duplicados.
      if (_ecfCaps?.emissionPathAvailable == true) {
        final dispatch = await repository.dispatchDosa(outcome.documentId);
        if (!dispatch.ok) {
          return (title: 'Comprobante pendiente', message: dispatch.message);
        }
        if (dispatch.result == 'FISCAL_RESULT_RECORDED' && dispatch.safeCode == 'ECF_DOSA_OBSERVED_CONDITIONALLY_ACCEPTED') {
          return (title: 'Aceptación condicional', message: 'Revisa las observaciones en el historial fiscal.');
        }
        if (dispatch.result != 'FISCAL_RESULT_RECORDED') {
          return (title: 'Seguimiento fiscal pendiente', message: 'Venta guardada. Verifica el resultado del comprobante en el historial.');
        }
      } else {
        return (title: 'Comprobante preparado', message: 'El envío fiscal está pendiente. Puedes consultarlo en el historial.');
      }
      return null;
    } on EcfConnectionException catch (error) {
      return (title: error.noticeTitle, message: error.message);
    } catch (error) {
      return (title: 'Comprobante pendiente', message: 'Venta guardada. Revisa el estado fiscal en el historial.');
    }
  }

  String _billingFinancialFingerprint() => jsonEncode({
    'company': _activeCompanyId(), 'ticket': _activeDesktopTicketId,
    'customer': _selectedClientId, 'quote': _editingId,
    'priceList': _effectiveManualPriceListId, 'manualList': _hasManualPriceListOverride,
    'ecfActive': _ecfActive, 'buyerTaxId': _ecfBuyerTaxId, 'buyerName': _ecfBuyerName,
    'discount': _effectiveGeneralDiscountAmount,
    'taxEnabled': _quoteTaxSummary.taxEnabled,
    'base': _quoteTaxSummary.taxableBase, 'tax': _quoteTaxSummary.taxAmount,
    'exempt': _quoteTaxSummary.exemptAmount, 'total': _total,
    'items': _items.map((item) => item.toCreateDto()).toList(growable: false),
  });

  void _requireCurrentCheckoutAmounts() {
    final captured = _checkoutFinancialSnapshot;
    if (captured != null && captured != _billingFinancialFingerprint()) {
      throw ApiException('Los importes o la configuración del ticket cambiaron mientras revisabas el pago. Vuelve a abrir Cobrar y confirma el nuevo total; no se ha registrado la venta.');
    }
  }

  bool _validateElectronicQuantities(EcfPosFiscalMode? mode) {
    if (mode == null || mode == EcfPosFiscalMode.normal) return true;
    for (final item in _items) {
      if (ecfQuantitySupported(item.qty)) continue;
      _showSalesNotice(title: 'Revisa la cantidad',
        message: '${item.nombre}: el comprobante electrónico admite cantidades con hasta dos decimales. '
            'Ajusta la cantidad antes de cobrar; no se ha registrado la venta.',
        icon: Icons.info_outline_rounded, accent: AppColors.warning);
      return false;
    }
    return true;
  }

  Future<void> _openCheckoutDialog() async {
    if (_finalizingCheckout) return;
    setState(() => _finalizingCheckout = true);
    try {
      await _runCheckoutDialog();
    } catch (error, stackTrace) {
      TraceLog.log('checkout', 'checkout preparation failed', error: error, stackTrace: stackTrace);
      if (mounted) {
        _showSalesNotice(title: 'No se pudo completar',
          message: userSafeErrorMessage(error,
            fallback: 'No se pudo comprobar la caja. Conserva el ticket y vuelve a intentar.'),
          icon: Icons.info_outline_rounded, accent: AppColors.warning);
      }
    } finally {
      _checkoutFinancialSnapshot = null;
      if (mounted) {
        setState(() => _finalizingCheckout = false);
        unawaited(_refreshOpenTicketsFromServer());
      }
    }
  }

  Future<void> _runCheckoutDialog() async {
    if (!_validateCheckoutReady()) return;
    if (!_validateElectronicQuantities(_ecfActive ? _ecfModeForCheckout() : null)) return;
    if (!await _ensureEcfReadyBeforeCheckout()) return;

    final cashState = await _cashStateWithAuthorizationFallback();
    if (cashState == null) return;
    final cashBlock = cashState.checkoutBlockReason();
    if (cashBlock != null) {
      if (!mounted) return;
      _showSalesNotice(
        title: 'Revisa el turno de caja',
        message: cashBlock,
        icon: Icons.lock_outline_rounded,
        accent: const Color(0xFFF59E0B),
      );
      return;
    }
    if (!mounted) return;

    if (!_validateCheckoutReady()) return;
    final checkoutTicketId = _activeDesktopTicketId;
    final checkoutCompanyId = _activeCompanyId();
    _checkoutFinancialSnapshot = _billingFinancialFingerprint();
    final checkoutTotal = _total;
    final result = await showDialog<_CheckoutResult>(
      context: context,
      barrierDismissible: false,
      builder: (context) => _CheckoutPaymentDialog(
        total: checkoutTotal,
        money: _money,
        mobileClientLabel: usesNativePhoneLayout(this.context) ? _phoneClientLabel : null,
        mobilePriceLabel: usesNativePhoneLayout(this.context) ? _phonePriceLabel : null,
        hasCreditCustomer:
            (_selectedClientId ?? '').trim().isNotEmpty &&
            _selectedClientName.trim() != 'Sin cliente',
        ecfModes: _ecfActive ? _ecfModes : const [],
        initialEcfMode: _ecfActive ? _ecfModeForCheckout() : null,
        ecfBuyerComplete: ecfBuyerIdentityComplete(
          _ecfBuyerTaxId,
          _ecfBuyerName,
        ),
        onConfirm: (method) => Navigator.of(context).pop(method),
      ),
    );
    if (result == null) return;
    if (!mounted) return;
    _requireCurrentCheckoutAmounts();
    if (_activeDesktopTicketId != checkoutTicketId || _activeCompanyId() != checkoutCompanyId) {
      _showSalesNotice(title: 'Revisa el ticket',
        message: 'El ticket o la sesión cambió. Revisa la venta antes de cobrar.',
        icon: Icons.info_outline, accent: const Color(0xFFF59E0B));
      return;
    }

    // El comprobante se confirma aquí, con la venta todavía sin crear: el
    // vencimiento de la secuencia electrónica se pide antes y,
    // si se cancelan, no se cobra.
    if (_ecfActive) {
      final chosen = result.ecfMode ?? _ecfModeForCheckout();
      if (chosen == null) {
        _showSalesNotice(
          title: 'Comprobante requerido',
          message:
              'Elige el comprobante electrónico con el que se facturará esta '
              'venta antes de cobrar.',
          icon: Icons.receipt_long_outlined,
          accent: const Color(0xFFF59E0B),
        );
        return;
      }
      if (!await _confirmEcfModeForSale(chosen)) return;
      if (!mounted) return;
      setState(() {
        _selectedEcfMode = chosen;
        // La elección fue explícita: las próximas ventas del mismo ticket no la
        // pisan al cambiar de cliente.
        _ecfModeChosenByUser = true;
      });
    }

    if (!mounted) return;
    await _finalizeCotizacion(checkout: result);
  }

  Future<void> _finalizeCotizacion({_CheckoutResult? checkout}) async {
    _requireCurrentCheckoutAmounts();
    final checkoutTicketId = _activeDesktopTicketId ?? '';
    final checkoutCompanyId = _activeCompanyId();
    final trace = PerfTrace.begin('sale');
    final fiscalMode = _ecfActive ? (checkout?.ecfMode ?? _ecfModeForCheckout()) : null;
    if (!_validateElectronicQuantities(fiscalMode)) {
      trace?.finish(outcome: 'validation_failed');
      return;
    }
    final sequenceDueDate = _ecfSequenceDueDate;
    if (!_validateCheckoutReady()) {
      trace?.finish(outcome: 'validation_failed');
      return;
    }

    final popOnSave =
        (_safeRouteUri()?.queryParameters['popOnSave'] ?? '').trim() == '1';

    // El repositorio vuelve a comprobar la caja antes de reservar el intento:
    // el turno puede cerrarse o vencer mientras el diálogo de pago está abierto.

    final paymentLabel = checkout == null
        ? null
        : _checkoutPaymentLabel(checkout.method);
    final saleNote = [
      if (_note.trim().isNotEmpty) _note.trim(),
      if (paymentLabel != null) 'Pago: $paymentLabel',
    ].join('\n');

    try {
      final saleItems = _buildCheckoutSaleItems();
      trace?.step('build_payload');

      final createdSale = await _createSaleWithAuthorizationFallback(
        checkoutTicketId: checkoutTicketId,
        checkoutCompanyId: checkoutCompanyId,
        checkout: checkout,
        saleNote: saleNote,
        saleItems: saleItems,
      );
      trace?.step('post_sales');
      if (createdSale == null) {
        trace?.finish(outcome: 'not_authorized');
        if (!mounted) return;
        _showSalesNotice(
          title: 'Cobro no autorizado',
          message:
              'La venta no se guardó porque falta autorización para cobrar.',
          icon: Icons.admin_panel_settings_outlined,
          accent: const Color(0xFFF59E0B),
        );
        return;
      }

      // ============================================================
      // 1) UI PRIMERO. El `await` anterior terminó con 2xx: la venta YA está
      //    persistida. Todo lo que el usuario percibe (ticket fuera, aviso
      //    "Venta guardada", invalidación de datos) se hace aquí, antes de
      //    cualquier operación secundaria que pueda tardar segundos (impresión
      //    física, apertura de cajón, consulta extra).
      //
      //    El widget no puede haberse desmontado durante el POST si llegamos
      //    aquí (el POST es awaited y no toca `ref` después), pero se comprueba
      //    por robustez antes de usar `ref`.
      // ============================================================
      if (!mounted) {
        trace?.finish(outcome: 'unmounted_after_commit');
        return;
      }
      if (checkout?.method == _CheckoutPaymentMethod.credit) {
        ref.invalidate(salesCreditsProvider);
      }
      ref.invalidate(ventasControllerProvider);

      // Cobro confirmado y venta persistida: se elimina el DRAFT completado
      // de la lista de tickets abiertos (la venta finalizada permanece en
      // Ventas/historial/NCF). Ante cualquier fallo previo se retornó sin
      // tocar el ticket, para que el usuario pueda corregir/reintentar.
      _commitEditorChange(() => _removeCompletedDesktopTicket(checkoutTicketId));
      _schedulePersistEditorDraft(immediate: true);
      unawaited(_loadProducts(forceRemote: true, silent: true));

      _showSalesNotice(
        title: _saleSavedNoticeTitle(createdSale),
        message: _saleSavedNoticeMessage(createdSale),
        icon: Icons.check_circle_outline_rounded,
        accent: const Color(0xFF1957E6),
      );
      trace?.step('ui_updated');

      // El comprobante electrónico se asigna DESPUÉS de confirmar la venta: es
      // una llamada al proveedor y puede tardar segundos, así que no puede
      // retrasar el aviso al usuario. Un fallo aquí no deshace la venta ni la
      // degrada a «sin comprobante»: se informa y se resuelve desde
      // Comprobantes electrónicos.
      final ecfIssue = await _applyEcfFiscalMode(
        createdSale,
        fiscalMode,
        sequenceDueDate,
      );
      if (!mounted) {
        trace?.finish(outcome: 'unmounted_after_ecf');
        return;
      }
      if (ecfIssue != null) {
        AppFeedback.showToast(
          context,
          title: ecfIssue.title,
          body: ecfIssue.message,
          kind: AppFeedbackKind.warning,
          duration: const Duration(seconds: 4),
          dedupeKey: 'ecf-pending',
        );
      }

      // ============================================================
      // 2) Secundario DESPUÉS de la UI. La impresión puede tardar segundos
      //    (spooler del sistema, impresora térmica, red) y NO debe retrasar ni
      //    la confirmación visual ni la liberación del ticket. Un fallo aquí
      //    jamás altera la venta: solo informa.
      // ============================================================
      if (checkout != null) {
        final printer = ref.read(unifiedTicketPrinterProvider);
        final saleToPrint = _isLocalSale(createdSale)
            ? createdSale
            : createdSale.items.isNotEmpty
            ? createdSale
            : await ref.read(ventasRepositoryProvider).getById(createdSale.id);
        trace?.step('print_prepare');
        final printResult = await printer.printSaleTicket(
          sale: saleToPrint,
          items: saleToPrint.items,
        );
        trace?.step('print');
        if (!printResult.success && mounted) {
          _showSalesNotice(
            title: 'Factura guardada sin imprimir',
            message: printResult.message,
            icon: Icons.print_disabled_outlined,
            accent: const Color(0xFFF59E0B),
          );
        } else if (printResult.warning != null && mounted) {
          // La venta se completó; solo se informa que la caja no se abrió.
          _showSalesNotice(
            title: 'Caja registradora',
            message: printResult.warning!,
            icon: Icons.point_of_sale_outlined,
            accent: const Color(0xFFF59E0B),
          );
        }
      }
      trace?.finish(outcome: 'ok');
    } catch (e, stackTrace) {
      TraceLog.log(
        'checkout',
        'sale could not be confirmed',
        error: e,
        stackTrace: stackTrace,
      );
      trace?.finish(outcome: 'error');
      if (!mounted) return;
      if (e is EcfConnectionException) {
        AppFeedback.showToast(context,
          title: e.noticeTitle,
          body: e.message, kind: AppFeedbackKind.warning,
          duration: const Duration(seconds: 4), dedupeKey: 'ecf-connection');
        return;
      }
      _showSalesNotice(
        title: 'No se pudo completar',
        duration: const Duration(seconds: 15),
        message: userSafeErrorMessage(
          e,
          fallback:
              'No pudimos confirmar el resultado del cobro. Revisa el historial con el encargado antes de volver a cobrar.',
        ),
        icon: Icons.info_outline_rounded,
        accent: AppColors.warning,
      );
      return;
    }

    if (!mounted) return;
    if (popOnSave) {
      context.pop(true);
    }
  }

  Future<CashGateState?> _cashStateWithAuthorizationFallback() async {
    try {
      return await ref.read(cashRepositoryProvider).state();
    } catch (error) {
      if (!_isPermissionDenied(error) || !mounted) rethrow;
      final allowed = await ensureAdminAuthorization(
        context,
        ref,
        permission: AppPermission.viewSales,
        forceAdminAuthorization: true,
        reason: 'Autorizar caja para facturar',
      );
      if (!mounted || !allowed) return null;
      try {
        return await ref.read(cashRepositoryProvider).state();
      } catch (retryError) {
        if (!_isPermissionDenied(retryError) || !mounted) rethrow;
        _showSalesNotice(
          title: 'Autorización requerida',
          message:
              'No tienes permiso para esta acción. Verifica los permisos del usuario o autoriza nuevamente.',
          icon: Icons.admin_panel_settings_outlined,
          accent: const Color(0xFFF59E0B),
        );
        return null;
      }
    }
  }

  Future<SaleModel?> _createSaleWithAuthorizationFallback({
    required String checkoutTicketId,
    required String checkoutCompanyId,
    required _CheckoutResult? checkout,
    required String saleNote,
    required List<SaleDraftItem> saleItems,
  }) async {
    try {
      return await _createSaleForCheckout(
        checkoutTicketId: checkoutTicketId,
        checkoutCompanyId: checkoutCompanyId,
        checkout: checkout,
        saleNote: saleNote,
        saleItems: saleItems,
      );
    } catch (error) {
      if (!_isPermissionDenied(error) || !mounted) rethrow;
      final allowed = await ensureAdminAuthorization(
        context,
        ref,
        permission: AppPermission.viewSales,
        forceAdminAuthorization: true,
        reason: 'Autorizar cobro de factura',
      );
      if (!mounted || !allowed) return null;
      return _createSaleForCheckout(
        checkoutTicketId: checkoutTicketId,
        checkoutCompanyId: checkoutCompanyId,
        checkout: checkout,
        saleNote: saleNote,
        saleItems: saleItems,
      );
    }
  }

  Future<SaleModel?> _createSaleForCheckout({
    required String checkoutTicketId,
    required String checkoutCompanyId,
    required _CheckoutResult? checkout,
    required String saleNote,
    required List<SaleDraftItem> saleItems,
  }) async {
    if (checkoutTicketId.isEmpty || checkoutCompanyId.isEmpty ||
        _activeDesktopTicketId != checkoutTicketId || _activeCompanyId() != checkoutCompanyId) {
      throw ApiException('El ticket o la sesión cambió. Revisa la venta antes de cobrar.');
    }
    if (const ['E31', 'E32'].contains(checkout?.ecfMode?.code) && !_ecfActive) {
      throw ApiException('La configuración fiscal cambió. Revisa el comprobante antes de cobrar.');
    }
    // Tipo fiscal EFECTIVO: con impuestos/comprobantes OFF queda vacío → la
    // venta se guarda como Normal y NO se reserva ni consume NCF en el backend.
    final mode = _ecfActive ? (checkout?.ecfMode ?? _ecfModeForCheckout()) : null;
    final voucherType = mode?.code ?? '';
    final currentFinancialSnapshot = _billingFinancialFingerprint();
    if (_needsDocumentDiscountAuthorization &&
        !await _ensureDiscountPermission(retainForDocument: true)) {
      return null;
    }
    if (!mounted) return null;
    _requireCurrentCheckoutAmounts();
    if (currentFinancialSnapshot != _billingFinancialFingerprint()) {
      throw ApiException('El ticket cambió durante la autorización. Revisa el total y vuelve a abrir Cobrar.');
    }
    final tax = _quoteTaxSummary;
    return ref
        .read(ventasRepositoryProvider)
        .createSale(
          clientTicketId: checkoutTicketId,
          sourceQuotationId: (_editingId ?? '').trim().isEmpty
              ? null
              : _editingId,
          customerId: _selectedClientId,
          note: saleNote.isEmpty ? _note : saleNote,
          priceListId: _effectiveManualPriceListId,
          priceListManualOverride: _hasManualPriceListOverride,
          paymentMethod: checkout == null
              ? null
              : switch (checkout.method) {
                  _CheckoutPaymentMethod.cash => 'cash',
                  _CheckoutPaymentMethod.transfer => 'transfer',
                  _CheckoutPaymentMethod.mixed => 'mixed',
                  _CheckoutPaymentMethod.credit => 'credit',
                },
          paymentCashAmount: checkout?.cashAmount,
          paymentTransferAmount: checkout?.transferAmount,
          cashReceived: checkout?.cashReceived,
          changeAmount: checkout?.changeAmount,
          creditAmount: checkout?.creditAmount,
          expectedTotalSold: _roundCurrency(_total),
          globalDiscountAmount: _effectiveGeneralDiscountAmount,
          optimisticTaxableBase: tax.taxableBase,
          optimisticTaxAmount: tax.taxAmount,
          optimisticExemptAmount: tax.exemptAmount,
          optimisticDiscountAmount: _effectiveGeneralDiscountAmount,
          optimisticFiscalTaxEnabled: tax.taxEnabled,
          fiscalVoucherType: voucherType.isEmpty ? null : voucherType,
          sequenceDueDate: mode == EcfPosFiscalMode.e31 ? _ecfSequenceDueDate : null,
          fiscalCustomerTaxId: voucherType.isEmpty
              ? null
              : (_ecfBuyerTaxId ?? '').trim().isEmpty
              ? null
              : (_ecfBuyerTaxId ?? '').trim(),
          fiscalCustomerName: voucherType.isEmpty
              ? null
              : (_ecfBuyerName ?? '').trim().isEmpty
              ? null
              : (_ecfBuyerName ?? '').trim(),
          items: saleItems,
        );
  }

  PreferredSizeWidget _buildDesktopAppBar(
    QuotationAiState? aiState,
    UserModel? user,
  ) {
    final showAiBanner = aiState != null && _shouldShowAiBanner(aiState);
    final settings = _companySettingsCache;
    return FullTechPageHeader(
      title: 'Facturación',
      brandMenu: true,
      preferDrawerLeading: true,
      actions: [
        const CashTurnMenuButton(refined: true),
        const SizedBox(width: 2),
        const SyncStatusMenuButton(iconOnly: true),
        const SizedBox(width: 2),
        if (showAiBanner)
          IconButton(
            tooltip: 'Cerrar comentario IA',
            onPressed: _closeAiBanner,
            icon: const Icon(Icons.close_rounded),
          ),
      ],
      trailing: _CompanyAccountMenu(
        user: user,
        companyName: _compactCompanyDisplayName(settings?.companyName ?? ''),
        logoBase64: settings?.logoBase64?.trim(),
      ),
    );
  }

  PreferredSizeWidget _buildMobileAppBar() {
    return PreferredSize(
      preferredSize: const Size.fromHeight(50),
      child: AnnotatedRegion<SystemUiOverlayStyle>(
        value: const SystemUiOverlayStyle(
          statusBarColor: Color(0xFF2F6BFF),
          statusBarIconBrightness: Brightness.light,
          statusBarBrightness: Brightness.dark,
          systemNavigationBarColor: Color(0xFFF7FAFF),
        ),
        child: DecoratedBox(
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [Color(0xFF2F6BFF), Color(0xFF2472F3)],
            ),
          ),
          child: SafeArea(
            bottom: false,
            child: Material(
              color: Colors.transparent,
              child: SizedBox(
                height: 50,
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    Positioned.fill(
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: Padding(
                          padding: const EdgeInsets.only(left: 8),
                          child: Builder(
                            builder: (context) => BrandedMenuButton(
                              onDark: true,
                              onPressed: () =>
                                  Scaffold.maybeOf(context)?.openDrawer(),
                            ),
                          ),
                        ),
                      ),
                    ),
                    Positioned.fill(
                      child: Align(
                        alignment: Alignment.centerRight,
                        child: Padding(
                          padding: const EdgeInsets.only(right: 6),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const WebSessionActions(),
                              if (usesNativePhoneLayout(context)) ...[
                                const CashTurnMenuButton(mobileHeader: true),
                                const SizedBox(width: 4),
                              ] else
                              _MobileHeaderIconButton(
                                tooltip: 'Escanear producto',
                                onPressed: _openBarcodeScanner,
                                icon: const Icon(
                                  Icons.qr_code_scanner_rounded,
                                  size: 20,
                                ),
                              ),
                              _MobileHeaderIconButton(
                                tooltip: usesNativePhoneLayout(context)
                                    ? 'Venta rápida' : 'Acciones',
                                onPressed: usesNativePhoneLayout(context)
                                    ? _openPhoneQuickSale
                                    : _openMobileActionsDrawer,
                                icon: usesNativePhoneLayout(context)
                                    ? const MobileQuickSaleIcon(
                                        asset: _billingMobileAppBarActionsIconAsset,
                                      )
                                    : const ImageIcon(
                                  AssetImage(
                                    _billingMobileAppBarActionsIconAsset,
                                  ),
                                  size: 20,
                                  color: Colors.white,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildProductStrip({required bool inventoryEnabled}) {
    final phone = usesNativePhoneLayout(context);
    final products = _visibleProducts;
    final snapshot = _productSearch.snapshot;
    final isFiltering =
        _searchCtrl.text.trim().isNotEmpty || _hasCategoryFilter;
    if (products.isEmpty) {
      if (snapshot.isInitialLoading || _loadingProducts) {
        return const Center(child: CircularProgressIndicator());
      }
      if (snapshot.error != null) {
        return Center(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  userSafeErrorMessage(
                    snapshot.error,
                    fallback: 'No se pudieron cargar los productos.',
                  ),
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: const Color(0xFF64748B),
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 10),
                FilledButton.icon(
                  onPressed: () => unawaited(_productSearch.refresh()),
                  icon: const MobileActionIcon(Icons.refresh_rounded),
                  label: const Text('Reintentar'),
                ),
              ],
            ),
          ),
        );
      }
    }
    return products.isEmpty
        ? Center(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24),
              child: Text(
                isFiltering
                    ? 'No hay productos con este filtro'
                    : 'El catálogo se mostrará aquí cuando haya productos disponibles',
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: const Color(0xFF64748B),
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          )
        : InfiniteScrollLoadMoreListener(
            threshold: 240,
            hasMore: snapshot.hasMore,
            isLoadingMore: snapshot.isLoadingMore,
            resetKeys: <Object?>[
              _searchCtrl.text.trim(),
              (_selectedCategories.toList()..sort()).join('|'),
            ],
            onLoadMore: () => unawaited(_productSearch.loadMore()),
            child: GridView.builder(
              padding: const EdgeInsets.fromLTRB(8, 5, 8, 8),
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: phone && MediaQuery.sizeOf(context).width < 320
                    ? 1
                    : 2,
                crossAxisSpacing: 8,
                mainAxisSpacing: 8,
                childAspectRatio: 1.08,
                mainAxisExtent: phone
                    ? math.max(
                        116.0,
                        ((MediaQuery.sizeOf(context).width - 24) / 2) / 1.9,
                          ) +
                          math.max(
                                0,
                                MediaQuery.textScalerOf(context).scale(12) - 12,
                              ) *
                              3
                    : null,
              ),
              itemCount: products.length + (snapshot.isLoadingMore ? 1 : 0),
              itemBuilder: (context, index) {
                if (index >= products.length) {
                  return const Center(
                    child: SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                  );
                }
                final product = products[index];
                return _ProductThumbCard(
                  product: product,
                  onTap: () => _addProduct(product),
                  onImageTap: () => _openProductImagePreview(product),
                  money: _money,
                  showStockState: shouldShowBillingStockState(
                    companyInventoryEnabled: inventoryEnabled,
                    product: product,
                  ),
                  phoneCompact: phone,
                );
              },
            ),
          );
  }

  void _openProductImagePreview(ProductModel product) {
    final user = ref.read(authStateProvider).user;
    final isMobile = MediaQuery.sizeOf(context).width < _desktopBreakpoint;
    final showAdminCost =
        isMobile && user?.appRole == AppRole.admin && product.costAvailable;
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        fullscreenDialog: true,
        builder: (_) => _ProductImagePreviewScreen(
          product: product,
          money: _money,
          showAdminCost: showAdminCost,
        ),
      ),
    );
  }

  bool _isBillingItemExempt(CotizacionItem item) {
    final config = _currentTaxConfig;
    final settings = config?.settings;
    final taxEnabled = settings?.taxEnabled == true;
    if (!taxEnabled) return false;
    final pricesIncludeTax = settings?.pricesIncludeTax ?? true;
    final defaultRate = config?.defaultRate ?? settings?.defaultTaxRate ?? 0.18;
    return ProductTaxPreviewCalculator.calculate(
      price: item.unitPrice,
      quantity: item.qty,
      companyTaxEnabled: taxEnabled,
      companyPricesIncludeTax: pricesIncludeTax,
      companyDefaultTaxRate: defaultRate,
      taxTreatment: item.taxTreatment,
      taxRate: item.effectiveTaxRate,
      taxPriceMode: item.taxPriceMode,
    ).exempt;
  }

  Widget _buildTicketLine({
    required CotizacionItem item,
    required int index,
    required bool isAdmin,
    VoidCallback? onAfterCommit,
  }) {
    final official = item.isExternal
        ? null
        : _findOfficialProduct(item.productId);
    final outOfStock =
        _productUsesPhysicalInventory(official) &&
        (official!.stock == null || official.stock! <= 0);
    return _TicketCompactItem(
      item: item,
      money: _money,
      showCost: isAdmin,
      outOfStock: outOfStock,
      exempt: _isBillingItemExempt(item),
      onEditLine: () => _openLineEditor(index),
      onChangePrice: (value) => _setUnitPrice(index, value),
      onEdit: item.isExternal
          ? () => _openExternalItemDialog(editIndex: index)
          : null,
      onRemove: () {
        if (index < 0 || index >= _items.length) return;
        _commitEditorChange(() => _items.removeAt(index));
        unawaited(_repriceCartForWholesale());
        onAfterCommit?.call();
      },
    );
  }

  String get _phoneClientLabel {
    final name = _selectedClientName.trim();
    return name.isEmpty || name == 'Sin cliente' ? 'Cliente general' : name;
  }

  String? get _phonePriceLabel {
    if (!_wholesalePriceListsEnabled) return null;
    final id = _effectiveManualPriceListId;
    if (id == null) return 'Automático según cliente y cantidad';
    return ref.read(priceListsProvider).valueOrNull
        ?.where((list) => list.id == id).firstOrNull?.name ?? 'Lista seleccionada';
  }

  Widget _buildPhoneSaleDetails({
    required AsyncValue<List<PriceListModel>> priceLists,
    required bool busy,
    required VoidCallback onClient,
    required ValueChanged<EcfPosFiscalMode> onFiscal,
    required ValueChanged<String?> onPrice,
  }) {
    final modes = _ecfModes;
    final ready = _ecfActive && _ecfCaps?.posReady == true && modes.isNotEmpty;
    final selected = _ecfModeForCheckout();
    return Column(
      key: const ValueKey('phone-sale-details'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        MobileSalesSelector(title: 'Cliente', label: _phoneClientLabel,
          icon: Icons.person_outline, iconAsset: 'assets/image/billing/mobile_client.png',
          onTap: busy ? null : onClient),
        MenuAnchor(
          menuChildren: [
            for (final mode in ready ? modes : <EcfPosFiscalMode>[])
              MenuItemButton(onPressed: busy ? null : () => onFiscal(mode),
                child: Text(mode.label)),
          ],
          builder: (context, controller, _) => MobileSalesSelector(
            title: 'Comprobante',
            label: ready ? (selected == EcfPosFiscalMode.normal ? 'Normal' :
                selected?.label ?? 'Elegir comprobante') : (_ecfActive ? 'No disponible' : 'Normal'),
            icon: Icons.receipt_long_outlined,
            onTap: ready && !busy ? () => controller.isOpen ? controller.close() : controller.open() : null,
          ),
        ),
        if (_wholesalePriceListsEnabled)
          priceLists.when(
            loading: () => const Padding(padding: EdgeInsets.only(top: 8),
              child: LinearProgressIndicator(minHeight: 2)),
            error: (_, __) => Padding(padding: const EdgeInsets.only(top: 8),
              child: Text('No se pudieron cargar las listas de precios.',
                style: Theme.of(context).textTheme.bodySmall?.copyWith(color: AppColors.textSecondary))),
            data: (lists) {
              final active = lists.where((list) => list.active).toList();
              if (active.isEmpty) return const SizedBox.shrink();
              final selectedId = active.any((list) => list.id == _effectiveManualPriceListId)
                  ? _effectiveManualPriceListId : null;
              return Padding(padding: const EdgeInsets.only(top: 8),
                child: _QuotePriceListSelector(
                  compact: true, phoneCompact: true, selectedId: selectedId,
                  clientListName: null, busy: busy || _wholesalePricingBusy,
                  lists: active, onChanged: onPrice,
                ));
            },
          ),
      ],
    );
  }

  Future<void> _openPhoneTickets() async {
    _writeActiveDesktopDraft();
    final result = await showGeneralDialog<String>(
      context: context,
      barrierDismissible: true,
      barrierLabel: 'Cerrar tickets',
      barrierColor: AppColors.overlay,
      transitionDuration: const Duration(milliseconds: 180),
      pageBuilder: (dialogContext, _, __) => Align(
        alignment: Alignment.centerRight,
        child: SafeArea(
          child: Material(
            color: AppColors.surface,
            child: SizedBox(
              width: math.min(MediaQuery.sizeOf(dialogContext).width, 380),
              height: double.infinity,
              child: Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 6, 4, 6),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            'Tickets',
                            style: Theme.of(context).textTheme.titleMedium,
                          ),
                        ),
                        IconButton(
                          tooltip: 'Cerrar tickets',
                          onPressed: () => Navigator.of(dialogContext).pop(),
                          icon: const Icon(Icons.close),
                        ),
                      ],
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    child: MobileSalesActionRow(
                      title: 'Nuevo ticket',
                      icon: const Icon(Icons.add, color: AppColors.primary),
                      onTap: () => Navigator.of(dialogContext).pop('__new__'),
                    ),
                  ),
                  Expanded(
                    child: ListView.separated(
                      padding: const EdgeInsets.all(12),
                      itemCount: _desktopTickets.length,
                      separatorBuilder: (_, __) => const Divider(height: 1),
                      itemBuilder: (_, index) {
                        final ticket = _desktopTickets[index];
                        final selected = ticket.id == _activeDesktopTicketId;
                        final settings = _currentTaxConfig?.settings;
                        final summary =
                            ProductTaxPreviewCalculator.calculateCart(
                              lines: [
                                for (final item in ticket.items)
                                  ProductCartTaxLineInput(
                                    price: item.unitPrice,
                                    quantity: item.qty,
                                    taxTreatment: item.taxTreatment,
                                    taxRate: item.effectiveTaxRate,
                                    taxPriceMode: item.taxPriceMode,
                                  ),
                              ],
                              companyTaxEnabled: settings?.taxEnabled == true,
                              companyPricesIncludeTax:
                                  settings?.pricesIncludeTax ?? true,
                              companyDefaultTaxRate:
                                  _currentTaxConfig?.defaultRate ??
                                  settings?.defaultTaxRate ??
                                  0.18,
                              globalDiscountAmount: ticket.globalDiscountAmount,
                            );
                        final client = ticket.selectedClientName.trim();
                        return ListTile(
                          key: ValueKey('phone-ticket-${ticket.id}'),
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 4,
                            vertical: 4,
                          ),
                          selected: selected,
                          leading: Icon(
                            selected
                                ? Icons.check_circle
                                : Icons.receipt_long_outlined,
                            size: 20,
                            color: selected
                                ? AppColors.primary
                                : AppColors.textMuted,
                          ),
                          title: Text(
                            ticket.title.trim().isEmpty
                                ? 'Ticket ${index + 1}'
                                : ticket.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: Text(
                            [
                              if (client.isNotEmpty && client != 'Sin cliente')
                                client,
                              '${ticket.items.length} artículos · ${_money(summary.total)}',
                            ].join('\n'),
                            maxLines: 3,
                            overflow: TextOverflow.ellipsis,
                          ),
                          onTap: () =>
                              Navigator.of(dialogContext).pop(ticket.id),
                          trailing: PopupMenuButton<_FooterTicketAction>(
                            tooltip: 'Opciones del ticket',
                            onSelected: (action) => Navigator.of(dialogContext).pop(
                              action == _FooterTicketAction.rename ? 'rename:${ticket.id}' : 'delete:${ticket.id}'),
                            itemBuilder: (_) => const [
                              PopupMenuItem(value: _FooterTicketAction.rename, child: Text('Editar')),
                              PopupMenuItem(value: _FooterTicketAction.delete, child: Text('Eliminar')),
                            ],
                          ),
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    if (!mounted || result == null) return;
    if (result.startsWith('rename:')) {
      await _renameDesktopTicket(result.substring(7));
      return;
    }
    if (result.startsWith('delete:')) {
      await _deleteDesktopTicket(result.substring(7));
      return;
    }
    if (result == '__new__') {
      _createNewDesktopTicket();
    } else {
      _switchDesktopTicket(result);
    }
  }

  Widget _buildMobileTicketInfoBar() {
    final ticketNumber = _desktopTickets.indexWhere(
      (ticket) => ticket.id == _activeDesktopTicketId,
    );
    final clientLabel = _selectedClientName.trim().isEmpty
        ? 'Sin cliente'
        : _selectedClientName.trim();
    final ticketLabel = _activeTicketLabel;
    final hasClient = clientLabel != 'Sin cliente';
    final primaryLabel = ticketLabel.isEmpty
        ? 'Ticket ${ticketNumber < 0 ? 1 : ticketNumber + 1}'
        : ticketLabel;
    final canExpandTickets = _desktopTickets.length > 1;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 9, 12, 6),
      child: Column(
        children: [
          Row(
            children: [
              Expanded(
                child: _MobileSelectorButton(
                  icon: Icons.receipt_long_outlined,
                  overline: 'Ticket',
                  label: primaryLabel,
                  showDot: canExpandTickets,
                  onTap: canExpandTickets
                      ? () => setState(
                          () => _showMobileTicketDropdown =
                              !_showMobileTicketDropdown,
                        )
                      : _createNewDesktopTicket,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _MobileSelectorButton(
                  icon: Icons.person_outline_rounded,
                  overline: 'Cliente actual',
                  label: hasClient ? clientLabel : 'Cliente general',
                  onTap: _openClientDialog,
                ),
              ),
            ],
          ),
          if (_wholesalePriceListsEnabled) ...[
            const SizedBox(height: 8),
            _buildWholesalePriceListSelector(compact: true),
          ],
        ],
      ),
    );
  }

  Widget _buildPhoneCatalogSearch() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 4),
      child: Row(
        key: const ValueKey('phone-catalog-search-row'),
        children: [
          Expanded(
            child: TextField(
              key: const ValueKey('phone-catalog-search'),
              controller: _searchCtrl,
              focusNode: _mobileSearchFocusNode,
              textInputAction: TextInputAction.search,
              textAlignVertical: TextAlignVertical.center,
              onTapOutside: (_) => _mobileSearchFocusNode.unfocus(),
              onChanged: (_) => _commitEditorChange(() {}),
              onSubmitted: (_) => unawaited(_submitSearchAndAddFirstVisibleProduct()),
              style: Theme.of(context).textTheme.bodySmall,
              decoration: InputDecoration(
                hintText: 'Buscar productos...', isDense: true,
                filled: true, fillColor: AppColors.surface,
                constraints: const BoxConstraints.tightFor(height: 36),
                prefixIcon: const SizedBox(width: 32, height: 36,
                  child: Center(child: ImageIcon(AssetImage('assets/image/billing/mobile_search.png'),
                    color: AppColors.textSecondary, size: 16))),
                prefixIconConstraints: const BoxConstraints.tightFor(width: 32, height: 36),
                suffixIcon: _searchCtrl.text.isEmpty ? null : IconButton(
                  tooltip: 'Limpiar búsqueda', onPressed: _clearSearchQuery,
                  icon: const Icon(Icons.close_rounded, size: 18)),
                suffixIconConstraints: const BoxConstraints.tightFor(width: 36, height: 36),
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(4), borderSide: BorderSide.none),
                enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(4), borderSide: BorderSide.none),
                contentPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
              ),
            ),
          ),
          const SizedBox(width: 4),
          SizedBox(width: 36, height: 36,
            child: Badge(
              isLabelVisible: _hasCategoryFilter,
              child: IconButton(
                key: const ValueKey('phone-catalog-category'),
                tooltip: _hasCategoryFilter ? 'Categorías: $_selectedCategoryLabel' : 'Filtrar productos',
                onPressed: _pickCategory,
                style: IconButton.styleFrom(
                  padding: EdgeInsets.zero,
                  minimumSize: const Size(36, 36),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  backgroundColor: AppColors.surface,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(4))),
                icon: const ImageIcon(AssetImage('assets/image/billing/mobile_category.png'),
                  color: AppColors.primary, size: 22),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMobileSearchBar() {
    final phone = usesNativePhoneLayout(context);
    if (phone) return _buildPhoneCatalogSearch();
    final hasSearchQuery = _searchCtrl.text.trim().isNotEmpty;
    final suffixWidth = hasSearchQuery ? 72.0 : 36.0;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 4),
      child: Container(
        height: 36,
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: Colors.white.withValues(alpha: 0.82)),
          boxShadow: [
            BoxShadow(
              color: const Color(0xFF0F3D8F).withValues(alpha: 0.12),
              blurRadius: 10,
              offset: const Offset(0, 4),
            ),
          ],
        ),
        clipBehavior: Clip.antiAlias,
        child: TextField(
          controller: _searchCtrl,
          focusNode: _mobileSearchFocusNode,
          textInputAction: TextInputAction.search,
          textAlignVertical: TextAlignVertical.center,
          canRequestFocus: true,
          onTapOutside: (_) => _mobileSearchFocusNode.unfocus(),
          onChanged: (_) => _commitEditorChange(() {}),
          onSubmitted: (_) =>
              unawaited(_submitSearchAndAddFirstVisibleProduct()),
          style: const TextStyle(
            color: Color(0xFF1E293B),
            fontSize: 13,
            fontWeight: FontWeight.w500,
          ),
          decoration: InputDecoration(
            isDense: true,
            filled: true,
            fillColor: Colors.white,
            hintText: 'Buscar productos...',
            hintStyle: const TextStyle(
              color: Color(0xFF94A3B8),
              fontSize: 13,
              fontWeight: FontWeight.w400,
            ),
            prefixIcon: phone
              ? const ImageIcon(AssetImage('assets/image/billing/search.png'), color: AppColors.textSecondary, size: 18)
              : const MobileActionIcon(Icons.search_rounded, color: Color(0xFF334155), size: 18),
            prefixIconConstraints: const BoxConstraints(
              minWidth: 34,
              minHeight: 34,
            ),
            suffixIcon: SizedBox(
              width: suffixWidth,
              height: 36,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.end,
                mainAxisSize: MainAxisSize.max,
                children: [
                  if (hasSearchQuery)
                    SizedBox(
                      width: 36,
                      height: 34,
                      child: IconButton(
                        tooltip: 'Limpiar busqueda',
                        onPressed: _clearSearchQuery,
                        padding: EdgeInsets.zero,
                        visualDensity: VisualDensity.compact,
                        style: IconButton.styleFrom(
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                        constraints: const BoxConstraints.tightFor(
                          width: 36,
                          height: 34,
                        ),
                        icon: const Icon(
                          Icons.close_rounded,
                          color: Color(0xFF64748B),
                          size: 18,
                        ),
                      ),
                    ),
                  SizedBox(
                    width: 36,
                    height: 34,
                    child: Stack(
                      clipBehavior: Clip.none,
                      children: [
                        IconButton(
                          tooltip: _hasCategoryFilter
                              ? 'Categorias: $_selectedCategoryLabel'
                              : 'Filtrar productos',
                          onPressed: _pickCategory,
                          padding: EdgeInsets.zero,
                          visualDensity: VisualDensity.compact,
                          constraints: const BoxConstraints.tightFor(
                            width: 36,
                            height: 34,
                          ),
                          icon: phone
                            ? const ImageIcon(AssetImage('assets/image/billing/mobile_category.png'), color: AppColors.primary, size: 19)
                            : const Icon(Icons.tune_rounded, color: Color(0xFF2563EB), size: 19),
                        ),
                        if (_hasCategoryFilter)
                          Positioned(
                            top: 7,
                            right: 7,
                            child: Container(
                              width: 7,
                              height: 7,
                              decoration: BoxDecoration(
                                color: AppColors.error,
                                shape: BoxShape.circle,
                                border: Border.all(
                                  color: Colors.white,
                                  width: 1.2,
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            suffixIconConstraints: BoxConstraints.tightFor(
              width: suffixWidth,
              height: 36,
            ),
            border: InputBorder.none,
            enabledBorder: InputBorder.none,
            focusedBorder: InputBorder.none,
            disabledBorder: InputBorder.none,
            contentPadding: EdgeInsets.zero,
          ),
        ),
      ),
    );
  }

  Widget _buildMobileTicketDropdownOverlay() {
    final theme = Theme.of(context);

    Widget ticketRow(_DesktopTicketDraft ticket, int index) {
      final selected = ticket.id == _activeDesktopTicketId;
      final lines = ticket.items.length;
      final ticketClient = ticket.selectedClientName.trim();
      final subtitle = [
        '$lines articulo(s)',
        if (ticketClient.isNotEmpty && ticketClient != 'Sin cliente')
          ticketClient,
      ].join(' · ');

      return InkWell(
        onTap: () => _switchDesktopTicket(ticket.id),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          child: Row(
            children: [
              Icon(
                selected
                    ? Icons.radio_button_checked
                    : Icons.radio_button_unchecked,
                size: 18,
                color: selected ? const Color(0xFF1957E6) : null,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      ticket.label(index),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        fontSize: 10,
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 4),
              PopupMenuButton<_FooterTicketAction>(
                tooltip: 'Opciones del ticket',
                padding: EdgeInsets.zero,
                iconSize: 18,
                onSelected: (action) {
                  switch (action) {
                    case _FooterTicketAction.rename:
                      unawaited(_renameDesktopTicket(ticket.id));
                      return;
                    case _FooterTicketAction.delete:
                      unawaited(_deleteDesktopTicket(ticket.id));
                      return;
                  }
                },
                itemBuilder: (context) => const [
                  PopupMenuItem(
                    value: _FooterTicketAction.rename,
                    child: _FooterTicketMenuEntry(
                      icon: Icons.edit_outlined,
                      label: 'Editar',
                    ),
                  ),
                  PopupMenuItem(
                    value: _FooterTicketAction.delete,
                    child: _FooterTicketMenuEntry(
                      icon: Icons.delete_outline,
                      label: 'Eliminar',
                    ),
                  ),
                ],
                icon: MobileActionIcon(
                  Icons.more_vert_rounded,
                  color: selected
                      ? const Color(0xFF1957E6)
                      : theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      );
    }

    return Positioned(
      left: 10,
      right: 10,
      top: 62,
      child: Material(
        color: Colors.white,
        elevation: 14,
        shadowColor: Colors.black.withValues(alpha: 0.18),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 178),
          child: ListView.separated(
            padding: EdgeInsets.zero,
            shrinkWrap: true,
            itemCount: _desktopTickets.length,
            separatorBuilder: (_, __) => Divider(
              height: 1,
              color: theme.colorScheme.outlineVariant.withValues(alpha: 0.22),
            ),
            itemBuilder: (context, index) =>
                ticketRow(_desktopTickets[index], index),
          ),
        ),
      ),
    );
  }

  Future<void> _animateMobileCartTo(double extent) async {
    if (mounted) setState(() => _mobileCartExtent = extent);
  }

  Widget _buildMobileDraggableCartSheet(
    UserModel? currentUser, {
    required double collapsedSize,
    required double mediumSize,
    required double expandedSize,
    required double availableHeight,
    required bool keyboardVisible,
  }) {
    final phone = usesNativePhoneLayout(context);
    final isAdmin = currentUser?.appRole == AppRole.admin;
    final itemCount = _items.fold<double>(0, (sum, item) => sum + item.qty);
    final itemCountLabel = itemCount == 1
        ? '1 artículo'
        : '${itemCount % 1 == 0 ? itemCount.toStringAsFixed(0) : itemCount.toStringAsFixed(2)} artículos';
    final hasItems = _items.isNotEmpty;
    final currentExtent = _mobileCartExtent
        .clamp(collapsedSize, expandedSize)
        .toDouble();
    final panelHeight = availableHeight * currentExtent;
    final compactForKeyboard = (keyboardVisible && panelHeight < 210) || (phone && panelHeight < 145);

    void dragCartBy(double delta) {
      if (!hasItems) return;
      final nextExtent = (_mobileCartExtent - delta / availableHeight)
          .clamp(collapsedSize, expandedSize)
          .toDouble();
      if ((nextExtent - _mobileCartExtent).abs() < 0.001) return;
      setState(() => _mobileCartExtent = nextExtent);
    }

    void settleCartDrag() {
      setState(() {
        _mobileCartExtent = _mobileCartExtent
            .clamp(collapsedSize, expandedSize)
            .toDouble();
      });
    }

    Widget cartDragHandle() {
      return SizedBox(
        width: 132,
        height: compactForKeyboard ? 24 : 28,
        child: SizedBox(
          child: Center(
            child: Container(
              width: compactForKeyboard ? 42 : 52,
              height: 4,
              decoration: BoxDecoration(
                gradient: hasItems
                    ? const LinearGradient(
                        begin: Alignment.centerLeft,
                        end: Alignment.centerRight,
                        colors: [Color(0xFF2F6BFF), Color(0xFF26B6E6)],
                      )
                    : null,
                color: hasItems ? null : const Color(0xFFCBD5E1),
                borderRadius: BorderRadius.circular(99),
              ),
            ),
          ),
        ),
      );
    }

    Widget cartHeader() {
      final isCollapsed = _mobileCartExtent <= collapsedSize + 0.04;
      final isExpanded = _mobileCartExtent >= expandedSize - 0.04;
      final nextExtent = isExpanded
          ? mediumSize
          : isCollapsed
          ? mediumSize
          : expandedSize;

      return GestureDetector(
        behavior: HitTestBehavior.opaque,
        onVerticalDragStart: hasItems
            ? (_) => HapticFeedback.selectionClick()
            : null,
        onVerticalDragUpdate: hasItems
            ? (details) => dragCartBy(details.primaryDelta ?? 0)
            : null,
        onVerticalDragEnd: hasItems ? (_) => settleCartDrag() : null,
        onTap: hasItems
            ? () => unawaited(_animateMobileCartTo(nextExtent))
            : null,
        child: phone ? Padding(
          key: const ValueKey('phone-cart-handle'),
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: SizedBox(height: 28, child: Stack(children: [
            Align(alignment: Alignment.center,
              child: KeyedSubtree(key: const ValueKey('phone-cart-drag-indicator'), child: cartDragHandle())),
            Align(alignment: Alignment.centerLeft, child: SizedBox(width: 100,
              child: Text(itemCountLabel, key: const ValueKey('phone-cart-count'),
                maxLines: 1, overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 10, color: AppColors.textSecondary)))),
            Align(alignment: Alignment.centerRight, child: Row(mainAxisSize: MainAxisSize.min, children: [
              if (compactForKeyboard) SizedBox(width: 90, child: Text(_money(_total),
                textAlign: TextAlign.right, maxLines: 1, overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700))),
              const SizedBox(width: 4),
              Icon(isExpanded ? Icons.keyboard_arrow_down : Icons.keyboard_arrow_up, size: 18,
                color: hasItems ? AppColors.textSecondary : AppColors.textMuted),
            ])),
          ])),
        ) : Padding(
          padding: EdgeInsets.fromLTRB(14, compactForKeyboard ? 0 : 1, 12, 4),
          child: Column(
            children: [
              Center(child: cartDragHandle()),
              Row(
                children: [
                  Container(
                    width: 30,
                    height: 30,
                    decoration: BoxDecoration(
                      color: const Color(0xFFEAF1FF),
                      borderRadius: BorderRadius.circular(11),
                      border: Border.all(color: const Color(0xFFD7E5FF)),
                    ),
                    child: const Icon(
                      Icons.shopping_cart_outlined,
                      size: 18,
                      color: Color(0xFF2563EB),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      itemCountLabel,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Color(0xFF0F172A),
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  if (isCollapsed || compactForKeyboard)
                    Flexible(
                      child: Padding(
                        padding: const EdgeInsets.only(right: 8),
                        child: Text(
                          _money(_total),
                          textAlign: TextAlign.right,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Color(0xFF0F172A),
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ),
                  Icon(
                    isExpanded
                        ? Icons.keyboard_arrow_down_rounded
                        : Icons.keyboard_arrow_up_rounded,
                    color: hasItems
                        ? const Color(0xFF0F172A)
                        : const Color(0xFF94A3B8),
                  ),
                ],
              ),
            ],
          ),
        ),
      );
    }

    Widget cartProductsList() {
      if (!hasItems) {
        return const Center(
          child: Text(
            'Toca un producto para agregarlo',
            style: TextStyle(
              color: Color(0xFF64748B),
              fontWeight: FontWeight.w700,
            ),
          ),
        );
      }

      final presentationItems = _editableCartPresentationItems;
      return ListView.separated(
        padding: EdgeInsets.fromLTRB(phone ? 8 : 14, 0, phone ? 8 : 14, 2),
        itemCount: _items.length,
        separatorBuilder: (context, index) =>
            Divider(height: phone ? 4 : 6, thickness: 1, color: const Color(0xFFE8EEF5)),
        itemBuilder: (context, index) => _buildTicketLine(
          item: presentationItems[index],
          index: index,
          isAdmin: isAdmin,
          onAfterCommit: () {
            if (_items.length <= 2) {
              setState(() => _mobileCartExtentInitialized = false);
            }
          },
        ),
      );
    }

    Widget checkoutFooter() {
      if (compactForKeyboard) {
        return Padding(
          padding: EdgeInsets.fromLTRB(phone ? 8 : 14, 0, phone ? 8 : 14, 6),
          child: Row(
            children: [
              Expanded(
                flex: 3,
                child: SizedBox(
                  height: 38,
                  child: OutlinedButton(
                    onPressed: hasItems ? _saveCurrentAsQuotation : null,
                    style: OutlinedButton.styleFrom(
                      foregroundColor: const Color(0xFF2563EB),
                      side: const BorderSide(
                        color: Color(0xFF2563EB),
                        width: 1.2,
                      ),
                      backgroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(horizontal: 6),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(phone ? 4 : 10),
                      ),
                      textStyle: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    child: const Text('Cotizar'),
                  ),
                ),
              ),
              const SizedBox(width: 9),
              Expanded(
                flex: 7,
                child: FilledButton.icon(
                  onPressed: hasItems ? _openCheckoutDialog : null,
                  icon: const Icon(Icons.check_rounded, size: 18),
                  label: const Text('Cobrar'),
                  style: FilledButton.styleFrom(
                    minimumSize: const Size.fromHeight(38),
                    backgroundColor: const Color(0xFF2F6BFF),
                    foregroundColor: Colors.white,
                    disabledBackgroundColor: const Color(0xFF93C5FD),
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(phone ? 4 : 10),
                    ),
                    textStyle: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            ],
          ),
        );
      }

      return Padding(
        key: phone ? const ValueKey('phone-checkout-footer') : null,
        padding: phone ? EdgeInsets.zero : const EdgeInsets.fromLTRB(14, 0, 14, 0),
        child: DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [
                const Color(0xFFEAF2FF).withValues(alpha: 0.78),
                Colors.white,
              ],
            ),
            borderRadius: BorderRadius.circular(phone ? 4 : 14),
            border: Border.all(color: const Color(0xFFDDE7F3)),
            boxShadow: phone ? const [BoxShadow(color: Color(0x220B2A3A),
              blurRadius: 12, offset: Offset(0, -3))] : null,
          ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(9, 5, 9, 6),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Expanded(
                      child: GestureDetector(
                        onTap: _applyGeneralDiscount,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            if (isAdmin) ...[
                              const Text(
                                'Utilidad (i)',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: Color(0xFF64748B),
                                  fontSize: 10,
                                  fontWeight: FontWeight.w400,
                                ),
                              ),
                              Text(
                                _money(_utilityAmount),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  color: Color(0xFF2563EB),
                                  fontSize: 12,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            ] else if (_effectiveGeneralDiscountAmount > 0)
                              Text(
                                'Rebaja ${_money(_effectiveGeneralDiscountAmount)}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  color: Color(0xFF2563EB),
                                  fontSize: 11,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            if (_discountAmount > 0)
                              Text(
                                'Descuento ${_money(_discountAmount)}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  color: Color(0xFF64748B),
                                  fontSize: 10,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Flexible(
                      child: GestureDetector(
                        onTap: _applyGeneralDiscount,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.end,
                          children: [
                            if (_shouldShowItbis)
                              GestureDetector(
                                onTap: () => unawaited(
                                  _openMobileFiscalInvoicePanel(
                                    authorized: true,
                                  ),
                                ),
                                child: Text(
                                  '$_fiscalInvoiceLabel · ITBIS ${_money(_taxAmount)}',
                                  textAlign: TextAlign.right,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    color: Color(0xFF2563EB),
                                    fontSize: 11,
                                    fontWeight: FontWeight.w700,
                                    height: 1.05,
                                  ),
                                ),
                              ),
                            const Text(
                              'Total',
                              style: TextStyle(
                                color: Color(0xFF334155),
                                fontSize: 11,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                            AnimatedSwitcher(
                              duration: const Duration(milliseconds: 180),
                              child: FittedBox(
                                key: ValueKey(_money(_total)),
                                fit: BoxFit.scaleDown,
                                alignment: Alignment.centerRight,
                                child: Text(
                                  _money(_total),
                                  maxLines: 1,
                                  style: const TextStyle(
                                    color: Color(0xFF0F172A),
                                    fontSize: 25,
                                    fontWeight: FontWeight.w800,
                                    height: 1,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Row(
                  children: [
                    Expanded(
                      flex: 3,
                      child: SizedBox(
                        height: phone ? 44 : 40,
                        child: OutlinedButton(
                          onPressed: hasItems ? _saveCurrentAsQuotation : null,
                          style: OutlinedButton.styleFrom(
                            foregroundColor: const Color(0xFF2563EB),
                            side: const BorderSide(
                              color: Color(0xFF2563EB),
                              width: 1.2,
                            ),
                            backgroundColor: Colors.white,
                            padding: const EdgeInsets.symmetric(horizontal: 8),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(phone ? 4 : 11),
                            ),
                            textStyle: const TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          child: const Text('Cotizar'),
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      flex: 7,
                      child: FilledButton.icon(
                        onPressed: hasItems ? _openCheckoutDialog : null,
                        icon: const Icon(Icons.check_rounded, size: 20),
                        label: const Text('Cobrar'),
                        style: FilledButton.styleFrom(
                          minimumSize: Size.fromHeight(phone ? 44 : 40),
                          backgroundColor: const Color(0xFF2F6BFF),
                          foregroundColor: Colors.white,
                          disabledBackgroundColor: const Color(0xFF93C5FD),
                          elevation: phone ? 3 : null,
                          shadowColor: phone ? AppColors.primary.withValues(alpha: 0.25) : null,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(phone ? 4 : 11),
                          ),
                          textStyle: const TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      );
    }

    return Positioned(
      left: 0,
      right: 0,
      bottom: 0,
      height: panelHeight,
      child: Material(
        color: Colors.white,
        elevation: 22,
        shadowColor: const Color(0xFF0F172A).withValues(alpha: 0.26),
        borderRadius: BorderRadius.vertical(top: Radius.circular(phone ? 6 : 20)),
        clipBehavior: Clip.antiAlias,
        child: DecoratedBox(
          decoration: BoxDecoration(
            gradient: const LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [Color(0xFFFFFFFF), Color(0xFFF7FAFF)],
            ),
            borderRadius: BorderRadius.vertical(top: Radius.circular(phone ? 6 : 20)),
            border: Border.all(color: const Color(0xFFDDE7F3)),
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.vertical(top: Radius.circular(phone ? 6 : 20)),
            child: Column(
              children: [
                const SizedBox(
                  height: 3,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.centerLeft,
                        end: Alignment.centerRight,
                        colors: [Color(0xFF2F6BFF), Color(0xFF26B6E6)],
                      ),
                    ),
                  ),
                ),
                cartHeader(),
                Expanded(child: phone && (compactForKeyboard || currentExtent <= collapsedSize + 0.04)
                    ? const SizedBox.shrink() : cartProductsList()),
                checkoutFooter(),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildMobileBody(
    QuotationAiState? aiState,
    UserModel? currentUser, {
    required bool inventoryEnabled,
  }) {
    final phone = usesNativePhoneLayout(context);
    final bannerState = (aiState != null && _shouldShowAiBanner(aiState))
        ? aiState
        : null;
    return LayoutBuilder(
      builder: (context, constraints) {
        final bottomSafe = MediaQuery.viewPaddingOf(context).bottom;
        final keyboardVisible = MediaQuery.viewInsetsOf(context).bottom > 0;
        final lineCount = _items.length;
        final defaultVisibleRows = lineCount <= 2 ? lineCount : 2;
        final cartLineHeight = phone ? 52.0 : 58.0;
        final fiscalTotalsExtraHeight = !keyboardVisible && _shouldShowItbis
            ? 8.0
            : 0.0;
        final collapsedBaseHeight =
            (keyboardVisible ? (phone ? 104.0 : 112.0) : (phone ? 150.0 : 182.0)) + fiscalTotalsExtraHeight;
        final collapsedMaxRatio = keyboardVisible ? 0.24 : 0.28;
        final maxCollapsedCartHeight =
            constraints.maxHeight * collapsedMaxRatio;
        final minCollapsedCartHeight =
            maxCollapsedCartHeight < collapsedBaseHeight
            ? maxCollapsedCartHeight
            : collapsedBaseHeight;
        final collapsedCartHeight = (collapsedBaseHeight + bottomSafe)
            .clamp(minCollapsedCartHeight, maxCollapsedCartHeight)
            .toDouble();
        final collapsedSize = (collapsedCartHeight / constraints.maxHeight)
            .clamp(phone ? 0.14 : 0.20, 0.36)
            .toDouble();
        final mediumCartHeight =
            collapsedCartHeight + (defaultVisibleRows * cartLineHeight);
        final expandedCartHeight =
            collapsedCartHeight + (lineCount * cartLineHeight);
        final mediumSize = (mediumCartHeight / constraints.maxHeight)
            .clamp(collapsedSize, 0.58)
            .toDouble();
        final expandedSize = (expandedCartHeight / constraints.maxHeight)
            .clamp(collapsedSize, 0.82)
            .toDouble();
        if (!_mobileCartExtentInitialized) {
          _mobileCartExtent = lineCount > 0 ? mediumSize : collapsedSize;
          _mobileCartExtentInitialized = true;
        } else if (_mobileCartExtent < collapsedSize ||
            _mobileCartExtent > expandedSize) {
          _mobileCartExtent = _mobileCartExtent
              .clamp(collapsedSize, expandedSize)
              .toDouble();
        }

        return Stack(
          children: [
            Container(
              decoration: const BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  stops: [0.0, 0.14, 0.28, 1.0],
                  colors: [
                    Color(0xFF2472F3),
                    Color(0xFF2F6BFF),
                    Color(0xFFEAF2FF),
                    Color(0xFFF8FBFF),
                  ],
                ),
              ),
              child: Column(
                children: [
                  Stack(
                    clipBehavior: Clip.none,
                    children: [
                      Transform.translate(
                        offset: const Offset(0, -1),
                        child: DecoratedBox(
                          decoration: const BoxDecoration(
                            gradient: LinearGradient(
                              begin: Alignment.topCenter,
                              end: Alignment.bottomCenter,
                              colors: [Color(0xFF2472F3), Color(0xFF2F6BFF)],
                            ),
                            borderRadius: BorderRadius.vertical(
                              bottom: Radius.circular(14),
                            ),
                          ),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (!phone)
                                _buildMobileTicketInfoBar(),
                              Padding(padding: EdgeInsets.only(top: phone ? 6 : 0),
                                child: _buildMobileSearchBar()),
                              if (bannerState != null)
                                Padding(
                                  padding: const EdgeInsets.fromLTRB(
                                    14,
                                    0,
                                    14,
                                    8,
                                  ),
                                  child: AiWarningBanner(
                                    warnings: bannerState.visibleWarnings,
                                    analyzing:
                                        bannerState.analyzing ||
                                        bannerState.loadingRules,
                                    onOpenRule: (warning) => _openAiRelatedRule(
                                      warning.relatedRuleId,
                                      warning.relatedRuleTitle,
                                    ),
                                    onAskAi: _askAiAboutWarning,
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                  if (_productSearch.snapshot.isOffline)
                    _buildMobileOfflineCatalogBanner(),
                  Expanded(
                    child: AnimatedPadding(
                      duration: const Duration(milliseconds: 180),
                      curve: Curves.easeOutCubic,
                      padding: EdgeInsets.only(bottom: collapsedCartHeight),
                      child: _buildProductStrip(inventoryEnabled: inventoryEnabled),
                    ),
                  ),
                ],
              ),
            ),
            if (_showMobileTicketDropdown && _desktopTickets.length > 1)
              _buildMobileTicketDropdownOverlay(),
            _buildMobileDraggableCartSheet(
              currentUser,
              collapsedSize: collapsedSize,
              mediumSize: mediumSize,
              expandedSize: expandedSize,
              availableHeight: constraints.maxHeight,
              keyboardVisible: keyboardVisible,
            ),
          ],
        );
      },
    );
  }

  Widget _buildMobileOfflineCatalogBanner() {
    final theme = Theme.of(context);
    return Container(
      width: double.infinity,
      color: theme.colorScheme.errorContainer,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      child: Row(
        children: [
          Icon(
            Icons.cloud_off_rounded,
            size: 16,
            color: theme.colorScheme.onErrorContainer,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              'Sin conexión: mostrando productos guardados en este dispositivo',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.labelSmall?.copyWith(
                color: theme.colorScheme.onErrorContainer,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          TextButton(
            onPressed: () => unawaited(_productSearch.refresh()),
            style: TextButton.styleFrom(
              visualDensity: VisualDensity.compact,
              padding: const EdgeInsets.symmetric(horizontal: 8),
            ),
            child: const Text('Reintentar'),
          ),
        ],
      ),
    );
  }

  Widget _buildDesktopBody(
    QuotationAiState? aiState,
    UserModel? currentUser, {
    required bool inventoryEnabled,
  }) {
    final isAdmin = currentUser?.appRole == AppRole.admin;
    final bannerState = (aiState != null && _shouldShowAiBanner(aiState))
        ? aiState
        : null;
    final managedCategories = ref.watch(inventoryCategoriesProvider).items;
    final desktopCategories = _catalogCategories(managedCategories);
    return Padding(
      padding: const EdgeInsets.fromLTRB(0, 0, 0, 0),
      child: Column(
        children: [
          if (bannerState != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
              child: AiWarningBanner(
                warnings: bannerState.visibleWarnings,
                analyzing: bannerState.analyzing || bannerState.loadingRules,
                onOpenRule: (warning) => _openAiRelatedRule(
                  warning.relatedRuleId,
                  warning.relatedRuleTitle,
                ),
                onAskAi: _askAiAboutWarning,
              ),
            ),
          Expanded(
            child: LayoutBuilder(
              builder: (context, constraints) {
                final quotePaneWidth = salesDetailPanelWidth(
                  constraints.maxWidth,
                );
                final sidePaneWidth = quotePaneWidth;
                final catalogOverlayWidth =
                    constraints.maxWidth - sidePaneWidth;
                final calculatorPaneWidth = catalogOverlayWidth
                    .clamp(292.0, 330.0)
                    .toDouble();
                final manualPaneWidth = catalogOverlayWidth
                    .clamp(360.0, 420.0)
                    .toDouble();
                final overlayOpen =
                    _showDesktopCalculator || _showDesktopManualItemForm;
                final overlayPaneWidth = _showDesktopManualItemForm
                    ? manualPaneWidth
                    : calculatorPaneWidth;

                return Stack(
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Expanded(
                          child: _DesktopCatalogPane(
                            searchController: _searchCtrl,
                            searchFocusNode: _desktopSearchFocusNode,
                            selectedCategories: _selectedCategories,
                            categories: desktopCategories,
                            managedCategories: managedCategories,
                            allProducts: _productos,
                            visibleProducts: _visibleProducts,
                            pinnedProductIds: _pinnedProductIds,
                            inventoryEnabled: inventoryEnabled,
                            loadingProducts: _loadingProducts,
                            error: _error,
                            hasMore: _productSearch.snapshot.hasMore,
                            loadingMore: _productSearch.snapshot.isLoadingMore,
                            offline: _productSearch.snapshot.isOffline,
                            money: _money,
                            onSearchChanged: () => _commitEditorChange(() {}),
                            onSearchSubmitted: () => unawaited(
                              _submitSearchAndAddFirstVisibleProduct(),
                            ),
                            onToggleCategory: (category) =>
                                _commitEditorChange(() {
                                  if (!_selectedCategories.remove(category)) {
                                    _selectedCategories.add(category);
                                  }
                                  WidgetsBinding.instance.addPostFrameCallback((
                                    _,
                                  ) {
                                    if (mounted) {
                                      _applyProductCategoryFilter();
                                    }
                                  });
                                }),
                            onClearCategories: () => _commitEditorChange(() {
                              _selectedCategories.clear();
                              WidgetsBinding.instance.addPostFrameCallback((_) {
                                if (mounted) _applyProductCategoryFilter();
                              });
                            }),
                            onAddProduct: _addProductFromDesktopCatalog,
                            onTogglePinnedProduct: _togglePinnedProduct,
                            onAddExternalItem: () => _openExternalItemDialog(),
                            onOpenNewProduct: _openInventoryCatalog,
                            onOpenStockAdjustments: _openStockAdjustments,
                            onLoadMore: () =>
                                unawaited(_productSearch.loadMore()),
                            onRetryProducts: () =>
                                unawaited(_productSearch.refresh()),
                          ),
                        ),
                        SizedBox(
                          width: sidePaneWidth,
                          child: KeyedSubtree(
                            key: _desktopCartAnimationTargetKey,
                            child: DesktopSalesDetailPanel(
                              items: _editableCartPresentationItems,
                              selectedCartIndex: _desktopSelectedCartIndex,
                              selectedClientName: _selectedClientName,
                              selectedClientPhone: _selectedClientPhone,
                              includeItbis: _shouldShowItbis,
                              subtotalBeforeDiscount: _subtotalBeforeDiscount,
                              discountAmount: _lineDiscountAmount,
                              generalDiscountAmount:
                                  _effectiveGeneralDiscountAmount,
                              subtotal: _subtotal,
                              itbisAmount: _taxAmount,
                              total: _total,
                              isAdmin: isAdmin,
                              utilityAmount: _utilityAmount,
                              money: _money,
                              priceListSelector:
                                  _buildWholesalePriceListSelector(),
                              ecfSelector: _ecfActive && _ecfCaps?.posReady == true
                                  ? _buildCartEcfSelector()
                                  : null,
                              searchClients: _searchBillingClients,
                              onCreateClient: _createBillingClient,
                              onSelectClient: (client) {
                                _commitEditorChange(() {
                                  _selectedClientId = client.id;
                                  _selectedClientName = client.nombre;
                                  _selectedClientPhone = client.telefono;
                                  _applyClientFiscalPrefill(client);
                                });
                                unawaited(_repriceCartForWholesale());
                              },
                              onClearClient: () {
                                _commitEditorChange(() {
                                  _selectedClientId = null;
                                  _selectedClientName = 'Sin cliente';
                                  _selectedClientPhone = null;
                                  _fiscalCustomerTaxId = '';
                                  _fiscalCustomerName = '';
                                });
                                unawaited(_repriceCartForWholesale());
                              },
                              onOpenHistory: _openRecentSalesPanel,
                              onQuote: _saveCurrentAsQuotation,
                              onPdf: _openPdfPreview,
                              onOpenFiscalData: _shouldShowItbis
                                  ? () => unawaited(
                                      _openMobileFiscalInvoicePanel(
                                        authorized: true,
                                      ),
                                    )
                                  : null,
                              fiscalLabel: _fiscalInvoiceLabel,
                              hasNote: _note.trim().isNotEmpty,
                              onOpenNote: _openNoteDialog,
                              onClear: !_hasEditorContent
                                  ? null
                                  : () {
                                      unawaited(_confirmAndClearSale());
                                    },
                              onFinalize: _openCheckoutDialog,
                              onOpenCalculator: _toggleDesktopCalculator,
                              onApplyGeneralDiscount: _applyGeneralDiscount,
                              onMinusQty: (index) =>
                                  _setQty(index, _items[index].qty - 1),
                              onPlusQty: (index) =>
                                  _setQty(index, _items[index].qty + 1),
                              onChangePrice: _setUnitPrice,
                              onEditLine: _openLineEditor,
                              onEditExternalItem: (index) =>
                                  _openExternalItemDialog(editIndex: index),
                              isOutOfStock: (item) {
                                if (item.isExternal) return false;
                                final official = _findOfficialProduct(
                                  item.productId,
                                );
                                return _productUsesPhysicalInventory(
                                      official,
                                    ) &&
                                    (official!.stock == null ||
                                        official.stock! <= 0);
                              },
                              isItemExempt: _isBillingItemExempt,
                              onRemoveItem: (index) {
                                if (index < 0 || index >= _items.length) {
                                  return;
                                }
                                _commitEditorChange(() {
                                  _items.removeAt(index);
                                  if (_items.isEmpty) {
                                    _desktopSelectedCartIndex = null;
                                  } else if (index >= _items.length) {
                                    _desktopSelectedCartIndex =
                                        _items.length - 1;
                                  }
                                });
                                unawaited(_repriceCartForWholesale());
                              },
                              onSelectItem: (index) => setState(
                                () => _desktopSelectedCartIndex = index,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                    Positioned(
                      left: 0,
                      top: 0,
                      bottom: 0,
                      width: catalogOverlayWidth,
                      child: IgnorePointer(
                        ignoring: !overlayOpen,
                        child: Stack(
                          children: [
                            Positioned.fill(
                              child: AnimatedOpacity(
                                duration: const Duration(milliseconds: 180),
                                curve: Curves.easeOutCubic,
                                opacity: overlayOpen ? 1 : 0,
                                child: GestureDetector(
                                  behavior: HitTestBehavior.opaque,
                                  onTap: () => setState(() {
                                    _showDesktopCalculator = false;
                                    _showDesktopManualItemForm = false;
                                    _desktopManualEditIndex = null;
                                  }),
                                  child: ClipRect(
                                    child: BackdropFilter(
                                      filter: ui.ImageFilter.blur(
                                        sigmaX: 2.6,
                                        sigmaY: 2.6,
                                      ),
                                      child: Container(
                                        color: const Color(
                                          0xFFF8FBFF,
                                        ).withValues(alpha: 0.38),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                            SalesAuxiliaryDock(
                              visible: overlayOpen,
                              width: overlayPaneWidth,
                              child: !overlayOpen
                                  ? const SizedBox.shrink()
                                  : _showDesktopManualItemForm
                                  ? DesktopManualItemPanel(
                                      key: ValueKey(
                                        'manual-${_desktopManualEditIndex ?? 'new'}',
                                      ),
                                      item:
                                          _desktopManualEditIndex != null &&
                                              _desktopManualEditIndex! >= 0 &&
                                              _desktopManualEditIndex! <
                                                  _items.length
                                          ? _items[_desktopManualEditIndex!]
                                          : null,
                                      money: _money,
                                      parseAmount: _parseAccountingInput,
                                      formatAmount: _formatAccountingInput,
                                      isAdmin: isAdmin,
                                      electronicInvoicingEnabled: _ecfActive,
                                      measurementUnitsEnabled:
                                          _measurementUnitsEnabled,
                                      unitOptions: _quickSaleUnitOptions,
                                      onCancel: () => setState(() {
                                        _showDesktopManualItemForm = false;
                                        _desktopManualEditIndex = null;
                                      }),
                                      onSubmit:
                                          ({
                                            required name,
                                            required qty,
                                            required unit,
                                            required unitPrice,
                                            required externalCost,
                                            required manualItemType,
                                          }) {
                                            if (!_validateExternalItemInput(
                                              name: name,
                                              qty: qty,
                                              unit: unit,
                                              unitPrice: unitPrice,
                                              externalCost: externalCost,
                                            )) {
                                              _showExternalItemInputNotice();
                                              return;
                                            }
                                            _commitExternalItem(
                                              name: name,
                                              manualItemType: manualItemType,
                                              qty: qty,
                                              unit: unit,
                                              unitPrice: unitPrice,
                                              externalCost: externalCost,
                                              editIndex:
                                                  _desktopManualEditIndex,
                                            );
                                          },
                                    )
                                  : DesktopCalculatorPane(
                                      onClose: _toggleDesktopCalculator,
                                    ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    if (!overlayOpen)
                      Positioned(
                        left: 12,
                        bottom: 8,
                        child: _AnimatedAiFab(onTap: _openDesktopAiAssistant),
                      ),
                  ],
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final inventoryEnabled = _inventoryEnabledCache;
    final user = _sessionUser;
    // IMPORTANTE (rendimiento): la pantalla NO se suscribe al estado de IA.
    // El `select` solo emite cuando el banner está realmente visible
    // (`_shouldShowAiBanner`), por lo que con el banner apagado el POS deja de
    // reconstruirse entero cada vez que `_syncQuotationAi()` publica contexto
    // (cada edición del carrito, cambio/eliminación de ticket, carga de
    // catálogo, selección de cliente). Si el banner se reactiva, el `select`
    // vuelve a notificar con normalidad sin cambios adicionales.
    final aiState = ref.watch(
      quotationAiControllerProvider.select(
        (state) => _shouldShowAiBanner(state) ? state : null,
      ),
    );
    final isDesktop = MediaQuery.sizeOf(context).width >= _desktopBreakpoint;

    final scaffold = Scaffold(
      backgroundColor: isDesktop ? null : AppColors.background,
      appBar: isDesktop
          ? _buildDesktopAppBar(aiState, user)
          : _buildMobileAppBar(),
      drawer: buildAdaptiveDrawer(context, currentUser: user),
      body: SafeArea(
        top: false,
        child: isDesktop
            ? _buildDesktopBody(
                aiState,
                user,
                inventoryEnabled: inventoryEnabled,
              )
            : _withMobileActionsEdgeSwipe(
                _buildMobileBody(
                  aiState,
                  user,
                  inventoryEnabled: inventoryEnabled,
                ),
              ),
      ),
    );
    final shortcuts = _windowsBillingShortcutBindings();
    if (shortcuts.isEmpty) return scaffold;
    return buildWindowsBillingShortcutScope(
      bindings: shortcuts,
      child: scaffold,
    );
  }
}

enum _BarcodeScanStatus { ignored, added, notFound, error }

class _BarcodeScanResult {
  const _BarcodeScanResult._({
    required this.status,
    this.productName,
    this.code,
  });

  const _BarcodeScanResult.ignored()
    : this._(status: _BarcodeScanStatus.ignored);

  const _BarcodeScanResult.added(String productName)
    : this._(status: _BarcodeScanStatus.added, productName: productName);

  const _BarcodeScanResult.notFound(String code)
    : this._(status: _BarcodeScanStatus.notFound, code: code);

  const _BarcodeScanResult.error(String code)
    : this._(status: _BarcodeScanStatus.error, code: code);

  final _BarcodeScanStatus status;
  final String? productName;
  final String? code;
}

class _MobileBarcodeScannerPage extends StatefulWidget {
  const _MobileBarcodeScannerPage({required this.onBarcode});

  final Future<_BarcodeScanResult> Function(String code) onBarcode;

  @override
  State<_MobileBarcodeScannerPage> createState() =>
      _MobileBarcodeScannerPageState();
}

class _MobileBarcodeScannerPageState extends State<_MobileBarcodeScannerPage> {
  static const _duplicateWindow = Duration(milliseconds: 1100);
  static const _feedbackDuration = Duration(milliseconds: 1100);

  late final MobileScannerController _controller;
  final Map<String, DateTime> _lastScannedAtByCode = {};
  final Set<String> _processingCodes = <String>{};
  Timer? _feedbackTimer;
  bool _handlingScan = false;
  String _feedbackTitle = 'Listo para escanear';
  String _feedbackMessage = 'Coloca el código dentro del recuadro';
  Color _frameColor = const Color(0xFF2563EB);
  int _addedCount = 0;

  @override
  void initState() {
    super.initState();
    _controller = MobileScannerController(
      facing: CameraFacing.back,
      detectionSpeed: DetectionSpeed.normal,
      detectionTimeoutMs: 850,
      formats: const [
        BarcodeFormat.ean13,
        BarcodeFormat.ean8,
        BarcodeFormat.upcA,
        BarcodeFormat.upcE,
        BarcodeFormat.code128,
        BarcodeFormat.code39,
        BarcodeFormat.itf14,
        BarcodeFormat.itf2of5,
        BarcodeFormat.qrCode,
      ],
    );
  }

  @override
  void dispose() {
    _feedbackTimer?.cancel();
    if (_controller.value.torchState == TorchState.on) {
      unawaited(_controller.toggleTorch());
    }
    _controller.dispose();
    super.dispose();
  }

  bool _isDuplicateAccidental(String code, DateTime now) {
    final previous = _lastScannedAtByCode[code];
    if (previous == null) return false;
    return now.difference(previous) < _duplicateWindow;
  }

  void _showFeedback({
    required String title,
    required String message,
    required Color color,
  }) {
    _feedbackTimer?.cancel();
    if (!mounted) return;
    setState(() {
      _feedbackTitle = title;
      _feedbackMessage = message;
      _frameColor = color;
    });
    _feedbackTimer = Timer(_feedbackDuration, () {
      if (!mounted) return;
      setState(() {
        _feedbackTitle = 'Listo para escanear';
        _feedbackMessage = 'Coloca el código dentro del recuadro';
        _frameColor = const Color(0xFF2563EB);
      });
    });
  }

  Future<void> _handleCapture(BarcodeCapture capture) async {
    if (_handlingScan) return;

    for (final barcode in capture.barcodes) {
      final code = (barcode.rawValue ?? '').trim();
      if (code.isEmpty) continue;

      final now = DateTime.now();
      if (_processingCodes.contains(code) ||
          _isDuplicateAccidental(code, now)) {
        return;
      }

      _lastScannedAtByCode[code] = now;
      _processingCodes.add(code);
      _handlingScan = true;
      _showFeedback(
        title: 'Leyendo código',
        message: code,
        color: const Color(0xFF2563EB),
      );

      try {
        final result = await widget.onBarcode(code);
        if (!mounted) return;

        switch (result.status) {
          case _BarcodeScanStatus.ignored:
            return;
          case _BarcodeScanStatus.added:
            _addedCount += 1;
            unawaited(SystemSound.play(SystemSoundType.click));
            _showFeedback(
              title: 'Agregado a la venta',
              message: result.productName ?? code,
              color: const Color(0xFF16A34A),
            );
            return;
          case _BarcodeScanStatus.notFound:
            _showFeedback(
              title: 'Producto no encontrado',
              message: result.code ?? code,
              color: const Color(0xFFDC2626),
            );
            return;
          case _BarcodeScanStatus.error:
            _showFeedback(
              title: 'No se pudo consultar',
              message: 'Verifica tu conexión y vuelve a intentar.',
              color: const Color(0xFFF59E0B),
            );
            return;
        }
      } finally {
        _processingCodes.remove(code);
        _handlingScan = false;
      }
    }
  }

  Future<void> _toggleTorch() async {
    try {
      await _controller.toggleTorch();
    } catch (_) {
      _showFeedback(
        title: 'Linterna no disponible',
        message: 'Este dispositivo no permite controlar el flash.',
        color: const Color(0xFFF59E0B),
      );
    }
  }

  Future<void> _switchCamera() async {
    try {
      await _controller.switchCamera();
    } catch (_) {
      _showFeedback(
        title: 'Cámara no disponible',
        message: 'No se pudo cambiar de cámara en este dispositivo.',
        color: const Color(0xFFF59E0B),
      );
    }
  }

  Widget _cameraError(BuildContext context, MobileScannerException error) {
    final permissionDenied =
        error.errorCode == MobileScannerErrorCode.permissionDenied;
    return Container(
      color: const Color(0xFF0F172A),
      padding: const EdgeInsets.all(24),
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              permissionDenied
                  ? Icons.no_photography_outlined
                  : Icons.videocam_off_outlined,
              color: Colors.white,
              size: 48,
            ),
            const SizedBox(height: 14),
            Text(
              permissionDenied
                  ? 'Necesitamos acceso a la cámara para escanear códigos de barras.'
                  : 'La cámara no está disponible en este dispositivo.',
              textAlign: TextAlign.center,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 16,
                fontWeight: FontWeight.w800,
              ),
            ),
            const SizedBox(height: 16),
            Wrap(
              alignment: WrapAlignment.center,
              spacing: 10,
              runSpacing: 10,
              children: [
                FilledButton(
                  onPressed: () => unawaited(_controller.start()),
                  child: const Text('Reintentar'),
                ),
                if (permissionDenied)
                  OutlinedButton(
                    onPressed: permissions.openAppSettings,
                    style: OutlinedButton.styleFrom(
                      foregroundColor: Colors.white,
                      side: const BorderSide(color: Colors.white70),
                    ),
                    child: const Text('Configuración'),
                  ),
                TextButton(
                  onPressed: () => Navigator.of(context).maybePop(),
                  child: const Text('Cancelar'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF020617),
      body: SafeArea(
        child: Column(
          children: [
            SizedBox(
              height: 48,
              child: Row(
                children: [
                  IconButton(
                    tooltip: 'Volver',
                    onPressed: () => Navigator.of(context).maybePop(),
                    icon: const MobileActionIcon(Icons.arrow_back_rounded),
                    color: Colors.white,
                  ),
                  const Expanded(
                    child: Text(
                      'Escanear producto',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 17,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                  ValueListenableBuilder<MobileScannerState>(
                    valueListenable: _controller,
                    builder: (context, state, _) {
                      final torchOn = state.torchState == TorchState.on;
                      return IconButton(
                        tooltip: torchOn
                            ? 'Apagar linterna'
                            : 'Encender linterna',
                        onPressed: state.torchState == TorchState.unavailable
                            ? null
                            : _toggleTorch,
                        icon: Icon(
                          torchOn
                              ? Icons.flashlight_on_rounded
                              : Icons.flashlight_off_rounded,
                        ),
                        color: torchOn ? const Color(0xFFFACC15) : Colors.white,
                      );
                    },
                  ),
                  IconButton(
                    tooltip: 'Cambiar cámara',
                    onPressed: _switchCamera,
                    icon: const Icon(Icons.cameraswitch_rounded),
                    color: Colors.white,
                  ),
                  const SizedBox(width: 4),
                ],
              ),
            ),
            Expanded(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final scanWidth = constraints.maxWidth * 0.78;
                  final scanHeight = (scanWidth * 0.46).clamp(118.0, 170.0);
                  final scanWindow = Rect.fromCenter(
                    center: Offset(
                      constraints.maxWidth / 2,
                      constraints.maxHeight * 0.42,
                    ),
                    width: scanWidth,
                    height: scanHeight,
                  );

                  return Stack(
                    children: [
                      MobileScanner(
                        controller: _controller,
                        scanWindow: scanWindow,
                        fit: BoxFit.cover,
                        onDetect: _handleCapture,
                        errorBuilder: _cameraError,
                        placeholderBuilder: (_) => const ColoredBox(
                          color: Color(0xFF020617),
                          child: Center(
                            child: CircularProgressIndicator(
                              color: Colors.white,
                            ),
                          ),
                        ),
                      ),
                      Positioned.fill(
                        child: CustomPaint(
                          painter: _ScannerFramePainter(
                            scanWindow: scanWindow,
                            color: _frameColor,
                          ),
                        ),
                      ),
                      Positioned(
                        left: 18,
                        right: 18,
                        bottom: 24,
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: Colors.white,
                            borderRadius: BorderRadius.circular(8),
                            boxShadow: [
                              BoxShadow(
                                color: Colors.black.withValues(alpha: 0.18),
                                blurRadius: 18,
                                offset: const Offset(0, 8),
                              ),
                            ],
                          ),
                          child: Padding(
                            padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
                            child: Row(
                              children: [
                                Icon(
                                  _frameColor == const Color(0xFF16A34A)
                                      ? Icons.check_circle_rounded
                                      : _frameColor == const Color(0xFFDC2626)
                                      ? Icons.error_outline_rounded
                                      : Icons.qr_code_scanner_rounded,
                                  color: _frameColor,
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Text(
                                        _feedbackTitle,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                          color: Color(0xFF0F172A),
                                          fontWeight: FontWeight.w900,
                                        ),
                                      ),
                                      const SizedBox(height: 2),
                                      Text(
                                        _addedCount > 0
                                            ? '$_feedbackMessage · $_addedCount agregados'
                                            : _feedbackMessage,
                                        maxLines: 2,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                          color: Color(0xFF64748B),
                                          fontSize: 12,
                                          fontWeight: FontWeight.w700,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ScannerFramePainter extends CustomPainter {
  const _ScannerFramePainter({required this.scanWindow, required this.color});

  final Rect scanWindow;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final overlay = Paint()..color = Colors.black.withValues(alpha: 0.46);
    final fullPath = Path()..addRect(Offset.zero & size);
    final cutoutPath = Path()
      ..addRRect(RRect.fromRectAndRadius(scanWindow, const Radius.circular(8)));
    canvas.drawPath(
      Path.combine(PathOperation.difference, fullPath, cutoutPath),
      overlay,
    );

    final cornerPaint = Paint()
      ..color = color
      ..strokeWidth = 4
      ..strokeCap = StrokeCap.round
      ..style = PaintingStyle.stroke;
    const corner = 30.0;
    final rect = scanWindow;
    canvas
      ..drawLine(
        rect.topLeft,
        rect.topLeft + const Offset(corner, 0),
        cornerPaint,
      )
      ..drawLine(
        rect.topLeft,
        rect.topLeft + const Offset(0, corner),
        cornerPaint,
      )
      ..drawLine(
        rect.topRight,
        rect.topRight + const Offset(-corner, 0),
        cornerPaint,
      )
      ..drawLine(
        rect.topRight,
        rect.topRight + const Offset(0, corner),
        cornerPaint,
      )
      ..drawLine(
        rect.bottomLeft,
        rect.bottomLeft + const Offset(corner, 0),
        cornerPaint,
      )
      ..drawLine(
        rect.bottomLeft,
        rect.bottomLeft + const Offset(0, -corner),
        cornerPaint,
      )
      ..drawLine(
        rect.bottomRight,
        rect.bottomRight + const Offset(-corner, 0),
        cornerPaint,
      )
      ..drawLine(
        rect.bottomRight,
        rect.bottomRight + const Offset(0, -corner),
        cornerPaint,
      );
  }

  @override
  bool shouldRepaint(covariant _ScannerFramePainter oldDelegate) {
    return oldDelegate.scanWindow != scanWindow || oldDelegate.color != color;
  }
}

enum _MobileQuickAction {
  scan,
  tickets,
  assistant,
  client,
  note,
  externalItem,
  calculator,
  newTicket,
  pdf,
  quote,
  quoteHistory,
  inventory,
  clear,
}

enum _InventoryFloatingAction { addProduct, adjustStock }

class _MobileHeaderIconButton extends StatelessWidget {
  const _MobileHeaderIconButton({
    required this.tooltip,
    required this.onPressed,
    required this.icon,
  });

  final String tooltip;
  final VoidCallback onPressed;
  final Widget icon;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 2),
      child: Tooltip(
        message: tooltip,
        child: SizedBox(
          width: 36,
          height: 40,
          child: Center(
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.18),
                borderRadius: BorderRadius.circular(9),
                border: Border.all(
                  color: Colors.white.withValues(alpha: 0.28),
                  width: 0.8,
                ),
              ),
              child: IconButton(
                onPressed: onPressed,
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints.tightFor(
                  width: 32,
                  height: 32,
                ),
                icon: IconTheme.merge(
                  data: const IconThemeData(color: Colors.white),
                  child: icon,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

@visibleForTesting
class SalesNoticeToast extends StatelessWidget {
  const SalesNoticeToast({
    super.key,
    required this.title,
    required this.message,
    required this.icon,
    required this.accent,
    required this.repeatCount,
    required this.onClose,
  });

  final String title;
  final String message;
  final IconData icon;
  final Color accent;
  final int repeatCount;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: (MediaQuery.sizeOf(context).width - 36).clamp(0.0, 430.0),
        ),
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: accent.withValues(alpha: 0.38)),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.12),
                blurRadius: 24,
                offset: const Offset(0, 12),
              ),
            ],
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(12),
            child: Stack(
              children: [
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: Container(height: 3, color: accent),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(14, 12, 10, 14),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Container(
                        width: 38,
                        height: 38,
                        decoration: BoxDecoration(
                          color: accent.withValues(alpha: 0.13),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Icon(icon, color: accent, size: 22),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      color: Color(0xFF0F172A),
                                      fontWeight: FontWeight.w900,
                                      fontSize: 14,
                                    ),
                                  ),
                                ),
                                if (repeatCount > 1) ...[
                                  const SizedBox(width: 8),
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 8,
                                      vertical: 2,
                                    ),
                                    decoration: BoxDecoration(
                                      color: accent.withValues(alpha: 0.16),
                                      borderRadius: BorderRadius.circular(999),
                                    ),
                                    child: Text(
                                      'x$repeatCount',
                                      style: TextStyle(
                                        color: accent,
                                        fontWeight: FontWeight.w900,
                                        fontSize: 11,
                                      ),
                                    ),
                                  ),
                                ],
                              ],
                            ),
                            const SizedBox(height: 3),
                            Text(
                              message,
                              softWrap: true,
                              style: const TextStyle(
                                color: Color(0xFF475569),
                                fontWeight: FontWeight.w600,
                                height: 1.25,
                                fontSize: 12,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      IconButton(
                        tooltip: 'Cerrar',
                        onPressed: onClose,
                        icon: const Icon(Icons.close_rounded, size: 18),
                        color: const Color(0xFF64748B),
                        style: IconButton.styleFrom(
                          fixedSize: const Size(30, 30),
                          minimumSize: const Size(30, 30),
                          padding: EdgeInsets.zero,
                          backgroundColor: const Color(0xFFF1F5F9),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _InventoryFloatingButton extends StatefulWidget {
  const _InventoryFloatingButton({required this.onPressed});

  final VoidCallback onPressed;

  @override
  State<_InventoryFloatingButton> createState() =>
      _InventoryFloatingButtonState();
}

class _InventoryFloatingButtonState extends State<_InventoryFloatingButton>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final Animation<double> _pulse;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1700),
    )..repeat(reverse: true);
    _pulse = CurvedAnimation(parent: _controller, curve: Curves.easeInOut);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    const accent = Color(0xFF1957E6);
    return AnimatedBuilder(
      animation: _pulse,
      builder: (context, child) {
        final glow = 0.12 + (_pulse.value * 0.14);
        final scale = 1.0 + (_pulse.value * 0.035);
        return Transform.scale(
          scale: scale,
          child: Container(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(9),
              boxShadow: [
                BoxShadow(
                  color: accent.withValues(alpha: glow),
                  blurRadius: 10 + (_pulse.value * 10),
                  spreadRadius: _pulse.value * 1.5,
                ),
              ],
            ),
            child: child,
          ),
        );
      },
      child: Material(
        color: Colors.white.withValues(alpha: 0.82),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(7),
          side: const BorderSide(color: accent, width: 1.25),
        ),
        child: InkWell(
          onTap: widget.onPressed,
          borderRadius: BorderRadius.circular(7),
          child: SizedBox(
            width: 40,
            height: 40,
            child: Center(
              child: Stack(
                clipBehavior: Clip.none,
                children: const [
                  Icon(Icons.inventory_2_outlined, size: 22, color: accent),
                  Positioned(
                    right: -5,
                    bottom: -5,
                    child: Icon(Icons.add_circle, size: 15, color: accent),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _InventoryActionDrawerTile extends StatelessWidget {
  const _InventoryActionDrawerTile({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return ListTile(
      leading: Container(
        width: 34,
        height: 34,
        decoration: BoxDecoration(
          color: const Color(0xFFEAF1FF),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Icon(icon, color: const Color(0xFF1957E6), size: 19),
      ),
      title: Text(title, style: const TextStyle(fontWeight: FontWeight.w900)),
      subtitle: Text(subtitle),
      trailing: const Icon(Icons.chevron_right_rounded),
      onTap: onTap,
    );
  }
}

class _TopbarActionShell extends StatefulWidget {
  const _TopbarActionShell({
    required this.icon,
    required this.label,
    this.leading,
    this.hasChevron = false,
    this.primary = false,
    this.softPrimary = false,
    this.minWidth,
    this.height = 40,
    this.refined = false,
  });

  final IconData icon;
  final String label;
  final Widget? leading;
  final bool hasChevron;
  final bool primary;
  final bool softPrimary;
  final double? minWidth;
  final double height;
  final bool refined;

  @override
  State<_TopbarActionShell> createState() => _TopbarActionShellState();
}

class _TopbarActionShellState extends State<_TopbarActionShell> {
  bool _hovered = false;
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    if (widget.refined) {
      return RefinedCompanyLabel(
        label: widget.label,
        logo:
            widget.leading ??
            Icon(widget.icon, size: 18, color: AppColors.primaryDark),
      );
    }
    final active = _hovered || _pressed;
    final useBlueFill = widget.primary && !widget.softPrimary;
    final foreground = useBlueFill
        ? Colors.white
        : (active ? const Color(0xFF1957E6) : const Color(0xFF123A75));
    final iconBg = useBlueFill
        ? Colors.white.withValues(alpha: active ? 0.20 : 0.14)
        : (widget.softPrimary
              ? const Color(0xFFF2F7FF)
              : const Color(0xFFEAF1FF));
    final borderColor = useBlueFill
        ? const Color(0xFF7DA2FF)
        : _billingBorderColor;

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() {
        _hovered = false;
        _pressed = false;
      }),
      child: Listener(
        onPointerDown: (_) => setState(() => _pressed = true),
        onPointerCancel: (_) => setState(() => _pressed = false),
        onPointerUp: (_) => setState(() => _pressed = false),
        child: AnimatedScale(
          scale: _pressed ? 0.97 : (_hovered ? 1.012 : 1),
          duration: const Duration(milliseconds: 130),
          curve: Curves.easeOutCubic,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 180),
            curve: Curves.easeOutCubic,
            height: widget.height,
            constraints: BoxConstraints(minWidth: widget.minWidth ?? 0),
            padding: const EdgeInsets.fromLTRB(10, 5, 11, 5),
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: useBlueFill
                    ? (active
                          ? const [Color(0xFF2E6BFF), Color(0xFF164ED6)]
                          : const [Color(0xFF1F62FF), Color(0xFF1957E6)])
                    : widget.softPrimary
                    ? (active
                          ? const [Color(0xFFFFFFFF), Color(0xFFEAF1FF)]
                          : const [Color(0xFFFFFFFF), Color(0xFFFFFFFF)])
                    : (active
                          ? const [Color(0xFFFFFFFF), Color(0xFFEAF1FF)]
                          : const [Color(0xFFFFFFFF), Color(0xFFF7FAFC)]),
              ),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: borderColor),
              boxShadow: [
                BoxShadow(
                  color: const Color(
                    0xFF1957E6,
                  ).withValues(alpha: useBlueFill ? 0.22 : 0.10),
                  blurRadius: active ? 18 : 10,
                  offset: Offset(0, active ? 7 : 3),
                ),
              ],
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 26,
                  height: 26,
                  decoration: BoxDecoration(
                    color: iconBg,
                    borderRadius: BorderRadius.circular(6),
                    border: useBlueFill
                        ? Border.all(color: Colors.white24)
                        : null,
                  ),
                  clipBehavior: Clip.antiAlias,
                  child:
                      widget.leading ??
                      Icon(widget.icon, size: 16, color: foreground),
                ),
                const SizedBox(width: 8),
                Text(
                  widget.label,
                  style: TextStyle(
                    color: foreground,
                    fontWeight: FontWeight.w900,
                    fontSize: 12.5,
                    letterSpacing: 0,
                  ),
                ),
                if (widget.hasChevron) ...[
                  const SizedBox(width: 5),
                  AnimatedRotation(
                    turns: _pressed ? 0.5 : 0,
                    duration: const Duration(milliseconds: 180),
                    curve: Curves.easeOutCubic,
                    child: Icon(
                      Icons.keyboard_arrow_down_rounded,
                      size: 18,
                      color: foreground,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _MobileActionsButton extends StatefulWidget {
  const _MobileActionsButton({required this.onPressed});

  final VoidCallback onPressed;

  @override
  State<_MobileActionsButton> createState() => _MobileActionsButtonState();
}

class _MobileActionsButtonState extends State<_MobileActionsButton>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 220),
      lowerBound: 0,
      upperBound: 0.12,
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _handleTap() async {
    await _controller.forward();
    if (mounted) {
      _controller.reverse();
      widget.onPressed();
    }
  }

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: 'Acciones',
      child: InkWell(
        onTap: _handleTap,
        child: SizedBox(
          width: 42,
          height: 42,
          child: AnimatedBuilder(
            animation: _controller,
            builder: (context, child) {
              final t = _controller.value;
              return Transform.translate(
                offset: Offset(-18 * t, 0),
                child: Transform.scale(
                  scale: 1 + t,
                  child: Transform.rotate(angle: t * 1.4, child: child),
                ),
              );
            },
            child: Stack(
              alignment: Alignment.center,
              children: [
                Container(
                  width: 28,
                  height: 28,
                  decoration: BoxDecoration(
                    color: const Color(0xFF1957E6).withValues(alpha: 0.08),
                    borderRadius: BorderRadius.circular(7),
                    border: Border.all(
                      color: const Color(0xFF1957E6).withValues(alpha: 0.18),
                    ),
                  ),
                ),
                const Icon(
                  Icons.keyboard_double_arrow_left_rounded,
                  size: 22,
                  color: Color(0xFF1957E6),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

bool get _showLegacyAccountMenuShortcuts => false;

class _CompanyAccountMenu extends ConsumerWidget {
  const _CompanyAccountMenu({
    this.user,
    required this.companyName,
    this.logoBase64,
  });

  final UserModel? user;
  final String companyName;
  final String? logoBase64;

  void _runAfterMenuCloses(VoidCallback action) {
    Future<void>.delayed(const Duration(milliseconds: 120), action);
  }

  void _activateMenuItem(BuildContext menuContext, VoidCallback action) {
    Navigator.of(menuContext).pop();
    _runAfterMenuCloses(action);
  }

  Future<void> _activateProtectedRoute(
    BuildContext context,
    WidgetRef ref,
    BuildContext menuContext, {
    required String route,
    required String label,
  }) async {
    final allowed = await ensureAdminAuthorization(
      context,
      ref,
      permission: RouteAccess.permissionForLocation(route),
      reason: 'Entrar a $label',
      routeLocation: route,
    );
    if (!allowed || !context.mounted || !menuContext.mounted) return;
    Navigator.of(menuContext).pop();
    _runAfterMenuCloses(() {
      if (context.mounted) context.go(route);
    });
  }

  Future<void> _activateProtectedPanel(
    BuildContext context,
    WidgetRef ref,
    BuildContext menuContext, {
    required AppPermission permission,
    required String label,
    required Widget child,
  }) async {
    final allowed = await ensureAdminAuthorization(
      context,
      ref,
      permission: permission,
      reason: 'Abrir $label',
    );
    if (!allowed || !context.mounted || !menuContext.mounted) return;
    Navigator.of(menuContext).pop();
    _runAfterMenuCloses(() {
      if (context.mounted) _openSidePanel(context, child);
    });
  }

  void _openSidePanel(BuildContext context, Widget child) {
    _runAfterMenuCloses(() {
      if (!context.mounted) return;
      showGeneralDialog<void>(
        context: context,
        barrierDismissible: true,
        barrierLabel: 'Cerrar panel',
        barrierColor: Colors.black.withValues(alpha: 0.18),
        transitionDuration: const Duration(milliseconds: 230),
        pageBuilder: (context, animation, secondaryAnimation) => child,
        transitionBuilder: (context, animation, secondaryAnimation, child) {
          final curved = CurvedAnimation(
            parent: animation,
            curve: Curves.easeOutCubic,
            reverseCurve: Curves.easeInCubic,
          );
          return SlideTransition(
            position: Tween<Offset>(
              begin: const Offset(1, 0),
              end: Offset.zero,
            ).animate(curved),
            child: FadeTransition(opacity: curved, child: child),
          );
        },
      );
    });
  }

  void _logout(BuildContext context, WidgetRef ref) {
    final authController = ref.read(authStateProvider.notifier);
    _runAfterMenuCloses(() async {
      await authController.logout();
      if (context.mounted) context.go(Routes.login);
    });
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final activation = ref.watch(activationControllerProvider).valueOrNull;
    final canResumeActivation =
        activation != null &&
        activationPendingSteps(activation) > 0 &&
        hasUserPermission(
          ref.watch(authStateProvider).user,
          AppPermission.manageSettings,
        );
    // Aviso discreto: solo cuando hay una cuota por pagar sin comprobante.
    final hasPendingPayment =
        ref.watch(licenseStatusProvider).valueOrNull?.renewal?.order?.isPayable ==
            true;
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: PopupMenuButton<String>(
        tooltip: 'Cuenta y empresa',
        offset: const Offset(0, 44),
        elevation: 8,
        color: Colors.white,
        surfaceTintColor: Colors.white,
        shadowColor: Colors.black.withValues(alpha: 0.10),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(8),
          side: const BorderSide(color: _billingBorderColor),
        ),
        constraints: const BoxConstraints(minWidth: 340, maxWidth: 340),
        itemBuilder: (menuContext) => [
          PopupMenuItem(
            enabled: false,
            padding: EdgeInsets.zero,
            child: _CompanyUserMenuHeader(
              user: user,
              onTap: () => _activateMenuItem(
                menuContext,
                () => context.go(Routes.profile),
              ),
            ),
          ),
          PopupMenuItem(
            enabled: false,
            padding: EdgeInsets.zero,
            child: _CompanyMenuItem(
              icon: Icons.groups_2_outlined,
              label: 'Usuarios',
              onTap: () => _activateProtectedRoute(
                context,
                ref,
                menuContext,
                route: Routes.users,
                label: 'Usuarios',
              ),
              helpText:
                  'Administra los usuarios de la empresa, sus roles y permisos para controlar quién puede vender, configurar o consultar información.',
            ),
          ),
          const PopupMenuDivider(height: 8),
          PopupMenuItem(
            enabled: false,
            padding: EdgeInsets.zero,
            child: _CompanyMenuItem(
              icon: Icons.verified_user_outlined,
              label: 'Plan actual',
              badge: hasPendingPayment,
              onTap: () => _activateProtectedPanel(
                context,
                ref,
                menuContext,
                permission: AppPermission.manageSettings,
                label: 'Plan actual',
                child: const _CompanyLicensesSidePanel(),
              ),
              helpText:
                  'Tu plan, su estado, el uso real y las acciones para transferir, ver el historial o cambiar a un plan superior.',
            ),
          ),
          PopupMenuItem(
            enabled: false,
            padding: EdgeInsets.zero,
            child: _CompanyMenuItem(
              icon: Icons.business_center_outlined,
              label: 'Empresa',
              onTap: () => _activateProtectedRoute(
                context,
                ref,
                menuContext,
                route: Routes.configuracionEmpresa,
                label: 'Empresa',
              ),
              helpText:
                  'Configura el nombre comercial, RNC, teléfonos, dirección, logo y datos principales usados por la empresa.',
            ),
          ),
          if (_showLegacyAccountMenuShortcuts && !kIsWeb)
            PopupMenuItem(
              enabled: false,
              padding: EdgeInsets.zero,
              child: _CompanyMenuItem(
                icon: Icons.print_outlined,
                label: 'Impresora',
                onTap: () => _activateProtectedRoute(
                  context,
                  ref,
                  menuContext,
                  route: Routes.configuracionImpresora,
                  label: 'Impresora',
                ),
                helpText:
                    'Ajusta la impresora, copias, tamaño del papel, datos visibles y formato del ticket.',
              ),
            ),
          PopupMenuItem(
            enabled: false,
            padding: EdgeInsets.zero,
            child: _CompanySettingsSubmenu(
              showPrinter: !kIsWeb,
              onActivation: canResumeActivation
                  ? () {
                      final panel = ref.read(
                        activationPanelOpenProvider.notifier,
                      );
                      final controller = ref.read(
                        activationControllerProvider.notifier,
                      );
                      _activateMenuItem(menuContext, () {
                        if (!context.mounted) return;
                        panel.state = true;
                        unawaited(controller.reopen());
                      });
                    }
                  : null,
              onApps: () => _activateProtectedPanel(
                context,
                ref,
                menuContext,
                permission: AppPermission.manageSettings,
                label: 'Aplicaciones y descargas',
                child: const AppsDownloadsPanel(),
              ),
              onUpdates: () => _activateProtectedRoute(
                context,
                ref,
                menuContext,
                route: Routes.actualizaciones,
                label: 'Actualización',
              ),
              onPrinter: () => _activateProtectedRoute(
                context,
                ref,
                menuContext,
                route: Routes.configuracionImpresora,
                label: 'Impresora',
              ),
              onDeleteAccount: () {
                final authRepository = ref.read(authRepositoryProvider);
                final authController = ref.read(authStateProvider.notifier);
                Navigator.of(menuContext).pop();
                _runAfterMenuCloses(() {
                  if (context.mounted) {
                    showDeleteAccountDialogWithDependencies(
                      context,
                      authRepository: authRepository,
                      authController: authController,
                    );
                  }
                });
              },
            ),
          ),
          const PopupMenuDivider(height: 8),
          PopupMenuItem(
            enabled: false,
            padding: EdgeInsets.zero,
            child: _CompanyMenuItem(
              icon: Icons.logout_rounded,
              label: 'Cerrar sesión',
              danger: true,
              onTap: () {
                Navigator.of(menuContext).pop();
                _logout(context, ref);
              },
              helpText:
                  'Cierra la sesión del usuario actual en este equipo y vuelve a la pantalla de inicio para proteger el acceso de la empresa.',
            ),
          ),
          if (_showLegacyAccountMenuShortcuts)
            PopupMenuItem(
              enabled: false,
              padding: EdgeInsets.zero,
              child: _CompanyMenuItem(
                icon: Icons.delete_forever_outlined,
                label: 'Eliminar mi cuenta',
                danger: true,
                onTap: () {
                  final authRepository = ref.read(authRepositoryProvider);
                  final authController = ref.read(authStateProvider.notifier);
                  Navigator.of(menuContext).pop();
                  _runAfterMenuCloses(() {
                    if (context.mounted) {
                      showDeleteAccountDialogWithDependencies(
                        context,
                        authRepository: authRepository,
                        authController: authController,
                      );
                    }
                  });
                },
                helpText:
                    'Solicita contraseña y confirmación antes de eliminar una cuenta o empresa.',
              ),
            ),
        ],
        child: _TopbarActionShell(
          icon: Icons.storefront_rounded,
          label: companyName,
          leading: _CompanyLogoBox(logoBase64: logoBase64, size: 24),
          refined: true,
          hasChevron: true,
          primary: true,
          softPrimary: true,
          minWidth: 126,
          height: 36,
        ),
      ),
    );
  }
}

@visibleForTesting
Widget buildCompanyAccountMenuForTesting() =>
    const _CompanyAccountMenu(companyName: 'Empresa');

String _compactCompanyDisplayName(String value) {
  final normalized = value.trim().replaceAll(RegExp(r'\s+'), ' ');
  if (normalized.isEmpty) return 'Empresa';
  if (normalized.length <= 18) return normalized;
  final firstSegment = normalized.split(' ').first.trim();
  if (firstSegment.length >= 3) return firstSegment;
  return normalized.substring(0, 18);
}

class _CompanyLicensesSidePanel extends ConsumerWidget {
  const _CompanyLicensesSidePanel();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final licenseAsync = ref.watch(licenseStatusProvider);
    final catalog = ref.watch(plansCatalogProvider).valueOrNull;
    final license = licenseAsync.valueOrNull;
    // El nombre del plan sale del catalogo (la etiqueta heredada `STANDARD`
    // del backend no es el plan real de la empresa).
    final planName = license == null
        ? null
        : currentPlanName(license, catalog ?? const <PlanOffer>[]);
    final statusColors = license == null
        ? null
        : _licenseStatusColors(license.status);

    return _CompanySidePanelScaffold(
      title: planName ?? 'Tu plan',
      trailing: license == null || statusColors == null
          ? null
          : _LicenseStatusPill(
              label: _licenseStatusLabel(license.status),
              fg: statusColors.$1,
              bg: statusColors.$2,
            ),
      children: [
        ...licenseAsync.when(
          loading: () => const [_LicenseLoadingTile()],
          error: (error, _) => [
            _LicenseErrorTile(
              message: userSafeErrorMessage(
                error,
                fallback: 'No se pudo cargar la información de la licencia.',
              ),
            ),
          ],
          data: (license) => [
            _LicensePlanCard(
              license: license,
              plan: _planOfferFor(license, catalog),
            ),
          ],
        ),
        // Acciones segun el estado: activa (plan superior + transferencia) o
        // suspendida (regularizar el pago).
        const _PlanActionsCard(),
      ],
    );
  }
}

/// Acciones del plan segun su estado, con el mismo lenguaje visual que la
/// seccion Planes: tarjetas y botones rectos.
class _PlanActionsCard extends ConsumerWidget {
  const _PlanActionsCard();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final license = ref.watch(licenseStatusProvider).valueOrNull;
    if (license == null) return const SizedBox.shrink();

    // Se captura el router antes de cerrar el panel. La pagina se abre a
    // pantalla completa (fuera del armazon del POS) y su boton «regresar»
    // vuelve al punto de venta por la ruta de respaldo.
    final router = GoRouter.of(context);
    void open(String path) {
      Navigator.of(context).maybePop();
      router.go(path);
    }

    // Estado real del cobro, calculado por el servidor.
    final order = license.renewal?.order;
    final orderStatus = (order?.status ?? '').toUpperCase();
    final pending =
        orderStatus == 'AWAITING_TRANSFER' || orderStatus == 'CREATED';
    final inReview =
        orderStatus == 'UNCONFIRMED' || orderStatus == 'EVIDENCE_RECEIVED';
    final planCode = (license.renewal?.planCode ?? license.planCode ?? '').trim();
    // Si ya esta en el tope, el boton pide la mejora a soporte (la pantalla de
    // planes muestra el ticket en vez de planes que no existen).
    final catalog = ref.watch(plansCatalogProvider).valueOrNull ?? const <PlanOffer>[];
    final currentPrice = _planOfferFor(license, catalog)?.monthlyPrice;
    final hasSuperior =
        currentPrice == null || catalog.any((plan) => plan.monthlyPrice > currentPrice);
    final upgradeLabel =
        hasSuperior ? 'Cambiar a un plan superior' : 'Solicitar mejora de plan';
    // Con un pago pendiente se entra al detalle **ya preparado** para generar
    // la orden y transferir; sin pendiente, al centro de pagos.
    final payPath = pending && planCode.isNotEmpty
        ? '${Routes.planesPago}?plan=$planCode&paso=pagar'
        : Routes.planesPago;
    final payLabel = pending ? 'Realizar pago' : 'Transferencia';

    if (!license.isUsable) {
      return Container(
        width: double.infinity,
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: AppColors.errorSoft,
          border: Border.all(color: AppColors.errorBorder),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text(
              'Tu licencia requiere atención',
              style: TextStyle(
                fontSize: 14.5,
                fontWeight: FontWeight.w800,
                color: AppColors.textPrimary,
              ),
            ),
            const SizedBox(height: 6),
            const Text(
              'Revisa su estado y las opciones de pago. Si existe un bloqueo, contacta a soporte.',
              style: TextStyle(
                fontSize: 12.5,
                height: 1.4,
                color: AppColors.textSecondary,
              ),
            ),
            const SizedBox(height: 12),
            SquareButton(
              label: pending ? 'Realizar pago' : 'Transferir y subir comprobante',
              icon: Icons.upload_file_rounded,
              onPressed: () => open(payPath),
            ),
            const SizedBox(height: 8),
            SquareButton(
              label: upgradeLabel,
              variant: SquareVariant.ghost,
              icon: Icons.trending_up_rounded,
              onPressed: () => open('${Routes.planesCatalogo}?superiores=1'),
            ),
          ],
        ),
      );
    }

    final upgradeButton = SquareButton(
      label: upgradeLabel,
      icon: Icons.trending_up_rounded,
      onPressed: () => open('${Routes.planesCatalogo}?superiores=1'),
    );
    final transferButton = SquareButton(
      label: inReview ? 'Ver estado del pago' : payLabel,
      variant: SquareVariant.outline,
      icon: pending
          ? Icons.payments_outlined
          : Icons.account_balance_outlined,
      onPressed: () => open(inReview ? Routes.planesPago : payPath),
    );
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: AppColors.surface,
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (pending) ...[
            Text(
              license.periodEndsAt == null
                  ? 'Pago pendiente'
                  : 'Pago pendiente · vence el ${_shortLicenseDate(license.periodEndsAt!)}',
              style: const TextStyle(
                fontSize: 12,
                height: 1.35,
                fontWeight: FontWeight.w800,
                color: Color(0xFFB45309),
              ),
            ),
            const SizedBox(height: 8),
          ],
          upgradeButton,
          const SizedBox(height: 8),
          transferButton,
        ],
      ),
    );
  }
}

/// Punto de aviso discreto: late despacio y solo aparece cuando hay una cuota
/// pendiente de pago. No usa temporizadores sueltos: el controlador se libera
/// con el widget.
class _PendingDot extends StatefulWidget {
  const _PendingDot();

  @override
  State<_PendingDot> createState() => _PendingDotState();
}

class _PendingDotState extends State<_PendingDot>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1100),
  )..repeat(reverse: true);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, _) {
        final t = Curves.easeInOut.transform(_controller.value);
        return Opacity(
          opacity: 0.45 + (t * 0.55),
          child: Container(
            width: 8,
            height: 8,
            decoration: BoxDecoration(
              color: const Color(0xFFF59E0B),
              shape: BoxShape.circle,
              boxShadow: [
                BoxShadow(
                  color: const Color(0xFFF59E0B).withValues(alpha: 0.35 * t),
                  blurRadius: 6,
                  spreadRadius: 1,
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// Fecha corta para los avisos del panel (dd/MM/aaaa).
String _shortLicenseDate(DateTime value) {
  final local = value.toLocal();
  return '${local.day.toString().padLeft(2, '0')}/'
      '${local.month.toString().padLeft(2, '0')}/${local.year}';
}

String _licenseStatusLabel(String status) {
  return switch (status) {
    'ACTIVE' => 'Activa',
    'TRIAL' => 'Prueba',
    'BLOCKED' => 'Bloqueada',
    'EXPIRED' => 'Expirada',
    _ => status,
  };
}

(Color, Color) _licenseStatusColors(String status) {
  return switch (status) {
    'ACTIVE' => (const Color(0xFF15803D), const Color(0xFFE7F6EC)),
    'TRIAL' => (const Color(0xFFB45309), const Color(0xFFFDF1E0)),
    'BLOCKED' ||
    'EXPIRED' => (const Color(0xFFDC2626), const Color(0xFFFDEBEA)),
    _ => (const Color(0xFF52667C), const Color(0xFFEEF2F6)),
  };
}

String _licenseDateLabel(DateTime? value) {
  if (value == null) return 'Sin configuración';
  final local = value.toLocal();
  return '${local.day.toString().padLeft(2, '0')}/'
      '${local.month.toString().padLeft(2, '0')}/${local.year}';
}

String _licenseRemainingLabel(LicenseStatusModel license) {
  if (license.daysRemaining == null) return 'Sin fecha de cierre';
  if (license.daysRemaining! < 0) return 'Periodo vencido';
  if (license.daysRemaining == 0) return 'Vence hoy';
  return 'Quedan ${license.daysRemaining} días';
}

class _LicenseLoadingTile extends StatelessWidget {
  const _LicenseLoadingTile();

  @override
  Widget build(BuildContext context) {
    return _CompanySideSurface(
      child: Row(
        children: [
          const SizedBox(
            width: 22,
            height: 22,
            child: CircularProgressIndicator(
              strokeWidth: 2.4,
              color: Color(0xFF1957E6),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              'Cargando los datos de tu licencia…',
              style: _companySideBodyStyle(),
            ),
          ),
        ],
      ),
    );
  }
}

class _LicenseErrorTile extends StatelessWidget {
  const _LicenseErrorTile({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    return _CompanySideSurface(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Row(
            children: [
              Icon(
                Icons.error_outline_rounded,
                color: Color(0xFFDC2626),
                size: 20,
              ),
              SizedBox(width: 8),
              Expanded(
                child: Text(
                  'No se pudo cargar la licencia',
                  style: TextStyle(
                    color: Color(0xFFDC2626),
                    fontWeight: FontWeight.w800,
                    fontSize: 13.5,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            message,
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            style: _companySideBodyStyle(),
          ),
        ],
      ),
    );
  }
}

/// Datos del plan contratado. Solo lo que fija el catalogo —usuarios,
/// productos y almacenes— mas la vigencia: la empresa y los datos de la
/// cuenta ya los muestra la cabecera del POS, aqui serian repeticion.
class _LicensePlanCard extends StatelessWidget {
  const _LicensePlanCard({required this.license, this.plan});

  final LicenseStatusModel license;
  final PlanOffer? plan;

  @override
  Widget build(BuildContext context) {
    final usersExceeded =
        license.maxUsers > 0 && license.users > license.maxUsers;
    final productsExceeded =
        license.maxProducts > 0 && license.products > license.maxProducts;
    final warehouses = plan?.maxWarehouses ?? license.maxWarehouses;
    final price = plan == null
        ? null
        : money(plan!.monthlyPrice, plan!.currency);
    // Beneficios del catalogo. Los tres primeros elementos de `included` son
    // usuarios, productos y almacenes, que ya se muestran como capacidad.
    final benefits = (plan?.included ?? const <String>[]).skip(3).toList();

    return _CompanySideSurface(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _LicenseMeter(
            icon: Icons.people_outline_rounded,
            title: 'Usuarios',
            used: license.users,
            max: license.maxUsers,
          ),
          const SizedBox(height: 10),
          _LicenseMeter(
            icon: Icons.inventory_2_outlined,
            title: 'Productos',
            used: license.products,
            max: license.maxProducts,
          ),
          if (license.planCode?.trim().isNotEmpty == true) ...[
            const SizedBox(height: 10),
            _LicenseCapacityRow(
              icon: Icons.storefront_outlined,
              title: 'Almacenes',
              value: warehouses > 1 ? 'Hasta $warehouses' : '1',
            ),
          ],
          if (usersExceeded || productsExceeded) ...[
            const SizedBox(height: 10),
            _LicenseLimitBanner(
              message: [
                if (usersExceeded)
                  'Usuarios: ${license.users} de ${license.maxUsers}',
                if (productsExceeded)
                  'Productos: ${license.products} de ${license.maxProducts}',
              ].join(' · '),
            ),
          ],
          const SizedBox(height: 10),
          const _CompanySideDivider(),
          const SizedBox(height: 4),
          if (price != null)
            _LicenseInfoRow(label: 'Mensualidad', value: price),
          if (license.periodEndsAt != null)
            _LicenseInfoRow(
              label: 'Vence',
              value: _licenseDateLabel(license.periodEndsAt),
            ),
          if (license.daysRemaining != null)
            _LicenseInfoRow(
              label: 'Tiempo restante',
              value: _licenseRemainingLabel(license),
              valueColor: _licenseRemainingColor(license),
            ),
          if (benefits.isNotEmpty) ...[
            const SizedBox(height: 10),
            const _CompanySideDivider(),
            const SizedBox(height: 8),
            const Text(
              'INCLUYE',
              style: TextStyle(
                color: Color(0xFF7A8B9F),
                fontSize: 11,
                fontWeight: FontWeight.w800,
                letterSpacing: 0.8,
              ),
            ),
            const SizedBox(height: 6),
            for (final benefit in benefits)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 3),
                child: Row(
                  children: [
                    const Icon(
                      Icons.check_rounded,
                      size: 15,
                      color: Color(0xFF15803D),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        benefit,
                        style: _companySideBodyStyle(),
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ],
      ),
    );
  }
}

/// Promocion del catalogo que corresponde al codigo de plan de la licencia.
PlanOffer? _planOfferFor(LicenseStatusModel license, List<PlanOffer>? catalog) {
  final code = license.planCode?.trim().toLowerCase();
  if (code == null || code.isEmpty || catalog == null) return null;
  for (final plan in catalog) {
    if (plan.code.toLowerCase() == code) return plan;
  }
  return null;
}

/// Capacidad del plan sin medidor: la licencia no informa almacenes en uso.
class _LicenseCapacityRow extends StatelessWidget {
  const _LicenseCapacityRow({
    required this.icon,
    required this.title,
    required this.value,
  });

  final IconData icon;
  final String title;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Icon(icon, size: 16, color: const Color(0xFF64748B)),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: _companySideBodyStyle(),
          ),
        ),
        Text(
          value,
          style: const TextStyle(
            color: Color(0xFF183548),
            fontSize: 13,
            fontWeight: FontWeight.w800,
            letterSpacing: 0,
          ),
        ),
      ],
    );
  }
}

class _LicenseLimitBanner extends StatelessWidget {
  const _LicenseLimitBanner({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color(0xFFFFF7ED),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: const Color(0xFFFDBA74)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(
            Icons.warning_amber_rounded,
            color: Color(0xFFD97706),
            size: 18,
          ),
          const SizedBox(width: 9),
          Expanded(
            child: Text(
              'Esta cuenta superó el alcance contratado. $message. El servidor no permitirá crear más hasta aumentar el plan o liberar uso.',
              style: const TextStyle(
                color: Color(0xFF92400E),
                fontSize: 12.5,
                fontWeight: FontWeight.w700,
                height: 1.25,
                letterSpacing: 0,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _LicenseInfoRow extends StatelessWidget {
  const _LicenseInfoRow({
    required this.label,
    required this.value,
    this.valueColor = const Color(0xFF183548),
  });

  final String label;
  final String value;
  final Color valueColor;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(child: Text(label, style: _companySideBodyStyle())),
          const SizedBox(width: 12),
          Flexible(
            child: Text(
              value,
              textAlign: TextAlign.end,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: valueColor,
                fontSize: 13,
                fontWeight: FontWeight.w800,
                letterSpacing: 0,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _LicenseMeter extends StatelessWidget {
  const _LicenseMeter({
    required this.icon,
    required this.title,
    required this.used,
    required this.max,
  });

  final IconData icon;
  final String title;
  final int used;
  final int max;

  @override
  Widget build(BuildContext context) {
    final hasLimit = max > 0;
    final fraction = hasLimit ? (used / max).clamp(0.0, 1.0).toDouble() : 0.0;
    final percent = hasLimit ? (fraction * 100).round() : 100;
    final exceeded = hasLimit && used > max;
    final Color barColor = !hasLimit
        ? const Color(0xFF1957E6)
        : exceeded
        ? const Color(0xFFDC2626)
        : fraction >= 0.8
        ? const Color(0xFFD97706)
        : const Color(0xFF1957E6);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(icon, size: 16, color: const Color(0xFF64748B)),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: _companySideBodyStyle(),
              ),
            ),
            Text(
              hasLimit ? '$used de $max' : '$used',
              style: const TextStyle(
                color: Color(0xFF183548),
                fontSize: 13,
                fontWeight: FontWeight.w800,
                letterSpacing: 0,
              ),
            ),
            if (hasLimit) ...[
              const SizedBox(width: 8),
              Text(
                '$percent%',
                style: const TextStyle(
                  color: Color(0xFF7A8B9F),
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 0,
                ),
              ),
            ],
          ],
        ),
        const SizedBox(height: 6),
        LinearProgressIndicator(
          value: fraction,
          minHeight: 6,
          backgroundColor: const Color(0xFFE9F0F6),
          valueColor: AlwaysStoppedAnimation<Color>(barColor),
        ),
      ],
    );
  }
}

class _LicenseStatusPill extends StatelessWidget {
  const _LicenseStatusPill({
    required this.label,
    required this.fg,
    required this.bg,
  });

  final String label;
  final Color fg;
  final Color bg;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: bg,
      ),
      child: Text(
        label,
        style: TextStyle(
          color: fg,
          fontSize: 12,
          fontWeight: FontWeight.w900,
          letterSpacing: 0,
        ),
      ),
    );
  }
}

class _CompanySideDivider extends StatelessWidget {
  const _CompanySideDivider();

  @override
  Widget build(BuildContext context) {
    return Container(height: 1, color: const Color(0xFFE8EEF4));
  }
}

Color _licenseRemainingColor(LicenseStatusModel license) {
  if (license.daysRemaining == null) return const Color(0xFF183548);
  if (license.daysRemaining! <= 0) return const Color(0xFFDC2626);
  return const Color(0xFF183548);
}

class _CompanySidePanelScaffold extends StatelessWidget {
  const _CompanySidePanelScaffold({
    required this.title,
    this.trailing,
    required this.children,
  });

  final String title;
  final Widget? trailing;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final screenWidth = MediaQuery.sizeOf(context).width;
    final width = screenWidth < 620 ? screenWidth : 560.0;

    return Material(
      color: Colors.transparent,
      child: Align(
        alignment: Alignment.centerRight,
        child: Container(
          width: width,
          height: double.infinity,
          decoration: const BoxDecoration(
            color: Color(0xFFF8FAFC),
            border: Border(left: BorderSide(color: _billingBorderColor)),
            boxShadow: [
              BoxShadow(
                color: Color(0x1F0F172A),
                blurRadius: 24,
                offset: Offset(-8, 0),
              ),
            ],
          ),
          child: SafeArea(
            left: false,
            child: Column(
              children: [
                Container(
                  padding: const EdgeInsets.fromLTRB(14, 10, 6, 10),
                  decoration: const BoxDecoration(
                    color: Colors.white,
                    border: Border(
                      bottom: BorderSide(color: _billingBorderColor),
                    ),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Color(0xFF0F172A),
                            fontSize: 19,
                            fontWeight: FontWeight.w900,
                            letterSpacing: 0,
                          ),
                        ),
                      ),
                      if (trailing != null) ...[
                        const SizedBox(width: 8),
                        trailing!,
                      ],
                      IconButton(
                        tooltip: 'Cerrar',
                        onPressed: () => Navigator.of(context).maybePop(),
                        icon: const Icon(Icons.close_rounded),
                        color: const Color(0xFF334155),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: ListView.separated(
                    // Margen lateral minimo: la columna debe verse llena.
                    padding: const EdgeInsets.fromLTRB(10, 10, 10, 12),
                    itemBuilder: (context, index) => children[index],
                    separatorBuilder: (_, __) => const SizedBox(height: 8),
                    itemCount: children.length,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _CompanySideSurface extends StatelessWidget {
  const _CompanySideSurface({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white,
        border: Border.all(color: _billingBorderColor),
      ),
      child: child,
    );
  }
}

TextStyle _companySideBodyStyle() {
  return const TextStyle(
    color: Color(0xFF52667C),
    fontSize: 13,
    height: 1.3,
    fontWeight: FontWeight.w600,
    letterSpacing: 0,
  );
}

class _CompanyLogoBox extends StatelessWidget {
  const _CompanyLogoBox({required this.logoBase64, this.size = 28});

  final String? logoBase64;
  final double size;

  @override
  Widget build(BuildContext context) {
    final logoBytes = _decodeLogo(logoBase64);
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: const Color(0xFFEAF1FF),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: Colors.white24),
      ),
      clipBehavior: Clip.antiAlias,
      child: logoBytes == null
          ? Icon(
              Icons.storefront_rounded,
              size: size * 0.58,
              color: const Color(0xFF1957E6),
            )
          : Image.memory(logoBytes, fit: BoxFit.cover),
    );
  }

  Uint8List? _decodeLogo(String? value) {
    final raw = value?.trim();
    if (raw == null || raw.isEmpty) return null;
    try {
      final payload = raw.contains(',') ? raw.split(',').last : raw;
      return base64Decode(payload);
    } catch (_) {
      return null;
    }
  }
}

class _CompanyUserMenuHeader extends StatefulWidget {
  const _CompanyUserMenuHeader({required this.user, required this.onTap});

  final UserModel? user;
  final VoidCallback onTap;

  @override
  State<_CompanyUserMenuHeader> createState() => _CompanyUserMenuHeaderState();
}

class _CompanyUserMenuHeaderState extends State<_CompanyUserMenuHeader> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final user = widget.user;
    final name = (user?.nombreCompleto ?? '').trim().isEmpty
        ? 'Usuario'
        : user!.nombreCompleto.trim();
    final email = (user?.email ?? '').trim();
    final role = user?.appRole.label ?? AppRole.unknown.label;
    final details = email.isEmpty ? role : '$role · $email';
    final photoUrl = (user?.fotoPersonalUrl ?? '').trim();

    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 8, 8, 6),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            borderRadius: BorderRadius.circular(8),
            onTap: widget.onTap,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 160),
              curve: Curves.easeOutCubic,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: _hovered
                    ? const Color(0xFFF3F7FF)
                    : const Color(0xFFF8FBFF),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: _hovered
                      ? const Color(0xFFBFD1FF)
                      : const Color(0xFFDCE7F3),
                ),
              ),
              child: Row(
                children: [
                  UserAvatar(
                    radius: 17,
                    imageUrl: photoUrl,
                    backgroundColor: const Color(0xFFEAF1FF),
                    child: Text(
                      _companyUserInitials(name),
                      style: const TextStyle(
                        color: Color(0xFF1957E6),
                        fontWeight: FontWeight.w900,
                        fontSize: 12,
                        letterSpacing: 0,
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Color(0xFF13243A),
                            fontSize: 13,
                            fontWeight: FontWeight.w900,
                            letterSpacing: 0,
                          ),
                        ),
                        const SizedBox(height: 1),
                        Text(
                          details,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Color(0xFF5B708A),
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                            letterSpacing: 0,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  AnimatedContainer(
                    duration: const Duration(milliseconds: 160),
                    width: 24,
                    height: 24,
                    decoration: BoxDecoration(
                      color: _hovered
                          ? const Color(0xFFE8EFFF)
                          : Colors.transparent,
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: const Icon(
                      Icons.arrow_forward_ios_rounded,
                      size: 12,
                      color: Color(0xFF8AA0B8),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

String _companyUserInitials(String name) {
  final initials = name
      .split(' ')
      .map((part) => part.isEmpty ? '' : part[0].toUpperCase())
      .join();
  if (initials.isEmpty) return 'U';
  return initials.length > 1 ? initials.substring(0, 2) : initials;
}

class _CompanySettingsSubmenu extends StatefulWidget {
  const _CompanySettingsSubmenu({
    required this.showPrinter,
    required this.onApps,
    required this.onUpdates,
    required this.onPrinter,
    required this.onDeleteAccount,
    this.onActivation,
  });

  final bool showPrinter;
  final VoidCallback onApps;
  final VoidCallback onUpdates;
  final VoidCallback onPrinter;
  final VoidCallback onDeleteAccount;
  final VoidCallback? onActivation;

  @override
  State<_CompanySettingsSubmenu> createState() =>
      _CompanySettingsSubmenuState();
}

class _CompanySettingsSubmenuState extends State<_CompanySettingsSubmenu> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        InkWell(
          onTap: () => setState(() => _expanded = !_expanded),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10),
            child: SizedBox(
              height: 48,
              child: Row(
                children: [
                  Container(
                    width: 30,
                    height: 30,
                    decoration: BoxDecoration(
                      color: const Color(0xFFF3F7FF),
                      borderRadius: BorderRadius.circular(7),
                      border: Border.all(color: const Color(0xFFDDEAFF)),
                    ),
                    child: const Icon(
                      Icons.settings_outlined,
                      size: 17,
                      color: Color(0xFF1957E6),
                    ),
                  ),
                  const SizedBox(width: 12),
                  const Expanded(
                    child: Text(
                      'Configuracion',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: Color(0xFF27364A),
                        fontSize: 13,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 0,
                      ),
                    ),
                  ),
                  Icon(
                    _expanded
                        ? Icons.keyboard_arrow_up_rounded
                        : Icons.keyboard_arrow_down_rounded,
                    size: 18,
                    color: const Color(0xFFB7C4D4),
                  ),
                ],
              ),
            ),
          ),
        ),
        if (_expanded) ...[
          if (widget.onActivation != null)
            _CompanySettingsSubmenuAction(
              icon: Icons.rocket_launch_outlined,
              label: 'Termina de preparar FullPOS',
              onTap: widget.onActivation!,
            ),
          _CompanySettingsSubmenuAction(
            icon: Icons.devices_other_rounded,
            label: 'Apps de la empresa',
            onTap: widget.onApps,
          ),
          _CompanySettingsSubmenuAction(
            icon: Icons.system_update_alt_rounded,
            label: 'Actualización',
            onTap: widget.onUpdates,
          ),
          if (widget.showPrinter)
            _CompanySettingsSubmenuAction(
              icon: Icons.print_outlined,
              label: 'Impresora',
              onTap: widget.onPrinter,
            ),
          _CompanySettingsSubmenuAction(
            icon: Icons.delete_forever_outlined,
            label: 'Eliminar mi cuenta',
            danger: true,
            onTap: widget.onDeleteAccount,
          ),
        ],
      ],
    );
  }
}

class _CompanySettingsSubmenuAction extends StatelessWidget {
  const _CompanySettingsSubmenuAction({
    required this.icon,
    required this.label,
    required this.onTap,
    this.danger = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool danger;

  @override
  Widget build(BuildContext context) {
    final color = danger ? const Color(0xFFB91C1C) : const Color(0xFF526377);
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.only(left: 34, right: 10),
        child: SizedBox(
          height: 38,
          child: Row(
            children: [
              Icon(icon, size: 16, color: color),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: color,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _CompanyMenuItem extends StatefulWidget {
  const _CompanyMenuItem({
    required this.icon,
    required this.label,
    required this.onTap,
    required this.helpText,
    this.danger = false,
    this.badge = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final String helpText;
  final bool danger;
  /// Punto pulsante de aviso (por ejemplo, cuota pendiente de pago).
  final bool badge;

  @override
  State<_CompanyMenuItem> createState() => _CompanyMenuItemState();
}

class _CompanyMenuItemState extends State<_CompanyMenuItem> {
  bool _showHelp = false;

  @override
  Widget build(BuildContext context) {
    final accent = widget.danger
        ? const Color(0xFFDC2626)
        : const Color(0xFF1957E6);
    final textColor = widget.danger
        ? const Color(0xFFB91C1C)
        : const Color(0xFF27364A);

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: widget.onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(
                height: 48,
                child: Row(
                  children: [
                    Container(
                      width: 30,
                      height: 30,
                      decoration: BoxDecoration(
                        color: widget.danger
                            ? const Color(0xFFFFF1F1)
                            : const Color(0xFFF3F7FF),
                        borderRadius: BorderRadius.circular(7),
                        border: Border.all(
                          color: widget.danger
                              ? const Color(0xFFFECACA)
                              : const Color(0xFFDDEAFF),
                        ),
                      ),
                      child: Icon(widget.icon, size: 17, color: accent),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Row(
                        children: [
                          Flexible(
                            child: Text(
                              widget.label,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: textColor,
                                fontWeight: FontWeight.w900,
                                fontSize: 13,
                                letterSpacing: 0,
                              ),
                            ),
                          ),
                          if (widget.badge) ...[
                            const SizedBox(width: 6),
                            const _PendingDot(),
                          ],
                        ],
                      ),
                    ),
                    IconButton(
                      tooltip: _showHelp ? 'Ocultar ayuda' : 'Ayuda',
                      onPressed: () => setState(() => _showHelp = !_showHelp),
                      icon: Icon(
                        _showHelp
                            ? Icons.help_rounded
                            : Icons.help_outline_rounded,
                      ),
                      iconSize: 17,
                      color: _showHelp
                          ? const Color(0xFF1957E6)
                          : const Color(0xFF7C8DA1),
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints.tightFor(
                        width: 30,
                        height: 30,
                      ),
                      splashRadius: 17,
                    ),
                    const SizedBox(width: 2),
                    Icon(
                      Icons.chevron_right_rounded,
                      size: 18,
                      color: widget.danger
                          ? const Color(0xFFF87171)
                          : const Color(0xFF9AA8B6),
                    ),
                  ],
                ),
              ),
              AnimatedCrossFade(
                firstChild: const SizedBox.shrink(),
                secondChild: _InlineMenuHelp(text: widget.helpText),
                crossFadeState: _showHelp
                    ? CrossFadeState.showSecond
                    : CrossFadeState.showFirst,
                duration: const Duration(milliseconds: 150),
                sizeCurve: Curves.easeOutCubic,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _InlineMenuHelp extends StatelessWidget {
  const _InlineMenuHelp({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.fromLTRB(0, 0, 0, 8),
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 9),
      decoration: BoxDecoration(
        color: const Color(0xFFF4F8FF),
        borderRadius: BorderRadius.circular(7),
        border: Border.all(color: _billingBorderColor),
      ),
      child: Text(
        text,
        softWrap: true,
        style: const TextStyle(
          color: Color(0xFF52667C),
          fontSize: 11.6,
          height: 1.25,
          fontWeight: FontWeight.w700,
          letterSpacing: 0,
        ),
      ),
    );
  }
}

class _ClientTopbarAction extends StatefulWidget {
  const _ClientTopbarAction({required this.hasClient, required this.onPressed});

  final bool hasClient;
  final VoidCallback onPressed;

  @override
  State<_ClientTopbarAction> createState() => _ClientTopbarActionState();
}

class _ClientTopbarActionState extends State<_ClientTopbarAction> {
  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: widget.onPressed,
          borderRadius: BorderRadius.circular(8),
          child: _TopbarActionShell(
            icon: widget.hasClient
                ? Icons.person_rounded
                : Icons.person_add_alt_1_rounded,
            label: 'Cliente',
            minWidth: 108,
          ),
        ),
      ),
    );
  }
}

class _CheckoutPaymentDialog extends StatefulWidget {
  const _CheckoutPaymentDialog({
    required this.total,
    required this.money,
    required this.hasCreditCustomer,
    required this.onConfirm,
    this.ecfModes = const [],
    this.initialEcfMode,
    this.ecfBuyerComplete = true,
    this.mobileClientLabel,
    this.mobilePriceLabel,
  });

  final double total;
  final String Function(double value) money;
  final bool hasCreditCustomer;
  final String? mobileClientLabel;
  final String? mobilePriceLabel;
  final ValueChanged<_CheckoutResult> onConfirm;

  /// Tipos de comprobante disponibles con la numeración autorizada. Vacío
  /// cuando la empresa no factura electrónicamente.
  final List<EcfPosFiscalMode> ecfModes;
  final EcfPosFiscalMode? initialEcfMode;

  /// El cliente actual ya identifica al receptor (RNC/Cédula + nombre).
  final bool ecfBuyerComplete;

  @override
  State<_CheckoutPaymentDialog> createState() => _CheckoutPaymentDialogState();
}

class _CheckoutPaymentDialogState extends State<_CheckoutPaymentDialog> {
  _CheckoutPaymentMethod _method = _CheckoutPaymentMethod.cash;
  late final TextEditingController _cashController;
  late final TextEditingController _transferController;
  bool _confirming = false;
  late final EcfPosFiscalMode? _ecfMode;

  @override
  void initState() {
    super.initState();
    _ecfMode = widget.initialEcfMode;
    _cashController = TextEditingController(
      text: _formatAccountingInput(widget.total),
    );
    _transferController = TextEditingController(text: '0.00');
    _cashController.addListener(() => setState(() {}));
    _transferController.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _cashController.dispose();
    _transferController.dispose();
    super.dispose();
  }

  double get _cashAmount {
    return _parseAccountingInput(_cashController.text) ?? 0;
  }

  double get _transferAmount {
    if (_method == _CheckoutPaymentMethod.transfer) return widget.total;
    if (_method == _CheckoutPaymentMethod.mixed ||
        _method == _CheckoutPaymentMethod.credit) {
      return _parseAccountingInput(_transferController.text) ?? 0;
    }
    return 0;
  }

  double get _coveredAmount {
    if (_method == _CheckoutPaymentMethod.cash) return _cashAmount;
    if (_method == _CheckoutPaymentMethod.transfer) return widget.total;
    return _cashAmount + _transferAmount;
  }

  double get _creditAmount {
    if (_method != _CheckoutPaymentMethod.credit) return 0;
    return (widget.total - _coveredAmount).clamp(0, widget.total).toDouble();
  }

  double get _changeAmount {
    if (_method == _CheckoutPaymentMethod.transfer) return 0;
    return (_coveredAmount - widget.total).clamp(0, double.infinity);
  }

  bool get _canConfirm {
    // El E31 exige receptor identificado: no se puede confirmar el cobro si el
    // cliente actual no lo está. Se conserva el modo elegido en el detalle.
    if (widget.ecfModes.isNotEmpty &&
        _ecfMode == EcfPosFiscalMode.e31 &&
        !widget.ecfBuyerComplete) {
      return false;
    }
    if (_method == _CheckoutPaymentMethod.credit) {
      if (!widget.hasCreditCustomer) return false;
      return _coveredAmount >= 0 && _coveredAmount <= widget.total + 0.0001;
    }
    if (_method == _CheckoutPaymentMethod.mixed) {
      return _cashAmount > 0 &&
          _transferAmount > 0 &&
          (_coveredAmount - widget.total).abs() < 0.01;
    }
    return _coveredAmount + 0.0001 >= widget.total;
  }

  bool get _showCashShortcuts => _method == _CheckoutPaymentMethod.cash;

  double get _remainingAmount {
    return (widget.total - _coveredAmount).clamp(0, double.infinity);
  }

  double _roundMoney(double value) => double.parse(value.toStringAsFixed(2));

  List<double> get _quickCashAmounts {
    final total = widget.total;
    final suggestions = <double>[];

    void add(double value) {
      final rounded = double.parse(value.toStringAsFixed(2));
      if (rounded + 0.0001 < total) return;
      if (suggestions.any((item) => (item - rounded).abs() < 0.01)) return;
      suggestions.add(rounded);
    }

    double nextMultiple(double step) {
      final exact = (total / step).ceil() * step;
      return exact <= total + 0.0001 ? exact + step : exact;
    }

    if (total <= 2500) {
      final first = nextMultiple(500);
      add(first);
      add(first + 500);
      add(first + 1000);
    } else if (total <= 5000) {
      add(nextMultiple(500));
      add(nextMultiple(1000));
      add(nextMultiple(5000));
    } else if (total <= 10000) {
      add(nextMultiple(500));
      add(nextMultiple(5000));
      add(nextMultiple(5000) + 5000);
    } else {
      add(nextMultiple(1000));
      add(nextMultiple(5000));
      add(nextMultiple(10000));
    }

    return suggestions.take(3).toList(growable: false);
  }

  String _quickAmountLabel(double value) {
    return NumberFormat('#,##0', 'en_US').format(value.round());
  }

  void _applyCashAmount(double value) {
    setState(() {
      _cashController.text = _formatAccountingInput(value);
      _cashController.selection = TextSelection.collapsed(
        offset: _cashController.text.length,
      );
    });
  }

  _CheckoutResult _result() {
    final cashAmount = switch (_method) {
      _CheckoutPaymentMethod.cash => widget.total,
      _CheckoutPaymentMethod.transfer => 0.0,
      _CheckoutPaymentMethod.mixed =>
        _cashAmount.clamp(0, widget.total).toDouble(),
      _CheckoutPaymentMethod.credit =>
        _cashAmount.clamp(0, widget.total).toDouble(),
    };
    final transferAmount = switch (_method) {
      _CheckoutPaymentMethod.cash => 0.0,
      _CheckoutPaymentMethod.transfer => widget.total,
      _CheckoutPaymentMethod.mixed =>
        _transferAmount.clamp(0, widget.total - cashAmount).toDouble(),
      _CheckoutPaymentMethod.credit =>
        _transferAmount.clamp(0, widget.total).toDouble(),
    };
    final cashReceived = switch (_method) {
      // Efectivo: lo que el cliente realmente entrega (puede superar el total).
      _CheckoutPaymentMethod.cash => _roundMoney(_cashAmount),
      // Mixto/Crédito: el campo de efectivo es la parte aplicada (sin devuelta).
      _CheckoutPaymentMethod.transfer => 0.0,
      _CheckoutPaymentMethod.mixed => cashAmount,
      _CheckoutPaymentMethod.credit => cashAmount,
    };
    final changeAmount = switch (_method) {
      _CheckoutPaymentMethod.cash => _roundMoney(
        (_cashAmount - widget.total).clamp(0, double.infinity),
      ),
      _CheckoutPaymentMethod.transfer => 0.0,
      _CheckoutPaymentMethod.mixed => 0.0,
      _CheckoutPaymentMethod.credit => 0.0,
    };
    return _CheckoutResult(
      method: _method,
      cashAmount: cashAmount,
      transferAmount: transferAmount,
      creditAmount: _method == _CheckoutPaymentMethod.credit
          ? (widget.total - cashAmount - transferAmount)
                .clamp(0, widget.total)
                .toDouble()
          : 0,
      cashReceived: cashReceived,
      changeAmount: changeAmount,
      ecfMode: _ecfMode,
    );
  }

  void _selectMethod(_CheckoutPaymentMethod method) {
    setState(() {
      _method = method;
      if (method == _CheckoutPaymentMethod.transfer) {
        _cashController.text = '0.00';
        _transferController.text = _formatAccountingInput(widget.total);
      } else if (method == _CheckoutPaymentMethod.mixed) {
        _cashController.text = _formatAccountingInput(widget.total);
        _transferController.text = '0.00';
      } else if (method == _CheckoutPaymentMethod.credit) {
        _cashController.text = '0.00';
        _transferController.text = '0.00';
      } else if (_cashAmount <= 0) {
        _cashController.text = _formatAccountingInput(widget.total);
        _transferController.text = '0.00';
      }
    });
  }

  void _confirmCheckout() {
    if (!_canConfirm || _confirming) return;
    setState(() => _confirming = true);
    widget.onConfirm(_result());
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final media = MediaQuery.sizeOf(context);
    final viewInsets = MediaQuery.viewInsetsOf(context);
    final isMobile = media.width < 640;
    final isTransfer = _method == _CheckoutPaymentMethod.transfer;
    final isMixed = _method == _CheckoutPaymentMethod.mixed;
    final isCredit = _method == _CheckoutPaymentMethod.credit;
    final blockedMessage = _canConfirm
        ? null
        : isCredit
        ? !widget.hasCreditCustomer
              ? 'Selecciona un cliente para registrar crédito'
              : 'El abono no puede superar el total'
        : 'Monto recibido insuficiente';

    return SquarePosDialog(child: CallbackShortcuts(
      bindings: {
        if (_canConfirm)
          const SingleActivator(LogicalKeyboardKey.enter): _confirmCheckout,
        if (_canConfirm)
          const SingleActivator(LogicalKeyboardKey.numpadEnter):
              _confirmCheckout,
        if (_canConfirm)
          const SingleActivator(LogicalKeyboardKey.f9): _confirmCheckout,
        const SingleActivator(LogicalKeyboardKey.escape): () =>
            Navigator.of(context).pop(),
      },
      child: Focus(
        autofocus: true,
        child: Dialog(
          insetPadding: EdgeInsets.symmetric(
            horizontal: isMobile ? 12 : 24,
            vertical: isMobile ? 8 : 20,
          ),
          backgroundColor: Colors.white,
          shape: RoundedRectangleBorder(
            borderRadius: SquarePosDialog.corners,
            side: const BorderSide(color: _billingBorderColor),
          ),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: isMobile ? 430 : 780,
              maxHeight:
                  media.height - viewInsets.bottom - (isMobile ? 20 : 40),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Padding(
                  padding: EdgeInsets.fromLTRB(
                    isMobile ? 14 : 24,
                    isMobile ? 9 : 16,
                    isMobile ? 10 : 16,
                    isMobile ? 7 : 14,
                  ),
                  child: Row(
                    children: [
                      if (!isMobile) ...[
                        Container(
                          width: 40,
                          height: 40,
                          decoration: BoxDecoration(
                            color: const Color(0xFFEAF1FF),
                            borderRadius: SquarePosDialog.corners,
                            border: Border.all(color: const Color(0xFFDDEAFF)),
                          ),
                          child: const Icon(
                            Icons.point_of_sale_rounded,
                            color: Color(0xFF1957E6),
                            size: 20,
                          ),
                        ),
                        const SizedBox(width: 12),
                      ],
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              isMobile ? 'Cobrar' : 'Cobrar venta',
                              style: TextStyle(
                                fontSize: isMobile ? 18 : 18,
                                fontWeight: isMobile
                                    ? FontWeight.w600
                                    : FontWeight.w900,
                                color: Color(0xFF0F172A),
                                letterSpacing: 0,
                              ),
                            ),
                            if (!isMobile) ...[
                              const SizedBox(height: 2),
                              const Text(
                                'Confirma el pago y genera la factura',
                                style: TextStyle(
                                  color: Color(0xFF64748B),
                                  fontWeight: FontWeight.w600,
                                  letterSpacing: 0,
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                      IconButton(
                        tooltip: 'Cerrar',
                        onPressed: () => Navigator.of(context).pop(),
                        icon: const Icon(Icons.close_rounded),
                      ),
                    ],
                  ),
                ),
                const Divider(height: 1, color: Color(0xFFE2E8F0)),
                Flexible(
                  child: SingleChildScrollView(
                    padding: EdgeInsets.fromLTRB(
                      isMobile ? 12 : 24,
                      isMobile ? 10 : 16,
                      isMobile ? 12 : 24,
                      isMobile ? 10 : 16,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        // Preserve the fiscal mode selected in the sale detail.
                        if (widget.mobileClientLabel != null) ...[
                          MobileSalesCheckoutSummary(
                            clientName: widget.mobileClientLabel!,
                            priceLabel: widget.mobilePriceLabel,
                            showVoucher: false,
                          ),
                          const SizedBox(height: 8),
                        ],
                        Container(
                          padding: EdgeInsets.symmetric(
                            horizontal: isMobile ? 12 : 16,
                            vertical: isMobile ? 12 : 16,
                          ),
                          decoration: BoxDecoration(
                            color: const Color(0xFFFCFEFF),
                            borderRadius: SquarePosDialog.corners,
                            border: Border.all(color: const Color(0xFFDCE5F0)),
                          ),
                          child: Column(
                            children: [
                              isMobile
                                  ? Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        const Text(
                                          'Total a pagar',
                                          style: TextStyle(
                                            fontSize: 12,
                                            color: Color(0xFF64748B),
                                            fontWeight: FontWeight.w500,
                                            letterSpacing: 0,
                                          ),
                                        ),
                                        const SizedBox(height: 3),
                                        Text(
                                          widget.money(widget.total),
                                          style: const TextStyle(
                                            fontSize: 29,
                                            fontWeight: FontWeight.w700,
                                            color: Color(0xFF0F172A),
                                            letterSpacing: 0,
                                          ),
                                        ),
                                      ],
                                    )
                                  : Row(
                                      children: [
                                        const Text(
                                          'Total a pagar',
                                          style: TextStyle(
                                            color: Color(0xFF475569),
                                            fontWeight: FontWeight.w600,
                                            letterSpacing: 0,
                                          ),
                                        ),
                                        const Spacer(),
                                        Text(
                                          widget.money(widget.total),
                                          style: const TextStyle(
                                            fontSize: 31,
                                            fontWeight: FontWeight.w700,
                                            color: Color(0xFF0F172A),
                                            letterSpacing: 0,
                                          ),
                                        ),
                                      ],
                                    ),
                              const Divider(
                                height: 22,
                                color: Color(0xFFE2E8F0),
                              ),
                              if (!isTransfer) ...[
                                _PaymentAmountInput(
                                  label: isMixed
                                      ? 'Efectivo'
                                      : isCredit
                                      ? 'Efectivo abonado'
                                      : 'Cliente paga con',
                                  controller: _cashController,
                                  enabled: true,
                                  compact: isMobile,
                                ),
                                if (_showCashShortcuts) ...[
                                  const SizedBox(height: 8),
                                  _QuickCashAmountRow(
                                    amounts: _quickCashAmounts,
                                    amountLabel: _quickAmountLabel,
                                    onExact: () =>
                                        _applyCashAmount(widget.total),
                                    onAmount: _applyCashAmount,
                                  ),
                                ],
                                const SizedBox(height: 9),
                              ],
                              if (isMixed || isCredit) ...[
                                _PaymentAmountInput(
                                  label: isCredit
                                      ? 'Transferencia abonada'
                                      : 'Transferencia',
                                  controller: _transferController,
                                  enabled: true,
                                  compact: isMobile,
                                ),
                                const SizedBox(height: 9),
                              ] else if (isTransfer) ...[
                                _ReadonlyPaymentLine(
                                  icon: Icons.account_balance_outlined,
                                  label: 'Transferencia',
                                  value: widget.money(widget.total),
                                ),
                                const SizedBox(height: 4),
                              ],
                              if (isCredit) ...[
                                _ReadonlyPaymentLine(
                                  icon: Icons.credit_score_outlined,
                                  label: 'Queda a crédito',
                                  value: widget.money(_creditAmount),
                                  strong: _creditAmount > 0,
                                ),
                                const SizedBox(height: 4),
                              ],
                              if (!isTransfer && !isCredit)
                                _ReadonlyPaymentLine(
                                  icon: _remainingAmount > 0
                                      ? Icons.error_outline_rounded
                                      : Icons.keyboard_return_rounded,
                                  label: _remainingAmount > 0
                                      ? 'Faltan'
                                      : 'Devuelta',
                                  value: widget.money(
                                    _remainingAmount > 0
                                        ? _remainingAmount
                                        : _changeAmount,
                                  ),
                                  strong:
                                      _changeAmount > 0 || _remainingAmount > 0,
                                  danger: _remainingAmount > 0,
                                ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 11),
                        Text(
                          'Método de pago',
                          style: theme.textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w600,
                            color: const Color(0xFF0F172A),
                            letterSpacing: 0,
                          ),
                        ),
                        const SizedBox(height: 7),
                        if (isMobile)
                          Column(
                            children: [
                              for (final method
                                  in _CheckoutPaymentMethod.values) ...[
                                _PaymentMethodTile(
                                  method: method,
                                  selected: _method == method,
                                  onTap: () => _selectMethod(method),
                                  compact: true,
                                ),
                                if (method !=
                                    _CheckoutPaymentMethod.values.last)
                                  const SizedBox(height: 6),
                              ],
                            ],
                          )
                        else
                          Row(
                            children: [
                              for (final method
                                  in _CheckoutPaymentMethod.values) ...[
                                Expanded(
                                  child: _PaymentMethodTile(
                                    method: method,
                                    selected: _method == method,
                                    onTap: () => _selectMethod(method),
                                  ),
                                ),
                                if (method !=
                                    _CheckoutPaymentMethod.values.last)
                                  const SizedBox(width: 10),
                              ],
                            ],
                          ),
                      ],
                    ),
                  ),
                ),
                Container(
                  padding: EdgeInsets.fromLTRB(
                    isMobile ? 12 : 24,
                    isMobile ? 8 : 12,
                    isMobile ? 12 : 24,
                    isMobile ? 10 : 16,
                  ),
                  decoration: const BoxDecoration(
                    color: Color(0xFFF8FAFC),
                    border: Border(top: BorderSide(color: Color(0xFFDDE7EE))),
                  ),
                  child: isMobile
                      ? Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            if (blockedMessage != null) ...[
                              Text(
                                blockedMessage,
                                style: TextStyle(
                                  color: theme.colorScheme.error,
                                  fontSize: 12,
                                  fontWeight: FontWeight.w500,
                                  letterSpacing: 0,
                                ),
                              ),
                              const SizedBox(height: 7),
                            ],
                            FilledButton.icon(
                              onPressed: _canConfirm && !_confirming
                                  ? _confirmCheckout
                                  : null,
                              icon: _confirming
                                  ? const SizedBox(
                                      width: 16,
                                      height: 16,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                        color: Colors.white,
                                      ),
                                    )
                                  : const Icon(
                                      Icons.receipt_long_outlined,
                                      size: 18,
                                    ),
                              label: Text(
                                _confirming
                                    ? 'Procesando...'
                                    : _method == _CheckoutPaymentMethod.credit
                                    ? 'Crear crédito'
                                    : 'Cobrar y facturar',
                              ),
                              style: FilledButton.styleFrom(
                                backgroundColor: const Color(0xFF1957E6),
                                foregroundColor: Colors.white,
                                padding: const EdgeInsets.symmetric(
                                  vertical: 0,
                                ),
                                shape: RoundedRectangleBorder(
                                  borderRadius: SquarePosDialog.corners,
                                ),
                                textStyle: const TextStyle(fontFamily: 'Manrope',
                                  fontSize: 14,
                                  fontWeight: FontWeight.w600,
                                  letterSpacing: 0,
                                ),
                              ),
                            ),
                            TextButton(
                              onPressed: _confirming
                                  ? null
                                  : () => Navigator.of(context).pop(),
                              style: TextButton.styleFrom(
                                foregroundColor: const Color(0xFF1957E6),
                                textStyle: const TextStyle(fontFamily: 'Manrope',
                                  fontSize: 13,
                                  fontWeight: FontWeight.w500,
                                  letterSpacing: 0,
                                ),
                              ),
                              child: const Text('Cancelar'),
                            ),
                          ],
                        )
                      : Row(
                          children: [
                            Expanded(
                              child: Text(
                                _canConfirm
                                    ? 'Enter/F9 para cobrar · Esc para salir'
                                    : blockedMessage ??
                                          'Monto recibido insuficiente',
                                style: TextStyle(
                                  color: _canConfirm
                                      ? const Color(0xFF64748B)
                                      : theme.colorScheme.error,
                                  fontWeight: FontWeight.w800,
                                  letterSpacing: 0,
                                ),
                              ),
                            ),
                            TextButton(
                              onPressed: () => Navigator.of(context).pop(),
                              style: TextButton.styleFrom(
                                foregroundColor: const Color(0xFF1957E6),
                                textStyle: const TextStyle(fontFamily: 'Manrope',
                                  fontWeight: FontWeight.w800,
                                  letterSpacing: 0,
                                ),
                              ),
                              child: const Text('Cancelar'),
                            ),
                            const SizedBox(width: 10),
                            FilledButton.icon(
                              onPressed: _canConfirm && !_confirming
                                  ? _confirmCheckout
                                  : null,
                              icon: _confirming
                                  ? const SizedBox(
                                      width: 16,
                                      height: 16,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                        color: Colors.white,
                                      ),
                                    )
                                  : const Icon(Icons.receipt_long_outlined),
                              label: Text(
                                _confirming
                                    ? 'Procesando...'
                                    : _method == _CheckoutPaymentMethod.credit
                                    ? 'Crear crédito'
                                    : 'Cobrar y facturar',
                              ),
                              style: FilledButton.styleFrom(
                                backgroundColor: const Color(0xFF1957E6),
                                foregroundColor: Colors.white,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 22,
                                  vertical: 0,
                                ),
                                shape: RoundedRectangleBorder(
                                  borderRadius: SquarePosDialog.corners,
                                ),
                                textStyle: const TextStyle(fontFamily: 'Manrope',
                                  fontWeight: FontWeight.w900,
                                  letterSpacing: 0,
                                ),
                              ),
                            ),
                          ],
                        ),
                ),
              ],
            ),
          ),
        ),
      ),
    ));
  }
}

class _QuickCashAmountRow extends StatelessWidget {
  const _QuickCashAmountRow({
    required this.amounts,
    required this.amountLabel,
    required this.onExact,
    required this.onAmount,
  });

  final List<double> amounts;
  final String Function(double value) amountLabel;
  final VoidCallback onExact;
  final ValueChanged<double> onAmount;

  @override
  Widget build(BuildContext context) {
    final entries = <Widget>[
      _QuickCashAmountButton(label: 'Exacto', onTap: onExact),
      for (final amount in amounts)
        _QuickCashAmountButton(
          label: amountLabel(amount),
          onTap: () => onAmount(amount),
        ),
    ];

    return Wrap(spacing: 6, runSpacing: 6, children: entries);
  }
}

class _QuickCashAmountButton extends StatelessWidget {
  const _QuickCashAmountButton({required this.label, required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 44,
      child: OutlinedButton(
        onPressed: onTap,
        style: OutlinedButton.styleFrom(
          backgroundColor: Colors.white,
          foregroundColor: const Color(0xFF1E293B),
          side: const BorderSide(color: Color(0xFFDCE5F0)),
          shape: RoundedRectangleBorder(borderRadius: SquarePosDialog.corners),
          padding: const EdgeInsets.symmetric(horizontal: 10),
          textStyle: const TextStyle(fontFamily: 'Manrope',
            fontSize: 12,
            fontWeight: FontWeight.w500,
            letterSpacing: 0,
          ),
        ),
        child: Text(label),
      ),
    );
  }
}

class _PaymentAmountInput extends StatelessWidget {
  const _PaymentAmountInput({
    required this.label,
    required this.controller,
    required this.enabled,
    this.compact = false,
  });

  final String label;
  final TextEditingController controller;
  final bool enabled;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    if (compact) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            label,
            style: const TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w500,
              color: Color(0xFF0F172A),
              letterSpacing: 0,
            ),
          ),
          const SizedBox(height: 5),
          SizedBox(height: 44, child: _amountField()),
        ],
      );
    }
    return Row(
      children: [
        Expanded(
          child: Text(
            label,
            style: const TextStyle(
              fontWeight: FontWeight.w600,
              color: Color(0xFF0F172A),
              letterSpacing: 0,
            ),
          ),
        ),
        SizedBox(width: 210, height: 44, child: _amountField()),
      ],
    );
  }

  Widget _amountField() {
    return TextField(
      controller: controller,
      enabled: enabled,
      keyboardType: const TextInputType.numberWithOptions(decimal: true),
      textAlign: TextAlign.right,
      style: const TextStyle(
        color: Color(0xFF1957E6),
        fontWeight: FontWeight.w600,
        fontSize: 15,
        letterSpacing: 0,
      ),
      decoration: InputDecoration(
        prefixText: r'RD$  ',
        isDense: true,
        constraints: const BoxConstraints.tightFor(height: 44),
        filled: true,
        fillColor: Colors.white,
        contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        border: OutlineInputBorder(
          borderRadius: SquarePosDialog.corners,
          borderSide: const BorderSide(color: Color(0xFFDCE5F0)),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: SquarePosDialog.corners,
          borderSide: const BorderSide(color: Color(0xFFDCE5F0)),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: SquarePosDialog.corners,
          borderSide: const BorderSide(color: Color(0xFF1957E6), width: 1.4),
        ),
        prefixStyle: const TextStyle(
          color: Color(0xFF64748B),
          fontWeight: FontWeight.w500,
          letterSpacing: 0,
        ),
      ),
    );
  }
}

class _ReadonlyPaymentLine extends StatelessWidget {
  const _ReadonlyPaymentLine({
    required this.icon,
    required this.label,
    required this.value,
    this.strong = false,
    this.danger = false,
  });

  final IconData icon;
  final String label;
  final String value;
  final bool strong;
  final bool danger;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 44,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: BoxDecoration(
        color: const Color(0xFFF8FAFC),
        borderRadius: SquarePosDialog.corners,
        border: Border.all(color: const Color(0xFFE3EBF2)),
      ),
      child: Row(
        children: [
          Icon(icon, size: 17, color: const Color(0xFF64748B)),
          const SizedBox(width: 10),
          Text(
            label,
            style: const TextStyle(
              color: Color(0xFF64748B),
              fontWeight: FontWeight.w500,
              letterSpacing: 0,
            ),
          ),
          const Spacer(),
          Text(
            value,
            style: TextStyle(
              color: danger
                  ? const Color(0xFFDC2626)
                  : strong
                  ? const Color(0xFF1957E6)
                  : const Color(0xFF64748B),
              fontSize: 16,
              fontWeight: FontWeight.w600,
              letterSpacing: 0,
            ),
          ),
        ],
      ),
    );
  }
}

class _PaymentMethodTile extends StatelessWidget {
  const _PaymentMethodTile({
    required this.method,
    required this.selected,
    required this.onTap,
    this.compact = false,
  });

  final _CheckoutPaymentMethod method;
  final bool selected;
  final VoidCallback onTap;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: selected ? const Color(0xFF2563EB) : const Color(0xFFFFFFFF),
      borderRadius: SquarePosDialog.corners,
      child: InkWell(
        onTap: onTap,
        borderRadius: SquarePosDialog.corners,
        child: Container(
          height: 44,
          padding: EdgeInsets.symmetric(horizontal: compact ? 12 : 14),
          decoration: BoxDecoration(
            borderRadius: SquarePosDialog.corners,
            border: Border.all(
              color: selected
                  ? const Color(0xFF2563EB)
                  : const Color(0xFFDCE5F0),
            ),
          ),
          child: Row(
            children: [
              Icon(
                method.icon,
                size: compact ? 18 : 19,
                color: selected ? Colors.white : const Color(0xFF2563EB),
              ),
              SizedBox(width: compact ? 9 : 10),
              Text(
                method.label,
                style: TextStyle(
                  color: selected ? Colors.white : const Color(0xFF1E293B),
                  fontWeight: FontWeight.w500,
                  fontSize: compact ? 13.5 : 14,
                  letterSpacing: 0,
                ),
              ),
              const Spacer(),
              if (selected)
                const Icon(Icons.check_rounded, color: Colors.white, size: 18),
            ],
          ),
        ),
      ),
    );
  }
}

class _QuoteClientInlineDetail extends StatelessWidget {
  const _QuoteClientInlineDetail({
    required this.client,
    required this.onBack,
    required this.onUse,
  });

  final ClienteModel client;
  final VoidCallback onBack;
  final VoidCallback onUse;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final name = client.nombre.trim().isEmpty
        ? 'Cliente sin nombre'
        : client.nombre.trim();
    final phone = client.telefono.trim();
    final email = (client.correo ?? '').trim();
    final address = (client.direccion ?? '').trim();
    final gps = (client.locationUrl ?? '').trim();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            IconButton(
              tooltip: 'Volver a clientes',
              onPressed: onBack,
              icon: const MobileActionIcon(Icons.arrow_back_rounded),
            ),
            const SizedBox(width: 4),
            Expanded(
              child: Text(
                'Detalle del cliente',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w900,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        Expanded(
          child: ListView(
            children: [
              Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: const Color(0xFFF8FAFC),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: const Color(0xFFD8E5EC)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      name,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.headlineSmall?.copyWith(
                        fontWeight: FontWeight.w900,
                        height: 1.05,
                        letterSpacing: 0,
                      ),
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Container(
                          width: 8,
                          height: 8,
                          decoration: BoxDecoration(
                            color: client.isDeleted
                                ? theme.colorScheme.error
                                : const Color(0xFF059669),
                            shape: BoxShape.circle,
                          ),
                        ),
                        const SizedBox(width: 7),
                        Text(
                          client.isDeleted ? 'Eliminado' : 'Activo',
                          style: theme.textTheme.labelMedium?.copyWith(
                            color: client.isDeleted
                                ? theme.colorScheme.error
                                : const Color(0xFF059669),
                            fontWeight: FontWeight.w900,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              if (phone.isNotEmpty)
                _QuoteClientDetailLine(
                  icon: Icons.call_outlined,
                  label: 'Teléfono',
                  value: phone,
                ),
              if (email.isNotEmpty)
                _QuoteClientDetailLine(
                  icon: Icons.email_outlined,
                  label: 'Correo',
                  value: email,
                ),
              if (address.isNotEmpty)
                _QuoteClientDetailLine(
                  icon: Icons.place_outlined,
                  label: 'Dirección',
                  value: address,
                  maxLines: 3,
                ),
              if (gps.isNotEmpty)
                const _QuoteClientDetailLine(
                  icon: Icons.map_outlined,
                  label: 'Ubicación',
                  value: 'GPS disponible',
                ),
              if (client.createdAt != null)
                _QuoteClientDetailLine(
                  icon: Icons.calendar_today_outlined,
                  label: 'Creado',
                  value: DateFormat(
                    'dd/MM/yyyy',
                  ).format(client.createdAt!.toLocal()),
                ),
              if (client.updatedAt != null)
                _QuoteClientDetailLine(
                  icon: Icons.update_rounded,
                  label: 'Actualizado',
                  value: DateFormat(
                    'dd/MM/yyyy',
                  ).format(client.updatedAt!.toLocal()),
                ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        FilledButton.icon(
          onPressed: client.isDeleted ? null : onUse,
          icon: const Icon(Icons.check_rounded),
          label: const Text('Usar este cliente'),
          style: FilledButton.styleFrom(
            backgroundColor: const Color(0xFF1957E6),
            foregroundColor: Colors.white,
            minimumSize: const Size.fromHeight(46),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
            ),
          ),
        ),
      ],
    );
  }
}

class _QuoteClientDetailLine extends StatelessWidget {
  const _QuoteClientDetailLine({
    required this.icon,
    required this.label,
    required this.value,
    this.maxLines = 1,
  });

  final IconData icon;
  final String label;
  final String value;
  final int maxLines;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(
              color: const Color(0xFFEAF1FF),
              borderRadius: BorderRadius.circular(9),
              border: Border.all(color: _billingBorderColor),
            ),
            child: Icon(icon, color: const Color(0xFF1957E6), size: 18),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: const Color(0xFF64748B),
                    fontWeight: FontWeight.w900,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  value,
                  maxLines: maxLines,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w800,
                    height: 1.15,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _MobileSelectorButton extends StatelessWidget {
  const _MobileSelectorButton({
    required this.icon,
    required this.label,
    required this.onTap,
    this.overline,
    this.showDot = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final String? overline;
  final bool showDot;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.white,
      borderRadius: BorderRadius.circular(11),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(11),
        child: Container(
          height: 42,
          padding: const EdgeInsets.symmetric(horizontal: 10),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(11),
            border: Border.all(color: Colors.white.withValues(alpha: 0.82)),
            boxShadow: [
              BoxShadow(
                color: const Color(0xFF0F3D8F).withValues(alpha: 0.10),
                blurRadius: 12,
                offset: const Offset(0, 5),
              ),
            ],
          ),
          child: Row(
            children: [
              Container(
                width: 26,
                height: 26,
                decoration: BoxDecoration(
                  color: const Color(0xFFEAF1FF),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Icon(icon, color: const Color(0xFF2563EB), size: 16),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if ((overline ?? '').trim().isNotEmpty)
                      Text(
                        overline!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Color(0xFF64748B),
                          fontSize: 9,
                          height: 1,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Color(0xFF334155),
                        fontSize: 12.2,
                        height: 1.15,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
              if (showDot) ...[
                const SizedBox(width: 4),
                const _TicketActivityDot(),
              ],
              const SizedBox(width: 4),
              const Icon(
                Icons.keyboard_arrow_down_rounded,
                color: Color(0xFF64748B),
                size: 17,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ProductThumbCard extends StatelessWidget {
  const _ProductThumbCard({
    required this.product,
    required this.onTap,
    required this.onImageTap,
    required this.money,
    required this.showStockState,
    this.phoneCompact = false,
  });

  final ProductModel product;
  final VoidCallback onTap;
  final VoidCallback onImageTap;
  final String Function(double) money;
  final bool showStockState;
  final bool phoneCompact;

  @override
  Widget build(BuildContext context) {
    final stockValue = product.stock;
    final outOfStock =
        showStockState && (stockValue == null || stockValue <= 0);
    final stockText = showStockState ? _formatProductStock(product) : null;

    if (phoneCompact) {
      return MobileSalesProductCard(
        name: product.nombre,
        price: money(product.precio),
        stock: stockText,
        onTap: onTap,
        onImageTap: onImageTap,
        image: (product.displayFotoUrl ?? '').trim().isEmpty
            ? const Center(
                child: Icon(
                  Icons.inventory_2_outlined,
                  color: AppColors.textMuted,
                ),
              )
            : ProductNetworkImage(
                imageUrl: product.displayFotoUrl!,
                productId: product.id,
                productName: product.nombre,
                originalUrl: product.originalFotoUrl,
                fit: BoxFit.contain,
                fallback: const Center(child: Icon(Icons.broken_image_outlined,
                  color: AppColors.textMuted)),
              ),
      );
    }

    return Material(
      color: Colors.white,
      borderRadius: BorderRadius.circular(11),
      elevation: 0,
      child: InkWell(
        borderRadius: BorderRadius.circular(11),
        onTap: onTap,
        child: Ink(
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(11),
            border: Border.all(color: const Color(0xFFE1EAF5)),
            boxShadow: [
              BoxShadow(
                color: const Color(0xFF0F3D8F).withValues(alpha: 0.04),
                blurRadius: 10,
                offset: const Offset(0, 4),
              ),
            ],
          ),
          child: Padding(
            padding: const EdgeInsets.all(6),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  flex: 43,
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: onImageTap,
                    child: Hero(
                      tag: 'product-image-preview-${product.id}',
                      child: Container(
                        width: double.infinity,
                        decoration: BoxDecoration(
                          color: const Color(0xFFF8FAFC),
                          borderRadius: BorderRadius.circular(9),
                        ),
                        clipBehavior: Clip.antiAlias,
                        child: Padding(
                          padding: const EdgeInsets.all(4),
                          child: (product.displayFotoUrl ?? '').trim().isEmpty
                              ? const Center(
                                  child: Icon(
                                    Icons.inventory_2_outlined,
                                    size: 32,
                                    color: Color(0xFF94A3B8),
                                  ),
                                )
                              : ProductNetworkImage(
                                  imageUrl: product.displayFotoUrl!,
                                  productId: product.id,
                                  productName: product.nombre,
                                  originalUrl: product.originalFotoUrl,
                                  fit: BoxFit.contain,
                                  loading: const Center(
                                    child: Icon(
                                      Icons.inventory_2_outlined,
                                      size: 30,
                                      color: Color(0xFFCBD5E1),
                                    ),
                                  ),
                                  fallback: const Center(
                                    child: Icon(
                                      Icons.broken_image_outlined,
                                      size: 30,
                                      color: Color(0xFF94A3B8),
                                    ),
                                  ),
                                ),
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 3),
                Expanded(
                  flex: 57,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SizedBox(
                        height: 28,
                        child: Align(
                          alignment: Alignment.topLeft,
                          child: Text(
                            product.nombre,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Color(0xFF1E293B),
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              height: 1.16,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        money(product.precio),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Color(0xFF1E293B),
                          fontSize: 13.6,
                          fontWeight: FontWeight.w700,
                          height: 1,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          if (stockText != null)
                            Flexible(
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 6,
                                  vertical: 2.5,
                                ),
                                decoration: BoxDecoration(
                                  color: outOfStock
                                      ? const Color(0xFFF1F5F9)
                                      : const Color(0xFFE4F8FF),
                                  borderRadius: BorderRadius.circular(6),
                                  border: Border.all(
                                    color: outOfStock
                                        ? const Color(0xFFDDE7F3)
                                        : const Color(0xFFCDEFFF),
                                  ),
                                ),
                                child: Text(
                                  stockText,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: outOfStock
                                        ? const Color(0xFF111827)
                                        : const Color(0xFF0D5EA6),
                                    fontSize: 9.6,
                                    fontWeight: FontWeight.w500,
                                    height: 1,
                                  ),
                                ),
                              ),
                            ),
                          if (stockText != null) const Spacer(),
                          if (stockText == null) const Spacer(),
                          Container(
                            width: 31,
                            height: 31,
                            decoration: BoxDecoration(
                              color: const Color(0xFFDDF6FF),
                              borderRadius: BorderRadius.circular(9),
                              border: Border.all(
                                color: const Color(0xFFBEEBFF),
                              ),
                              boxShadow: [
                                BoxShadow(
                                  color: const Color(
                                    0xFF0D5EA6,
                                  ).withValues(alpha: 0.10),
                                  blurRadius: 8,
                                  offset: const Offset(0, 3),
                                ),
                              ],
                            ),
                            child: const Icon(
                              Icons.add_rounded,
                              color: Color(0xFF0D5EA6),
                              size: 20,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _ProductImagePreviewScreen extends StatelessWidget {
  const _ProductImagePreviewScreen({
    required this.product,
    required this.money,
    required this.showAdminCost,
  });

  final ProductModel product;
  final String Function(double) money;
  final bool showAdminCost;

  @override
  Widget build(BuildContext context) {
    final imageUrl = (product.displayFotoUrl ?? '').trim();
    final hasImage = imageUrl.isNotEmpty;
    final bottomSafe = MediaQuery.paddingOf(context).bottom;

    return Scaffold(
      backgroundColor: const Color(0xFFF8FBFF),
      body: Container(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Color(0xFFF8FBFF), Color(0xFFF4F8FF), Color(0xFFEEF5FF)],
          ),
        ),
        child: SafeArea(
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
                child: Row(
                  children: [
                    Container(
                      width: 42,
                      height: 42,
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(color: const Color(0xFFE2E8F0)),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withValues(alpha: 0.04),
                            blurRadius: 12,
                            offset: const Offset(0, 4),
                          ),
                        ],
                      ),
                      child: IconButton(
                        tooltip: 'Cerrar',
                        padding: EdgeInsets.zero,
                        onPressed: () => Navigator.of(context).pop(),
                        icon: const Icon(
                          Icons.close_rounded,
                          color: Color(0xFF0F172A),
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            product.nombre,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Color(0xFF0F172A),
                              fontSize: 17,
                              fontWeight: FontWeight.w700,
                              height: 1.12,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Row(
                            children: [
                              Flexible(
                                child: Text(
                                  money(product.precio),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    color: Color(0xFF2563EB),
                                    fontSize: 14,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                              if (showAdminCost) ...[
                                const SizedBox(width: 10),
                                Flexible(
                                  child: Text(
                                    'COSTE ${money(product.costo)}',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      color: Color(0xFFDC2626),
                                      fontSize: 12.5,
                                      fontWeight: FontWeight.w800,
                                    ),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: Padding(
                  padding: EdgeInsets.fromLTRB(14, 8, 14, 18 + bottomSafe),
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(22),
                      border: Border.all(color: const Color(0xFFE2E8F0)),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withValues(alpha: 0.06),
                          blurRadius: 24,
                          offset: const Offset(0, 12),
                        ),
                      ],
                    ),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(22),
                      child: Hero(
                        tag: 'product-image-preview-${product.id}',
                        child: InteractiveViewer(
                          minScale: 1,
                          maxScale: 4,
                          clipBehavior: Clip.none,
                          child: Center(
                            child: hasImage
                                ? ProductNetworkImage(
                                    imageUrl: imageUrl,
                                    productId: product.id,
                                    productName: product.nombre,
                                    originalUrl: product.originalFotoUrl,
                                    fit: BoxFit.contain,
                                    loading: const Center(
                                      child: SizedBox(
                                        width: 28,
                                        height: 28,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 2.4,
                                          color: Color(0xFF2563EB),
                                        ),
                                      ),
                                    ),
                                    fallback: const _ProductPreviewPlaceholder(
                                      icon: Icons.broken_image_outlined,
                                      label: 'Imagen no disponible',
                                    ),
                                  )
                                : const _ProductPreviewPlaceholder(
                                    icon: Icons.inventory_2_outlined,
                                    label: 'Producto sin imagen',
                                  ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ProductPreviewPlaceholder extends StatelessWidget {
  const _ProductPreviewPlaceholder({required this.icon, required this.label});

  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 54, color: const Color(0xFF94A3B8)),
        const SizedBox(height: 12),
        Text(
          label,
          textAlign: TextAlign.center,
          style: const TextStyle(
            color: Color(0xFF64748B),
            fontSize: 14,
            fontWeight: FontWeight.w600,
          ),
        ),
      ],
    );
  }
}

const bool _useModernDesktopCatalogGrid = true;

class _DesktopCatalogStatusBanner extends StatelessWidget {
  const _DesktopCatalogStatusBanner({
    required this.icon,
    required this.text,
    required this.actionLabel,
    required this.onAction,
    this.error = false,
  });

  final IconData icon;
  final String text;
  final String actionLabel;
  final VoidCallback onAction;
  final bool error;

  @override
  Widget build(BuildContext context) {
    final color = error ? const Color(0xFFB91C1C) : const Color(0xFF075985);
    final background = error
        ? const Color(0xFFFEE2E2)
        : const Color(0xFFE0F2FE);
    return Container(
      margin: const EdgeInsets.only(top: 6),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(7),
        border: Border.all(color: color.withValues(alpha: 0.18)),
      ),
      child: Row(
        children: [
          Icon(icon, size: 16, color: color),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.labelSmall?.copyWith(
                color: color,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          TextButton(
            onPressed: onAction,
            style: TextButton.styleFrom(
              foregroundColor: color,
              visualDensity: VisualDensity.compact,
              padding: const EdgeInsets.symmetric(horizontal: 8),
            ),
            child: Text(actionLabel),
          ),
        ],
      ),
    );
  }
}

class _DesktopCatalogPane extends StatefulWidget {
  const _DesktopCatalogPane({
    required this.searchController,
    required this.searchFocusNode,
    required this.selectedCategories,
    required this.categories,
    required this.managedCategories,
    required this.allProducts,
    required this.visibleProducts,
    required this.pinnedProductIds,
    required this.inventoryEnabled,
    required this.loadingProducts,
    required this.error,
    required this.hasMore,
    required this.loadingMore,
    required this.offline,
    required this.money,
    required this.onSearchChanged,
    required this.onSearchSubmitted,
    required this.onToggleCategory,
    required this.onClearCategories,
    required this.onAddProduct,
    required this.onTogglePinnedProduct,
    required this.onAddExternalItem,
    required this.onOpenNewProduct,
    required this.onOpenStockAdjustments,
    required this.onLoadMore,
    required this.onRetryProducts,
  });

  final TextEditingController searchController;
  final FocusNode searchFocusNode;
  final Set<String> selectedCategories;
  final List<String> categories;
  final List<InventoryCategoryModel> managedCategories;
  final List<ProductModel> allProducts;
  final List<ProductModel> visibleProducts;
  final Set<String> pinnedProductIds;
  final bool inventoryEnabled;
  final bool loadingProducts;
  final String? error;
  final bool hasMore;
  final bool loadingMore;
  final bool offline;
  final String Function(double) money;
  final VoidCallback onSearchChanged;
  final VoidCallback onSearchSubmitted;
  final ValueChanged<String> onToggleCategory;
  final VoidCallback onClearCategories;
  final _CatalogProductAddCallback onAddProduct;
  final ValueChanged<ProductModel> onTogglePinnedProduct;
  final VoidCallback onAddExternalItem;
  final VoidCallback onOpenNewProduct;
  final VoidCallback onOpenStockAdjustments;
  final VoidCallback onLoadMore;
  final VoidCallback onRetryProducts;

  @override
  State<_DesktopCatalogPane> createState() => _DesktopCatalogPaneState();
}

class _DesktopCatalogPaneState extends State<_DesktopCatalogPane> {
  late final ScrollController _gridScrollController;
  bool _categoryRailExpanded = false;

  @override
  void initState() {
    super.initState();
    _gridScrollController = ScrollController();
  }

  @override
  void dispose() {
    _gridScrollController.dispose();
    super.dispose();
  }

  void _handleCategoryRailExpansionChanged(bool expanded) {
    if (_categoryRailExpanded == expanded) return;
    setState(() => _categoryRailExpanded = expanded);
  }

  @override
  Widget build(BuildContext context) {
    final hasCategories = widget.categories.isNotEmpty;
    final catalogLeftInset = hasCategories ? 0.0 : 8.0;

    return DecoratedBox(
      decoration: const BoxDecoration(
        color: Color(0xFFEFF5F8),
        border: Border(right: BorderSide(color: _billingBorderColor)),
      ),
      child: _useModernDesktopCatalogGrid
          ? Stack(
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (hasCategories) ...[
                      const SizedBox(
                        width: _DesktopCategoryRail.collapsedWidth,
                      ),
                      const SizedBox(width: 6),
                    ],
                    Expanded(
                      child: Padding(
                        padding: EdgeInsets.fromLTRB(catalogLeftInset, 4, 8, 8),
                        child: Column(
                          children: [
                            _buildDesktopCatalogCommandBar(),
                            if (widget.offline)
                              _DesktopCatalogStatusBanner(
                                icon: Icons.cloud_off_rounded,
                                text:
                                    'Sin conexión: mostrando productos guardados en este dispositivo',
                                actionLabel: 'Reintentar',
                                onAction: widget.onRetryProducts,
                              ),
                            if (widget.error != null &&
                                widget.visibleProducts.isEmpty)
                              _DesktopCatalogStatusBanner(
                                icon: Icons.error_outline_rounded,
                                text: widget.error!,
                                actionLabel: 'Reintentar',
                                onAction: widget.onRetryProducts,
                                error: true,
                              ),
                            if (widget.loadingProducts &&
                                widget.visibleProducts.isEmpty)
                              const LinearProgressIndicator(minHeight: 2),
                            const SizedBox(height: 8),
                            Expanded(
                              child: LayoutBuilder(
                                builder: (context, constraints) {
                                  return _buildModernDesktopCatalogGrid(
                                    constraints,
                                  );
                                },
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
                if (hasCategories)
                  Positioned(
                    left: 0,
                    top: 0,
                    bottom: 0,
                    child: _DesktopCategoryRail(
                      categories: widget.categories,
                      allProducts: widget.allProducts,
                      managedCategories: widget.managedCategories,
                      selectedCategories: widget.selectedCategories,
                      onToggleCategory: widget.onToggleCategory,
                      onClearCategories: widget.onClearCategories,
                      onExpansionChanged: _handleCategoryRailExpansionChanged,
                    ),
                  ),
              ],
            )
          : Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(2, 2, 8, 8),
                  child: Column(
                    children: [
                      _buildDesktopCatalogCommandBar(),
                      _DesktopCategoryStrip(
                        categories: widget.categories,
                        allProducts: widget.allProducts,
                        managedCategories: widget.managedCategories,
                        selectedCategories: widget.selectedCategories,
                        onToggleCategory: widget.onToggleCategory,
                        onClearCategories: widget.onClearCategories,
                      ),
                      const SizedBox(height: 6),
                    ],
                  ),
                ),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(2, 0, 8, 8),
                    child: LayoutBuilder(
                      builder: (context, constraints) {
                        return _buildLegacyDesktopCatalogGrid(constraints);
                      },
                    ),
                  ),
                ),
              ],
            ),
    );
  }

  Widget _buildDesktopCatalogCommandBar() => SalesCatalogCommandBar(
    controller: widget.searchController,
    focusNode: widget.searchFocusNode,
    inventoryEnabled: widget.inventoryEnabled,
    onSearchChanged: widget.onSearchChanged,
    onSearchSubmitted: widget.onSearchSubmitted,
    onNewProduct: widget.onOpenNewProduct,
    onStock: widget.onOpenStockAdjustments,
  );

  Widget _buildModernDesktopCatalogGrid(BoxConstraints constraints) {
    final width = constraints.maxWidth;
    const horizontalGutter = 6.0;
    final layoutWidth = (width - (horizontalGutter * 2)).clamp(
      240.0,
      double.infinity,
    );
    final targetTileWidth = layoutWidth >= 1500
        ? 176.0
        : layoutWidth >= 1180
        ? 166.0
        : 156.0;
    final columns = (layoutWidth / targetTileWidth).ceil().clamp(2, 9);
    const spacing = 11.0;
    final cardWidth = (layoutWidth - spacing * (columns - 1)) / columns;
    final cardHeight = (cardWidth / 0.72).clamp(194.0, 224.0);
    final quickSaleWidth = cardWidth;
    final quickSaleHeight = cardHeight;
    final extraSlots = 1 + (widget.loadingMore ? 1 : 0);
    final totalSlots = widget.visibleProducts.length + extraSlots;
    final rows = (totalSlots / columns).ceil().clamp(1, 999);
    final contentHeight = rows * cardHeight + (rows - 1) * spacing;

    return Stack(
      children: [
        Positioned.fill(
          child: ScrollConfiguration(
            behavior: ScrollConfiguration.of(
              context,
            ).copyWith(scrollbars: false),
            child: InfiniteScrollLoadMoreListener(
              threshold: 480,
              hasMore: widget.hasMore,
              isLoadingMore: widget.loadingMore,
              resetKeys: <Object?>[
                widget.searchController.text.trim(),
                (widget.selectedCategories.toList()..sort()).join('|'),
              ],
              onLoadMore: widget.onLoadMore,
              child: SizedBox(
                child: SingleChildScrollView(
                  controller: _gridScrollController,
                  physics: const AlwaysScrollableScrollPhysics(),
                  padding: const EdgeInsets.fromLTRB(
                    horizontalGutter,
                    0,
                    horizontalGutter,
                    12,
                  ),
                  child: SizedBox(
                    height: contentHeight.clamp(
                      constraints.maxHeight,
                      double.infinity,
                    ),
                    child: Stack(
                      clipBehavior: Clip.none,
                      children: [
                        Positioned(
                          left: 0,
                          top: 0,
                          width: quickSaleWidth,
                          height: quickSaleHeight,
                          child: _DesktopManualSaleGridCard(
                            onTap: widget.onAddExternalItem,
                          ),
                        ),
                        for (
                          var index = 0;
                          index < widget.visibleProducts.length;
                          index++
                        )
                          Positioned(
                            left:
                                ((index + 1) % columns) * (cardWidth + spacing),
                            top:
                                ((index + 1) ~/ columns) *
                                (cardHeight + spacing),
                            width: cardWidth,
                            height: cardHeight,
                            child: _ModernDesktopProductCard(
                              product: widget.visibleProducts[index],
                              money: widget.money,
                              pinned: widget.pinnedProductIds.contains(
                                widget.visibleProducts[index].id.trim(),
                              ),
                              showStockState: shouldShowBillingStockState(
                                companyInventoryEnabled:
                                    widget.inventoryEnabled,
                                product: widget.visibleProducts[index],
                              ),
                              onTap: (globalStart) => widget.onAddProduct(
                                widget.visibleProducts[index],
                                globalStart,
                              ),
                              onTogglePinned: () =>
                                  widget.onTogglePinnedProduct(
                                    widget.visibleProducts[index],
                                  ),
                            ),
                          ),
                        if (widget.loadingMore)
                          Positioned(
                            left:
                                ((widget.visibleProducts.length + 1) %
                                    columns) *
                                (cardWidth + spacing),
                            top:
                                ((widget.visibleProducts.length + 1) ~/
                                    columns) *
                                (cardHeight + spacing),
                            width: cardWidth,
                            height: cardHeight,
                            child: const Center(
                              child: SizedBox(
                                width: 22,
                                height: 22,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
        const Positioned(
          left: horizontalGutter,
          right: horizontalGutter,
          top: 0,
          height: 8,
          child: IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    Color(0x66EFF5F8),
                    Color(0x22EFF5F8),
                    Color(0x00EFF5F8),
                  ],
                  stops: [0, 0.55, 1],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildLegacyDesktopCatalogGrid(BoxConstraints constraints) {
    final width = constraints.maxWidth;
    const horizontalGutter = 6.0;
    final layoutWidth = (width - (horizontalGutter * 2)).clamp(
      240.0,
      double.infinity,
    );
    final columns = layoutWidth >= 1600
        ? 8
        : layoutWidth >= 1280
        ? 7
        : layoutWidth >= 1000
        ? 6
        : 5;
    const spacing = 8.0;
    final cardWidth = (layoutWidth - spacing * (columns - 1)) / columns;
    final cardHeight = (cardWidth * 1.02).clamp(95.0, 128.0);
    final manualHeight = cardHeight * 2 + spacing;
    final firstRowsCapacity = (columns - 1) * 2;
    var maxRow = 1;
    if (widget.visibleProducts.length > firstRowsCapacity) {
      final remaining = widget.visibleProducts.length - firstRowsCapacity;
      maxRow += (remaining / columns).ceil();
    }
    final loadingIndex = widget.visibleProducts.length;
    final contentHeight = (maxRow + 1) * cardHeight + maxRow * spacing;

    return ScrollConfiguration(
      behavior: ScrollConfiguration.of(context).copyWith(scrollbars: false),
      child: InfiniteScrollLoadMoreListener(
        threshold: 480,
        hasMore: widget.hasMore,
        isLoadingMore: widget.loadingMore,
        resetKeys: <Object?>[
          widget.searchController.text.trim(),
          (widget.selectedCategories.toList()..sort()).join('|'),
        ],
        onLoadMore: widget.onLoadMore,
        child: SingleChildScrollView(
          controller: _gridScrollController,
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.symmetric(horizontal: horizontalGutter),
          child: SizedBox(
            height: contentHeight.clamp(constraints.maxHeight, double.infinity),
            child: Stack(
              children: [
                Positioned(
                  left: 0,
                  top: 0,
                  width: cardWidth,
                  height: manualHeight,
                  child: _DesktopExternalProductCard(
                    onTap: widget.onAddExternalItem,
                  ),
                ),
                for (
                  var index = 0;
                  index < widget.visibleProducts.length;
                  index++
                )
                  Positioned(
                    left:
                        _desktopCatalogProductColumn(index, columns) *
                        (cardWidth + spacing),
                    top:
                        _desktopCatalogProductRow(index, columns) *
                        (cardHeight + spacing),
                    width: cardWidth,
                    height: cardHeight,
                    child: _DesktopProductCard(
                      product: widget.visibleProducts[index],
                      money: widget.money,
                      showStockState: shouldShowBillingStockState(
                        companyInventoryEnabled: widget.inventoryEnabled,
                        product: widget.visibleProducts[index],
                      ),
                      onTap: () => widget.onAddProduct(
                        widget.visibleProducts[index],
                        null,
                      ),
                    ),
                  ),
                if (widget.loadingMore)
                  Positioned(
                    left:
                        _desktopCatalogProductColumn(loadingIndex, columns) *
                        (cardWidth + spacing),
                    top:
                        _desktopCatalogProductRow(loadingIndex, columns) *
                        (cardHeight + spacing),
                    width: cardWidth,
                    height: cardHeight,
                    child: const Center(
                      child: SizedBox(
                        width: 22,
                        height: 22,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

int _desktopCatalogProductColumn(int index, int columns) {
  final firstRowsCapacity = (columns - 1) * 2;
  if (index < firstRowsCapacity) {
    return (index % (columns - 1)) + 1;
  }
  return (index - firstRowsCapacity) % columns;
}

int _desktopCatalogProductRow(int index, int columns) {
  final firstRowsCapacity = (columns - 1) * 2;
  if (index < firstRowsCapacity) {
    return index ~/ (columns - 1);
  }
  return 2 + ((index - firstRowsCapacity) ~/ columns);
}

/// Clasificación fiscal de una partida manual.
///
/// En el formulario se muestra como un recuadro cuadrado pequeño: empieza en
/// **Producto** y un interruptor compacto lo cambia a **Servicio**. En el cobro
/// de partidas antiguas sin clasificar ([allowUnselected]) no hay valor por
/// defecto: se ofrecen las dos opciones y el vendedor debe elegir, porque esa
/// clasificación se declara a la DGII.
class _ManualFiscalTypeSwitch extends StatelessWidget {
  const _ManualFiscalTypeSwitch({
    required this.value,
    required this.onChanged,
    this.allowUnselected = false,
  });

  final String? value;
  final ValueChanged<String> onChanged;
  final bool allowUnselected;

  @override
  Widget build(BuildContext context) {
    if (allowUnselected) return _buildExplicitChoice(context);
    return _buildCompactSwitch(context);
  }

  Widget _buildExplicitChoice(BuildContext context) {
    return SegmentedButton<String>(
      showSelectedIcon: false,
      emptySelectionAllowed: true,
      style: SegmentedButton.styleFrom(
        visualDensity: VisualDensity.compact,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(4)),
      ),
      segments: const [
        ButtonSegment(
          value: 'PRODUCT',
          label: Text('Producto'),
          icon: Icon(Icons.inventory_2_outlined, size: 16),
        ),
        ButtonSegment(
          value: 'SERVICE',
          label: Text('Servicio'),
          icon: Icon(Icons.handyman_outlined, size: 16),
        ),
      ],
      selected: value == null ? const <String>{} : {value!},
      onSelectionChanged: (selection) {
        if (selection.isNotEmpty) onChanged(selection.first);
      },
    );
  }

  Widget _buildCompactSwitch(BuildContext context) {
    final theme = Theme.of(context);
    final isService = value == 'SERVICE';
    final accent = isService
        ? const Color(0xFFB45309)
        : const Color(0xFF1957E6);
    return Semantics(
      label: 'Clasificación fiscal',
      value: isService ? 'Servicio' : 'Producto',
      child: Container(
        decoration: BoxDecoration(
          color: isService
              ? const Color(0xFFFFFBEB)
              : const Color(0xFFF8FAFC),
          border: Border.all(
            color: isService
                ? const Color(0xFFF59E0B)
                : const Color(0xFFCBD5E1),
          ),
          borderRadius: BorderRadius.circular(4),
        ),
        padding: const EdgeInsets.fromLTRB(8, 1, 2, 1),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              isService
                  ? Icons.handyman_outlined
                  : Icons.inventory_2_outlined,
              size: 15,
              color: accent,
            ),
            const SizedBox(width: 6),
            Text(
              isService ? 'Servicio' : 'Producto',
              style: theme.textTheme.labelMedium?.copyWith(
                fontWeight: FontWeight.w700,
                color: accent,
              ),
            ),
            if (!isService) ...[
              const SizedBox(width: 6),
              Text(
                'Servicio',
                style: theme.textTheme.labelSmall?.copyWith(
                  color: const Color(0xFF64748B),
                ),
              ),
            ],
            Transform.scale(
              scale: 0.66,
              child: Switch.adaptive(
                value: isService,
                materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                onChanged: (service) =>
                    onChanged(service ? 'SERVICE' : 'PRODUCT'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class DesktopManualItemPanel extends StatefulWidget {
  const DesktopManualItemPanel({
    super.key,
    required this.item,
    required this.money,
    required this.parseAmount,
    required this.formatAmount,
    required this.isAdmin,
    this.electronicInvoicingEnabled = false,
    required this.measurementUnitsEnabled,
    required this.unitOptions,
    required this.onCancel,
    required this.onSubmit,
  });

  final CotizacionItem? item;
  final String Function(double value) money;
  final double? Function(String raw) parseAmount;
  final String Function(num value) formatAmount;
  final bool isAdmin;
  final bool electronicInvoicingEnabled;
  final bool measurementUnitsEnabled;
  final List<UnitOfMeasureModel> unitOptions;
  final VoidCallback onCancel;
  final void Function({
    required String name,
    required double qty,
    required UnitOfMeasureModel unit,
    required double unitPrice,
    required double? externalCost,
    required String? manualItemType,
  })
  onSubmit;

  @override
  State<DesktopManualItemPanel> createState() => _DesktopManualItemPanelState();
}

class _DesktopManualItemPanelState extends State<DesktopManualItemPanel> {
  String? _manualItemType;
  late final TextEditingController _nameCtrl;
  late final TextEditingController _qtyCtrl;
  late final TextEditingController _costCtrl;
  late final TextEditingController _priceCtrl;
  final FocusNode _nameFocus = FocusNode();
  final FocusNode _qtyFocus = FocusNode();
  final FocusNode _costFocus = FocusNode();
  final FocusNode _priceFocus = FocusNode();
  String? _manualError;
  UnitOfMeasureModel _selectedUnit = UnitOfMeasureModel.unit;

  @override
  void initState() {
    super.initState();
    final item = widget.item;
    _manualItemType = item?.manualItemType ?? 'PRODUCT';
    _selectedUnit = widget.measurementUnitsEnabled
        ? item?.unitSnapshot ?? UnitOfMeasureModel.unit
        : UnitOfMeasureModel.unit;
    if (!widget.unitOptions.any((unit) => unit.id == _selectedUnit.id)) {
      _selectedUnit = UnitOfMeasureModel.unit;
    }
    _nameCtrl = TextEditingController(text: item?.nombre ?? '');
    _qtyCtrl = TextEditingController(
      text: formatQuantityValue(item?.qty ?? 1, unit: _selectedUnit),
    );
    _costCtrl = TextEditingController(
      text: item?.externalCostUnit == null
          ? ''
          : widget.formatAmount(item!.externalCostUnit!),
    );
    _priceCtrl = TextEditingController(
      text: item == null ? '' : widget.formatAmount(item.unitPrice),
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _nameFocus.requestFocus();
    });
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _qtyCtrl.dispose();
    _costCtrl.dispose();
    _priceCtrl.dispose();
    _nameFocus.dispose();
    _qtyFocus.dispose();
    _costFocus.dispose();
    _priceFocus.dispose();
    super.dispose();
  }

  double get _qty => widget.parseAmount(_qtyCtrl.text) ?? 0;
  double get _cost => widget.parseAmount(_costCtrl.text) ?? 0;
  double get _price => widget.parseAmount(_priceCtrl.text) ?? 0;
  double get _total => _qty * _price;
  double get _profit => _qty * (_price - _cost);

  InputDecoration _decoration(String label) {
    return InputDecoration(
      labelText: label,
      filled: true,
      fillColor: const Color(0xFFF8FAFC),
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(8),
        borderSide: const BorderSide(color: Color(0xFFCBD5E1)),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(8),
        borderSide: const BorderSide(color: Color(0xFFCBD5E1)),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(8),
        borderSide: const BorderSide(color: Color(0xFF1957E6), width: 1.4),
      ),
    );
  }

  void _submit() {
    final name = _nameCtrl.text.trim();
    if (name.isEmpty) {
      setState(() => _manualError = 'Completa el nombre del producto.');
      _nameFocus.requestFocus();
      return;
    }
    if (_qty <= 0) {
      setState(
        () => _manualError =
            validateQuantityForUnit(_qty, unit: _selectedUnit) ??
            'La cantidad debe ser mayor que cero.',
      );
      _qtyFocus.requestFocus();
      return;
    }
    final qtyError = validateQuantityForUnit(_qty, unit: _selectedUnit);
    if (qtyError != null) {
      setState(() => _manualError = qtyError);
      _qtyFocus.requestFocus();
      return;
    }
    if (_price <= 0) {
      setState(
        () => _manualError = 'El precio unitario debe ser mayor que cero.',
      );
      _priceFocus.requestFocus();
      return;
    }
    setState(() => _manualError = null);
    widget.onSubmit(
      name: name,
      qty: _qty,
      unit: _selectedUnit,
      unitPrice: _price,
      externalCost: _costCtrl.text.trim().isEmpty ? null : _cost,
      manualItemType: widget.electronicInvoicingEnabled ? _manualItemType : widget.item?.manualItemType,
    );
  }

  List<FocusNode> get _fieldFocusOrder => [
    _nameFocus,
    _qtyFocus,
    _costFocus,
    _priceFocus,
  ];

  void _moveFieldFocus(FocusNode current, int direction) {
    final fields = _fieldFocusOrder;
    final index = fields.indexOf(current);
    if (index < 0) return;
    final nextIndex = (index + direction).clamp(0, fields.length - 1);
    fields[nextIndex].requestFocus();
  }

  KeyEventResult _handleFieldKey(FocusNode current, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.arrowDown) {
      _moveFieldFocus(current, 1);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowUp) {
      _moveFieldFocus(current, -1);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter) {
      _submit();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  Widget _keyboardField({
    required FocusNode focusNode,
    required TextEditingController controller,
    required InputDecoration decoration,
    TextInputType? keyboardType,
    TextInputAction textInputAction = TextInputAction.next,
    ValueChanged<String>? onChanged,
  }) {
    return Focus(
      onKeyEvent: (_, event) => _handleFieldKey(focusNode, event),
      child: TextField(
        focusNode: focusNode,
        controller: controller,
        keyboardType: keyboardType,
        textInputAction: textInputAction,
        onChanged: (value) {
          if (_manualError != null) setState(() => _manualError = null);
          onChanged?.call(value);
        },
        onSubmitted: (_) => _submit(),
        decoration: decoration,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final editing = widget.item != null;
    final theme = Theme.of(context);

    return DecoratedBox(
      decoration: const BoxDecoration(
        color: Colors.white,
        border: Border(right: BorderSide(color: _billingBorderColor)),
      ),
      child: _ScrollableSalesPane(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(18, 16, 18, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    width: 42,
                    height: 42,
                    decoration: BoxDecoration(
                      color: const Color(0xFFE0F2FE),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: const Icon(
                      Icons.add_shopping_cart_outlined,
                      color: Color(0xFF075985),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          editing ? 'Editar producto manual' : 'Venta rápida',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w900,
                            color: const Color(0xFF0F172A),
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          'Venta puntual sin registrar en catálogo.',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: const Color(0xFF64748B),
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: 'Cerrar',
                    onPressed: widget.onCancel,
                    icon: const Icon(Icons.close_rounded),
                  ),
                ],
              ),
              const SizedBox(height: 18),
              if (widget.electronicInvoicingEnabled)
                _ManualFiscalTypeSwitch(value: _manualItemType,
                  onChanged: (value) => setState(() => _manualItemType = value)),
              _keyboardField(
                focusNode: _nameFocus,
                controller: _nameCtrl,
                textInputAction: TextInputAction.next,
                decoration: _decoration('Nombre del producto o servicio'),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: _keyboardField(
                      focusNode: _qtyFocus,
                      controller: _qtyCtrl,
                      keyboardType: const TextInputType.numberWithOptions(
                        decimal: true,
                      ),
                      onChanged: (_) => setState(() {}),
                      decoration: _decoration('Cantidad'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: _keyboardField(
                      focusNode: _costFocus,
                      controller: _costCtrl,
                      keyboardType: const TextInputType.numberWithOptions(
                        decimal: true,
                      ),
                      onChanged: (_) => setState(() {}),
                      decoration: _decoration('Costo unitario'),
                    ),
                  ),
                ],
              ),
              if (widget.measurementUnitsEnabled) ...[
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  initialValue: _selectedUnit.id,
                  isExpanded: true,
                  decoration: _decoration('Unidad de medida'),
                  items: [
                    for (final unit in widget.unitOptions)
                      DropdownMenuItem<String>(
                        value: unit.id,
                        child: Text('${unit.name} (${unit.symbol})'),
                      ),
                  ],
                  onChanged: (value) {
                    final next = widget.unitOptions.firstWhere(
                      (unit) => unit.id == value,
                      orElse: () => UnitOfMeasureModel.unit,
                    );
                    setState(() => _selectedUnit = next);
                  },
                ),
              ],
              const SizedBox(height: 12),
              _keyboardField(
                focusNode: _priceFocus,
                controller: _priceCtrl,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                textInputAction: TextInputAction.done,
                onChanged: (_) => setState(() {}),
                decoration: _decoration('Precio unitario'),
              ),
              const SizedBox(height: 14),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 12,
                ),
                decoration: BoxDecoration(
                  color: const Color(0xFFF1F5F9),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: const Color(0xFFE2E8F0)),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: _ManualItemMetric(
                        label: 'Total',
                        value: widget.money(_total),
                      ),
                    ),
                    if (widget.isAdmin) ...[
                      Container(
                        width: 1,
                        height: 30,
                        color: const Color(0xFFE2E8F0),
                      ),
                      Expanded(
                        child: _ManualItemMetric(
                          label: 'Utilidad',
                          value: widget.money(_profit),
                          alignEnd: true,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              if (_manualError != null) ...[
                const SizedBox(height: 10),
                Text(
                  _manualError!,
                  style: const TextStyle(
                    color: Color(0xFFDC2626),
                    fontWeight: FontWeight.w800,
                    fontSize: 12,
                  ),
                ),
              ],
              const Spacer(),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      onPressed: widget.onCancel,
                      style: OutlinedButton.styleFrom(
                        minimumSize: const Size.fromHeight(48),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(8),
                        ),
                      ),
                      child: const Text('Cancelar'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: FilledButton(
                      onPressed: _submit,
                      style: FilledButton.styleFrom(
                        minimumSize: const Size.fromHeight(48),
                        backgroundColor: const Color(0xFF1957E6),
                        foregroundColor: Colors.white,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(8),
                        ),
                      ),
                      child: Text(editing ? 'Guardar' : 'Agregar'),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Mantiene las acciones abajo y permite acceder al formulario en poca altura.
class _ScrollableSalesPane extends StatelessWidget {
  const _ScrollableSalesPane({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) => SingleChildScrollView(
      child: ConstrainedBox(
        constraints: BoxConstraints(minHeight: constraints.maxHeight),
        child: IntrinsicHeight(child: child),
      ),
    ),
  );
}

class DesktopCalculatorPane extends StatefulWidget {
  const DesktopCalculatorPane({super.key, required this.onClose});

  final VoidCallback onClose;

  @override
  State<DesktopCalculatorPane> createState() => _DesktopCalculatorPaneState();
}

class _DesktopCalculatorPaneState extends State<DesktopCalculatorPane> {
  final FocusNode _focusNode = FocusNode();
  String _expression = '';
  String _result = '0';
  String? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focusNode.requestFocus();
    });
  }

  @override
  void dispose() {
    _focusNode.dispose();
    super.dispose();
  }

  void _append(String value) {
    setState(() {
      _error = null;
      _expression += value;
      _previewResult();
    });
  }

  void _clear() {
    setState(() {
      _expression = '';
      _result = '0';
      _error = null;
    });
  }

  void _backspace() {
    if (_expression.isEmpty) return;
    setState(() {
      _expression = _expression.substring(0, _expression.length - 1);
      _error = null;
      _previewResult();
    });
  }

  void _calculate() {
    if (_expression.trim().isEmpty) return;
    try {
      final value = _ExpressionEvaluator(_expression).parse();
      setState(() {
        _result = _formatCalculatorNumber(value);
        _expression = _result;
        _error = null;
      });
    } catch (_) {
      setState(() => _error = 'Revisa la operación');
    }
  }

  void _previewResult() {
    if (_expression.trim().isEmpty) {
      _result = '0';
      return;
    }
    try {
      _result = _formatCalculatorNumber(
        _ExpressionEvaluator(_expression).parse(),
      );
    } catch (_) {
      _result = '...';
    }
  }

  KeyEventResult _handleKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    final label = key.keyLabel;
    final numpadDigits = {
      LogicalKeyboardKey.numpad0: '0',
      LogicalKeyboardKey.numpad1: '1',
      LogicalKeyboardKey.numpad2: '2',
      LogicalKeyboardKey.numpad3: '3',
      LogicalKeyboardKey.numpad4: '4',
      LogicalKeyboardKey.numpad5: '5',
      LogicalKeyboardKey.numpad6: '6',
      LogicalKeyboardKey.numpad7: '7',
      LogicalKeyboardKey.numpad8: '8',
      LogicalKeyboardKey.numpad9: '9',
    };
    final numpadOperators = {
      LogicalKeyboardKey.numpadAdd: '+',
      LogicalKeyboardKey.numpadSubtract: '-',
      LogicalKeyboardKey.numpadMultiply: '*',
      LogicalKeyboardKey.numpadDivide: '/',
    };

    final numpadDigit = numpadDigits[key];
    if (numpadDigit != null) {
      _append(numpadDigit);
      return KeyEventResult.handled;
    }
    final numpadOperator = numpadOperators[key];
    if (numpadOperator != null) {
      _append(numpadOperator);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.numpadDecimal) {
      _append('.');
      return KeyEventResult.handled;
    }

    if (RegExp(r'^[0-9]$').hasMatch(label)) {
      _append(label);
      return KeyEventResult.handled;
    }
    if (label == '.' || label == ',') {
      _append('.');
      return KeyEventResult.handled;
    }
    if (label == '+' || label == '-' || label == '*' || label == '/') {
      _append(label);
      return KeyEventResult.handled;
    }
    if (label == '(' || label == ')') {
      _append(label);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter ||
        label == '=') {
      _calculate();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.backspace) {
      _backspace();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.escape) {
      widget.onClose();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.delete || label.toLowerCase() == 'c') {
      _clear();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final buttons = [
      'C',
      '(',
      ')',
      '÷',
      '7',
      '8',
      '9',
      '×',
      '4',
      '5',
      '6',
      '-',
      '1',
      '2',
      '3',
      '+',
      '0',
      '.',
      '⌫',
      '=',
    ];

    return LayoutBuilder(
      builder: (context, constraints) => Align(
        alignment: Alignment.centerRight,
        child: SizedBox(
          height: math.min(560, constraints.maxHeight),
          child: Focus(
            focusNode: _focusNode,
            onKeyEvent: _handleKey,
            child: Container(
              height: double.infinity,
              decoration: const BoxDecoration(
                color: AppColors.textPrimary,
                border: Border(right: BorderSide(color: _billingBorderColor)),
              ),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
                child: Column(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: AppColors.textPrimary,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: AppColors.textSecondary),
                      ),
                      child: Row(
                        children: [
                          Container(
                            width: 38,
                            height: 38,
                            decoration: BoxDecoration(
                              color: const Color(0xFFEAF1FF),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: const Icon(
                              Icons.calculate_outlined,
                              color: Color(0xFF1957E6),
                            ),
                          ),
                          const SizedBox(width: 10),
                          const Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'Calculadora',
                                  style: TextStyle(
                                    fontSize: 16,
                                    fontWeight: FontWeight.w900,
                                    color: AppColors.surface,
                                  ),
                                ),
                                SizedBox(height: 2),
                                Text(
                                  'Cálculo independiente',
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w700,
                                    color: AppColors.border,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          IconButton(
                            tooltip: 'Cerrar calculadora',
                            onPressed: widget.onClose,
                            icon: const Icon(
                              Icons.close_rounded,
                              color: AppColors.surface,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 10),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
                      decoration: BoxDecoration(
                        color: AppColors.successSoft,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: _billingBorderColor),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          Text(
                            _expression.isEmpty ? '0' : _expression,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            textAlign: TextAlign.end,
                            style: const TextStyle(
                              fontSize: 20,
                              fontWeight: FontWeight.w800,
                              color: Color(0xFF52657A),
                            ),
                          ),
                          const SizedBox(height: 8),
                          Text(
                            _error ?? _result,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: _error == null ? 34 : 18,
                              fontWeight: FontWeight.w900,
                              color: _error == null
                                  ? const Color(0xFF111827)
                                  : Colors.red.shade700,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 10),
                    Expanded(
                      child: LayoutBuilder(
                        builder: (context, keypad) => GridView.builder(
                          physics: const NeverScrollableScrollPhysics(),
                          itemCount: buttons.length,
                          gridDelegate:
                              SliverGridDelegateWithFixedCrossAxisCount(
                                crossAxisCount: 4,
                                crossAxisSpacing: 8,
                                mainAxisSpacing: 8,
                                mainAxisExtent: math.max(
                                  1,
                                  (keypad.maxHeight - 32) / 5,
                                ),
                              ),
                          itemBuilder: (context, index) {
                            final label = buttons[index];
                            final isOperator = [
                              '÷',
                              '×',
                              '-',
                              '+',
                              '=',
                            ].contains(label);
                            final isUtility = label == 'C' || label == '⌫';
                            return _CalculatorButton(
                              label: label,
                              filled: label == '=',
                              operator: isOperator,
                              utility: isUtility,
                              onPressed: () {
                                if (label == 'C') return _clear();
                                if (label == '⌫') return _backspace();
                                if (label == '=') return _calculate();
                                _append(
                                  label == '×'
                                      ? '*'
                                      : label == '÷'
                                      ? '/'
                                      : label,
                                );
                              },
                            );
                          },
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _CalculatorButton extends StatelessWidget {
  const _CalculatorButton({
    required this.label,
    required this.onPressed,
    this.filled = false,
    this.operator = false,
    this.utility = false,
  });

  final String label;
  final VoidCallback onPressed;
  final bool filled;
  final bool operator;
  final bool utility;

  @override
  Widget build(BuildContext context) {
    final background = filled
        ? const Color(0xFF1957E6)
        : operator
        ? const Color(0xFFEAF1FF)
        : utility
        ? const Color(0xFFFFF4E8)
        : Colors.white;
    final foreground = filled
        ? Colors.white
        : operator
        ? const Color(0xFF1957E6)
        : utility
        ? const Color(0xFF9A5A00)
        : const Color(0xFF132337);

    return Material(
      color: background,
      borderRadius: BorderRadius.circular(8),
      child: InkWell(
        onTap: onPressed,
        borderRadius: BorderRadius.circular(8),
        child: Container(
          alignment: Alignment.center,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              color: filled ? const Color(0xFF1957E6) : _billingBorderColor,
            ),
          ),
          child: Text(
            label,
            style: TextStyle(
              color: foreground,
              fontSize: 20,
              fontWeight: FontWeight.w900,
            ),
          ),
        ),
      ),
    );
  }
}

String _formatCalculatorNumber(double value) {
  if (!value.isFinite) throw const FormatException('Invalid number');
  final fixed = value.toStringAsFixed(8);
  return fixed
      .replaceFirst(RegExp(r'0+$'), '')
      .replaceFirst(RegExp(r'\.$'), '');
}

class _ExpressionEvaluator {
  _ExpressionEvaluator(String source)
    : _source = source
          .replaceAll(',', '.')
          .replaceAll('×', '*')
          .replaceAll('÷', '/');

  final String _source;
  int _index = 0;

  double parse() {
    final value = _parseExpression();
    _skipSpaces();
    if (_index != _source.length) throw const FormatException('Invalid input');
    return value;
  }

  double _parseExpression() {
    var value = _parseTerm();
    while (true) {
      _skipSpaces();
      if (_match('+')) {
        value += _parseTerm();
      } else if (_match('-')) {
        value -= _parseTerm();
      } else {
        return value;
      }
    }
  }

  double _parseTerm() {
    var value = _parseFactor();
    while (true) {
      _skipSpaces();
      if (_match('*')) {
        value *= _parseFactor();
      } else if (_match('/')) {
        final divisor = _parseFactor();
        if (divisor == 0) throw const FormatException('Division by zero');
        value /= divisor;
      } else {
        return value;
      }
    }
  }

  double _parseFactor() {
    _skipSpaces();
    if (_match('+')) return _parseFactor();
    if (_match('-')) return -_parseFactor();
    if (_match('(')) {
      final value = _parseExpression();
      if (!_match(')')) throw const FormatException('Missing parenthesis');
      return value;
    }
    return _parseNumber();
  }

  double _parseNumber() {
    _skipSpaces();
    final start = _index;
    while (_index < _source.length) {
      final char = _source[_index];
      if (!RegExp(r'[0-9.]').hasMatch(char)) break;
      _index++;
    }
    if (start == _index) throw const FormatException('Number expected');
    final raw = _source.substring(start, _index);
    final value = double.tryParse(raw);
    if (value == null) throw const FormatException('Invalid number');
    return value;
  }

  bool _match(String char) {
    _skipSpaces();
    if (_index >= _source.length || _source[_index] != char) return false;
    _index++;
    return true;
  }

  void _skipSpaces() {
    while (_index < _source.length && _source[_index].trim().isEmpty) {
      _index++;
    }
  }
}

class _BillingPngIcon extends StatelessWidget {
  const _BillingPngIcon({required this.asset, required this.size, this.color});

  final String asset;
  final double size;

  /// Tiñe el glifo conservando su transparencia. Permite usar el mismo PNG
  /// negro sobre fondo claro, sobre azul o en blanco.
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final pixelRatio = MediaQuery.devicePixelRatioOf(context);
    final cacheSize = (size * pixelRatio).ceil().clamp(32, 96);
    final image = Image.asset(
      asset,
      width: size,
      height: size,
      fit: BoxFit.contain,
      cacheWidth: cacheSize,
      cacheHeight: cacheSize,
      filterQuality: FilterQuality.medium,
      gaplessPlayback: true,
      errorBuilder: (context, error, stackTrace) {
        return Icon(
          Icons.image_not_supported_outlined,
          size: size,
          color: color ?? const Color(0xFF111827),
        );
      },
    );
    final tint = color;
    if (tint == null) return image;
    return ColorFiltered(
      colorFilter: ColorFilter.mode(tint, BlendMode.srcIn),
      child: image,
    );
  }
}

class _QuotePriceListSelector extends StatelessWidget {
  const _QuotePriceListSelector({
    required this.selectedId,
    required this.clientListName,
    required this.busy,
    required this.lists,
    required this.onChanged,
    this.compact = false,
    this.phoneCompact = false,
  });

  final String? selectedId;
  final String? clientListName;
  final bool busy;
  final List<PriceListModel> lists;
  final ValueChanged<String?> onChanged;
  final bool compact;
  final bool phoneCompact;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final defaultLabel = (clientListName ?? '').trim().isEmpty
        ? 'Precio general o del cliente'
        : 'Cliente: ${clientListName!.trim()}';
    final options = [
      DropdownMenuItem<String?>(
        value: null,
        child: Text(defaultLabel, overflow: TextOverflow.ellipsis),
      ),
      for (final list in lists)
        DropdownMenuItem<String?>(
          value: list.id,
          child: Text(list.name, overflow: TextOverflow.ellipsis),
        ),
    ];
    if (phoneCompact) {
      final selected = lists.where((list) => list.id == selectedId).firstOrNull;
      return MenuAnchor(
        menuChildren: [
          MenuItemButton(onPressed: busy ? null : () => onChanged(null), child: Text(defaultLabel)),
          for (final list in lists) MenuItemButton(
            onPressed: busy ? null : () => onChanged(list.id), child: Text(list.name)),
        ],
        builder: (context, controller, _) => MobileSalesSelector(
          title: 'Lista de precios', label: selected?.name ?? defaultLabel,
          icon: Icons.sell_outlined,
          iconAsset: 'assets/image/billing/mobile_price_list.png',
          onTap: busy ? null : () => controller.isOpen ? controller.close() : controller.open(),
        ),
      );
    }
    if (!compact) {
      return SalesDetailPriceListSelector(
        value: selectedId,
        options: options,
        busy: busy,
        onChanged: onChanged,
      );
    }
    return InputDecorator(
      decoration: InputDecoration(
        labelText: 'Lista de precios',
        isDense: true,
        contentPadding: EdgeInsets.symmetric(
          horizontal: compact ? 8 : 10,
          vertical: compact ? 4 : 6,
        ),
        border: const OutlineInputBorder(),
      ),
      child: Row(
        children: [
          Icon(
            Icons.sell_outlined,
            size: compact ? 15 : 17,
            color: theme.colorScheme.primary,
          ),
          const SizedBox(width: 6),
          Expanded(
            child: DropdownButtonHideUnderline(
              child: DropdownButton<String?>(
                value: selectedId,
                isDense: true,
                isExpanded: true,
                items: options,
                onChanged: busy ? null : onChanged,
              ),
            ),
          ),
          if (busy) ...[
            const SizedBox(width: 6),
            const SizedBox.square(
              dimension: 14,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
          ],
        ],
      ),
    );
  }
}

/// Botón flotante del asistente de IA.
///
/// Ocupa la posición donde antes estaba la calculadora (esquina inferior del
/// catálogo). Entra con una animación suave de escala y desvanecido, y se eleva
/// ligeramente al pasar el cursor para indicar que es pulsable.
class _AnimatedAiFab extends StatefulWidget {
  const _AnimatedAiFab({required this.onTap});

  final VoidCallback onTap;

  @override
  State<_AnimatedAiFab> createState() => _AnimatedAiFabState();
}

class _AnimatedAiFabState extends State<_AnimatedAiFab>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 340),
  );
  late final Animation<double> _scale = CurvedAnimation(
    parent: _controller,
    curve: Curves.easeOutBack,
  );
  bool _hovered = false;

  @override
  void initState() {
    super.initState();
    _controller.forward();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return FadeTransition(
      opacity: _controller,
      child: ScaleTransition(
        scale: Tween<double>(begin: 0.86, end: 1).animate(_scale),
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          onEnter: (_) => setState(() => _hovered = true),
          onExit: (_) => setState(() => _hovered = false),
          child: AnimatedSlide(
            duration: const Duration(milliseconds: 160),
            curve: Curves.easeOut,
            offset: _hovered ? const Offset(0, -0.05) : Offset.zero,
            child: AiAssistantDockButton(
              compact: true,
              onPressed: widget.onTap,
            ),
          ),
        ),
      ),
    );
  }
}

class DesktopSalesDetailPanel extends StatelessWidget {
  const DesktopSalesDetailPanel({
    super.key,
    required this.items,
    required this.selectedCartIndex,
    required this.selectedClientName,
    required this.selectedClientPhone,
    required this.includeItbis,
    required this.subtotalBeforeDiscount,
    required this.discountAmount,
    required this.generalDiscountAmount,
    required this.subtotal,
    required this.itbisAmount,
    required this.total,
    required this.isAdmin,
    required this.utilityAmount,
    required this.money,
    required this.priceListSelector,
    this.ecfSelector,
    required this.searchClients,
    required this.onCreateClient,
    required this.onSelectClient,
    required this.onClearClient,
    required this.onOpenHistory,
    required this.onQuote,
    required this.onPdf,
    required this.onOpenFiscalData,
    required this.fiscalLabel,
    required this.hasNote,
    required this.onOpenNote,
    required this.onClear,
    required this.onOpenCalculator,
    required this.onFinalize,
    required this.onApplyGeneralDiscount,
    required this.onMinusQty,
    required this.onPlusQty,
    required this.onChangePrice,
    required this.onEditLine,
    required this.onEditExternalItem,
    required this.isOutOfStock,
    required this.isItemExempt,
    required this.onRemoveItem,
    required this.onSelectItem,
  });

  final List<CotizacionItem> items;
  final int? selectedCartIndex;
  final String selectedClientName;
  final String? selectedClientPhone;
  final bool includeItbis;
  final double subtotalBeforeDiscount;
  final double discountAmount;
  final double generalDiscountAmount;
  final double subtotal;
  final double itbisAmount;
  final double total;
  final bool isAdmin;
  final double utilityAmount;
  final String Function(double) money;
  final Widget priceListSelector;

  /// Selector del comprobante electrónico. Se dibuja encima del botón Cobrar
  /// para que el vendedor lo vea sin abrir el diálogo de pago.
  final Widget? ecfSelector;
  final Future<List<ClienteModel>> Function(String) searchClients;
  final VoidCallback onCreateClient;
  final ValueChanged<ClienteModel> onSelectClient;
  final VoidCallback onClearClient;
  final VoidCallback onOpenHistory;
  final VoidCallback onQuote;
  final VoidCallback onPdf;
  final VoidCallback? onOpenFiscalData;
  final String fiscalLabel;
  final bool hasNote;
  final VoidCallback onOpenNote;
  final VoidCallback? onClear;

  /// Abre la calculadora desde la columna de detalle (antes era un FAB flotante).
  final VoidCallback onOpenCalculator;
  final VoidCallback onFinalize;
  final VoidCallback onApplyGeneralDiscount;
  final ValueChanged<int> onMinusQty;
  final ValueChanged<int> onPlusQty;
  final void Function(int index, double value) onChangePrice;
  final ValueChanged<int> onEditLine;
  final ValueChanged<int> onEditExternalItem;
  final bool Function(CotizacionItem item) isOutOfStock;
  final bool Function(CotizacionItem item) isItemExempt;
  final ValueChanged<int> onRemoveItem;
  final ValueChanged<int> onSelectItem;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final hasItems = items.isNotEmpty;
    final hasClient =
        selectedClientName.trim().isNotEmpty &&
        selectedClientName.trim() != 'Sin cliente';
    final clientPhone = (selectedClientPhone ?? '').trim();
    final itemCountText = items.length == 1
        ? '1 producto agregado'
        : '${items.length} productos agregados';
    final shouldShowTotalsBreakdown =
        !hasItems ||
        discountAmount > 0 ||
        generalDiscountAmount > 0 ||
        includeItbis ||
        isAdmin;

    return DecoratedBox(
      decoration: BoxDecoration(
        color: Colors.white,
        border: const Border(top: BorderSide(color: _billingBorderColor)),
      ),
      child: Padding(
        padding: EdgeInsets.zero,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SalesDetailHeader(
              clientSelector: SalesClientSelector(
                framed: false,
                hasClient: hasClient,
                name: selectedClientName,
                phone: clientPhone,
                search: searchClients,
                onCreate: onCreateClient,
                onSelected: onSelectClient,
                onClear: onClearClient,
              ),
              fiscalLabel: fiscalLabel,
              hasNote: hasNote,
              onQuote: onQuote,
              onOpenFiscalData: onOpenFiscalData,
              onOpenNote: onOpenNote,
              onPdf: onPdf,
              priceListSelector: priceListSelector is SizedBox
                  ? null
                  : priceListSelector,
              fiscalSelector: ecfSelector,
            ),
            // El comprobante vive arriba, junto al cliente: es un dato de la
            // venta, no del importe. Se muestra siempre que la empresa facture
            // electrónicamente para que se vea desde el primer momento.
            Expanded(
              child: items.isEmpty
                  ? Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.shopping_bag_outlined,
                            size: 36,
                            color: theme.colorScheme.outline,
                          ),
                          const SizedBox(height: 12),
                          Text(
                            'Aquí verás los productos que elijas\npara tu próxima venta',
                            textAlign: TextAlign.center,
                            style: theme.textTheme.bodyMedium?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ],
                      ),
                    )
                  : ListView.separated(
                      padding: EdgeInsets.zero,
                      itemCount: items.length,
                      separatorBuilder: (context, index) =>
                          const SizedBox.shrink(),
                      itemBuilder: (context, index) {
                        final item = items[index];
                        return _DesktopTicketItem(
                          item: item,
                          selected: selectedCartIndex == index,
                          money: money,
                          outOfStock: isOutOfStock(item),
                          exempt: isItemExempt(item),
                          onEditLine: () => onEditLine(index),
                          onMinus: () => onMinusQty(index),
                          onPlus: () => onPlusQty(index),
                          onChangePrice: (value) => onChangePrice(index, value),
                          onEdit: item.isExternal
                              ? () => onEditExternalItem(index)
                              : null,
                          onRemove: () => onRemoveItem(index),
                          onSelect: () => onSelectItem(index),
                        );
                      },
                    ),
            ),
            ...[
              if (shouldShowTotalsBreakdown) ...[
                const SizedBox(height: 3),
                Container(
                  width: double.infinity,
                  margin: EdgeInsets.zero,
                  padding: const EdgeInsets.fromLTRB(6, 3, 6, 3),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    border: Border(
                      top: BorderSide(color: _billingBorderColor),
                      bottom: BorderSide(color: _billingBorderColor),
                    ),
                  ),
                  child: Column(
                    children: [
                      _CompactTotalLine(
                        label: 'Subtotal',
                        value: money(subtotalBeforeDiscount),
                      ),
                      if (discountAmount > 0)
                        _CompactTotalLine(
                          label: 'Descuento',
                          value: '-${money(discountAmount)}',
                          valueColor: Colors.red.shade700,
                        ),
                      if (generalDiscountAmount > 0)
                        _CompactTotalLine(
                          label: 'Desc. general',
                          value: '-${money(generalDiscountAmount)}',
                          valueColor: Colors.red.shade700,
                        ),
                      if (includeItbis)
                        _CompactTotalLine(
                          label: 'ITBIS',
                          value: money(itbisAmount),
                        ),
                      if (isAdmin)
                        _CompactTotalLine(
                          label: 'Utilidad',
                          value: money(utilityAmount),
                          valueColor: const Color(0xFF1957E6),
                        ),
                    ],
                  ),
                ),
              ],
              const SizedBox(height: 4),
              Row(
                children: [
                  Expanded(
                    child: GestureDetector(
                      onDoubleTap: hasItems ? onApplyGeneralDiscount : null,
                      child: FilledButton(
                        key: ActivationTourTargets.keyFor('pos.collect'),
                        onPressed: hasItems ? onFinalize : null,
                        style: FilledButton.styleFrom(
                          backgroundColor: const Color(0xFF1957E6),
                          foregroundColor: Colors.white,
                          minimumSize: const Size.fromHeight(64),
                          visualDensity: VisualDensity.standard,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(3),
                          ),
                        ),
                        child: Row(
                          children: [
                            const Text(
                              'Cobrar',
                              style: TextStyle(
                                fontSize: 18,
                                fontWeight: FontWeight.w900,
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Align(
                                alignment: Alignment.centerRight,
                                child: FittedBox(
                                  fit: BoxFit.scaleDown,
                                  child: Text(
                                    money(total),
                                    style: const TextStyle(
                                      fontSize: 26,
                                      fontWeight: FontWeight.w900,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  SalesDetailShortcut(
                    tooltip: 'Calculadora',
                    asset: SalesDetailShortcut.calculatorAsset,
                    onPressed: onOpenCalculator,
                  ),
                  const SizedBox(width: 6),
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: SalesDetailShortcut(
                      width: 70,
                      tooltip: 'Ventas',
                      label: 'Ventas',
                      asset: SalesDetailShortcut.salesAsset,
                      iconSize: 28,
                      onPressed: onOpenHistory,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 3),
              if (hasItems)
                Container(
                  width: double.infinity,
                  margin: EdgeInsets.zero,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 4,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    border: Border(
                      top: BorderSide(color: _billingBorderColor),
                      bottom: BorderSide(color: _billingBorderColor),
                    ),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 3,
                            ),
                            decoration: BoxDecoration(
                              color: const Color(0xFFEAF1FF),
                              borderRadius: BorderRadius.circular(3),
                            ),
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              child: Text(
                                itemCountText,
                                style: const TextStyle(
                                  color: Color(0xFF1957E6),
                                  fontWeight: FontWeight.w900,
                                  fontSize: 11,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                      TextButton.icon(
                        onPressed: onClear,
                        icon: const Icon(Icons.close, size: 16),
                        label: const Text('Cancelar venta'),
                        style: TextButton.styleFrom(
                          foregroundColor: const Color(0xFF1957E6),
                          textStyle: const TextStyle(
                            fontWeight: FontWeight.w900,
                            fontSize: 12,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }
}

class _FiscalPanelResult {
  const _FiscalPanelResult({required this.voucherType});

  final String voucherType;
}

class _DesktopFiscalInvoicePanel extends ConsumerStatefulWidget {
  const _DesktopFiscalInvoicePanel({
    required this.initialVoucherType,
    required this.onSave,
  });

  final String initialVoucherType;
  final ValueChanged<_FiscalPanelResult> onSave;

  @override
  ConsumerState<_DesktopFiscalInvoicePanel> createState() =>
      _DesktopFiscalInvoicePanelState();
}

class _DesktopFiscalInvoicePanelState
    extends ConsumerState<_DesktopFiscalInvoicePanel> {
  late String _voucherType;

  @override
  void initState() {
    super.initState();
    _voucherType = widget.initialVoucherType.trim().toUpperCase();
  }

  bool _closing = false;

  void _finish() {
    if (_closing) return;
    _closing = true;
    widget.onSave(_FiscalPanelResult(voucherType: _voucherType));
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    return Focus(
      autofocus: true,
      onKeyEvent: (node, event) {
        if (event is KeyDownEvent &&
            (event.logicalKey == LogicalKeyboardKey.enter ||
                event.logicalKey == LogicalKeyboardKey.numpadEnter)) {
          _finish();
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: Container(
        height: double.infinity,
        decoration: const BoxDecoration(
          color: Color(0xFFF8FBFF),
          border: Border(right: BorderSide(color: _billingBorderColor)),
          boxShadow: [
            BoxShadow(
              color: Color(0x260B2A3A),
              blurRadius: 28,
              offset: Offset(10, 0),
            ),
          ],
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: ListView(
                  padding: EdgeInsets.zero,
                  children: [
                    const _InfoBlock(
                      icon: Icons.receipt_long_outlined,
                      message:
                          'Esta cotización no emite comprobante fiscal: el e-CF (E31/E32) se elige al facturar la venta.',
                      color: Color(0xFFF8FBFF),
                      borderColor: _billingBorderColor,
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              SizedBox(
                height: 46,
                child: FilledButton.icon(
                  onPressed: _finish,
                  icon: const Icon(Icons.check_rounded),
                  label: const Text('Guardar'),
                  style: FilledButton.styleFrom(
                    backgroundColor: const Color(0xFF1957E6),
                    foregroundColor: Colors.white,
                    shape: const RoundedRectangleBorder(
                      borderRadius: BorderRadius.all(Radius.circular(8)),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _InfoBlock extends StatelessWidget {
  const _InfoBlock({
    required this.message,
    required this.color,
    required this.borderColor,
    this.icon = Icons.info_outline_rounded,
  });

  final String message;
  final Color color;
  final Color borderColor;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    const textColor = Color(0xFF5B6B7A);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: color,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: borderColor, width: 1),
      ),
      child: Row(
        children: [
          Icon(icon, size: 14, color: textColor),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              message,
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w700,
                color: textColor,
                height: 1.25,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _DesktopPanelSwitchAction extends StatefulWidget {
  const _DesktopPanelSwitchAction({
    required this.icon,
    required this.label,
    required this.value,
    required this.onTap,
    required this.helpTitle,
    required this.helpMessage,
  });

  final IconData icon;
  final String label;
  final bool value;
  final VoidCallback onTap;
  final String helpTitle;
  final String helpMessage;

  @override
  State<_DesktopPanelSwitchAction> createState() =>
      _DesktopPanelSwitchActionState();
}

class _DesktopPanelSwitchActionState extends State<_DesktopPanelSwitchAction> {
  bool _hovered = false;
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final active = widget.value;
    final interactive = _hovered || _pressed;
    final foreground = active
        ? const Color(0xFF1957E6)
        : const Color(0xFF52697A);

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        MouseRegion(
          cursor: SystemMouseCursors.click,
          onEnter: (_) => setState(() => _hovered = true),
          onExit: (_) => setState(() {
            _hovered = false;
            _pressed = false;
          }),
          child: Listener(
            onPointerDown: (_) => setState(() => _pressed = true),
            onPointerCancel: (_) => setState(() => _pressed = false),
            onPointerUp: (_) => setState(() => _pressed = false),
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: widget.onTap,
              child: AnimatedScale(
                scale: _pressed ? 0.97 : (_hovered ? 1.015 : 1),
                duration: const Duration(milliseconds: 120),
                curve: Curves.easeOutCubic,
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 170),
                  curve: Curves.easeOutCubic,
                  height: 30,
                  padding: const EdgeInsets.fromLTRB(7, 4, 6, 4),
                  decoration: BoxDecoration(
                    color: active
                        ? const Color(0xFFEAF1FF)
                        : (interactive
                              ? const Color(0xFFF7FAFC)
                              : Colors.white),
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(
                      color: active
                          ? const Color(0xFFB8CCFF)
                          : const Color(0xFFE1EAF0),
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: const Color(
                          0xFF1957E6,
                        ).withValues(alpha: active ? 0.10 : 0.035),
                        blurRadius: interactive ? 10 : 6,
                        offset: const Offset(0, 2),
                      ),
                    ],
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(widget.icon, size: 13.5, color: foreground),
                      const SizedBox(width: 5),
                      Text(
                        widget.label,
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w900,
                          color: foreground,
                          letterSpacing: 0,
                        ),
                      ),
                      const SizedBox(width: 7),
                      _DesktopMiniTechToggle(value: active),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
        const SizedBox(width: 3),
        _DesktopSwitchHelpButton(
          title: widget.helpTitle,
          message: widget.helpMessage,
        ),
      ],
    );
  }
}

class _DesktopSwitchHelpButton extends StatelessWidget {
  const _DesktopSwitchHelpButton({required this.title, required this.message});

  final String title;
  final String message;

  Future<void> _showHelp(BuildContext context) {
    return showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: Text(message),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Entendido'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: 'Ayuda',
      child: SizedBox(
        width: 22,
        height: 30,
        child: IconButton(
          onPressed: () => _showHelp(context),
          padding: EdgeInsets.zero,
          iconSize: 15,
          color: const Color(0xFF647985),
          icon: const Icon(Icons.help_outline_rounded),
        ),
      ),
    );
  }
}

class _DesktopMiniTechToggle extends StatelessWidget {
  const _DesktopMiniTechToggle({required this.value});

  final bool value;

  @override
  Widget build(BuildContext context) {
    return AnimatedContainer(
      duration: const Duration(milliseconds: 190),
      curve: Curves.easeOutCubic,
      width: 34,
      height: 18,
      padding: const EdgeInsets.all(2),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(999),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: value
              ? const [Color(0xFF2F6BFF), Color(0xFF0E7490)]
              : const [Color(0xFFE7EEF3), Color(0xFFD6E0E7)],
        ),
        border: Border.all(
          color: value ? const Color(0xFF8FB2FF) : const Color(0xFFB7C5CE),
        ),
        boxShadow: [
          BoxShadow(
            color: (value ? const Color(0xFF1957E6) : const Color(0xFF0F2633))
                .withValues(alpha: value ? 0.18 : 0.08),
            blurRadius: value ? 8 : 5,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: AnimatedAlign(
        duration: const Duration(milliseconds: 190),
        curve: Curves.easeOutCubic,
        alignment: value ? Alignment.centerRight : Alignment.centerLeft,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 190),
          curve: Curves.easeOutCubic,
          width: 14,
          height: 14,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: Colors.white,
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: value ? 0.18 : 0.12),
                blurRadius: 4,
                offset: const Offset(0, 1),
              ),
            ],
          ),
          child: AnimatedOpacity(
            duration: const Duration(milliseconds: 160),
            opacity: value ? 1 : 0,
            child: const Icon(
              Icons.check_rounded,
              size: 10,
              color: Color(0xFF1957E6),
            ),
          ),
        ),
      ),
    );
  }
}

class _DesktopCategoryRail extends StatefulWidget {
  const _DesktopCategoryRail({
    required this.categories,
    required this.allProducts,
    required this.managedCategories,
    required this.selectedCategories,
    required this.onToggleCategory,
    required this.onClearCategories,
    required this.onExpansionChanged,
  });

  static const double collapsedWidth = 56.0;
  static const double expandedWidth = 216.0;
  static const int defaultVisibleCount = 16;

  final List<String> categories;
  final List<ProductModel> allProducts;
  final List<InventoryCategoryModel> managedCategories;
  final Set<String> selectedCategories;
  final ValueChanged<String> onToggleCategory;
  final VoidCallback onClearCategories;
  final ValueChanged<bool> onExpansionChanged;

  @override
  State<_DesktopCategoryRail> createState() => _DesktopCategoryRailState();
}

class _DesktopCategoryRailState extends State<_DesktopCategoryRail> {
  bool _expanded = false;
  bool _labelsVisible = false;
  bool _showAllCategories = false;
  Timer? _labelRevealTimer;
  Timer? _collapseTimer;

  void _setExpanded(bool value) {
    _collapseTimer?.cancel();
    _labelRevealTimer?.cancel();
    if (_expanded == value) {
      if (value && !_labelsVisible) {
        _labelRevealTimer = Timer(const Duration(milliseconds: 65), () {
          if (!mounted || !_expanded) return;
          setState(() => _labelsVisible = true);
        });
      }
      return;
    }

    if (!value) {
      setState(() {
        _expanded = false;
        _labelsVisible = false;
      });
      widget.onExpansionChanged(false);
      return;
    }

    setState(() => _expanded = true);
    widget.onExpansionChanged(true);
    _labelRevealTimer = Timer(const Duration(milliseconds: 95), () {
      if (!mounted || !_expanded) return;
      setState(() => _labelsVisible = true);
    });
  }

  void _scheduleCollapse() {
    _collapseTimer?.cancel();
    _labelRevealTimer?.cancel();
    if (_labelsVisible) {
      setState(() => _labelsVisible = false);
    }
    _collapseTimer = Timer(const Duration(milliseconds: 120), () {
      if (!mounted) return;
      setState(() => _expanded = false);
      widget.onExpansionChanged(false);
    });
  }

  ProductModel? _thumbnailProduct(String category) {
    for (final product in widget.allProducts) {
      if (product.categoriaLabel == category) return product;
    }
    return null;
  }

  InventoryCategoryModel? _managedCategory(String category) {
    final target = category.trim().toLowerCase();
    for (final item in widget.managedCategories) {
      if (item.name.trim().toLowerCase() == target) return item;
    }
    return null;
  }

  @override
  void dispose() {
    _labelRevealTimer?.cancel();
    _collapseTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final hasFilter = widget.selectedCategories.isNotEmpty;
    final width = _expanded
        ? _DesktopCategoryRail.expandedWidth
        : _DesktopCategoryRail.collapsedWidth;

    return MouseRegion(
      onEnter: (_) => _setExpanded(true),
      onExit: (_) => _scheduleCollapse(),
      child: Container(
        width: width,
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.zero,
          border: Border.all(color: _billingBorderColor),
          boxShadow: [
            BoxShadow(
              color: const Color(
                0xFF0F2440,
              ).withValues(alpha: _expanded ? 0.10 : 0.04),
              blurRadius: _expanded ? 18 : 10,
              spreadRadius: _expanded ? -12 : -7,
              offset: Offset(_expanded ? 7 : 2, 0),
            ),
          ],
        ),
        clipBehavior: Clip.antiAlias,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final headerHeight = hasFilter ? 44.0 : 0.0;
            const itemExtent = 48.0;
            if (widget.categories.isEmpty) {
              return Column(
                children: [
                  if (hasFilter)
                    SizedBox(
                      height: headerHeight,
                      child: _DesktopCategoryRailHeader(
                        expanded: _expanded,
                        labelsVisible: _labelsVisible,
                        onClear: widget.onClearCategories,
                      ),
                    ),
                ],
              );
            }
            final hasMoreCategories =
                widget.categories.length >
                _DesktopCategoryRail.defaultVisibleCount;
            final visibleCategories = _showAllCategories || !hasMoreCategories
                ? widget.categories.toList(growable: false)
                : widget.categories
                      .take(_DesktopCategoryRail.defaultVisibleCount)
                      .toList(growable: false);
            final hiddenCategoryCount =
                widget.categories.length -
                _DesktopCategoryRail.defaultVisibleCount;
            final maxVisible =
                ((constraints.maxHeight - headerHeight - 12) / itemExtent)
                    .floor()
                    .clamp(1, visibleCategories.length);
            final canScroll = visibleCategories.length > maxVisible;

            return Column(
              children: [
                if (hasFilter)
                  SizedBox(
                    height: headerHeight,
                    child: _DesktopCategoryRailHeader(
                      expanded: _expanded,
                      labelsVisible: _labelsVisible,
                      onClear: widget.onClearCategories,
                    ),
                  ),
                Expanded(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: _expanded
                          ? Colors.transparent
                          : const Color(0x00FFFFFF),
                    ),
                    child: ListView.separated(
                      padding: const EdgeInsets.fromLTRB(3, 5, 5, 8),
                      physics: canScroll
                          ? const AlwaysScrollableScrollPhysics()
                          : const NeverScrollableScrollPhysics(),
                      itemCount: visibleCategories.length,
                      separatorBuilder: (_, __) => const SizedBox(height: 5),
                      itemBuilder: (context, index) {
                        final category = visibleCategories[index];
                        return _DesktopCategoryRailItem(
                          label: category,
                          product: _thumbnailProduct(category),
                          managedCategory: _managedCategory(category),
                          selected: widget.selectedCategories.contains(
                            category,
                          ),
                          expanded: _expanded,
                          labelsVisible: _labelsVisible,
                          onTap: () => widget.onToggleCategory(category),
                        );
                      },
                    ),
                  ),
                ),
                if (hasMoreCategories)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(3, 0, 5, 5),
                    child: _DesktopCategoryRailMoreButton(
                      expanded: _expanded,
                      labelsVisible: _labelsVisible,
                      showAll: _showAllCategories,
                      hiddenCount: hiddenCategoryCount,
                      onTap: () => setState(
                        () => _showAllCategories = !_showAllCategories,
                      ),
                    ),
                  ),
                const SizedBox(height: 4),
              ],
            );
          },
        ),
      ),
    );
  }
}

class _DesktopCategoryRailMoreButton extends StatelessWidget {
  const _DesktopCategoryRailMoreButton({
    required this.expanded,
    required this.labelsVisible,
    required this.showAll,
    required this.hiddenCount,
    required this.onTap,
  });

  final bool expanded;
  final bool labelsVisible;
  final bool showAll;
  final int hiddenCount;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final label = showAll ? 'Ver menos' : 'Ver $hiddenCount mas';
    return SizedBox(
      height: 42,
      child: Material(
        color: const Color(0xFFF8FBFF),
        borderRadius: BorderRadius.circular(12),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 160),
            curve: Curves.easeOutCubic,
            padding: EdgeInsets.symmetric(horizontal: expanded ? 10 : 5),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: const Color(0xFFCFE0FF)),
            ),
            child: Row(
              mainAxisAlignment: expanded
                  ? MainAxisAlignment.start
                  : MainAxisAlignment.center,
              children: [
                Icon(
                  showAll
                      ? Icons.expand_less_rounded
                      : Icons.expand_more_rounded,
                  color: const Color(0xFF1957E6),
                  size: 22,
                ),
                if (expanded) ...[
                  const SizedBox(width: 9),
                  Expanded(
                    child: AnimatedOpacity(
                      opacity: labelsVisible ? 1 : 0,
                      duration: const Duration(milliseconds: 120),
                      child: Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.labelMedium
                            ?.copyWith(
                              color: const Color(0xFF123A75),
                              fontSize: 11.5,
                              fontWeight: FontWeight.w900,
                            ),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _DesktopCategoryRailHeader extends StatelessWidget {
  const _DesktopCategoryRailHeader({
    required this.expanded,
    required this.labelsVisible,
    required this.onClear,
  });

  final bool expanded;
  final bool labelsVisible;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    final clearIcon = Container(
      width: 38,
      height: 38,
      decoration: BoxDecoration(
        color: const Color(0xFFEAF1FF),
        borderRadius: BorderRadius.circular(8),
        boxShadow: [
          BoxShadow(
            color: const Color(0xFF1957E6).withValues(alpha: 0.10),
            blurRadius: 10,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      child: const Center(
        child: _BillingPngIcon(asset: _billingDeleteIconAsset, size: 23),
      ),
    );

    final content = expanded
        ? Row(
            children: [
              const SizedBox(
                width: _DesktopCategoryRail.collapsedWidth,
                child: Center(),
              ),
              Expanded(
                child: AnimatedOpacity(
                  duration: const Duration(milliseconds: 90),
                  opacity: labelsVisible ? 1 : 0,
                  child: const Text(
                    'Limpiar filtro',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: Color(0xFF1957E6),
                      fontSize: 12.5,
                      fontWeight: FontWeight.w900,
                    ),
                  ),
                ),
              ),
            ],
          )
        : const SizedBox.expand();

    final child = expanded
        ? Stack(
            children: [
              Positioned.fill(child: content),
              Align(
                alignment: Alignment.centerLeft,
                child: SizedBox(
                  width: _DesktopCategoryRail.collapsedWidth,
                  child: Center(child: clearIcon),
                ),
              ),
            ],
          )
        : Center(child: clearIcon);

    final button = Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(7),
        hoverColor: Colors.transparent,
        splashColor: Colors.transparent,
        highlightColor: Colors.transparent,
        overlayColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.hovered)) {
            return const Color(0xFFEAF1FF).withValues(alpha: 0.62);
          }
          if (states.contains(WidgetState.pressed)) {
            return const Color(0xFFDCE8FF).withValues(alpha: 0.62);
          }
          return Colors.transparent;
        }),
        onTap: onClear,
        child: SizedBox.expand(child: child),
      ),
    );

    return button;
  }
}

class _DesktopCategoryRailItem extends StatelessWidget {
  const _DesktopCategoryRailItem({
    required this.label,
    required this.product,
    required this.managedCategory,
    required this.selected,
    required this.expanded,
    required this.labelsVisible,
    required this.onTap,
  });

  final String label;
  final ProductModel? product;
  final InventoryCategoryModel? managedCategory;
  final bool selected;
  final bool expanded;
  final bool labelsVisible;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final imageUrl = product?.displayFotoUrl?.trim() ?? '';
    final categoryImageBytes = _decodeManagedCategoryImage(
      managedCategory?.imageBase64,
    );
    final normalizedLabel = label.trim().toUpperCase();
    final image = _DesktopCategoryRailImage(
      imageUrl: imageUrl,
      product: product,
      categoryImageBytes: categoryImageBytes,
      selected: selected,
    );

    if (!expanded) {
      return Tooltip(
        message: normalizedLabel,
        waitDuration: const Duration(milliseconds: 260),
        child: Material(
          color: Colors.transparent,
          borderRadius: BorderRadius.circular(999),
          child: InkWell(
            borderRadius: BorderRadius.circular(999),
            hoverColor: const Color(0xFFEAF1FF).withValues(alpha: 0.55),
            splashColor: Colors.transparent,
            highlightColor: Colors.transparent,
            onTap: onTap,
            child: SizedBox(
              height: 42,
              width: double.infinity,
              child: Center(child: image),
            ),
          ),
        ),
      );
    }

    final item = Material(
      color: Colors.transparent,
      borderRadius: BorderRadius.circular(7),
      child: InkWell(
        borderRadius: BorderRadius.circular(7),
        hoverColor: Colors.transparent,
        splashColor: Colors.transparent,
        highlightColor: Colors.transparent,
        overlayColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.hovered)) {
            return const Color(0xFFEAF1FF).withValues(alpha: 0.62);
          }
          if (states.contains(WidgetState.pressed)) {
            return const Color(0xFFDCE8FF).withValues(alpha: 0.62);
          }
          return Colors.transparent;
        }),
        onTap: onTap,
        child: Container(
          height: 42,
          width: double.infinity,
          margin: const EdgeInsets.symmetric(horizontal: 1),
          padding: const EdgeInsets.symmetric(horizontal: 1, vertical: 2),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(7),
            color: selected ? const Color(0xFFF4F8FF) : Colors.transparent,
            border: Border.all(
              color: selected ? const Color(0xFFD7E3FF) : Colors.transparent,
              width: 1,
            ),
            boxShadow: [
              if (selected)
                BoxShadow(
                  color: const Color(0xFF1957E6).withValues(alpha: 0.055),
                  blurRadius: 9,
                  spreadRadius: -5,
                  offset: const Offset(0, 3),
                ),
            ],
          ),
          child: Stack(
            children: [
              if (selected && expanded)
                Align(
                  alignment: Alignment.centerLeft,
                  child: Container(
                    width: 3,
                    height: 24,
                    decoration: BoxDecoration(
                      color: const Color(0xFF1957E6),
                      borderRadius: BorderRadius.circular(999),
                    ),
                  ),
                ),
              Row(
                children: [
                  image,
                  const SizedBox(width: 8),
                  Expanded(
                    child: AnimatedOpacity(
                      duration: const Duration(milliseconds: 90),
                      opacity: labelsVisible ? 1 : 0,
                      child: Text(
                        normalizedLabel,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: selected
                              ? const Color(0xFF143C94)
                              : const Color(0xFF243142),
                          fontSize: 11,
                          height: 1,
                          fontWeight: selected
                              ? FontWeight.w900
                              : FontWeight.w800,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );

    return item;
  }
}

class _DesktopCategoryRailImage extends StatelessWidget {
  const _DesktopCategoryRailImage({
    required this.imageUrl,
    required this.product,
    required this.categoryImageBytes,
    required this.selected,
  });

  final String imageUrl;
  final ProductModel? product;
  final Uint8List? categoryImageBytes;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 34,
      height: 34,
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(
          color: selected ? const Color(0xFF1957E6) : const Color(0x00FFFFFF),
          width: 1.6,
        ),
        boxShadow: [
          BoxShadow(
            color:
                (selected ? const Color(0xFF1957E6) : const Color(0xFF0F2440))
                    .withValues(alpha: selected ? 0.18 : 0.09),
            blurRadius: selected ? 13 : 9,
            spreadRadius: selected ? -2 : 0,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      clipBehavior: Clip.antiAlias,
      child: categoryImageBytes != null
          ? Image.memory(
              categoryImageBytes!,
              fit: BoxFit.cover,
              filterQuality: FilterQuality.high,
            )
          : imageUrl.isEmpty || product == null
          ? const Icon(
              Icons.inventory_2_outlined,
              color: Color(0xFF8DA2B4),
              size: 20,
            )
          : ProductNetworkImage(
              imageUrl: imageUrl,
              productId: product!.id,
              productName: product!.nombre,
              originalUrl: product!.originalFotoUrl,
              fit: BoxFit.cover,
              loading: const Icon(
                Icons.inventory_2_outlined,
                color: Color(0xFF8DA2B4),
                size: 20,
              ),
              fallback: const Icon(
                Icons.inventory_2_outlined,
                color: Color(0xFF8DA2B4),
                size: 20,
              ),
            ),
    );
  }
}

class _DesktopCategoryStrip extends StatelessWidget {
  const _DesktopCategoryStrip({
    required this.categories,
    required this.allProducts,
    required this.managedCategories,
    required this.selectedCategories,
    required this.onToggleCategory,
    required this.onClearCategories,
  });

  final List<String> categories;
  final List<ProductModel> allProducts;
  final List<InventoryCategoryModel> managedCategories;
  final Set<String> selectedCategories;
  final ValueChanged<String> onToggleCategory;
  final VoidCallback onClearCategories;

  ProductModel? _thumbnailProduct(String category) {
    for (final product in allProducts) {
      if (product.categoriaLabel == category) return product;
    }
    return null;
  }

  InventoryCategoryModel? _managedCategory(String category) {
    final target = category.trim().toLowerCase();
    for (final item in managedCategories) {
      if (item.name.trim().toLowerCase() == target) return item;
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final hasFilter = selectedCategories.isNotEmpty;

    return SizedBox(
      height: 40,
      child: LayoutBuilder(
        builder: (context, constraints) {
          const gap = 6.0;
          const clearWidth = 78.0;
          const moreWidth = 42.0;
          final visible = <String>[];
          final hidden = <String>[];
          final available = constraints.maxWidth;
          var used = hasFilter ? clearWidth + gap : 0.0;

          for (final category in categories) {
            final nextWidth = _DesktopCategoryStripItem.widthFor(category);
            final nextUsed = used + (visible.isEmpty ? 0 : gap) + nextWidth;
            if (nextUsed <= available) {
              visible.add(category);
              used = nextUsed;
            } else {
              hidden.add(category);
            }
          }

          if (hidden.isNotEmpty) {
            while (visible.isNotEmpty && used + gap + moreWidth > available) {
              final removed = visible.removeLast();
              hidden.insert(0, removed);
              used -= _DesktopCategoryStripItem.widthFor(removed);
              if (visible.isNotEmpty) used -= gap;
            }
          }

          return Row(
            children: [
              if (hasFilter) ...[
                _DesktopCategoryClearButton(onTap: onClearCategories),
                const SizedBox(width: gap),
              ],
              for (final category in visible) ...[
                if (category != visible.first) const SizedBox(width: gap),
                _DesktopCategoryStripItem(
                  label: category,
                  product: _thumbnailProduct(category),
                  managedCategory: _managedCategory(category),
                  selected: selectedCategories.contains(category),
                  onTap: () => onToggleCategory(category),
                ),
              ],
              if (hidden.isNotEmpty) ...[
                if (visible.isNotEmpty) const SizedBox(width: gap),
                _DesktopCategoryOverflowButton(
                  categories: hidden,
                  selectedCategories: selectedCategories,
                  onToggleCategory: onToggleCategory,
                ),
              ],
              const Spacer(),
            ],
          );
        },
      ),
    );
  }
}

class _DesktopCategoryClearButton extends StatelessWidget {
  const _DesktopCategoryClearButton({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SizedBox(
      width: 78,
      height: 38,
      child: Material(
        color: const Color(0xFF1957E6),
        borderRadius: BorderRadius.circular(8),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Center(
            child: Text(
              'Limpiar',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.labelMedium?.copyWith(
                color: Colors.white,
                fontWeight: FontWeight.w800,
                fontSize: 11.2,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _DesktopCategoryOverflowButton extends StatelessWidget {
  const _DesktopCategoryOverflowButton({
    required this.categories,
    required this.selectedCategories,
    required this.onToggleCategory,
  });

  final List<String> categories;
  final Set<String> selectedCategories;
  final ValueChanged<String> onToggleCategory;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 42,
      height: 38,
      child: PopupMenuButton<String>(
        tooltip: 'Más categorías',
        padding: EdgeInsets.zero,
        color: Colors.white,
        surfaceTintColor: Colors.white,
        position: PopupMenuPosition.under,
        onSelected: onToggleCategory,
        itemBuilder: (context) => [
          for (final category in categories)
            PopupMenuItem(
              value: category,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (selectedCategories.contains(category))
                    const AppIcon(
                      AppIcons.success,
                      size: 16,
                      color: Color(0xFF1957E6),
                    )
                  else
                    const SizedBox(width: 16),
                  const SizedBox(width: 10),
                  Flexible(
                    child: Text(
                      category,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
            ),
        ],
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: _billingBorderColor),
          ),
          child: const Center(
            child: AppIcon(AppIcons.more, size: 19, color: Color(0xFF50697A)),
          ),
        ),
      ),
    );
  }
}

class _DesktopCategoryStripItem extends StatelessWidget {
  const _DesktopCategoryStripItem({
    required this.label,
    required this.product,
    required this.managedCategory,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final ProductModel? product;
  final InventoryCategoryModel? managedCategory;
  final bool selected;
  final VoidCallback onTap;

  static double widthFor(String label) {
    final normalizedLabel = label.trim();
    return (normalizedLabel.length * 7.2 + 56).clamp(112.0, 420.0);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final imageUrl = product?.displayFotoUrl?.trim() ?? '';
    final categoryImageBytes = _decodeManagedCategoryImage(
      managedCategory?.imageBase64,
    );
    final normalizedLabel = label.trim().toUpperCase();
    final tileWidth = widthFor(label);

    return SizedBox(
      width: tileWidth,
      height: 38,
      child: Material(
        color: selected ? const Color(0xFFEAF1FF) : Colors.white,
        borderRadius: BorderRadius.circular(8),
        child: InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: onTap,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 7),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(8),
              border: Border.all(
                color: selected ? const Color(0xFF1957E6) : _billingBorderColor,
                width: selected ? 1.2 : 1,
              ),
            ),
            child: Row(
              children: [
                Container(
                  width: 32,
                  height: 30,
                  decoration: BoxDecoration(
                    color: const Color(0xFFF4F8FC),
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(
                      color: selected
                          ? const Color(0xFF9FC0FF)
                          : const Color(0xFFD2E2EC),
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: const Color(0xFF0B2A3A).withValues(alpha: 0.10),
                        blurRadius: 7,
                        offset: const Offset(0, 2),
                      ),
                    ],
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: categoryImageBytes != null
                      ? Transform.scale(
                          scale: 1.08,
                          child: Image.memory(
                            categoryImageBytes,
                            width: 32,
                            height: 30,
                            fit: BoxFit.cover,
                            filterQuality: FilterQuality.high,
                          ),
                        )
                      : imageUrl.isEmpty || product == null
                      ? const Icon(
                          Icons.inventory_2_outlined,
                          color: Color(0xFF8DA2B4),
                          size: 15,
                        )
                      : Transform.scale(
                          scale: 1.08,
                          child: ProductNetworkImage(
                            imageUrl: imageUrl,
                            productId: product!.id,
                            productName: product!.nombre,
                            originalUrl: product!.originalFotoUrl,
                            fit: BoxFit.cover,
                            loading: const SizedBox.shrink(),
                            fallback: const Icon(
                              Icons.inventory_2_outlined,
                              color: Color(0xFF8DA2B4),
                              size: 15,
                            ),
                          ),
                        ),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    normalizedLabel,
                    maxLines: 1,
                    softWrap: false,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: const Color(0xFF152238),
                      fontWeight: selected ? FontWeight.w900 : FontWeight.w800,
                      fontSize: 10.8,
                      height: 1,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

Uint8List? _decodeManagedCategoryImage(String? value) {
  final raw = value?.trim();
  if (raw == null || raw.isEmpty) return null;
  try {
    final payload = raw.contains(',') ? raw.split(',').last : raw;
    return base64Decode(payload);
  } catch (_) {
    return null;
  }
}

class _AddToCartFlightBadge extends StatelessWidget {
  const _AddToCartFlightBadge({required this.product});

  final ProductModel product;

  @override
  Widget build(BuildContext context) {
    final imageUrl = (product.displayFotoUrl ?? '').trim();

    return Container(
      width: 42,
      height: 42,
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFFD9E5FF)),
        boxShadow: [
          BoxShadow(
            color: const Color(0xFF1957E6).withValues(alpha: 0.18),
            blurRadius: 18,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      clipBehavior: Clip.antiAlias,
      child: Stack(
        children: [
          Positioned.fill(
            child: Padding(
              padding: const EdgeInsets.all(6),
              child: imageUrl.isEmpty
                  ? const Icon(
                      Icons.inventory_2_outlined,
                      color: Color(0xFF1957E6),
                      size: 22,
                    )
                  : ProductNetworkImage(
                      imageUrl: imageUrl,
                      productId: product.id,
                      productName: product.nombre,
                      originalUrl: product.originalFotoUrl,
                      fit: BoxFit.contain,
                      loading: const Icon(
                        Icons.inventory_2_outlined,
                        color: Color(0xFF1957E6),
                        size: 20,
                      ),
                      fallback: const Icon(
                        Icons.inventory_2_outlined,
                        color: Color(0xFF1957E6),
                        size: 20,
                      ),
                    ),
            ),
          ),
          Positioned(
            right: 2,
            bottom: 2,
            child: Container(
              width: 15,
              height: 15,
              decoration: BoxDecoration(
                color: const Color(0xFF1957E6),
                shape: BoxShape.circle,
                border: Border.all(color: Colors.white, width: 1.4),
              ),
              child: const Icon(
                Icons.add_rounded,
                color: Colors.white,
                size: 11,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ModernDesktopProductCard extends StatefulWidget {
  const _ModernDesktopProductCard({
    required this.product,
    required this.money,
    required this.onTap,
    required this.onTogglePinned,
    required this.pinned,
    required this.showStockState,
  });

  final ProductModel product;
  final String Function(double) money;
  final ValueChanged<Offset?> onTap;
  final VoidCallback onTogglePinned;
  final bool pinned;
  final bool showStockState;

  @override
  State<_ModernDesktopProductCard> createState() =>
      _ModernDesktopProductCardState();
}

class _ModernDesktopProductCardState extends State<_ModernDesktopProductCard> {
  bool _hovered = false;
  Offset? _lastTapGlobalPosition;

  @override
  Widget build(BuildContext context) {
    final product = widget.product;
    final imageUrl = (product.displayFotoUrl ?? '').trim();
    final stock = product.stock;
    final hasStock = widget.showStockState && stock != null && stock > 0;
    final stockColor = stock == null
        ? const Color(0xFF64748B)
        : hasStock
        ? const Color(0xFF0D5EA6)
        : const Color(0xFF143C94);
    final stockBackground = stock == null
        ? const Color(0xFFEFF4F8)
        : hasStock
        ? const Color(0xFFE4F8FF)
        : const Color(0xFFEAF1FF);

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: AnimatedScale(
        scale: _hovered ? 1.025 : 1,
        duration: const Duration(milliseconds: 140),
        curve: Curves.easeOutCubic,
        child: Material(
          color: const Color(0xFFF3F7FF),
          borderRadius: BorderRadius.circular(8),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTapDown: (details) =>
                _lastTapGlobalPosition = details.globalPosition,
            onTap: () => widget.onTap(_lastTapGlobalPosition),
            child: Stack(
              fit: StackFit.expand,
              children: [
                AnimatedContainer(
                  duration: const Duration(milliseconds: 140),
                  curve: Curves.easeOutCubic,
                  padding: const EdgeInsets.fromLTRB(10, 10, 10, 9),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(
                      color: _hovered
                          ? const Color(0xFFD2DDF0)
                          : const Color(0xFFEEF2F7),
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: const Color(
                          0xFF0F2440,
                        ).withValues(alpha: _hovered ? 0.09 : 0.04),
                        blurRadius: _hovered ? 16 : 10,
                        offset: Offset(0, _hovered ? 7 : 4),
                      ),
                    ],
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        flex: 9,
                        child: Container(
                          width: double.infinity,
                          decoration: BoxDecoration(
                            color: Colors.white,
                            borderRadius: BorderRadius.circular(7),
                          ),
                          alignment: Alignment.center,
                          padding: const EdgeInsets.all(2),
                          child: imageUrl.isEmpty
                              ? const Center(
                                  child: Icon(
                                    Icons.inventory_2_outlined,
                                    size: 44,
                                    color: Color(0xFF94A3B8),
                                  ),
                                )
                              : SizedBox.expand(
                                  child: ProductNetworkImage(
                                    imageUrl: imageUrl,
                                    productId: product.id,
                                    productName: product.nombre,
                                    originalUrl: product.originalFotoUrl,
                                    fit: BoxFit.contain,
                                    loading: const Center(
                                      child: Icon(
                                        Icons.inventory_2_outlined,
                                        size: 40,
                                        color: Color(0xFF94A3B8),
                                      ),
                                    ),
                                    fallback: const Center(
                                      child: Icon(
                                        Icons.broken_image_outlined,
                                        size: 40,
                                        color: Color(0xFF94A3B8),
                                      ),
                                    ),
                                  ),
                                ),
                        ),
                      ),
                      const SizedBox(height: 9),
                      SizedBox(
                        height: 34,
                        child: Text(
                          product.nombre.toUpperCase(),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Color(0xFF243142),
                            fontSize: 11,
                            height: 1.18,
                            fontWeight: FontWeight.w900,
                          ),
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        widget.money(product.precio),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Color(0xFF243142),
                          fontSize: 12.5,
                          height: 1,
                          fontWeight: FontWeight.w900,
                        ),
                      ),
                      const Spacer(),
                      Row(
                        children: [
                          if (widget.showStockState)
                            Flexible(
                              child: Container(
                                height: 22,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 7,
                                ),
                                alignment: Alignment.center,
                                decoration: BoxDecoration(
                                  color: stockBackground,
                                  borderRadius: BorderRadius.circular(6),
                                ),
                                child: Text(
                                  _formatProductStock(product),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: stockColor,
                                    fontSize: 9.5,
                                    height: 1,
                                    fontWeight: FontWeight.w900,
                                  ),
                                ),
                              ),
                            ),
                          if (widget.showStockState) const SizedBox(width: 8),
                          if (!widget.showStockState) const Spacer(),
                          Tooltip(
                            message: 'Agregar producto',
                            child: Container(
                              width: 28,
                              height: 28,
                              decoration: BoxDecoration(
                                color: const Color(0xFFEAF1FF),
                                shape: BoxShape.circle,
                                border: Border.all(color: _billingBorderColor),
                              ),
                              child: const Icon(
                                Icons.add_rounded,
                                color: Color(0xFF0D5EA6),
                                size: 21,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                Positioned(
                  left: 6,
                  top: 6,
                  child: _PinnedProductDot(
                    pinned: widget.pinned,
                    onTap: widget.onTogglePinned,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _PinnedProductDot extends StatelessWidget {
  const _PinnedProductDot({required this.pinned, required this.onTap});

  final bool pinned;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final borderColor = pinned
        ? const Color(0xFF1957E6)
        : const Color(0xFF8EA4BD).withValues(alpha: 0.32);
    final fillColor = pinned
        ? const Color(0xFF1957E6)
        : Colors.white.withValues(alpha: 0.38);

    return Tooltip(
      message: pinned ? 'Producto fijado' : 'Fijar producto',
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(4),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 140),
            width: 12,
            height: 12,
            decoration: BoxDecoration(
              color: fillColor,
              shape: BoxShape.circle,
              border: Border.all(color: borderColor, width: pinned ? 1.4 : 1),
              boxShadow: pinned
                  ? [
                      BoxShadow(
                        color: const Color(0xFF1957E6).withValues(alpha: 0.18),
                        blurRadius: 6,
                        offset: const Offset(0, 2),
                      ),
                    ]
                  : null,
            ),
            child: pinned
                ? const Center(
                    child: Icon(
                      Icons.check_rounded,
                      color: Colors.white,
                      size: 8,
                    ),
                  )
                : null,
          ),
        ),
      ),
    );
  }
}

class _DesktopManualSaleGridCard extends StatefulWidget {
  const _DesktopManualSaleGridCard({required this.onTap});

  final VoidCallback onTap;

  @override
  State<_DesktopManualSaleGridCard> createState() =>
      _DesktopManualSaleGridCardState();
}

class _DesktopManualSaleGridCardState
    extends State<_DesktopManualSaleGridCard> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: AnimatedScale(
        scale: _hovered ? 0.985 : 1,
        duration: const Duration(milliseconds: 140),
        curve: Curves.easeOutCubic,
        child: Material(
          color: Colors.white,
          borderRadius: BorderRadius.circular(8),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: widget.onTap,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 140),
              curve: Curves.easeOutCubic,
              padding: const EdgeInsets.fromLTRB(11, 11, 11, 9),
              decoration: BoxDecoration(
                color: const Color(0xFFF3F7FF),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: _hovered
                      ? const Color(0xFF7EA4FF)
                      : const Color(0xFFBFD3FF),
                  width: _hovered ? 1.3 : 1.1,
                ),
                boxShadow: [
                  BoxShadow(
                    color: const Color(
                      0xFF1957E6,
                    ).withValues(alpha: _hovered ? 0.15 : 0.075),
                    blurRadius: _hovered ? 20 : 13,
                    offset: Offset(0, _hovered ? 9 : 5),
                  ),
                ],
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Container(
                        height: 23,
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: const Color(0xFFE4F8FF),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: const Text(
                          'Rápido',
                          style: TextStyle(
                            color: Color(0xFF0D5EA6),
                            fontSize: 9.5,
                            height: 1,
                            fontWeight: FontWeight.w900,
                          ),
                        ),
                      ),
                      const Spacer(),
                      AnimatedContainer(
                        duration: const Duration(milliseconds: 140),
                        width: _hovered ? 42 : 32,
                        height: 3,
                        decoration: BoxDecoration(
                          color: const Color(0xFF1957E6),
                          borderRadius: BorderRadius.circular(999),
                        ),
                      ),
                    ],
                  ),
                  Expanded(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Container(
                          width: 58,
                          height: 58,
                          decoration: BoxDecoration(
                            color: const Color(0xFFEAF1FF),
                            borderRadius: BorderRadius.circular(8),
                            boxShadow: [
                              BoxShadow(
                                color: const Color(
                                  0xFF1957E6,
                                ).withValues(alpha: 0.10),
                                blurRadius: 13,
                                spreadRadius: -5,
                                offset: const Offset(0, 6),
                              ),
                            ],
                          ),
                          child: const Icon(
                            Icons.add_shopping_cart_rounded,
                            color: Color(0xFF1957E6),
                            size: 32,
                          ),
                        ),
                        const SizedBox(height: 13),
                        const Text(
                          'VENTA RÁPIDA',
                          maxLines: 1,
                          textAlign: TextAlign.center,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: Color(0xFF17243A),
                            fontSize: 12.4,
                            height: 1,
                            fontWeight: FontWeight.w900,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Row(
                    children: [
                      const Spacer(),
                      Container(
                        width: 30,
                        height: 30,
                        decoration: BoxDecoration(
                          color: const Color(0xFFEAF1FF),
                          shape: BoxShape.circle,
                          border: Border.all(color: _billingBorderColor),
                        ),
                        child: const Icon(
                          Icons.add_rounded,
                          color: Color(0xFF0D5EA6),
                          size: 22,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _DesktopProductCard extends StatelessWidget {
  const _DesktopProductCard({
    required this.product,
    required this.money,
    required this.onTap,
    required this.showStockState,
  });

  final ProductModel product;
  final String Function(double) money;
  final VoidCallback onTap;
  final bool showStockState;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final stock = product.stock;
    final stockText = _formatProductStock(product);
    final stockColor = stock == null
        ? const Color(0xFF64748B)
        : stock <= 0
        ? const Color(0xFF143C94)
        : const Color(0xFF1957E6);

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: onTap,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(12),
            child: Stack(
              fit: StackFit.expand,
              children: [
                (product.displayFotoUrl ?? '').trim().isEmpty
                    ? Container(
                        color: theme.colorScheme.surfaceContainerHighest,
                        child: Center(
                          child: Icon(
                            Icons.inventory_2_outlined,
                            size: 24,
                            color: theme.colorScheme.outline,
                          ),
                        ),
                      )
                    : ProductNetworkImage(
                        imageUrl: product.displayFotoUrl!,
                        productId: product.id,
                        productName: product.nombre,
                        originalUrl: product.originalFotoUrl,
                        fit: BoxFit.cover,
                        loading: Container(
                          color: theme.colorScheme.surfaceContainerHighest,
                          child: Center(
                            child: Icon(
                              Icons.inventory_2_outlined,
                              size: 20,
                              color: theme.colorScheme.outline,
                            ),
                          ),
                        ),
                        fallback: Container(
                          color: theme.colorScheme.surfaceContainerHighest,
                          child: Center(
                            child: Icon(
                              Icons.broken_image_outlined,
                              size: 20,
                              color: theme.colorScheme.outline,
                            ),
                          ),
                        ),
                      ),
                const Positioned.fill(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [Color(0x00000000), Color(0xD0000000)],
                        stops: [0.30, 1.0],
                      ),
                    ),
                  ),
                ),
                if (showStockState)
                  Positioned(
                    top: 5,
                    left: 5,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 5,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: stockColor.withValues(alpha: 0.92),
                        borderRadius: BorderRadius.circular(6),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withValues(alpha: 0.16),
                            blurRadius: 8,
                            offset: const Offset(0, 2),
                          ),
                        ],
                      ),
                      child: Text(
                        stockText,
                        style: const TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.w900,
                          fontSize: 9.2,
                          height: 1,
                        ),
                      ),
                    ),
                  ),
                Positioned(
                  top: 5,
                  right: 5,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 5,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.70),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Text(
                      money(product.precio),
                      style: const TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.w800,
                        fontSize: 9.5,
                        height: 1,
                      ),
                    ),
                  ),
                ),
                Positioned(
                  left: 6,
                  right: 6,
                  bottom: 5,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        product.nombre,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 9.8,
                          fontWeight: FontWeight.w800,
                          color: Colors.white,
                          height: 1.1,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 3,
                          vertical: 1,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.white.withValues(alpha: 0.18),
                          borderRadius: BorderRadius.circular(3),
                        ),
                        child: Text(
                          product.categoriaLabel,
                          maxLines: 1,
                          overflow: TextOverflow.fade,
                          softWrap: false,
                          style: const TextStyle(
                            fontSize: 8.2,
                            color: Colors.white,
                            fontWeight: FontWeight.w600,
                            height: 1,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

String _formatProductStock(ProductModel product) {
  final stock = product.stock;
  if (stock == null) return 'Disp. --';
  if (stock <= 0) return 'Sin stock';
  return formatStockLabel(product);
}

String _formatAccountingInput(num value) => formatRdAccountingAmount(value);

double? _parseAccountingInput(String raw) {
  var value = raw
      .trim()
      .replaceAll('RD\$', '')
      .replaceAll('rd\$', '')
      .replaceAll(' ', '');
  if (value.isEmpty) return null;
  if (value.contains(',') && value.contains('.')) {
    value = value.replaceAll(',', '');
  } else {
    value = value.replaceAll(',', '.');
  }
  return double.tryParse(value);
}

class _DesktopExternalProductCard extends StatefulWidget {
  const _DesktopExternalProductCard({required this.onTap});

  final VoidCallback onTap;

  @override
  State<_DesktopExternalProductCard> createState() =>
      _DesktopExternalProductCardState();
}

class _DesktopExternalProductCardState
    extends State<_DesktopExternalProductCard> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final helpText =
        'Usa venta manual para facturar productos o servicios que no están registrados en inventario. Es útil para cargos especiales, reparaciones, ajustes rápidos o artículos únicos sin afectar el stock.';
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: widget.onTap,
          child: AnimatedScale(
            scale: _hovered ? 0.975 : 1,
            duration: const Duration(milliseconds: 160),
            curve: Curves.easeOutCubic,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 160),
              curve: Curves.easeOutCubic,
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: _hovered
                      ? const Color(0xFF1957E6)
                      : const Color(0xFF8FB3FF),
                  width: 1.2,
                ),
                boxShadow: [
                  BoxShadow(
                    color: const Color(
                      0xFF1957E6,
                    ).withValues(alpha: _hovered ? 0.14 : 0.08),
                    blurRadius: _hovered ? 18 : 14,
                    offset: const Offset(0, 8),
                  ),
                ],
              ),
              child: Stack(
                children: [
                  const Positioned.fill(
                    left: 0,
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: SizedBox(
                        width: 4,
                        height: 92,
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: Color(0xFF1957E6),
                            borderRadius: BorderRadius.horizontal(
                              right: Radius.circular(8),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                  Positioned(
                    top: 10,
                    right: 10,
                    child: Tooltip(
                      message: helpText,
                      child: InkWell(
                        borderRadius: BorderRadius.circular(999),
                        onTap: () {
                          showDialog<void>(
                            context: context,
                            builder: (dialogContext) => AlertDialog(
                              insetPadding: const EdgeInsets.symmetric(
                                horizontal: 24,
                                vertical: 24,
                              ),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(12),
                              ),
                              title: const Row(
                                children: [
                                  Icon(
                                    Icons.add_shopping_cart_rounded,
                                    color: Color(0xFF1957E6),
                                  ),
                                  SizedBox(width: 10),
                                  Text('Venta manual'),
                                ],
                              ),
                              content: ConstrainedBox(
                                constraints: const BoxConstraints(
                                  maxWidth: 520,
                                ),
                                child: Text(helpText),
                              ),
                              actions: [
                                FilledButton(
                                  onPressed: () =>
                                      Navigator.of(dialogContext).pop(),
                                  child: const Text('Entendido'),
                                ),
                              ],
                            ),
                          );
                        },
                        child: Container(
                          width: 28,
                          height: 28,
                          decoration: BoxDecoration(
                            color: const Color(0xFFEAF1FF),
                            shape: BoxShape.circle,
                            border: Border.all(color: _billingBorderColor),
                          ),
                          child: const Icon(
                            Icons.help_outline_rounded,
                            color: Color(0xFF1957E6),
                            size: 17,
                          ),
                        ),
                      ),
                    ),
                  ),
                  Center(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Container(
                            width: 74,
                            height: 74,
                            decoration: BoxDecoration(
                              color: const Color(0xFFEAF1FF),
                              borderRadius: BorderRadius.circular(22),
                              border: Border.all(color: _billingBorderColor),
                            ),
                            child: const Icon(
                              Icons.add_shopping_cart_rounded,
                              color: Color(0xFF1957E6),
                              size: 40,
                            ),
                          ),
                          const SizedBox(height: 12),
                          const Text(
                            'Venta manual',
                            maxLines: 1,
                            textAlign: TextAlign.center,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: Color(0xFF152238),
                              fontWeight: FontWeight.w900,
                              fontSize: 18,
                              height: 1,
                            ),
                          ),
                          const SizedBox(height: 6),
                          const Text(
                            'Fuera de inventario',
                            maxLines: 1,
                            textAlign: TextAlign.center,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: Color(0xFF5C7184),
                              fontWeight: FontWeight.w700,
                              fontSize: 11.5,
                              height: 1.1,
                            ),
                          ),
                          const SizedBox(height: 14),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 18,
                              vertical: 8,
                            ),
                            decoration: BoxDecoration(
                              color: const Color(0xFF1957E6),
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: const Text(
                              'Agregar',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: Colors.white,
                                fontWeight: FontWeight.w900,
                                fontSize: 12,
                                height: 1,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _CompactTotalLine extends StatelessWidget {
  const _CompactTotalLine({
    required this.label,
    required this.value,
    this.valueColor,
  });

  final String label;
  final String value;
  final Color? valueColor;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        children: [
          Expanded(
            child: Text(
              label,
              style: theme.textTheme.bodyMedium?.copyWith(
                fontWeight: FontWeight.w800,
                color: const Color(0xFF536A78),
              ),
            ),
          ),
          Text(
            value,
            style: theme.textTheme.bodyMedium?.copyWith(
              fontWeight: FontWeight.w900,
              color: valueColor ?? const Color(0xFF17212B),
            ),
          ),
        ],
      ),
    );
  }
}

enum _LineDiscountMode { amount, percent }

class _LineEditResult {
  const _LineEditResult({
    required this.qty,
    required this.discountMode,
    required this.discountValue,
    this.discountEdited = false,
  });

  final double qty;
  final _LineDiscountMode discountMode;
  final double discountValue;
  final bool discountEdited;
}

class _LineEditDialog extends StatefulWidget {
  const _LineEditDialog({
    required this.item,
    required this.money,
    required this.parseAmount,
    required this.formatAmount,
  });

  final CotizacionItem item;
  final String Function(double) money;
  final double? Function(String) parseAmount;
  final String Function(double) formatAmount;

  @override
  State<_LineEditDialog> createState() => _LineEditDialogState();
}

class _LineEditDialogState extends State<_LineEditDialog> {
  late final TextEditingController _qtyCtrl;
  late final TextEditingController _discountCtrl;
  _LineDiscountMode _mode = _LineDiscountMode.amount;
  bool _discountEdited = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    final item = widget.item;
    _qtyCtrl = TextEditingController(text: _formatQty(item.qty));
    _discountCtrl = TextEditingController(
      text: item.discountUnitAmount > 0
          ? widget.formatAmount(item.discountUnitAmount)
          : '',
    );
  }

  @override
  void dispose() {
    _qtyCtrl.dispose();
    _discountCtrl.dispose();
    super.dispose();
  }

  void _stepQty(double delta) {
    final current = widget.parseAmount(_qtyCtrl.text) ?? widget.item.qty;
    final next = (current + delta).clamp(1.0, 999999.0).toDouble();
    _qtyCtrl.text = _formatQty(next);
    setState(() => _error = null);
  }

  void _submit() {
    final qty = widget.parseAmount(_qtyCtrl.text) ?? 0;
    final discount = widget.parseAmount(_discountCtrl.text) ?? 0;
    final base = widget.item.effectiveOriginalUnitPrice;
    if (qty <= 0) {
      setState(() => _error = 'La cantidad debe ser mayor que cero.');
      return;
    }
    final qtyError = validateQuantityForUnit(
      qty,
      unit: widget.item.unitSnapshot,
      label: 'La cantidad',
    );
    if (qtyError != null) {
      setState(() => _error = qtyError);
      return;
    }
    if (discount < 0) {
      setState(() => _error = 'El descuento no puede ser negativo.');
      return;
    }
    if (_mode == _LineDiscountMode.percent && discount > 100) {
      setState(() => _error = 'El porcentaje no puede pasar de 100%.');
      return;
    }
    if (_mode == _LineDiscountMode.amount && discount > base) {
      setState(() => _error = 'El descuento no puede superar el precio.');
      return;
    }
    Navigator.of(context).pop(
      _LineEditResult(qty: qty, discountMode: _mode, discountValue: discount, discountEdited: _discountEdited),
    );
  }

  @override
  Widget build(BuildContext context) {
    final phone = usesNativePhoneLayout(context);
    final theme = Theme.of(context);
    final item = widget.item;

    return SquarePosDialog(child: CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.enter): _submit,
        const SingleActivator(LogicalKeyboardKey.numpadEnter): _submit,
        const SingleActivator(LogicalKeyboardKey.escape): () =>
            Navigator.of(context).pop(),
      },
      child: Focus(
        autofocus: true,
        child: Dialog(
          alignment: Alignment.center,
          insetPadding: const EdgeInsets.symmetric(
            horizontal: 20,
            vertical: 24,
          ),
          shape: RoundedRectangleBorder(borderRadius: SquarePosDialog.corners),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 480),
            child: MobileSalesLineEditorContent(compact: phone, child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Text(
                          item.nombre,
                          style: theme.textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w900,
                            color: const Color(0xFF142033),
                            height: 1.25,
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: 'Cerrar',
                        onPressed: () => Navigator.of(context).pop(),
                        icon: const Icon(Icons.close_rounded),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      const Expanded(
                        child: Text(
                          'Cantidad',
                          style: TextStyle(
                            color: Color(0xFF52677C),
                            fontWeight: FontWeight.w800,
                            fontSize: 12,
                          ),
                        ),
                      ),
                      _LineEditIconButton(
                        icon: Icons.remove_rounded,
                        onPressed: () => _stepQty(-1),
                      ),
                      const SizedBox(width: 6),
                      SizedBox(
                        width: 92,
                        child: TextField(
                          controller: _qtyCtrl,
                          textAlign: TextAlign.center,
                          keyboardType: const TextInputType.numberWithOptions(
                            decimal: true,
                          ),
                          decoration: _lineInputDecoration().copyWith(
                            suffixText: item.unitSnapshot.isUnit
                                ? null
                                : item.unitSnapshot.symbol,
                          ),
                          onSubmitted: (_) => _submit(),
                        ),
                      ),
                      const SizedBox(width: 6),
                      _LineEditIconButton(
                        icon: Icons.add_rounded,
                        onPressed: () => _stepQty(1),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  const Text(
                    'Descuento',
                    style: TextStyle(
                      color: Color(0xFF52677C),
                      fontWeight: FontWeight.w800,
                      fontSize: 12,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      SizedBox(height: 44, child: SegmentedButton<_LineDiscountMode>(
                        segments: const [
                          ButtonSegment(
                            value: _LineDiscountMode.percent,
                            label: Text('%'),
                          ),
                          ButtonSegment(
                            value: _LineDiscountMode.amount,
                            label: Text('RD\$'),
                          ),
                        ],
                        selected: {_mode},
                        onSelectionChanged: (value) {
                          setState(() {
                            _mode = value.first;
                            _discountEdited = true;
                            _error = null;
                          });
                        },
                        style: ButtonStyle(
                          visualDensity: VisualDensity.standard,
                          textStyle: WidgetStateProperty.all(
                            const TextStyle(fontFamily: 'Manrope', fontWeight: FontWeight.w900),
                          ),
                        ),
                      )),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          controller: _discountCtrl,
                          onChanged: (_) => _discountEdited = true,
                          keyboardType: const TextInputType.numberWithOptions(
                            decimal: true,
                          ),
                          decoration: _lineInputDecoration(
                            hintText: _mode == _LineDiscountMode.percent
                                ? '0%'
                                : '0.00',
                          ),
                          onSubmitted: (_) => _submit(),
                        ),
                      ),
                      const SizedBox(width: 8),
                      FilledButton(
                        onPressed: _submit,
                        style: FilledButton.styleFrom(
                          minimumSize: const Size(44, 44),
                          padding: EdgeInsets.zero,
                          shape: RoundedRectangleBorder(
                            borderRadius: SquarePosDialog.corners,
                          ),
                        ),
                        child: const Icon(Icons.check_rounded, size: 19),
                      ),
                    ],
                  ),
                  if (_error != null) ...[
                    const SizedBox(height: 10),
                    Text(
                      _error!,
                      style: const TextStyle(
                        color: Color(0xFFDC2626),
                        fontWeight: FontWeight.w700,
                        fontSize: 12,
                      ),
                    ),
                  ],
                ],
              ),
            )),
          ),
        ),
      ),
    ));
  }

  InputDecoration _lineInputDecoration({String? hintText}) {

    return InputDecoration(
      hintText: hintText,
      isDense: true,
      constraints: const BoxConstraints(minHeight: 44),
      filled: true,
      fillColor: const Color(0xFFF8FBFF),
      contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
      border: OutlineInputBorder(
        borderRadius: SquarePosDialog.corners,
        borderSide: const BorderSide(color: _billingBorderColor),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: SquarePosDialog.corners,
        borderSide: const BorderSide(color: _billingBorderColor),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: SquarePosDialog.corners,
        borderSide: const BorderSide(color: Color(0xFF1957E6), width: 1.2),
      ),
    );
  }

  String _formatQty(double value) {
    return value % 1 == 0 ? value.toStringAsFixed(0) : value.toStringAsFixed(2);
  }
}

class _LineEditIconButton extends StatelessWidget {
  const _LineEditIconButton({required this.icon, required this.onPressed});

  final IconData icon;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return IconButton(
      onPressed: onPressed,
      icon: Icon(icon, size: 18),
      style: IconButton.styleFrom(
        backgroundColor: const Color(0xFFF3F7FB),
        foregroundColor: const Color(0xFF43566B),
        side: const BorderSide(color: Color(0xFFD8E5F3)),
        fixedSize: const Size(44, 44),
        shape: RoundedRectangleBorder(borderRadius: SquarePosDialog.corners),
      ),
    );
  }
}

class _DesktopTicketItem extends ConsumerStatefulWidget {
  const _DesktopTicketItem({
    required this.item,
    required this.selected,
    required this.money,
    required this.outOfStock,
    required this.exempt,
    required this.onEditLine,
    required this.onMinus,
    required this.onPlus,
    required this.onChangePrice,
    required this.onEdit,
    required this.onRemove,
    required this.onSelect,
  });

  final CotizacionItem item;
  final bool selected;
  final String Function(double) money;
  final bool outOfStock;
  final bool exempt;
  final VoidCallback onEditLine;
  final VoidCallback onMinus;
  final VoidCallback onPlus;
  final ValueChanged<double> onChangePrice;
  final VoidCallback? onEdit;
  final VoidCallback onRemove;
  final VoidCallback onSelect;

  @override
  ConsumerState<_DesktopTicketItem> createState() => _DesktopTicketItemState();
}

class _DesktopTicketItemState extends ConsumerState<_DesktopTicketItem> {
  Future<void> _showFullProductName() async {
    final name = widget.item.nombre.trim();
    if (name.isEmpty) return;
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Producto'),
        content: SelectableText(name),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Cerrar'),
          ),
        ],
      ),
    );
  }

  Future<void> _showFullPrice() async {
    final price = _formatAccountingInput(widget.item.unitPrice);
    if (price.isEmpty) return;
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Precio'),
        content: SelectableText(price),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Cerrar'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    final theme = Theme.of(context);
    final hasDiscount = item.hasDiscount;
    final outOfStock = widget.outOfStock;
    final discountText = widget.money(item.discountAmount);
    final measurementUnitsEnabled =
        ref
            .watch(companySettingsProvider)
            .valueOrNull
            ?.measurementUnitsEnabled ==
        true;
    final qtyText = formatQuantityForFeature(
      item.qty,
      unit: item.unitSnapshot,
      showMeasurementUnit: measurementUnitsEnabled,
      includeUnitForUnit: true,
    );
    final useMeasuredQtyStepper =
        measurementUnitsEnabled && !item.unitSnapshot.isUnit;

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: widget.onSelect,
        onDoubleTap: widget.onEditLine,
        child: Ink(
          padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
          decoration: BoxDecoration(
            color: widget.selected ? AppColors.primarySoft : AppColors.surface,
            border: Border(
              left: BorderSide(
                color: widget.selected ? AppColors.primary : Colors.transparent,
                width: 3,
              ),
              bottom: const BorderSide(color: AppColors.border),
            ),
          ),
          child: SalesDetailLineLayout(
            description: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (outOfStock)
                  Text(
                    'Sin existencias',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: AppColors.primary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                if (widget.exempt)
                  Text(
                    'Exento',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: AppColors.primary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                InkWell(
                  onTap: _showFullProductName,
                  child: Text(
                    item.nombre,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                      fontSize: 13,
                    ),
                  ),
                ),
                if (hasDiscount || item.isExternal)
                  Padding(
                    padding: const EdgeInsets.only(top: 3),
                    child: Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      children: [
                        if (hasDiscount)
                          Text(
                            'Descuento: $discountText',
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: AppColors.error,
                            ),
                          ),
                        if (item.isExternal)
                          _buildTicketTag(
                            label: 'Manual',
                            backgroundColor: AppColors.primarySoft,
                            foregroundColor: AppColors.primary,
                          ),
                      ],
                    ),
                  ),
              ],
            ),
            unitPrice: InkWell(
              onTap: _showFullPrice,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                mainAxisSize: MainAxisSize.min,
                children: [
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      _formatAccountingInput(item.unitPrice),
                      maxLines: 1,
                      style: theme.textTheme.labelMedium?.copyWith(
                        color: AppColors.textSecondary,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                  if (hasDiscount)
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        widget.money(item.effectiveOriginalUnitPrice),
                        style: theme.textTheme.labelSmall?.copyWith(
                          decoration: TextDecoration.lineThrough,
                          color: AppColors.textSecondary,
                        ),
                      ),
                    ),
                ],
              ),
            ),
            quantity: useMeasuredQtyStepper
                ? _MeasuredDesktopTicketQtyStepper(
                    qtyText: qtyText,
                    onMinus: widget.onMinus,
                    onPlus: widget.onPlus,
                  )
                : Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _DesktopTicketQtyButton(
                        tooltip: 'Restar unidad',
                        onPressed: widget.onMinus,
                        icon: AppIcons.remove,
                      ),
                      SizedBox(
                        width: 24,
                        height: 28,
                        child: Center(
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(
                              qtyText,
                              style: theme.textTheme.titleMedium?.copyWith(
                                color: AppColors.textPrimary,
                                fontWeight: FontWeight.w600,
                                fontSize: 14,
                              ),
                            ),
                          ),
                        ),
                      ),
                      _DesktopTicketQtyButton(
                        tooltip: 'Sumar unidad',
                        onPressed: widget.onPlus,
                        icon: AppIcons.add,
                      ),
                    ],
                  ),
            total: Align(
              alignment: Alignment.centerRight,
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  widget.money(item.total),
                  maxLines: 1,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                    fontSize: 12,
                  ),
                ),
              ),
            ),
            remove: _DesktopTicketRemoveButton(
              tooltip: 'Quitar de la venta',
              onPressed: widget.onRemove,
            ),
          ),
        ),
      ),
    );
  }
}

class _MeasuredDesktopTicketQtyStepper extends StatelessWidget {
  const _MeasuredDesktopTicketQtyStepper({
    required this.qtyText,
    required this.onMinus,
    required this.onPlus,
  });

  final String qtyText;
  final VoidCallback onMinus;
  final VoidCallback onPlus;

  @override
  Widget build(BuildContext context) {
    final textStyle = Theme.of(context).textTheme.titleMedium?.copyWith(
      color: const Color(0xFF183548),
      fontWeight: FontWeight.w900,
      fontSize: 13,
      height: 1,
    );

    return SizedBox(
      width: 88,
      height: 28,
      child: Row(
        children: [
          _DesktopTicketQtyButton(
            tooltip: 'Restar unidad',
            onPressed: onMinus,
            icon: AppIcons.remove,
            size: 22,
            iconSize: 15,
          ),
          const SizedBox(width: 2),
          Expanded(
            child: Center(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  qtyText,
                  textAlign: TextAlign.center,
                  maxLines: 1,
                  softWrap: false,
                  style: textStyle,
                ),
              ),
            ),
          ),
          const SizedBox(width: 2),
          _DesktopTicketQtyButton(
            tooltip: 'Sumar unidad',
            onPressed: onPlus,
            icon: AppIcons.add,
            size: 22,
            iconSize: 15,
          ),
        ],
      ),
    );
  }
}

class _DesktopTicketQtyButton extends StatelessWidget {
  const _DesktopTicketQtyButton({
    required this.tooltip,
    required this.icon,
    required this.onPressed,
    this.size = 26,
    this.iconSize = 17.5,
  });

  final String tooltip;
  final AppIconData icon;
  final VoidCallback onPressed;
  final double size;
  final double iconSize;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: SizedBox(
        width: size,
        height: size,
        child: IconButton(
          onPressed: onPressed,
          padding: EdgeInsets.zero,
          visualDensity: VisualDensity.compact,
          style: IconButton.styleFrom(
            backgroundColor: Colors.white,
            foregroundColor: const Color(0xFF1957E6),
            hoverColor: const Color(0xFFE7F8EE),
            highlightColor: const Color(0xFFD8F3E4),
            side: const BorderSide(color: _billingBorderColor, width: 1),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(6),
            ),
          ),
          icon: AppIcon(icon, size: iconSize, strokeWidth: 2.5),
        ),
      ),
    );
  }
}

class _DesktopTicketRemoveButton extends StatelessWidget {
  const _DesktopTicketRemoveButton({
    required this.tooltip,
    required this.onPressed,
  });

  final String tooltip;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: SizedBox(
        width: 26,
        height: 26,
        child: IconButton(
          onPressed: onPressed,
          padding: EdgeInsets.zero,
          visualDensity: VisualDensity.compact,
          style: IconButton.styleFrom(
            backgroundColor: Colors.transparent,
            foregroundColor: const Color(0xFF111827),
            hoverColor: const Color(0xFFEFF4F8),
            highlightColor: const Color(0xFFDDE7EE),
            shape: const CircleBorder(),
          ),
          icon: const Icon(Icons.remove_circle_outline_rounded, size: 18),
        ),
      ),
    );
  }
}

Widget _buildTicketTag({
  required String label,
  required Color backgroundColor,
  required Color foregroundColor,
}) {
  return Container(
    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
    decoration: BoxDecoration(
      color: backgroundColor,
      borderRadius: BorderRadius.circular(999),
    ),
    child: Text(
      label,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        color: foregroundColor,
        fontWeight: FontWeight.w800,
        fontSize: 9,
      ),
    ),
  );
}

class _AnimatedCalculatorFab extends StatefulWidget {
  const _AnimatedCalculatorFab({
    required this.open,
    required this.onTap,
    this.compact = false,
    this.filled = false,
  });

  final bool open;
  final VoidCallback onTap;
  final bool compact;
  final bool filled;

  @override
  State<_AnimatedCalculatorFab> createState() => _AnimatedCalculatorFabState();
}

class _AnimatedCalculatorFabState extends State<_AnimatedCalculatorFab>
    with SingleTickerProviderStateMixin {
  late final AnimationController _pulse = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 2800),
  )..repeat(reverse: true);

  @override
  void dispose() {
    _pulse.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final size = widget.compact ? 46.0 : 52.0;
    final isPrimary = widget.open || widget.filled;
    return Tooltip(
      message: widget.open ? 'Cerrar calculadora' : 'Abrir calculadora',
      child: AnimatedBuilder(
        animation: _pulse,
        builder: (context, child) {
          final t = _pulse.value;
          final glow = 0.10 * (1 - t);
          final halo = size * (1.0 + 0.02 * t);
          return SizedBox(
            width: halo + 8,
            height: halo + 8,
            child: Stack(
              alignment: Alignment.center,
              children: [
                Container(
                  width: halo,
                  height: halo,
                  decoration: BoxDecoration(
                    color: const Color(0xFF1957E6).withValues(alpha: glow),
                    shape: BoxShape.circle,
                  ),
                ),
                child!,
              ],
            ),
          );
        },
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: widget.onTap,
            borderRadius: BorderRadius.circular(999),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 340),
              curve: Curves.easeInOutCubic,
              width: size,
              height: size,
              decoration: BoxDecoration(
                color: const Color(0xFF1957E6),
                shape: BoxShape.circle,
                border: Border.all(
                  color: const Color(0xFF1957E6),
                  width: isPrimary ? 1.8 : 1.3,
                ),
                boxShadow: [
                  BoxShadow(
                    color: const Color(0xFF1957E6).withValues(alpha: 0.20),
                    blurRadius: 14,
                    offset: const Offset(0, 6),
                  ),
                ],
              ),
              child: Icon(
                Icons.calculate_outlined,
                size: widget.compact ? 23 : 26,
                color: Colors.white,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _DesktopSalesTicketFooter extends StatelessWidget {
  const _DesktopSalesTicketFooter({
    required this.tickets,
    required this.activeTicketId,
    required this.onCreateTicket,
    required this.onSwitchTicket,
    required this.onRenameTicket,
    required this.onDeleteTicket,
  });

  final List<_DesktopTicketDraft> tickets;
  final String? activeTicketId;
  final VoidCallback onCreateTicket;
  final ValueChanged<String> onSwitchTicket;
  final ValueChanged<String> onRenameTicket;
  final ValueChanged<String> onDeleteTicket;

  @override
  Widget build(BuildContext context) {
    return SalesTicketBar(
      ticketCount: tickets.length,
      activeTicketIndex: tickets.indexWhere(
        (ticket) => ticket.id == activeTicketId,
      ),
      onCreateTicket: onCreateTicket,
      ticketBuilder: (context, index) {
        final ticket = tickets[index];
        return SalesTicketTab(
          key: ValueKey(ticket.id),
          label: ticket.label(index),
          itemCount: ticket.items.length,
          selected: ticket.id == activeTicketId,
          onTap: () => onSwitchTicket(ticket.id),
          onRename: () => onRenameTicket(ticket.id),
          onDelete: () => onDeleteTicket(ticket.id),
        );
      },
    );
  }
}

class _TicketActivityDot extends StatefulWidget {
  const _TicketActivityDot();

  @override
  State<_TicketActivityDot> createState() => _TicketActivityDotState();
}

class _TicketActivityDotState extends State<_TicketActivityDot>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final Animation<double> _scale;
  late final Animation<double> _opacity;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1200),
    )..repeat(reverse: true);
    _scale = Tween<double>(begin: 0.82, end: 1.18).animate(
      CurvedAnimation(parent: _controller, curve: Curves.easeInOutCubic),
    );
    _opacity = Tween<double>(begin: 0.58, end: 1).animate(
      CurvedAnimation(parent: _controller, curve: Curves.easeInOutCubic),
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(left: 8),
      child: FadeTransition(
        opacity: _opacity,
        child: ScaleTransition(
          scale: _scale,
          child: Container(
            width: 8,
            height: 8,
            decoration: BoxDecoration(
              color: const Color(0xFF1D6BFF),
              shape: BoxShape.circle,
              boxShadow: [
                BoxShadow(
                  color: const Color(0xFF1D6BFF).withValues(alpha: 0.36),
                  blurRadius: 10,
                  spreadRadius: 1,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

enum _FooterTicketAction { rename, delete }

class _FooterTicketMenuEntry extends StatelessWidget {
  const _FooterTicketMenuEntry({required this.icon, required this.label});

  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [Icon(icon, size: 18), const SizedBox(width: 10), Text(label)],
    );
  }
}

class _DesktopTicketDraft {
  const _DesktopTicketDraft({
    required this.id,
    required this.title,
    required this.createdAt,
    required this.updatedAt,
    required this.companyId,
    required this.createdByUserId,
    required this.createdByUserName,
    required this.items,
    required this.selectedClientId,
    required this.selectedClientName,
    required this.selectedClientPhone,
    this.manualPriceListId,
    this.ecfMode,
    this.ecfModeChosenByUser = false,
    this.ecfSequenceDueDate,
    required this.note,
    required this.includeItbis,
    required this.fiscalVoucherType,
    required this.fiscalVoucherNumber,
    required this.fiscalVoucherDueDate,
    required this.fiscalCustomerTaxId,
    required this.fiscalCustomerName,
    required this.globalDiscountAmount,
    required this.editingId,
    required this.editingCreatedAt,
    this.selectedCategories = const [],
    required this.searchQuery,
  });

  factory _DesktopTicketDraft.empty({
    required String id,
    required String title,
    DateTime? createdAt,
    String? companyId,
    String? createdByUserId,
    String? createdByUserName,
  }) {
    final created = createdAt ?? DateTime.now();
    return _DesktopTicketDraft(
      id: id,
      title: title,
      createdAt: created,
      updatedAt: created,
      companyId: companyId,
      createdByUserId: createdByUserId,
      createdByUserName: createdByUserName,
      items: const [],
      selectedClientId: null,
      selectedClientName: 'Sin cliente',
      selectedClientPhone: null,
      note: '',
      includeItbis: false,
      fiscalVoucherType: '',
      fiscalVoucherNumber: '',
      fiscalVoucherDueDate: null,
      fiscalCustomerTaxId: '',
      fiscalCustomerName: '',
      globalDiscountAmount: 0,
      editingId: null,
      editingCreatedAt: null,
      selectedCategories: const [],
      searchQuery: '',
    );
  }

  final String id;
  final String title;
  final DateTime createdAt;
  final DateTime updatedAt;
  final String? companyId;
  final String? createdByUserId;
  final String? createdByUserName;
  final List<CotizacionItem> items;
  final String? selectedClientId;
  final String selectedClientName;
  final String? selectedClientPhone;
  final String? manualPriceListId;
  final String note;
  final bool includeItbis;
  final String fiscalVoucherType;
  final String fiscalVoucherNumber;
  final DateTime? fiscalVoucherDueDate;
  final String fiscalCustomerTaxId;
  final String fiscalCustomerName;
  final double globalDiscountAmount;
  final String? editingId;
  final DateTime? editingCreatedAt;
  final List<String> selectedCategories;
  final String searchQuery;
  final String? ecfMode;
  final bool ecfModeChosenByUser;
  final String? ecfSequenceDueDate;

  _DesktopTicketDraft copyWith({
    String? id,
    String? title,
    DateTime? createdAt,
    DateTime? updatedAt,
    String? companyId,
    String? createdByUserId,
    String? createdByUserName,
    List<CotizacionItem>? items,
    String? selectedClientId,
    String? selectedClientName,
    String? selectedClientPhone,
    String? manualPriceListId,
    String? note,
    bool? includeItbis,
    String? fiscalVoucherType,
    String? fiscalVoucherNumber,
    DateTime? fiscalVoucherDueDate,
    String? fiscalCustomerTaxId,
    String? fiscalCustomerName,
    double? globalDiscountAmount,
    String? editingId,
    DateTime? editingCreatedAt,
    List<String>? selectedCategories,
    String? searchQuery,
    String? ecfMode,
    bool? ecfModeChosenByUser,
    String? ecfSequenceDueDate,
  }) {
    return _DesktopTicketDraft(
      id: id ?? this.id,
      title: title ?? this.title,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      companyId: companyId ?? this.companyId,
      createdByUserId: createdByUserId ?? this.createdByUserId,
      createdByUserName: createdByUserName ?? this.createdByUserName,
      items: items ?? this.items,
      selectedClientId: selectedClientId ?? this.selectedClientId,
      selectedClientName: selectedClientName ?? this.selectedClientName,
      selectedClientPhone: selectedClientPhone ?? this.selectedClientPhone,
      manualPriceListId: manualPriceListId ?? this.manualPriceListId,
      note: note ?? this.note,
      includeItbis: includeItbis ?? this.includeItbis,
      fiscalVoucherType: fiscalVoucherType ?? this.fiscalVoucherType,
      fiscalVoucherNumber: fiscalVoucherNumber ?? this.fiscalVoucherNumber,
      fiscalVoucherDueDate: fiscalVoucherDueDate ?? this.fiscalVoucherDueDate,
      fiscalCustomerTaxId: fiscalCustomerTaxId ?? this.fiscalCustomerTaxId,
      fiscalCustomerName: fiscalCustomerName ?? this.fiscalCustomerName,
      globalDiscountAmount: globalDiscountAmount ?? this.globalDiscountAmount,
      editingId: editingId ?? this.editingId,
      editingCreatedAt: editingCreatedAt ?? this.editingCreatedAt,
      selectedCategories: selectedCategories ?? this.selectedCategories,
      searchQuery: searchQuery ?? this.searchQuery,
      ecfMode: ecfMode ?? this.ecfMode,
      ecfModeChosenByUser: ecfModeChosenByUser ?? this.ecfModeChosenByUser,
      ecfSequenceDueDate: ecfSequenceDueDate ?? this.ecfSequenceDueDate,
    );
  }

  String label(int index) {
    final client = selectedClientName.trim();
    if (client.isNotEmpty && client != 'Sin cliente') return client;
    return title.isEmpty ? 'Ticket ${index + 1}' : title;
  }

  Map<String, dynamic> toMap() => {
    'id': id,
    'title': title,
    'createdAt': createdAt.toIso8601String(),
    'updatedAt': updatedAt.toIso8601String(),
    'companyId': companyId,
    'createdByUserId': createdByUserId,
    'createdByUserName': createdByUserName,
    'items': items.map((item) => item.toMap()).toList(),
    'selectedClientId': selectedClientId,
    'selectedClientName': selectedClientName,
    'selectedClientPhone': selectedClientPhone,
    'manualPriceListId': manualPriceListId,
    'note': note,
    'includeItbis': includeItbis,
    'fiscalVoucherType': fiscalVoucherType,
    'fiscalVoucherNumber': fiscalVoucherNumber,
    'fiscalVoucherDueDate': fiscalVoucherDueDate?.toIso8601String(),
    'fiscalCustomerTaxId': fiscalCustomerTaxId,
    'fiscalCustomerName': fiscalCustomerName,
    'globalDiscountAmount': globalDiscountAmount,
    'editingId': editingId,
    'editingCreatedAt': editingCreatedAt?.toIso8601String(),
    'selectedCategory': selectedCategories.isEmpty
        ? null
        : selectedCategories.first,
    'selectedCategories': selectedCategories,
    'searchQuery': searchQuery,
    'ecfMode': ecfMode,
    'ecfModeChosenByUser': ecfModeChosenByUser,
    'ecfSequenceDueDate': ecfSequenceDueDate,
  };

  factory _DesktopTicketDraft.fromMap(Map<String, dynamic> map) {
    final rawItems = (map['items'] as List?) ?? const [];
    final created = DateTime.tryParse((map['createdAt'] ?? '').toString()) ??
        DateTime.now();
    final rawCategories = (map['selectedCategories'] as List?) ?? const [];
    final selectedCategories = rawCategories
        .map((item) => item.toString().trim())
        .where((item) => item.isNotEmpty)
        .toSet()
        .toList(growable: false);
    final selectedCategory = map['selectedCategory']?.toString().trim();
    return _DesktopTicketDraft(
      id: (map['id'] ?? '').toString(),
      title: (map['title'] ?? '').toString(),
      createdAt: created,
      updatedAt:
          DateTime.tryParse((map['updatedAt'] ?? '').toString()) ?? created,
      companyId: map['companyId']?.toString(),
      createdByUserId: map['createdByUserId']?.toString(),
      createdByUserName: map['createdByUserName']?.toString(),
      items: rawItems
          .whereType<Map>()
          .map((row) => CotizacionItem.fromMap(row.cast<String, dynamic>()))
          .toList(growable: false),
      selectedClientId: map['selectedClientId']?.toString(),
      selectedClientName: (map['selectedClientName'] ?? 'Sin cliente')
          .toString(),
      selectedClientPhone: map['selectedClientPhone']?.toString(),
      manualPriceListId: map['manualPriceListId']?.toString(),
      note: (map['note'] ?? '').toString(),
      includeItbis: map['includeItbis'] == true,
      fiscalVoucherType: (map['fiscalVoucherType'] ?? '').toString(),
      fiscalVoucherNumber: (map['fiscalVoucherNumber'] ?? '').toString(),
      fiscalVoucherDueDate: DateTime.tryParse(
        (map['fiscalVoucherDueDate'] ?? '').toString(),
      ),
      fiscalCustomerTaxId: (map['fiscalCustomerTaxId'] ?? '').toString(),
      fiscalCustomerName: (map['fiscalCustomerName'] ?? '').toString(),
      globalDiscountAmount:
          (map['globalDiscountAmount'] as num?)?.toDouble() ?? 0,
      editingId: map['editingId']?.toString(),
      editingCreatedAt: DateTime.tryParse(
        (map['editingCreatedAt'] ?? '').toString(),
      ),
      selectedCategories: selectedCategories.isNotEmpty
          ? selectedCategories
          : [
              if (selectedCategory != null && selectedCategory.isNotEmpty)
                selectedCategory,
            ],
      searchQuery: (map['searchQuery'] ?? '').toString(),
      ecfMode: map['ecfMode']?.toString(),
      ecfModeChosenByUser: map['ecfModeChosenByUser'] == true,
      ecfSequenceDueDate: map['ecfSequenceDueDate']?.toString(),
    );
  }
}

enum _DiscountType { percent, fixed }

class _TicketCompactItem extends ConsumerStatefulWidget {
  const _TicketCompactItem({
    required this.item,
    required this.money,
    required this.showCost,
    required this.outOfStock,
    required this.exempt,
    required this.onEditLine,
    required this.onChangePrice,
    required this.onEdit,
    required this.onRemove,
  });

  final CotizacionItem item;
  final String Function(double) money;
  final bool showCost;
  final bool outOfStock;
  final bool exempt;
  final VoidCallback onEditLine;
  final ValueChanged<double> onChangePrice;
  final VoidCallback? onEdit;
  final VoidCallback onRemove;

  @override
  ConsumerState<_TicketCompactItem> createState() => _TicketCompactItemState();
}

class _TicketCompactItemState extends ConsumerState<_TicketCompactItem> {
  @override
  Widget build(BuildContext context) {
    final phone = usesNativePhoneLayout(context);
    final item = widget.item;
    final editAction = widget.onEdit ?? widget.onEditLine;
    final measurementUnitsEnabled =
        ref
            .watch(companySettingsProvider)
            .valueOrNull
            ?.measurementUnitsEnabled ==
        true;
    final qtyText = formatQuantityForFeature(
      item.qty,
      unit: item.unitSnapshot,
      showMeasurementUnit: measurementUnitsEnabled,
      includeUnitForUnit: true,
    );

    return Material(
      color: Colors.white,
      borderRadius: BorderRadius.circular(phone ? 4 : 10),
      child: InkWell(
        borderRadius: BorderRadius.circular(phone ? 4 : 10),
        onTap: editAction,
        onDoubleTap: widget.onEditLine,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 1, vertical: 2),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              if (!phone) ...[
              ClipRRect(
                borderRadius: BorderRadius.circular(7),
                child: SizedBox(
                  width: 36,
                  height: 36,
                  child: (item.imageUrl ?? '').trim().isEmpty
                      ? Container(
                          color: const Color(0xFFF1F5F9),
                          alignment: Alignment.center,
                          child: Icon(
                            item.isExternal
                                ? Icons.edit_note_outlined
                                : Icons.inventory_2_outlined,
                            size: 17,
                            color: const Color(0xFF64748B),
                          ),
                        )
                      : ProductNetworkImage(
                          imageUrl: item.imageUrl!,
                          productId: item.productId,
                          productName: item.nombre,
                          originalUrl: item.imageUrl,
                          fit: BoxFit.contain,
                          loading: const ColoredBox(color: Color(0xFFF1F5F9)),
                          fallback: Container(
                            color: const Color(0xFFF1F5F9),
                            alignment: Alignment.center,
                            child: const Icon(
                              Icons.broken_image_outlined,
                              size: 16,
                              color: Color(0xFF94A3B8),
                            ),
                          ),
                        ),
                ),
              ),
              const SizedBox(width: 8),
              ],
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (widget.exempt)
                      Container(
                        margin: const EdgeInsets.only(bottom: 2),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 5,
                          vertical: 1.5,
                        ),
                        decoration: BoxDecoration(
                          color: const Color(0xFFE7F6EC),
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: const Text(
                          'EXENTO',
                          style: TextStyle(
                            color: Color(0xFF15803D),
                            fontSize: 8.5,
                            fontWeight: FontWeight.w800,
                            height: 1.1,
                            letterSpacing: 0.4,
                          ),
                        ),
                      ),
                    Text(
                      item.nombre,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.left,
                      style: const TextStyle(
                        color: Color(0xFF0F172A),
                        fontWeight: FontWeight.w600,
                        fontSize: 12,
                        height: 1.15,
                      ),
                    ),
                    const SizedBox(height: 1),
                    Row(
                      children: [
                        if (widget.outOfStock) ...[
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 4,
                              vertical: 1,
                            ),
                            decoration: BoxDecoration(
                              color: const Color(0xFFF1F5F9),
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: const Text(
                              'Sin stock',
                              style: TextStyle(
                                color: Color(0xFF111827),
                                fontSize: 8.5,
                                fontWeight: FontWeight.w500,
                                height: 1,
                              ),
                            ),
                          ),
                          const SizedBox(width: 5),
                        ],
                        Flexible(
                          child: Text(
                            '$qtyText x ${widget.money(item.unitPrice)}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 10.5,
                              color: Color(0xFF64748B),
                              fontWeight: FontWeight.w400,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 7),
              if (phone)
                Row(mainAxisSize: MainAxisSize.min, children: [
                  ConstrainedBox(constraints: const BoxConstraints(maxWidth: 100),
                    child: Text(widget.money(item.total), maxLines: 1,
                      overflow: TextOverflow.ellipsis, textAlign: TextAlign.right,
                      style: const TextStyle(color: AppColors.textPrimary,
                        fontSize: 12, fontWeight: FontWeight.w700))),
                  IconButton(
                    tooltip: 'Eliminar', padding: const EdgeInsets.all(10),
                    constraints: const BoxConstraints.tightFor(width: 44, height: 44),
                    icon: const ImageIcon(AssetImage('assets/image/billing/mobile_delete.png'),
                      color: AppColors.textSecondary, size: 22),
                    onPressed: widget.onRemove,
                  ),
                ])
              else
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text(
                    widget.money(item.total),
                    textAlign: TextAlign.right,
                    style: const TextStyle(
                      color: Color(0xFF0F172A),
                      fontWeight: FontWeight.w700,
                      fontSize: 12,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  SizedBox(
                    width: phone ? 92 : 68,
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: [
                        Container(
                          width: phone ? 44 : 30,
                          height: phone ? 44 : 30,
                          decoration: BoxDecoration(
                            color: const Color(0xFFF8FBFF),
                            borderRadius: BorderRadius.circular(phone ? 4 : 9),
                            border: Border.all(color: const Color(0xFFDDE7F3)),
                          ),
                          child: IconButton(
                            padding: EdgeInsets.zero,
                            tooltip: 'Editar',
                            iconSize: 16,
                            icon: phone
                              ? const ImageIcon(AssetImage('assets/image/billing/mobile_edit.png'), color: AppColors.textSecondary, size: 18)
                              : const Icon(Icons.edit_outlined, color: Color(0xFF334155)),
                            onPressed: editAction,
                          ),
                        ),
                        SizedBox(width: phone ? 4 : 6),
                        Container(
                          width: phone ? 44 : 30,
                          height: phone ? 44 : 30,
                          decoration: BoxDecoration(
                            color: const Color(0xFFF1F5F9),
                            borderRadius: BorderRadius.circular(phone ? 4 : 9),
                            border: Border.all(color: const Color(0xFFDDE7F3)),
                          ),
                          child: IconButton(
                            padding: EdgeInsets.zero,
                            tooltip: 'Eliminar',
                            iconSize: 16,
                            icon: phone
                              ? const ImageIcon(AssetImage('assets/image/billing/mobile_delete.png'), color: AppColors.textSecondary, size: 18)
                              : const Icon(Icons.delete_outline, color: Color(0xFF111827)),
                            onPressed: widget.onRemove,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
