import 'dart:async';
import 'dart:math';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../api/env.dart';
import '../debug/app_error_reporter.dart';
import '../debug/trace_log.dart';
import 'app_update_installer.dart';
import 'app_update_installer_contract.dart';
import 'app_update_models.dart';
import 'app_update_persistence.dart';
import 'app_update_repository.dart';
import 'app_update_telemetry.dart';
import 'update_downloader.dart';
import 'update_restart_guard.dart';
import 'update_signature_verifier.dart';
import 'update_trust_policy.dart';
import 'update_verifier.dart';
import 'update_check_failure.dart';

final appUpdateProvider =
    StateNotifierProvider<AppUpdateController, AppUpdateState>((ref) {
      return AppUpdateController(
        ref.read(appUpdateRepositoryProvider),
        ref.read(updatePersistenceProvider),
        ref.read(updateRestartGuardProvider),
        ref.read(updateDownloaderProvider),
        ref.read(updateVerifierProvider),
        ref.read(updateSignatureVerifierProvider),
        ref.read(appUpdateInstallerProvider),
        UpdateTrustPolicy(
          allowUnsignedProduction: Env.allowUnsignedUpdatesForProduction,
          allowedHosts: Env.updateDownloadAllowedHosts,
        ),
      );
    });

class AppUpdateController extends StateNotifier<AppUpdateState> {
  AppUpdateController(
    this._repository,
    this._persistence,
    this._restartGuard,
    this._downloader,
    this._verifier,
    this._signatureVerifier,
    this._installer,
    this._trustPolicy, {
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now, super(AppUpdateState.initial());

  final AppUpdateRepository _repository;
  final UpdatePersistence _persistence;
  final UpdateRestartGuard _restartGuard;
  final UpdateDownloader _downloader;
  final UpdateVerifier _verifier;
  final UpdateSignatureVerifier _signatureVerifier;
  final AppUpdateInstaller _installer;
  final UpdateTrustPolicy _trustPolicy;
  final DateTime Function() _now;
  Future<void>? _checkFuture;
  Future<void>? _downloadFuture;
  Future<void>? _loadFuture;
  Future<void>? _installContinuationFuture;
  Future<void>? _installRequestFuture;
  bool _installerHandedOff = false;
  bool _loaded = false;
  DateTime? _lastCheckedAt;
  final AppUpdateTelemetry _telemetry = const AppUpdateTelemetry();
  static const Duration _minimumRecheckInterval = Duration(minutes: 1);
  static const Duration _initialCheckDelay = Duration(seconds: 3);
  Timer? _initialCheckTimer;
  Timer? _recoveryTimer;
  Timer? _safetyTimer;
  Timer? _releaseSignalTimer;
  Timer? _reconnectCheckTimer;
  bool _reconnectCheckPending = false;
  int _lastHintedBuild = 0;
  int? _pendingHintedBuild;
  static const safetyCheckInterval = Duration(hours: 6);

  Future<void> checkAfterResume() async {
    if (_lastCheckedAt != null &&
        _now().difference(_lastCheckedAt!) < safetyCheckInterval) { return; }
    await checkNow();
  }

  Future<void> checkAfterReconnect() async {
    if (!mounted || _installerHandedOff) return;
    _reconnectCheckPending = true;
    if (!_foreground) return;
    final busy = _checkFuture != null || _downloadFuture != null ||
        _installRequestFuture != null ||
        state.phase == AppUpdatePhase.waitingSafeState;
    final elapsed = _lastCheckedAt == null
        ? _minimumRecheckInterval : _now().difference(_lastCheckedAt!);
    if (busy || elapsed < _minimumRecheckInterval) {
      // Coalesce reconnects without dropping a missed publication inside the
      // minimum query interval or joining an older in-flight check.
      _reconnectCheckTimer ??= Timer(
        busy ? const Duration(seconds: 15)
            : _minimumRecheckInterval - elapsed,
        () {
          _reconnectCheckTimer = null;
          if (mounted && _reconnectCheckPending) {
            unawaited(checkAfterReconnect());
          }
        },
      );
      return;
    }
    _reconnectCheckTimer?.cancel();
    _reconnectCheckTimer = null;
    _reconnectCheckPending = false;
    await checkNow();
  }

  Future<void> onReleasePublished(int build) async {
    if (build <= _lastHintedBuild || build <= 0 || !mounted) return;
    try {
      await _ensureLoaded();
      final installed = state.installedRelease ?? await _repository.readInstalledRelease();
      if (!mounted || build <= _lastHintedBuild || installed == null || installed.platform != ReleasePlatform.windows ||
          build <= installed.currentBuild) { return; }
      _lastHintedBuild = build;
      _pendingHintedBuild = build;
      _scheduleReleaseSignalCheck();
    } catch (error, stack) {
      if (mounted) _reportUpdaterFailure(error, stack, 'CHECK_ERROR');
    }
  }

  void _scheduleReleaseSignalCheck({Duration? delay}) {
    if (!mounted || !_foreground || _pendingHintedBuild == null ||
        _releaseSignalTimer != null || _installerHandedOff) { return; }
    _releaseSignalTimer = Timer(delay ?? Duration(milliseconds: 500 + Random().nextInt(2500)), () async {
      _releaseSignalTimer = null;
      if (!mounted || !_foreground) return;
      if (_checkFuture != null || _downloadFuture != null ||
          _installRequestFuture != null || state.phase == AppUpdatePhase.waitingSafeState) {
        _scheduleReleaseSignalCheck(delay: const Duration(seconds: 15));
        return;
      }
      final hint = _pendingHintedBuild;
      await checkNow(force: true);
      if (!mounted) return;
      if (_pendingHintedBuild == hint) _pendingHintedBuild = null;
      _scheduleReleaseSignalCheck();
    });
  }

  void _armSafetyCheck() {
    _safetyTimer?.cancel();
    _safetyTimer = null;
    if (!mounted || !_foreground || !_automaticRecovery || _installerHandedOff ||
        state.installedRelease?.platform != ReleasePlatform.windows) { return; }
    final elapsed = _lastCheckedAt == null ? Duration.zero : _now().difference(_lastCheckedAt!);
    final remaining = safetyCheckInterval - elapsed;
    _safetyTimer = Timer(remaining < const Duration(minutes: 1)
        ? const Duration(minutes: 1) : remaining, () async {
      _safetyTimer = null;
      await checkAfterResume();
      if (mounted) _armSafetyCheck();
    });
  }
  bool _automaticRecovery = false;
  bool _foreground = true;
  bool _needsRecovery = false;
  int _recoveryAttempts = 0;
  DateTime? _lastRecoveryWake;
  static const _recoveryDelays = [
    Duration(seconds: 15),
    Duration(minutes: 1),
    Duration(minutes: 5),
    Duration(minutes: 15),
  ];

  DateTime? get lastSuccessfulCheckAt => _lastCheckedAt;

  void onForegroundChanged(bool foreground) {
    _foreground = foreground;
    if (!foreground) {
      _safetyTimer?.cancel();
      _safetyTimer = null;
      _releaseSignalTimer?.cancel();
      _releaseSignalTimer = null;
      _reconnectCheckTimer?.cancel();
      _reconnectCheckTimer = null;
      _recoveryTimer?.cancel();
      _recoveryTimer = null;
    } else {
      _scheduleRecovery();
      _armSafetyCheck();
      _scheduleReleaseSignalCheck();
      if (_reconnectCheckPending) unawaited(checkAfterReconnect());
    }
  }

  void onServerReachable() {
    if (!_needsRecovery || !_automaticRecovery || !_foreground || !mounted) {
      return;
    }
    final last = _lastRecoveryWake;
    if (last != null &&
        DateTime.now().difference(last) < const Duration(seconds: 15)) {
      return;
    }
    _lastRecoveryWake = DateTime.now();
    _recoveryTimer?.cancel();
    _recoveryTimer = null;
    _scheduleRecovery(delay: const Duration(seconds: 1));
  }

  void _scheduleRecovery({Duration? delay}) {
    if (!_automaticRecovery ||
        !_needsRecovery ||
        !_foreground ||
        !mounted ||
        _recoveryTimer != null ||
        _installerHandedOff) {
      return;
    }
    _recoveryTimer = Timer(
      delay ?? _recoveryDelays[_recoveryAttempts.clamp(0, 3)],
      () async {
        _recoveryTimer = null;
        if (!mounted || !_foreground || !_needsRecovery) return;
        _recoveryAttempts++;
        try {
          await checkNow();
        } catch (error, stack) {
          if (mounted) _reportUpdaterFailure(error, stack, 'CHECK_ERROR');
        } finally {
          _scheduleRecovery();
        }
      },
    );
  }

  void _checkFailed(Object error) {
    if (!mounted) return;
    _needsRecovery = isRecoverableUpdateCheck(error);
    if (_needsRecovery) {
      _scheduleRecovery();
    } else {
      _recoveryTimer?.cancel();
      _recoveryTimer = null;
    }
  }

  @override
  void dispose() {
    _safetyTimer?.cancel();
    _releaseSignalTimer?.cancel();
    _reconnectCheckTimer?.cancel();
    _initialCheckTimer?.cancel();
    _recoveryTimer?.cancel();
    super.dispose();
  }

  Future<void> scheduleInitialCheck() async {
    await _ensureLoaded();
    if (!mounted) return;
    _automaticRecovery = true;
    _initialCheckTimer?.cancel();
    _initialCheckTimer = Timer(_initialCheckDelay, () {
      if (mounted && _foreground) unawaited(checkNow());
    });
  }

  Future<void> checkNow({bool force = false}) async {
    await _ensureLoaded();
    if (!mounted) return;

    if (_checkFuture != null) {
      return _checkFuture!;
    }
    if (_installRequestFuture != null ||
        _installerHandedOff ||
        state.phase == AppUpdatePhase.waitingSafeState) {
      return;
    }
    if (_downloadFuture != null) return _downloadFuture!;

    if (!force && _lastCheckedAt != null) {
      final elapsed = _now().difference(_lastCheckedAt!);
      if (elapsed < _minimumRecheckInterval) return;
    }

    late final Future<void> future;
    future = _runCheck().whenComplete(() {
      if (identical(_checkFuture, future)) _checkFuture = null;
    });
    _checkFuture = future;
    return future;
  }

  Future<void> dismissCurrentBuild() async {
    await _ensureLoaded();
    final build = state.manifest?.buildNumber ?? state.persisted.targetBuild;
    if (build == null) return;
    final persisted = state.persisted.copyWith(dismissedBuild: build);
    await _setState(state.copyWith(persisted: persisted));
    _telemetry.event(
      'UPDATE_DISMISSED',
      installedRelease: state.installedRelease,
      persisted: persisted,
      targetBuild: build,
    );
  }

  Future<void> prepareCurrentUpdateNow() async {
    await _ensureLoaded();
    if (state.phase == AppUpdatePhase.installFailed &&
        await _verifyPreparedArtifact()) {
      await _setState(
        state.copyWith(
          phase: AppUpdatePhase.readyToInstall,
          persisted: state.persisted.copyWith(
            phase: AppUpdatePhase.readyToInstall,
          ),
        ),
      );
      return;
    }
    final manifest = state.manifest;
    if (manifest == null || !manifest.updateAvailable) return;
    if (state.phase != AppUpdatePhase.available &&
        state.phase != AppUpdatePhase.installFailed) {
      return;
    }
    await _startBackgroundDownload(manifest);
  }

  Future<void> requestInstallPreparedUpdate() async {
    final existing = _installRequestFuture;
    if (existing != null) return existing;
    late final Future<void> request;
    request = _requestInstallPreparedUpdate().whenComplete(() {
      if (identical(_installRequestFuture, request)) {
        _installRequestFuture = null;
      }
    });
    _installRequestFuture = request;
    return request;
  }

  Future<void> _requestInstallPreparedUpdate() async {
    await _ensureLoaded();
    if (state.phase != AppUpdatePhase.readyToInstall &&
        state.phase != AppUpdatePhase.installFailed) {
      return;
    }
    if (!await _verifyPreparedArtifact()) {
      await _setState(
        state.copyWith(
          phase: AppUpdatePhase.installFailed,
          persisted: state.persisted.copyWith(
            phase: AppUpdatePhase.installFailed,
            lastErrorCode: 'PREPARED_FILE_INVALID',
            clearArtifact: true,
          ),
        ),
      );
      return;
    }
    _telemetry.event(
      'UPDATE_INSTALL_REQUESTED',
      installedRelease: state.installedRelease,
      persisted: state.persisted,
    );

    final readiness = await _restartGuard.canSafelyRestartForUpdate();
    if (!readiness.safe) {
      unawaited(_waitForSafeState(readiness.reason));
      return;
    }

    await _launchPreparedUpdate();
  }

  Future<void> _waitForSafeState(String? reason) async {
    final persisted = state.persisted.copyWith(
      phase: AppUpdatePhase.waitingSafeState,
      lastErrorCode: reason ?? 'CRITICAL_OPERATION',
    );
    await _setState(
      state.copyWith(
        phase: AppUpdatePhase.waitingSafeState,
        persisted: persisted,
        message: 'Terminando operación actual...',
      ),
    );

    final existing = _installContinuationFuture;
    if (existing != null) return existing;

    late final Future<void> future;
    future = _continueWhenSafe().whenComplete(() {
      if (identical(_installContinuationFuture, future)) {
        _installContinuationFuture = null;
      }
    });
    _installContinuationFuture = future;
    return future;
  }

  Future<void> _continueWhenSafe() async {
    while (mounted && state.phase == AppUpdatePhase.waitingSafeState) {
      await Future<void>.delayed(const Duration(milliseconds: 250));
      final readiness = await _restartGuard.canSafelyRestartForUpdate();
      if (!readiness.safe) continue;
      await _launchPreparedUpdate();
      return;
    }
  }

  Future<void> _launchPreparedUpdate() async {
    var persisted = state.persisted.copyWith(
      phase: AppUpdatePhase.installRequested,
      clearLastError: true,
    );
    if (!await _setState(
      state.copyWith(
        phase: AppUpdatePhase.installRequested,
        persisted: persisted,
        clearMessage: true,
      ),
    )) {
      return;
    }

    try {
      final readiness = await _restartGuard.prepareForRestart();
      if (!readiness.safe) {
        unawaited(_waitForSafeState(readiness.reason));
        return;
      }
      await _downloader.beginInstallAttempt(state.persisted.targetBuild!);
      await _installer.launchPreparedWindowsUpdate(persisted: state.persisted);
      _installerHandedOff = true;
      persisted = state.persisted.copyWith(
        phase: AppUpdatePhase.updaterStarted,
        lastUpdateResult: 'UPDATER_STARTED',
        clearLastError: true,
      );
      await _setState(
        state.copyWith(
          phase: AppUpdatePhase.updaterStarted,
          persisted: persisted,
        ),
      );
    } catch (error, stackTrace) {
      if (_restartGuard is UpdateRestartLeaseGuard) {
        (_restartGuard as UpdateRestartLeaseGuard).releaseRestart();
      }
      TraceLog.log(
        'AppUpdate',
        'secure updater launch failed',
        error: error,
        stackTrace: stackTrace,
      );
      _reportUpdaterFailure(error, stackTrace, 'UPDATER_LAUNCH_FAILED');
      persisted = state.persisted.copyWith(
        phase: AppUpdatePhase.installFailed,
        lastUpdateResult: 'UPDATER_LAUNCH_FAILED',
        lastErrorCode: 'UPDATER_LAUNCH_FAILED',
      );
      await _setState(
        state.copyWith(
          phase: AppUpdatePhase.installFailed,
          persisted: persisted,
        ),
      );
      _telemetry.event(
        'UPDATE_INSTALL_FAILED',
        installedRelease: state.installedRelease,
        persisted: persisted,
        result: 'UPDATER_LAUNCH_FAILED',
      );
    }
  }

  Future<void> retryBlockedUpdate() => requestInstallPreparedUpdate();

  Future<void> _ensureLoaded() {
    if (_loaded) return Future<void>.value();
    final existing = _loadFuture;
    if (existing != null) return existing;

    late final Future<void> future;
    future = _persistence
        .load()
        .then((persisted) async {
          if (!mounted) return;
          state = state.copyWith(
            phase: AppUpdatePhase.checking,
            persisted: persisted,
          );
          await _restoreLoadedState(persisted);
          if (persisted.lastErrorCode == 'RECOVERED_TRANSIENT_STATE') {
            await _persistence.save(persisted);
          }
          _loaded = true;
        })
        // La carga NUNCA puede propagar: se ejecuta durante el arranque y un
        // fallo aquí llegaba al manejador global de errores (aviso técnico) y
        // dejaba el actualizador reintentando en cada llamada.
        .catchError((Object error, StackTrace stackTrace) {
          _loaded = true;
          try {
            TraceLog.log(
              'AppUpdate',
              'state load failed (aislado, sin propagar)',
              error: error,
              stackTrace: stackTrace,
            );
          } catch (_) {
            // Ignorado a propósito.
          }
        })
        .whenComplete(() {
          if (identical(_loadFuture, future)) _loadFuture = null;
        });
    _loadFuture = future;
    return future;
  }

  Future<void> _restoreLoadedState(PersistedUpdateState persisted) async {
    if (persisted.phase == AppUpdatePhase.readyToInstall) {
      final valid = await _verifyPreparedArtifact();
      await _setState(
        state.copyWith(
          phase: valid
              ? AppUpdatePhase.readyToInstall
              : AppUpdatePhase.installFailed,
          persisted: persisted.copyWith(
            phase: valid
                ? AppUpdatePhase.readyToInstall
                : AppUpdatePhase.installFailed,
            clearArtifact: !valid,
            lastErrorCode: valid ? null : 'PREPARED_FILE_INVALID',
          ),
        ),
      );
    } else {
      state = state.copyWith(phase: persisted.phase);
    }
  }

  Future<bool> _verifyPreparedArtifact({UpdateManifest? manifest}) async {
    final cached = state.persisted;
    if (cached.targetBuild == null ||
        cached.fileSizeExpected == null ||
        cached.fileSizeExpected! <= 0 ||
        cached.sha256Expected == null ||
        !RegExp(r'^[a-fA-F0-9]{64}$').hasMatch(cached.sha256Expected!)) {
      return false;
    }
    try {
      final path = await _downloader.resolvePreparedArtifact(cached);
      await _verifier.verifySha256(
        filePath: path,
        expectedSha256: cached.sha256Expected!,
      );
      var allowUnsigned =
          _trustPolicy.allowUnsignedProduction &&
          cached.signatureStatus == 'NotSigned' &&
          cached.signatureAcceptedBy == 'ProductionUnsignedPolicy';
      if (manifest != null) {
        final decision = _trustPolicy.evaluate(
          manifest: manifest,
          currentBuild: state.installedRelease?.currentBuild ?? 0,
          bytesDownloaded: cached.fileSizeExpected!,
        );
        if (!decision.accepted) return false;
        allowUnsigned = decision.acceptedBy == 'ProductionUnsignedPolicy';
      }
      await _signatureVerifier.verifyPackage(
        filePath: path,
        updateRootPath: await _downloader.preparedUpdateRoot(),
        expectedSha256: cached.sha256Expected!,
        targetBuild: cached.targetBuild,
        allowUnsignedForProduction: allowUnsigned,
      );
      return true;
    } on Object {
      return false;
    }
  }

  Future<void> _runCheck() async {
    try {
      await _runCheckCore();
    } catch (error, stackTrace) {
      if (!mounted) return;
      // Frontera exterior del actualizador.
      //
      // `readInstalledRelease()` y `_reconcileInstallerResult()` quedan FUERA
      // del `try` interno porque pueden fallar antes de tener red o manifiesto:
      // una build UAT sin `DALEVENTAS_POS_ROOT` lanza justo ahí
      // (`windows_product_paths.dart`) y la excepción llegaba hasta `main.dart`,
      // que la mostraba como aviso técnico. Una venta NUNCA se interrumpe por
      // el actualizador: se registra, se avisa una vez al día y el POS sigue.
      try {
        TraceLog.log(
          'AppUpdate',
          'check failed (aislado, sin propagar)',
          error: error,
          stackTrace: stackTrace,
        );
      } catch (_) {
        // Ignorado a propósito.
      }
      _reportUpdaterFailure(error, stackTrace, 'CHECK_ERROR');
      await _preserveAfterCheckFailure();
      _checkFailed(error);
    }
  }

  Future<void> _runCheckCore() async {
    if (!_repository.isConfigured) {
      await _persistStable(
        phase: AppUpdatePhase.idle,
        result: 'CONFIG_DISABLED',
        clearTarget: true,
      );
      return;
    }

    final installedRelease = await _repository.readInstalledRelease();
    if (!mounted) return;
    if (installedRelease == null) {
      await _setState(
        state.copyWith(
          phase: AppUpdatePhase.unsupported,
          installedRelease: null,
          clearManifest: true,
          clearMessage: true,
          persisted: state.persisted.copyWith(
            phase: AppUpdatePhase.unsupported,
            lastUpdateCheckAt: DateTime.now(),
            lastUpdateResult: 'UNSUPPORTED_PLATFORM',
            clearTarget: true,
          ),
        ),
      );
      return;
    }

    if (await _reconcileInstallerResult(installedRelease)) {
      return;
    }
    if (!mounted) return;

    state = state.copyWith(
      phase: AppUpdatePhase.checking,
      installedRelease: installedRelease,
      clearMessage: true,
    );

    try {
      final manifest = await _repository.checkForUpdate(installedRelease);
      if (!mounted) return;
      _lastCheckedAt = _now();
      _armSafetyCheck();
      if (_needsRecovery) {
        TraceLog.log('AppUpdate', 'check recovered after transient failure');
      }
      _needsRecovery = false;
      _recoveryAttempts = 0;
      _recoveryTimer?.cancel();
      _recoveryTimer = null;

      if (!manifest.isNewerThan(installedRelease.currentBuild)) {
        final staleBuild = state.persisted.targetBuild;
        if (staleBuild != null) {
          await _discardBuildBestEffort(staleBuild);
        }
        await _setState(
          state.copyWith(
            phase: AppUpdatePhase.idle,
            installedRelease: installedRelease,
            manifest: manifest,
            checkedAt: _lastCheckedAt,
            clearMessage: true,
            persisted: state.persisted.copyWith(
              phase: AppUpdatePhase.idle,
              lastUpdateCheckAt: _lastCheckedAt,
              lastUpdateResult: 'UP_TO_DATE',
              clearTarget: true,
              clearLastError: true,
            ),
          ),
        );
        return;
      }

      final previousBuild = state.persisted.targetBuild;

      if (_hasPreparedArtifactFor(manifest) &&
          await _verifyPreparedArtifact(manifest: manifest)) {
        await _setState(
          state.copyWith(
            phase: AppUpdatePhase.readyToInstall,
            installedRelease: installedRelease,
            manifest: manifest,
            checkedAt: _lastCheckedAt,
            progress: UpdateDownloadProgress(
              bytesDownloaded: state.persisted.bytesDownloaded ?? 0,
              totalBytes:
                  state.persisted.fileSizeExpected ?? manifest.fileSize ?? 0,
            ),
            clearMessage: true,
            persisted: state.persisted.copyWith(
              phase: AppUpdatePhase.readyToInstall,
              lastUpdateCheckAt: _lastCheckedAt,
              lastUpdateResult: 'READY_TO_INSTALL',
              clearLastError: true,
            ),
          ),
        );
        return;
      }

      final dismissed = manifest.isDismissedBy(state.persisted.dismissedBuild);
      const phase = AppUpdatePhase.available;
      await _setState(
        state.copyWith(
          phase: phase,
          installedRelease: installedRelease,
          manifest: manifest,
          checkedAt: _lastCheckedAt,
          clearMessage: true,
          persisted: state.persisted.copyWith(
            phase: phase,
            targetBuild: manifest.buildNumber,
            targetVersion: manifest.version,
            fileSizeExpected: manifest.fileSize,
            sha256Expected: manifest.sha256?.toLowerCase(),
            bytesDownloaded: 0,
            clearArtifact: true,
            lastUpdateCheckAt: _lastCheckedAt,
            lastUpdateResult: dismissed ? 'AVAILABLE_DISMISSED' : 'AVAILABLE',
            clearLastError: true,
          ),
        ),
      );
      unawaited(
        _startBackgroundDownload(manifest).then((_) async {
          if (mounted &&
              state.phase == AppUpdatePhase.readyToInstall &&
              state.persisted.targetBuild == manifest.buildNumber &&
              previousBuild != null &&
              previousBuild != manifest.buildNumber) {
            await _discardBuildBestEffort(previousBuild);
          }
        }),
      );
    } catch (error, stackTrace) {
      if (!mounted) return;
      TraceLog.log(
        'AppUpdate',
        'silent check failed',
        error: error,
        stackTrace: stackTrace,
      );
      _reportUpdaterFailure(error, stackTrace, 'CHECK_ERROR');
      await _preserveAfterCheckFailure();
      _checkFailed(error);
    }
  }

  Future<void> _preserveAfterCheckFailure() async {
    if (!mounted) return;
    final prepared = await _verifyPreparedArtifact();
    if (!mounted) return;
    final phase = prepared
        ? (state.persisted.phase == AppUpdatePhase.installFailed
              ? AppUpdatePhase.installFailed
              : AppUpdatePhase.readyToInstall)
        : AppUpdatePhase.idle;
    await _setState(
      state.copyWith(
        phase: phase,
        clearManifest: !prepared,
        persisted: state.persisted.copyWith(
          phase: phase,
          clearArtifact: !prepared,
          lastUpdateCheckAt: DateTime.now(),
          lastUpdateResult: 'CHECK_ERROR',
          lastErrorCode: 'CHECK_ERROR',
        ),
      ),
    );
  }

  /// Reporta un fallo técnico del actualizador al sistema de errores.
  ///
  /// Silencioso para el usuario (la UI del updater ya comunica su estado) pero
  /// visible para la observabilidad: Guardian lo clasifica en `module=updater`.
  /// Nunca puede alterar el flujo del actualizador.
  void _reportUpdaterFailure(Object error, StackTrace stackTrace, String code) {
    try {
      // Un fallo del actualizador es **recuperable**: el comercio puede seguir
      // vendiendo. Se avisa con texto de negocio, nunca técnico, y como máximo
      // una vez al día por categoría (`updater`) para no interrumpir.
      final checking = code == 'CHECK_ERROR';
      AppErrorReporter.instance.record(
        error,
        stackTrace,
        context: 'actualizacion:$code',
        title: checking
            ? 'No pudimos comprobar las actualizaciones.'
            : 'No pudimos completar la actualización.',
        userMessage: 'Puedes seguir utilizando FullPOS normalmente.',
        severity: AppErrorSeverity.warning,
        notifyUser: true,
        noticeCategory: 'updater',
        dedupeKey: 'updater:$code',
      );
    } catch (_) {
      // Ignorado a propósito: la telemetría no puede romper el updater.
    }
  }

  bool _hasPreparedArtifactFor(UpdateManifest manifest) {
    final persisted = state.persisted;
    final targetBuild = manifest.buildNumber;
    final artifact = persisted.artifactRelativePath;
    if (targetBuild == null || artifact == null || artifact.trim().isEmpty) {
      return false;
    }
    if (persisted.targetBuild != targetBuild) return false;
    if (persisted.phase != AppUpdatePhase.readyToInstall &&
        persisted.phase != AppUpdatePhase.installFailed &&
        persisted.phase != AppUpdatePhase.idle) {
      return false;
    }
    final expectedSize = manifest.fileSize;
    if (expectedSize != null &&
        persisted.fileSizeExpected != null &&
        persisted.fileSizeExpected != expectedSize) {
      return false;
    }
    final expectedSha = manifest.sha256?.toLowerCase();
    if (expectedSha != null &&
        persisted.sha256Expected != null &&
        persisted.sha256Expected != expectedSha) {
      return false;
    }
    return true;
  }

  Future<bool> _reconcileInstallerResult(
    InstalledReleaseInfo installedRelease,
  ) async {
    final targetBuild = state.persisted.targetBuild;
    if (targetBuild == null) return false;
    if (state.persisted.phase == AppUpdatePhase.installFailed &&
        installedRelease.currentBuild < targetBuild) {
      return false;
    }
    final result = await _downloader.readInstallerResult(targetBuild);
    if (result?.result == 'UAC_CANCELLED' &&
        state.persisted.phase == AppUpdatePhase.readyToInstall &&
        state.persisted.lastUpdateResult == 'UAC_CANCELLED' &&
        installedRelease.currentBuild < targetBuild) {
      return false;
    }
    if (result == null || result.targetBuild != targetBuild) {
      if (installedRelease.currentBuild >= targetBuild) {
        await _setState(
          state.copyWith(
            phase: AppUpdatePhase.installedConfirmed,
            installedRelease: installedRelease,
            clearManifest: true,
            clearMessage: true,
            persisted: state.persisted.copyWith(
              phase: AppUpdatePhase.installedConfirmed,
              lastUpdateResult: 'INSTALLED_CONFIRMED',
              clearTarget: true,
              clearDismissedBuild: true,
              clearLastError: true,
            ),
          ),
        );
        await _discardBuildBestEffort(targetBuild);
        _telemetry.event(
          'UPDATE_INSTALL_SUCCESS',
          installedRelease: installedRelease,
          persisted: state.persisted,
          targetBuild: targetBuild,
          result: 'INSTALLED_CONFIRMED',
        );
        return true;
      }
      if (state.persisted.phase == AppUpdatePhase.updaterStarted) {
        await _setState(
          state.copyWith(
            phase: AppUpdatePhase.installFailed,
            installedRelease: installedRelease,
            clearMessage: true,
            persisted: state.persisted.copyWith(
              phase: AppUpdatePhase.installFailed,
              lastUpdateResult: 'UPDATER_RESULT_MISSING',
              lastErrorCode: 'UPDATER_RESULT_MISSING',
            ),
          ),
        );
        _telemetry.event(
          'UPDATE_INSTALL_FAILED',
          installedRelease: installedRelease,
          persisted: state.persisted,
          result: 'UPDATER_RESULT_MISSING',
        );
        return true;
      }
      return false;
    }

    if (installedRelease.currentBuild >= targetBuild) {
      await _setState(
        state.copyWith(
          phase: AppUpdatePhase.installedConfirmed,
          installedRelease: installedRelease,
          clearManifest: true,
          clearMessage: true,
          persisted: state.persisted.copyWith(
            phase: AppUpdatePhase.installedConfirmed,
            lastUpdateResult: 'INSTALLED_CONFIRMED',
            clearTarget: true,
            clearDismissedBuild: true,
            clearLastError: true,
          ),
        ),
      );
      await _discardBuildBestEffort(targetBuild);
      _telemetry.event(
        'UPDATE_INSTALL_SUCCESS',
        installedRelease: installedRelease,
        persisted: state.persisted,
        targetBuild: targetBuild,
        result: 'INSTALLED_CONFIRMED',
      );
      return true;
    }

    if (result.result == 'UAC_CANCELLED') {
      if (!await _verifyPreparedArtifact()) {
        await _setState(
          state.copyWith(
            phase: AppUpdatePhase.installFailed,
            persisted: state.persisted.copyWith(
              phase: AppUpdatePhase.installFailed,
              lastErrorCode: 'PREPARED_FILE_INVALID',
              clearArtifact: true,
            ),
          ),
        );
        return true;
      }
      if (!await _setState(
        state.copyWith(
          phase: AppUpdatePhase.readyToInstall,
          installedRelease: installedRelease,
          clearMessage: true,
          persisted: state.persisted.copyWith(
            phase: AppUpdatePhase.readyToInstall,
            lastUpdateResult: 'UAC_CANCELLED',
            lastErrorCode: 'UAC_CANCELLED',
          ),
        ),
      )) {
        return true;
      }
      _telemetry.event(
        'UPDATE_UAC_CANCELLED',
        installedRelease: installedRelease,
        persisted: state.persisted,
        result: 'UAC_CANCELLED',
      );
      return true;
    }

    if (result.result == 'SUCCESS' &&
        installedRelease.currentBuild < targetBuild) {
      await _setState(
        state.copyWith(
          phase: AppUpdatePhase.installFailed,
          installedRelease: installedRelease,
          clearMessage: true,
          persisted: state.persisted.copyWith(
            phase: AppUpdatePhase.installFailed,
            lastUpdateResult: 'POST_UPDATE_MISMATCH',
            lastErrorCode: 'POST_UPDATE_MISMATCH',
          ),
        ),
      );
      _telemetry.event(
        'UPDATE_INSTALL_FAILED',
        installedRelease: installedRelease,
        persisted: state.persisted,
        result: 'POST_UPDATE_MISMATCH',
      );
      return true;
    }

    if (state.persisted.phase == AppUpdatePhase.updaterStarted ||
        result.result == 'INSTALLER_FAILED' ||
        result.result == 'UPDATER_ERROR') {
      await _setState(
        state.copyWith(
          phase: AppUpdatePhase.installFailed,
          installedRelease: installedRelease,
          clearMessage: true,
          persisted: state.persisted.copyWith(
            phase: AppUpdatePhase.installFailed,
            lastUpdateResult: result.result,
            lastErrorCode: result.result,
          ),
        ),
      );
      _telemetry.event(
        'UPDATE_INSTALL_FAILED',
        installedRelease: installedRelease,
        persisted: state.persisted,
        result: result.result,
      );
      return true;
    }
    return false;
  }

  Future<void> _persistStable({
    required AppUpdatePhase phase,
    required String result,
    bool clearTarget = false,
  }) {
    final now = DateTime.now();
    return _setState(
      state.copyWith(
        phase: phase,
        clearManifest: clearTarget,
        clearMessage: true,
        persisted: state.persisted.copyWith(
          phase: phase,
          lastUpdateCheckAt: now,
          lastUpdateResult: result,
          clearTarget: clearTarget,
          clearLastError: true,
        ),
      ),
    );
  }

  Future<void> _startBackgroundDownload(UpdateManifest manifest) async {
    final existing = _downloadFuture;
    if (existing != null) return existing;

    late final Future<void> future;
    future = _downloadAndVerify(manifest).whenComplete(() {
      if (identical(_downloadFuture, future)) _downloadFuture = null;
    });
    _downloadFuture = future;
    return future;
  }

  Future<void> _downloadAndVerify(UpdateManifest manifest) async {
    final targetBuild = manifest.buildNumber;
    if (targetBuild == null) return;
    final initialTrust = _trustPolicy.evaluate(
      manifest: manifest,
      currentBuild: state.installedRelease?.currentBuild ?? 0,
      bytesDownloaded: manifest.fileSize ?? 0,
    );
    if (!initialTrust.accepted) {
      await _failDownload(
        manifest,
        targetBuild,
        initialTrust.errorCode!,
        UpdateSignatureVerificationException(initialTrust.errorCode!),
        StackTrace.current,
      );
      return;
    }

    await _setState(
      state.copyWith(
        phase: AppUpdatePhase.downloading,
        manifest: manifest,
        clearMessage: true,
        clearProgress: true,
        persisted: state.persisted.copyWith(
          phase: AppUpdatePhase.downloading,
          targetBuild: targetBuild,
          targetVersion: manifest.version,
          fileSizeExpected: manifest.fileSize,
          sha256Expected: manifest.sha256?.toLowerCase(),
          attempts: state.persisted.attempts + 1,
          clearArtifact: true,
          clearLastError: true,
        ),
      ),
    );

    try {
      var lastProgressSave = DateTime.now();
      final download = await _downloader.download(
        manifest,
        onProgress: (progress) {
          final next = state.copyWith(
            phase: AppUpdatePhase.downloading,
            manifest: manifest,
            progress: progress,
            persisted: state.persisted.copyWith(
              phase: AppUpdatePhase.downloading,
              bytesDownloaded: progress.bytesDownloaded,
              fileSizeExpected: progress.totalBytes,
              sha256Expected: manifest.sha256?.toLowerCase(),
            ),
          );
          state = next;
          final now = DateTime.now();
          if (progress.bytesDownloaded == progress.totalBytes ||
              now.difference(lastProgressSave) >= const Duration(seconds: 1)) {
            lastProgressSave = now;
            unawaited(_persistence.save(next.persisted));
          }
        },
      );

      await _setState(
        state.copyWith(
          phase: AppUpdatePhase.verifyingSha,
          manifest: manifest,
          progress: UpdateDownloadProgress(
            bytesDownloaded: download.bytesDownloaded,
            totalBytes: download.fileSizeExpected,
          ),
          persisted: state.persisted.copyWith(
            phase: AppUpdatePhase.verifyingSha,
            bytesDownloaded: download.bytesDownloaded,
            fileSizeExpected: download.fileSizeExpected,
            sha256Expected: manifest.sha256?.toLowerCase(),
          ),
        ),
      );

      await _verifier.verifySha256(
        filePath: download.partPath,
        expectedSha256: manifest.sha256 ?? '',
      );
      final trustDecision = _trustPolicy.evaluate(
        manifest: manifest,
        currentBuild: state.installedRelease?.currentBuild ?? 0,
        bytesDownloaded: download.bytesDownloaded,
      );
      if (!trustDecision.accepted) {
        await _discardBuildBestEffort(targetBuild);
        await _failDownload(
          manifest,
          targetBuild,
          trustDecision.errorCode ?? 'UPDATE_TRUST_REJECTED',
          UpdateSignatureVerificationException(
            trustDecision.errorCode ?? 'UPDATE_TRUST_REJECTED',
          ),
          StackTrace.current,
        );
        return;
      }

      await _setState(
        state.copyWith(
          phase: AppUpdatePhase.verifyingSignature,
          manifest: manifest,
          persisted: state.persisted.copyWith(
            phase: AppUpdatePhase.verifyingSignature,
          ),
        ),
      );

      await _signatureVerifier.verifyPackage(
        filePath: download.partPath,
        updateRootPath: download.updateRootPath,
        expectedSha256: manifest.sha256 ?? '',
        allowUnsignedForProduction:
            // The native verifier checks installer build before READY as well.
            trustDecision.acceptedBy == 'ProductionUnsignedPolicy',
        targetBuild: targetBuild,
      );
      await _downloader.promoteToReady(download);

      if (!await _setState(
        state.copyWith(
          phase: AppUpdatePhase.readyToInstall,
          manifest: manifest,
          progress: UpdateDownloadProgress(
            bytesDownloaded: download.bytesDownloaded,
            totalBytes: download.fileSizeExpected,
          ),
          persisted: state.persisted.copyWith(
            phase: AppUpdatePhase.readyToInstall,
            artifactRelativePath: download.artifactRelativePath,
            bytesDownloaded: download.bytesDownloaded,
            fileSizeExpected: download.fileSizeExpected,
            sha256Expected: manifest.sha256?.toLowerCase(),
            signatureStatus: trustDecision.signatureStatus,
            signatureAcceptedBy: trustDecision.acceptedBy,
            lastUpdateResult: 'READY_TO_INSTALL',
            clearLastError: true,
          ),
        ),
      )) {
        return;
      }
      _telemetry.event(
        'UPDATE_READY',
        installedRelease: state.installedRelease,
        persisted: state.persisted,
        targetBuild: targetBuild,
        result: 'READY_TO_INSTALL',
      );
    } on UpdateDownloadException catch (error, stackTrace) {
      await _failDownload(manifest, targetBuild, error.code, error, stackTrace);
    } on UpdateVerificationException catch (error, stackTrace) {
      await _discardBuildBestEffort(targetBuild);
      await _failDownload(manifest, targetBuild, error.code, error, stackTrace);
    } on UpdateSignatureVerificationException catch (error, stackTrace) {
      await _discardBuildBestEffort(targetBuild);
      await _failDownload(manifest, targetBuild, error.code, error, stackTrace);
    } catch (error, stackTrace) {
      await _discardBuildBestEffort(targetBuild);
      await _failDownload(
        manifest,
        targetBuild,
        'DOWNLOAD_FAILED',
        error,
        stackTrace,
      );
    }
  }

  Future<void> _discardBuildBestEffort(int targetBuild) async {
    try {
      await _downloader.discardBuild(targetBuild);
    } catch (error, stackTrace) {
      TraceLog.log(
        'AppUpdate',
        'discard build failed after update error',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  Future<void> _failDownload(
    UpdateManifest manifest,
    int targetBuild,
    String code,
    Object error,
    StackTrace stackTrace,
  ) async {
    TraceLog.log(
      'AppUpdate',
      'background download failed',
      error: error,
      stackTrace: stackTrace,
    );
    await _setState(
      state.copyWith(
        phase: AppUpdatePhase.installFailed,
        manifest: manifest,
        message: null,
        clearProgress: true,
        persisted: state.persisted.copyWith(
          phase: AppUpdatePhase.installFailed,
          targetBuild: targetBuild,
          targetVersion: manifest.version,
          fileSizeExpected: manifest.fileSize,
          sha256Expected: manifest.sha256?.toLowerCase(),
          clearArtifact: true,
          lastUpdateResult: 'DOWNLOAD_FAILED',
          lastErrorCode: code,
        ),
      ),
    );
  }

  Future<bool> _setState(AppUpdateState next) async {
    final critical =
        next.phase == AppUpdatePhase.readyToInstall ||
        next.phase == AppUpdatePhase.installRequested;
    if (critical && !await _persistence.saveAndConfirm(next.persisted)) {
      state = next.copyWith(
        phase: AppUpdatePhase.installFailed,
        persisted: next.persisted.copyWith(
          phase: AppUpdatePhase.installFailed,
          lastErrorCode: 'STATE_WRITE_FAILED',
        ),
        message:
            'No pudimos preparar la actualización. Puedes seguir trabajando.',
      );
      return false;
    }
    if (!mounted) return false;
    state = next;
    if (!critical) await _persistence.save(next.persisted);
    return true;
  }
}

typedef UpdateStateController = AppUpdateController;
