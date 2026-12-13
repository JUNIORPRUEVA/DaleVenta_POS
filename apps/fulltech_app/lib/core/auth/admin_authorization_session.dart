import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'auth_provider.dart';

enum AdminAuthorizationScope { action, route }

final adminAuthorizationNowProvider = Provider<DateTime Function()>(
  (ref) => DateTime.now,
);

class AdminAuthorizationState {
  const AdminAuthorizationState({
    this.authorizedUntil,
    this.token,
    this.scope = AdminAuthorizationScope.action,
    this.routePath,
    this.userId,
    this.companyId,
    this.singleUse = true,
    this.permissionName,
    this.actionAuthorizations = const {},
    this.routeAuthorization,
  });

  final DateTime? authorizedUntil;
  final String? token;
  final AdminAuthorizationScope scope;
  final String? routePath;
  final String? userId;
  final String? companyId;
  final bool singleUse;
  final String? permissionName;
  final Map<String, AdminAuthorizationState> actionAuthorizations;
  final AdminAuthorizationState? routeAuthorization;

  bool get isAuthorized {
    final until = authorizedUntil;
    return token != null && until != null && until.isAfter(DateTime.now());
  }

  bool get isActionAuthorization =>
      isAuthorized && scope == AdminAuthorizationScope.action;

  bool isAuthorizedForRoute(String location) {
    if (scope != AdminAuthorizationScope.route) {
      return routeAuthorization?.isAuthorizedForRoute(location) ?? false;
    }
    if (!isAuthorized) return false;
    final expected = routePath;
    if (expected == null || expected.isEmpty) return false;
    return _normalizePath(location) == expected;
  }

  bool canAttachToRequest(String location, {String? method}) {
    if (!isAuthorized) return false;
    if (scope == AdminAuthorizationScope.action) {
      return _actionMatchesRequest(permissionName, location, method);
    }
    return isAuthorizedForRoute(location);
  }
}

final adminAuthorizationProvider =
    StateNotifierProvider<
      AdminAuthorizationController,
      AdminAuthorizationState
    >((ref) => AdminAuthorizationController(ref));

class AdminAuthorizationController
    extends StateNotifier<AdminAuthorizationState> {
  AdminAuthorizationController(this._ref)
    : super(const AdminAuthorizationState()) {
    _ref.listen<AuthState>(authStateProvider, (previous, next) {
      if (previous?.user?.id != next.user?.id ||
          previous?.user?.companyId != next.user?.companyId ||
          !next.isAuthenticated) {
        clear();
      }
    });
  }

  final Ref _ref;
  Timer? _expiryTimer;

  bool get isAuthorized =>
      _matchesCurrentPrincipal() && _isStateAuthorizedAt(_now());
  bool get hasActionAuthorization =>
      _matchesCurrentPrincipal() && _validActions().isNotEmpty;

  bool hasActionAuthorizationFor(String permissionName) =>
      _matchesCurrentPrincipal() &&
      _validActions().values.any(
        (grant) => grant.permissionName == permissionName,
      );

  void authorizeFor(Duration duration, String token) {
    authorizeAction(duration, token);
  }

  void authorizeAction(
    Duration duration,
    String token, {
    String? permissionName,
  }) {
    final capped = _capDuration(duration);
    final user = _ref.read(authStateProvider).user;
    final grant = AdminAuthorizationState(
      authorizedUntil: _now().add(capped),
      token: token,
      scope: AdminAuthorizationScope.action,
      userId: user?.id,
      companyId: user?.companyId,
      singleUse: true,
      permissionName: permissionName,
    );
    final actions = _matchesCurrentPrincipal()
        ? _validActions()
        : <String, AdminAuthorizationState>{};
    final key = permissionName ?? '__legacy__';
    actions.remove(key);
    actions[key] = grant;
    _publish(grant, actions);
  }

  void authorizeRoute(Duration duration, String token, String location) {
    final capped = _capDuration(duration);
    final user = _ref.read(authStateProvider).user;
    state = AdminAuthorizationState(
      authorizedUntil: _now().add(capped),
      token: token,
      scope: AdminAuthorizationScope.route,
      routePath: _normalizePath(location),
      userId: user?.id,
      companyId: user?.companyId,
      singleUse: false,
      actionAuthorizations: _matchesCurrentPrincipal()
          ? _validActions()
          : const {},
    );
    _scheduleNextExpiry();
  }

  bool isAuthorizedForRoute(String location) =>
      _matchesCurrentPrincipal() && _stateMatchesRoute(location);

  String? tokenForRequest(String location, {String? method}) {
    final tokens = tokensForRequest(location, method: method);
    return tokens.isEmpty ? null : tokens.first;
  }

  List<String> tokensForRequest(String location, {String? method}) {
    if (!_matchesCurrentPrincipal()) return const [];
    final tokens = <String>{};
    final actions = _validActions();
    final documentWrite = _isDiscountDocumentWrite(location, method);
    if (documentWrite) {
      for (final permission in const [
        'applyDiscounts',
        'selectManualPriceList',
        'viewSales',
        'viewQuotes',
      ]) {
        final grant = actions[permission];
        if (grant != null &&
            _actionMatchesRequest(permission, location, method)) {
          tokens.add(grant.token!);
        }
      }
      if (_stateMatchesRoute(location)) tokens.add(_validRoute()!.token!);
    }
    final remaining = documentWrite
        ? actions.values.toList(growable: false).reversed
        : actions.values;
    for (final grant in remaining) {
      if (_actionMatchesRequest(grant.permissionName, location, method)) {
        tokens.add(grant.token!);
      }
    }
    if (_stateMatchesRoute(location)) {
      tokens.add(_validRoute()!.token!);
    }
    return tokens.toList(growable: false);
  }

  List<String> consumableTokensForRequest(String location, {String? method}) {
    if (!_matchesCurrentPrincipal() ||
        const ['GET', 'HEAD', 'OPTIONS'].contains(method?.toUpperCase())) {
      return const [];
    }
    return [
      for (final grant in _validActions().values)
        if (_actionMatchesRequest(grant.permissionName, location, method) &&
            (_isDiscountDocumentWrite(location, method) ||
                !const [
                  'applyDiscounts',
                  'selectManualPriceList',
                  'viewQuotes',
                  'viewSales',
                ].contains(grant.permissionName)))
          grant.token!,
    ];
  }

  void consumeActionAuthorization({String? permissionName}) {
    if (!_matchesCurrentPrincipal()) return clear();
    final actions = _validActions();
    if (permissionName != null) {
      actions.remove(permissionName);
    } else if (state.scope == AdminAuthorizationScope.action) {
      actions.removeWhere((_, grant) => grant.token == state.token);
    }
    _publishRemaining(actions);
  }

  void consumeSentActionAuthorizations(Iterable<String> tokens) {
    if (!_matchesCurrentPrincipal()) return clear();
    final sent = tokens.toSet();
    final actions = _validActions()
      ..removeWhere((_, grant) => sent.contains(grant.token));
    _publishRemaining(actions);
  }

  List<AdminAuthorizationState> actionGrantsForTokens(Iterable<String> tokens) {
    if (!_matchesCurrentPrincipal()) return const [];
    final selected = tokens.toSet();
    return _validActions().values
        .where((grant) => selected.contains(grant.token))
        .toList(growable: false);
  }

  void consumeSentActionGrants(Iterable<AdminAuthorizationState> sentGrants) {
    if (!_matchesCurrentPrincipal()) return clear();
    final sent = sentGrants.toList(growable: false);
    final actions = _validActions()
      ..removeWhere((_, grant) => sent.any((old) => identical(old, grant)));
    _publishRemaining(actions);
  }

  void clearIfInvalidForLocation(String location) {
    if (!_matchesCurrentPrincipal()) {
      clear();
      return;
    }
    if (_validRoute() != null && !_stateMatchesRoute(location)) {
      _publishRemaining(_validActions(), keepRoute: false);
    } else {
      clearIfExpired();
    }
  }

  void clearIfExpired() {
    if (!_matchesCurrentPrincipal()) {
      clear();
      return;
    }
    _publishRemaining(_validActions());
  }

  void clear() {
    _expiryTimer?.cancel();
    _expiryTimer = null;
    state = const AdminAuthorizationState();
  }

  @override
  void dispose() {
    _expiryTimer?.cancel();
    super.dispose();
  }

  Duration _capDuration(Duration duration) {
    const maxDuration = Duration(minutes: 20);
    if (duration <= Duration.zero) return Duration.zero;
    return duration > maxDuration ? maxDuration : duration;
  }

  void _scheduleNextExpiry() {
    _expiryTimer?.cancel();
    final now = _now();
    final deadlines = [
      if (_primaryAuthorizedAt(now)) state.authorizedUntil!,
      if (_validRoute() != null) _validRoute()!.authorizedUntil!,
      for (final grant in _validActions().values) grant.authorizedUntil!,
    ]..sort();
    if (deadlines.isEmpty) return;
    _expiryTimer = Timer(deadlines.first.difference(now), clearIfExpired);
  }

  DateTime _now() => _ref.read(adminAuthorizationNowProvider)();

  bool _isStateAuthorizedAt(DateTime now) {
    return _primaryAuthorizedAt(now) ||
        _validActions().isNotEmpty ||
        _validRoute() != null;
  }

  bool _primaryAuthorizedAt(DateTime now) {
    final until = state.authorizedUntil;
    return state.token != null && until != null && until.isAfter(now);
  }

  Map<String, AdminAuthorizationState> _validActions() => {
    for (final entry in state.actionAuthorizations.entries)
      if (entry.value.token != null &&
          entry.value.authorizedUntil?.isAfter(_now()) == true &&
          entry.value.userId == state.userId &&
          entry.value.companyId == state.companyId)
        entry.key: entry.value,
  };

  void _publishRemaining(
    Map<String, AdminAuthorizationState> actions, {
    bool keepRoute = true,
  }) {
    final route = keepRoute ? _validRoute() : null;
    if (route != null) {
      _publish(route, actions);
    } else if (actions.isNotEmpty) {
      _publish(actions.values.last, actions, retainRoute: false);
    } else {
      clear();
    }
  }

  void _publish(
    AdminAuthorizationState primary,
    Map<String, AdminAuthorizationState> actions, {
    bool retainRoute = true,
  }) {
    final route = primary.scope == AdminAuthorizationScope.route
        ? null
        : retainRoute
        ? _validRoute()
        : null;
    state = AdminAuthorizationState(
      authorizedUntil: primary.authorizedUntil,
      token: primary.token,
      scope: primary.scope,
      routePath: primary.routePath,
      userId: primary.userId,
      companyId: primary.companyId,
      singleUse: primary.singleUse,
      permissionName: primary.permissionName,
      actionAuthorizations: Map.unmodifiable(actions),
      routeAuthorization: route,
    );
    _scheduleNextExpiry();
  }

  bool _stateMatchesRoute(String location) {
    final expected = _validRoute()?.routePath;
    return expected != null &&
        expected.isNotEmpty &&
        _normalizePath(location) == expected;
  }

  AdminAuthorizationState? _validRoute() {
    final route = state.scope == AdminAuthorizationScope.route
        ? state
        : state.routeAuthorization;
    return route?.token != null &&
            route?.authorizedUntil?.isAfter(_now()) == true &&
            route?.userId == state.userId &&
            route?.companyId == state.companyId
        ? route
        : null;
  }

  bool _matchesCurrentPrincipal() {
    if (state.token == null && state.authorizedUntil == null) return true;
    final user = _ref.read(authStateProvider).user;
    return user != null &&
        user.id == state.userId &&
        user.companyId == state.companyId;
  }
}

String _normalizePath(String location) {
  final trimmed = location.trim();
  if (trimmed.isEmpty) return trimmed;
  return Uri.tryParse(trimmed)?.path ?? trimmed.split('?').first;
}

bool _isDiscountDocumentWrite(String location, String? method) {
  final verb = method?.toUpperCase();
  final path = _normalizePath(location).replaceFirst(RegExp(r'/$'), '');
  if (verb == 'POST') {
    return const {
      '/sales',
      '/api/sales',
      '/cotizaciones',
      '/api/cotizaciones',
    }.contains(path);
  }
  if (verb != 'PATCH' && verb != 'PUT') return false;
  return RegExp(
    r'^/(?:api/)?cotizaciones/[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[1-5][0-9a-fA-F]{3}-[89abAB][0-9a-fA-F]{3}-[0-9a-fA-F]{12}$',
  ).hasMatch(path);
}

bool _actionMatchesRequest(
  String? permission,
  String location,
  String? method,
) {
  if (permission == 'applyDiscounts') {
    return _isDiscountDocumentWrite(location, method);
  }
  if (permission == 'selectManualPriceList') {
    return _isDiscountDocumentWrite(location, method);
  }
  if (permission == 'viewQuotes') {
    return (_isDiscountDocumentWrite(location, method) &&
            _normalizePath(location).contains('/cotizaciones')) ||
        _isPriceLookup(location, method);
  }
  if (permission == 'viewSales') {
    return (method?.toUpperCase() == 'POST' &&
            RegExp(
              r'^/(?:api/)?sales/?$',
            ).hasMatch(_normalizePath(location))) ||
        _isPriceLookup(location, method);
  }
  return true;
}

bool _isPriceLookup(String location, String? method) =>
    method?.toUpperCase() == 'POST' &&
    RegExp(
      r'^/(?:api/)?price-lists/resolve-line/?$',
    ).hasMatch(_normalizePath(location));
