import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_web_plugins/url_strategy.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:media_kit/media_kit.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'core/app_update/app_update_controller.dart';
import 'core/app_update/app_update_release_signals.dart';
import 'core/ai_assistant/presentation/widgets/global_ai_assistant_entry_point.dart';
import 'core/widgets/mobile_presentation_theme.dart';
import 'features/onboarding/presentation/widgets/activation_entry_point.dart';
import 'core/config/uat_identity.dart';
import 'core/api/env.dart';
import 'core/api/server_connection.dart';
import 'core/routing/app_router.dart';
import 'core/theme/app_colors.dart';
import 'core/theme/app_theme.dart';
import 'core/loading/app_loading_overlay.dart';
import 'core/loading/web_startup_cover.dart';
import 'core/auth/app_bootstrap_status.dart';
import 'core/auth/app_role.dart';
import 'core/auth/auth_provider.dart';
import 'core/routing/routes.dart';
import 'core/auth/session_handoff_bootstrap.dart';
import 'core/company/company_settings_repository.dart';
import 'core/debug/app_error_reporter.dart';
import 'core/debug/app_error_overlay.dart';
import 'core/debug/error_notice_gate.dart';
import 'core/debug/runtime_diagnostics.dart';
import 'core/guardian/guardian_bootstrap.dart';
import 'core/license/license_repository.dart';
import 'core/lifecycle/app_lifecycle_coordinator.dart';
import 'core/usage/usage_activity_boundary.dart';
import 'core/offline/sync_queue_service.dart';
import 'core/offline/sale_attempt_recovery_engine.dart';
import 'core/offline/sale_attempt_recovery_providers.dart';
import 'core/offline/offline_sync_handlers_bootstrap.dart';
import 'core/realtime/catalog_realtime_service.dart';
import 'core/realtime/operations_data_refresh_service.dart';
import 'core/realtime/operations_realtime_service.dart';
import 'core/startup/app_startup_controller.dart';
import 'core/startup/app_storage_scope_guard.dart';
import 'core/startup/initial_release_check.dart';
import 'core/app_update/update_guard_overlay.dart';
import 'core/widgets/fulltech_global_background.dart';
import 'features/contabilidad/contabilidad_init.dart';

class _GlobalErrorFallback extends StatefulWidget {
  final FlutterErrorDetails details;

  const _GlobalErrorFallback({required this.details});

  @override
  State<_GlobalErrorFallback> createState() => _GlobalErrorFallbackState();
}

class _GlobalErrorFallbackState extends State<_GlobalErrorFallback> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => completeWebStartup());
  }

  @override
  Widget build(BuildContext context) {
    return const ColoredBox(
      color: AppColors.surfaceMuted,
      child: Center(
        child: Icon(
          Icons.error_outline_rounded,
          size: 36,
          color: AppColors.error,
        ),
      ),
    );
  }
}

Future<void> main([List<String> args = const []]) async {
  runZonedGuarded(
    () async {
      WidgetsFlutterBinding.ensureInitialized();
      setWebStartupStage('preferences');
      // Capture startup failures before preferences or other async setup.
      GuardianBootstrap.installStartupCapture();
      // Límite de avisos recuperables: debe estar cargado antes de que
      // cualquier componente (por ejemplo el actualizador) reporte un error.
      // Si falla, el gate opera solo en memoria y nunca lanza.
      await ErrorNoticeGate.instance.load();
      await logFullPosRuntimeDiagnostics();
      usePathUrlStrategy();
      GoogleFonts.config.allowRuntimeFetching = false;
      if (!kIsWeb) {
        MediaKit.ensureInitialized();
      }
      _configureImageCacheForPlatform();
      _initializeSqlite();
      setWebStartupStage('storage');
      await AppStorageScopeGuard.ensureCurrentScope();

      // Handoff del sitio web: canjea `?handoff=` ANTES de que Riverpod
      // inicialice la sesión, para no pedir la contraseña una segunda vez.
      // Es no-op fuera de Web y nunca lanza.
      setWebStartupStage('session');
      final accessReady = await SessionHandoffBootstrap.consumeFromUrl();
      if (!accessReady) {
        SessionHandoffBootstrap.openRecoveryLogin();
        return;
      }

      FlutterError.onError = (details) {
        FlutterError.presentError(details);
        AppErrorReporter.instance.recordFlutterError(details);
      };

      // Guardian is enabled by default in release. Enrollment and server
      // authorization still determine whether incidents can be delivered.
      unawaited(GuardianBootstrap.start());

      ErrorWidget.builder = (details) {
        return _GlobalErrorFallback(details: details);
      };

      PlatformDispatcher.instance.onError = (error, stack) {
        AppErrorReporter.instance.record(error, stack, context: 'Platform');
        return true;
      };

      unawaited(
        ensureContabilidadLocale(
          locale: PlatformDispatcher.instance.locale.toString(),
        ),
      );

      setWebStartupStage('first-frame');
      runApp(const ProviderScope(child: AppBootstrap()));
    },
    (error, stack) {
      failWebStartup();
      AppErrorReporter.instance.record(error, stack, context: 'Zone');
    },
  );
}

void _configureImageCacheForPlatform() {
  if (!kIsWeb) return;
  final cache = PaintingBinding.instance.imageCache;
  cache.maximumSize = 80;
  cache.maximumSizeBytes = 32 * 1024 * 1024;
  debugPrint(
    'APP_BOOT imageCache platform=web maxEntries=${cache.maximumSize} maxBytes=${cache.maximumSizeBytes}',
  );
}

class AppBootstrap extends ConsumerStatefulWidget {
  const AppBootstrap({super.key});

  @override
  ConsumerState<AppBootstrap> createState() => _AppBootstrapState();
}

class _AppBootstrapState extends ConsumerState<AppBootstrap> {
  @override
  Widget build(BuildContext context) {
    return const MyApp();
  }
}

void _initializeSqlite() {
  if (kIsWeb) return;

  final platform = defaultTargetPlatform;
  if (platform == TargetPlatform.windows ||
      platform == TargetPlatform.linux ||
      platform == TargetPlatform.macOS) {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  }
}

class MyApp extends ConsumerStatefulWidget {
  const MyApp({super.key, this.enableBackgroundStartup = true});

  final bool enableBackgroundStartup;

  @override
  ConsumerState<MyApp> createState() => _MyAppState();
}

class _MyAppState extends ConsumerState<MyApp> with WidgetsBindingObserver {
  bool _webStartupCompleted = false;
  bool _backgroundStartupStarted = false;
  ProviderSubscription<AuthState>? _authStateSubscription;
  ProviderSubscription<ServerConnection>? _updateConnectionSubscription;
  StreamSubscription<LicenseRealtimeMessage>? _licenseRealtimeSubscription;
  Timer? _licensePollTimer;
  Timer? _cashPollTimer;
  final _lifecycleCoordinator = AppLifecycleCoordinator();

  /// Intervalo del polling ligero de revalidación del turno de caja. Solo
  /// corre en primer plano con sesión activa y es un GET silencioso de
  /// `/cash/state` (sin flicker). Justificación: es la red de seguridad para
  /// que, aunque el socket realtime no esté disponible (firewall, websocket
  /// caído) o un evento `cash.session.closed/opened` se pierda, el estado del
  /// turno (usuario+empresa, fuente de verdad = backend) converja entre
  /// dispositivos en <= 30s. No es agresivo: 1 petición ligera cada 30s.
  static const _cashPollInterval = Duration(seconds: 30);

  void _startCashRevalidationPolling() {
    _cashPollTimer?.cancel();
    _cashPollTimer = Timer.periodic(_cashPollInterval, (_) {
      if (!mounted) return;
      final auth = ref.read(authStateProvider);
      if (!auth.isAuthenticated) return;
      ref.read(operationsDataRefreshProvider).refreshCash(silent: true);
    });
  }

  void _stopCashRevalidationPolling() {
    _cashPollTimer?.cancel();
    _cashPollTimer = null;
  }

  void _refreshCashOnResume() {
    // Al volver al primer plano (Android/iOS/Windows) otro dispositivo pudo
    // abrir/cerrar el turno mientras esta app estuvo en background y el evento
    // realtime pudo perderse. Revalidamos en silencio contra el backend.
    ref.read(operationsDataRefreshProvider).refreshCash(silent: true);
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _updateConnectionSubscription = ref.listenManual(serverConnectionProvider, (
      previous,
      next,
    ) {
      if (widget.enableBackgroundStartup &&
          _backgroundStartupStarted &&
          next == ServerConnection.reachable &&
          previous != ServerConnection.reachable) {
        ref.read(appUpdateProvider.notifier).onServerReachable();
      }
    });
    _authStateSubscription = ref.listenManual<AuthState>(authStateProvider, (
      previous,
      next,
    ) {
      if (!widget.enableBackgroundStartup || !_backgroundStartupStarted) {
        return;
      }
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        if (next.isAuthenticated) {
          unawaited(ref.read(catalogRealtimeServiceProvider).connect(next));
          unawaited(ref.read(operationsRealtimeServiceProvider).connect(next));
          unawaited(
            _lifecycleCoordinator.runPendingSync(
              () =>
                  ref.read(syncQueueServiceProvider.notifier).processPending(),
            ),
          );
          _startLicensePolling();
        } else if (previous?.isAuthenticated == true && !next.isAuthenticated) {
          ref.read(catalogRealtimeServiceProvider).disconnect();
          ref.read(operationsRealtimeServiceProvider).disconnect();
          _stopLicensePolling();
        }
      });
    });
    if (!widget.enableBackgroundStartup) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      setState(() => _backgroundStartupStarted = true);
      unawaited(prepareAppFirstFrame());
      unawaited(
        runInitialReleaseCheck(
          ensureStartupReady: prepareAppFirstFrame,
          checkForUpdates: () async {
            if (Env.appUpdatesDisabled) return;
            if (!mounted) return;
            await ref.read(appUpdateProvider.notifier).scheduleInitialCheck();
          },
        ),
      );

      final authState = ref.read(authStateProvider);
      if (authState.isAuthenticated) {
        unawaited(ref.read(catalogRealtimeServiceProvider).connect(authState));
        unawaited(
          ref.read(operationsRealtimeServiceProvider).connect(authState),
        );
        _startLicensePolling();
      } else {
        ref.read(catalogRealtimeServiceProvider).disconnect();
        ref.read(operationsRealtimeServiceProvider).disconnect();
        _stopLicensePolling();
      }
      _licenseRealtimeSubscription ??= ref
          .read(operationsRealtimeServiceProvider)
          .licenseStream
          .listen(_handleLicenseRealtimeMessage);
    });
  }

  @override
  void dispose() {
    _stopLicensePolling();
    _stopCashRevalidationPolling();
    _licenseRealtimeSubscription?.cancel();
    _authStateSubscription?.close();
    _updateConnectionSubscription?.close();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  void _startLicensePolling() {
    if (_licensePollTimer?.isActive == true) return;
    unawaited(_checkLicenseNow());
    _licensePollTimer = Timer.periodic(const Duration(seconds: 8), (_) {
      unawaited(_checkLicenseNow());
    });
  }

  void _stopLicensePolling() {
    _licensePollTimer?.cancel();
    _licensePollTimer = null;
  }

  Future<bool> _checkLicenseNow() async {
    if (!mounted) return false;
    final authState = ref.read(authStateProvider);
    if (!authState.isAuthenticated) return false;
    try {
      await ref.read(refreshLicenseProvider)();
      return mounted;
    } catch (_) {
      // LicenseExpiryGate renders the server's restricted/blocked state.
      // Network failures and commercial expiry must not revoke the session.
      return false;
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!widget.enableBackgroundStartup) return;
    if (_backgroundStartupStarted) {
      ref
          .read(appUpdateProvider.notifier)
          .onForegroundChanged(state == AppLifecycleState.resumed);
    }

    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive ||
        state == AppLifecycleState.detached) {
      _stopCashRevalidationPolling();
      return;
    }
    if (state != AppLifecycleState.resumed) return;

    _startCashRevalidationPolling();
    unawaited(
      _lifecycleCoordinator.runPendingSync(
        () => ref.read(syncQueueServiceProvider.notifier).processPending(),
      ),
    );
    final updater = ref.read(appUpdateProvider.notifier);
    final previousUpdateCheck = updater.lastSuccessfulCheckAt;
    unawaited(
      _lifecycleCoordinator.runUpdateCheck(() async {
        if (Env.appUpdatesDisabled) return;
        await updater.checkAfterResume();
      }, succeeded: () => updater.lastSuccessfulCheckAt != previousUpdateCheck),
    );
    final authState = ref.read(authStateProvider);
    if (authState.isAuthenticated) {
      unawaited(ref.read(operationsRealtimeServiceProvider).connect(authState));
      _refreshCashOnResume();
      unawaited(
        _lifecycleCoordinator.runSessionValidation(
          () async => ref
              .read(authStateProvider.notifier)
              .refreshCurrentUser(silent: true),
        ),
      );
      unawaited(_lifecycleCoordinator.runLicenseValidation(_checkLicenseNow));
    }
  }

  void _handleLicenseRealtimeMessage(LicenseRealtimeMessage message) {
    unawaited(_checkLicenseNow());
    if (message.type == 'license.company_name_updated' ||
        message.license.containsKey('companyName')) {
      ref.invalidate(companySettingsProvider);
    }
    // Refresh from the authenticated endpoint: realtime payloads are signals,
    // never authority to revoke identity or grant commercial access.
  }

  @override
  Widget build(BuildContext context) {
    if (widget.enableBackgroundStartup && _backgroundStartupStarted) {
      ref.watch(offlineSyncHandlersBootstrapProvider);
      ref.watch(syncQueueBootstrapProvider);
      ref.watch(recoveryEngineBootstrapProvider);
      ref.read(syncQueueServiceProvider.notifier).onSyncCompleted = () {
        // Al cerrar una pasada de la cola, la conexión ya está comprobada:
        // es el mejor momento para verificar intentos inciertos.
        ref
            .read(recoveryEngineProvider)
            .runOnce(trigger: RecoveryTrigger.syncCompleted);
      };
      ref.watch(operationsDataRefreshProvider);
      ref.watch(appUpdateReleaseSignalsProvider);
    }
    ref.watch(appUpdateProvider);
    final router = ref.watch(routerProvider);
    final authState = ref.watch(authStateProvider);
    final role = authState.user?.appRole ?? AppRole.unknown;

    return MaterialApp.router(
      title: UatIdentity.appTitle(),
      debugShowCheckedModeBanner: false,
      locale: const Locale('es', 'DO'),
      supportedLocales: const [Locale('es', 'DO'), Locale('es')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      theme: _withHandCursorOnButtons(AppTheme.lightForRole(role)),
      routerConfig: router,
      builder: (context, child) {
        final bootstrap = ref.watch(appBootstrapStatusProvider);
        if (!_webStartupCompleted &&
            (bootstrap == AppBootstrapStatus.ready ||
                bootstrap == AppBootstrapStatus.unauthenticated ||
                bootstrap == AppBootstrapStatus.error)) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted || _webStartupCompleted) return;
            _webStartupCompleted = true;
            completeWebStartup();
          });
        }
        final effectiveChild = child == null
            ? null
            : MediaQuery(
                data: MediaQuery.of(
                  context,
                ).copyWith(alwaysUse24HourFormat: false),
                child: MobilePresentationTheme(child: child),
              );

        return UsageActivityBoundary(
          child: Stack(
            children: [
              FulltechGlobalBackground(
                role: role,
                enableBlurEffects:
                    widget.enableBackgroundStartup && _backgroundStartupStarted,
              ),
              if (effectiveChild != null)
                ActivationEntryPoint(
                  child: GlobalAiAssistantEntryPoint(child: effectiveChild),
                ),
              const AppLoadingOverlay(),
              const UpdateGuardOverlay(),
              // Keep recoverable error notices above the update guard.
              ListenableBuilder(
                listenable: router.routeInformationProvider,
                builder: (context, _) => AppErrorOverlay(
                  login:
                      router.routeInformationProvider.value.uri.path ==
                      Routes.login,
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// Fuerza el cursor de mano en los botones Material de toda la app.
///
/// En Windows algunos `FilledButton`/`TextButton`/`IconButton` construidos con
/// `styleFrom(...)` resolvían el cursor por defecto a la flecha. Se declara en
/// un único punto compartido y respetando los estados: los botones
/// deshabilitados conservan la flecha y los campos de texto mantienen el suyo.
ThemeData _withHandCursorOnButtons(ThemeData theme) {
  final cursor = WidgetStateProperty.resolveWith<MouseCursor>(
    (states) => states.contains(WidgetState.disabled)
        ? SystemMouseCursors.basic
        : SystemMouseCursors.click,
  );
  ButtonStyle merge(ButtonStyle? base) =>
      (base ?? const ButtonStyle()).copyWith(mouseCursor: cursor);

  return theme.copyWith(
    elevatedButtonTheme: ElevatedButtonThemeData(
      style: merge(theme.elevatedButtonTheme.style),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: merge(theme.filledButtonTheme.style),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: merge(theme.outlinedButtonTheme.style),
    ),
    textButtonTheme: TextButtonThemeData(
      style: merge(theme.textButtonTheme.style),
    ),
    iconButtonTheme: IconButtonThemeData(
      style: merge(theme.iconButtonTheme.style),
    ),
  );
}
