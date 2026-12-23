import 'package:daleventa_pos/core/auth/auth_session_events.dart';
import 'package:daleventa_pos/core/license/license_repository.dart';
import 'package:daleventa_pos/core/routing/app_router.dart';
import 'package:daleventa_pos/core/routing/routes.dart';
import 'package:daleventa_pos/features/plans/presentation/widgets/license_expiry_gate.dart';
import 'package:daleventa_pos/main.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _LicenseFixture extends LicenseRepository {
  _LicenseFixture() : super(Dio());
  String reason = 'ACTIVE';
  bool fail = false;
  int requests = 0;

  @override
  Future<LicenseStatusModel> getLicense() async {
    requests++;
    if (fail) throw StateError('Servidor temporalmente inaccesible');
    final blocked = reason.startsWith('BLOCKED');
    final inReview = reason == 'EXPIRED_REVIEW';
    final code = blocked
        ? 'BLOCKED'
        : inReview
        ? 'EXPIRED'
        : reason;
    return LicenseStatusModel.fromJson({
      'companyId': 'company-demo',
      'companyName': 'Empresa de prueba',
      'plan': 'STANDARD',
      'planCode': 'pro',
      'status': blocked
          ? 'BLOCKED'
          : reason == 'ACTIVE'
          ? 'ACTIVE'
          : 'EXPIRED',
      'isUsable': reason == 'ACTIVE',
      'trialStartedAt': '2026-11-01T00:00:00Z',
      'trialEndsAt': '2026-11-08T00:00:00Z',
      'licenseExpiresAt': '2026-11-20T00:00:00Z',
      'access': {
        'level': blocked
            ? 'BLOCKED'
            : reason == 'ACTIVE'
            ? 'FULL'
            : 'RESTRICTED',
        'reason': code,
        'daysRemaining': -1,
      },
      'renewal': {
        'state': inReview
            ? 'IN_REVIEW'
            : reason == 'BLOCKED_DEBT'
            ? 'OVERDUE'
            : 'CURRENT',
        'amount': 3500,
        'currency': 'DOP',
        'planCode': 'pro',
        'planName': 'Pro',
        if (inReview)
          'order': {
            'id': 'order-review',
            'reference': 'FP-TEST-REVIEW',
            'amount': 3500,
            'currency': 'DOP',
            'months': 1,
            'status': 'EVIDENCE_RECEIVED',
          },
      },
    });
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  for (final coldStart in [false, true]) {
    for (final scenario in [
      'TRIAL_EXPIRED',
      'EXPIRED',
      'BLOCKED_DEBT',
      'BLOCKED_OTHER',
      'EXPIRED_REVIEW',
    ]) {
      testWidgets(
        'arranque global: $scenario, inicio vencido=$coldStart, pantalla y destino correctos',
        (tester) async {
          tester.view.devicePixelRatio = 1;
          tester.view.physicalSize = const Size(1280, 900);
          addTearDown(tester.view.reset);
          final license = _LicenseFixture();
          if (coldStart) license.reason = scenario;
          var sales = 0;
          final router = GoRouter(
            initialLocation: '/pos',
            routes: [
              GoRoute(
                path: '/pos',
                builder: (_, __) => LicenseExpiryGate(
                  child: Scaffold(
                    body: FilledButton(
                      onPressed: () => sales++,
                      child: const Text('Cobrar venta'),
                    ),
                  ),
                ),
              ),
              GoRoute(
                path: Routes.planesPago,
                builder: (_, state) => Scaffold(
                  body: Text(
                    'Transferencia ${state.uri.queryParameters['paso']}',
                  ),
                ),
              ),
              GoRoute(
                path: Routes.planesCatalogo,
                builder: (_, __) =>
                    const Scaffold(body: Text('Catálogo de planes')),
              ),
            ],
          );
          addTearDown(router.dispose);
          await tester.pumpWidget(
            ProviderScope(
              overrides: [
                routerProvider.overrideWithValue(router),
                licenseRepositoryProvider.overrideWithValue(license),
              ],
              child: const MyApp(enableBackgroundStartup: false),
            ),
          );
          await tester.pumpAndSettle();
          expect(find.text('Cobrar venta'), findsOneWidget);
          final container = ProviderScope.containerOf(
            tester.element(find.byType(MyApp)),
          );
          if (!coldStart) {
            license.reason = scenario;
            container
                .read(authSessionEventsProvider)
                .requestLicenseAccessRefresh();
            await tester.pumpAndSettle();
          }
          expect(license.requests, coldStart ? 1 : 2);
          expect(find.text('Plan demo finalizado'), findsNothing);
          expect(find.text('Comprar por WhatsApp'), findsNothing);
          expect(
            container
                .read(authSessionEventsProvider)
                .unauthorizedLogoutRequested,
            isFalse,
          );
          await tester.tap(find.text('Cobrar venta'), warnIfMissed: false);
          expect(sales, 0);
          if (scenario == 'TRIAL_EXPIRED') {
            expect(find.text('Tu demo de 7 días terminó'), findsOneWidget);
            await tester.tap(find.text('VER PLANES'));
            await tester.pumpAndSettle();
            expect(find.text('Catálogo de planes'), findsOneWidget);
          } else if (scenario.startsWith('BLOCKED')) {
            expect(find.text('CUENTA SUSPENDIDA'), findsOneWidget);
            expect(find.text('HABLAR CON SOPORTE'), findsOneWidget);
            if (scenario == 'BLOCKED_DEBT') {
              await tester.tap(find.text('REALIZAR PAGO'));
              await tester.pumpAndSettle();
              expect(find.text('Transferencia pagar'), findsOneWidget);
            } else {
              expect(find.text('REALIZAR PAGO'), findsNothing);
            }
          } else {
            expect(find.text('Tu plan Pro venció'), findsOneWidget);
            if (scenario == 'EXPIRED_REVIEW') {
              expect(find.text('Comprobante en revisión'), findsOneWidget);
              expect(find.textContaining('FP-TEST-REVIEW'), findsOneWidget);
            }
            await tester.tap(find.text('REALIZAR PAGO'));
            await tester.pumpAndSettle();
            expect(find.text('Transferencia pagar'), findsOneWidget);
          }
          expect(tester.takeException(), isNull);
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump();
        },
      );
    }
  }

  testWidgets(
    'fallo de red conserva el bloqueo conocido y FULL confirmado lo retira',
    (tester) async {
      final license = _LicenseFixture()..reason = 'EXPIRED';
      var sales = 0;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [licenseRepositoryProvider.overrideWithValue(license)],
          child: MaterialApp(
            home: LicenseExpiryGate(
              child: Scaffold(
                body: FilledButton(
                  onPressed: () => sales++,
                  child: const Text('Cobrar'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final container = ProviderScope.containerOf(
        tester.element(find.byType(LicenseExpiryGate)),
      );
      expect(find.text('Tu plan Pro venció'), findsOneWidget);
      license.fail = true;
      container.read(authSessionEventsProvider).requestLicenseAccessRefresh();
      await tester.pumpAndSettle();
      expect(find.text('Tu plan Pro venció'), findsOneWidget);
      await tester.tap(find.text('Cobrar'), warnIfMissed: false);
      expect(sales, 0);
      license.fail = false;
      license.reason = 'ACTIVE';
      container.read(authSessionEventsProvider).requestLicenseAccessRefresh();
      await tester.pumpAndSettle();
      expect(find.text('Tu plan Pro venció'), findsNothing);
      await tester.tap(find.text('Cobrar'));
      expect(sales, 1);
      expect(license.requests, 3);
      expect(tester.takeException(), isNull);
    },
  );
}
