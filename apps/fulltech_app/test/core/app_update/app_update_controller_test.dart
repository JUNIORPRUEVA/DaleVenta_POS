import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';

import 'package:daleventa_pos/core/app_update/app_update_controller.dart';
import 'package:daleventa_pos/core/app_update/app_update_installer_contract.dart';
import 'package:daleventa_pos/core/app_update/app_update_mini_control.dart';
import 'package:daleventa_pos/core/app_update/app_update_models.dart';
import 'package:daleventa_pos/core/app_update/app_update_persistence.dart';
import 'package:daleventa_pos/core/app_update/app_update_persistence_store.dart';
import 'package:daleventa_pos/core/app_update/app_update_repository.dart';
import 'package:daleventa_pos/features/account/account_menu_screens.dart';
import 'package:daleventa_pos/core/theme/app_theme.dart';
import 'package:daleventa_pos/core/app_update/update_downloader.dart';
import 'package:daleventa_pos/core/app_update/update_restart_guard.dart';
import 'package:daleventa_pos/core/app_update/update_signature_verifier.dart';
import 'package:daleventa_pos/core/app_update/update_trust_policy.dart';
import 'package:daleventa_pos/core/app_update/update_verifier.dart';

void main() {
  setUpAll(() async {
    await initializeDateFormatting('es_DO');
  });

  group('UpdateManifest', () {
    test('parses a valid manifest', () {
      final manifest = UpdateManifest.fromJson(_manifestJson(build: 131));

      expect(manifest.updateAvailable, isTrue);
      expect(manifest.buildNumber, 131);
      expect(manifest.sha256, _sha);
      expect(manifest.releaseNotes, ['Mejoras']);
    });

    test('rejects invalid manifest metadata', () {
      expect(
        () => UpdateManifest.fromJson(_manifestJson(sha256: 'bad')),
        throwsFormatException,
      );
    });
  });

  group('AppUpdateController', () {
    test('no update returns idle without installer side effects', () async {
      final controller = _controller(
        manifest: UpdateManifest.noUpdate(),
        installedBuild: 130,
      );

      await controller.checkNow(force: true);
      await _drainBackgroundUpdate();
      await _drainBackgroundUpdate();

      expect(controller.state.phase, AppUpdatePhase.idle);
      expect(controller.state.blocksUsage, isFalse);
      expect(controller.installerLaunches, 0);
    });

    test('up to date cleanup failure still records up to date', () async {
      final downloader = FakeUpdateDownloader(failDiscard: true);
      final controller = _controller(
        manifest: UpdateManifest.noUpdate(),
        installedBuild: 139,
        downloader: downloader,
        persistence: FakeUpdatePersistence(
          initial: PersistedUpdateState.initial().copyWith(
            phase: AppUpdatePhase.readyToInstall,
            targetBuild: 140,
            artifactRelativePath: '140/FullPOS-Setup.exe.ready',
          ),
        ),
      );

      await controller.checkNow(force: true);

      expect(downloader.discardedBuilds, contains(140));
      expect(controller.state.phase, AppUpdatePhase.idle);
      expect(controller.state.persisted.lastUpdateResult, 'UP_TO_DATE');
      expect(controller.state.persisted.targetBuild, isNull);
      expect(controller.state.persisted.lastErrorCode, isNull);
    });

    test('greater build downloads and becomes ready silently', () async {
      final controller = _controller(
        manifest: UpdateManifest.fromJson(_manifestJson(build: 131)),
        installedBuild: 130,
      );

      await controller.checkNow(force: true);
      await _drainBackgroundUpdate();
      await _drainBackgroundUpdate();

      expect(controller.state.phase, AppUpdatePhase.readyToInstall);
      expect(controller.state.manifest?.buildNumber, 131);
      expect(controller.state.hasVisibleMainPrompt, isTrue);
      expect(controller.installerLaunches, 0);
    });

    test('same build never upgrades', () async {
      final controller = _controller(
        manifest: UpdateManifest.fromJson(_manifestJson(build: 130)),
        installedBuild: 130,
      );

      await controller.checkNow(force: true);

      expect(controller.state.phase, AppUpdatePhase.idle);
    });

    test(
      'UAT 132 to 135 downloads once and installed 135 is not reoffered',
      () async {
        final controller = _controller(
          manifest: UpdateManifest.fromJson(_manifestJson(build: 135)),
          installedBuild: 132,
        );

        await controller.checkNow(force: true);
        await _drainBackgroundUpdate();
        await _drainBackgroundUpdate();

        expect(controller.state.phase, AppUpdatePhase.readyToInstall);
        expect(controller.state.persisted.targetBuild, 135);
        expect(controller.state.persisted.sha256Expected, _sha);
        expect(
          controller.state.persisted.artifactRelativePath,
          contains('135'),
        );

        final sameBuildController = _controller(
          manifest: UpdateManifest.fromJson(_manifestJson(build: 135)),
          installedBuild: 135,
        );

        await sameBuildController.checkNow(force: true);

        expect(sameBuildController.state.phase, AppUpdatePhase.idle);
        expect(sameBuildController.state.persisted.targetBuild, isNull);
      },
    );

    test(
      'ready artifact is reused on recheck without downloading again',
      () async {
        final downloader = FakeUpdateDownloader();
        final persistence = FakeUpdatePersistence(
          initial: PersistedUpdateState.initial().copyWith(
            phase: AppUpdatePhase.readyToInstall,
            targetBuild: 138,
            targetVersion: '1.0.7',
            artifactRelativePath: '138/Fullpos-Setup.exe.ready',
            bytesDownloaded: 123456789,
            fileSizeExpected: 123456789,
            sha256Expected: _sha,
          ),
        );
        final controller = _controller(
          manifest: UpdateManifest.fromJson(_manifestJson(build: 138)),
          installedBuild: 137,
          persistence: persistence,
          downloader: downloader,
        );

        await controller.checkNow(force: true);
        await _drainBackgroundUpdate();

        expect(controller.state.phase, AppUpdatePhase.readyToInstall);
        expect(controller.state.persisted.artifactRelativePath, isNotNull);
        expect(controller.state.persisted.lastUpdateResult, 'READY_TO_INSTALL');
        expect(downloader.downloads, 0);
        expect(downloader.promoted, isFalse);
      },
    );

    test('lower build never downgrades', () async {
      final controller = _controller(
        manifest: UpdateManifest.fromJson(_manifestJson(build: 129)),
        installedBuild: 130,
      );

      await controller.checkNow(force: true);

      expect(controller.state.phase, AppUpdatePhase.idle);
    });

    test('check errors are non-fatal and return to idle', () async {
      final controller = _controller(error: StateError('network down'));

      await controller.checkNow(force: true);

      expect(controller.state.phase, AppUpdatePhase.idle);
      expect(controller.state.persisted.lastUpdateResult, 'CHECK_ERROR');
      expect(controller.state.blocksUsage, isFalse);
    });

    test('persists update state metadata', () async {
      final persistence = FakeUpdatePersistence();
      final controller = _controller(
        manifest: UpdateManifest.fromJson(_manifestJson(build: 131)),
        installedBuild: 130,
        persistence: persistence,
      );

      await controller.checkNow(force: true);
      await _drainBackgroundUpdate();

      expect(persistence.saved.last.targetBuild, 131);
      expect(persistence.saved.last.targetVersion, '1.0.7');
      expect(persistence.saved.last.phase, AppUpdatePhase.readyToInstall);
      expect(persistence.saved.last.artifactRelativePath, contains('131'));
      expect(persistence.saved.last.fileSizeExpected, 123456789);
      expect(persistence.saved.last.sha256Expected, _sha);
    });

    test('recovers transient startup state', () async {
      final persistence = FakeUpdatePersistence(
        initial: PersistedUpdateState.initial().copyWith(
          phase: AppUpdatePhase.downloading,
        ),
      );
      final controller = _controller(
        manifest: UpdateManifest.noUpdate(),
        persistence: persistence,
      );

      await controller.checkNow(force: true);

      expect(
        persistence.saved.first.lastErrorCode,
        'RECOVERED_TRANSIENT_STATE',
      );
    });

    test(
      'dismissed build suppresses main prompt only for that build',
      () async {
        final controller = _controller(
          manifest: UpdateManifest.fromJson(_manifestJson(build: 131)),
          installedBuild: 130,
        );

        await controller.checkNow(force: true);
        await _drainBackgroundUpdate();
        await controller.dismissCurrentBuild();

        expect(controller.state.persisted.dismissedBuild, 131);
        expect(controller.state.hasVisibleMainPrompt, isFalse);
      },
    );

    test('new build after dismissed is not suppressed', () async {
      final controller = _controller(
        manifest: UpdateManifest.fromJson(_manifestJson(build: 132)),
        installedBuild: 130,
        persistence: FakeUpdatePersistence(
          initial: PersistedUpdateState.initial().copyWith(dismissedBuild: 131),
        ),
      );

      await controller.checkNow(force: true);
      await _drainBackgroundUpdate();

      expect(controller.state.manifest?.isDismissedBy(131), isFalse);
    });

    test(
      'non-Windows platforms are unsupported and do not call check',
      () async {
        final repository = FakeAppUpdateRepository(installedRelease: null);
        final controller = _controller(repository: repository);

        await controller.checkNow(force: true);

        expect(controller.state.phase, AppUpdatePhase.unsupported);
        expect(repository.checkCalls, 0);
      },
    );

    test('request install waits when restart guard blocks', () async {
      final controller = _controller(
        manifest: UpdateManifest.fromJson(_manifestJson(build: 131)),
        installedBuild: 130,
        restartGuard: const FakeRestartGuard(false),
      );

      await controller.checkNow(force: true);
      await _drainBackgroundUpdate();
      await controller.requestInstallPreparedUpdate();

      expect(controller.state.phase, AppUpdatePhase.waitingSafeState);
      expect(controller.installerLaunches, 0);
    });

    test(
      'request install launches prepared updater when restart is safe',
      () async {
        final installer = FakeAppUpdateInstaller();
        final controller = _controller(
          manifest: UpdateManifest.fromJson(_manifestJson(build: 131)),
          installedBuild: 130,
          installer: installer,
        );

        await controller.checkNow(force: true);
        await _drainBackgroundUpdate();
        await controller.requestInstallPreparedUpdate();

        expect(installer.launches, 1);
        expect(controller.state.phase, AppUpdatePhase.updaterStarted);
      },
    );

    test('waiting install auto-continues when restart becomes safe', () async {
      final installer = FakeAppUpdateInstaller();
      final controller = _controller(
        manifest: UpdateManifest.fromJson(_manifestJson(build: 131)),
        installedBuild: 130,
        restartGuard: FakeSequencedRestartGuard([false, true]),
        installer: installer,
      );

      await controller.checkNow(force: true);
      await _drainBackgroundUpdate();
      await controller.requestInstallPreparedUpdate();
      await Future<void>.delayed(const Duration(milliseconds: 350));

      expect(installer.launches, 1);
      expect(controller.state.phase, AppUpdatePhase.updaterStarted);
    });

    test(
      'updater launch failure keeps package ready for manual retry',
      () async {
        final controller = _controller(
          manifest: UpdateManifest.fromJson(_manifestJson(build: 131)),
          installedBuild: 130,
          installer: FakeAppUpdateInstaller(failLaunch: true),
        );

        await controller.checkNow(force: true);
        await _drainBackgroundUpdate();
        await controller.requestInstallPreparedUpdate();

        expect(controller.state.phase, AppUpdatePhase.installFailed);
        expect(
          controller.state.persisted.lastErrorCode,
          'UPDATER_LAUNCH_FAILED',
        );
        expect(controller.state.persisted.artifactRelativePath, isNotNull);
      },
    );

    test('does not report financial side effects', () async {
      final controller = _controller(
        manifest: UpdateManifest.fromJson(_manifestJson(build: 131)),
        installedBuild: 130,
      );

      await controller.checkNow(force: true);
      await _drainBackgroundUpdate();

      expect(controller.financialSideEffects, isEmpty);
    });

    test('file size mismatch never reaches ready', () async {
      final downloader = FakeUpdateDownloader(failureCode: 'SIZE_MISMATCH');
      final controller = _controller(
        manifest: UpdateManifest.fromJson(_manifestJson(build: 131)),
        installedBuild: 130,
        downloader: downloader,
      );

      await controller.checkNow(force: true);
      await _drainBackgroundUpdate();

      expect(controller.state.phase, AppUpdatePhase.installFailed);
      expect(controller.state.persisted.lastErrorCode, 'SIZE_MISMATCH');
      expect(controller.state.persisted.artifactRelativePath, isNull);
    });

    test('sha mismatch never reaches ready and discards build', () async {
      final downloader = FakeUpdateDownloader();
      final controller = _controller(
        manifest: UpdateManifest.fromJson(_manifestJson(build: 131)),
        installedBuild: 130,
        downloader: downloader,
        verifier: const FakeUpdateVerifier(failureCode: 'HASH_MISMATCH'),
      );

      await controller.checkNow(force: true);
      await _drainBackgroundUpdate();

      expect(controller.state.phase, AppUpdatePhase.installFailed);
      expect(controller.state.persisted.lastErrorCode, 'HASH_MISMATCH');
      expect(downloader.discardedBuilds, contains(131));
      expect(downloader.promoted, isFalse);
    });

    test(
      'cleanup failure after verification error still records failure',
      () async {
        final downloader = FakeUpdateDownloader(failDiscard: true);
        final controller = _controller(
          manifest: UpdateManifest.fromJson(_manifestJson(build: 131)),
          installedBuild: 130,
          downloader: downloader,
          verifier: const FakeUpdateVerifier(failureCode: 'HASH_MISMATCH'),
        );

        await controller.checkNow(force: true);
        await _drainBackgroundUpdate();

        expect(controller.state.phase, AppUpdatePhase.installFailed);
        expect(controller.state.persisted.lastErrorCode, 'HASH_MISMATCH');
        expect(controller.state.persisted.targetBuild, 131);
        expect(downloader.discardedBuilds, contains(131));
      },
    );

    test('.part is never ready before verification and rename', () async {
      final downloader = FakeUpdateDownloader();
      final verifier = DelayedFakeUpdateVerifier();
      final controller = _controller(
        manifest: UpdateManifest.fromJson(_manifestJson(build: 131)),
        installedBuild: 130,
        downloader: downloader,
        verifier: verifier,
      );

      await controller.checkNow(force: true);
      await verifier.waitUntilCalled();

      expect(controller.state.phase, AppUpdatePhase.verifyingSha);
      expect(controller.state.persisted.artifactRelativePath, isNull);
      expect(downloader.promoted, isFalse);

      verifier.complete();
      await _drainBackgroundUpdate();

      expect(controller.state.phase, AppUpdatePhase.readyToInstall);
      expect(downloader.promoted, isTrue);
    });

    test('signature mismatch never reaches ready and discards build', () async {
      final downloader = FakeUpdateDownloader();
      final controller = _controller(
        manifest: UpdateManifest.fromJson(_manifestJson(build: 131)),
        installedBuild: 130,
        downloader: downloader,
        signatureVerifier: FakeUpdateSignatureVerifier(
          failureCode: 'PUBLISHER_MISMATCH',
        ),
      );

      await controller.checkNow(force: true);
      await _drainBackgroundUpdate();

      expect(controller.state.phase, AppUpdatePhase.installFailed);
      expect(controller.state.persisted.lastErrorCode, 'PUBLISHER_MISMATCH');
      expect(downloader.discardedBuilds, contains(131));
      expect(downloader.promoted, isFalse);
    });

    test('ready is persisted only after signature verification', () async {
      final downloader = FakeUpdateDownloader();
      final signatureVerifier = DelayedFakeUpdateSignatureVerifier();
      final controller = _controller(
        manifest: UpdateManifest.fromJson(_manifestJson(build: 131)),
        installedBuild: 130,
        downloader: downloader,
        signatureVerifier: signatureVerifier,
      );

      await controller.checkNow(force: true);
      await signatureVerifier.waitUntilCalled();

      expect(controller.state.phase, AppUpdatePhase.verifyingSignature);
      expect(controller.state.persisted.artifactRelativePath, isNull);
      expect(downloader.promoted, isFalse);

      signatureVerifier.complete();
      await _drainBackgroundUpdate();

      expect(controller.state.phase, AppUpdatePhase.readyToInstall);
      expect(downloader.promoted, isTrue);
    });

    test('rename final happens before ready persistence', () async {
      final downloader = FakeUpdateDownloader();
      final controller = _controller(
        manifest: UpdateManifest.fromJson(_manifestJson(build: 131)),
        installedBuild: 130,
        downloader: downloader,
      );

      await controller.checkNow(force: true);
      await _drainBackgroundUpdate();

      expect(downloader.promoted, isTrue);
      expect(
        controller.state.persisted.artifactRelativePath,
        endsWith('.ready'),
      );
    });

    test(
      'restart during download recovers and discards partial build',
      () async {
        final downloader = FakeUpdateDownloader();
        final controller = _controller(
          manifest: UpdateManifest.noUpdate(),
          persistence: FakeUpdatePersistence(
            initial: PersistedUpdateState.initial().copyWith(
              phase: AppUpdatePhase.downloading,
              targetBuild: 131,
            ),
          ),
          downloader: downloader,
        );

        await controller.checkNow(force: true);

        expect(downloader.discardedBuilds, contains(131));
        expect(controller.state.persisted.lastErrorCode, isNull);
        expect(controller.state.phase, AppUpdatePhase.idle);
      },
    );

    test('restart during verify recovers and discards partial build', () async {
      final downloader = FakeUpdateDownloader();
      final controller = _controller(
        manifest: UpdateManifest.noUpdate(),
        persistence: FakeUpdatePersistence(
          initial: PersistedUpdateState.initial().copyWith(
            phase: AppUpdatePhase.verifying,
            targetBuild: 131,
          ),
        ),
        downloader: downloader,
      );

      await controller.checkNow(force: true);
      await _drainBackgroundUpdate();

      expect(downloader.discardedBuilds, contains(131));
      expect(controller.state.phase, AppUpdatePhase.idle);
    });

    test('timeout is non-fatal install failure', () async {
      final controller = _controller(
        manifest: UpdateManifest.fromJson(_manifestJson(build: 131)),
        installedBuild: 130,
        downloader: FakeUpdateDownloader(failureCode: 'DOWNLOAD_TIMEOUT'),
      );

      await controller.checkNow(force: true);
      await _drainBackgroundUpdate();

      expect(controller.state.phase, AppUpdatePhase.installFailed);
      expect(controller.state.blocksUsage, isFalse);
      expect(controller.state.persisted.lastErrorCode, 'DOWNLOAD_TIMEOUT');
    });

    test('404 is non-fatal install failure', () async {
      final controller = _controller(
        manifest: UpdateManifest.fromJson(_manifestJson(build: 131)),
        installedBuild: 130,
        downloader: FakeUpdateDownloader(failureCode: 'HTTP_404'),
      );

      await controller.checkNow(force: true);
      await _drainBackgroundUpdate();

      expect(controller.state.phase, AppUpdatePhase.installFailed);
      expect(controller.state.persisted.lastErrorCode, 'HTTP_404');
    });

    test('disk write failure is non-fatal install failure', () async {
      final controller = _controller(
        manifest: UpdateManifest.fromJson(_manifestJson(build: 131)),
        installedBuild: 130,
        downloader: FakeUpdateDownloader(failureCode: 'DISK_WRITE_FAILED'),
      );

      await controller.checkNow(force: true);
      await _drainBackgroundUpdate();

      expect(controller.state.phase, AppUpdatePhase.installFailed);
      expect(controller.state.persisted.lastErrorCode, 'DISK_WRITE_FAILED');
    });

    test('invalid fileName is rejected before ready', () async {
      final controller = _controller(
        manifest: UpdateManifest.fromJson(
          _manifestJson(build: 131, fileName: r'..\evil.exe'),
        ),
        installedBuild: 130,
        downloader: FakeUpdateDownloader(failureCode: 'INVALID_FILE_NAME'),
      );

      await controller.checkNow(force: true);
      await _drainBackgroundUpdate();

      expect(controller.state.phase, AppUpdatePhase.installFailed);
      expect(controller.state.persisted.lastErrorCode, 'INVALID_FILE_NAME');
    });

    test('invalid HTTPS URL is rejected before ready', () async {
      final controller = _controller(
        manifest: UpdateManifest.fromJson(_manifestJson(build: 131)),
        installedBuild: 130,
        downloader: FakeUpdateDownloader(failureCode: 'INVALID_DOWNLOAD_URL'),
      );

      await controller.checkNow(force: true);
      await _drainBackgroundUpdate();

      expect(controller.state.phase, AppUpdatePhase.installFailed);
      expect(controller.state.persisted.lastErrorCode, 'INVALID_DOWNLOAD_URL');
    });

    test('new build replaces older target build', () async {
      final downloader = FakeUpdateDownloader();
      final controller = _controller(
        manifest: UpdateManifest.fromJson(_manifestJson(build: 132)),
        installedBuild: 130,
        persistence: FakeUpdatePersistence(
          initial: PersistedUpdateState.initial().copyWith(
            phase: AppUpdatePhase.installFailed,
            targetBuild: 131,
          ),
        ),
        downloader: downloader,
      );

      await controller.checkNow(force: true);
      await _drainBackgroundUpdate();

      expect(downloader.discardedBuilds, contains(131));
      expect(controller.state.persisted.targetBuild, 132);
      expect(controller.state.phase, AppUpdatePhase.readyToInstall);
    });

    test('revoked release invalidates local ready state', () async {
      final downloader = FakeUpdateDownloader();
      final controller = _controller(
        manifest: UpdateManifest.noUpdate(),
        installedBuild: 130,
        persistence: FakeUpdatePersistence(
          initial: PersistedUpdateState.initial().copyWith(
            phase: AppUpdatePhase.readyToInstall,
            targetBuild: 131,
            artifactRelativePath: '131/setup.exe.ready',
          ),
        ),
        downloader: downloader,
      );

      await controller.checkNow(force: true);
      await _drainBackgroundUpdate();

      expect(downloader.discardedBuilds, contains(131));
      expect(controller.state.phase, AppUpdatePhase.idle);
      expect(controller.state.persisted.targetBuild, isNull);
    });

    test(
      'installer success confirms installed build on next startup',
      () async {
        final controller = _controller(
          manifest: UpdateManifest.noUpdate(),
          installedBuild: 131,
          persistence: FakeUpdatePersistence(
            initial: PersistedUpdateState.initial().copyWith(
              phase: AppUpdatePhase.updaterStarted,
              targetBuild: 131,
              artifactRelativePath: '131/setup.exe.ready',
            ),
          ),
          downloader: FakeUpdateDownloader(
            installerResult: const UpdateInstallerResult(
              targetBuild: 131,
              result: 'SUCCESS',
              exitCode: 0,
            ),
          ),
        );

        await controller.checkNow(force: true);

        expect(controller.state.phase, AppUpdatePhase.installedConfirmed);
        expect(controller.state.persisted.targetBuild, isNull);
      },
    );

    test('installer confirmation survives cleanup failure', () async {
      final downloader = FakeUpdateDownloader(
        failDiscard: true,
        installerResult: const UpdateInstallerResult(
          targetBuild: 131,
          result: 'SUCCESS',
          exitCode: 0,
        ),
      );
      final controller = _controller(
        manifest: UpdateManifest.noUpdate(),
        installedBuild: 131,
        persistence: FakeUpdatePersistence(
          initial: PersistedUpdateState.initial().copyWith(
            phase: AppUpdatePhase.updaterStarted,
            targetBuild: 131,
            artifactRelativePath: '131/setup.exe.ready',
          ),
        ),
        downloader: downloader,
      );

      await controller.checkNow(force: true);

      expect(downloader.discardedBuilds, contains(131));
      expect(controller.state.phase, AppUpdatePhase.installedConfirmed);
      expect(
        controller.state.persisted.lastUpdateResult,
        'INSTALLED_CONFIRMED',
      );
      expect(controller.state.persisted.targetBuild, isNull);
    });

    test('uac cancelled keeps package ready without auto retry', () async {
      final controller = _controller(
        manifest: UpdateManifest.noUpdate(),
        installedBuild: 130,
        persistence: FakeUpdatePersistence(
          initial: PersistedUpdateState.initial().copyWith(
            phase: AppUpdatePhase.updaterStarted,
            targetBuild: 131,
            artifactRelativePath: '131/setup.exe.ready',
            fileSizeExpected: 123456789,
            sha256Expected: _sha,
          ),
        ),
        downloader: FakeUpdateDownloader(
          installerResult: const UpdateInstallerResult(
            targetBuild: 131,
            result: 'UAC_CANCELLED',
            exitCode: 1223,
          ),
        ),
      );

      await controller.checkNow(force: true);

      expect(controller.state.phase, AppUpdatePhase.readyToInstall);
      expect(controller.state.persisted.lastErrorCode, 'UAC_CANCELLED');
      expect(controller.state.persisted.artifactRelativePath, isNotNull);
    });

    test('installer failure keeps package without auto retry', () async {
      final installer = FakeAppUpdateInstaller();
      final controller = _controller(
        manifest: UpdateManifest.noUpdate(),
        installedBuild: 130,
        persistence: FakeUpdatePersistence(
          initial: PersistedUpdateState.initial().copyWith(
            phase: AppUpdatePhase.updaterStarted,
            targetBuild: 131,
            artifactRelativePath: '131/setup.exe.ready',
          ),
        ),
        downloader: FakeUpdateDownloader(
          installerResult: const UpdateInstallerResult(
            targetBuild: 131,
            result: 'INSTALLER_FAILED',
            exitCode: 1603,
          ),
        ),
        installer: installer,
      );

      await controller.checkNow(force: true);

      expect(controller.state.phase, AppUpdatePhase.installFailed);
      expect(controller.state.persisted.lastErrorCode, 'INSTALLER_FAILED');
      expect(controller.state.persisted.artifactRelativePath, isNotNull);
      expect(installer.launches, 0);
    });

    test(
      'installer success with lower installed build becomes mismatch',
      () async {
        final controller = _controller(
          manifest: UpdateManifest.noUpdate(),
          installedBuild: 130,
          persistence: FakeUpdatePersistence(
            initial: PersistedUpdateState.initial().copyWith(
              phase: AppUpdatePhase.updaterStarted,
              targetBuild: 131,
              artifactRelativePath: '131/setup.exe.ready',
            ),
          ),
          downloader: FakeUpdateDownloader(
            installerResult: const UpdateInstallerResult(
              targetBuild: 131,
              result: 'SUCCESS',
              exitCode: 0,
            ),
          ),
        );

        await controller.checkNow(force: true);

        expect(controller.state.phase, AppUpdatePhase.installFailed);
        expect(
          controller.state.persisted.lastErrorCode,
          'POST_UPDATE_MISMATCH',
        );
        expect(controller.state.persisted.artifactRelativePath, isNotNull);
      },
    );

    test('progress is kept internally without overlay', () async {
      final controller = _controller(
        manifest: UpdateManifest.fromJson(_manifestJson(build: 131)),
        installedBuild: 130,
        downloader: FakeUpdateDownloader(),
      );

      await controller.checkNow(force: true);
      await _drainBackgroundUpdate();

      expect(controller.state.downloadProgress, 1);
      expect(controller.state.blocksUsage, isFalse);
      expect(controller.installerLaunches, 0);
    });
  });

  group('AppUpdateMiniControl widget', () {
    testWidgets('AVAILABLE remains silent until package is ready', (
      tester,
    ) async {
      final controller = WidgetAppUpdateController(
        _readyWidgetState().copyWith(phase: AppUpdatePhase.available),
      );

      await tester.pumpWidget(_updateWidget(controller));

      expect(find.text('Actualizar'), findsNothing);
      expect(find.byTooltip('Preparar actualización'), findsNothing);
      expect(find.byTooltip('Ocultar actualización'), findsNothing);
      expect(controller.prepareRequests, 0);
    });

    testWidgets('READY shows update and dismiss controls', (tester) async {
      final controller = WidgetAppUpdateController(_readyWidgetState());

      await tester.pumpWidget(_updateWidget(controller));

      expect(find.text('Actualizar'), findsOneWidget);
      expect(find.byTooltip('Instalar actualización'), findsOneWidget);
      expect(find.byTooltip('Ocultar actualización'), findsOneWidget);
    });

    testWidgets('DOWNLOADING and VERIFYING stay silent in the shell', (
      tester,
    ) async {
      final downloading = WidgetAppUpdateController(
        _readyWidgetState().copyWith(phase: AppUpdatePhase.downloading),
      );
      await tester.pumpWidget(_updateWidget(downloading));
      expect(find.text('Preparando actualización...'), findsNothing);
      expect(find.byType(CircularProgressIndicator), findsNothing);

      final verifying = WidgetAppUpdateController(
        _readyWidgetState().copyWith(phase: AppUpdatePhase.verifyingSha),
      );
      await tester.pumpWidget(_updateWidget(verifying));
      expect(find.text('Preparando actualización...'), findsNothing);
      expect(find.byType(CircularProgressIndicator), findsNothing);
    });

    testWidgets('dismiss hides current build prompt', (tester) async {
      final controller = WidgetAppUpdateController(_readyWidgetState());

      await tester.pumpWidget(_updateWidget(controller));
      await tester.tap(find.byTooltip('Ocultar actualización'));
      await tester.pump();

      expect(controller.dismissRequests, 1);
      expect(find.text('Actualizar'), findsNothing);
    });

    testWidgets('waiting safe state shows discreet progress text', (
      tester,
    ) async {
      final controller = WidgetAppUpdateController(
        _readyWidgetState().copyWith(phase: AppUpdatePhase.waitingSafeState),
      );

      await tester.pumpWidget(_updateWidget(controller));

      expect(find.text('Terminando operación actual...'), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(find.byTooltip('Ocultar actualización'), findsNothing);
    });
  });

  group('AccountUpdatesScreen widget', () {
    for (final width in [390.0, 1366.0]) {
      testWidgets('updates has no monitoring controls at width $width', (tester) async {
        tester.view.physicalSize = Size(width, 900);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final output = Platform.environment['FULLPOS_UPDATES_QA_DIR'];
        if (output != null) {
          final bytes = File('assets/fonts/manrope/Manrope-Regular.ttf').readAsBytesSync();
          await (FontLoader('Manrope')..addFont(Future.value(ByteData.sublistView(bytes)))).load();
        }
        final controller = WidgetAppUpdateController(_readyWidgetState());
        await tester.pumpWidget(_settingsWidget(controller));
        await tester.pumpAndSettle();
        expect(find.text('Actualización actual'), findsOneWidget);
        expect(find.text('Actualización pendiente'), findsOneWidget);
        expect(find.text('Actualizar ahora'), findsOneWidget);
        expect(find.textContaining('Guardian'), findsNothing);
        expect(find.textContaining('Monitoreo'), findsNothing);
        expect(find.byType(Switch), findsNothing);
        expect(tester.takeException(), isNull);
        if (output != null) {
          await tester.runAsync(() async {
            final view = tester.binding.renderViews.first;
            // ignore: invalid_use_of_protected_member
            final image = await (view.layer! as OffsetLayer).toImage(view.paintBounds);
            final data = await image.toByteData(format: ui.ImageByteFormat.png);
            await Directory(output).create(recursive: true);
            await File('$output/updates-${width.toInt()}.png').writeAsBytes(data!.buffer.asUint8List());
            image.dispose();
          });
        }
      });
    }
    testWidgets('READY shows safe user-facing update details', (tester) async {
      final controller = WidgetAppUpdateController(_readyWidgetState());

      await tester.pumpWidget(_settingsWidget(controller));
      await tester.pump();

      expect(find.text('FullPOS Cloud'), findsOneWidget);
      expect(find.text('Actualización lista'), findsOneWidget);
      expect(find.text('1.0.7+131'), findsOneWidget);
      expect(find.text('Mejoras'), findsOneWidget);
      expect(find.text('Actualizar ahora'), findsOneWidget);
      expect(find.textContaining('SHA'), findsNothing);
    });

    testWidgets('download and failure states use human labels', (tester) async {
      final downloading = WidgetAppUpdateController(
        _readyWidgetState().copyWith(
          phase: AppUpdatePhase.downloading,
          progress: const UpdateDownloadProgress(
            bytesDownloaded: 47,
            totalBytes: 100,
          ),
        ),
      );
      await tester.pumpWidget(_settingsWidget(downloading));
      await tester.pump();
      expect(find.text('Descargando'), findsOneWidget);
      expect(find.byType(LinearProgressIndicator), findsOneWidget);

      final failed = WidgetAppUpdateController(
        _readyWidgetState().copyWith(
          phase: AppUpdatePhase.installFailed,
          persisted: _readyWidgetState().persisted.copyWith(
            phase: AppUpdatePhase.installFailed,
            lastErrorCode: 'INSTALLER_FAILED',
          ),
        ),
      );
      await tester.pumpWidget(_settingsWidget(failed));
      await tester.pump();
      expect(
        find.text('No pudimos completar la actualización.'),
        findsOneWidget,
      );
      expect(find.text('Reintentar'), findsOneWidget);
    });
  });
}

const _sha = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';

Future<void> _drainBackgroundUpdate() async {
  for (var i = 0; i < 10; i += 1) {
    await Future<void>.delayed(Duration.zero);
  }
}

Map<String, dynamic> _manifestJson({
  int build = 131,
  String sha256 = _sha,
  String? fileName,
}) {
  return {
    'updateAvailable': true,
    'version': '1.0.7',
    'buildNumber': build,
    'fileName': fileName ?? 'Fullpos-Setup-1.0.7+$build.exe',
    'fileSize': 123456789,
    'sha256': sha256,
    'downloadUrl': 'https://downloads.example.com/setup.exe',
    'mandatory': false,
    'minimumSupportedBuild': null,
    'releaseNotes': ['Mejoras'],
    'publishedAt': '2026-10-06T12:00:00.000Z',
  };
}

Widget _updateWidget(WidgetAppUpdateController controller) {
  return ProviderScope(
    key: UniqueKey(),
    overrides: [appUpdateProvider.overrideWith((ref) => controller)],
    child: const MaterialApp(
      home: Scaffold(body: Center(child: AppUpdateMiniControl())),
    ),
  );
}

Widget _settingsWidget(WidgetAppUpdateController controller) {
  return ProviderScope(
    key: UniqueKey(),
    overrides: [appUpdateProvider.overrideWith((ref) => controller)],
    child: MaterialApp(theme: AppTheme.light, home: const AccountUpdatesScreen()),
  );
}

AppUpdateState _readyWidgetState() {
  final manifest = UpdateManifest.fromJson(_manifestJson(build: 131));
  return AppUpdateState.initial().copyWith(
    phase: AppUpdatePhase.readyToInstall,
    installedRelease: const InstalledReleaseInfo(
      currentVersion: '1.0.5',
      currentBuild: 130,
      platform: ReleasePlatform.windows,
    ),
    manifest: manifest,
    persisted: PersistedUpdateState.initial().copyWith(
      phase: AppUpdatePhase.readyToInstall,
      targetBuild: 131,
      targetVersion: '1.0.6',
      artifactRelativePath: '131/fullpos.exe.ready',
      sha256Expected: _sha,
      lastUpdateCheckAt: DateTime(2026, 10, 7, 12),
    ),
  );
}

TestAppUpdateController _controller({
  UpdateManifest? manifest,
  int installedBuild = 130,
  Object? error,
  FakeUpdatePersistence? persistence,
  FakeAppUpdateRepository? repository,
  UpdateRestartGuard restartGuard = const FakeRestartGuard(true),
  FakeUpdateDownloader? downloader,
  UpdateVerifier verifier = const FakeUpdateVerifier(),
  UpdateSignatureVerifier? signatureVerifier,
  AppUpdateInstaller? installer,
}) {
  final repo =
      repository ??
      FakeAppUpdateRepository(
        installedRelease: InstalledReleaseInfo(
          platform: ReleasePlatform.windows,
          currentVersion: '1.0.6',
          currentBuild: installedBuild,
        ),
        manifest: manifest,
        error: error,
      );
  return TestAppUpdateController(
    repo,
    persistence ?? FakeUpdatePersistence(),
    restartGuard,
    downloader ?? FakeUpdateDownloader(),
    verifier,
    signatureVerifier ?? FakeUpdateSignatureVerifier(),
    installer ?? FakeAppUpdateInstaller(),
    const UpdateTrustPolicy(
      allowUnsignedProduction: true,
      allowedHosts: {'downloads.example.com'},
    ),
  );
}

class TestAppUpdateController extends AppUpdateController {
  TestAppUpdateController(
    super.repository,
    super.persistence,
    super.guard,
    super.downloader,
    super.verifier,
    super.signatureVerifier,
    super.installer,
    super.trustPolicy,
  );

  int installerLaunches = 0;
  final List<String> financialSideEffects = [];
}

class WidgetAppUpdateController extends AppUpdateController {
  WidgetAppUpdateController(AppUpdateState initial)
    : super(
        FakeAppUpdateRepository(),
        FakeUpdatePersistence(),
        const FakeRestartGuard(true),
        FakeUpdateDownloader(),
        const FakeUpdateVerifier(),
        FakeUpdateSignatureVerifier(),
        FakeAppUpdateInstaller(),
        const UpdateTrustPolicy(
          allowUnsignedProduction: true,
          allowedHosts: {'downloads.example.com'},
        ),
      ) {
    state = initial;
  }

  int checkRequests = 0;
  int prepareRequests = 0;
  int installRequests = 0;
  int dismissRequests = 0;

  @override
  Future<void> checkNow({bool force = false}) async {
    checkRequests += 1;
  }

  @override
  Future<void> prepareCurrentUpdateNow() async {
    prepareRequests += 1;
    state = state.copyWith(phase: AppUpdatePhase.downloading);
  }

  @override
  Future<void> requestInstallPreparedUpdate() async {
    installRequests += 1;
    state = state.copyWith(phase: AppUpdatePhase.installRequested);
  }

  @override
  Future<void> dismissCurrentBuild() async {
    dismissRequests += 1;
    state = state.copyWith(
      persisted: state.persisted.copyWith(
        dismissedBuild: state.manifest?.buildNumber,
      ),
    );
  }
}

class FakeAppUpdateRepository extends AppUpdateRepository {
  FakeAppUpdateRepository({this.installedRelease, this.manifest, this.error});

  final InstalledReleaseInfo? installedRelease;
  final UpdateManifest? manifest;
  final Object? error;
  int checkCalls = 0;

  @override
  bool get isConfigured => true;

  @override
  Future<InstalledReleaseInfo?> readInstalledRelease() async =>
      installedRelease;

  @override
  Future<UpdateManifest> checkForUpdate(
    InstalledReleaseInfo installedRelease,
  ) async {
    checkCalls += 1;
    final failure = error;
    if (failure != null) throw failure;
    return manifest ?? UpdateManifest.noUpdate();
  }
}

class FakeUpdatePersistence extends UpdatePersistence {
  FakeUpdatePersistence({PersistedUpdateState? initial})
    : initial = initial ?? PersistedUpdateState.initial(),
      super(const UpdateStateFileStore());

  final PersistedUpdateState initial;
  final List<PersistedUpdateState> saved = [];

  @override
  Future<PersistedUpdateState> load() async => initial.normalizeForStartup();

  @override
  Future<void> save(PersistedUpdateState state) async {
    saved.add(state);
  }

  @override
  Future<bool> saveAndConfirm(PersistedUpdateState state) async {
    await save(state);
    return true;
  }
}

class FakeRestartGuard implements UpdateRestartGuard {
  const FakeRestartGuard(this.safe);

  final bool safe;

  @override
  Future<UpdateRestartReadiness> canSafelyRestartForUpdate() async {
    return safe
        ? const UpdateRestartReadiness.safe()
        : const UpdateRestartReadiness.blocked('CRITICAL_OPERATION');
  }

  @override
  Future<UpdateRestartReadiness> prepareForRestart() {
    return canSafelyRestartForUpdate();
  }
}

class FakeSequencedRestartGuard implements UpdateRestartGuard {
  FakeSequencedRestartGuard(this._values);

  final List<bool> _values;
  int _index = 0;

  bool _next() {
    final value = _values[_index.clamp(0, _values.length - 1)];
    _index += 1;
    return value;
  }

  @override
  Future<UpdateRestartReadiness> canSafelyRestartForUpdate() async {
    return _next()
        ? const UpdateRestartReadiness.safe()
        : const UpdateRestartReadiness.blocked('CRITICAL_OPERATION');
  }

  @override
  Future<UpdateRestartReadiness> prepareForRestart() async {
    return const UpdateRestartReadiness.safe();
  }
}

class FakeUpdateDownloader extends UpdateDownloader {
  FakeUpdateDownloader({
    this.failureCode,
    this.installerResult,
    this.failDiscard = false,
  });

  final String? failureCode;
  final UpdateInstallerResult? installerResult;
  final bool failDiscard;
  final List<int> discardedBuilds = [];
  int downloads = 0;
  bool promoted = false;

  @override
  Future<String> resolvePreparedArtifact(PersistedUpdateState state) async =>
      r'C:\updates\prepared.exe.ready';

  @override
  Future<String> preparedUpdateRoot() async => r'C:\updates';

  @override
  Future<void> beginInstallAttempt(int buildNumber) async {}

  @override
  Future<UpdateDownloadResult> download(
    UpdateManifest manifest, {
    void Function(UpdateDownloadProgress progress)? onProgress,
  }) async {
    downloads += 1;
    final code = failureCode;
    if (code != null) throw UpdateDownloadException(code);
    onProgress?.call(
      UpdateDownloadProgress(
        bytesDownloaded: (manifest.fileSize ?? 0) ~/ 2,
        totalBytes: manifest.fileSize ?? 0,
      ),
    );
    onProgress?.call(
      UpdateDownloadProgress(
        bytesDownloaded: manifest.fileSize ?? 0,
        totalBytes: manifest.fileSize ?? 0,
      ),
    );
    return UpdateDownloadResult(
      partPath: r'C:\updates\file.exe.part',
      readyPath: r'C:\updates\file.exe.ready',
      artifactRelativePath:
          '${manifest.buildNumber}/${manifest.fileName}.ready',
      updateRootPath: r'C:\updates',
      bytesDownloaded: manifest.fileSize ?? 0,
      fileSizeExpected: manifest.fileSize ?? 0,
    );
  }

  @override
  Future<void> promoteToReady(UpdateDownloadResult result) async {
    promoted = true;
  }

  @override
  Future<void> discardBuild(int buildNumber) async {
    discardedBuilds.add(buildNumber);
    if (failDiscard) {
      throw const FileSystemException('locked');
    }
  }

  @override
  Future<UpdateInstallerResult?> readInstallerResult(int buildNumber) async {
    return installerResult;
  }
}

class FakeUpdateVerifier extends UpdateVerifier {
  const FakeUpdateVerifier({this.failureCode});

  final String? failureCode;

  @override
  Future<void> verifySha256({
    required String filePath,
    required String expectedSha256,
  }) async {
    final code = failureCode;
    if (code != null) throw UpdateVerificationException(code);
  }
}

class DelayedFakeUpdateVerifier extends UpdateVerifier {
  final Completer<void> _called = Completer<void>();
  final Completer<void> _complete = Completer<void>();

  Future<void> waitUntilCalled() => _called.future;

  void complete() => _complete.complete();

  @override
  Future<void> verifySha256({
    required String filePath,
    required String expectedSha256,
  }) async {
    if (!_called.isCompleted) _called.complete();
    await _complete.future;
  }
}

class FakeUpdateSignatureVerifier extends UpdateSignatureVerifier {
  FakeUpdateSignatureVerifier({this.failureCode});

  final String? failureCode;

  @override
  Future<void> verifyPackage({
    required String filePath,
    required String updateRootPath,
    String? expectedSha256,
    int? targetBuild,
    String? expectedPublisher,
    bool? allowUnsignedForUat,
    bool? allowUnsignedForProduction,
  }) async {
    final code = failureCode;
    if (code != null) throw UpdateSignatureVerificationException(code);
  }
}

class DelayedFakeUpdateSignatureVerifier extends UpdateSignatureVerifier {
  final Completer<void> _called = Completer<void>();
  final Completer<void> _complete = Completer<void>();

  Future<void> waitUntilCalled() => _called.future;

  void complete() => _complete.complete();

  @override
  Future<void> verifyPackage({
    required String filePath,
    required String updateRootPath,
    String? expectedSha256,
    int? targetBuild,
    String? expectedPublisher,
    bool? allowUnsignedForUat,
    bool? allowUnsignedForProduction,
  }) async {
    if (!_called.isCompleted) _called.complete();
    await _complete.future;
  }
}

class FakeAppUpdateInstaller implements AppUpdateInstaller {
  FakeAppUpdateInstaller({this.failLaunch = false});

  final bool failLaunch;
  int launches = 0;

  @override
  Future<void> launchPreparedWindowsUpdate({
    required PersistedUpdateState persisted,
  }) async {
    launches += 1;
    if (failLaunch) {
      throw const AppUpdateInstallException('launch failed');
    }
  }

  @override
  Future<void> downloadAndLaunchWindowsInstaller(
    AppUpdateInfo updateInfo, {
    required void Function(double progress) onProgress,
  }) async {
    throw UnsupportedError('legacy direct installer is disabled in tests');
  }
}
