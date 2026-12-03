import 'dart:typed_data';

import 'package:flutter_local_notifications/flutter_local_notifications.dart';

/// Alarm output, built on notifications instead of an audio player because
/// notifications work reliably from the background service isolate.
///
/// - Warning channel: vibration only (escalation step).
/// - Alarm channel: alarm audio stream (rings in silent mode), insistent
///   (sound loops until cancelled), full-screen intent (shows over the lock
///   screen).
///
/// Android fixes a channel's sound when the channel is first created. If you
/// change the sound, bump the channel id (link_alarm_v1 -> link_alarm_v2).
class AlarmNotifier {
  static const int warningId = 1001;
  static const int ringId = 1002;
  static const int callId = 1003;
  static const int missedId = 1004;
  static const int photosId = 1005;
  static const int shizukuId = 1006;

  static const int _flagInsistent = 4; // Notification.FLAG_INSISTENT

  final FlutterLocalNotificationsPlugin _plugin =
      FlutterLocalNotificationsPlugin();
  bool _ready = false;

  static final Int64List _pattern =
      Int64List.fromList(<int>[0, 700, 300, 700, 300, 700]);

  static final AndroidNotificationDetails _warning = AndroidNotificationDetails(
    'link_warning_v1',
    'Link warning (vibrate)',
    channelDescription: 'Vibrates first when the other phone goes out of reach',
    importance: Importance.high,
    priority: Priority.high,
    playSound: false,
    enableVibration: true,
    vibrationPattern: _pattern,
    category: AndroidNotificationCategory.alarm,
    visibility: NotificationVisibility.public,
    ongoing: true,
    autoCancel: false,
  );

  static final AndroidNotificationDetails _ring = AndroidNotificationDetails(
    'link_alarm_v1',
    'Phone left behind alarm',
    channelDescription: 'Loud alarm when the other phone is out of reach',
    importance: Importance.max,
    priority: Priority.max,
    playSound: true,
    sound: const RawResourceAndroidNotificationSound('alarm'),
    audioAttributesUsage: AudioAttributesUsage.alarm,
    enableVibration: true,
    vibrationPattern: _pattern,
    fullScreenIntent: true,
    category: AndroidNotificationCategory.alarm,
    visibility: NotificationVisibility.public,
    ongoing: true,
    autoCancel: false,
    ticker: 'Phone left behind',
    additionalFlags: Int32List.fromList(<int>[_flagInsistent]),
  );

  /// Incoming call relayed from the calling phone. Uses the phone's own
  /// ringtone on the ringtone stream, so it follows silent / vibrate mode
  /// (unlike the left-behind alarm). Insistent: loops until cancelled.
  static final AndroidNotificationDetails _call = AndroidNotificationDetails(
    'call_alert_v1',
    'Incoming call on the calling phone',
    channelDescription:
        'Rings when someone calls the calling phone while you carry this one',
    importance: Importance.max,
    priority: Priority.max,
    playSound: true,
    sound: const UriAndroidNotificationSound(
      'content://settings/system/ringtone',
    ),
    audioAttributesUsage: AudioAttributesUsage.notificationRingtone,
    enableVibration: true,
    vibrationPattern: Int64List.fromList(<int>[0, 1000, 1000, 1000, 1000]),
    fullScreenIntent: true,
    category: AndroidNotificationCategory.call,
    visibility: NotificationVisibility.public,
    ongoing: true,
    autoCancel: false,
    onlyAlertOnce: true,
    ticker: 'Incoming call',
    additionalFlags: Int32List.fromList(<int>[_flagInsistent]),
  );

  static const AndroidNotificationDetails _missed = AndroidNotificationDetails(
    'call_missed_v1',
    'Missed calls on the calling phone',
    channelDescription: 'Calls to the calling phone that nobody answered',
    importance: Importance.high,
    priority: Priority.high,
    category: AndroidNotificationCategory.missedCall,
    visibility: NotificationVisibility.public,
    autoCancel: true,
  );

  /// Calling phone: photos arrived from the photo phone. Silent.
  static const AndroidNotificationDetails _photos = AndroidNotificationDetails(
    'photos_in_v1',
    'Photos from the photo phone',
    channelDescription: 'New camera photos copied over the hotspot',
    importance: Importance.low,
    priority: Priority.low,
    playSound: false,
    enableVibration: false,
    onlyAlertOnce: true,
    autoCancel: true,
  );

  /// Photo phone: Shizuku stopped on the calling phone.
  static const AndroidNotificationDetails _shizuku = AndroidNotificationDetails(
    'shizuku_remote_v1',
    'Shizuku stopped on the calling phone',
    channelDescription:
        'Network switching from this phone stops working until Shizuku runs again',
    importance: Importance.high,
    priority: Priority.high,
    category: AndroidNotificationCategory.error,
    onlyAlertOnce: true,
    autoCancel: true,
  );

  Future<void> init() async {
    if (_ready) return;
    try {
      await _plugin.initialize(
        const InitializationSettings(
          android: AndroidInitializationSettings('@mipmap/ic_launcher'),
        ),
      );
      _ready = true;
    } catch (_) {
      _ready = false;
    }
  }

  Future<void> showWarning(String title, String body) async {
    await init();
    await _plugin.show(
      warningId,
      title,
      body,
      NotificationDetails(android: _warning),
    );
  }

  Future<void> showRing(String title, String body) async {
    await init();
    await _plugin.show(
      ringId,
      title,
      body,
      NotificationDetails(android: _ring),
    );
  }

  Future<void> cancelWarning() async {
    await init();
    await _plugin.cancel(warningId);
  }

  Future<void> cancelRing() async {
    await init();
    await _plugin.cancel(ringId);
  }

  Future<void> showCall(String title, String body) async {
    await init();
    await _plugin.show(callId, title, body, NotificationDetails(android: _call));
  }

  Future<void> cancelCall() async {
    await init();
    await _plugin.cancel(callId);
  }

  Future<void> showMissed(String title, String body) async {
    await init();
    await _plugin.show(
      missedId,
      title,
      body,
      const NotificationDetails(android: _missed),
    );
  }

  Future<void> showPhotos(String title, String body) async {
    await init();
    await _plugin.show(
      photosId,
      title,
      body,
      const NotificationDetails(android: _photos),
    );
  }

  Future<void> showShizukuDown(String title, String body) async {
    await init();
    await _plugin.show(
      shizukuId,
      title,
      body,
      const NotificationDetails(android: _shizuku),
    );
  }

  Future<void> cancelShizukuDown() async {
    await init();
    await _plugin.cancel(shizukuId);
  }

  /// Left-behind alarm only. Call notifications have their own lifecycle.
  Future<void> cancelAll() async {
    await cancelWarning();
    await cancelRing();
  }
}
