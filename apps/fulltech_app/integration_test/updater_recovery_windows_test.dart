import 'dart:convert';
import 'dart:io';

import 'package:daleventa_pos/core/app_update/app_update_controller.dart';
import 'package:daleventa_pos/core/app_update/app_update_models.dart';
import 'package:daleventa_pos/core/app_update/app_update_repository.dart';
import 'package:daleventa_pos/core/app_update/update_trust_policy.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import '../test/core/app_update/app_update_controller_test.dart' as fixture;

class _LocalRepository extends AppUpdateRepository {
  _LocalRepository(Dio dio, List<Uri> endpoints)
    : super(dio: dio, checkEndpoints: endpoints);
  @override
  bool get isConfigured => true;
  @override
  Future<InstalledReleaseInfo?> readInstalledRelease() async =>
      const InstalledReleaseInfo(
        platform: ReleasePlatform.windows,
        currentVersion: '1.0.9',
        currentBuild: 153,
      );
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'Windows engine recovers public update GET using only isolated loopback providers',
    (tester) async {
      final primary = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final primaryPort = primary.port;
      await primary.close(force: true); // Actual native connection refusal.
      final backup = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => backup.close(force: true));
      var available = false;
      var requests = 0;
      final methods = <String>[];
      var receivedAuthorization = false;
      backup.listen((request) async {
        requests++;
        methods.add(request.method);
        receivedAuthorization |=
            request.headers.value(HttpHeaders.authorizationHeader) != null;
        request.response.headers.contentType = ContentType.json;
        request.response.statusCode = available ? 200 : 503;
        request.response.write(
          jsonEncode(
            available
                ? {'updateAvailable': false}
                : {'message': 'synthetic outage'},
          ),
        );
        await request.response.close();
      });
      final dio = Dio();
      addTearDown(() => dio.close(force: true));
      final repository = _LocalRepository(dio, [
        Uri.parse('http://127.0.0.1:$primaryPort/check'),
        Uri.parse('http://127.0.0.1:${backup.port}/desktop-updates/check'),
      ]);
      final installer = fixture.FakeAppUpdateInstaller();
      final controller = AppUpdateController(
        repository,
        fixture.FakeUpdatePersistence(),
        const fixture.FakeRestartGuard(true),
        fixture.FakeUpdateDownloader(),
        const fixture.FakeUpdateVerifier(),
        fixture.FakeUpdateSignatureVerifier(),
        installer,
        const UpdateTrustPolicy(
          allowUnsignedProduction: false,
          allowedHosts: {'127.0.0.1'},
        ),
      );
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: Center(child: Text('Updater laboratory · local only')),
          ),
        ),
      );
      // Native HTTP and recovery timers need the real event loop. Pumping
      // synthetic frames can stall when the desktop window stops receiving them.
      await tester.runAsync(() async {
        await controller.scheduleInitialCheck();
        for (
          var i = 0;
          i < 150 && controller.state.persisted.lastUpdateResult != 'CHECK_ERROR';
          i++
        ) {
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
      });
      expect(controller.state.persisted.lastUpdateResult, 'CHECK_ERROR');
      expect(controller.state.blocksUsage, isFalse);
      final failedRequests = requests;
      expect(
        failedRequests,
        2,
      ); // At most three requests: primary + backup twice.
      available = true;
      await tester.runAsync(() async {
        controller.onServerReachable();
        for (
          var i = 0;
          i < 100 && controller.lastSuccessfulCheckAt == null;
          i++
        ) {
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
      });
      expect(controller.lastSuccessfulCheckAt, isNotNull);
      expect(controller.state.persisted.lastUpdateResult, 'UP_TO_DATE');
      expect(controller.state.blocksUsage, isFalse);
      expect(requests, failedRequests + 1);
      expect(installer.launches, 0);
      expect(methods.every((method) => method == 'GET'), isTrue);
      expect(receivedAuthorization, isFalse);
      expect(find.text('Updater laboratory · local only'), findsOneWidget);
    },
    skip: !Platform.isWindows,
    timeout: const Timeout(Duration(minutes: 2)),
  );
}
