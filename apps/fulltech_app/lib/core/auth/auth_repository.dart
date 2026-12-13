import 'dart:async';
import '../api/server_connection.dart';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../api/api_client.dart';
import '../api/api_connectivity_interceptor.dart';
import '../api/api_diagnostics_interceptor.dart';
import '../api/api_error_mapper.dart';
import '../api/api_offline_cache_interceptor.dart';
import '../api/api_offline_circuit_breaker.dart';
import '../api/api_retry_interceptor.dart';
import '../api/api_routes.dart';
import '../errors/api_exception.dart';
import '../models/user_model.dart';
import '../network/network_reachability.dart';
import '../offline/offline_emergency_validation_interceptor.dart';
import '../offline/sync_queue_service.dart';
import '../utils/is_flutter_test.dart';
import 'admin_authorization_session.dart';
import 'auth_interceptor.dart';
import 'auth_session_events.dart';
import 'operation_scope.dart';
import 'token_storage.dart';
import 'offline_login.dart';
import '../debug/trace_log.dart';
import '../usage/client_telemetry_headers.dart';
import '../offline/offline_emergency_policy.dart';
import '../loading/app_loading_controller.dart';
import '../loading/loading_interceptor.dart';

enum SessionVerificationStatus { authenticated, invalid, deferred }

enum _RefreshOutcome { refreshed, invalid, failed }

class _SessionVerificationDeferred implements Exception {
  const _SessionVerificationDeferred();
}

class HydratedSession {
  final bool hasToken;
  final UserModel? user;

  const HydratedSession({required this.hasToken, this.user});

  const HydratedSession.empty() : this(hasToken: false);
}

class _TokenIdentity {
  const _TokenIdentity({this.userId, this.companyId, this.expiresAt});

  final String? userId;
  final String? companyId;
  final DateTime? expiresAt;

  bool get isExpired =>
      expiresAt != null && !expiresAt!.isAfter(DateTime.now().toUtc());
}

class SessionVerificationResult {
  final SessionVerificationStatus status;
  final UserModel? user;

  const SessionVerificationResult({required this.status, this.user});

  const SessionVerificationResult.invalid()
    : this(status: SessionVerificationStatus.invalid);

  const SessionVerificationResult.deferred({UserModel? user})
    : this(status: SessionVerificationStatus.deferred, user: user);

  const SessionVerificationResult.authenticated(UserModel user)
    : this(status: SessionVerificationStatus.authenticated, user: user);
}

final tokenStorageProvider = Provider<TokenStorage>((ref) => TokenStorage());

final networkReachabilityProvider = Provider<NetworkReachability>((ref) {
  return NetworkReachability();
});

final apiOfflineCircuitStateProvider = Provider<ApiOfflineCircuitState>((ref) {
  return ApiOfflineCircuitState();
});

final dioProvider = Provider<Dio>((ref) {
  final api = ApiClient();
  final storage = ref.watch(tokenStorageProvider);
  final sessionEvents = ref.watch(authSessionEventsProvider);
  final reachability = ref.watch(networkReachabilityProvider);
  final offlineStore = ref.watch(offlineStoreProvider);
  final offlineCircuitState = ref.watch(apiOfflineCircuitStateProvider);
  api.dio.interceptors.add(AuthInterceptor(storage, sessionEvents, api.dio));
  api.dio.interceptors.add(
    InterceptorsWrapper(
      onRequest: (options, handler) {
        final controller = ref.read(adminAuthorizationProvider.notifier);
        final tokens = controller.tokensForRequest(
          options.uri.toString(),
          method: options.method,
        ).take(8).toList(growable: false);
        options.headers.remove('x-admin-authorization');
        options.headers.remove('x-admin-authorizations');
        options.extra.remove('__admin_authorization_sent_grants');
        if (tokens.isNotEmpty) {
          options.headers['x-admin-authorization'] = tokens.first;
          if (tokens.length > 1) {
            options.headers['x-admin-authorizations'] = jsonEncode(tokens);
          }
          final consumable = controller.consumableTokensForRequest(
            options.uri.toString(), method: options.method,
          ).where(tokens.contains).toList(growable: false);
          options.extra['__admin_authorization_sent_grants'] = controller.actionGrantsForTokens(consumable);
        }
        handler.next(options);
      },
      onResponse: (response, handler) {
        final sent = response.requestOptions.extra['__admin_authorization_sent_grants'];
        if (sent is List<AdminAuthorizationState>) {
          ref
              .read(adminAuthorizationProvider.notifier)
              .consumeSentActionGrants(sent);
        }
        handler.next(response);
      },
      onError: (error, handler) {
        final sent = error.requestOptions.extra['__admin_authorization_sent_grants'];
        if (sent is List<AdminAuthorizationState>) {
          ref
              .read(adminAuthorizationProvider.notifier)
              .consumeSentActionGrants(sent);
        }
        handler.next(error);
      },
    ),
  );
  api.dio.interceptors.add(
    ApiConnectivityInterceptor(dio: api.dio, reachability: reachability),
  );
  api.dio.interceptors.add(
    OfflineEmergencyValidationInterceptor(tokenStorage: storage, dio: api.dio),
  );
  api.dio.interceptors.add(
    LoadingInterceptor(ref.read(appLoadingProvider.notifier)),
  );
  api.dio.interceptors.add(ApiDiagnosticsInterceptor());
  final offlineCacheInterceptor = ApiOfflineCacheInterceptor(
    store: offlineStore,
    fastFailActive: () => offlineCircuitState.isOfflineFastFailActive,
    scopeResolver: () async {
      final user = await storage.getUserSnapshot();
      final companyId = user?.companyId?.trim();
      final userId = user?.id.trim();
      if ((companyId ?? '').isEmpty || (userId ?? '').isEmpty) {
        return 'public';
      }
      return 'company:$companyId:user:$userId';
    },
  );
  api.dio.interceptors.add(
    ApiOfflineCircuitBreaker(
      state: offlineCircuitState,
      cachedResponseResolver: offlineCacheInterceptor.cachedResponseFor,
      onReachabilityChanged: (reachable) {
        ref.read(serverConnectionProvider.notifier).state = reachable
            ? ServerConnection.reachable
            : ServerConnection.unreachable;
      },
    ),
  );
  api.dio.interceptors.add(offlineCacheInterceptor);
  api.dio.interceptors.add(ApiRetryInterceptor(dio: api.dio));
  return api.dio;
});

final authRepositoryProvider = Provider<AuthRepository>((ref) {
  return AuthRepository(
    dio: ref.watch(dioProvider),
    storage: ref.watch(tokenStorageProvider),
    offlineLogin: OfflineLogin(server: ref.watch(dioProvider).options.baseUrl),
  );
});

class AuthRepository {
  final Dio _dio;
  final TokenStorage _storage;
  final OfflineLogin? _offlineLogin;
  bool _loginInProgress = false;
  int _authGeneration = 0;
  static const Duration _loginTimeout = Duration(seconds: 25);
  static const Duration _bootstrapTimeout = Duration(seconds: 12);
  static const Duration _storageTimeout = Duration(seconds: 3);

  AuthRepository({
    required Dio dio,
    required TokenStorage storage,
    OfflineLogin? offlineLogin,
  }) : _dio = dio,
       _storage = storage,
       _offlineLogin = offlineLogin;

  String _extractMessage(dynamic data, String fallback) {
    if (data is String && data.trim().isNotEmpty) return data;
    if (data is Map) {
      final message = data['message'];
      if (message is String && message.trim().isNotEmpty) return message;
      if (message is List && message.isNotEmpty) {
        final normalized = message
            .whereType<String>()
            .map((item) => item.trim())
            .where((item) => item.isNotEmpty)
            .toList();
        if (normalized.isNotEmpty) return normalized.join(' | ');
      }
      final error = data['error'];
      if (error is String && error.trim().isNotEmpty) return error;
    }
    return fallback;
  }

  ApiException _mapDioError(DioException error, String fallback) {
    return ApiErrorMapper.fromDio(error, fallbackMessage: fallback, dio: _dio);
  }

  ApiException _mapLoginError(ApiException error) {
    final normalizedMessage = error.message.trim().toLowerCase();
    final normalizedResponse = (error.responseBody ?? '').toLowerCase();
    final licenseInactive =
        normalizedMessage.contains('licencia') ||
        normalizedResponse.contains('license_inactive') ||
        normalizedResponse.contains('license_blocked') ||
        normalizedResponse.contains('license_expired') ||
        normalizedResponse.contains('licencia');

    if (licenseInactive) {
      return ApiException.detailed(
        message:
            'Tu licencia no está activa. Puedes comprar o renovar tu acceso por WhatsApp al 829-531-9442.',
        code: error.code,
        type: error.type,
        displayCode: 'LICENSE_INACTIVE',
        technicalDetails: error.technicalDetails,
        responseBody: error.responseBody,
        uri: error.uri,
        method: error.method,
        retryable: false,
      );
    }

    if (error.type == ApiErrorType.badRequest &&
        normalizedMessage.contains('email o identifier')) {
      return ApiException.detailed(
        message: 'Ingresa tu correo corporativo para iniciar sesión.',
        code: error.code,
        type: error.type,
        displayCode: error.displayCode,
        technicalDetails: error.technicalDetails,
        responseBody: error.responseBody,
        uri: error.uri,
        method: error.method,
        retryable: false,
      );
    }

    if (error.type == ApiErrorType.unauthorized) {
      if (normalizedMessage.contains('invalid credentials')) {
        return ApiException.detailed(
          message:
              'Correo o contraseña incorrectos. Verifica tus datos e inténtalo de nuevo.',
          code: error.code,
          type: error.type,
          displayCode: error.displayCode,
          technicalDetails: error.technicalDetails,
          responseBody: error.responseBody,
          uri: error.uri,
          method: error.method,
          retryable: false,
        );
      }

      if (normalizedMessage.contains('user blocked')) {
        return ApiException.detailed(
          message:
              'Tu cuenta está bloqueada temporalmente. Contacta a un administrador para reactivarla.',
          code: error.code,
          type: error.type,
          displayCode: error.displayCode,
          technicalDetails: error.technicalDetails,
          responseBody: error.responseBody,
          uri: error.uri,
          method: error.method,
          retryable: false,
        );
      }

      return ApiException.detailed(
        message:
            'No fue posible validar tus credenciales. Revisa tu correo y tu contraseña.',
        code: error.code,
        type: error.type,
        displayCode: error.displayCode,
        technicalDetails: error.technicalDetails,
        responseBody: error.responseBody,
        uri: error.uri,
        method: error.method,
        retryable: false,
      );
    }

    if (error.type == ApiErrorType.forbidden) {
      return ApiException.detailed(
        message:
            'Tu cuenta no tiene permisos para acceder en este momento. Si el problema continúa, contacta a administración.',
        code: error.code,
        type: error.type,
        displayCode: error.displayCode,
        technicalDetails: error.technicalDetails,
        responseBody: error.responseBody,
        uri: error.uri,
        method: error.method,
        retryable: false,
      );
    }

    if (error.type == ApiErrorType.timeout) {
      return ApiException.detailed(
        message:
            'El servicio tardó demasiado en responder. Revisa tu conexión e inténtalo nuevamente.',
        code: error.code,
        type: error.type,
        displayCode: error.displayCode,
        technicalDetails: error.technicalDetails,
        responseBody: error.responseBody,
        uri: error.uri,
        method: error.method,
        retryable: true,
      );
    }

    if (error.type == ApiErrorType.noInternet ||
        error.type == ApiErrorType.dns ||
        error.type == ApiErrorType.tls ||
        error.type == ApiErrorType.network) {
      return ApiException.detailed(
        message: _authConnectionMessage(error.type, action: 'iniciar sesión'),
        code: error.code,
        type: error.type,
        displayCode: error.displayCode,
        technicalDetails: error.technicalDetails,
        responseBody: error.responseBody,
        uri: error.uri,
        method: error.method,
        retryable: true,
      );
    }

    if (error.type == ApiErrorType.config) {
      return ApiException.detailed(
        message:
            'La app no está lista para conectarse. Revisa que tengas la versión correcta instalada.',
        code: error.code,
        type: error.type,
        displayCode: error.displayCode,
        technicalDetails: error.technicalDetails,
        responseBody: error.responseBody,
        uri: error.uri,
        method: error.method,
        retryable: false,
      );
    }

    if (error.type == ApiErrorType.server) {
      return ApiException.detailed(
        message:
            'El servicio presentó un problema al procesar el inicio de sesión. Intenta nuevamente en unos momentos.',
        code: error.code,
        type: error.type,
        displayCode: error.displayCode,
        technicalDetails: error.technicalDetails,
        responseBody: error.responseBody,
        uri: error.uri,
        method: error.method,
        retryable: true,
      );
    }

    return ApiException.detailed(
      message:
          'No fue posible iniciar sesión en este momento. Intenta nuevamente.',
      code: error.code,
      type: error.type,
      displayCode: error.displayCode,
      technicalDetails: error.technicalDetails,
      responseBody: error.responseBody,
      uri: error.uri,
      method: error.method,
      retryable: error.retryable,
    );
  }

  ApiException _mapRegisterBusinessError(ApiException error) {
    if (error.type == ApiErrorType.timeout) {
      return ApiException.detailed(
        message:
            'La creación de tu negocio tardó más de lo esperado. Revisa tu conexión e intenta otra vez.',
        code: error.code,
        type: error.type,
        displayCode: error.displayCode,
        technicalDetails: error.technicalDetails,
        responseBody: error.responseBody,
        uri: error.uri,
        method: error.method,
        retryable: true,
      );
    }

    if (error.type == ApiErrorType.noInternet ||
        error.type == ApiErrorType.dns ||
        error.type == ApiErrorType.tls ||
        error.type == ApiErrorType.network) {
      return ApiException.detailed(
        message: _authConnectionMessage(error.type, action: 'crear tu negocio'),
        code: error.code,
        type: error.type,
        displayCode: error.displayCode,
        technicalDetails: error.technicalDetails,
        responseBody: error.responseBody,
        uri: error.uri,
        method: error.method,
        retryable: true,
      );
    }

    if (error.type == ApiErrorType.config) {
      return ApiException.detailed(
        message:
            'La app no está lista para crear negocios. Revisa que tengas la versión correcta instalada.',
        code: error.code,
        type: error.type,
        displayCode: error.displayCode,
        technicalDetails: error.technicalDetails,
        responseBody: error.responseBody,
        uri: error.uri,
        method: error.method,
        retryable: false,
      );
    }

    if (error.type == ApiErrorType.server) {
      return ApiException.detailed(
        message:
            'El servicio tuvo un problema al crear tu negocio. Intenta nuevamente en unos minutos.',
        code: error.code,
        type: error.type,
        displayCode: error.displayCode,
        technicalDetails: error.technicalDetails,
        responseBody: error.responseBody,
        uri: error.uri,
        method: error.method,
        retryable: true,
      );
    }

    return error;
  }

  String _authConnectionMessage(ApiErrorType type, {required String action}) {
    switch (type) {
      case ApiErrorType.noInternet:
        return 'No hay conexión a internet para $action. Conéctate y vuelve a intentar.';
      case ApiErrorType.dns:
        return 'No pudimos encontrar el servicio de FullPOS Cloud. Revisa tu internet o cambia de red e intenta otra vez.';
      case ApiErrorType.tls:
        return 'La conexión segura fue rechazada. Revisa la fecha y hora de tu PC, tu antivirus o la red donde estás conectado.';
      case ApiErrorType.network:
        return 'La conexión se interrumpió antes de completar la operación. Intenta otra vez en unos segundos.';
      case ApiErrorType.timeout:
        return 'El servicio tardó más de lo esperado. Revisa tu conexión e intenta otra vez.';
      case ApiErrorType.badRequest:
      case ApiErrorType.unauthorized:
      case ApiErrorType.forbidden:
      case ApiErrorType.notFound:
      case ApiErrorType.conflict:
      case ApiErrorType.server:
      case ApiErrorType.parse:
      case ApiErrorType.cancelled:
      case ApiErrorType.config:
      case ApiErrorType.unknown:
        return 'No se pudo $action en este momento. Intenta nuevamente.';
    }
  }

  UserModel? _userFromLoginResponse(dynamic data) {
    if (data is! Map) return null;
    final user = data['user'];
    if (user is! Map) return null;

    final normalized = user.cast<String, dynamic>();
    final id = (normalized['id'] ?? '').toString().trim();
    final email = (normalized['email'] ?? '').toString().trim();
    if (id.isEmpty || email.isEmpty) return null;

    return UserModel.fromJson({
      ...normalized,
      'requiresOnboarding': data['requiresOnboarding'] == true,
    });
  }

  UserModel _ensureCompanyFromAccessToken(UserModel user, String? accessToken) {
    if (user.companyId?.trim().isNotEmpty ?? false) return user;

    final jwtCompanyId = _companyIdFromAccessToken(accessToken);
    if (jwtCompanyId == null) return user;

    return UserModel.fromJson({...user.toJson(), 'companyId': jwtCompanyId});
  }

  UserModel _requireReadySession(
    UserModel user, {
    required bool accountCreated,
  }) {
    final userId = user.id.trim();
    final email = user.email.trim();
    final companyId = user.companyId?.trim() ?? '';
    if (userId.isNotEmpty && email.isNotEmpty && companyId.isNotEmpty) {
      return user;
    }

    throw ApiException.detailed(
      message: accountCreated
          ? 'Tu negocio fue creado, pero no pudimos preparar el acceso automático. Vuelve al acceso e inicia sesión con el correo y la contraseña que acabas de registrar.'
          : 'No pudimos preparar tu acceso. Intenta iniciar sesión nuevamente.',
      type: ApiErrorType.parse,
      displayCode: accountCreated
          ? 'CREATED_SESSION_INCOMPLETE'
          : 'SESSION_INCOMPLETE',
      retryable: false,
    );
  }

  Future<UserModel> _saveReadyRegisteredUser(UserModel user) async {
    try {
      final readyUser = _requireReadySession(user, accountCreated: true);
      await _storage.saveUserSnapshot(readyUser);
      unawaited(_refreshOfflineEmergencyAuthorizationSafe());
      return readyUser;
    } on ApiException {
      await _safeClearTokens();
      rethrow;
    }
  }

  String? _companyIdFromAccessToken(String? accessToken) {
    return _identityFromAccessToken(accessToken)?.companyId;
  }

  _TokenIdentity? _identityFromAccessToken(String? accessToken) {
    if (accessToken == null || accessToken.trim().isEmpty) return null;

    try {
      final parts = accessToken.split('.');
      if (parts.length < 2) return null;
      var payload = parts[1].replaceAll('-', '+').replaceAll('_', '/');
      while (payload.length % 4 != 0) {
        payload += '=';
      }
      final decoded = jsonDecode(utf8.decode(base64.decode(payload)));
      if (decoded is! Map) return null;
      final companyId = decoded['companyId']?.toString().trim();
      final userId = decoded['sub']?.toString().trim();
      final exp = decoded['exp'];
      DateTime? expiresAt;
      if (exp is num) {
        expiresAt = DateTime.fromMillisecondsSinceEpoch(
          exp.toInt() * 1000,
          isUtc: true,
        );
      }
      return _TokenIdentity(
        userId: userId == null || userId.isEmpty ? null : userId,
        companyId: companyId == null || companyId.isEmpty ? null : companyId,
        expiresAt: expiresAt,
      );
    } catch (_) {
      return null;
    }
  }

  bool _snapshotMatchesToken(UserModel user, _TokenIdentity identity) {
    final tokenUserId = identity.userId ?? '';
    final tokenCompanyId = identity.companyId ?? '';
    final userId = user.id.trim();
    final companyId = user.companyId?.trim() ?? '';
    if (tokenUserId.isEmpty || tokenCompanyId.isEmpty) return false;
    return userId == tokenUserId && companyId == tokenCompanyId;
  }

  UserModel _userFromMeResponse(dynamic data, String? accessToken) {
    final normalized = (data as Map).cast<String, dynamic>();
    final user = UserModel.fromJson(normalized);
    if (user.companyId?.trim().isNotEmpty ?? false) return user;

    final jwtCompanyId = _companyIdFromAccessToken(accessToken);
    if (jwtCompanyId == null) return user;

    return UserModel.fromJson({...normalized, 'companyId': jwtCompanyId});
  }

  Future<void> _safeClearTokens() async {
    try {
      await _storage.clearTokens().timeout(_storageTimeout);
    } catch (_) {}
  }

  Future<void> _refreshOfflineEmergencyAuthorizationSafe() async {
    try {
      await _dio
          .post(
            ApiRoutes.offlineEmergencyAuthorize,
            options: Options(
              extra: const {
                'silent': true,
                'skipLoader': true,
                'disableOfflineCache': true,
              },
            ),
          )
          .timeout(_bootstrapTimeout);
    } catch (_) {
      // La autorización offline es una capacidad de continuidad, no debe
      // bloquear el inicio de sesión online. Si falla, la venta offline quedará
      // bloqueada conservadoramente hasta una validación correcta.
    }
  }

  Future<HydratedSession> hydrateSession() async {
    try {
      final token = await _storage.getAccessToken().timeout(_storageTimeout);
      if (token == null || token.isEmpty) {
        return const HydratedSession.empty();
      }

      final identity = _identityFromAccessToken(token);
      if (identity == null ||
          (identity.userId ?? '').isEmpty ||
          (identity.companyId ?? '').isEmpty) {
        await _safeClearTokens();
        return const HydratedSession.empty();
      }

      final user = await _storage.getUserSnapshot().timeout(_storageTimeout);
      if (user != null && !_snapshotMatchesToken(user, identity)) {
        await _safeClearTokens();
        return const HydratedSession.empty();
      }

      if (identity.isExpired) {
        final refresh = await _storage.getRefreshToken().timeout(
          _storageTimeout,
        );
        if (refresh == null || refresh.isEmpty) {
          await _safeClearTokens();
          return const HydratedSession.empty();
        }
      }

      return HydratedSession(hasToken: true, user: user);
    } catch (_) {
      return const HydratedSession.empty();
    }
  }

  Future<UserModel> login(String email, String password) async {
    if (_loginInProgress) throw StateError('Ya hay un acceso en curso');
    _loginInProgress = true;
    final generation = ++_authGeneration;
    try {
      final normalizedEmail = email.trim();
      Response<dynamic> res;

      try {
        res = await _dio
            .post(
              ApiRoutes.login,
              data: {'email': normalizedEmail, 'password': password},
            )
            .timeout(_loginTimeout);
      } on DioException catch (firstError) {
        final status = firstError.response?.statusCode;
        final message = _extractMessage(firstError.response?.data, '');
        final shouldRetryWithIdentifier =
            status == 400 ||
            status == 422 ||
            message.toLowerCase().contains('identifier') ||
            message.toLowerCase().contains('internal server error');

        if (!shouldRetryWithIdentifier) rethrow;

        res = await _dio
            .post(
              ApiRoutes.login,
              data: {'identifier': normalizedEmail, 'password': password},
            )
            .timeout(_loginTimeout);
      }

      final access = res.data['accessToken'] as String?;
      final refresh = res.data['refreshToken'] as String?;
      try {
        final me = await _dio
            .get(
              ApiRoutes.usersMe,
              options: Options(
                headers: {'Authorization': 'Bearer $access'},
                extra: const {
                  'disableOfflineCache': true,
                  'skipLoader': true,
                  'loginCandidate': true,
                },
              ),
            )
            .timeout(_loginTimeout);
        final user = _requireReadySession(
          _userFromMeResponse(me.data, access),
          accountCreated: false,
        );
        return await _acceptLogin(
          user,
          access,
          refresh,
          email,
          password,
          generation,
        );
      } on DioException catch (error) {
        if (!_localLoginTransportFailure(error)) rethrow;
        final fallbackUser = _userFromLoginResponse(res.data);
        if (fallbackUser != null) {
          final user = _requireReadySession(
            _ensureCompanyFromAccessToken(fallbackUser, access),
            accountCreated: false,
          );
          return await _acceptLogin(
            user,
            access,
            refresh,
            email,
            password,
            generation,
          );
        }
        rethrow;
      } on TimeoutException {
        final fallbackUser = _userFromLoginResponse(res.data);
        if (fallbackUser != null) {
          final user = _requireReadySession(
            _ensureCompanyFromAccessToken(fallbackUser, access),
            accountCreated: false,
          );
          return await _acceptLogin(
            user,
            access,
            refresh,
            email,
            password,
            generation,
          );
        }
        rethrow;
      }
    } on TimeoutException {
      if (_offlineLogin?.enabled == true) {
        return await _unlockLocal(email, password, generation);
      }
      throw const ApiException.detailed(
        message:
            'El servicio tardó demasiado en responder. Inténtalo de nuevo.',
        type: ApiErrorType.timeout,
        displayCode: 'NETWORK_TIMEOUT',
        retryable: true,
      );
    } on DioException catch (e) {
      if (_localLoginTransportFailure(e) && _offlineLogin?.enabled == true) {
        return await _unlockLocal(email, password, generation);
      }
      if (e.response?.statusCode == 401 || e.response?.statusCode == 403) {
        await _forgetLocalSafely(email);
      }
      throw _mapLoginError(_mapDioError(e, 'No se pudo iniciar sesión'));
    } on ApiException catch (e) {
      throw _mapLoginError(e);
    } catch (_) {
      rethrow;
    } finally {
      _loginInProgress = false;
    }
  }

  bool _localLoginTransportFailure(DioException error) =>
      error.type == DioExceptionType.connectionError ||
      error.type == DioExceptionType.connectionTimeout ||
      error.type == DioExceptionType.sendTimeout ||
      error.type == DioExceptionType.receiveTimeout ||
      const [500, 502, 503, 504].contains(error.response?.statusCode);

  Future<UserModel> _acceptLogin(
    UserModel user,
    String? access,
    String? refresh,
    String email,
    String password,
    int generation,
  ) async {
    final identity = _identityFromAccessToken(access);
    _checkLoginGeneration(generation);
    if (access == null ||
        access.isEmpty ||
        identity == null ||
        !_snapshotMatchesToken(user, identity)) {
      throw const ApiException.detailed(
        message: 'No pudimos verificar tu acceso. Intenta nuevamente.',
        type: ApiErrorType.parse,
        displayCode: 'SESSION_INCOMPLETE',
      );
    }
    // A previous verifier must not survive a confirmed password/permission change.
    await _forgetLocalSafely(email);
    _checkLoginGeneration(generation);
    await _storage.clearTokens();
    await _storage.saveTokens(access, refresh);
    await _storage.saveUserSnapshot(user);
    unawaited(
      _prepareLocalLogin(user, access, refresh, email, password, generation),
    );
    if (generation != _authGeneration) {
      await _storage.clearTokens();
      _checkLoginGeneration(generation);
    }
    return user;
  }

  Future<void> _prepareLocalLogin(
    UserModel user,
    String access,
    String? refresh,
    String email,
    String password,
    int generation,
  ) async {
    if (_offlineLogin?.enabled != true || refresh == null || refresh.isEmpty) {
      await _refreshOfflineEmergencyAuthorizationSafe();
      return;
    }
    try {
      final headers = await ClientTelemetryHeaders.instance.headers();
      final response = await _dio
          .post(
            ApiRoutes.offlineEmergencyAuthorize,
            options: Options(
              headers: headers,
              extra: const {
                'silent': true,
                'skipLoader': true,
                'disableOfflineCache': true,
              },
            ),
          )
          .timeout(_bootstrapTimeout);
      if (generation != _authGeneration || response.data is! Map) return;
      final accepted = await OfflineEmergencyPolicy()
          .recordAuthorizationResponse(
            data: (response.data as Map).cast<String, dynamic>(),
            companyId: user.companyId!,
            userId: user.id,
            deviceFingerprint: headers['x-client-device-id'] ?? '',
          );
      // A rejected/malformed new grant must never reuse an older cached grant
      // to enroll the password from this login.
      if (!accepted) return;
      await _offlineLogin!.enroll(
        email: email,
        password: password,
        session: OfflineLoginSession(user, access, refresh),
        stillCurrent: () async {
          final current = await _storage.getUserSnapshot();
          return generation == _authGeneration &&
              current?.id == user.id &&
              current?.companyId == user.companyId;
        },
      );
    } catch (_, stack) {
      TraceLog.log(
        'OfflineLogin',
        'No se pudo preparar el acceso local seguro',
        stackTrace: stack,
      );
    }
  }

  void _checkLoginGeneration(int generation) {
    if (generation != _authGeneration) {
      throw const ApiException.detailed(
        message: 'La sesión cambió. Vuelve a iniciar sesión.',
        type: ApiErrorType.cancelled,
        displayCode: 'LOGIN_SESSION_CHANGED',
      );
    }
  }

  Future<UserModel> _unlockLocal(
    String email,
    String password,
    int generation,
  ) async {
    final session = await _offlineLogin!.unlock(email, password);
    _checkLoginGeneration(generation);
    final identity = _identityFromAccessToken(session.accessToken);
    if (identity == null || !_snapshotMatchesToken(session.user, identity)) {
      throw OfflineLogin.unavailable;
    }
    await _storage.clearTokens();
    await _storage.saveTokens(session.accessToken, session.refreshToken);
    await _storage.saveUserSnapshot(session.user);
    if (generation != _authGeneration) {
      await _storage.clearTokens();
      _checkLoginGeneration(generation);
    }
    return session.user;
  }

  Future<void> _forgetLocalSafely(String email) async {
    try {
      await _offlineLogin?.forget(email);
    } catch (_, stack) {
      TraceLog.log(
        'OfflineLogin',
        'No se pudo retirar el acceso local',
        stackTrace: stack,
      );
    }
  }

  Future<void> forgetLocalAccess() async {
    ++_authGeneration;
    final user = await _storage.getUserSnapshot();
    if (user != null) await _forgetLocalSafely(user.email);
  }

  Future<void> observeLocalSession(UserModel user) async {
    if (_offlineLogin?.enabled != true) return;
    try {
      final previous = await _storage.getUserSnapshot();
      if (previous?.id == user.id &&
          previous!.email.trim().toLowerCase() !=
              user.email.trim().toLowerCase()) {
        await _forgetLocalSafely(previous.email);
      }
      final access = await _storage.getAccessToken();
      final refresh = await _storage.getRefreshToken();
      if (access == null || refresh == null) return;
      await _offlineLogin!.observeSession(
        OfflineLoginSession(user, access, refresh),
      );
    } catch (_, stack) {
      await _forgetLocalSafely(user.email);
      TraceLog.log(
        'OfflineLogin',
        'Se retiró el acceso local al no poder actualizarlo',
        stackTrace: stack,
      );
    }
  }

  Future<void> prepareLocalLock() async {
    ++_authGeneration;
    final user = await _storage.getUserSnapshot();
    if (user != null) await observeLocalSession(user);
  }

  Future<UserModel> registerBusiness(Map<String, dynamic> payload) async {
    try {
      final res = await _dio
          .post(ApiRoutes.registerBusiness, data: payload)
          .timeout(_loginTimeout);
      final access = res.data['accessToken'] as String?;
      final refresh = res.data['refreshToken'] as String?;
      if (access != null && access.isNotEmpty) {
        await _storage.saveTokens(access, refresh);
      }
      final fallbackUser = _userFromLoginResponse(res.data);
      if (fallbackUser == null) {
        await _safeClearTokens();
        throw const ApiException.detailed(
          message:
              'Tu negocio fue creado, pero no pudimos preparar el acceso automático. Vuelve al acceso e inicia sesión con el correo y la contraseña que acabas de registrar.',
          type: ApiErrorType.parse,
          displayCode: 'CREATED_SESSION_INCOMPLETE',
          retryable: false,
        );
      }
      try {
        final me = await _dio
            .get(
              ApiRoutes.usersMe,
              options: Options(
                extra: const {'disableOfflineCache': true, 'skipLoader': true},
              ),
            )
            .timeout(_loginTimeout);
        return await _saveReadyRegisteredUser(
          _userFromMeResponse(me.data, access),
        );
      } on DioException {
        return await _saveReadyRegisteredUser(
          _ensureCompanyFromAccessToken(fallbackUser, access),
        );
      } on TimeoutException {
        return await _saveReadyRegisteredUser(
          _ensureCompanyFromAccessToken(fallbackUser, access),
        );
      } on ApiException {
        await _safeClearTokens();
        rethrow;
      }
    } on TimeoutException {
      throw const ApiException.detailed(
        message:
            'El servicio tardó demasiado creando tu negocio. Inténtalo de nuevo.',
        type: ApiErrorType.timeout,
        displayCode: 'NETWORK_TIMEOUT',
        retryable: true,
      );
    } on DioException catch (e) {
      throw _mapRegisterBusinessError(
        _mapDioError(e, 'No se pudo crear el negocio'),
      );
    }
  }

  Future<String> requestPasswordReset(String email) async {
    try {
      final res = await _dio
          .post(ApiRoutes.forgotPassword, data: {'email': email.trim()})
          .timeout(_loginTimeout);
      final data = res.data;
      if (data is Map && data['message'] is String) {
        return data['message'] as String;
      }
      return 'Si tu cuenta permite recuperación por correo, recibirás las instrucciones correspondientes. De lo contrario, contacta al administrador de tu empresa.';
    } on TimeoutException {
      throw const ApiException.detailed(
        message:
            'El servicio tardó demasiado procesando la solicitud. Inténtalo de nuevo.',
        type: ApiErrorType.timeout,
        displayCode: 'NETWORK_TIMEOUT',
        retryable: true,
      );
    } on DioException catch (e) {
      throw _mapDioError(e, 'No se pudo solicitar la recuperación');
    }
  }

  Future<void> resetPassword({
    required String token,
    required String password,
  }) async {
    try {
      await _dio
          .post(
            ApiRoutes.resetPassword,
            data: {'token': token.trim(), 'password': password},
          )
          .timeout(_loginTimeout);
    } on TimeoutException {
      throw const ApiException.detailed(
        message:
            'El servicio tardó demasiado restableciendo la contraseña. Inténtalo de nuevo.',
        type: ApiErrorType.timeout,
        displayCode: 'NETWORK_TIMEOUT',
        retryable: true,
      );
    } on DioException catch (e) {
      throw _mapDioError(e, 'No se pudo restablecer la contraseña');
    }
  }

  Future<AccountDeletionPreview> getAccountDeletionPreview() async {
    try {
      final res = await _dio
          .get(ApiRoutes.accountDeletionPreview)
          .timeout(_bootstrapTimeout);
      return AccountDeletionPreview.fromJson(
        (res.data as Map).cast<String, dynamic>(),
      );
    } on DioException catch (e) {
      throw _mapDioError(e, 'No se pudo preparar la eliminacion de cuenta');
    } on TimeoutException {
      throw const ApiException.detailed(
        message: 'El servicio tardó demasiado preparando la eliminación.',
        type: ApiErrorType.timeout,
        displayCode: 'NETWORK_TIMEOUT',
        retryable: true,
      );
    }
  }

  Future<AccountDeletionResult> deleteAccount({
    required String password,
    String? confirmationPhrase,
  }) async {
    try {
      final res = await _dio
          .delete(
            ApiRoutes.accountDelete,
            data: {
              'password': password,
              if (confirmationPhrase != null)
                'confirmationPhrase': confirmationPhrase,
              'idempotencyKey': DateTime.now().microsecondsSinceEpoch
                  .toString(),
            },
          )
          .timeout(_loginTimeout);
      return AccountDeletionResult.fromJson(
        (res.data as Map).cast<String, dynamic>(),
      );
    } on DioException catch (e) {
      throw _mapDioError(e, 'No se pudo eliminar la cuenta');
    } on TimeoutException {
      throw const ApiException.detailed(
        message:
            'El servicio tardó demasiado eliminando la cuenta. Verifica el estado antes de intentar de nuevo.',
        type: ApiErrorType.timeout,
        displayCode: 'NETWORK_TIMEOUT',
        retryable: true,
      );
    }
  }

  Future<UserModel?> getMeOrNull({
    bool silent = false,
    bool allowCachedFallback = true,
    bool throwOnFailure = false,
  }) async {
    // Widget tests (smoke test) should not block on secure storage/network.
    // Those calls can hang in tests and leave pending timeout timers.
    // Note: `bool.fromEnvironment('FLUTTER_TEST')` would require --dart-define;
    // `flutter test` doesn't set that by default.
    if (isFlutterTest) {
      return null;
    }

    try {
      final token = await _storage.getAccessToken().timeout(_storageTimeout);
      if (token == null) return null;
      try {
        final res = await _dio
            .get(
              ApiRoutes.usersMe,
              options: Options(
                extra: {
                  'silent': silent,
                  'disableOfflineCache': true,
                  'skipLoader': true,
                },
              ),
            )
            .timeout(_bootstrapTimeout);
        final user = _userFromMeResponse(res.data, token);
        await observeLocalSession(user);
        await _storage.saveUserSnapshot(user);
        unawaited(_refreshOfflineEmergencyAuthorizationSafe());
        return user;
      } on DioException catch (e) {
        // Si expira, intenta refresh y reintenta
        if (e.response?.statusCode == 401) {
          final refreshOutcome = await _refreshAndSave(silent: silent);
          switch (refreshOutcome) {
            case _RefreshOutcome.refreshed:
              final res = await _dio
                  .get(
                    ApiRoutes.usersMe,
                    options: Options(
                      extra: {
                        'silent': silent,
                        'disableOfflineCache': true,
                        'skipLoader': true,
                      },
                    ),
                  )
                  .timeout(_bootstrapTimeout);
              final refreshedAccess = await _storage.getAccessToken();
              final user = _userFromMeResponse(res.data, refreshedAccess);
              await observeLocalSession(user);
              await _storage.saveUserSnapshot(user);
              unawaited(_refreshOfflineEmergencyAuthorizationSafe());
              return user;
            case _RefreshOutcome.invalid:
              await _safeClearTokens();
              return null;
            case _RefreshOutcome.failed:
              if (throwOnFailure) {
                throw const _SessionVerificationDeferred();
              }
              if (!allowCachedFallback) return null;
              return await _storage.getUserSnapshot();
          }
        }

        if (throwOnFailure) rethrow;
        if (!allowCachedFallback) return null;
        return await _storage.getUserSnapshot();
      } on TimeoutException {
        if (throwOnFailure) rethrow;
        if (!allowCachedFallback) return null;
        return await _storage.getUserSnapshot();
      }
    } catch (_) {
      if (throwOnFailure) rethrow;
      if (!allowCachedFallback) return null;
      return await _storage.getUserSnapshot();
    }
  }

  /// Canjea un ticket de handoff emitido por el sitio web (Astro).
  ///
  /// El ticket es de un solo uso, vive 2 minutos y no es un token: el backend
  /// lo consume y responde con una sesión ya rotada (access + refresh + user).
  /// Se reutiliza la misma normalización que `login`, de modo que el snapshot
  /// local, la empresa activa y el rol quedan idénticos a un acceso normal.
  Future<UserModel> exchangeHandoffTicket(
    String ticket, {
    Duration timeout = _loginTimeout,
  }) async {
    final raw = ticket.trim();
    if (raw.isEmpty) {
      throw ApiException.detailed(
        message: 'No pudimos preparar tu acceso. Inicia sesión nuevamente.',
        type: ApiErrorType.parse,
        displayCode: 'HANDOFF_TICKET_EMPTY',
        retryable: false,
      );
    }

    final cancellation = CancelToken();
    final res = await _dio
        .post(
          ApiRoutes.handoffExchange,
          data: {'ticket': raw},
          cancelToken: cancellation,
          options: Options(
            extra: const {
              'silent': true,
              'skipLoader': true,
              'disableOfflineCache': true,
              'disableRetry': true,
            },
          ),
        )
        .timeout(timeout, onTimeout: () {
          // A Future timeout alone leaves the one-use request alive. Cancel the
          // transport too, and never persist a response arriving after expiry.
          cancellation.cancel('Handoff deadline exceeded');
          throw TimeoutException('Handoff deadline exceeded', timeout);
        });

    final access = res.data['accessToken'] as String?;
    final refresh = res.data['refreshToken'] as String?;
    if (access == null || access.isEmpty || refresh == null || refresh.isEmpty) {
      throw ApiException.detailed(
        message: 'No pudimos preparar tu acceso. Inicia sesión nuevamente.',
        type: ApiErrorType.parse,
        displayCode: 'HANDOFF_NO_TOKEN',
        retryable: false,
      );
    }

    // The exchange already authenticates the user and returns the current
    // company/membership projection. A second /users/me before runApp added a
    // second deadline, telemetry/refresh dependencies and possible retries.
    final candidate = _userFromLoginResponse(res.data);
    if (candidate == null) throw StateError('Incomplete handoff identity');
    final user = _requireReadySession(
      _ensureCompanyFromAccessToken(candidate, access),
      accountCreated: true,
    );
    if (!OperationScope(user.companyId!, user.id).matchesToken(access)) {
      throw StateError('Handoff identity mismatch');
    }
    // Do not let a timed-out cleanup complete after saving the new identity.
    await _storage.clearTokens();
    await _storage.saveTokens(access, refresh);
    await _storage.saveUserSnapshot(user);
    unawaited(_refreshOfflineEmergencyAuthorizationSafe());
    return user;
  }

  /// Revoca la sesión actual en el servidor (logout voluntario del dispositivo).
  ///
  /// Es "best effort" y silencioso: si no hay red, si el servidor falla o si la
  /// sesión ya no existe, el llamador limpia igualmente las credenciales locales.
  /// No lanza excepciones ni produce ningún aviso visual.
  Future<void> revokeCurrentSession() async {
    try {
      await _dio
          .post(
            ApiRoutes.logout,
            options: Options(
              extra: const {
                'silent': true,
                'skipLoader': true,
                'disableOfflineCache': true,
              },
            ),
          )
          .timeout(const Duration(seconds: 2));
    } catch (_) {
      // Silencioso por diseño: el cierre de sesión local no depende de la red.
    }
  }

  Future<SessionVerificationResult> verifySession({bool silent = false}) async {
    if (isFlutterTest) {
      return const SessionVerificationResult.invalid();
    }

    final hydrated = await hydrateSession();
    if (!hydrated.hasToken) {
      return const SessionVerificationResult.invalid();
    }

    try {
      final user = await getMeOrNull(
        silent: silent,
        allowCachedFallback: false,
        throwOnFailure: true,
      );
      if (user != null) {
        return SessionVerificationResult.authenticated(user);
      }

      final refresh = await _storage.getRefreshToken().timeout(_storageTimeout);
      if (refresh != null && refresh.isNotEmpty) {
        return SessionVerificationResult.deferred(user: hydrated.user);
      }

      return const SessionVerificationResult.invalid();
    } on _SessionVerificationDeferred {
      return SessionVerificationResult.deferred(user: hydrated.user);
    } on DioException catch (e) {
      if (e.response?.statusCode == 401) {
        await _safeClearTokens();
        return const SessionVerificationResult.invalid();
      }

      return SessionVerificationResult.deferred(user: hydrated.user);
    } on TimeoutException {
      return SessionVerificationResult.deferred(user: hydrated.user);
    } catch (_) {
      return SessionVerificationResult.deferred(user: hydrated.user);
    }
  }

  Future<_RefreshOutcome> _refreshAndSave({bool silent = false}) async {
    final refresh = await _storage.getRefreshToken();
    if (refresh == null || refresh.isEmpty) return _RefreshOutcome.invalid;
    try {
      final res = await _dio.post(
        ApiRoutes.refresh,
        data: {'refreshToken': refresh},
        options: Options(extra: {'silent': silent}),
      );
      final access = res.data['accessToken'] as String?;
      final newRefresh = res.data['refreshToken'] as String?;
      if (access != null && access.isNotEmpty) {
        await _storage.saveTokens(
          access,
          (newRefresh != null && newRefresh.isNotEmpty) ? newRefresh : refresh,
        );
        return _RefreshOutcome.refreshed;
      }
    } on DioException catch (e) {
      final status = e.response?.statusCode ?? 0;
      if (status == 400 || status == 401 || status == 403) {
        // Carrera de renovación: otra petición ya rotó el token y la sesión
        // sigue viva. No se cierra sesión; el llamador reintenta con el token
        // vigente que ya está guardado.
        if (await _tokensRotatedByAnotherRequest(refresh)) {
          return _RefreshOutcome.refreshed;
        }
        return _RefreshOutcome.invalid;
      }
      return _RefreshOutcome.failed;
    } catch (_) {
      return _RefreshOutcome.failed;
    }
    return _RefreshOutcome.failed;
  }

  /// `true` cuando otra petición rotó el refresh token mientras este intento
  /// usaba el anterior (carrera de renovación con la sesión aún válida).
  Future<bool> _tokensRotatedByAnotherRequest(String sentRefreshToken) async {
    try {
      final current = await _storage.getRefreshToken().timeout(_storageTimeout);
      if (current == null || current.isEmpty || current == sentRefreshToken) {
        return false;
      }
      final access = await _storage.getAccessToken().timeout(_storageTimeout);
      return access != null && access.isNotEmpty;
    } catch (_) {
      return false;
    }
  }
}

class AccountDeletionPreview {
  const AccountDeletionPreview({
    required this.mode,
    required this.memberships,
    required this.activeCompanyRole,
    required this.isOnlyOwner,
    required this.companyWillBeDeleted,
    required this.requiresCompanyConfirmationPhrase,
    required this.blockingOwnedCompanies,
    required this.affectedDataCategories,
  });

  final String mode;
  final int memberships;
  final String? activeCompanyRole;
  final bool isOnlyOwner;
  final bool companyWillBeDeleted;
  final bool requiresCompanyConfirmationPhrase;
  final int blockingOwnedCompanies;
  final List<String> affectedDataCategories;

  factory AccountDeletionPreview.fromJson(Map<String, dynamic> json) {
    return AccountDeletionPreview(
      mode: (json['mode'] ?? 'personal_account').toString(),
      memberships: (json['memberships'] as num?)?.toInt() ?? 0,
      activeCompanyRole: json['activeCompanyRole']?.toString(),
      isOnlyOwner: json['isOnlyOwner'] == true,
      companyWillBeDeleted: json['companyWillBeDeleted'] == true,
      requiresCompanyConfirmationPhrase:
          json['requiresCompanyConfirmationPhrase'] == true,
      blockingOwnedCompanies:
          (json['blockingOwnedCompanies'] as num?)?.toInt() ?? 0,
      affectedDataCategories: (json['affectedDataCategories'] as List? ?? [])
          .map((item) => item.toString())
          .toList(growable: false),
    );
  }
}

class AccountDeletionResult {
  const AccountDeletionResult({
    required this.ok,
    required this.deletionReceiptId,
    required this.companyDeleted,
  });

  final bool ok;
  final String deletionReceiptId;
  final bool companyDeleted;

  factory AccountDeletionResult.fromJson(Map<String, dynamic> json) {
    return AccountDeletionResult(
      ok: json['ok'] == true,
      deletionReceiptId: (json['deletionReceiptId'] ?? '').toString(),
      companyDeleted: json['companyDeleted'] == true,
    );
  }
}
