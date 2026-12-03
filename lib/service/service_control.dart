import 'package:flutter_foreground_task/flutter_foreground_task.dart';

import 'link_task.dart';

/// UI-side control of the background service.
class ServiceControl {
  static void init() {
    FlutterForegroundTask.init(
      androidNotificationOptions: AndroidNotificationOptions(
        channelId: 'link_service',
        channelName: 'Phone Link status',
        channelDescription: 'Shows whether your two phones are linked',
        channelImportance: NotificationChannelImportance.LOW,
        priority: NotificationPriority.LOW,
        onlyAlertOnce: true,
      ),
      iosNotificationOptions: const IOSNotificationOptions(
        showNotification: false,
        playSound: false,
      ),
      foregroundTaskOptions: ForegroundTaskOptions(
        // 1 s tick; the handler decides when to send heartbeats.
        eventAction: ForegroundTaskEventAction.repeat(1000),
        autoRunOnBoot: true,
        autoRunOnMyPackageReplaced: true,
        allowWakeLock: true,
        allowWifiLock: true,
        allowAutoRestart: true,
      ),
    );
  }

  static Future<bool> get isRunning => FlutterForegroundTask.isRunningService;

  /// Asks for notification permission and the battery exemption.
  static Future<void> ensurePermissions() async {
    final perm = await FlutterForegroundTask.checkNotificationPermission();
    if (perm != NotificationPermission.granted) {
      await FlutterForegroundTask.requestNotificationPermission();
    }
    if (!await FlutterForegroundTask.isIgnoringBatteryOptimizations) {
      await FlutterForegroundTask.requestIgnoreBatteryOptimization();
    }
  }

  static Future<String?> start() async {
    await ensurePermissions();
    if (await isRunning) return null;
    final result = await FlutterForegroundTask.startService(
      serviceId: 256,
      serviceTypes: const [ForegroundServiceTypes.connectedDevice],
      notificationTitle: 'Phone Link',
      notificationText: 'Starting...',
      notificationButtons: LinkTaskHandler.alarmButtons,
      notificationInitialRoute: '/',
      callback: startLinkCallback,
    );
    if (result is ServiceRequestFailure) return result.error.toString();
    return null;
  }

  static Future<void> stop() async {
    await FlutterForegroundTask.stopService();
  }

  static void send(Map<String, Object?> command) {
    FlutterForegroundTask.sendDataToTask(command);
  }
}
