import 'dart:async';

import 'package:daleventa_pos/core/auth/app_bootstrap_status.dart';
import 'package:daleventa_pos/core/auth/auth_provider.dart';
import 'package:daleventa_pos/core/company/company_settings_model.dart';
import 'package:daleventa_pos/core/company/company_settings_repository.dart';
import 'package:daleventa_pos/core/models/user_model.dart';
import 'package:daleventa_pos/core/license/license_repository.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _FixedAuthController extends AuthController {
  _FixedAuthController(super.ref, AuthState fixedState) {
    state = fixedState;
  }
}

UserModel _user({
  String id = 'user-a',
  String companyId = 'company-a',
  String companyName = 'FULLTECH, SRL',
}) {
  return UserModel(
    id: id,
    email: '$id@test.local',
    nombreCompleto: 'Test User',
    telefono: '',
    role: 'ADMIN',
    companyId: companyId,
    companyName: companyName,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final legacy in [false, true]) {
    test(
      'al reactivar se recarga configuración, API antigua=$legacy',
      () async {
        var settingsReads = 0;
        LicenseStatusModel snapshot(String level) =>
            LicenseStatusModel.fromJson({
              'companyId': 'company-a',
              'status': level == 'FULL' ? 'ACTIVE' : 'EXPIRED',
              'isUsable': level == 'FULL',
              if (!legacy)
                'access': {
                  'level': level,
                  'reason': level == 'FULL' ? 'ACTIVE' : 'EXPIRED',
                },
            });
        final state = StateProvider<LicenseStatusModel>(
          (ref) => snapshot('RESTRICTED'),
        );
        final container = ProviderContainer(
          overrides: [
            authStateProvider.overrideWith(
              (ref) => _FixedAuthController(
                ref,
                AuthState(
                  initialized: true,
                  isAuthenticated: true,
                  user: _user(),
                ),
              ),
            ),
            companySettingsProvider.overrideWith((ref) async {
              if (++settingsReads == 1) throw StateError('LICENSE_RESTRICTED');
              return CompanySettings.empty().copyWith(
                companyName: 'Empresa reactivada',
              );
            }),
            licenseStatusProvider.overrideWith((ref) async => ref.watch(state)),
          ],
        );
        addTearDown(container.dispose);
        final subscription = container.listen(
          appBootstrapStatusProvider,
          (_, __) {},
        );
        addTearDown(subscription.close);
        await expectLater(
          container.read(companySettingsProvider.future),
          throwsStateError,
        );
        await container.read(licenseStatusProvider.future);
        expect(
          container.read(appBootstrapStatusProvider),
          AppBootstrapStatus.ready,
        );
        container.read(state.notifier).state = snapshot('FULL');
        await container.read(licenseStatusProvider.future);
        await pumpEventQueue();
        await container.read(companySettingsProvider.future);
        expect(settingsReads, 2);
        expect(
          container.read(appBootstrapStatusProvider),
          AppBootstrapStatus.ready,
        );
      },
    );
  }

  for (final level in ['RESTRICTED', 'BLOCKED']) {
    for (final matchingCompany in [true, false]) {
      test(
        'settings restringido: $level permite renovar solo en la misma empresa=$matchingCompany',
        () async {
          final container = ProviderContainer(
            overrides: [
              authStateProvider.overrideWith(
                (ref) => _FixedAuthController(
                  ref,
                  AuthState(
                    initialized: true,
                    isAuthenticated: true,
                    user: _user(),
                  ),
                ),
              ),
              companySettingsProvider.overrideWith(
                (ref) async => throw StateError('LICENSE_RESTRICTED'),
              ),
              licenseStatusProvider.overrideWith(
                (ref) async => LicenseStatusModel.fromJson({
                  'companyId': matchingCompany
                      ? 'company-a'
                      : 'another-company',
                  'status': level == 'BLOCKED' ? 'BLOCKED' : 'EXPIRED',
                  'isUsable': false,
                  'access': {
                    'level': level,
                    'reason': level == 'BLOCKED' ? 'BLOCKED' : 'EXPIRED',
                  },
                }),
              ),
            ],
          );
          addTearDown(container.dispose);
          final subscription = container.listen(
            appBootstrapStatusProvider,
            (_, __) {},
          );
          addTearDown(subscription.close);
          await expectLater(
            container.read(companySettingsProvider.future),
            throwsStateError,
          );
          await container.read(licenseStatusProvider.future);
          expect(
            container.read(appBootstrapStatusProvider),
            matchingCompany
                ? AppBootstrapStatus.ready
                : AppBootstrapStatus.error,
          );
          expect(container.read(authStateProvider).isAuthenticated, isTrue);
        },
      );
    }
  }

  test(
    'una licencia FULL no oculta un fallo de configuración de la empresa',
    () async {
      final container = ProviderContainer(
        overrides: [
          authStateProvider.overrideWith(
            (ref) => _FixedAuthController(
              ref,
              AuthState(
                initialized: true,
                isAuthenticated: true,
                user: _user(),
              ),
            ),
          ),
          companySettingsProvider.overrideWith(
            (ref) async => throw StateError('Fallo de configuración'),
          ),
          licenseStatusProvider.overrideWith(
            (ref) async => LicenseStatusModel.fromJson({
              'companyId': 'company-a',
              'status': 'ACTIVE',
              'isUsable': true,
              'access': {'level': 'FULL', 'reason': 'ACTIVE'},
            }),
          ),
        ],
      );
      addTearDown(container.dispose);
      final subscription = container.listen(
        appBootstrapStatusProvider,
        (_, __) {},
      );
      addTearDown(subscription.close);
      await expectLater(
        container.read(companySettingsProvider.future),
        throwsStateError,
      );
      await container.read(licenseStatusProvider.future);
      expect(
        container.read(appBootstrapStatusProvider),
        AppBootstrapStatus.error,
      );
    },
  );

  test(
    'authenticated session is not ready until active company resolves',
    () async {
      final companyCompleter = Completer<CompanySettings>();
      final container = ProviderContainer(
        overrides: [
          authStateProvider.overrideWith(
            (ref) => _FixedAuthController(
              ref,
              AuthState(
                initialized: true,
                isAuthenticated: true,
                user: _user(),
                hasSessionHint: true,
              ),
            ),
          ),
          companySettingsProvider.overrideWith(
            (ref) => companyCompleter.future,
          ),
        ],
      );
      addTearDown(container.dispose);

      expect(
        container.read(appBootstrapStatusProvider),
        AppBootstrapStatus.authenticatedLoadingCompany,
      );

      companyCompleter.complete(
        CompanySettings.empty().copyWith(companyName: 'FULLTECH, SRL'),
      );
      await container.read(companySettingsProvider.future);

      expect(
        container.read(appBootstrapStatusProvider),
        AppBootstrapStatus.ready,
      );
    },
  );

  test('authenticated session without companyId becomes recoverable error', () {
    final container = ProviderContainer(
      overrides: [
        authStateProvider.overrideWith(
          (ref) => _FixedAuthController(
            ref,
            AuthState(
              initialized: true,
              isAuthenticated: true,
              user: _user(companyId: ''),
              hasSessionHint: true,
            ),
          ),
        ),
        companySettingsProvider.overrideWith(
          (ref) async =>
              CompanySettings.empty().copyWith(companyName: 'FULLTECH, SRL'),
        ),
      ],
    );
    addTearDown(container.dispose);

    expect(
      container.read(appBootstrapStatusProvider),
      AppBootstrapStatus.error,
    );
  });

  test('logout state resets bootstrap to unauthenticated', () {
    final container = ProviderContainer(
      overrides: [
        authStateProvider.overrideWith(
          (ref) => _FixedAuthController(
            ref,
            AuthState(
              initialized: true,
              isAuthenticated: false,
              user: null,
              hasSessionHint: false,
            ),
          ),
        ),
      ],
    );
    addTearDown(container.dispose);

    expect(
      container.read(appBootstrapStatusProvider),
      AppBootstrapStatus.unauthenticated,
    );
  });
}
