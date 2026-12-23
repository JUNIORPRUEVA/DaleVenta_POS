import 'dart:async';

import 'package:dio/dio.dart';

import '../debug/trace_log.dart';
import '../api/api_routes.dart';
import '../usage/client_telemetry_headers.dart';
import 'auth_session_events.dart';
import 'token_storage.dart';
import 'operation_scope.dart';

class AuthInterceptor extends Interceptor {
  final TokenStorage tokenStorage;
  final AuthSessionEvents sessionEvents;
  final Dio dio;
  final Dio _refreshDio;

  static const String _retryFlagKey = '__auth_retry';
  Future<_RefreshAttempt>? _refreshFuture;

  AuthInterceptor(
    this.tokenStorage,
    this.sessionEvents,
    this.dio, {
    Dio? refreshDio,
  }) : _refreshDio = refreshDio ?? Dio(dio.options);

  @override
  void onRequest(
    RequestOptions options,
    RequestInterceptorHandler handler,
  ) async {
    final seq = TraceLog.nextSeq();
    final sw = Stopwatch()..start();
    TraceLog.log(
      'AuthInterceptor',
      'onRequest start -> ${options.method} ${options.uri}',
      seq: seq,
    );

    try {
      if (_isLoginCandidate(options)) {
        options.headers.addAll(await ClientTelemetryHeaders.instance.headers());
        handler.next(options);
        return;
      }
      if (_isPublicAuthPath(options.path)) {
        TraceLog.log(
          'AuthInterceptor',
          'onRequest public auth path -> skip bearer token',
          seq: seq,
        );
        handler.next(options);
        return;
      }

      // TokenStorage already applies its own timeouts (secure/prefs).
      // Avoid a second outer timeout that can cause requests to go out
      // without Authorization on slower devices (notably Windows).
      final token = await tokenStorage.getAccessToken();
      final operationScope = options.extra['__operationScope'] as OperationScope? ??
          OperationScope.current;
      if (operationScope != null) {
        options.extra['__operationScope'] = operationScope;
        if (token == null || !operationScope.matchesToken(token)) {
          handler.reject(DioException(
            requestOptions: options,
            type: DioExceptionType.cancel,
            message: 'La sesión cambió. La operación permanece guardada para su empresa y usuario originales.',
          ));
          return;
        }
      }
      if (token != null && token.isNotEmpty) {
        options.headers['Authorization'] = 'Bearer $token';
        options.headers.addAll(await ClientTelemetryHeaders.instance.headers());
      }
      TraceLog.log(
        'AuthInterceptor',
        'onRequest token=${token == null ? 'null' : (token.isEmpty ? 'empty' : 'present')} (${sw.elapsedMilliseconds}ms)',
        seq: seq,
      );
    } on TimeoutException catch (e, st) {
      TraceLog.log(
        'AuthInterceptor',
        'onRequest getAccessToken() TIMEOUT -> continuing without token',
        seq: seq,
        error: e,
        stackTrace: st,
      );
    } catch (e, st) {
      TraceLog.log(
        'AuthInterceptor',
        'onRequest getAccessToken() ERROR -> continuing without token',
        seq: seq,
        error: e,
        stackTrace: st,
      );
    }

    handler.next(options);
  }

  bool _isAuthRefreshPath(String path) {
    // `path` puede venir como '/auth/refresh' o con baseUrl ya aplicada en algunos casos.
    return path == ApiRoutes.refresh || path.endsWith(ApiRoutes.refresh);
  }

  bool _isLoginCandidate(RequestOptions options) =>
      options.extra['loginCandidate'] == true &&
      options.method == 'GET' &&
      (options.path == ApiRoutes.usersMe ||
          options.path.endsWith(ApiRoutes.usersMe)) &&
      options.headers['Authorization'] is String;

  bool _isPublicAuthPath(String path) {
    return path == ApiRoutes.handoffExchange ||
        path.endsWith(ApiRoutes.handoffExchange) ||
        path == ApiRoutes.login ||
        path.endsWith(ApiRoutes.login) ||
        path == ApiRoutes.registerBusiness ||
        path.endsWith(ApiRoutes.registerBusiness) ||
        path == ApiRoutes.forgotPassword ||
        path.endsWith(ApiRoutes.forgotPassword) ||
        path == ApiRoutes.resetPassword ||
        path.endsWith(ApiRoutes.resetPassword) ||
        _isAuthRefreshPath(path);
  }

  Future<_RefreshAttempt> _ensureRefreshed({required int seq}) {
    _refreshFuture ??=
        () async {
          String? refreshToken;
          try {
            refreshToken = await tokenStorage.getRefreshToken();
          } on TimeoutException catch (e, st) {
            TraceLog.log(
              'AuthInterceptor',
              'getRefreshToken() TIMEOUT',
              seq: seq,
              error: e,
              stackTrace: st,
            );
          } catch (e, st) {
            TraceLog.log(
              'AuthInterceptor',
              'getRefreshToken() ERROR',
              seq: seq,
              error: e,
              stackTrace: st,
            );
          }

          if (refreshToken == null || refreshToken.isEmpty) {
            return const _RefreshAttempt.invalid();
          }

          final refreshed = await _refresh(refreshToken);
          if (!refreshed.isSuccess) {
            // Carrera de renovación: si otra petición ya renovó y guardó tokens
            // nuevos, este intento perdió usando el token anterior. El servidor
            // lo rechaza como inválido, pero la sesión sigue viva: se reutilizan
            // los tokens vigentes en vez de cerrar sesión.
            final winner = await _tokensUpdatedByAnotherRefresh(refreshToken);
            if (winner != null) return winner;
            return refreshed;
          }

          await tokenStorage.saveTokens(
            refreshed.accessToken!,
            (refreshed.refreshToken != null &&
                    refreshed.refreshToken!.isNotEmpty)
                ? refreshed.refreshToken
                : refreshToken,
          );
          return refreshed;
        }().whenComplete(() {
          _refreshFuture = null;
        });

    return _refreshFuture!;
  }

  /// Detecta que otra petición ya renovó la sesión mientras este intento perdía
  /// la carrera con el token anterior. Devuelve el intento con el access token
  /// vigente (sin volver a guardar nada) o `null` si no hubo carrera.
  Future<_RefreshAttempt?> _tokensUpdatedByAnotherRefresh(
    String sentRefreshToken,
  ) async {
    try {
      final currentRefresh = await tokenStorage.getRefreshToken();
      if (currentRefresh == null ||
          currentRefresh.isEmpty ||
          currentRefresh == sentRefreshToken) {
        return null;
      }
      final currentAccess = await tokenStorage.getAccessToken();
      if (currentAccess == null || currentAccess.isEmpty) return null;
      return _RefreshAttempt.success(accessToken: currentAccess);
    } catch (_) {
      return null;
    }
  }

  Future<_RefreshAttempt> _refresh(String refreshToken) async {
    try {
      final response = await _refreshDio.post(
        ApiRoutes.refresh,
        data: {'refreshToken': refreshToken},
      );
      final data = response.data;
      if (data is Map) {
        final newAccess = data['accessToken'] as String?;
        final newRefresh = data['refreshToken'] as String?;
        if (newAccess != null && newAccess.isNotEmpty) {
          return _RefreshAttempt.success(
            accessToken: newAccess,
            refreshToken: newRefresh,
          );
        }
      }
      return const _RefreshAttempt.failed();
    } on DioException catch (error) {
      final status = error.response?.statusCode ?? 0;
      if (status == 400 || status == 401 || status == 403) {
        return const _RefreshAttempt.invalid();
      }
      return const _RefreshAttempt.failed();
    } catch (_) {
      return const _RefreshAttempt.failed();
    }
  }

  @override
  void onError(DioException err, ErrorInterceptorHandler handler) async {
    // Candidate credentials are not the current local session. A rejected new
    // login must not refresh or revoke the previous user's session.
    if (_isLoginCandidate(err.requestOptions)) {
      handler.next(err);
      return;
    }
    final statusCode = err.response?.statusCode;
    final responseData = err.response?.data;
    final errorCode = responseData is Map
        ? (responseData['errorCode'] ?? responseData['code'])
              ?.toString()
              .toUpperCase()
        : null;
    final errorMessage = responseData is Map
        ? responseData['message']?.toString().toLowerCase()
        : responseData?.toString().toLowerCase();
    final licenseInactive =
        errorCode == 'LICENSE_BLOCKED' ||
        errorCode == 'LICENSE_EXPIRED' ||
        errorCode == 'LICENSE_INACTIVE' ||
        errorCode == 'LICENSE_RESTRICTED' ||
        errorCode == 'LICENSE_SUSPENDED' ||
        errorMessage?.contains('licencia no activa') == true ||
        errorMessage?.contains('licencia expirada') == true ||
        errorMessage?.contains('licencia bloqueada') == true;
    final publicAuthPath = _isPublicAuthPath(err.requestOptions.path);
    // Un 401/403 solo puede significar "la sesión dejó de ser válida" cuando la
    // petición llevaba credenciales. Sin cabecera Authorization no hay sesión
    // que invalidar, y escalar aquí a un logout encadenaba un bucle infinito:
    //   401 -> clearTokens -> recreación de companySettingsRepositoryProvider
    //   (que hace watch(authStateProvider)) -> nuevo GET /settings -> 401 -> ...
    // Verificado en UAT: 967 respuestas 401 de /settings en 5 minutos y login
    // imposible (el bucle borraba la sesión recién creada).
    final hadAuthHeader = err.requestOptions.headers.containsKey(
      'Authorization',
    );
    if (hadAuthHeader &&
        (statusCode == 401 || statusCode == 403) &&
        licenseInactive) {
      // Never retry the financial request or clear identity for a commercial
      // restriction. The license endpoint itself must not trigger a fetch loop.
      if (!publicAuthPath &&
          err.requestOptions.path.split('?').first != '/license') {
        sessionEvents.requestLicenseAccessRefresh();
      }
      return handler.next(err);
    }

    if (hadAuthHeader &&
        statusCode == 403 &&
        (errorCode == 'LICENSE_PRODUCT_LIMIT_REACHED' ||
            errorCode == 'LICENSE_USER_LIMIT_REACHED')) {
      sessionEvents.requestLicenseAccessRefresh();
      return handler.next(err);
    }

    final alreadyRetried = err.requestOptions.extra[_retryFlagKey] == true;
    if (statusCode == 401 &&
        hadAuthHeader &&
        !publicAuthPath &&
        !_isAuthRefreshPath(err.requestOptions.path) &&
        !alreadyRetried) {
      final seq = TraceLog.nextSeq();
      TraceLog.log(
        'AuthInterceptor',
        'onError 401 -> attempting refresh',
        seq: seq,
      );

      try {
        final refreshed = await _ensureRefreshed(seq: seq);
        if (refreshed.isSuccess && refreshed.accessToken != null) {
          final opts = err.requestOptions;
          opts.headers['Authorization'] = 'Bearer ${refreshed.accessToken}';
          opts.extra[_retryFlagKey] = true;

          // Dio no permite reutilizar FormData ya enviada (queda "finalized").
          // Clonamos para que el reintento funcione en uploads multipart.
          final data = opts.data;
          if (data is FormData) {
            opts.data = data.clone();
          }

          final retryResponse = await dio.fetch(opts);
          return handler.resolve(retryResponse);
        }
        if (refreshed.shouldLogout && hadAuthHeader) {
          sessionEvents.requestUnauthorizedLogout();
        }
      } catch (_) {
        // Fall through to original error.
      }
    }
    handler.next(err);
  }
}

class _RefreshAttempt {
  final String? accessToken;
  final String? refreshToken;
  final bool shouldLogout;

  const _RefreshAttempt({
    required this.accessToken,
    required this.refreshToken,
    required this.shouldLogout,
  });

  const _RefreshAttempt.success({
    required String accessToken,
    String? refreshToken,
  }) : this(
         accessToken: accessToken,
         refreshToken: refreshToken,
         shouldLogout: false,
       );

  const _RefreshAttempt.failed()
    : this(accessToken: null, refreshToken: null, shouldLogout: false);

  const _RefreshAttempt.invalid()
    : this(accessToken: null, refreshToken: null, shouldLogout: true);

  bool get isSuccess => accessToken != null && accessToken!.isNotEmpty;
}
