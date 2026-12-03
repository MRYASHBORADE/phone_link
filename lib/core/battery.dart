/// Battery of each phone, shared over the link. Pure Dart, unit tested.
///
/// Wire format (UDP, same pairing code rules as the heartbeat):
///   PL1|BAT|<code>|<deviceId>|<readAtMs>|v1|<base64url JSON>
///
/// Both phones send their own battery every few seconds.
library;

import 'dart:convert';

import 'protocol.dart';

class BatteryInfo {
  const BatteryInfo({
    this.pct,
    this.mv,
    this.ma,
    this.charging = false,
    this.full = false,
    this.plug,
    this.temp10,
    this.estimated = false,
  });

  /// Percentage 0-100.
  final int? pct;

  /// Millivolts.
  final int? mv;

  /// Milliamps. Positive = charging, negative = draining.
  final int? ma;
  final bool charging;
  final bool full;

  /// AC | USB | wireless | null (not plugged in).
  final String? plug;

  /// Tenths of a degree Celsius.
  final int? temp10;

  /// Current worked out from the charge counter (phone has no current
  /// reading): an average over the last ~20 s or more.
  final bool estimated;

  bool get isEmpty => pct == null && mv == null && ma == null;

  /// Watts, positive while charging.
  double? get watts => mv == null || ma == null ? null : mv! * ma! / 1000000.0;

  Map<String, Object?> toJson() => <String, Object?>{
        if (pct != null) 'pct': pct,
        if (mv != null) 'mv': mv,
        if (ma != null) 'ma': ma,
        if (charging) 'charging': true,
        if (full) 'full': true,
        if (plug != null) 'plug': plug,
        if (temp10 != null) 'temp10': temp10,
        if (estimated) 'est': true,
      };

  static BatteryInfo fromJson(Object? j) {
    if (j is! Map) return const BatteryInfo();
    int? i(String k, int min, int max) {
      final v = j[k];
      if (v is! num) return null;
      final n = v.toInt();
      return n < min || n > max ? null : n;
    }

    final plug = j['plug'];
    return BatteryInfo(
      pct: i('pct', 0, 100),
      mv: i('mv', 1000, 10000),
      ma: i('ma', -20000, 20000),
      charging: j['charging'] == true,
      full: j['full'] == true,
      plug: plug is String && plug.length <= 16 ? plug : null,
      temp10: i('temp10', -400, 1000),
      estimated: j['est'] == true,
    );
  }

  /// "87%"
  String get percentText => pct == null ? '?%' : '$pct%';

  /// "4.21 V · -412 mA · 1.73 W · 31.5 °C"
  String get detailText {
    final parts = <String>[
      if (mv != null) '${(mv! / 1000).toStringAsFixed(2)} V',
      if (ma != null) '$_approx${ma! > 0 ? '+' : ''}$ma mA',
      if (watts != null) '$_approx${watts!.abs().toStringAsFixed(2)} W',
      if (temp10 != null) '${(temp10! / 10).toStringAsFixed(1)} °C',
    ];
    return parts.isEmpty ? 'No details' : parts.join(' · ');
  }

  String get _approx => estimated ? '≈' : '';

  /// "Charging (AC)", "Full", "On battery"
  String get stateText {
    if (full) return plug != null ? 'Full ($plug)' : 'Full';
    if (charging) return plug != null ? 'Charging ($plug)' : 'Charging';
    if (plug != null) return 'Plugged in ($plug), not charging';
    return 'On battery';
  }
}

class BatteryPacket {
  const BatteryPacket({
    required this.deviceId,
    required this.readAtMs,
    required this.info,
  });

  final String deviceId;
  final int readAtMs;
  final BatteryInfo info;

  String encode(String code) {
    final body = base64Url.encode(utf8.encode(jsonEncode(info.toJson())));
    return '$kProtocolVersion|BAT|$code|$deviceId|$readAtMs|v1|$body';
  }

  /// Returns null for anything malformed or carrying the wrong code.
  static BatteryPacket? decode(String raw, String code) {
    final parts = raw.trim().split('|');
    if (parts.length != 7) return null;
    if (parts[0] != kProtocolVersion || parts[1] != 'BAT') return null;
    if (parts[2] != code || code.isEmpty) return null;
    final id = parts[3];
    if (id.isEmpty || id.length > 32) return null;
    final at = int.tryParse(parts[4]);
    if (at == null || parts[5] != 'v1') return null;
    try {
      final info = BatteryInfo.fromJson(
          jsonDecode(utf8.decode(base64Url.decode(parts[6]))));
      return BatteryPacket(deviceId: id, readAtMs: at, info: info);
    } catch (_) {
      return null;
    }
  }
}
