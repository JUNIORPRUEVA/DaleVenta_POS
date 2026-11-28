import 'dart:async';

import 'package:daleventa_pos/features/ecf/ui/ecf_habilitacion_video_card.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_player/video_player.dart';
// ignore: depend_on_referenced_packages
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

class _VideoPlatform extends VideoPlayerPlatform {
  final events = <int, StreamController<VideoEvent>>{};
  final sources = <String?>[];
  final disposed = <int>[];
  final firstDisposed = Completer<void>();
  final seeks = <Duration>[];
  int plays = 0;
  int pauses = 0;
  double volume = 1;
  bool fail = false;
  bool delay = false;

  @override
  Future<void> init() async {}
  @override
  Future<int> createWithOptions(VideoCreationOptions options) async {
    sources.add(options.dataSource.uri);
    final id = sources.length;
    events[id] = StreamController<VideoEvent>.broadcast();
    return id;
  }

  @override
  Stream<VideoEvent> videoEventsFor(int playerId) {
    if (!delay) {
      scheduleMicrotask(() {
        if (fail) {
          events[playerId]!.addError(
            PlatformException(code: 'VideoError', message: 'Test load failure'),
          );
        } else {
          events[playerId]!.add(
            VideoEvent(
              eventType: VideoEventType.initialized,
              duration: const Duration(minutes: 4),
              size: const Size(1920, 1080),
            ),
          );
        }
      });
    }
    return events[playerId]!.stream;
  }

  @override
  Future<void> dispose(int playerId) async {
    disposed.add(playerId);
    if (!firstDisposed.isCompleted) firstDisposed.complete();
    await events[playerId]!.close();
  }

  @override
  Future<void> play(int playerId) async {
    plays++;
  }

  @override
  Future<void> pause(int playerId) async {
    pauses++;
  }

  @override
  Future<void> setLooping(int playerId, bool looping) async {}
  @override
  Future<void> seekTo(int playerId, Duration position) async {
    seeks.add(position);
  }

  @override
  Future<void> setVolume(int playerId, double volume) async {
    this.volume = volume;
  }

  @override
  Future<void> setPlaybackSpeed(int playerId, double speed) async {}
  @override
  Future<Duration> getPosition(int playerId) async => Duration.zero;
  @override
  Widget buildViewWithOptions(VideoViewOptions options) => const ColoredBox(
    key: ValueKey('test_video_texture'),
    color: Colors.black,
  );
}

Widget _page([String url = 'https://example.test/tutorial.mp4']) => MaterialApp(
  home: Scaffold(
    body: SingleChildScrollView(child: EcfHabilitacionVideoCard(videoUrl: url)),
  ),
);

void main() {
  late _VideoPlatform platform;
  setUp(() {
    final previous = VideoPlayerPlatform.instance;
    platform = _VideoPlatform();
    VideoPlayerPlatform.instance = platform;
    addTearDown(() => VideoPlayerPlatform.instance = previous);
  });

  testWidgets('loads only on request and plays inside the existing card', (
    tester,
  ) async {
    await tester.pumpWidget(_page());
    expect(platform.sources, isEmpty);
    await tester.tap(find.text('Ver el vídeo de preparación'));
    await tester.pumpAndSettle();
    expect(find.byType(VideoPlayer), findsOneWidget);
    expect(find.byKey(const ValueKey('test_video_texture')), findsOneWidget);
    expect(find.byType(Dialog), findsNothing);
    expect(platform.sources, ['https://example.test/tutorial.mp4']);
    expect(find.byTooltip('Pausar video'), findsOneWidget);
    await tester.tap(find.byTooltip('Pausar video'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Reproducir video'), findsOneWidget);
    await tester.tap(find.byTooltip('Silenciar video'));
    await tester.pumpAndSettle();
    expect(platform.volume, 0);
    await tester.tap(find.byType(VideoProgressIndicator));
    await tester.pumpAndSettle();
    expect(platform.seeks, isNotEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    await tester.runAsync(
      () => platform.firstDisposed.future.timeout(const Duration(seconds: 2)),
    );
    expect(platform.disposed, [1]);
  });

  testWidgets('load failure stays inline and retry creates a new player', (
    tester,
  ) async {
    final errors = <FlutterErrorDetails>[];
    final previous = FlutterError.onError;
    FlutterError.onError = errors.add;
    addTearDown(() => FlutterError.onError = previous);
    platform.fail = true;
    await tester.pumpWidget(_page());
    await tester.tap(find.text('Ver el vídeo de preparación'));
    await tester.pumpAndSettle();
    FlutterError.onError = previous;
    expect(find.text('No se pudo cargar el video. Reintentar'), findsOneWidget);
    expect(errors, hasLength(1));
    expect(errors.single.exception.toString(), isNot(contains('https://')));
    platform.fail = false;
    await tester.tap(find.text('No se pudo cargar el video. Reintentar'));
    await tester.pumpAndSettle();
    expect(find.byType(VideoPlayer), findsOneWidget);
    await tester.runAsync(
      () => platform.firstDisposed.future.timeout(const Duration(seconds: 2)),
    );
    expect(platform.disposed, [1]);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets(
    'a refreshed URL releases the old player and returning loads the new URL',
    (tester) async {
      await tester.pumpWidget(_page());
      await tester.tap(find.text('Ver el vídeo de preparación'));
      await tester.pumpAndSettle();
      await tester.pumpWidget(_page('https://example.test/refreshed.mp4'));
      await tester.pumpAndSettle();
      await tester.runAsync(
        () => platform.firstDisposed.future.timeout(const Duration(seconds: 2)),
      );
      expect(platform.disposed, [1]);
      expect(find.text('Ver el vídeo de preparación'), findsOneWidget);
      await tester.tap(find.text('Ver el vídeo de preparación'));
      await tester.pumpAndSettle();
      expect(platform.sources.last, 'https://example.test/refreshed.mp4');
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    },
  );

  testWidgets(
    'leaving during loading releases the player without late UI updates',
    (tester) async {
      platform.delay = true;
      await tester.pumpWidget(_page());
      await tester.tap(find.text('Ver el vídeo de preparación'));
      await tester.pump();
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      await tester.runAsync(
        () => platform.firstDisposed.future.timeout(const Duration(seconds: 2)),
      );
      expect(platform.disposed, [1]);
      expect(tester.takeException(), isNull);
    },
  );

  for (final width in [320.0, 390.0, 1280.0]) {
    testWidgets('inline controls fit at $width px', (tester) async {
      tester.view.physicalSize = Size(width, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(_page());
      await tester.tap(find.text('Ver el vídeo de preparación'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.byType(VideoProgressIndicator), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    });
  }

  testWidgets('a stalled load times out inline and releases its player', (
    tester,
  ) async {
    final errors = <FlutterErrorDetails>[];
    final previous = FlutterError.onError;
    FlutterError.onError = errors.add;
    addTearDown(() => FlutterError.onError = previous);
    platform.delay = true;
    await tester.pumpWidget(_page());
    await tester.tap(find.text('Ver el vídeo de preparación'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 31));
    FlutterError.onError = previous;
    expect(find.text('No se pudo cargar el video. Reintentar'), findsOneWidget);
    expect(errors, hasLength(1));
    await tester.runAsync(
      () => platform.firstDisposed.future.timeout(const Duration(seconds: 2)),
    );
    expect(platform.disposed, [1]);
  });

  testWidgets(
    'an invalid video URL cannot open another page or create a player',
    (tester) async {
      await tester.pumpWidget(_page('javascript:invalid'));
      await tester.tap(find.text('Ver el vídeo de preparación'));
      await tester.pumpAndSettle();
      expect(platform.sources, isEmpty);
      expect(
        find.text('No se pudo cargar el video. Reintentar'),
        findsOneWidget,
      );
    },
  );
}
