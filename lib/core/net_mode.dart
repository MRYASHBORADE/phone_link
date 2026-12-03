/// Network mode control. Pure Dart, unit tested.
///
/// The photo phone asks the calling phone to switch between 5G only,
/// 5G + 4G and 4G only (what *#*#4636#*#* changes). The calling phone does
/// it through Shizuku and reports back.
///
/// Wire format (UDP, same pairing code rules as the heartbeat):
///   PL1|NET|<code>|<deviceId>|<reqId>|<mode>|<minutes>      client -> host
///   PL1|NETST|<code>|<deviceId>|<lastReqId>|v1|<status>     host -> client
///
/// The client repeats NET until a NETST echoes its reqId. The host applies a
/// reqId only once, and repeats NETST with every heartbeat reply.
/// <status> is base64url JSON (see [NetStatus]).
///
/// 5G only can leave the calling phone with no signal (no calls), so
/// [NrOnlyGuard] switches it back to 5G + 4G when time is up, when there is
/// no signal, or when the photo phone is out of reach.
library;

import 'dart:convert';

import 'protocol.dart';

enum NetMode {
  nr('nr', '5G only', 'NR only'),
  nrLte('nrlte', '5G + 4G', 'NR/LTE'),
  lte('lte', '4G only', 'LTE only');

  const NetMode(this.wire, this.label, this.tech);

  final String wire;
  final String label;

  /// Name as in the *#*#4636#*#* menu.
  final String tech;

  static NetMode? parse(Object? s) {
    for (final m in values) {
      if (m.wire == s) return m;
    }
    return null;
  }
}

/// What 5G only falls back to.
const NetMode kFallbackMode = NetMode.nrLte;

/// How long 5G only may stay on (minutes).
const List<int> kNrOnlyMinuteChoices = <int>[10, 30, 60, 120];

String netModeLabel(String? wire) {
  if (wire == null) return 'Unknown';
  if (wire == 'other') return 'Other (auto / set elsewhere)';
  return NetMode.parse(wire)?.label ?? 'Unknown';
}

String shizukuLabel(String s) => switch (s) {
      'ok' => 'Shizuku ready',
      'noperm' => 'Shizuku: allow Phone Link',
      'off' => 'Shizuku is not running',
      'missing' => 'Shizuku is not installed',
      'old' => 'Shizuku too old, update it',
      'disabled' => 'Network control is off',
      _ => 'Shizuku state unknown',
    };

/// Calling phone's network state, as shown on both phones.
class NetStatus {
  const NetStatus({
    required this.shizuku,
    this.mode,
    this.voice,
    this.data,
    this.rat,
    this.revertAtMs,
    this.note,
    this.error,
  });

  /// ok | noperm | off | missing | old | unknown | disabled
  final String shizuku;

  /// nr | nrlte | lte | other | null
  final String? mode;
  final bool? voice;
  final bool? data;
  final String? rat;

  /// When 5G only switches back by itself, if it is on.
  final int? revertAtMs;

  /// Last automatic switch back, e.g. "5G only ended (no signal) at 10:42".
  final String? note;

  /// Last failure to switch.
  final String? error;

  Map<String, Object?> toJson() => <String, Object?>{
        's': shizuku,
        if (mode != null) 'm': mode,
        if (voice != null) 'v': voice,
        if (data != null) 'd': data,
        if (rat != null) 'r': rat,
        if (revertAtMs != null) 'u': revertAtMs,
        if (note != null) 'n': note,
        if (error != null) 'e': error,
      };

  static NetStatus? fromJson(Object? j) {
    if (j is! Map) return null;
    final s = _str(j['s']);
    if (s == null) return null;
    final u = j['u'];
    return NetStatus(
      shizuku: s,
      mode: _str(j['m']),
      voice: j['v'] is bool ? j['v'] as bool : null,
      data: j['d'] is bool ? j['d'] as bool : null,
      rat: _str(j['r']),
      revertAtMs: u is num ? u.toInt() : null,
      note: _str(j['n']),
      error: _str(j['e']),
    );
  }

  static String? _str(Object? v) {
    if (v is! String || v.isEmpty) return null;
    return v.length > 120 ? v.substring(0, 120) : v;
  }
}

enum NetPacketType { set, status }

class NetPacket {
  const NetPacket.set({
    required this.deviceId,
    required this.reqId,
    required NetMode this.mode,
    this.minutes = 0,
  })  : type = NetPacketType.set,
        status = null;

  const NetPacket.status({
    required this.deviceId,
    required this.reqId,
    required NetStatus this.status,
  })  : type = NetPacketType.status,
        mode = null,
        minutes = 0;

  final NetPacketType type;
  final String deviceId;

  /// set: id of this request. status: last request applied (0 = none).
  final int reqId;
  final NetMode? mode;

  /// 5G only: switch back after this many minutes.
  final int minutes;
  final NetStatus? status;

  String encode(String code) {
    if (type == NetPacketType.set) {
      return '$kProtocolVersion|NET|$code|$deviceId|$reqId|${mode!.wire}|'
          '$minutes';
    }
    final body = base64Url.encode(utf8.encode(jsonEncode(status!.toJson())));
    return '$kProtocolVersion|NETST|$code|$deviceId|$reqId|v1|$body';
  }

  /// Returns null for anything malformed or carrying the wrong code.
  static NetPacket? decode(String raw, String code) {
    final parts = raw.trim().split('|');
    if (parts.length != 7) return null;
    if (parts[0] != kProtocolVersion) return null;
    if (parts[2] != code || code.isEmpty) return null;
    final id = parts[3];
    if (id.isEmpty || id.length > 32) return null;
    final reqId = int.tryParse(parts[4]);
    if (reqId == null || reqId < 0) return null;

    if (parts[1] == 'NET') {
      final mode = NetMode.parse(parts[5]);
      final minutes = int.tryParse(parts[6]);
      if (mode == null || minutes == null || minutes < 0 || minutes > 1440) {
        return null;
      }
      return NetPacket.set(
          deviceId: id, reqId: reqId, mode: mode, minutes: minutes);
    }
    if (parts[1] != 'NETST' || parts[5] != 'v1') return null;
    try {
      final st = NetStatus.fromJson(
          jsonDecode(utf8.decode(base64Url.decode(parts[6]))));
      if (st == null) return null;
      return NetPacket.status(deviceId: id, reqId: reqId, status: st);
    } catch (_) {
      return null;
    }
  }
}

/// Calling phone: decides when 5G only must be switched back to 5G + 4G.
class NrOnlyGuard {
  NrOnlyGuard({this.noSignalGrace = const Duration(seconds: 30)});

  /// No signal for this long switches back (short drops are normal).
  final Duration noSignalGrace;

  DateTime? _until;
  DateTime? _noSignalSince;

  /// When 5G only ends, or null when it isn't on.
  DateTime? get until => _until;
  bool get active => _until != null;

  void start(DateTime now, Duration keep) {
    _until = now.add(keep);
    _noSignalSince = null;
  }

  /// After a service restart.
  void restore(DateTime until) {
    _until = until;
    _noSignalSince = null;
  }

  void clear() {
    _until = null;
    _noSignalSince = null;
  }

  /// Call every few seconds. Returns why 5G only must end, or null.
  ///
  /// [mode]: current mode read from the phone (null = unknown). If it is
  /// no longer 5G only (changed in 4636 or Settings), the guard lets go.
  /// [inService]: calls or data registered (null = unknown).
  /// [linkLost]: the photo phone is out of reach, so nobody can switch back.
  String? check(
    DateTime now, {
    String? mode,
    bool? inService,
    bool linkLost = false,
  }) {
    final until = _until;
    if (until == null) return null;
    if (mode != null && mode != NetMode.nr.wire) {
      clear();
      return null;
    }
    if (!now.isBefore(until)) return 'time is up';
    if (linkLost) return 'photo phone out of reach';
    if (inService == false) {
      final since = _noSignalSince ??= now;
      if (now.difference(since) >= noSignalGrace) return 'no signal';
    } else if (inService == true) {
      _noSignalSince = null;
    }
    return null;
  }
}

/// Photo phone: one pending request, repeated until the host confirms it.
class NetRequester {
  NetRequester({this.giveUpAfter = const Duration(seconds: 15)});

  final Duration giveUpAfter;

  NetPacket? _pending;
  DateTime? _sentAt;
  int _lastReqId = 0;

  /// The last request got no answer in time.
  bool failed = false;

  bool get waiting => _pending != null;
  NetMode? get pendingMode => _pending?.mode;

  NetPacket request(
    String deviceId,
    NetMode mode,
    int minutes,
    DateTime now,
  ) {
    // Strictly increasing, even if two taps land in the same millisecond.
    var id = now.millisecondsSinceEpoch;
    if (id <= _lastReqId) id = _lastReqId + 1;
    _lastReqId = id;
    final p = NetPacket.set(
      deviceId: deviceId,
      reqId: id,
      mode: mode,
      minutes: mode == NetMode.nr ? minutes : 0,
    );
    _pending = p;
    _sentAt = now;
    failed = false;
    return p;
  }

  /// The packet to (re)send now, or null.
  NetPacket? due(DateTime now) {
    final p = _pending;
    final at = _sentAt;
    if (p == null || at == null) return null;
    if (now.difference(at) > giveUpAfter) {
      _pending = null;
      failed = true;
      return null;
    }
    return p;
  }

  /// Host status arrived carrying the last request it applied.
  void confirmed(int reqId) {
    final p = _pending;
    if (p != null && reqId >= p.reqId) {
      _pending = null;
      failed = false;
    }
  }
}
