import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

class AuthSessionEvents extends ChangeNotifier {
  final _licenseAccessChanges = StreamController<void>.broadcast();

  /// A valid session may have restricted license access. Refresh its server
  /// snapshot without treating a commercial restriction as failed identity.
  Stream<void> get licenseAccessChanges => _licenseAccessChanges.stream;

  void requestLicenseAccessRefresh() {
    if (!_licenseAccessChanges.isClosed) _licenseAccessChanges.add(null);
  }

  bool _unauthorizedLogoutRequested = false;
  String? _logoutReason;

  bool get unauthorizedLogoutRequested => _unauthorizedLogoutRequested;
  String? get logoutReason => _logoutReason;
  bool get isLicenseLogout => _logoutReason == 'license_expired';

  void requestUnauthorizedLogout({String? reason}) {
    // Compatibility for older callers: expiry changes commercial access, not
    // the identity of an otherwise authenticated user.
    if (reason == 'license_expired') {
      requestLicenseAccessRefresh();
      return;
    }
    if (_unauthorizedLogoutRequested && _logoutReason == reason) return;
    _unauthorizedLogoutRequested = true;
    _logoutReason = reason;
    notifyListeners();
  }

  void markLogoutHandled() {
    if (!_unauthorizedLogoutRequested) return;
    _unauthorizedLogoutRequested = false;
    notifyListeners();
  }

  void markSessionHealthy() {
    if (!_unauthorizedLogoutRequested && _logoutReason == null) return;
    _unauthorizedLogoutRequested = false;
    _logoutReason = null;
    notifyListeners();
  }

  void dismissReason() {
    if (_logoutReason == null) return;
    _logoutReason = null;
    notifyListeners();
  }

  @override
  void dispose() {
    unawaited(_licenseAccessChanges.close());
    super.dispose();
  }
}

final authSessionEventsProvider = ChangeNotifierProvider<AuthSessionEvents>((
  ref,
) {
  final events = AuthSessionEvents();
  return events;
});
