import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:daleventa_pos/core/app_update/app_update_controller.dart';
import 'package:daleventa_pos/core/app_update/app_update_models.dart';
import 'package:daleventa_pos/core/app_update/app_update_repository.dart';
import 'package:daleventa_pos/core/app_update/update_check_failure.dart';
import 'package:daleventa_pos/core/app_update/update_trust_policy.dart';
import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:flutter_test/flutter_test.dart';

import 'app_update_controller_test.dart' as fixture;

const installed = InstalledReleaseInfo(
  platform: ReleasePlatform.windows,
  currentVersion: '1.0.9',
  currentBuild: 153,
);

class _LoopbackHttpOverrides extends HttpOverrides {}

class _Adapter implements HttpClientAdapter {
  _Adapter(this.reply);
  final Object Function(RequestOptions, int) reply;
  final requests = <RequestOptions>[];
  @override
  void close({bool force = false}) {}
  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    final result = reply(options, requests.length);
    if (result is Exception) throw result;
    if (result is ResponseBody) return result;
    return ResponseBody.fromString(
      jsonEncode(result),
      200,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }
}

class _RecoveringRepository extends fixture.FakeAppUpdateRepository {
  _RecoveringRepository() : super(installedRelease: installed);
  Object? failure = const SocketException(
    'synthetic DNS outage',
    osError: OSError('synthetic', 11001),
  );
  int requests = 0;
  @override
  Future<UpdateManifest> checkForUpdate(
    InstalledReleaseInfo installedRelease,
  ) async {
    requests++;
    if (failure != null) throw failure!;
    return UpdateManifest.noUpdate();
  }
}

class _PendingRepository extends fixture.FakeAppUpdateRepository {
  _PendingRepository() : super(installedRelease: installed);
  final result = Completer<UpdateManifest>();
  final started = Completer<void>();
  @override
  Future<UpdateManifest> checkForUpdate(InstalledReleaseInfo installedRelease) {
    started.complete();
    return result.future;
  }
}

AppUpdateController _app(fixture.FakeAppUpdateRepository repository) =>
    AppUpdateController(
      repository,
      fixture.FakeUpdatePersistence(),
      const fixture.FakeRestartGuard(true),
      fixture.FakeUpdateDownloader(),
      const fixture.FakeUpdateVerifier(),
      fixture.FakeUpdateSignatureVerifier(),
      fixture.FakeAppUpdateInstaller(),
      const UpdateTrustPolicy(
        allowUnsignedProduction: false,
        allowedHosts: {'downloads.example.com'},
      ),
    );

void main() {
  test('HTML 200 backup retains the original DNS failure and remains recoverable', () async {
    final adapter = _Adapter((options, attempt) => attempt == 1
      ? DioException.connectionError(requestOptions:options, reason:'synthetic DNS',
          error:const SocketException('synthetic lookup', osError:OSError('DNS',11001)))
      : ResponseBody.fromString('<!doctype html><title>Website</title>',200,
          headers:{Headers.contentTypeHeader:['text/html']}));
    final dio = Dio()..httpClientAdapter = adapter;
    addTearDown(dio.close);
    final repo = AppUpdateRepository(dio:dio,
      checkEndpoints:[Uri.parse('https://primary.example/check'),Uri.parse('https://backup.example/check')],
      delay:(_) async {});
    await expectLater(repo.checkForUpdate(installed), throwsA(predicate<Object>((e) =>
      isRecoverableUpdateCheck(e) && updateCheckFailureStage(e) == 'dns_11001')));
    expect(adapter.requests.length,2);
  });
  test(
    'legacy numeric-string manifest fields retain existing parser compatibility',
    () async {
      final adapter = _Adapter(
        (_, _) => {
          'updateAvailable': true,
          'version': '1.0.10',
          'buildNumber': '154',
          'fileSize': '1024',
          'fileName': 'fixture.exe',
          'sha256': 'a' * 64,
          'downloadUrl': 'https://downloads.example.com/fixture.exe',
          'signed': false,
          'publishedAt': '2026-12-04T00:00:00Z',
        },
      );
      final dio = Dio()..httpClientAdapter = adapter;
      addTearDown(dio.close);
      final result = await AppUpdateRepository(
        dio: dio,
        checkEndpoints: [Uri.parse('https://primary.example/check')],
      ).checkForUpdate(installed);
      expect(result.buildNumber, 154);
      expect(result.fileSize, 1024);
      expect(adapter.requests.length, 1);
    },
  );
  test(
    'closing the controller during an in-flight failed GET cannot update disposed state',
    () async {
      final repo = _PendingRepository();
      final controller = _app(repo);
      final pending = controller.checkNow(force: true);
      await repo.started.future;
      controller.dispose();
      repo.result.completeError(
        const SocketException('synthetic disconnect after close'),
      );
      await expectLater(pending, completes);
    },
  );
  test('Windows DNS 11001 is diagnosed separately from HTTP and TLS', () {
    const dns = SocketException(
      'synthetic',
      osError: OSError('synthetic', 11001),
    );
    expect(updateCheckFailureStage(dns), 'dns_11001');
    expect(isRecoverableUpdateCheck(dns), isTrue);
  });
  test('only the official backend gets the fixed HTTPS updater backup', () {
    final urls = AppUpdateRepository.endpointsFor(
      'https://daleventapos-backend.gcdndd.easypanel.host',
    );
    expect(urls.length, 2);
    expect(urls.last.toString(), AppUpdateRepository.productionBackup);
    expect(AppUpdateRepository.endpointsFor('http://127.0.0.1:4000').length, 1);
    expect(AppUpdateRepository.endpointsFor('https://other.example').length, 1);
    expect(
      AppUpdateRepository.endpointsFor(
        'https://daleventapos-backend.gcdndd.easypanel.host',
        allowProductionBackup: false,
      ).length,
      1,
    );
  });

  test(
    'DNS failure recovers through backup with bounded GET attempts',
    () async {
      final adapter = _Adapter(
        (options, attempt) => attempt == 1
            ? DioException.connectionError(
                requestOptions: options,
                reason: 'synthetic DNS',
                error: const SocketException(
                  'synthetic DNS',
                  osError: OSError('synthetic', 11001),
                ),
              )
            : {'updateAvailable': false},
      );
      final dio = Dio()..httpClientAdapter = adapter;
      addTearDown(dio.close);
      final waits = <Duration>[];
      final repo = AppUpdateRepository(
        dio: dio,
        checkEndpoints: [
          Uri.parse('https://primary.example/check'),
          Uri.parse('https://backup.example/check'),
        ],
        delay: (delay) async {
          waits.add(delay);
        },
      );
      expect((await repo.checkForUpdate(installed)).updateAvailable, isFalse);
      expect(adapter.requests.map((r) => r.uri.host), [
        'primary.example',
        'backup.example',
      ]);
      expect(
        adapter.requests.every(
          (r) => r.method == 'GET' && r.headers['Authorization'] == null,
        ),
        isTrue,
      );
      expect(adapter.requests.last.queryParameters['build'], 153);
      expect(waits, [const Duration(milliseconds: 500)]);
    },
  );

  test('continuous DNS outage stops after three requests', () async {
    final adapter = _Adapter(
      (options, _) => DioException.connectionError(
        requestOptions: options,
        reason: 'synthetic DNS',
      ),
    );
    final dio = Dio()..httpClientAdapter = adapter;
    addTearDown(dio.close);
    final repo = AppUpdateRepository(
      dio: dio,
      checkEndpoints: [Uri.parse('https://primary.example/check')],
      delay: (_) async {},
    );
    await expectLater(
      repo.checkForUpdate(installed),
      throwsA(isA<DioException>()),
    );
    expect(adapter.requests.length, 3);
  });

  test(
    'missing fallback after PWA rollback retains the original recoverable failure',
    () async {
      final adapter = _Adapter(
        (options, attempt) => attempt == 1
            ? DioException.connectionError(
                requestOptions: options,
                reason: 'synthetic DNS',
              )
            : DioException.badResponse(
                statusCode: 404,
                requestOptions: options,
                response: Response(requestOptions: options, statusCode: 404),
              ),
      );
      final dio = Dio()..httpClientAdapter = adapter;
      addTearDown(dio.close);
      final repo = AppUpdateRepository(
        dio: dio,
        checkEndpoints: [
          Uri.parse('https://primary.example/check'),
          Uri.parse('https://backup.example/check'),
        ],
        delay: (_) async {},
      );
      await expectLater(
        repo.checkForUpdate(installed),
        throwsA(
          predicate<Object>(
            (error) =>
                isRecoverableUpdateCheck(error) &&
                error is DioException &&
                error.response == null,
          ),
        ),
      );
      expect(adapter.requests.length, 2);
    },
  );

  for (final status in [401, 403, 404, 429]) {
    test('HTTP $status never bypasses failure with another endpoint', () async {
      final adapter = _Adapter(
        (options, _) => DioException.badResponse(
          statusCode: status,
          requestOptions: options,
          response: Response(requestOptions: options, statusCode: status),
        ),
      );
      final dio = Dio()..httpClientAdapter = adapter;
      addTearDown(dio.close);
      final repo = AppUpdateRepository(
        dio: dio,
        checkEndpoints: [
          Uri.parse('https://primary.example/check'),
          Uri.parse('https://backup.example/check'),
        ],
        delay: (_) async {},
      );
      await expectLater(
        repo.checkForUpdate(installed),
        throwsA(isA<DioException>()),
      );
      expect(adapter.requests.length, 1);
    });
  }

  test(
    'TLS, cancellation and malformed manifests are not recoverable network errors',
    () async {
      final request = RequestOptions(path: 'https://primary.example/check');
      expect(
        isRecoverableUpdateCheck(
          DioException(
            requestOptions: request,
            type: DioExceptionType.badCertificate,
          ),
        ),
        isFalse,
      );
      expect(
        isRecoverableUpdateCheck(
          DioException(requestOptions: request, type: DioExceptionType.cancel),
        ),
        isFalse,
      );
      expect(
        isRecoverableUpdateCheck(
          DioException.connectionError(
            requestOptions: request,
            reason: 'TLS',
            error: const HandshakeException('synthetic untrusted certificate'),
          ),
        ),
        isFalse,
      );
      final adapter = _Adapter((_, _) => {'unexpected': true});
      final dio = Dio()..httpClientAdapter = adapter;
      addTearDown(dio.close);
      await expectLater(
        AppUpdateRepository(
          dio: dio,
          checkEndpoints: [Uri.parse('https://primary.example/check')],
        ).checkForUpdate(installed),
        throwsA(isA<FormatException>()),
      );
      expect(adapter.requests.length, 1);
    },
  );

  test(
    'an untrusted primary certificate never sends a request to the backup',
    () async {
      final adapter = _Adapter(
        (options, _) => DioException(
          requestOptions: options,
          type: DioExceptionType.badCertificate,
        ),
      );
      final dio = Dio()..httpClientAdapter = adapter;
      addTearDown(dio.close);
      final repo = AppUpdateRepository(
        dio: dio,
        checkEndpoints: [
          Uri.parse('https://primary.example/check'),
          Uri.parse('https://backup.example/check'),
        ],
        delay: (_) async {},
      );
      await expectLater(
        repo.checkForUpdate(installed),
        throwsA(isA<DioException>()),
      );
      expect(adapter.requests.length, 1);
    },
  );

  test(
    'real loopback HTTP providers recover from 503 to valid JSON without authentication',
    () async {
      final primary = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final backup = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => primary.close(force: true));
      addTearDown(() => backup.close(force: true));
      primary.listen((request) async {
        request.response.statusCode = 503;
        await request.response.close();
      });
      var backups = 0;
      backup.listen((request) async {
        backups++;
        expect(request.method, 'GET');
        expect(request.headers.value('Authorization'), isNull);
        expect(request.uri.queryParameters['build'], '153');
        request.response.headers.contentType = ContentType.json;
        request.response.write(jsonEncode({'updateAvailable': false}));
        await request.response.close();
      });
      final dio = Dio()
        ..httpClientAdapter = IOHttpClientAdapter(
          createHttpClient: () => HttpOverrides.runWithHttpOverrides(
            HttpClient.new,
            _LoopbackHttpOverrides(),
          ),
        );
      addTearDown(dio.close);
      final repo = AppUpdateRepository(
        dio: dio,
        checkEndpoints: [
          Uri.parse('http://127.0.0.1:${primary.port}/check'),
          Uri.parse('http://127.0.0.1:${backup.port}/check'),
        ],
        delay: (_) async {},
      );
      expect((await repo.checkForUpdate(installed)).updateAvailable, isFalse);
      expect(backups, 1);
    },
  );

  testWidgets('automatic recovery succeeds without another lifecycle event', (
    tester,
  ) async {
    final repo = _RecoveringRepository();
    final controller = _app(repo);
    addTearDown(controller.dispose);
    await controller.scheduleInitialCheck();
    await tester.pump(const Duration(seconds: 3));
    expect(repo.requests, 1);
    expect(controller.lastSuccessfulCheckAt, isNull);
    repo.failure = null;
    await tester.pump(const Duration(seconds: 15));
    expect(repo.requests, 2);
    expect(controller.lastSuccessfulCheckAt, isNotNull);
    expect(controller.state.persisted.lastUpdateResult, 'UP_TO_DATE');
    expect(controller.state.blocksUsage, isFalse);
    await tester.pump(const Duration(minutes: 20));
    expect(repo.requests, 2);
    controller.onForegroundChanged(false);
  });

  testWidgets(
    'persistent outage backs off and disposal cancels scheduled work',
    (tester) async {
      final repo = _RecoveringRepository();
      final controller = _app(repo);
      await controller.scheduleInitialCheck();
      await tester.pump(const Duration(seconds: 3));
      expect(repo.requests, 1);
      await tester.pump(const Duration(seconds: 15));
      expect(repo.requests, 2);
      await tester.pump(const Duration(seconds: 59));
      expect(repo.requests, 2);
      await tester.pump(const Duration(seconds: 1));
      expect(repo.requests, 3);
      controller.dispose();
      await tester.pump(const Duration(minutes: 30));
      expect(repo.requests, 3);
    },
  );

  testWidgets(
    'background pauses recovery and reachability accelerates a pending check',
    (tester) async {
      final repo = _RecoveringRepository();
      final controller = _app(repo);
      addTearDown(controller.dispose);
      await controller.scheduleInitialCheck();
      await tester.pump(const Duration(seconds: 3));
      controller.onForegroundChanged(false);
      await tester.pump(const Duration(minutes: 20));
      expect(repo.requests, 1);
      controller.onForegroundChanged(true);
      repo.failure = null;
      controller.onServerReachable();
      controller.onServerReachable();
      await tester.pump(const Duration(seconds: 1));
      expect(repo.requests, 2);
      expect(controller.state.blocksUsage, isFalse);
      controller.onForegroundChanged(false);
    },
  );
}
