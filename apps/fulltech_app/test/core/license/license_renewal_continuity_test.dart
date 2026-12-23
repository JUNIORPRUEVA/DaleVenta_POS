import 'dart:async';
import 'package:daleventa_pos/core/auth/auth_provider.dart';
import 'package:daleventa_pos/core/license/license_repository.dart';
import 'package:daleventa_pos/core/models/user_model.dart';
import 'package:daleventa_pos/features/plans/data/plans_repository.dart';
import 'package:daleventa_pos/features/plans/presentation/screens/payment_screen.dart';
import 'package:daleventa_pos/features/plans/presentation/widgets/plan_ui.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class AuditAuth extends AuthController {
  AuditAuth(super.ref) {
    changeCompany('a');
  }
  void changeCompany(String id, {String? userId}) {
    state = AuthState(
      initialized: true,
      isAuthenticated: true,
      user: UserModel(
        id: userId ?? 'user-$id',
        email: '$id@test.local',
        nombreCompleto: 'Audit',
        telefono: '',
        role: 'ADMIN',
        companyId: id,
        companyName: 'Company $id',
      ),
    );
  }
}

class RenewalPlansFixture extends PlansRepository {
  RenewalPlansFixture(this.identity) : super(Dio());
  final String Function() identity;
  @override
  Future<List<LicenseOrder>> fetchOrders() async => [
    LicenseOrder(
      id: identity(),
      planCode: 'pro',
      planName: 'Pro',
      amount: 3500,
      currency: 'DOP',
      months: 1,
      status: 'AWAITING_TRANSFER',
      reference: identity(),
      expiresAt: DateTime(2027),
    ),
  ];
  @override
  Future<PlanUpgradeRequest?> fetchOpenPlanUpgrade() async =>
      PlanUpgradeRequest(id: identity(), reference: identity(), status: 'OPEN');
  @override
  Future<PaymentInstructions> fetchPaymentInstructions() async =>
      PaymentInstructions(
        configured: true,
        instructions: identity(),
        accountNumber: identity(),
      );
  @override
  Future<OrderQuote> fetchQuote({
    required String planCode,
    int months = 1,
  }) async => OrderQuote(
    planCode: planCode,
    planName: identity(),
    months: months,
    currency: 'DOP',
    monthlyPrice: 3500,
    subtotal: 3500,
    credit: 0,
    creditDays: 0,
    creditPlanCode: null,
    amountDue: 3500,
    planChange: false,
  );
}

class AuditRepository extends LicenseRepository {
  AuditRepository(this.company, {this.delay = Duration.zero}) : super(Dio());
  final String Function() company;
  final Duration delay;
  int requests = 0;
  int completed = 0;
  @override
  Future<LicenseStatusModel> getLicense() async {
    requests++;
    final id = company();
    if (delay != Duration.zero) await Future<void>.delayed(delay);
    completed++;
    return LicenseStatusModel.fromJson({
      'companyId': id,
      'companyName': 'Company $id',
      'status': 'EXPIRED',
      'isUsable': false,
      'access': {'level': 'RESTRICTED', 'reason': 'EXPIRED'},
    });
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final width in [390.0, 1280.0]) {
    testWidgets(
      'bank loading and unconfigured state are explicit at width $width',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = Size(width, 1200);
        addTearDown(tester.view.reset);
        final instructions = Completer<PaymentInstructions>();
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              licenseStatusProvider.overrideWith(
                (ref) async => LicenseStatusModel.fromJson({
                  'companyId': 'a',
                  'status': 'EXPIRED',
                  'planCode': 'pro',
                  'isUsable': false,
                  'access': {'level': 'RESTRICTED', 'reason': 'EXPIRED'},
                }),
              ),
              licenseOrdersProvider.overrideWith((ref) async => []),
              paymentInstructionsProvider.overrideWith(
                (ref) => instructions.future,
              ),
              orderQuoteProvider.overrideWith(
                (ref, params) async => OrderQuote(
                  planCode: params.planCode,
                  planName: 'Pro',
                  months: params.months,
                  currency: 'DOP',
                  monthlyPrice: 3500,
                  subtotal: 3500,
                  credit: 0,
                  creditDays: 0,
                  creditPlanCode: null,
                  amountDue: 3500,
                  planChange: false,
                ),
              ),
            ],
            child: const MaterialApp(
              home: PaymentScreen(planCode: 'pro', startPayment: true),
            ),
          ),
        );
        await tester.pump();
        expect(find.byType(LoadingBlock), findsWidgets);
        instructions.complete(
          const PaymentInstructions(configured: false, instructions: ''),
        );
        await tester.pumpAndSettle();
        expect(find.textContaining('no está configurada'), findsOneWidget);
        expect(find.text('Contactar soporte'), findsOneWidget);
        expect(find.byTooltip('Copiar cuenta'), findsNothing);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );
  }
  for (final sameCompany in [false, true]) {
    test(
      'all private renewal snapshots clear on identity change, same company=$sameCompany',
      () async {
        late ProviderContainer container;
        final repo = RenewalPlansFixture(
          () => container.read(authStateProvider).user!.id,
        );
        container = ProviderContainer(
          overrides: [
            authStateProvider.overrideWith((ref) => AuditAuth(ref)),
            plansRepositoryProvider.overrideWithValue(repo),
          ],
        );
        addTearDown(container.dispose);
        final quote = orderQuoteProvider((planCode: 'pro', months: 1));
        expect(
          (await container.read(licenseOrdersProvider.future)).single.id,
          'user-a',
        );
        expect((await container.read(quote.future)).planName, 'user-a');
        expect(
          (await container.read(planUpgradeOpenProvider.future))!.id,
          'user-a',
        );
        expect(
          (await container.read(
            paymentInstructionsProvider.future,
          )).accountNumber,
          'user-a',
        );
        (container.read(authStateProvider.notifier) as AuditAuth).changeCompany(
          sameCompany ? 'a' : 'b',
          userId: 'new-user',
        );
        expect(container.read(licenseOrdersProvider).valueOrNull, isNull);
        expect(container.read(quote).valueOrNull, isNull);
        expect(container.read(planUpgradeOpenProvider).valueOrNull, isNull);
        expect(container.read(paymentInstructionsProvider).valueOrNull, isNull);
        expect(
          (await container.read(licenseOrdersProvider.future)).single.id,
          'new-user',
        );
        expect((await container.read(quote.future)).planName, 'new-user');
        expect(
          (await container.read(planUpgradeOpenProvider.future))!.id,
          'new-user',
        );
        expect(
          (await container.read(
            paymentInstructionsProvider.future,
          )).accountNumber,
          'new-user',
        );
      },
    );
  }

  testWidgets('an in-flight response from the previous company is discarded', (
    tester,
  ) async {
    late ProviderContainer container;
    final repo = AuditRepository(
      () => container.read(authStateProvider).user!.companyId!,
      delay: const Duration(seconds: 9),
    );
    container = ProviderContainer(
      overrides: [
        authStateProvider.overrideWith((ref) => AuditAuth(ref)),
        licenseRepositoryProvider.overrideWithValue(repo),
      ],
    );
    final sub = container.listen(licenseStatusProvider, (_, __) {});
    try {
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      (container.read(authStateProvider.notifier) as AuditAuth).changeCompany(
        'b',
      );
      await tester.pump();
      await tester.pump(const Duration(seconds: 8));
      expect(repo.completed, 1);
      expect(container.read(licenseStatusProvider).valueOrNull, isNull);
      await tester.pump(const Duration(seconds: 1));
      expect(container.read(licenseStatusProvider).requireValue.companyId, 'b');
    } finally {
      sub.close();
      container.dispose();
      await tester.pump(const Duration(seconds: 20));
    }
  });
  test(
    'regresión: changing company must not reuse the previous license',
    () async {
      late ProviderContainer container;
      final repo = AuditRepository(
        () => container.read(authStateProvider).user!.companyId!,
      );
      container = ProviderContainer(
        overrides: [
          authStateProvider.overrideWith((ref) => AuditAuth(ref)),
          licenseRepositoryProvider.overrideWithValue(repo),
        ],
      );
      addTearDown(container.dispose);
      expect(
        (await container.read(licenseStatusProvider.future)).companyId,
        'a',
      );
      (container.read(authStateProvider.notifier) as AuditAuth).changeCompany(
        'b',
      );
      await pumpEventQueue();
      expect(
        (await container.read(licenseStatusProvider.future)).companyId,
        'b',
        reason: 'The active account must own the displayed license',
      );
    },
  );

  testWidgets(
    'regresión: 9-second responses must finish despite 8-second polling',
    (tester) async {
      final repo = AuditRepository(
        () => 'a',
        delay: const Duration(seconds: 9),
      );
      final container = ProviderContainer(
        overrides: [licenseRepositoryProvider.overrideWithValue(repo)],
      );
      final sub = container.listen(licenseStatusProvider, (_, __) {});
      try {
        await tester.pump();
        for (var i = 0; i < 4; i++) {
          await tester.pump(const Duration(seconds: 8));
          unawaited(container.read(refreshLicenseProvider)());
          await tester.pump();
        }
        await tester.pump(const Duration(seconds: 2));
        expect(repo.completed, greaterThan(0));
        expect(repo.requests, lessThanOrEqualTo(3));
        expect(
          container.read(licenseStatusProvider).hasValue,
          isTrue,
          reason:
              'Successful responses must eventually produce a license snapshot',
        );
      } finally {
        sub.close();
        container.dispose();
        await tester.pump(const Duration(seconds: 20));
      }
    },
  );

  testWidgets(
    'regresión: bank instructions failure must expose an actionable error',
    (tester) async {
      var attempts = 0;
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1280, 1200);
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            licenseStatusProvider.overrideWith(
              (ref) async => LicenseStatusModel.fromJson({
                'companyId': 'a',
                'status': 'EXPIRED',
                'planCode': 'pro',
                'isUsable': false,
                'access': {'level': 'RESTRICTED', 'reason': 'EXPIRED'},
              }),
            ),
            licenseOrdersProvider.overrideWith((ref) async => []),
            paymentInstructionsProvider.overrideWith((ref) async {
              if (++attempts == 1) throw StateError('bank unavailable');
              return const PaymentInstructions(
                configured: true,
                instructions: 'Transferencia',
                accountNumber: 'TEST-ACCOUNT',
              );
            }),
            orderQuoteProvider.overrideWith(
              (ref, params) async => OrderQuote(
                planCode: params.planCode,
                planName: 'Pro',
                months: params.months,
                currency: 'DOP',
                monthlyPrice: 3500,
                subtotal: 3500,
                credit: 0,
                creditDays: 0,
                creditPlanCode: null,
                amountDue: 3500,
                planChange: false,
              ),
            ),
          ],
          child: const MaterialApp(
            home: PaymentScreen(planCode: 'pro', startPayment: true),
          ),
        ),
      );
      await tester.pumpAndSettle();
      try {
        expect(find.text('Generar orden para transferir'), findsWidgets);
        expect(
          find.byType(ErrorBlock),
          findsOneWidget,
          reason:
              'Missing banking data must show failure and retry, not a blank bank card',
        );
        await tester.tap(find.text('Reintentar'));
        await tester.pumpAndSettle();
        expect(find.byType(ErrorBlock), findsNothing);
        expect(find.text('TEST-ACCOUNT'), findsOneWidget);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      }
    },
  );
}
