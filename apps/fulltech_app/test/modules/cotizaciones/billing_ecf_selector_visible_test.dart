// Regresión: la pantalla de facturación debe mostrar el selector de
// comprobante electrónico en cuanto el servidor devuelve las capacidades.
//
// Antes este caso fallaba: `ecfCapabilitiesProvider` es `autoDispose` y la
// pantalla lo leía con `ref.read` sin suscribirse, así que se destruía antes de
// resolver. El carrito mostraba «Comprobante electrónico no disponible» y el
// cobro quedaba bloqueado aunque la empresa facturara electrónicamente.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:daleventa_pos/core/auth/auth_provider.dart';
import 'package:daleventa_pos/core/auth/auth_repository.dart';
import 'package:daleventa_pos/core/auth/auth_session_events.dart';
import 'package:daleventa_pos/core/auth/token_storage.dart';
import 'package:daleventa_pos/core/cache/local_json_cache.dart';
import 'package:daleventa_pos/core/errors/api_exception.dart';
import 'package:daleventa_pos/core/company/company_settings_model.dart';
import 'package:daleventa_pos/core/company/company_settings_repository.dart';
import 'package:daleventa_pos/core/models/user_model.dart';
import 'package:daleventa_pos/core/offline/offline_store.dart';
import 'package:daleventa_pos/core/theme/app_theme.dart';
import 'package:daleventa_pos/core/theme/app_colors.dart';
import 'package:daleventa_pos/core/widgets/branded_menu_button.dart';
import 'package:daleventa_pos/core/usage/client_telemetry_headers.dart';
import 'package:daleventa_pos/features/ecf/data/ecf_repository.dart';
import 'package:daleventa_pos/features/ecf/ecf_models.dart';
import 'package:daleventa_pos/features/price_lists/data/price_lists_repository.dart';
import 'package:daleventa_pos/modules/cotizaciones/cotizacion_models.dart';
import 'package:daleventa_pos/modules/cash/cash_models.dart';
import 'package:daleventa_pos/modules/cash/cash_repository.dart';
import 'package:daleventa_pos/modules/cotizaciones/cotizaciones_screen.dart';
import 'package:daleventa_pos/modules/cotizaciones/data/open_sales_tickets_repository.dart';
import 'package:daleventa_pos/modules/cotizaciones/ai/data/repositories/business_rules_repository.dart';
import 'package:daleventa_pos/modules/manual_interno/company_manual_models.dart';
import 'package:daleventa_pos/modules/manual_interno/company_manual_repository.dart';
import 'package:daleventa_pos/modules/cotizaciones/presentation/widgets/sales_catalog_command_bar.dart';
import 'package:daleventa_pos/modules/cotizaciones/presentation/widgets/sales_client_selector.dart';
import 'package:daleventa_pos/modules/cotizaciones/presentation/widgets/sales_detail_header.dart';
import 'package:daleventa_pos/modules/cotizaciones/presentation/widgets/sales_detail_shortcut.dart';
import 'package:daleventa_pos/modules/cotizaciones/presentation/widgets/mobile_sales_controls.dart';
import 'package:daleventa_pos/core/ai_assistant/presentation/widgets/ai_assistant_sheet.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:daleventa_pos/modules/ventas/ecf_pos_fiscal.dart';
import 'package:daleventa_pos/modules/ventas/ecf_pos_fiscal_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const _productId = '11111111-1111-4111-8111-111111111111';
final _capture = GlobalKey();

class _MemoryStorage extends TokenStorage {
  @override
  Future<UserModel?> getUserSnapshot() async => null;
  @override
  Future<String?> getAccessToken() async => 'test-token';
  @override
  Future<String?> getRefreshToken() async => null;
  @override
  Future<void> clearTokens() async {}
}

class _Auth extends AuthController {
  _Auth(super.ref) {
    state = AuthState(
      initialized: true,
      isAuthenticated: true,
      user: UserModel(
        id: 'selector-test-user',
        email: 'selector@example.test',
        nombreCompleto: 'Prueba',
        telefono: '',
        role: 'ADMIN',
        companyId: 'selector-test-company',
      ),
    );
  }
}

class _Catalog implements HttpClientAdapter {
  _Catalog({this.productCount = 1, this.requests});
  final int productCount;
  final List<RequestOptions>? requests;
  @override
  Future<ResponseBody> fetch(
    RequestOptions request,
    Stream<Uint8List>? stream,
    Future<void>? cancel,
  ) async {
    requests?.add(request);
    return ResponseBody.fromString(
      jsonEncode({
        'items': List.generate(
          productCount,
          (index) => {
            'id': index == 0 ? _productId : 'product-$index',
            'nombre': 'Cable de prueba',
            'precio': 900,
            'costo': 400,
            'categoria': 'Prueba',
            'trackInventory': false,
          },
        ),
        'total': productCount,
        'page': 1,
        'hasMore': false,
      }),
      200,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

class _PriceLists extends PriceListsRepository {
  _PriceLists(super.dio);
  @override
  Future<List<PriceListModel>> fetchPriceLists() async => const [];
}

class _DelayedTicketClose extends OpenSalesTicketsRepository {
  _DelayedTicketClose() : super(dio: Dio());
  final response = Completer<Map<String, dynamic>?>();
  static const active = 'shared-dialog-ticket';
  bool waiting = false;
  bool requested = false;
  Map<String, dynamic>? closed;
  @override
  Future<Map<String, dynamic>?> fetch() async {
    if (closed != null) return closed;
    if (waiting) {
      requested = true;
      return response.future;
    }
    return {'companyId': 'selector-test-company', 'activeId': active, 'tickets': [{
      'id': active, 'companyId': 'selector-test-company', 'title': 'Shared account',
      'updatedAt': DateTime.now().toUtc().toIso8601String(),
      'items': _quotation.items.map((item) => {...item.toMap(), 'nombre': 'Remote shared product'}).toList(),
    }]};
  }
  @override
  Future<Map<String, dynamic>?> merge({required String? activeId,
    required List<Map<String, dynamic>> tickets}) {
    return Future.value(null);
  }
  void settleRemotely() {
    final stamp = DateTime.now().toUtc().toIso8601String();
    closed = {'companyId': 'selector-test-company', 'activeId': null,
      'tickets': [{'id': active, 'companyId': 'selector-test-company',
        'updatedAt': stamp, 'deletedAt': stamp, 'closedBySale': true}]};
    response.complete(closed);
  }
}

class _EmptyManual implements CompanyManualRepository {
  @override
  Future<List<CompanyManualEntry>> listEntries({CompanyManualEntryKind? kind,
    CompanyManualAudience? audience, String? moduleKey, bool includeHidden = false}) async => [];
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _OpenCash implements CashRepository {
  _OpenCash({this.open = true, this.gate, this.load});
  final bool open;
  final CashGateState? gate;
  final Future<CashGateState> Function()? load;
  @override
  Future<CashGateState> state() async => load != null ? await load!() : gate ?? CashGateState(
    businessDate: '2026-11-21', canOperate: true,
    activeSession: !open ? null : ActiveCashSession(userId: 'selector-test-user',
      shiftId: 'local-test-shift', openedAt: DateTime.now().toUtc().subtract(const Duration(hours: 1)),
      status: 'OPEN', userName: 'Prueba', businessDate: '2026-11-21'),
  );

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Capacidades con E31, E32 y la excepción de venta normal habilitada.
EcfCapabilities _capabilities({bool ready = true, bool allowNormal = true}) => EcfCapabilities(
  enabled: true,
  posReady: ready,
  posAvailableTypes: ['E31', 'E32'],
  environment: 'SANDBOX',
  certificationStatus: 'PRODUCTION_READY',
  productionEnabled: false,
  allowedTypes: ['E31', 'E32'],
  emissionPathAvailable: false,
  allowSalesWithoutEcf: allowNormal,
  documentTypes: [
    EcfDocumentTypeCapability(
      documentType: 'E31',
      contractStatus: 'ACTIVE',
      contractAllowsEmission: true,
      allowedForCompany: true,
      allocatable: true,
    ),
    EcfDocumentTypeCapability(
      documentType: 'E32',
      contractStatus: 'ACTIVE',
      contractAllowsEmission: true,
      allowedForCompany: true,
      allocatable: true,
    ),
  ],
);

final _quotation = CotizacionModel(
  id: '',
  createdAt: DateTime(2026, 11, 10),
  customerId: null,
  customerName: 'Sin cliente',
  customerPhone: '',
  note: '',
  includeItbis: false,
  itbisRate: 0,
  items: [
    CotizacionItem(
      productId: _productId,
      nombre: 'Cable de prueba',
      imageUrl: null,
      unitPrice: 900,
      originalUnitPrice: 900,
      qty: 1,
    ),
  ],
);

Future<void> _pumpScreen(
  WidgetTester tester, {
  bool ready = true,
  bool quotationEditor = true,
  Size viewport = const Size(1280, 900),
  int productCount = 1,
  bool cashOpen = true,
  bool allowNormal = true,
  CashGateState? cashGate,
  List<RequestOptions>? requests,
  Future<CashGateState> Function()? loadCash,
  OpenSalesTicketsRepository? ticketsRepository,
  CotizacionModel? quotation,
}) async {
  tester.view.physicalSize = viewport;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

  final dio = Dio(BaseOptions(baseUrl: 'https://billing.example.test'));
  dio.httpClientAdapter = _Catalog(productCount: productCount, requests: requests);
  final container = ProviderContainer(
    overrides: [
      dioProvider.overrideWithValue(dio),
      if (ticketsRepository != null)
        openSalesTicketsRepositoryProvider.overrideWithValue(ticketsRepository),
      businessRulesRepositoryProvider.overrideWithValue(BusinessRulesRepository(_EmptyManual())),
      cashRepositoryProvider.overrideWithValue(_OpenCash(open: cashOpen, gate: cashGate, load: loadCash)),
      tokenStorageProvider.overrideWithValue(_MemoryStorage()),
      authSessionEventsProvider.overrideWith((_) => AuthSessionEvents()),
      authStateProvider.overrideWith(_Auth.new),
      companySettingsProvider.overrideWith(
        (_) async => CompanySettings.empty().copyWith(ecfEnabled: true),
      ),
      priceListsRepositoryProvider.overrideWithValue(_PriceLists(dio)),
      // Se resuelve de forma asíncrona, como la llamada real al backend.
      ecfCapabilitiesProvider.overrideWith(
        (_) async => _capabilities(ready: ready, allowNormal: allowNormal),
      ),
    ],
  );
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: RepaintBoundary(
        key: _capture,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: AppTheme.light,
          home: CotizacionesScreen(
            initialQuotation: quotation ?? _quotation,
            returnSavedQuotation: quotationEditor,
          ),
        ),
      ),
    ),
  );
  for (var i = 0; i < 12; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
    container.dispose();
    dio.close(force: true);
  });
}

Future<void> _savePhonePreview(WidgetTester tester, String name) async {
  final output = Platform.environment['FULLPOS_MOBILE_VISUAL_QA'];
  if (output == null) return;
  await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
  await tester.pump();
  final boundary = _capture.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  await tester.runAsync(() async {
    final picture = await boundary.toImage();
    final bytes = await picture.toByteData(format: ui.ImageByteFormat.png);
    await Directory(output).create(recursive: true);
    await File('$output/$name-${defaultTargetPlatform.name}.png').writeAsBytes(bytes!.buffer.asUint8List());
    picture.dispose();
  });
}

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    PackageInfo.setMockInitialValues(
      appName: 'Test',
      packageName: 'example.test',
      version: '1',
      buildNumber: '1',
      buildSignature: '',
    );
    await ClientTelemetryHeaders.instance.headers();
    final loader = FontLoader('Manrope')
      ..addFont(rootBundle.load('assets/fonts/manrope/Manrope-Regular.ttf'))
      ..addFont(rootBundle.load('assets/fonts/manrope/Manrope-Bold.ttf'));
    await loader.load();
    await (FontLoader(
      'MaterialIcons',
    )..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'))).load();
  });

  test('una respuesta antigua no da por preparada a la empresa', () {
    final caps = EcfCapabilities.fromJson({'enabled': true});
    expect(caps.posReady, isFalse);
    expect(caps.posAvailableTypes, isEmpty);
  });

  testWidgets(
    'native phone header, actions and tickets preserve separate carts',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      await _pumpScreen(
        tester,
        viewport: const Size(390, 844),
        quotationEditor: false,
      );
      expect(find.byKey(const ValueKey('phone-sales-header')), findsNothing);
      expect(find.text('Comprobante'), findsNothing);
      expect(find.byType(MobileSalesProductCard), findsOneWidget);
      Future<void> openActions() async {
        await tester.tap(find.byType(MobileSalesEdgeHint));
        for (var i = 0; i < 6; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
      }
      Future<void> openTickets() async {
        await openActions();
        await tester.tap(find.text('Tickets'));
        await tester.pumpAndSettle();
      }
      expect(find.byType(BrandedMenuButton), findsOneWidget);
      expect(find.byTooltip('Venta rápida'), findsOneWidget);
      expect(find.byType(MobileQuickSaleIcon), findsOneWidget);
      expect(find.text('Turno abierto'), findsOneWidget);
      expect(find.byTooltip('Escanear producto'), findsNothing);
      await tester.tap(find.byTooltip('Estado del turno'));
      await tester.pumpAndSettle();
      expect(find.text('Cerrar turno'), findsOneWidget);
      expect(find.text('Registrar entrada'), findsOneWidget);
      expect(find.text('Abrir turno'), findsNothing);
      await tester.tapAt(const Offset(4, 400));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Abrir menú principal'));
      await tester.pumpAndSettle();
      final drawerRect = tester.getRect(find.byType(Drawer));
      expect(drawerRect.width, closeTo(390 * 0.75, 1));
      final footerRect = tester.getRect(find.byKey(const ValueKey('phone-drawer-account-footer')));
      expect(footerRect.left, drawerRect.left);
      expect(footerRect.right, drawerRect.right);
      expect(find.text('Turno'), findsNothing);
      await tester.tapAt(const Offset(389, 400));
      await tester.pumpAndSettle();
      await _savePhonePreview(tester, 'half-main');
      expect(find.byTooltip('Tickets'), findsNothing);
      final search = find.byKey(const ValueKey('phone-catalog-search'));
      final category = find.byKey(const ValueKey('phone-catalog-category'));
      expect(tester.getSize(search).height, 36);
      expect(tester.getSize(category).height, 36);
      final searchIcon = find.descendant(of: search, matching: find.byType(ImageIcon));
      expect(tester.getSize(searchIcon), const Size(16, 16));
      expect(find.descendant(of: search, matching: category), findsNothing);
      expect(tester.getCenter(search).dy, closeTo(tester.getCenter(category).dy, 2));
      expect(tester.getSize(category).height, 36);
      await openTickets();
      await tester.pumpAndSettle();
      expect(find.text('Ticket 1'), findsOneWidget);
      expect(find.textContaining('1 artículos'), findsOneWidget);
      await tester.tap(find.text('Nuevo ticket'));
      await tester.pumpAndSettle();
      await openTickets();
      await tester.pumpAndSettle();
      expect(find.text('Ticket 2'), findsOneWidget);
      expect(find.textContaining('0 artículos ·'), findsOneWidget);
      await tester.tap(find.text('Ticket 1'));
      await tester.pumpAndSettle();
      await openTickets();
      await tester.pumpAndSettle();
      expect(find.textContaining('1 artículos'), findsOneWidget);
      await tester.tap(find.byTooltip('Cerrar tickets'));
      await tester.pumpAndSettle();
      await openActions();
      expect(find.byType(MobileSalesActionRow), findsNWidgets(4));
      expect(find.text('Venta rápida'), findsNothing);
      expect(find.text('Escanear producto'), findsOneWidget);
      expect(find.byKey(const ValueKey('phone-sale-details')), findsOneWidget);
      final panel = tester.getRect(find.byKey(const ValueKey('phone-sale-details')));
      expect(panel.width, closeTo(390 * 0.75 - 32, 1));
      await _savePhonePreview(tester, 'half-actions');
      expect(find.text('Datos de la venta'), findsNothing);
      expect(find.text('Herramientas'), findsNothing);
      expect(find.text('Cliente general'), findsOneWidget);
      expect(find.text('Comprobante'), findsOneWidget);
      expect(find.text('Lista de precios'), findsNothing);
      await tester.tap(find.text('Normal'));
      await tester.pump(const Duration(milliseconds: 250));
      await tester.tap(find.text(EcfPosFiscalMode.e32.label));
      await tester.pump(const Duration(milliseconds: 250));
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.text(EcfPosFiscalMode.e32.label), findsOneWidget,
        reason: tester.widgetList<Text>(find.byType(Text)).map((text) => text.data).join(' | '));
      await tester.tap(find.byTooltip('Cerrar'));
      await tester.pumpAndSettle();
      await openActions();
      expect(find.text(EcfPosFiscalMode.e32.label), findsOneWidget);
      expect(find.text('Nuevo ticket'), findsNothing);
      expect(find.byTooltip('Asistente IA'), findsOneWidget);
      expect(find.text('Cobro rápido'), findsNothing);
      final tools = find.byType(MobileSalesFloatingTools);
      final assistant = tester.getSize(find.byTooltip('Asistente IA'));
      final calculator = tester.getSize(find.byTooltip('Abrir calculadora'));
      expect(tools, findsOneWidget);
      expect(assistant, calculator);
      expect(assistant.width, 64);
      await tester.tap(find.byTooltip('Asistente IA'));
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(find.byType(GlobalAiChatSheet), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
    variant: TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.iOS,
    }),
  );

  testWidgets(
    'phone catalog keeps search visible without sale selectors while scrolling',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      await _pumpScreen(
        tester,
        viewport: const Size(390, 844),
        productCount: 24,
      );
      final header = find.byKey(const ValueKey('phone-sales-header'));
      final footer = find.byKey(const ValueKey('phone-checkout-footer'));
      expect(header, findsNothing);
      expect(find.text('Comprobante'), findsNothing);
      expect(find.byType(MobileSalesEdgeHint), findsOneWidget);
      tester.view.systemGestureInsets = const FakeViewPadding(right: 24);
      addTearDown(tester.view.resetSystemGestureInsets);
      await tester.pump();
      final hintRect = tester.getRect(find.byType(MobileSalesEdgeHint));
      expect(hintRect.right, 390);
      expect(find.byTooltip('Editar'), findsNothing);
      expect(tester.getTopLeft(find.byKey(const ValueKey('phone-cart-count'))).dx, 8);
      expect(tester.getCenter(find.byKey(const ValueKey('phone-cart-drag-indicator'))).dx, 195);
      final footerRect = tester.getRect(footer);
      expect(footerRect.left, 0);
      expect(footerRect.right, 390);
      await tester.drag(find.byType(GridView), const Offset(0, -300));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('phone-sales-header-collapsed')),
        findsNothing,
      );
      expect(find.byType(GridView), findsOneWidget);
      expect(
        find.widgetWithText(TextField, 'Buscar productos...'),
        findsOneWidget,
      );
      expect(tester.getRect(footer), footerRect);
      await tester.drag(find.byType(GridView), const Offset(0, 180));
      await tester.pumpAndSettle();
      expect(header, findsNothing);
      expect(find.text('Comprobante'), findsNothing);
      expect(tester.getRect(footer), footerRect);
      expect(tester.takeException(), isNull);
    },
    variant: TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.iOS,
    }),
  );

  for (final phone in [false, true]) {
    testWidgets('unsupported fiscal quantity stays editable before payment (${phone ? 'phone' : 'desktop'})', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final requests = <RequestOptions>[];
      try {
        if (phone) debugDefaultTargetPlatformOverride = TargetPlatform.android;
        await _pumpScreen(tester, quotationEditor: false, requests: requests, allowNormal: false,
          viewport: phone ? const Size(390, 844) : const Size(1280, 900),
          quotation: _quotation.copyWith(items: [
            _quotation.items.single.copyWith(qty: 1.234, unitPrecisionSnapshot: 3),
          ]));
        await tester.tap(find.text('Cobrar'));
        for (var i = 0; i < 8; i++) { await tester.pump(const Duration(milliseconds: 100)); }
        expect(find.text('Revisa la cantidad'), findsOneWidget);
        expect(find.textContaining('hasta dos decimales'), findsOneWidget);
        expect(find.text('Cobrar y facturar'), findsNothing);
        expect(requests.where((r) => r.method == 'POST' && r.path == '/sales'), isEmpty);
        expect(tester.widget<SalesNoticeToast>(find.byType(SalesNoticeToast)).accent, AppColors.warning);
        await _savePhonePreview(tester, phone ? 'fiscal-quantity-phone' : 'fiscal-quantity-desktop');
        expect(tester.takeException(), isNull);
      } finally { debugDefaultTargetPlatformOverride = null; }
    });
  }

  testWidgets('checkout ignores double taps and can reopen after a cash check fails', (tester) async {
    SharedPreferences.setMockInitialValues({});
    var delayed = false;
    var cashChecks = 0;
    final check = Completer<CashGateState>();
    final gate = await _OpenCash().state();
    await _pumpScreen(tester, quotationEditor: false, loadCash: () async {
      if (!delayed) return gate;
      cashChecks++;
      return check.future;
    });
    delayed = true;
    await tester.tap(find.text('Cobrar'));
    for (var i = 0; i < 12; i++) { await tester.pump(const Duration(milliseconds: 100)); }
    await tester.tap(find.text('Cobrar'));
    await tester.pump();
    expect(cashChecks, 1);
    check.completeError(ApiException('No se pudo consultar el turno.'));
    for (var i = 0; i < 12; i++) { await tester.pump(const Duration(milliseconds: 100)); }
    expect(find.text('No se pudo consultar el turno.'), findsOneWidget);
    expect(tester.widget<SalesNoticeToast>(find.byType(SalesNoticeToast)).accent, AppColors.warning);
    await _savePhonePreview(tester, 'checkout-warning');
    expect(find.text('Cobrar y facturar'), findsNothing);
    delayed = false;
    await tester.tap(find.text('Cobrar'));
    for (var i = 0; i < 12; i++) { await tester.pump(const Duration(milliseconds: 100)); }
    expect(find.text('Cobrar y facturar'), findsOneWidget);
    await tester.tap(find.text('Cancelar'));
    // The error toast animates while visible; wait for the dialog transition,
    // rather than requiring every animation in the sales screen to stop.
    for (var i = 0; i < 12; i++) { await tester.pump(const Duration(milliseconds: 100)); }
    expect(find.text('Cobrar y facturar'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('remote paid ticket cannot replace an editor during payment; cancel refreshes it', (tester) async {
    SharedPreferences.setMockInitialValues({});
    sqfliteFfiInit();
    final previousFactory = databaseFactoryOrNull;
    // Keep this widget fixture's SQLite work on the same event loop as its
    // fake clock. The isolate-backed factory can leave a mutex timer pending
    // while real I/O is still finishing after the widget assertions pass.
    databaseFactory = databaseFactoryFfiNoIsolate;
    late Directory isolated;
    late String previous;
    await tester.runAsync(() async {
      await OfflineStore.instance.closeForTesting();
      previous = await getDatabasesPath();
      isolated = await Directory.systemTemp.createTemp('fullpos-checkout-widget-');
      await databaseFactory.setDatabasesPath(isolated.path);
      await OfflineStore.instance.readCacheEntry('warmup');
    });
    addTearDown(() async {
      await OfflineStore.instance.closeForTesting();
      // Other screen caches may open databases in this same owned temporary
      // directory. Close those handles before removing the fixture directory.
      await for (final file in isolated.list()) {
        if (file is File && file.path.endsWith('.db')) {
          final database = await databaseFactory.openDatabase(file.path);
          await database.close();
        }
      }
      await databaseFactory.setDatabasesPath(previous);
      // This integration-style fixture must not enable real SQLite I/O in
      // later widget tests, whose async callbacks use Flutter's fake clock.
      databaseFactoryOrNull = previousFactory;
      await isolated.delete(recursive: true);
    });
    final tickets = _DelayedTicketClose();
    await _pumpScreen(tester, quotationEditor: false, ticketsRepository: tickets);
    await tester.pump();
    expect(find.text('Remote shared product'), findsOneWidget);
    tickets.waiting = true;
    await tester.pump(const Duration(minutes: 2));
    await tester.pump();
    expect(tickets.requested, isTrue);
    await tester.tap(find.text('Cobrar'));
    for (var i = 0; i < 12; i++) { await tester.pump(const Duration(milliseconds: 100)); }
    expect(find.text('Cobrar y facturar'), findsOneWidget);
    tickets.settleRemotely();
    for (var i = 0; i < 12; i++) { await tester.pump(const Duration(milliseconds: 100)); }
    expect(find.text('Cobrar y facturar'), findsOneWidget);
    expect(find.text('Remote shared product'), findsOneWidget);
    await tester.tap(find.text('Cancelar'));
    for (var i = 0; i < 12; i++) { await tester.pump(const Duration(milliseconds: 100)); }
    expect(find.text('Cobrar y facturar'), findsNothing);
    // The paid cart is no longer chargeable after the dialog releases its identity.
    await tester.tap(find.text('Cobrar'));
    for (var i = 0; i < 12; i++) { await tester.pump(const Duration(milliseconds: 100)); }
    expect(find.text('Cobrar y facturar'), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    // A read queued behind the final draft write is a completion barrier;
    // verify its tombstone instead of guessing an I/O delay.
    final persisted = await tester.runAsync(() => LocalJsonCache().readMap(
      'cotizaciones:editorDraft:company:selector-test-company',
    ));
    final rows = (persisted?['tickets'] as List? ?? const []).whereType<Map>();
    expect(rows.any((row) => row['id'] == _DelayedTicketClose.active &&
      row['deletedAt'] != null), isTrue);
  });

  testWidgets('expired open shift never opens payment or submits a sale', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final phone = defaultTargetPlatform == TargetPlatform.android || defaultTargetPlatform == TargetPlatform.iOS;
    final requests = <RequestOptions>[];
    await _pumpScreen(tester,
      viewport: phone ? const Size(390, 844) : const Size(1280, 900),
      quotationEditor: false, requests: requests,
      cashGate: CashGateState(businessDate: '2026-11-27', canOperate: false,
        staleBusinessDate: true, requiresClosure: true,
        activeSession: ActiveCashSession(userId: 'selector-test-user', shiftId: 'old-shift',
          status: 'OPEN', userName: 'Prueba', openedAt: DateTime.utc(2026, 11, 20), businessDate: '2026-11-20')),
    );
    await tester.tap(find.text('Cobrar'));
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.text('Cierra el turno vencido y abre uno nuevo antes de cobrar.'), findsOneWidget);
    expect(find.text('Cobrar y facturar'), findsNothing);
    expect(requests.where((r) => r.method == 'POST'), isEmpty);
    expect(tester.takeException(), isNull);
    await _savePhonePreview(tester, 'stale-shift-checkout-blocked');
  }, variant: TargetPlatformVariant({TargetPlatform.windows, TargetPlatform.android, TargetPlatform.iOS}));

  testWidgets(
    'phone quick checkout shows general customer without requiring selection',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      await _pumpScreen(tester, viewport: const Size(390, 844), quotationEditor: false);
      await tester.tap(find.text('Cobrar'));
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(find.byKey(const ValueKey('phone-checkout-sale-summary')), findsOneWidget,
        reason: tester.widgetList<Text>(find.byType(Text)).map((text) => text.data).join(' | '));
      expect(find.text('Cliente general'), findsOneWidget);
      expect(find.descendant(of: find.byType(Dialog), matching: find.text('Comprobante')), findsNothing);
      final confirm = find.widgetWithText(FilledButton, 'Cobrar y facturar');
      expect(tester.widget<FilledButton>(confirm).onPressed, isNotNull);
      expect(find.descendant(of: find.byType(Dialog), matching: find.byType(EcfPosFiscalSelector)), findsNothing);
      await _savePhonePreview(tester, 'pos-square-checkout');
      expect(tester.takeException(), isNull);
      // Cancel only: this test never confirms or posts a sale.
      await tester.tap(find.text('Cancelar'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('phone-checkout-sale-summary')), findsNothing);
    },
    variant: TargetPlatformVariant({TargetPlatform.android, TargetPlatform.iOS}),
  );

  testWidgets(
    'phone turn menu reuses open and close options without duplicate drawer group',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      await _pumpScreen(tester, viewport: const Size(390, 844), cashOpen: false);
      expect(find.text('Turno cerrado'), findsOneWidget);
      await tester.tap(find.byTooltip('Estado del turno'));
      await tester.pumpAndSettle();
      expect(find.text('Abrir turno'), findsOneWidget);
      expect(find.text('Cerrar turno'), findsNothing);
      // Dismiss: never execute a cash operation in this layout test.
      await tester.tapAt(const Offset(4, 800));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Abrir menú principal'));
      await tester.pumpAndSettle();
      expect(find.text('Turno'), findsNothing);
      expect(tester.takeException(), isNull);
    },
    variant: TargetPlatformVariant({TargetPlatform.android, TargetPlatform.iOS}),
  );

  testWidgets(
    'narrow Windows keeps the original controls',
    (tester) async {
      await _pumpScreen(tester, viewport: const Size(390, 844));
      expect(find.byKey(const ValueKey('phone-sales-header')), findsNothing);
      expect(find.byTooltip('Tickets'), findsNothing);
      expect(find.byType(MobileSalesProductCard), findsNothing);
      expect(tester.takeException(), isNull);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );

  testWidgets('phone line editor remains usable with keyboard and square controls', (tester) async {
    SharedPreferences.setMockInitialValues({});
    await _pumpScreen(tester, viewport: const Size(390, 844));
    final lineName = find.text('Cable de prueba').last;
    await tester.ensureVisible(lineName);
    await tester.pumpAndSettle();
    await tester.tap(lineName);
    // The row supports both tap and double-tap; let the gesture recognizer
    // resolve its double-tap window before expecting the editor route.
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    final dialog = find.byType(Dialog);
    expect(dialog, findsOneWidget, reason: tester.allWidgets.map((w) => w.runtimeType.toString())
      .where((name) => name.contains('Dialog') || name.contains('Entry') || name.contains('Edit')).toSet().join(', '));
    final shape = tester.widget<Dialog>(dialog).shape! as RoundedRectangleBorder;
    expect(shape.borderRadius, BorderRadius.circular(1));
    await _savePhonePreview(tester, 'pos-square-item-discount');
    final fields = find.descendant(of: dialog, matching: find.byType(TextField));
    await tester.tap(fields.first);
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    addTearDown(tester.view.resetViewInsets);
    await tester.pumpAndSettle();
    await tester.ensureVisible(fields.first);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.byType(MobileSalesLineEditorContent), findsOneWidget);
    await tester.tap(find.descendant(of: dialog, matching: find.byTooltip('Cerrar')));
    await tester.pumpAndSettle();
    expect(dialog, findsNothing);
  }, variant: TargetPlatformVariant({TargetPlatform.android, TargetPlatform.iOS}));

  testWidgets(
    'una empresa nueva no muestra el selector ni el aviso de numeración',
    (tester) async {
      await _pumpScreen(tester, ready: false);
      expect(find.text('COMPROBANTE ELECTRÓNICO'), findsNothing);
      expect(
        find.textContaining('Comprobante electrónico no disponible'),
        findsNothing,
      );
    },
  );

  testWidgets('discount dialog cancels safely and checkout keeps the detail selection', (tester) async {
    SharedPreferences.setMockInitialValues({});
    await _pumpScreen(tester, quotationEditor: false);
    final originalMode = tester.widget<EcfPosFiscalSelector>(find.byType(EcfPosFiscalSelector)).selected;
    final collect = find.widgetWithText(FilledButton, 'Cobrar');
    final discountGesture = find.ancestor(of: collect, matching: find.byWidgetPredicate((w) => w is GestureDetector && w.onDoubleTap != null)).first;
    tester.widget<GestureDetector>(discountGesture).onDoubleTap!();
    for (var i = 0; i < 12; i++) { await tester.pump(const Duration(milliseconds: 100)); }
    expect(find.text('Descuento general'), findsOneWidget);
    final applyDiscount = find.widgetWithText(FilledButton, 'Aplicar descuento');
    final applyWidget = tester.widget<FilledButton>(applyDiscount);
    final shape = (applyWidget.style?.shape ?? FilledButtonTheme.of(tester.element(applyDiscount)).style!.shape)!.resolve({}) as RoundedRectangleBorder;
    expect(shape.borderRadius, BorderRadius.circular(1));
    expect(tester.getSize(applyDiscount).height, 44);
    expect(tester.getSize(find.byWidgetPredicate((w) => w is SegmentedButton)).height, 44);
    expect(tester.getSize(find.descendant(of: find.byType(Dialog), matching: find.byType(TextField))).height, 44);
    await _savePhonePreview(tester, 'pos-square-general-discount');
    await tester.tap(find.byTooltip('Cerrar').last);
    for (var i = 0; i < 12; i++) { await tester.pump(const Duration(milliseconds: 100)); }
    await tester.tap(collect);
    for (var i = 0; i < 12; i++) { await tester.pump(const Duration(milliseconds: 100)); }
    expect(find.byType(Dialog), findsOneWidget);
    expect(find.descendant(of: find.byType(Dialog), matching: find.byType(EcfPosFiscalSelector)), findsNothing);
    await _savePhonePreview(tester, 'pos-square-desktop-checkout');
    await tester.tap(find.text('Cancelar'));
    for (var i = 0; i < 12; i++) { await tester.pump(const Duration(milliseconds: 100)); }
    expect(tester.widget<EcfPosFiscalSelector>(find.byType(EcfPosFiscalSelector)).selected, originalMode);
    expect(tester.takeException(), isNull);
  });

  testWidgets('muestra el selector cuando el servidor devuelve capacidades', (
    tester,
  ) async {
    await _pumpScreen(tester);

    // La integración de ramas debe conservar la interfaz aprobada en la
    // pantalla real, además del selector fiscal. Probar solo los componentes
    // por separado no detecta que el POS haya dejado de utilizarlos.
    expect(find.byType(SalesCatalogCommandBar), findsOneWidget);
    expect(find.byType(SalesDetailHeader), findsOneWidget);
    expect(find.byType(SalesClientSelector), findsOneWidget);
    expect(find.byType(SalesDetailShortcut), findsNWidgets(2));

    expect(
      find.byType(EcfPosFiscalSelector).hitTestable(),
      findsOneWidget,
      reason: 'el selector debe estar visible en el carrito',
    );
    expect(
      tester
          .widget<EcfPosFiscalSelector>(find.byType(EcfPosFiscalSelector))
          .modes,
      containsAll([EcfPosFiscalMode.e31, EcfPosFiscalMode.e32]),
    );
    expect(
      find.textContaining('Comprobante electrónico no disponible'),
      findsNothing,
      reason: 'las capacidades llegaron: no debe avisarse de que no hay tipos',
    );
  });
  testWidgets(
    'Normal defaults on a new ticket after an explicit electronic selection',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      await _pumpScreen(tester, quotationEditor: false);
      EcfPosFiscalSelector selector() => tester.widget<EcfPosFiscalSelector>(
        find.byType(EcfPosFiscalSelector).first,
      );
      expect(selector().selected, EcfPosFiscalMode.normal);
      selector().onSelected(EcfPosFiscalMode.e32);
      await tester.pump();
      expect(selector().selected, EcfPosFiscalMode.e32);
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.sendKeyEvent(LogicalKeyboardKey.f5);
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(selector().selected, EcfPosFiscalMode.normal);
      expect(tester.takeException(), isNull);
      final output = Platform.environment['FULLPOS_ECF_NORMAL_QA'];
      if (output != null) {
        final boundary =
            _capture.currentContext!.findRenderObject()!
                as RenderRepaintBoundary;
        await tester.runAsync(() async {
          final picture = await boundary.toImage();
          final bytes = await picture.toByteData(
            format: ui.ImageByteFormat.png,
          );
          await Directory(output).create(recursive: true);
          await File(
            '$output/normal-new-ticket-1280.png',
          ).writeAsBytes(bytes!.buffer.asUint8List());
          picture.dispose();
        });
      }
      debugDefaultTargetPlatformOverride = null;
    },
  );
}
