import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../company/company_settings_repository.dart';
import '../debug/trace_log.dart';
import '../license/license_repository.dart';
import 'auth_provider.dart';

enum AppBootstrapStatus {
  initializing,
  authenticatedLoadingCompany,
  ready,
  unauthenticated,
  error,
}

// Keep the transition listener outside the derived bootstrap computation:
// rebuilding that computation must not lose the previous license snapshot.
final _licenseCompanyRecoveryProvider = Provider<void>((ref) {
  final companyId = ref.watch(
    authStateProvider.select((auth) => auth.user?.companyId),
  );
  if (companyId == null || companyId.isEmpty) return;
  ref.listen<AsyncValue<LicenseStatusModel>>(licenseStatusProvider, (
    previous,
    next,
  ) {
    final before = previous?.valueOrNull;
    final after = next.valueOrNull;
    if (before != null &&
        before.companyId == companyId &&
        (before.isLicenseExpired || before.isLicenseBlocked) &&
        after != null &&
        after.companyId == companyId &&
        (after.access?.level == 'FULL' ||
            ((after.access?.level ?? '').isEmpty && after.isUsable))) {
      ref.invalidate(companySettingsProvider);
    }
  });
});

final appBootstrapStatusProvider = Provider<AppBootstrapStatus>((ref) {
  final auth = ref.watch(authStateProvider);
  if (!auth.initialized) return AppBootstrapStatus.initializing;
  if (!auth.isAuthenticated) return AppBootstrapStatus.unauthenticated;

  final user = auth.user;
  final userId = user?.id.trim() ?? '';
  final companyId = user?.companyId?.trim() ?? '';
  if (auth.restoringSession) {
    return AppBootstrapStatus.authenticatedLoadingCompany;
  }
  if (userId.isEmpty || companyId.isEmpty) {
    TraceLog.log(
      'AppBootstrap',
      'ACTIVE_COMPANY_RESOLUTION_ERROR missing identity userId=$userId companyId=$companyId',
    );
    return AppBootstrapStatus.error;
  }

  final company = ref.watch(companySettingsProvider);
  return company.when(
    data: (settings) {
      final companyName = settings.companyName.trim();
      TraceLog.log(
        'AppBootstrap',
        'ACTIVE_COMPANY_RESOLVED userId=$userId companyId=$companyId hasName=${companyName.isNotEmpty}',
      );
      TraceLog.log(
        'AppBootstrap',
        'APP_BOOTSTRAP_READY userId=$userId companyId=$companyId',
      );
      return AppBootstrapStatus.ready;
    },
    loading: () {
      TraceLog.log(
        'AppBootstrap',
        'MEMBERSHIP_RESOLVED userId=$userId companyId=$companyId; loading active company',
      );
      return AppBootstrapStatus.authenticatedLoadingCompany;
    },
    error: (error, stackTrace) {
      // Settings is not an allowed business endpoint for a restricted license.
      // A scoped license snapshot is sufficient to open the existing renewal
      // UI; it does not authorize sales or resolve missing identity.
      ref.watch(_licenseCompanyRecoveryProvider);
      final license = ref.watch(licenseStatusProvider).valueOrNull;
      if (license != null &&
          license.companyId == companyId &&
          (license.isLicenseExpired || license.isLicenseBlocked)) {
        return AppBootstrapStatus.ready;
      }
      TraceLog.log(
        'AppBootstrap',
        'ACTIVE_COMPANY_RESOLUTION_ERROR userId=$userId companyId=$companyId',
        error: error,
        stackTrace: stackTrace,
      );
      return AppBootstrapStatus.error;
    },
  );
});
