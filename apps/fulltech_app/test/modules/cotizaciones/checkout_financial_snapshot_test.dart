import 'dart:async';
import 'package:daleventa_pos/modules/cash/cash_models.dart';
import 'package:daleventa_pos/modules/cash/cash_repository.dart';
import 'package:daleventa_pos/core/tax/product_tax_options_provider.dart';
import 'dart:convert';

import 'package:daleventa_pos/core/auth/auth_provider.dart';
import 'package:daleventa_pos/core/auth/auth_repository.dart';
import 'package:daleventa_pos/core/auth/auth_interceptor.dart';
import 'package:daleventa_pos/core/auth/auth_session_events.dart';
import 'package:daleventa_pos/core/auth/token_storage.dart';
import 'package:daleventa_pos/core/company/company_settings_model.dart';
import 'package:daleventa_pos/core/company/company_settings_repository.dart';
import 'package:daleventa_pos/core/models/user_model.dart';
import 'package:daleventa_pos/core/theme/app_theme.dart';
import 'package:daleventa_pos/core/usage/client_telemetry_headers.dart';
import 'package:daleventa_pos/core/widgets/responsive_shell.dart';
import 'package:daleventa_pos/core/tax/product_tax_preview_calculator.dart';
import 'package:daleventa_pos/features/price_lists/data/price_lists_repository.dart';
import 'package:daleventa_pos/modules/cotizaciones/cotizacion_models.dart';
import 'package:daleventa_pos/modules/cotizaciones/cotizaciones_screen.dart';
import 'package:daleventa_pos/modules/cotizaciones/data/billing_ticket_sync.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:package_info_plus/package_info_plus.dart';

const _productId = '11111111-1111-4111-8111-111111111111';

class _MemoryStorage extends TokenStorage {
  int clears = 0;
  bool hasAccessToken = true;
  @override
  Future<UserModel?> getUserSnapshot() async => null;
  @override
  Future<String?> getAccessToken() async =>
      hasAccessToken ? 'expired-test-token' : null;
  @override
  Future<String?> getRefreshToken() async => null;
  @override
  Future<void> clearTokens() async {
    clears++;
    hasAccessToken = false;
  }
}

class _Responses implements HttpClientAdapter {
  _Responses(this.expiredSession);
  final bool expiredSession;
  Map<String, dynamic> tickets = {'activeId': null, 'tickets': <dynamic>[]};
  int ticketReads = 0;
  int ticketWrites = 0;
  @override
  Future<ResponseBody> fetch(
    RequestOptions request,
    Stream<Uint8List>? stream,
    Future<void>? cancel,
  ) async {
    if (request.path.contains('open-tickets')) {
      if (request.method == 'GET') {
        ticketReads++;
      } else {
        ticketWrites++;
        tickets = mergeBillingDraftSnapshots(
          remote: tickets,
          local: Map<String, dynamic>.from(request.data as Map),
        );
      }
      return ResponseBody.fromString(
        jsonEncode(tickets),
        200,
        headers: {
          Headers.contentTypeHeader: [Headers.jsonContentType],
        },
      );
    }
    final expired = expiredSession && request.path.contains('resolve');
    return ResponseBody.fromString(
      jsonEncode(
        expired
            ? {'message': 'Unauthorized'}
            : {
                'items': [
                  {
                    'id': _productId,
                    'nombre': 'Cable de prueba',
                    'precio': 100,
                    'costo': 40,
                    'categoria': 'Prueba',
                    'trackInventory': false,
                  },
                ],
                'total': 1,
                'page': 1,
                'hasMore': false,
              },
      ),
      expired ? 401 : 200,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

class _Auth extends AuthController {
  _Auth(super.ref) {
    state = AuthState(
      initialized: true,
      isAuthenticated: true,
      user: UserModel(
        id: 'billing-test-user',
        email: 'billing@example.test',
        nombreCompleto: 'Prueba',
        telefono: '',
        role: 'ADMIN',
        companyId: 'billing-test-company',
      ),
    );
  }
}

class _PendingPricing extends PriceListsRepository {
  _PendingPricing() : super(Dio());
  final requests = <Completer<ResolvedPriceLine>>[];
  final quantities = <double>[];

  @override
  Future<List<PriceListModel>> fetchPriceLists() async => const [];

  @override
  Future<ResolvedPriceLine> resolveLine({
    required String productId,
    required double qty,
    String? priceListId,
    String? clientId,
  }) {
    final pending = Completer<ResolvedPriceLine>();
    requests.add(pending);
    quantities.add(qty);
    return pending.future;
  }

  void complete(int index, double price, {bool applied = true}) => requests[index].complete(
    ResolvedPriceLine(
      applied: applied,
      unitPrice: price,
      originalUnitPrice: 100,
      reason: 'test',
    ),
  );
}

Future<_PendingPricing> _pumpBilling(
  WidgetTester tester, {
  bool expiredSession = false,
  _Responses? responses,
  bool showTicketFooter = false,
  double initialPrice = 100,
  double originalPrice = 100,
  List<CotizacionItem>? initialItems,
  double globalDiscountAmount = 0,
  bool phone = false,
}) async {
  SharedPreferences.setMockInitialValues({});
  if (phone) {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
  }
  tester.view.physicalSize = phone ? const Size(390, 844) : const Size(1280, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final pricing = _PendingPricing();
  final storage = _MemoryStorage();
  final events = AuthSessionEvents();
  final dio = Dio(BaseOptions(baseUrl: 'https://billing.example.test'));
  dio.httpClientAdapter = responses ?? _Responses(expiredSession);
  if (expiredSession) {
    dio.interceptors.add(AuthInterceptor(storage, events, dio));
  }
  final quotation = CotizacionModel(
    id: '',
    createdAt: DateTime(2026, 10, 18),
    customerId: null,
    customerName: 'Sin cliente',
    customerPhone: '',
    note: '',
    includeItbis: false,
    itbisRate: 0,
    globalDiscountAmount: globalDiscountAmount,
    items: initialItems ?? [
      CotizacionItem(
        productId: _productId,
        nombre: 'Cable de prueba',
        imageUrl: null,
        unitPrice: initialPrice,
        lineTotalSnapshot:118,
        taxPriceMode:"TAX_ADDED", taxRate:0,
        originalUnitPrice: originalPrice,
        qty: 1,
      ),
    ],
  );
  final container = ProviderContainer(
    overrides: [
      dioProvider.overrideWithValue(dio),
      cashRepositoryProvider.overrideWithValue(_AuditCash()),
      productTaxUiConfigProvider.overrideWith((ref)async=>ProductTaxUiConfig(settings:CompanySettings.empty().copyWith(taxEnabled:true,pricesIncludeTax:false,defaultTaxRate:ref.watch(_auditRate)),activeTaxes:const [])),
      tokenStorageProvider.overrideWithValue(storage),
      authSessionEventsProvider.overrideWith((_) => events),
      authStateProvider.overrideWith(_Auth.new),
      companySettingsProvider.overrideWith(
        (_) async =>
            CompanySettings.empty().copyWith(wholesalePriceListsEnabled: false,taxEnabled:true,pricesIncludeTax:false,defaultTaxRate:.18),
      ),
      priceListsRepositoryProvider.overrideWithValue(
        expiredSession ? PriceListsRepository(dio) : pricing,
      ),
    ],
  );
  final editor = CotizacionesScreen(
    initialQuotation: quotation,
    returnSavedQuotation: true,
  );
  final router = showTicketFooter ? GoRouter(routes: [GoRoute(
    path: '/',
    builder: (context, state) => Column(children: [
      Expanded(child: editor),
      Consumer(builder: (context, ref, child) =>
        ref.watch(desktopShellFooterContentProvider)?.builder(context) ??
          const SizedBox.shrink()),
    ]),
  )]) : null;
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: router != null ? MaterialApp.router(theme: AppTheme.light, routerConfig: router) : MaterialApp(
        theme: AppTheme.light,
        home: editor,
      ),
    ),
  );
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
    container.dispose();
    router?.dispose();
    dio.close(force: true);
  });
  return pricing;
}

final _auditRate=StateProvider<double>((ref)=>.18);
class _AuditCash implements CashRepository {
  @override
  Future<CashGateState> state()async=>CashGateState(businessDate:'2026-12-12',canOperate:true,
    activeSession:ActiveCashSession(userId:'billing-test-user',shiftId:'synthetic-shift',openedAt:DateTime.now(),
      status:'OPEN',userName:'Sintético',businessDate:'2026-12-12'));
  @override
  dynamic noSuchMethod(Invocation invocation)=>super.noSuchMethod(invocation);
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
    // Platform futures must finish outside the widget test's fake clock before
    // AuthInterceptor caches them for requests started by the screen.
    await ClientTelemetryHeaders.instance.headers();
    final loader = FontLoader('Manrope')
      ..addFont(rootBundle.load('assets/fonts/manrope/Manrope-Regular.ttf'))
      ..addFont(rootBundle.load('assets/fonts/manrope/Manrope-Bold.ttf'));
    await loader.load();
  });

  testWidgets('restored added-tax snapshot shows the commercial subtotal once', (tester)async{
    await _pumpBilling(tester);
    final panel=tester.widget<DesktopSalesDetailPanel>(find.byType(DesktopSalesDetailPanel));
    expect(panel.total,118);
    expect(panel.subtotal,100,reason:'Subtotal before added ITBIS must exclude the tax already held in lineTotalSnapshot.');
  });
  testWidgets('editable line reflects live tax while the historical source remains unchanged', (tester) async {
    const historical = CotizacionItem(productId: _productId, nombre: 'Histórico', imageUrl: null,
      unitPrice: 100, qty: 1, lineTotalSnapshot: 118, taxPriceMode: 'TAX_ADDED');
    final originalMap = historical.toMap();
    await _pumpBilling(tester, initialItems: [historical]);
    final container = ProviderScope.containerOf(tester.element(find.byType(DesktopSalesDetailPanel)));
    container.read(_auditRate.notifier).state = .16;
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));
    final panel = tester.widget<DesktopSalesDetailPanel>(find.byType(DesktopSalesDetailPanel));
    expect(panel.items.single.total, 116);
    expect(panel.total, 116);
    expect(panel.subtotal, 100);
    expect(historical.lineTotalSnapshot, 118);
    expect(historical.toMap(), originalMap);
  });
  testWidgets('editable fractional rows include allocated discount and aggregate tax rounding', (tester) async {
    const items = [
      CotizacionItem(productId: _productId, nombre: 'Fracción', imageUrl: null,
        unitPrice: .29, qty: .5, lineTotalSnapshot: 999, taxPriceMode: 'TAX_ADDED'),
      CotizacionItem(productId: _productId, nombre: 'Pequeño A', imageUrl: null,
        unitPrice: .03, qty: 1, lineTotalSnapshot: 999, taxPriceMode: 'TAX_ADDED'),
      CotizacionItem(productId: _productId, nombre: 'Pequeño B', imageUrl: null,
        unitPrice: .03, qty: 1, lineTotalSnapshot: 999, taxPriceMode: 'TAX_ADDED'),
    ];
    await _pumpBilling(tester, initialItems: items, globalDiscountAmount: .01);
    final panel = tester.widget<DesktopSalesDetailPanel>(find.byType(DesktopSalesDetailPanel));
    expect(panel.items.map((item) => item.total), [.16, .04, .04]);
    expect(ProductTaxPreviewCalculator.roundUnitPrice(panel.items.fold<double>(0, (sum, item) => sum + item.total)), panel.total);
    expect(panel.total, .24);
    expect(panel.items.map((item) => item.qty), [.5, 1, 1]);
    expect(items.map((item) => item.lineTotalSnapshot), [999, 999, 999]);
  });
  testWidgets('native phone editable line uses the same current fiscal total', (tester) async {
    try {
    const source = CotizacionItem(productId: _productId, nombre: 'Histórico móvil', imageUrl: null,
      unitPrice: 100, qty: 1, lineTotalSnapshot: 118, taxPriceMode: 'TAX_ADDED');
    await _pumpBilling(tester, initialItems: [source], phone: true);
    final container = ProviderScope.containerOf(tester.element(find.byType(CotizacionesScreen)));
    container.read(_auditRate.notifier).state = .16;
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));
    final line = find.byWidgetPredicate((widget) => widget.runtimeType.toString() == '_TicketCompactItem');
    expect(line, findsOneWidget);
    final dynamic rendered = tester.widget(line);
    expect((rendered.item as CotizacionItem).total, 116);
    expect(source.lineTotalSnapshot, 118);
    expect(tester.takeException(), isNull);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });
  testWidgets('a tax change while reviewing payment blocks confirmation before any sale', (tester)async{
    await _pumpBilling(tester);
    final panel=tester.widget<DesktopSalesDetailPanel>(find.byType(DesktopSalesDetailPanel));
    panel.onFinalize();
    await tester.pump(const Duration(milliseconds:300));
    final paymentFinder=find.byWidgetPredicate((widget)=>widget.runtimeType.toString()=='_CheckoutPaymentDialog');
    expect(paymentFinder,findsOneWidget);
    final container=ProviderScope.containerOf(tester.element(find.byType(DesktopSalesDetailPanel)));
    container.read(_auditRate.notifier).state=.16;
    await tester.pump(const Duration(milliseconds:300));
    await tester.pump(const Duration(milliseconds:300));
    final live=tester.widget<DesktopSalesDetailPanel>(find.byType(DesktopSalesDetailPanel));
    final dynamic payment=tester.widget(paymentFinder);
    expect(live.total,116);
    expect(payment.total,118);
    final confirm = find.descendant(of: paymentFinder, matching: find.text('Cobrar y facturar'));
    expect(confirm, findsOneWidget);
    await tester.tap(confirm);
    for (var index=0;index<8;index++) { await tester.pump(const Duration(milliseconds:100)); }
    expect(find.textContaining('Los importes o la configuración del ticket cambiaron'), findsWidgets);
    expect(find.byType(DesktopSalesDetailPanel), findsOneWidget);
    expect(tester.widget<DesktopSalesDetailPanel>(find.byType(DesktopSalesDetailPanel)).items, hasLength(1));
  });
}
