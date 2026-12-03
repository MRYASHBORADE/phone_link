/// One-shot commands for the other phone: lock its screen, or start Shizuku
/// on the calling phone.
///
/// Wire format (UDP, same style as the other packets):
///   PL1|LOCK|<code>|<deviceId>|<reqId>|<action>|0
///   PL1|LOCKR|<code>|<deviceId>|<reqId>|<result>|0
///
/// action: lock | shizuku. Either phone can send. UDP can drop packets, so
/// the sender repeats the command about every second until a LOCKR for the
/// same reqId arrives (or gives up). The receiver acts once per reqId and
/// answers every copy.
/// result:
///   ok
///   noaccess  lock service off in Accessibility
///   old       Android < 9 (lock)
///   noport    adb over TCP is off (shizuku: run `adb tcpip 5555` once per boot)
///   noauth    "Allow USB debugging?" not allowed yet for PhoneLink
///   missing   Shizuku not installed
///   busy      already starting
///   nothost   only the calling phone runs Shizuku
///   fail
library;

import 'protocol.dart';

enum LockPacketType { lock, result }

/// What a command asks the other phone to do.
enum RemoteAction { lock, shizuku }

class LockPacket {
  const LockPacket.lock({
    required this.deviceId,
    required this.reqId,
    this.action = RemoteAction.lock,
  })  : type = LockPacketType.lock,
        result = null;

  const LockPacket.result({
    required this.deviceId,
    required this.reqId,
    required String this.result,
  })  : type = LockPacketType.result,
        action = null;

  final LockPacketType type;
  final String deviceId;
  final int reqId;
  final RemoteAction? action;
  final String? result;

  static const Set<String> results = <String>{
    'ok',
    'noaccess',
    'old',
    'noport',
    'noauth',
    'missing',
    'busy',
    'nothost',
    'fail',
  };

  String encode(String code) => type == LockPacketType.lock
      ? '$kProtocolVersion|LOCK|$code|$deviceId|$reqId|${action!.name}|0'
      : '$kProtocolVersion|LOCKR|$code|$deviceId|$reqId|$result|0';

  /// Returns null for anything malformed or carrying the wrong code.
  static LockPacket? decode(String raw, String code) {
    final parts = raw.trim().split('|');
    if (parts.length != 7) return null;
    if (parts[0] != kProtocolVersion) return null;
    if (parts[2] != code || code.isEmpty) return null;
    final id = parts[3];
    if (id.isEmpty || id.length > 32) return null;
    final reqId = int.tryParse(parts[4]);
    if (reqId == null || reqId <= 0) return null;
    if (parts[1] == 'LOCK') {
      RemoteAction? action;
      for (final a in RemoteAction.values) {
        if (a.name == parts[5]) action = a;
      }
      if (action == null) return null;
      return LockPacket.lock(deviceId: id, reqId: reqId, action: action);
    }
    if (parts[1] == 'LOCKR') {
      if (!results.contains(parts[5])) return null;
      return LockPacket.result(deviceId: id, reqId: reqId, result: parts[5]);
    }
    return null;
  }
}

/// Sender side: one request at a time, repeated until answered.
class LockRequester {
  LockRequester({
    this.action = RemoteAction.lock,
    this.giveUpAfter = const Duration(seconds: 10),
  });

  static const Duration resendEvery = Duration(milliseconds: 900);

  final RemoteAction action;
  final Duration giveUpAfter;

  int _reqId = 0;
  DateTime? _startedAt;
  DateTime? _lastSent;

  /// sending | ok | <result> | noreply; null = never asked.
  String? state;
  DateTime? stateAt;

  bool get sending => state == 'sending';

  /// Starts a new request. reqId grows across app restarts (clock based).
  void request(DateTime now) {
    final id = now.millisecondsSinceEpoch;
    _reqId = id > _reqId ? id : _reqId + 1;
    _startedAt = now;
    _lastSent = null;
    state = 'sending';
    stateAt = now;
  }

  /// The packet to send now, if any. Marks 'noreply' once it gives up.
  LockPacket? due(String deviceId, DateTime now) {
    if (!sending) return null;
    if (now.difference(_startedAt!) > giveUpAfter) {
      state = 'noreply';
      stateAt = now;
      return null;
    }
    final last = _lastSent;
    if (last != null && now.difference(last) < resendEvery) return null;
    _lastSent = now;
    return LockPacket.lock(deviceId: deviceId, reqId: _reqId, action: action);
  }

  /// An answer arrived. True if it was for the request in flight.
  bool answered(LockPacket p, DateTime now) {
    if (!sending || p.type != LockPacketType.result || p.reqId != _reqId) {
      return false;
    }
    state = p.result;
    stateAt = now;
    return true;
  }

  /// Local result (the command ran on this phone, nothing was sent).
  void done(String result, DateTime now) {
    state = result;
    stateAt = now;
  }
}

/// What the sender's screen says about the last lock request.
String lockStateLabel(String? s) => switch (s) {
      'sending' => 'Locking the other phone...',
      'ok' => 'Other phone locked',
      'noaccess' => 'Other phone: turn on "Phone Link screen lock" in '
          'Accessibility there',
      'old' => 'Other phone needs Android 9 or newer to lock',
      'fail' => 'Other phone could not lock its screen',
      'noreply' => 'Other phone did not answer (not linked?)',
      _ => '',
    };

/// What the screen says about the last "start Shizuku" request.
String shizukuStartLabel(String? s) => switch (s) {
      'sending' => 'Starting Shizuku...',
      'ok' => 'Shizuku started',
      'noport' => 'ADB over network is off on the calling phone. Connect it '
          'to a computer once and run: adb tcpip 5555',
      'noauth' => 'On the calling phone, allow "USB debugging" for PhoneLink '
          '(tick "Always allow"), then try again',
      'missing' => 'Shizuku is not installed on the calling phone',
      'busy' => 'Already starting, wait a moment',
      'nothost' => 'Only the calling phone runs Shizuku',
      'noreply' => 'Calling phone did not answer (not linked?)',
      'fail' => 'Could not start Shizuku',
      _ => s != null && s.startsWith('fail') ? 'Could not start Shizuku' : '',
    };
