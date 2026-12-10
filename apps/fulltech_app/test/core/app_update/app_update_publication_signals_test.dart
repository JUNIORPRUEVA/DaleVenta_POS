import 'dart:async';
import 'package:daleventa_pos/core/app_update/app_release_signal.dart';
import 'package:daleventa_pos/core/app_update/app_update_controller.dart';
import 'package:daleventa_pos/core/app_update/app_update_models.dart';
import 'package:daleventa_pos/core/app_update/update_trust_policy.dart';
import 'package:flutter_test/flutter_test.dart';
import 'app_update_controller_test.dart' as fixture;

const installed = InstalledReleaseInfo(platform: ReleasePlatform.windows,
    currentVersion: '1.0.9', currentBuild: 153);

class _PendingRepository extends fixture.FakeAppUpdateRepository {
  _PendingRepository() : super(installedRelease:installed);
  final first = Completer<UpdateManifest>();
  @override
  Future<UpdateManifest> checkForUpdate(InstalledReleaseInfo installedRelease) {
    checkCalls++;
    return checkCalls == 1 ? first.future : Future.value(UpdateManifest.noUpdate());
  }
}

AppUpdateController app(fixture.FakeAppUpdateRepository repo, {DateTime Function()? now}) =>
    AppUpdateController(repo, fixture.FakeUpdatePersistence(),
      const fixture.FakeRestartGuard(true), fixture.FakeUpdateDownloader(),
      const fixture.FakeUpdateVerifier(), fixture.FakeUpdateSignatureVerifier(),
      fixture.FakeAppUpdateInstaller(), const UpdateTrustPolicy(allowUnsignedProduction: false, allowedHosts: {}), now: now);

void main() {
  test('only a typed public Windows/stable signal is accepted', () {
    for (final payload in [null, {}, {'platform':'android', 'channel':'stable', 'buildNumber':154},
      {'platform':'windows', 'channel':'test', 'buildNumber':154},
      {'platform':'windows', 'channel':'stable', 'buildNumber':'154'},
      {'platform':'windows', 'channel':'stable', 'buildNumber':-1}]) {
      expect(AppReleaseSignal.parse(payload), isNull);
    }
    expect(AppReleaseSignal.parse({'platform':'windows', 'channel':'stable', 'buildNumber':154})?.buildNumber, 154);
  });

  testWidgets('installed/older signals do not query and repeated new signals check once', (tester) async {
    final repo = fixture.FakeAppUpdateRepository(installedRelease: installed);
    final controller = app(repo);
    addTearDown(controller.dispose);
    await controller.onReleasePublished(153);
    await controller.onReleasePublished(152);
    await tester.pump(const Duration(seconds:4));
    expect(repo.checkCalls, 0);
    await controller.onReleasePublished(154);
    await controller.onReleasePublished(154);
    await controller.onReleasePublished(155);
    await controller.onReleasePublished(154);
    await tester.pump(const Duration(seconds:4));
    expect(repo.checkCalls, 1);
    await controller.onReleasePublished(155);
    await tester.pump(const Duration(seconds:4));
    expect(repo.checkCalls, 1);
    expect(controller.state.blocksUsage, isFalse);
  });

  testWidgets('a hidden window retains the signal until foregrounded', (tester) async {
    final repo = fixture.FakeAppUpdateRepository(installedRelease: installed);
    final controller = app(repo);
    addTearDown(controller.dispose);
    controller.onForegroundChanged(false);
    await controller.onReleasePublished(154);
    await tester.pump(const Duration(minutes:1));
    expect(repo.checkCalls, 0);
    controller.onForegroundChanged(true);
    await tester.pump(const Duration(seconds:4));
    expect(repo.checkCalls, 1);
  });

  testWidgets('a publication received during another check is deferred, never lost or duplicated', (tester) async {
    final repo = _PendingRepository();
    final controller = app(repo);
    addTearDown(controller.dispose);
    final running = controller.checkNow();
    await tester.pump();
    await controller.onReleasePublished(154);
    await tester.pump(const Duration(seconds:4));
    expect(repo.checkCalls,1);
    repo.first.complete(UpdateManifest.noUpdate());
    await running;
    await tester.pump(const Duration(seconds:15));
    expect(repo.checkCalls,2);
    await controller.onReleasePublished(154);
    await tester.pump(const Duration(seconds:4));
    expect(repo.checkCalls,2);
  });

  testWidgets('missed events recover on reconnect; resumes are quiet for six hours', (tester) async {
    var now = DateTime.utc(2026,12,10);
    final repo = fixture.FakeAppUpdateRepository(installedRelease: installed);
    final controller = app(repo, now: () => now);
    addTearDown(controller.dispose);
    await controller.checkNow();
    now = now.add(const Duration(minutes:30));
    await controller.checkAfterResume();
    expect(repo.checkCalls, 1);
    await controller.checkAfterReconnect();
    expect(repo.checkCalls, 2);
    await controller.checkAfterReconnect();
    expect(repo.checkCalls, 2);
    now = now.add(const Duration(hours:6));
    await controller.checkAfterResume();
    expect(repo.checkCalls, 3);
    controller.onForegroundChanged(false);
  });

  testWidgets('a continuously open app checks rarely and disposal cancels safety work', (tester) async {
    var now = DateTime.utc(2026,12,10);
    final repo = fixture.FakeAppUpdateRepository(installedRelease: installed);
    final controller = app(repo, now: () => now);
    await controller.scheduleInitialCheck();
    await tester.pump(const Duration(seconds:3));
    expect(repo.checkCalls, 1);
    now = now.add(const Duration(hours:6));
    await tester.pump(const Duration(hours:6));
    expect(repo.checkCalls, 2);
    controller.dispose();
    await tester.pump(const Duration(hours:12));
    expect(repo.checkCalls, 2);
  });

  testWidgets('a rapid reconnect catches up after the throttle without duplicate queries', (tester) async {
    var now = DateTime.utc(2026, 12, 10);
    final repo = fixture.FakeAppUpdateRepository(installedRelease: installed);
    final controller = app(repo, now: () => now);
    await controller.checkNow();
    now = now.add(const Duration(seconds: 10));
    await controller.checkAfterReconnect();
    await controller.checkAfterReconnect();
    await tester.pump(const Duration(seconds: 49));
    expect(repo.checkCalls, 1);
    now = now.add(const Duration(seconds: 50));
    await tester.pump(const Duration(seconds: 1));
    expect(repo.checkCalls, 2);
    await controller.checkAfterReconnect();
    controller.dispose();
    await tester.pump(const Duration(minutes: 2));
    expect(repo.checkCalls, 2);
  });

  testWidgets('a deferred reconnect survives backgrounding without querying while hidden', (tester) async {
    var now = DateTime.utc(2026, 12, 10);
    final repo = fixture.FakeAppUpdateRepository(installedRelease: installed);
    final controller = app(repo, now: () => now);
    await controller.checkNow();
    now = now.add(const Duration(seconds: 10));
    await controller.checkAfterReconnect();
    controller.onForegroundChanged(false);
    now = now.add(const Duration(minutes: 2));
    await tester.pump(const Duration(minutes: 2));
    expect(repo.checkCalls, 1);
    controller.onForegroundChanged(true);
    await tester.pump();
    expect(repo.checkCalls, 2);
    controller.dispose();
  });

  testWidgets('a reconnect during a check retains one catch-up after that check', (tester) async {
    var now = DateTime.utc(2026, 12, 10);
    final repo = _PendingRepository();
    final controller = app(repo, now: () => now);
    final running = controller.checkNow();
    await tester.pump();
    final reconnect = controller.checkAfterReconnect();
    repo.first.complete(UpdateManifest.noUpdate());
    await running;
    await reconnect;
    now = now.add(const Duration(minutes: 1));
    await tester.pump(const Duration(minutes: 1));
    expect(repo.checkCalls, 2);
    controller.dispose();
  });
}
