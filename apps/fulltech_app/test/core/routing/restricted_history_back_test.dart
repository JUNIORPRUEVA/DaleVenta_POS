import 'package:daleventa_pos/core/auth/app_permissions.dart';
import 'package:daleventa_pos/core/auth/auth_provider.dart';
import 'package:daleventa_pos/core/models/user_model.dart';
import 'package:daleventa_pos/core/routing/app_navigator.dart';
import 'package:daleventa_pos/core/routing/route_access.dart';
import 'package:daleventa_pos/core/routing/routes.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

class _FixedAuth extends AuthController {
  _FixedAuth(super.ref, UserModel user) {
    replace(user);
  }
  void replace(UserModel user) {
    state = AuthState(initialized: true, isAuthenticated: true, user: user);
  }
}

UserModel _user({bool billing = false, String role = 'CAJERO'}) => UserModel(
  id: 'navigation-fixture', email: 'navigation@example.test',
  nombreCompleto: 'Navigation fixture', telefono: '', role: role,
  companyId: 'company-fixture', userPermissions: {
    'viewQuotes': billing, 'viewClients': false, 'viewSales': true,
  },
);

void main() {
  tearDown(AppNavigator.resetBackHistoryForTesting);

  test('aliases are checked without changing permissions or an allowed alias', () {
    final restricted = _user();
    expect(RouteAccess.safeBackDestinationForUser(user: restricted,
      currentLocation: Routes.ventasLista, preferredLocation: Routes.registrarVenta), Routes.profile);
    expect(RouteAccess.safeBackDestinationForUser(user: restricted,
      currentLocation: Routes.ventasLista, preferredLocation: Routes.home), Routes.profile);
    expect(hasUserPermission(restricted, AppPermission.viewQuotes), isFalse);
    expect(RouteAccess.safeBackDestinationForUser(user: _user(billing: true),
      currentLocation: Routes.ventasLista, preferredLocation: Routes.registrarVenta), Routes.registrarVenta);
    expect(RouteAccess.safeBackDestinationForUser(user: restricted,
      currentLocation: Routes.ventasLista, preferredLocation: null), isNull);
  });

  for (final width in [390.0, 1280.0]) {
    for (final systemBack in [false, true]) {
      testWidgets('restricted history escapes at width=$width, systemBack=$systemBack', (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = Size(width, 800);
        addTearDown(tester.view.reset);
        await _exercise(tester, user: _user(), systemBack: systemBack,
          expected: Routes.profile);
      });
    }
  }

  testWidgets('an administrator retains normal access despite stored overrides', (tester) async {
    await _exercise(tester, user: _user(role: 'ADMIN'), expected: Routes.cotizaciones);
  });

  testWidgets('a permitted cashier keeps billing as the back destination', (tester) async {
    await _exercise(tester, user: _user(billing: true), expected: Routes.cotizaciones);
  });

  testWidgets('a permission change is rechecked on tap without reopening the screen', (tester) async {
    await _exercise(tester, user: _user(billing: true), revokeOnTap: true,
      expected: Routes.profile);
  });

  testWidgets('a fresh launch with the same restrictions still has a valid exit', (tester) async {
    await _exercise(tester, user: _user(), expected: Routes.profile);
    AppNavigator.resetBackHistoryForTesting();
    await _exercise(tester, user: _user(), expected: Routes.profile);
  });
}

Future<void> _exercise(WidgetTester tester, {required UserModel user,
  required String expected, bool systemBack = false, bool revokeOnTap = false}) async {
  late _FixedAuth auth;
  final router = GoRouter(initialLocation: Routes.ventasLista,
    redirect: (context, state) {
      final permission = RouteAccess.permissionForLocation(state.uri.path);
      if (permission != null && !hasUserPermission(auth.state.user, permission)) {
        return RouteAccess.defaultHomeForUser(auth.state.user);
      }
      return null;
    }, routes: [
      GoRoute(path: Routes.ventasLista, builder: (context, state) => Scaffold(
        appBar: AppBar(leading: AppNavigator.maybeBackButton(context)),
        body: TextButton(key: const ValueKey('system-back'),
          onPressed: () => AppNavigator.handleSystemBack(context), child: const Text('History fixture')))),
      GoRoute(path: Routes.registrarVenta, redirect: (context, state) => Routes.cotizaciones),
      GoRoute(path: Routes.home, redirect: (context, state) => RouteAccess.defaultHomeForUser(auth.state.user)),
      GoRoute(path: Routes.cotizaciones, builder: (context, state) => const Scaffold(body: Text('Billing fixture'))),
      GoRoute(path: Routes.profile, builder: (context, state) => const Scaffold(body: Text('Profile fixture'))),
    ]);
  // Construct the same initial auth state before the router first redirects.
  final container = ProviderContainer(overrides: [
    authStateProvider.overrideWith((ref) => auth = _FixedAuth(ref, user)),
  ]);
  container.read(authStateProvider);
  try {
    await tester.pumpWidget(UncontrolledProviderScope(container: container,
      child: MaterialApp.router(routerConfig: router)));
    await tester.pumpAndSettle();
    if (revokeOnTap) auth.replace(_user());
    await tester.tap(systemBack ? find.byKey(const ValueKey('system-back')) : find.byTooltip('Regresar'));
    await tester.pumpAndSettle();
    expect(router.routerDelegate.currentConfiguration.uri.path, expected);
    expect(tester.takeException(), isNull);
    expect(hasUserPermission(auth.state.user, AppPermission.viewQuotes),
      !revokeOnTap && (user.role == 'ADMIN' || user.userPermissions['viewQuotes'] == true));
  } finally {
    await tester.pumpWidget(const SizedBox.shrink());
    router.dispose();
    container.dispose();
  }
}
