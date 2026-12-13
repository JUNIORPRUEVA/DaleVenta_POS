import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:daleventa_pos/core/auth/admin_authorization_session.dart';
import 'package:daleventa_pos/core/auth/auth_provider.dart';
import 'package:daleventa_pos/core/auth/auth_repository.dart';
import 'package:daleventa_pos/core/auth/token_storage.dart';
import 'package:daleventa_pos/core/models/user_model.dart';
import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  for (final quote in [false, true]) {
    test(
      'document PINs survive the eight-token cap with eight older scopes (quote=$quote)',
      () async {
        final container = ProviderContainer(
          overrides: [tokenStorageProvider.overrideWithValue(_Storage())],
        );
        addTearDown(container.dispose);
        container
            .read(authStateProvider.notifier)
            .setUser(_user, persistSnapshot: false);
        final controller = container.read(adminAuthorizationProvider.notifier);
        for (final permission in const [
          'addStock',
          'editProducts',
          'refundSales',
          'cancelSales',
          'createFiscalInvoices',
          'manageWarehouses',
          'manageUsers',
          'manageSettings',
        ]) {
          controller.authorizeAction(
            const Duration(minutes: 5),
            'fixture-$permission',
            permissionName: permission,
          );
        }
        controller.authorizeAction(
          const Duration(minutes: 5),
          'fixture-discount',
          permissionName: 'applyDiscounts',
        );
        if (quote) {
          controller.authorizeAction(
            const Duration(minutes: 5),
            'fixture-list',
            permissionName: 'selectManualPriceList',
          );
          controller.authorizeAction(
            const Duration(minutes: 5),
            'fixture-quote',
            permissionName: 'viewQuotes',
          );
          controller.authorizeRoute(
            const Duration(minutes: 5),
            'fixture-route',
            '/api/cotizaciones',
          );
        }
        final dio = container.read(dioProvider);
        final adapter = _Adapter();
        dio.httpClientAdapter = adapter;
        addTearDown(() => dio.close(force: true));
        await dio.post(
          quote ? '/api/cotizaciones' : '/api/sales',
          data: {},
          options: Options(
            extra: {
              'skipConnectivityCheck': true,
              'disableOfflineCache': true,
              'skipLoader': true,
            },
          ),
        );
        final headers = adapter.requests.single.headers;
        final sent =
            (jsonDecode(headers['x-admin-authorizations'] as String) as List)
                .cast<String>();
        expect(sent.length, 8);
        expect(sent.first, 'fixture-discount');
        expect(sent, contains('fixture-discount'));
        expect(controller.hasActionAuthorizationFor('applyDiscounts'), isFalse);
        if (quote) {
          expect(
            sent,
            containsAll(['fixture-list', 'fixture-quote', 'fixture-route']),
          );
          expect(
            controller.hasActionAuthorizationFor('selectManualPriceList'),
            isFalse,
          );
          expect(controller.hasActionAuthorizationFor('viewQuotes'), isFalse);
          expect(controller.isAuthorizedForRoute('/api/cotizaciones'), isTrue);
        }
        expect(controller.hasActionAuthorizationFor('addStock'), isTrue);
        expect(sent, isNot(contains('fixture-addStock')));
        expect(controller.hasActionAuthorizationFor('manageSettings'), isFalse);
        expect(sent, contains('fixture-manageSettings'));
      },
    );
  }
  test(
    'real Dio wiring sends scoped bundles and consumes only sent grants on failure',
    () async {
      final container = ProviderContainer(
        overrides: [tokenStorageProvider.overrideWithValue(_Storage())],
      );
      addTearDown(container.dispose);
      container
          .read(authStateProvider.notifier)
          .setUser(_user, persistSnapshot: false);
      final controller = container.read(adminAuthorizationProvider.notifier);
      final dio = container.read(dioProvider);
      final adapter = _Adapter();
      dio.httpClientAdapter = adapter;
      addTearDown(() => dio.close(force: true));
      controller.authorizeAction(
        const Duration(minutes: 5),
        'list-fixture',
        permissionName: 'selectManualPriceList',
      );
      controller.authorizeAction(
        const Duration(minutes: 5),
        'discount-old-fixture',
        permissionName: 'applyDiscounts',
      );
      controller.authorizeAction(
        const Duration(minutes: 5),
        'quote-fixture',
        permissionName: 'viewQuotes',
      );
      final options = Options(
        extra: {
          'skipConnectivityCheck': true,
          'disableOfflineCache': true,
          'skipLoader': true,
        },
      );

      await dio.post(
        '/api/price-lists/resolve-line',
        data: {},
        options: options,
      );
      expect(
        adapter.requests.single.headers['x-admin-authorization'],
        'quote-fixture',
      );
      expect(controller.hasActionAuthorizationFor('viewQuotes'), isTrue);
      expect(controller.hasActionAuthorizationFor('applyDiscounts'), isTrue);

      final reached = Completer<void>();
      final release = Completer<void>();
      adapter.beforeResponse = () async {
        reached.complete();
        await release.future;
      };
      adapter.status = 403;
      final request = dio.post('/api/sales', data: {}, options: options);
      final failure = expectLater(request, throwsA(isA<DioException>()));
      await reached.future;
      final headers = adapter.requests.last.headers;
      expect(
        jsonDecode(headers['x-admin-authorizations'] as String),
        containsAll(['list-fixture', 'discount-old-fixture']),
      );
      expect(
        headers['x-admin-authorizations'],
        isNot(contains('quote-fixture')),
      );
      controller.authorizeAction(
        const Duration(minutes: 5),
        'discount-old-fixture',
        permissionName: 'applyDiscounts',
      );
      release.complete();
      await failure;
      expect(
        controller.hasActionAuthorizationFor('selectManualPriceList'),
        isFalse,
      );
      expect(controller.hasActionAuthorizationFor('applyDiscounts'), isTrue);
      expect(controller.hasActionAuthorizationFor('viewQuotes'), isTrue);
    },
  );
}

final _user = UserModel(
  id: 'user-fixture',
  email: 'fixture@example.invalid',
  nombreCompleto: 'Fixture',
  telefono: '',
  role: 'CAJERO',
  companyId: 'company-fixture',
);

class _Storage extends TokenStorage {
  @override
  Future<String?> getAccessToken() async => null;
  @override
  Future<UserModel?> getUserSnapshot() async => _user;
}

class _Adapter implements HttpClientAdapter {
  final requests = <RequestOptions>[];
  int status = 200;
  Future<void> Function()? beforeResponse;
  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    await beforeResponse?.call();
    return ResponseBody.fromString(
      '{}',
      status,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}
