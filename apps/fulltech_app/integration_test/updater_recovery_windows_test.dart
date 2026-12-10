import 'dart:convert';
import 'dart:io';

import 'package:daleventa_pos/core/app_update/app_update_controller.dart';
import 'package:daleventa_pos/core/app_update/app_update_models.dart';
import 'package:daleventa_pos/core/app_update/app_update_repository.dart';
import 'package:daleventa_pos/core/app_update/update_trust_policy.dart';
import 'package:daleventa_pos/core/app_update/app_update_release_signals.dart';
import 'package:daleventa_pos/core/api/env.dart';
import 'package:daleventa_pos/core/auth/auth_provider.dart';
import 'package:daleventa_pos/core/auth/token_storage.dart';
import 'package:daleventa_pos/core/models/user_model.dart';
import 'package:daleventa_pos/core/realtime/operations_realtime_service.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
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

class _FixtureStorage extends TokenStorage {
  _FixtureStorage(this.token);
  final String token;
  @override
  Future<String?> getAccessToken() async => token;
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('native Windows receives a real release socket signal and checks once without installing', (tester) async {
    final target = Uri.parse(Env.apiBaseUrl);
    expect(target.host, '127.0.0.1');
    expect(target.port, 4004);
    final dio = Dio(BaseOptions(connectTimeout: const Duration(seconds:5), receiveTimeout: const Duration(seconds:5)));
    final installer = fixture.FakeAppUpdateInstaller();
    final controller = AppUpdateController(
      _LocalRepository(dio, [target.resolve('/api/app-updates/check')]),
      fixture.FakeUpdatePersistence(), const fixture.FakeRestartGuard(true),
      fixture.FakeUpdateDownloader(), const fixture.FakeUpdateVerifier(),
      fixture.FakeUpdateSignatureVerifier(), installer,
      const UpdateTrustPolicy(allowUnsignedProduction:false, allowedHosts:{'127.0.0.1'}),
    );
    OperationsRealtimeService? realtime;
    ProviderContainer? container;
    try {
      await tester.runAsync(() async {
      final session=(await dio.get<Map<String,dynamic>>('${target.origin}/fixture-session')).data!;
      realtime=OperationsRealtimeService(_FixtureStorage(session['token'] as String));
      container=ProviderContainer(overrides:[appUpdateProvider.overrideWith((_)=>controller),
        operationsRealtimeServiceProvider.overrideWithValue(realtime!)]);
      container!.read(appUpdateReleaseSignalsProvider);
      await controller.checkNow();
      await realtime!.connect(AuthState(initialized:true,isAuthenticated:true,user:UserModel(
        id:session['userId'] as String,companyId:session['companyId'] as String,
        email:'fixture@example.test',nombreCompleto:'Fixture',telefono:'',role:'ADMIN')));
      for(var i=0;i<50;i++) {
        if((await dio.get<Map<String,dynamic>>('${target.origin}/fixture-stats')).data!['connections']==1) break;
        await Future<void>.delayed(const Duration(milliseconds:100));
      }
      await dio.post('${target.origin}/fixture-publish');
      for(var i=0;i<70;i++) {
        if((await dio.get<Map<String,dynamic>>('${target.origin}/fixture-stats')).data!['checks']==2) break;
        await Future<void>.delayed(const Duration(milliseconds:100));
      }
      expect((await dio.get<Map<String,dynamic>>('${target.origin}/fixture-stats')).data!['checks'],2);
      await dio.post('${target.origin}/fixture-publish');
      await Future<void>.delayed(const Duration(seconds:4));
      expect((await dio.get<Map<String,dynamic>>('${target.origin}/fixture-stats')).data!['checks'],2);
    });
    expect(installer.launches,0);
    expect(controller.state.blocksUsage,isFalse);
    } finally {
      realtime?.disconnect();
      if (container != null) { container!.dispose(); }
      else { controller.dispose(); }
      dio.close(force:true);
    }
  },skip:!Platform.isWindows || !const bool.fromEnvironment('UPDATER_SIGNAL_UAT'), timeout:const Timeout(Duration(seconds:40)));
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
