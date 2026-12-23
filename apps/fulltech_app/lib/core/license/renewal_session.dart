import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../auth/auth_provider.dart';

final renewalSessionProvider = Provider((ref) {
  return ref.watch(
    authStateProvider.select(
      (auth) => (auth.isAuthenticated, auth.user?.id, auth.user?.companyId),
    ),
  );
});

/// Refreshing within one session may retain its last known result. Changing
/// identity must discard it, including while the new request is pending.
void bindRenewalSession(Ref ref, void Function() clearSnapshot) {
  ref.listen(renewalSessionProvider, (previous, next) {
    if (previous == next) return;
    clearSnapshot();
    ref.invalidateSelf();
  });
}
