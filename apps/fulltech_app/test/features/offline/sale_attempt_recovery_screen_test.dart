import 'dart:io';
import 'dart:convert';
import 'dart:ui' as ui;

import 'package:daleventa_pos/core/auth/auth_repository.dart';
import 'package:daleventa_pos/core/auth/auth_provider.dart';
import 'package:daleventa_pos/core/auth/token_storage.dart';
import 'package:daleventa_pos/core/models/user_model.dart';
import 'package:daleventa_pos/core/offline/offline_store.dart';
import 'package:daleventa_pos/core/offline/pending_sync_action.dart';
import 'package:daleventa_pos/core/offline/sale_attempt_audit.dart';
import 'package:daleventa_pos/core/offline/sale_attempt_reconciliation.dart';
import 'package:daleventa_pos/core/offline/sale_attempt_reconciliation_providers.dart';
import 'package:daleventa_pos/core/offline/recovery_review_repository.dart';
import 'package:daleventa_pos/core/offline/recovery_sale_draft.dart';
import 'package:dio/dio.dart';
import 'package:go_router/go_router.dart';
import 'package:daleventa_pos/features/offline/reconciliation_obligations_panel.dart';
import 'package:daleventa_pos/features/offline/sale_attempt_recovery_screen.dart';
import 'package:daleventa_pos/features/offline/recovery_reviews_panel.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:daleventa_pos/core/theme/app_theme.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// Recorrido E2E de la UI del Centro de recuperación contra SQLite REAL.
///
/// No usa mocks de la base: escribe el intento, abre la pantalla, pulsa los
/// botones de verdad y comprueba el estado final en disco.
/// Las respuestas HTTP se simulan; no se opera una empresa real.
class _FakeTokenStorage extends TokenStorage {
  _FakeTokenStorage(this.user);

  final UserModel? user;

  @override
  Future<UserModel?> getUserSnapshot() async => user;
}

const _company = 'company-a';
const _userId = 'user-a';
const _requestId = 'req-e2e-1';

class _Auth extends AuthController {
  _Auth(super.ref, UserModel user) {
    state = AuthState(initialized: true, isAuthenticated: true, user: user);
  }
}

class _ReviewApi implements HttpClientAdapter {
  bool failDecision = false;
  final paths = <String>[];
  Map<String, dynamic> review = {};
  @override
  Future<ResponseBody> fetch(RequestOptions options, Stream<Uint8List>? stream,
      Future<void>? cancelFuture) async {
    paths.add(options.path);
    if (options.path == '/recovery/reviews') {
      review = {...Map<String, dynamic>.from(options.data as Map),
        'id': 'review-test', 'companyId': _company, 'sourceUserId': _userId,
        'status': 'OPEN', 'version': 1, 'financiallyConfirmed': false};
    } else if (options.path == '/recovery/reviews/review-test/decision') {
      if (failDecision) return ResponseBody.fromString('{}', 503);
      expect(options.data['decision'], 'NOT_PERFORMED');
      review = {...review, 'status': 'RESOLVED_NOT_PERFORMED', 'version': 2};
    } else {
      throw StateError('Unexpected financial request: ${options.path}');
    }
    return ResponseBody.fromString(jsonEncode(review), 200,
      headers: {Headers.contentTypeHeader: ['application/json']});
  }
  @override
  void close({bool force = false}) {}
}

class _BatchReviewApi implements HttpClientAdapter {
  final paths = <String>[];
  @override
  Future<ResponseBody> fetch(RequestOptions options, Stream<Uint8List>? stream,
      Future<void>? cancelFuture) async {
    paths.add(options.path);
    expect(options.path, '/recovery/reviews/company-case/verify');
    return ResponseBody.fromString(jsonEncode({
      'id':'company-case','companyId':_company,'sourceUserId':'other-cashier',
      'status':'RESOLVED_REGISTERED','financiallyConfirmed':true,'registeredEntityId':'existing-company-sale',
    }),200,headers:{Headers.contentTypeHeader:['application/json']});
  }
  @override
  void close({bool force=false}) {}
}

UserModel _user({String role = 'ADMIN'}) => UserModel(
  id: _userId,
  email: 'owner@fullpos.local',
  nombreCompleto: 'Encargado UAT',
  telefono: '8090000000',
  role: role,
  companyId: _company,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory root;
  late String previousPath;

  setUpAll(() async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    final fonts = FontLoader('Manrope');
    for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
      fonts.addFont(
        rootBundle.load('assets/fonts/manrope/Manrope-$weight.ttf'),
      );
    }
    await fonts.load();
    await (FontLoader(
      'MaterialIcons',
    )..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'))).load();
  });

  setUp(() async {
    previousPath = await getDatabasesPath();
    root = await Directory.systemTemp.createTemp('fullpos-e2e-recovery-');
    await databaseFactory.setDatabasesPath(root.path);
    SharedPreferences.setMockInitialValues({});
    await OfflineStore.instance.clearAll();
    await OfflineStore.instance.clearSaleAttemptAuditForTests();
    SaleAttemptReconciler.resetInFlightForTests();
  });

  tearDown(() async {
    // Cerrar la conexión antes de borrar el directorio: si queda abierta, el
    // borrado falla en Windows y el siguiente test hereda la base anterior.
    await OfflineStore.instance.closeForTesting();
    await databaseFactory.setDatabasesPath(previousPath);
    try {
      await root.delete(recursive: true);
    } on FileSystemException {
      // El directorio temporal se limpia solo; nunca debe tumbar la prueba.
    }
  });

  Future<void> seedAttempt({double amount = 1305, bool fiscal = false, bool recent = false}) async {
    final now = recent ? DateTime.now().toUtc() : DateTime.utc(2026, 10, 7, 21, 26);
    await OfflineStore.instance.reserveRemoteSaleAttempt(
      PendingSyncAction(
        id: 'sales.attempt:$_requestId',
        type: 'sales.attempt',
        scope: 'sales',
        companyId: _company,
        userId: _userId,
        idempotencyKey: _requestId,
        entityId: _requestId,
        operationFingerprint: 'huella-e2e',
        payload: {
          'expectedTotalSold': amount,
          'paymentMethod': fiscal ? 'transfer' : 'cash',
          if (fiscal) ...{'fiscalVoucherType': 'E31',
            'fiscalCustomerTaxId': '101000001', 'fiscalCustomerName': 'Cliente ficticio'},
          'items': [
            {
              'productId': fiscal ? '' : 'p-1',
              'productName': 'Funda UAT',
              'qty': 1,
              'priceSoldUnit': amount,
              if (fiscal) 'manualItemType': 'SERVICE',
            },
          ],
        },
        status: 'requires_action',
        attempts: 0,
        createdAt: now,
        updatedAt: now,
      ),
    );
  }

  SaleAttemptReconciler buildReconciler({
    required Map<String, dynamic>? Function(String id) response,
    bool failAuthorizationAudit = false,
  }) {
    SaleAttemptAuditEntry entry({
      required PendingSyncAction action,
      required String clientRequestId,
      required SaleAttemptReconciliationResult result,
      required SaleAttemptDecision decision,
      String? actorUserId,
      String? actorRole,
      String? note,
    }) {
      return SaleAttemptAuditEntry(
        id: '${action.id}#${decision.code}',
        pendingActionId: action.id,
        clientRequestId: clientRequestId,
        decision: decision,
        checkedAt: DateTime.now().toUtc(),
        companyId: action.companyId,
        userId: action.userId,
        serverStatus: result.status.name.toUpperCase(),
        guidance: result.guidance,
        voided: result.voided,
        saleId: result.saleId,
        actorUserId: actorUserId,
        actorRole: actorRole,
        note: note,
        mechanism: SaleAttemptReconciler.mechanism,
      );
    }

    return SaleAttemptReconciler(
      lookup: (id, expected) async => response(id),
      listAttempts: ({companyId, userId}) => OfflineStore.instance
          .listUnresolvedSaleAttempts(companyId: companyId, userId: userId),
      recordEvidence:
          ({
            required action,
            required clientRequestId,
            required result,
            required decision,
            actorUserId,
            actorRole,
            note,
          }) async {
            if (failAuthorizationAudit && decision == SaleAttemptDecision.manualAuthorizedNewSale) {
              throw StateError('Synthetic audit storage failure');
            }
            await OfflineStore.instance.appendSaleAttemptAudit(
              entry(
                action: action,
                clientRequestId: clientRequestId,
                result: result,
                decision: decision,
                actorUserId: actorUserId,
                actorRole: actorRole,
                note: note,
              ),
            );
          },
      resolveAttempt:
          ({
            required action,
            required clientRequestId,
            required result,
            required decision,
            actorUserId,
            actorRole,
            note,
          }) => OfflineStore.instance.resolveSaleAttemptAtomically(
            pendingActionId: action.id,
            entry: entry(
              action: action,
              clientRequestId: clientRequestId,
              result: result,
              decision: decision,
              actorUserId: actorUserId,
              actorRole: actorRole,
              note: note,
            ),
          ),
      readAudit: ({companyId, clientRequestId, limit = 50}) =>
          OfflineStore.instance.listSaleAttemptAudit(
            companyId: companyId,
            clientRequestId: clientRequestId,
            limit: limit,
          ),
    );
  }

  Widget app(SaleAttemptReconciler reconciler, {String role = 'ADMIN',
      RecoveryReviewRepository? repository, GoRouter? router,
      List<Map<String,dynamic>> reviews = const []}) {
    return ProviderScope(
      overrides: [
        authStateProvider.overrideWith((ref) => _Auth(ref, _user(role: role))),
        if (repository != null) recoveryReviewRepositoryProvider.overrideWithValue(repository),
        recoveryReviewsProvider.overrideWith(
          (ref) async => reviews,
        ),
        tokenStorageProvider.overrideWithValue(_FakeTokenStorage(_user(role: role))),
        saleAttemptReconcilerProvider.overrideWithValue(reconciler),
        // Sin servidor en pruebas: la lista de obligaciones no debe abrir red.
        reconciliationObligationsProvider.overrideWith(
          (ref, companyId) async => const <ReconciliationObligation>[],
        ),
      ],
      child: router != null ? MaterialApp.router(theme: AppTheme.light, routerConfig: router) : MaterialApp(
        theme: AppTheme.light,
        home: const SaleAttemptRecoveryScreen(),
      ),
    );
  }

  /// Monta la pantalla DENTRO de `runAsync`: así el `initState` crea sus
  /// futuros en la zona real y SQLite puede terminar (si se monta en la zona
  /// simulada, la carga se queda pendiente para siempre).
  Future<void> mount(
    WidgetTester tester,
    SaleAttemptReconciler reconciler, {
    RecoveryReviewRepository? repository, GoRouter? router,
  }) async {
    await tester.runAsync(() async {
      await tester.pumpWidget(app(reconciler, repository: repository, router: router));
      await Future<void>.delayed(const Duration(milliseconds: 600));
    });
    await tester.pump();
  }

  Future<void> tapAndSettle(WidgetTester tester, String label) async {
    if (find.textContaining(label).evaluate().isEmpty &&
        find.text('Más opciones').evaluate().isNotEmpty) {
      await tester.ensureVisible(find.text('Más opciones').first);
      await tester.tap(find.text('Más opciones').first);
      await tester.pumpAndSettle();
    }
    // La pantalla creció (tarjeta de estado del motor): el botón puede quedar
    // fuera del viewport de prueba. Se desplaza hasta él antes de pulsar, igual
    // que haría la persona que usa la aplicación.
    final target = find.textContaining(label).first;
    await tester.ensureVisible(target);
    await tester.pump();
    await tester.runAsync(() async {
      // `textContaining`: algunos botones añaden contadores («Historial (1)»).
      await tester.tap(target);
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    // Advance route transitions before the note dialog disposes its controller.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 600)));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
  }

  testWidgets('cashier sees only the access notice and cannot inspect incidents', (tester) async {
    await tester.runAsync(seedAttempt);
    var checks = 0;
    final reconciler = buildReconciler(response: (_) { checks++; return null; });
    await tester.runAsync(() async {
      await tester.pumpWidget(app(reconciler, role: 'CAJERO'));
      await Future<void>.delayed(const Duration(milliseconds: 600));
    });
    await tester.pump();
    expect(find.text('Acceso de administrador'), findsOneWidget);
    expect(find.text('Verificar ahora'), findsNothing);
    expect(find.text('Operaciones guardadas'), findsNothing);
    expect(checks, 0);
    final original = await tester.runAsync(() => OfflineStore.instance.listUnresolvedSaleAttempts(companyId: _company, userId: _userId));
    expect(original, hasLength(1));
  });

  testWidgets('verificar desde la UI cierra la incidencia y deja auditoría', (
    tester,
  ) async {
    await tester.runAsync(seedAttempt);

    final reconciler = buildReconciler(
      response: (id) => {
        'status': 'CONFIRMED',
        'matchesExpected': true,
        'clientRequestId': id,
        'retryAllowed': false,
        'assertsPaymentReceived': false,
        'guidance': 'ALREADY_REGISTERED',
        'voided': false,
        'sale': {'id': 'sale-real-1', 'totalSold': 1305.0},
        'movement': null,
      },
    );

    await mount(tester, reconciler);

    // La incidencia se muestra sin revelar secretos.
    expect(find.text('Cobros por confirmar'), findsOneWidget);
    expect(find.textContaining('1305.00'), findsWidgets);

    // Verificar ahora → consulta de solo lectura → resuelve.
    await tapAndSettle(tester, 'Verificar ahora');
    for (
      var attempt = 0;
      attempt < 100 &&
          find.text('Resultado de la verificación').evaluate().isEmpty;
      attempt++
    ) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump();
    }
    expect(find.text('Resultado de la verificación'), findsOneWidget);
    expect(find.textContaining('Venta registrada.'), findsOneWidget);
    await tapAndSettle(tester, 'Entendido');

    // El aviso desaparece de la pantalla...
    expect(find.text('Todo en orden'), findsOneWidget);

    // ...y en disco: intento retirado + evidencia conservada.
    final pendientes = await tester.runAsync(
      () => OfflineStore.instance.listUnresolvedSaleAttempts(
        companyId: _company,
        userId: _userId,
      ),
    );
    expect(pendientes, isEmpty);
    final audit = await tester.runAsync(
      () => OfflineStore.instance.listSaleAttemptAudit(companyId: _company),
    );
    expect(audit, hasLength(1));
    expect(audit!.single.decision, SaleAttemptDecision.autoConfirmed);
    expect(audit.single.saleId, 'sale-real-1');
  });

  testWidgets('un resultado ambiguo conserva la incidencia en pantalla', (
    tester,
  ) async {
    await tester.runAsync(seedAttempt);

    final reconciler = buildReconciler(
      response: (id) => {
        'status': 'NOT_FOUND',
        'clientRequestId': id,
        'retryAllowed': false,
        'assertsPaymentReceived': false,
        'guidance': 'NOT_REGISTERED',
        'voided': false,
        'sale': null,
        'movement': null,
      },
    );

    await mount(tester, reconciler);
    expect(find.text('1 requieren atención'), findsOneWidget);
    expect(find.text('2 requieren atención'), findsNothing);
    await tapAndSettle(tester, 'Verificar ahora');
    expect(find.text('Resultado de la verificación'), findsOneWidget);
    expect(
      find.textContaining('Esto no confirma que el pago haya fallado'),
      findsOneWidget,
    );
    await tapAndSettle(tester, 'Entendido');

    expect(find.text('Verificar ahora'), findsNothing);
    expect(find.text('Eliminar pendiente'), findsOneWidget);
    expect(find.text('Hacer el cobro de nuevo'), findsOneWidget);
    // Sigue visible: no se descarta un cobro sin evidencia.
    expect(find.text('Cobros por confirmar'), findsOneWidget);
    final pendientes = await tester.runAsync(
      () => OfflineStore.instance.listUnresolvedSaleAttempts(
        companyId: _company,
        userId: _userId,
      ),
    );
    expect(pendientes, hasLength(1));
    final audit = await tester.runAsync(
      () => OfflineStore.instance.listSaleAttemptAudit(companyId: _company),
    );
    expect(audit!.single.decision, SaleAttemptDecision.keptInconclusive);
  });

  Map<String, dynamic> notFound(String id) => {
    'status': 'NOT_FOUND', 'clientRequestId': id, 'retryAllowed': false,
    'assertsPaymentReceived': false, 'guidance': 'NOT_REGISTERED',
    'voided': false, 'sale': null, 'movement': null,
  };

  Future<void> showResolutionButtons(WidgetTester tester) async {
    await tapAndSettle(tester, 'Verificar ahora');
    await tapAndSettle(tester, 'Entendido');
    expect(find.text('Eliminar pendiente'), findsOneWidget);
  }

  PendingSyncAction anotherAttempt(PendingSyncAction original, String key) => PendingSyncAction(
    id: 'sales.attempt:$key', type: original.type, scope: original.scope,
    companyId: original.companyId, userId: original.userId,
    idempotencyKey: key, entityId: key, operationFingerprint: original.operationFingerprint,
    payload: original.payload, status: 'requires_action', attempts: 0,
    createdAt: DateTime.now().toUtc(), updatedAt: DateTime.now().toUtc());

  for (final firstFails in [false, true]) {
    testWidgets('delete pending closes the company case and releases the cart (retry=$firstFails)', (tester) async {
      await tester.runAsync(() => seedAttempt(recent: true));
      final api = _ReviewApi()..failDecision = firstFails;
      final dio = Dio()..httpClientAdapter = api;
      final repository = RecoveryReviewRepository(dio, OfflineStore.instance,
        tokenStorage: _FakeTokenStorage(_user()));
      await mount(tester, buildReconciler(response: notFound), repository: repository);
      await showResolutionButtons(tester);
      for (var step = 0; step < (firstFails ? 2 : 1); step++) {
        await tapAndSettle(tester, 'Eliminar pendiente');
        await tester.enterText(find.byType(TextField).last, 'El cliente confirmó que no se realizó el cobro.');
        if (!firstFails) {
          await tester.pump();
          await tester.ensureVisible(find.text('Guardar declaración'));
          expect(tester.widget<FilledButton>(find.widgetWithText(FilledButton, 'Guardar declaración')).onPressed, isNotNull);
          // Simulate a slow frame while the note dialog closes. Its text
          // controller must remain alive until the route actually disappears.
          await tester.runAsync(() async {
            await tester.tap(find.text('Guardar declaración'));
            await Future<void>.delayed(const Duration(milliseconds: 600));
          });
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 400));
          await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 600)));
          await tester.pump();
          for (var frame = 0; frame < 30 && find.text('Revisión finalizada').evaluate().isEmpty; frame++) {
            await tester.pump(const Duration(milliseconds: 100));
            await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
          }
          expect(tester.takeException(), isNull);
        } else {
          await tapAndSettle(tester, 'Guardar declaración');
        }
        if (firstFails && step == 0) {
          expect(find.text('No se pudo cerrar la incidencia'), findsOneWidget);
          final pending = await tester.runAsync(() => OfflineStore.instance.listUnresolvedSaleAttempts(companyId: _company, userId: _userId));
          expect(pending, hasLength(1));
          api.failDecision = false;
          await tapAndSettle(tester, 'Entendido');
        }
      }
      expect(find.text('Revisión finalizada'), findsOneWidget);
      await tapAndSettle(tester, 'Entendido');
      expect(find.text('Todo en orden'), findsOneWidget);
      final saved = await tester.runAsync(() => OfflineStore.instance.listPendingActions(companyId: _company, userId: _userId, limit: null));
      expect(saved!.single.status, 'review_resolved');
      expect(saved.single.payload['recoveryReviewStatus'], 'RESOLVED_NOT_PERFORMED');
      await tester.runAsync(() => OfflineStore.instance.reserveRemoteSaleAttempt(anotherAttempt(saved.single, 'new-request')));
      expect(api.paths.every((path) => path.startsWith('/recovery/reviews')), isTrue);
      final audit = await tester.runAsync(() => OfflineStore.instance.listSaleAttemptAudit(companyId: _company));
      expect(audit!.any((entry) => entry.decision == SaleAttemptDecision.manualNotPerformed), isTrue);
      dio.close(force: true);
    });
  }

  for (final scenario in [(failAudit: false, pushed: false), (failAudit: false, pushed: true), (failAudit: true, pushed: true)]) {
    final failAudit = scenario.failAudit;
    testWidgets('prepare another fiscal sale requires durable authorization (audit failure=$failAudit, pushed=${scenario.pushed})', (tester) async {
      await tester.runAsync(() => seedAttempt(amount: 23300, fiscal: true, recent: true));
      final router = GoRouter(initialLocation: scenario.pushed ? '/cotizaciones' : '/recovery', routes: [
        GoRoute(path: '/recovery', builder: (_, _) => const SaleAttemptRecoveryScreen()),
        GoRoute(path: '/cotizaciones', builder: (context, _) => Scaffold(body: Column(children: [
          const Text('Draft preparado'),
          TextButton(onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(
            builder: (_) => const SaleAttemptRecoveryScreen())), child: const Text('Abrir recuperación')),
        ]))),
      ]);
      await mount(tester, buildReconciler(response: notFound, failAuthorizationAudit: failAudit), router: router);
      if (scenario.pushed) {
        // The pushed screen must also start SQLite futures in the real zone.
        await tester.runAsync(() async {
          await tester.tap(find.text('Abrir recuperación'));
          await tester.pump();
          await Future<void>.delayed(const Duration(milliseconds: 600));
        });
        await tester.pump(const Duration(milliseconds: 400));
      }
      await showResolutionButtons(tester);
      await tapAndSettle(tester, 'Hacer el cobro de nuevo');
      await tapAndSettle(tester, 'Autorizar venta nueva');
      if (!failAudit) await tester.pumpAndSettle();
      final pending = await tester.runAsync(() => OfflineStore.instance.listUnresolvedSaleAttempts(companyId: _company, userId: _userId));
      expect(pending, hasLength(1), reason: 'Authorizing a separate sale must retain the original evidence');
      final another = anotherAttempt(pending!.single, 'new-request');
      if (failAudit) {
        expect(find.text('No se pudo autorizar'), findsOneWidget);
        expect(find.text('Draft preparado'), findsNothing);
        await tester.runAsync(() async {
          await expectLater(OfflineStore.instance.reserveRemoteSaleAttempt(another), throwsStateError);
        });
      } else {
        expect(find.text('Draft preparado'), findsOneWidget);
        expect(find.byType(SaleAttemptRecoveryScreen), findsNothing);
        final container = ProviderScope.containerOf(tester.element(find.text('Draft preparado')));
        final draft = container.read(recoverySaleDraftProvider);
        expect(draft!.payload['fiscalVoucherType'], 'E31');
        expect(draft.payload['paymentMethod'], 'transfer');
        expect(draft.payload['expectedTotalSold'], 23300);
        expect(draft.payload['fiscalCustomerTaxId'], '101000001');
        expect((draft.payload['items'] as List).single['manualItemType'], 'SERVICE');
        await tester.runAsync(() => OfflineStore.instance.reserveRemoteSaleAttempt(another));
        await tester.runAsync(() async {
          await expectLater(OfflineStore.instance.reserveRemoteSaleAttempt(anotherAttempt(another, 'third-request')), throwsStateError);
        });
      }
      await tester.pumpWidget(const SizedBox());
      router.dispose();
    });
  }

  for (final newSale in [false, true]) {
    testWidgets('a sale confirmed during manual review cannot be discarded or charged again (new=$newSale)', (tester) async {
      await tester.runAsync(() => seedAttempt(recent: true));
      var registered = false;
      final reconciler = buildReconciler(response: (id) => registered ? {
        'status': 'CONFIRMED', 'clientRequestId': id, 'matchesExpected': true,
        'guidance': 'ALREADY_REGISTERED', 'voided': false,
        'sale': {'id': 'confirmed-sale', 'totalSold': 1305}, 'movement': null,
      } : notFound(id));
      final api = _ReviewApi();
      final dio = Dio()..httpClientAdapter = api;
      await mount(tester, reconciler, repository: RecoveryReviewRepository(dio, OfflineStore.instance,
        tokenStorage: _FakeTokenStorage(_user())));
      await showResolutionButtons(tester);
      registered = true;
      await tapAndSettle(tester, newSale ? 'Hacer el cobro de nuevo' : 'Eliminar pendiente');
      if (newSale) {
        await tapAndSettle(tester, 'Autorizar venta nueva');
      } else {
        await tester.enterText(find.byType(TextField).last, 'No se recibió dinero, comprobar primero.');
        await tapAndSettle(tester, 'Guardar declaración');
      }
      expect(find.textContaining('La venta ya está registrada'), findsOneWidget);
      expect(api.paths, isEmpty, reason: 'Never declare a registered payment absent');
      final container = ProviderScope.containerOf(tester.element(find.byType(SaleAttemptRecoveryScreen)));
      expect(container.read(recoverySaleDraftProvider), isNull);
      final audit = await tester.runAsync(() => OfflineStore.instance.listSaleAttemptAudit(companyId: _company));
      expect(audit!.any((entry) => entry.decision == SaleAttemptDecision.autoConfirmed), isTrue);
      expect(audit.any((entry) => entry.decision == SaleAttemptDecision.manualNotPerformed ||
        entry.decision == SaleAttemptDecision.manualAuthorizedNewSale), isFalse);
      dio.close(force: true);
    });
  }

  testWidgets('el historial sobrevive al reinicio de la aplicación', (
    tester,
  ) async {
    await tester.runAsync(seedAttempt);

    final reconciler = buildReconciler(
      response: (id) => {
        'status': 'UNKNOWN',
        'clientRequestId': id,
        'retryAllowed': false,
        'assertsPaymentReceived': false,
        'sale': null,
        'movement': null,
      },
    );

    await mount(tester, reconciler);
    await tapAndSettle(tester, 'Verificar ahora');
    await tapAndSettle(tester, 'Entendido');

    // Simula reinicio: árbol nuevo y estado en memoria nuevo.
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    SaleAttemptReconciler.resetInFlightForTests();
    await mount(tester, reconciler);

    expect(find.text('Cobros por confirmar'), findsOneWidget);

    final saved = await tester.runAsync(() => OfflineStore.instance.listSaleAttemptAudit(companyId: _company));
    expect(saved, isNotEmpty);
    expect(saved!.first.decision, SaleAttemptDecision.keptInconclusive);
    expect(find.text('Más opciones'), findsNothing);
  });

  for (final width in [320.0, 390.0, 1280.0]) {
    testWidgets('recovery stays compact and readable at width $width', (
      tester,
    ) async {
      tester.view.physicalSize = Size(width, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.runAsync(seedAttempt);
      final reconciler = buildReconciler(response: (_) => null);
      await mount(tester, reconciler);
      final card = find.byKey(const ValueKey('recovery-content-card'));
      expect(tester.getSize(card).width, lessThanOrEqualTo(888));
      expect(find.text('Verificar ahora'), findsOneWidget);
      expect(find.text('Más opciones'), findsNothing);
      expect(find.text('Eliminar pendiente'), findsNothing);
      expect(find.text('Hacer el cobro de nuevo'), findsNothing);
      expect(find.text(_requestId), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.runAsync(() async {
        final view = WidgetsBinding.instance.renderViews.first;
        // ignore: invalid_use_of_protected_member
        final picture = await (view.layer! as OffsetLayer).toImage(
          view.paintBounds,
        );
        final bytes = await picture.toByteData(format: ui.ImageByteFormat.png);
        final directory = Directory('../../.uat/evidence/recovery-ui');
        await directory.create(recursive: true);
        await File(
          '${directory.path}/recovery-${width.toInt()}.png',
        ).writeAsBytes(bytes!.buffer.asUint8List());
        picture.dispose();
      });
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('one page button verifies local and company cases without financial replay', (tester) async {
    await tester.runAsync(seedAttempt);
    final adapter=_BatchReviewApi();
    final dio=Dio()..httpClientAdapter=adapter;
    addTearDown(()=>dio.close(force:true));
    final repository=RecoveryReviewRepository(dio,OfflineStore.instance,tokenStorage:_FakeTokenStorage(_user()));
    final reconciler=buildReconciler(response:(id)=>{'status':'CONFIRMED','clientRequestId':id,
      'matchesExpected':true,'sale':{'id':'existing-local-sale','totalSold':1305}});
    await tester.runAsync(()async{
      await tester.pumpWidget(app(reconciler,repository:repository,reviews:[{
        'id':'company-case','companyId':_company,'sourceUserId':'other-cashier',
        'sourceActionId':'company-attempt','actionType':'sales.create','needsIntervention':true,'status':'OPEN',
      }]));
      await Future<void>.delayed(const Duration(milliseconds:600));
    });
    await tester.pumpAndSettle();
    final button=find.text('Verificar y confirmar todos');
    expect(button,findsOneWidget);
    await tester.ensureVisible(button);
    await tester.runAsync(()async{
      await tester.tap(button);await Future<void>.delayed(const Duration(seconds:2));
    });
    await tester.pumpAndSettle();
    expect(find.textContaining('1 intentos locales confirmados'),findsOneWidget);
    expect(find.textContaining('1 avisos de empresa confirmados'),findsOneWidget);
    expect(adapter.paths,['/recovery/reviews/company-case/verify']);
    await tester.runAsync(()async{
      expect(await OfflineStore.instance.listUnresolvedSaleAttempts(companyId:_company,userId:_userId),isEmpty);
    });
    expect(tester.takeException(),isNull);
  });

  testWidgets('background confirmation removes stale screen rows without a manual refresh', (tester) async {
    await tester.runAsync(seedAttempt);
    final reconciler=buildReconciler(response:(id)=>{'status':'CONFIRMED','clientRequestId':id,
      'matchesExpected':true,'sale':{'id':'existing-background-sale','totalSold':1305}});
    await mount(tester,reconciler);await tester.pumpAndSettle();
    expect(find.text('Cobros por confirmar'),findsOneWidget);
    final container=ProviderScope.containerOf(tester.element(find.byType(SaleAttemptRecoveryScreen)));
    await tester.runAsync(()async{
      final original=(await OfflineStore.instance.listUnresolvedSaleAttempts(companyId:_company,userId:_userId)).single;
      await reconciler.verify(original);
      container.read(recoveryReviewRevisionProvider.notifier).state++;
      await Future<void>.delayed(const Duration(milliseconds:600));
    });
    await tester.pumpAndSettle();
    expect(find.text('Cobros por confirmar'),findsNothing);
    expect(find.text('Todo en orden'),findsOneWidget);
    expect(tester.takeException(),isNull);
  });

  for (final width in [390.0, 1280.0]) {
    testWidgets(
      'ninety existing sales: grouped button confirms all at width $width',
      (tester) async {
        tester.view.physicalSize = Size(width, 900);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final store = OfflineStore.instance;
        await tester.runAsync(() async {
        await seedAttempt();
        final original = (await store.listUnresolvedSaleAttempts(
          companyId: _company,
          userId: _userId,
        )).single;
        for (var i = 1; i < 90; i++) {
          await store.putPendingAction(
            PendingSyncAction.fromMap({...original.toMap(),
              'id':'sales.attempt:batch-$i','idempotencyKey':'batch-$i','entityId':'batch-$i'}),
            requireDatabase: true,
          );
        }
        });
        final reconciler = buildReconciler(
          response: (id) => {
            'status': 'CONFIRMED',
            'clientRequestId': id,
            'matchesExpected': true,
            'sale': {'id': 'sale-$id', 'totalSold': 1305},
          },
        );
        await mount(tester, reconciler);
        await tester.pumpAndSettle();
        final button = find.text('Verificar y confirmar todos');
        expect(button, findsOneWidget);
        await tester.ensureVisible(button);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        await tester.runAsync(() async {
          final view = WidgetsBinding.instance.renderViews.first;
          // ignore: invalid_use_of_protected_member
          final picture = await (view.layer! as OffsetLayer).toImage(
            view.paintBounds,
          );
          final bytes = await picture.toByteData(
            format: ui.ImageByteFormat.png,
          );
          final directory = Directory('../../.uat/evidence/cash-batch');
          await directory.create(recursive: true);
          await File(
            '${directory.path}/batch-${width.toInt()}.png',
          ).writeAsBytes(bytes!.buffer.asUint8List());
          picture.dispose();
          await tester.tap(button);
          await Future<void>.delayed(const Duration(seconds: 2));
        });
        await tester.pumpAndSettle();
        expect(
          find.textContaining('90 intentos locales confirmados con ventas existentes'),
          findsOneWidget,
        );
        await tester.runAsync(() async {
          expect(
            await store.listUnresolvedSaleAttempts(
              companyId: _company,
              userId: _userId,
            ),
            isEmpty,
          );
          expect(
            await store.listSaleAttemptAudit(companyId: _company, limit: 200),
            hasLength(90),
          );
        });
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  testWidgets('empty state has only a check and Todo en orden', (tester) async {
    await mount(tester, buildReconciler(response: (_) => null));
    await tester.pumpAndSettle();
    expect(find.text('Todo en orden'), findsOneWidget);
    expect(find.byIcon(Icons.check_circle), findsOneWidget);
    expect(find.text('Pendientes'), findsNothing);
    expect(find.byType(PopupMenuButton<String>), findsNothing);
    expect(find.byTooltip('Sincronizar'), findsNothing);
    expect(find.textContaining('No repitas'), findsNothing);
  });
}
