import 'dart:async';

import 'package:flutter/material.dart';
import 'package:video_player/video_player.dart';

import '../../../core/theme/app_colors.dart';

/// Reproduce el tutorial dentro de la bienvenida, sin abrir otras ventanas.
class EcfInlineTutorialVideo extends StatefulWidget {
  const EcfInlineTutorialVideo({super.key, required this.url});

  final String url;

  @override
  State<EcfInlineTutorialVideo> createState() => _EcfInlineTutorialVideoState();
}

class _EcfInlineTutorialVideoState extends State<EcfInlineTutorialVideo> {
  VideoPlayerController? _controller;
  VoidCallback? _cancelLoad;
  bool _loading = false;
  bool _failed = false;

  @override
  void didUpdateWidget(EcfInlineTutorialVideo oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.url != widget.url) {
      _releaseCurrent();
      _loading = false;
      _failed = false;
    }
  }

  void _report(StackTrace stack) {
    // No exponer la URL temporal ni los detalles del error del reproductor.
    FlutterError.reportError(
      FlutterErrorDetails(
        exception: StateError(
          'No se pudo reproducir el tutorial de bienvenida.',
        ),
        stack: stack,
        library: 'FullPOS tutorial',
      ),
    );
  }

  Future<void> _disposeController(VideoPlayerController controller) async {
    try {
      await controller.dispose();
    } catch (_, stack) {
      _report(stack);
    }
  }

  void _releaseCurrent() {
    _cancelLoad?.call();
    _cancelLoad = null;
    final controller = _controller;
    _controller = null;
    if (controller != null) unawaited(_disposeController(controller));
  }

  Future<void> _start() async {
    if (_loading) return;
    _releaseCurrent();
    final uri = Uri.tryParse(widget.url);
    if (uri == null ||
        !uri.hasAuthority ||
        !const ['https', 'http'].contains(uri.scheme)) {
      setState(() => _failed = true);
      return;
    }
    final controller = VideoPlayerController.networkUrl(uri);
    setState(() {
      _controller = controller;
      _loading = true;
      _failed = false;
    });
    final deadline = Completer<void>();
    final timer = Timer(const Duration(seconds: 30), () {
      if (!deadline.isCompleted) {
        deadline.completeError(TimeoutException('Video load timed out'));
      }
    });
    _cancelLoad = () {
      timer.cancel();
      if (!deadline.isCompleted) deadline.complete();
    };
    try {
      await Future.any([controller.initialize(), deadline.future]);
      if (!mounted || _controller != controller) return;
      setState(() => _loading = false);
      // Algunos navegadores exigen otro gesto después de cargar el archivo.
      // Si bloquean el inicio, los controles siguen disponibles aquí mismo.
      try {
        await controller.play();
      } catch (_, stack) {
        _report(stack);
        await controller.pause();
      }
    } catch (_, stack) {
      if (!mounted || _controller != controller) return;
      _report(stack);
      _releaseCurrent();
      setState(() {
        _loading = false;
        _failed = true;
      });
    } finally {
      timer.cancel();
      if (_controller == controller) _cancelLoad = null;
    }
  }

  Future<void> _control(Future<void> Function() action) async {
    try {
      await action();
    } catch (_, stack) {
      if (!mounted) return;
      _report(stack);
      setState(() => _failed = true);
    }
  }

  @override
  void dispose() {
    _releaseCurrent();
    super.dispose();
  }

  String _time(Duration value) =>
      '${value.inMinutes}:${(value.inSeconds % 60).toString().padLeft(2, '0')}';

  Widget _message({required bool failed}) => Center(
    child: TextButton.icon(
      onPressed: _start,
      style: TextButton.styleFrom(foregroundColor: Colors.white),
      icon: Icon(failed ? Icons.refresh : Icons.play_circle_fill, size: 36),
      label: Text(
        failed
            ? 'No se pudo cargar el video. Reintentar'
            : 'Ver el vídeo de preparación',
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final controller = _controller;
    return ColoredBox(
      color: AppColors.textPrimary,
      child: _failed
          ? _message(failed: true)
          : _loading
          ? const Center(child: CircularProgressIndicator(color: Colors.white))
          : controller == null
          ? _message(failed: false)
          : ValueListenableBuilder<VideoPlayerValue>(
              valueListenable: controller,
              builder: (context, value, _) {
                if (value.hasError) return _message(failed: true);
                return Stack(
                  children: [
                    Center(
                      child: AspectRatio(
                        aspectRatio: value.aspectRatio,
                        child: VideoPlayer(controller),
                      ),
                    ),
                    if (value.isBuffering)
                      const Center(
                        child: CircularProgressIndicator(color: Colors.white),
                      ),
                    Positioned(
                      bottom: 0,
                      left: 0,
                      right: 0,
                      child: ColoredBox(
                        color: Colors.black87,
                        child: Row(
                          children: [
                            IconButton(
                              tooltip: value.isPlaying
                                  ? 'Pausar video'
                                  : 'Reproducir video',
                              color: Colors.white,
                              onPressed: () => _control(
                                value.isPlaying
                                    ? controller.pause
                                    : controller.play,
                              ),
                              icon: Icon(
                                value.isPlaying
                                    ? Icons.pause
                                    : Icons.play_arrow,
                              ),
                            ),
                            Expanded(
                              child: VideoProgressIndicator(
                                controller,
                                allowScrubbing: true,
                                padding: const EdgeInsets.symmetric(
                                  vertical: 20,
                                ),
                                colors: const VideoProgressColors(
                                  playedColor: AppColors.primary,
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Text(
                              '${_time(value.position)} / ${_time(value.duration)}',
                              style: Theme.of(context).textTheme.labelSmall
                                  ?.copyWith(color: Colors.white),
                            ),
                            IconButton(
                              tooltip: value.volume == 0
                                  ? 'Activar sonido'
                                  : 'Silenciar video',
                              color: Colors.white,
                              onPressed: () => _control(
                                () => controller.setVolume(
                                  value.volume == 0 ? 1 : 0,
                                ),
                              ),
                              icon: Icon(
                                value.volume == 0
                                    ? Icons.volume_off
                                    : Icons.volume_up,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                );
              },
            ),
    );
  }
}
