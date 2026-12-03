import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../core/config.dart';
import '../service/service_control.dart';
import '../service/storage.dart';

/// Shared UI state: the current config, saved to disk on every change.
class AppState {
  static final ValueNotifier<AppConfig> config =
      ValueNotifier<AppConfig>(AppConfig.initial());

  static Future<void> load() async {
    config.value = await ConfigStore.load();
  }

  static Future<void> save(AppConfig c) async {
    await ConfigStore.save(c);
    config.value = c;
    if (await ServiceControl.isRunning) {
      ServiceControl.send(<String, Object?>{'cmd': 'reload'});
    }
  }

  static Future<void> toggleSetupItem(String key, bool done) async {
    final c = config.value;
    final items = c.setupDone.toSet();
    if (done) {
      items.add(key);
    } else {
      items.remove(key);
    }
    await save(c.copyWith(setupDone: items.toList()));
  }
}

/// Small Kotlin bridge (see MainActivity.kt) for things no plugin covers:
/// Xiaomi settings screens and the alarm volume.
class NativeBridge {
  static const MethodChannel _channel = MethodChannel('phone_link/native');

  static Future<bool> openSetting(String key) async {
    try {
      return await _channel.invokeMethod<bool>(
            'openSetting',
            <String, Object?>{'key': key},
          ) ??
          false;
    } catch (_) {
      return false;
    }
  }

  /// Returns (current, max) alarm volume, or null if unavailable.
  static Future<(int, int)?> alarmVolume() async {
    try {
      final m = await _channel.invokeMapMethod<String, Object?>('alarmVolume');
      if (m == null) return null;
      final cur = (m['current'] as num?)?.toInt();
      final max = (m['max'] as num?)?.toInt();
      if (cur == null || max == null) return null;
      return (cur, max);
    } catch (_) {
      return null;
    }
  }

  /// Asks for phone, call log, contacts and answer-calls permissions.
  static Future<bool> requestCallPermissions() async {
    try {
      return await _channel.invokeMethod<bool>('requestCallPermissions') ??
          false;
    } catch (_) {
      return false;
    }
  }

  /// Asks for the photos + videos permission (photo phone, photo sync).
  static Future<bool> requestMediaPermissions() async {
    try {
      return await _channel.invokeMethod<bool>('requestMediaPermissions') ??
          false;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> setAlarmVolumeMax() async {
    try {
      return await _channel.invokeMethod<bool>('setAlarmVolumeMax') ?? false;
    } catch (_) {
      return false;
    }
  }
}
