import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:package_info_plus/package_info_plus.dart';

import '../api/api_routes.dart';
import '../api/env.dart';
import '../config/product_config.dart';
import '../debug/trace_log.dart';
import 'app_update_models.dart';
import 'update_check_failure.dart';

final appUpdateRepositoryProvider = Provider<AppUpdateRepository>((ref) {
  return AppUpdateRepository();
});

class AppUpdateRepository {
  AppUpdateRepository({
    Dio? dio,
    List<Uri>? checkEndpoints,
    Future<void> Function(Duration)? delay,
  }) : _dio = dio,
       _checkEndpoints = checkEndpoints,
       _delay = delay ?? Future<void>.delayed;

  final Dio? _dio;
  final List<Uri>? _checkEndpoints;
  final Future<void> Function(Duration) _delay;

  static const productionBackup =
      'https://fullposcloud.fulltechrd.com/desktop-updates/check';

  /// No production fallback is attached to custom, local or UAT backends.
  static List<Uri> endpointsFor(
    String baseUrl, {
    bool allowProductionBackup = true,
  }) {
    final primary = Uri.parse(
      '${baseUrl.replaceFirst(RegExp(r'/+$'), '')}${ApiRoutes.releaseCheckUpdate}',
    );
    return [
      primary,
      if (allowProductionBackup &&
          baseUrl.replaceFirst(RegExp(r'/+$'), '') ==
              ProductConfig.productionApiBaseUrl)
        Uri.parse(productionBackup),
    ];
  }

  bool get isConfigured =>
      !Env.appUpdatesDisabled && Env.apiBaseUrl.trim().isNotEmpty;

  ReleasePlatform? getSupportedPlatform() {
    if (kIsWeb) return null;
    return defaultTargetPlatform == TargetPlatform.windows
        ? ReleasePlatform.windows
        : null;
  }

  Future<InstalledReleaseInfo?> readInstalledRelease() async {
    final platform = getSupportedPlatform();
    if (platform == null) return null;

    final info = await PackageInfo.fromPlatform();
    final currentVersion = info.version.trim().isEmpty
        ? '0.0.0'
        : info.version.trim();
    final currentBuild = int.tryParse(info.buildNumber.trim()) ?? 0;

    return InstalledReleaseInfo(
      platform: platform,
      currentVersion: currentVersion,
      currentBuild: currentBuild,
    );
  }

  Future<UpdateManifest> checkForUpdate(
    InstalledReleaseInfo installedRelease,
  ) async {
    if (installedRelease.platform != ReleasePlatform.windows) {
      return UpdateManifest.noUpdate();
    }

    final seq = TraceLog.nextSeq();
    TraceLog.log(
      'AppUpdate',
      'check start ${installedRelease.platform.apiValue} ${installedRelease.currentVersion}+${installedRelease.currentBuild}',
      seq: seq,
    );

    final ownsDio = _dio == null;
    final dio =
        _dio ??
        Dio(
          BaseOptions(
            baseUrl: Env.apiBaseUrl,
            connectTimeout: Duration(milliseconds: Env.apiTimeoutMs),
            sendTimeout: Duration(milliseconds: Env.apiTimeoutMs),
            receiveTimeout: Duration(milliseconds: Env.apiTimeoutMs),
            headers: {'Accept': 'application/json'},
          ),
        );

    final endpoints =
        _checkEndpoints ??
        endpointsFor(
          _dio?.options.baseUrl.isNotEmpty == true
              ? _dio!.options.baseUrl
              : Env.apiBaseUrl,
          allowProductionBackup: _dio == null && !kIsWeb,
        );
    try {
      Object? primaryFailure;
      StackTrace? primaryStack;
      for (var attempt = 0; attempt < 3; attempt++) {
        final endpoint =
            endpoints[attempt == 0 || endpoints.length == 1 ? 0 : 1];
        if (attempt > 0) await _delay(Duration(milliseconds: 500 * attempt));
        var backupReturnedHtml = false;
        try {
          final response = await dio.get<dynamic>(
            endpoint.toString(),
            options: Options(followRedirects: false),
            queryParameters: {
              'platform': installedRelease.platform.apiValue,
              'channel': 'stable',
              'version': installedRelease.currentVersion,
              'build': installedRelease.currentBuild,
            },
          );

          final data = response.data;
          if (data is! Map) {
            // An undeployed/rolled-back backup can return the website (200).
            // Reject it, but retain the primary network failure for recovery.
            if (attempt > 0 && endpoints.length > 1 && primaryFailure != null &&
                data is String && data.trimLeft().startsWith('<')) {
              backupReturnedHtml = true;
              Error.throwWithStackTrace(primaryFailure, primaryStack!);
            }
            throw const FormatException('Update manifest must be a JSON object');
          }

          // Keep the existing strict parser and its numeric-string compatibility.
          final parsed = UpdateManifest.fromJson(Map<String, dynamic>.from(data));
          final safe = parsed.isNewerThan(installedRelease.currentBuild)
              ? parsed
              : UpdateManifest.noUpdate();
          TraceLog.log(
            'AppUpdate',
            'check done update=${safe.updateAvailable} build=${safe.buildNumber ?? 'none'}',
            seq: seq,
          );
          return safe;
        } catch (error, stack) {
          if (backupReturnedHtml) {
            Error.throwWithStackTrace(primaryFailure!, primaryStack!);
          }
          if (attempt == 0) {
            primaryFailure = error;
            primaryStack = stack;
          }
          TraceLog.log(
            'AppUpdate',
            'check attempt=${attempt + 1} host=${endpoint.host} stage=${updateCheckFailureStage(error)}',
            seq: seq,
          );
          // A PWA rollback may remove the new fallback route. Keep the original
          // network failure recoverable instead of turning it into terminal 404.
          if (attempt > 0 &&
              endpoints.length > 1 &&
              error is DioException &&
              error.response?.statusCode == 404 &&
              primaryFailure != null) {
            Error.throwWithStackTrace(primaryFailure, primaryStack!);
          }
          if (!isRecoverableUpdateCheck(error) || attempt == 2) rethrow;
        }
      }
      throw StateError('No update endpoint available');
    } catch (error, stackTrace) {
      TraceLog.log(
        'AppUpdate',
        'check failed',
        seq: seq,
        error: error,
        stackTrace: stackTrace,
      );
      rethrow;
    } finally {
      if (ownsDio) dio.close(force: true);
    }
  }
}

typedef UpdateCheckService = AppUpdateRepository;
