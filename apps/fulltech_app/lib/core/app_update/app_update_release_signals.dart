import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../realtime/operations_realtime_service.dart';
import 'app_update_controller.dart';

final appUpdateReleaseSignalsProvider = Provider<void>((ref) {
  if (kIsWeb || defaultTargetPlatform != TargetPlatform.windows) return;
  final controller = ref.read(appUpdateProvider.notifier);
  final subscription = ref.read(operationsRealtimeServiceProvider)
      .appReleaseStream.listen((signal) {
    final build = signal.buildNumber;
    unawaited(build == null ? controller.checkAfterReconnect()
        : controller.onReleasePublished(build));
  });
  ref.onDispose(() => unawaited(subscription.cancel()));
});
