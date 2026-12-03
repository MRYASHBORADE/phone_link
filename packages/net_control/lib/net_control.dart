import 'package:flutter/services.dart';

/// What the calling phone's radio is doing, read through the plugin.
class RadioStatus {
  const RadioStatus({
    required this.shizuku,
    this.mode,
    this.voice,
    this.data,
    this.rat,
    this.error,
  });

  /// ok | noperm | off | missing | old | unknown
  final String shizuku;

  /// nr | nrlte | lte | other, or null when it couldn't be read.
  final String? mode;

  /// Registered for calls / for data. Null without READ_PHONE_STATE.
  final bool? voice;
  final bool? data;

  /// "5G SA", "5G NSA", "4G", "3G", "2G", "voice only", "none", "other".
  final String? rat;
  final String? error;

  bool get shizukuOk => shizuku == 'ok';

  /// Any service at all (calls or data). Null when unknown.
  bool? get inService =>
      voice == null && data == null ? null : (voice == true || data == true);
}

class NetControl {
  static const MethodChannel _ch = MethodChannel('phone_link/net');

  static Future<RadioStatus> status() async {
    try {
      final m = await _ch.invokeMapMethod<String, Object?>('status');
      return RadioStatus(
        shizuku: (m?['shizuku'] as String?) ?? 'unknown',
        mode: m?['mode'] as String?,
        voice: m?['voice'] as bool?,
        data: m?['data'] as bool?,
        rat: m?['rat'] as String?,
        error: m?['error'] as String?,
      );
    } catch (e) {
      return RadioStatus(shizuku: 'unknown', error: '$e');
    }
  }

  /// This phone's battery: {pct, mv, ma, charging, plug, full, temp10}.
  /// ma is positive while charging. Missing keys = not reported.
  static Future<Map<String, Object?>> battery() async {
    try {
      return await _ch.invokeMapMethod<String, Object?>('battery') ??
          const <String, Object?>{};
    } catch (_) {
      return const <String, Object?>{};
    }
  }

  /// mode: nr | nrlte | lte. Returns null on success, else the error.
  static Future<String?> setMode(String mode) async {
    try {
      final m = await _ch.invokeMapMethod<String, Object?>(
          'setMode', <String, Object?>{'mode': mode});
      if (m?['ok'] == true) return null;
      return (m?['error'] as String?) ?? 'failed';
    } catch (e) {
      return '$e';
    }
  }

  /// Shows Shizuku's "allow Phone Link" dialog. False if Shizuku isn't running.
  static Future<bool> requestPermission() async {
    try {
      return await _ch.invokeMethod<bool>('requestPermission') ?? false;
    } catch (_) {
      return false;
    }
  }

  /// Opens the Shizuku app, or its Play Store page if not installed.
  static Future<bool> openShizuku() async {
    try {
      return await _ch.invokeMethod<bool>('openShizuku') ?? false;
    } catch (_) {
      return false;
    }
  }

  /// Screen off + lock, like the power button. Returns null on success, else
  /// noaccess (lock service off in Accessibility) | old (Android < 9) | fail.
  static Future<String?> lockScreen() async {
    try {
      final m = await _ch.invokeMapMethod<String, Object?>('lockScreen');
      if (m?['ok'] == true) return null;
      return (m?['error'] as String?) ?? 'fail';
    } catch (_) {
      return 'fail';
    }
  }

  /// Starts Shizuku through this phone's own adbd (adb over TCP, port 5555).
  /// Takes up to ~30 s (it may wait for the "Allow USB debugging?" tap).
  /// Returns null on success, else noport | noauth | missing | busy | fail.
  static Future<String?> startShizuku() async {
    try {
      final m = await _ch.invokeMapMethod<String, Object?>('startShizuku');
      if (m?['ok'] == true) return null;
      final e = (m?['error'] as String?) ?? 'fail';
      return e.startsWith('fail') ? 'fail' : e;
    } catch (_) {
      return 'fail';
    }
  }

  /// Whether this phone's lock service is on in Settings > Accessibility.
  static Future<bool> lockReady() async {
    try {
      return await _ch.invokeMethod<bool>('lockReady') ?? false;
    } catch (_) {
      return false;
    }
  }

  /// Opens Settings > Accessibility to turn the lock service on.
  static Future<bool> openLockSettings() async {
    try {
      return await _ch.invokeMethod<bool>('openLockSettings') ?? false;
    } catch (_) {
      return false;
    }
  }

  /// While on, a notification appears the moment Shizuku stops (or loses
  /// its permission) and clears once it is back.
  static Future<void> watchShizuku(bool on) async {
    try {
      await _ch.invokeMethod<void>('watchShizuku', <String, Object?>{'on': on});
    } catch (_) {}
  }

  /// While on, the phone switches back to 5G + 4G as it shuts down.
  static Future<void> setShutdownRevert(bool on) async {
    try {
      await _ch.invokeMethod<void>(
          'setShutdownRevert', <String, Object?>{'on': on});
    } catch (_) {}
  }
}
