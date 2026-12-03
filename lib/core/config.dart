import 'dart:math';

import 'link_monitor.dart';
import 'protocol.dart';

const String kDefaultBusyMessage =
    "I am busy right now. If it's important, call me on WhatsApp.";

/// All user settings. Stored as JSON by `ConfigStore` and read by both the
/// UI and the background service.
class AppConfig {
  const AppConfig({
    this.role = '',
    this.pairingCode = '',
    required this.deviceId,
    this.port = kDefaultPort,
    this.intervalSec = 3,
    this.missLimit = 5,
    this.escalateSec = 10,
    this.ringSec = 120,
    this.retryMin = 5,
    this.quietEnabled = false,
    this.quietStartMin = 23 * 60,
    this.quietEndMin = 7 * 60,
    this.setupDone = const <String>[],
    this.callAlerts = true,
    this.photoSync = true,
    this.netControl = true,
    this.busyMessage = kDefaultBusyMessage,
  });

  /// 'host' (calling phone with hotspot), 'client' (photo phone) or '' (unset).
  final String role;
  final String pairingCode;
  final String deviceId;
  final int port;
  final int intervalSec;
  final int missLimit;
  final int escalateSec;
  final int ringSec;
  final int retryMin;
  final bool quietEnabled;
  final int quietStartMin;
  final int quietEndMin;
  final List<String> setupDone;

  /// Calling phone: share incoming calls. Photo phone: ring for them.
  final bool callAlerts;

  /// Photo phone: send new camera photos. Calling phone: accept them.
  final bool photoSync;

  /// Photo phone: buttons to switch the calling phone between 5G only,
  /// 5G + 4G and 4G only. Calling phone: accept them (needs Shizuku).
  final bool netControl;

  /// Text sent to the caller by the "Busy" button (photo phone).
  final String busyMessage;

  factory AppConfig.initial() => AppConfig(deviceId: newDeviceId());

  static String newDeviceId() {
    final r = Random.secure();
    return List<String>.generate(8, (_) => r.nextInt(16).toRadixString(16))
        .join();
  }

  static bool validPairingCode(String c) =>
      RegExp(r'^[A-Za-z0-9]{4,16}$').hasMatch(c);

  bool get isHost => role == 'host';
  bool get isClient => role == 'client';
  bool get isConfigured =>
      (isHost || isClient) && validPairingCode(pairingCode);

  int get alarmAfterSec => intervalSec * missLimit;

  MonitorSettings get monitorSettings => MonitorSettings(
        interval: Duration(seconds: intervalSec),
        missLimit: missLimit,
        escalate: Duration(seconds: escalateSec),
        ring: Duration(seconds: ringSec),
        retry: Duration(minutes: retryMin),
      );

  bool inQuietHours(DateTime t) {
    if (!quietEnabled || quietStartMin == quietEndMin) return false;
    final m = t.hour * 60 + t.minute;
    if (quietStartMin < quietEndMin) {
      return m >= quietStartMin && m < quietEndMin;
    }
    return m >= quietStartMin || m < quietEndMin; // spans midnight
  }

  AppConfig copyWith({
    String? role,
    String? pairingCode,
    String? deviceId,
    int? port,
    int? intervalSec,
    int? missLimit,
    int? escalateSec,
    int? ringSec,
    int? retryMin,
    bool? quietEnabled,
    int? quietStartMin,
    int? quietEndMin,
    List<String>? setupDone,
    bool? callAlerts,
    bool? photoSync,
    bool? netControl,
    String? busyMessage,
  }) {
    return AppConfig(
      role: role ?? this.role,
      pairingCode: pairingCode ?? this.pairingCode,
      deviceId: deviceId ?? this.deviceId,
      port: port ?? this.port,
      intervalSec: intervalSec ?? this.intervalSec,
      missLimit: missLimit ?? this.missLimit,
      escalateSec: escalateSec ?? this.escalateSec,
      ringSec: ringSec ?? this.ringSec,
      retryMin: retryMin ?? this.retryMin,
      quietEnabled: quietEnabled ?? this.quietEnabled,
      quietStartMin: quietStartMin ?? this.quietStartMin,
      quietEndMin: quietEndMin ?? this.quietEndMin,
      setupDone: setupDone ?? this.setupDone,
      callAlerts: callAlerts ?? this.callAlerts,
      photoSync: photoSync ?? this.photoSync,
      netControl: netControl ?? this.netControl,
      busyMessage: busyMessage ?? this.busyMessage,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
        'role': role,
        'pairingCode': pairingCode,
        'deviceId': deviceId,
        'port': port,
        'intervalSec': intervalSec,
        'missLimit': missLimit,
        'escalateSec': escalateSec,
        'ringSec': ringSec,
        'retryMin': retryMin,
        'quietEnabled': quietEnabled,
        'quietStartMin': quietStartMin,
        'quietEndMin': quietEndMin,
        'setupDone': setupDone,
        'callAlerts': callAlerts,
        'photoSync': photoSync,
        'netControl': netControl,
        'busyMessage': busyMessage,
      };

  factory AppConfig.fromJson(Map<String, dynamic> j) {
    int i(String k, int d) => (j[k] as num?)?.toInt() ?? d;
    final id = j['deviceId'];
    return AppConfig(
      role: (j['role'] as String?) ?? '',
      pairingCode: (j['pairingCode'] as String?) ?? '',
      deviceId: id is String && id.isNotEmpty ? id : newDeviceId(),
      port: i('port', kDefaultPort),
      intervalSec: i('intervalSec', 3).clamp(1, 30),
      missLimit: i('missLimit', 5).clamp(2, 20),
      escalateSec: i('escalateSec', 10).clamp(0, 60),
      ringSec: i('ringSec', 120).clamp(0, 600),
      retryMin: i('retryMin', 5).clamp(1, 60),
      quietEnabled: (j['quietEnabled'] as bool?) ?? false,
      quietStartMin: i('quietStartMin', 23 * 60).clamp(0, 1439),
      quietEndMin: i('quietEndMin', 7 * 60).clamp(0, 1439),
      setupDone: ((j['setupDone'] as List?) ?? const <Object?>[])
          .whereType<String>()
          .toList(),
      callAlerts: (j['callAlerts'] as bool?) ?? true,
      photoSync: (j['photoSync'] as bool?) ?? true,
      netControl: (j['netControl'] as bool?) ?? true,
      busyMessage: _busy(j['busyMessage']),
    );
  }

  static String _busy(Object? v) {
    if (v is! String || v.trim().isEmpty) return kDefaultBusyMessage;
    final t = v.trim();
    return t.length > 300 ? t.substring(0, 300) : t;
  }
}
