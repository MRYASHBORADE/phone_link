/// Pure Dart call relay logic. No Flutter, no I/O, so it can be unit tested.
///
/// CallSender runs on the calling phone: it turns Android phone-state events
/// into the CALL packet that should be repeated to the photo phone.
/// CallReceiver runs on the photo phone: it turns CALL packets into what the
/// notification should do (ring, update, stop, missed call).
///
/// UDP can drop packets, so the sender repeats the current state with every
/// heartbeat reply, and the receiver stops ringing on its own if the
/// repeats stop (link lost, or the "ended" packet never arrived).
library;

import 'protocol.dart';

enum PhoneEvent { ringing, offhook, idle }

class CallInfo {
  const CallInfo({required this.id, this.number, this.name});

  final int id;
  final String? number;
  final String? name;

  /// "Name" or "number" or "Unknown number".
  String get caller => name ?? number ?? 'Unknown number';

  /// Number shown under the name, when both are known.
  String? get detail => name != null ? number : null;
}

class CallSender {
  CallSender({this.keepEndedFor = const Duration(seconds: 15)});

  /// How long the final answered/ended state keeps being repeated.
  final Duration keepEndedFor;

  CallInfo? _call;
  CallWireState _state = CallWireState.ended;
  DateTime? _endedAt;
  String? _note;

  CallInfo? get current => _call;
  bool get ringing => _call != null && _state == CallWireState.ring;

  /// Attach a command result (e.g. "sms:sent") to the current call's
  /// packets, so the photo phone learns how it went.
  void setNote(int callId, String note) {
    if (_call?.id == callId) _note = note;
  }

  /// Returns true when the state changed and should be sent right away.
  bool onPhoneEvent(
    PhoneEvent e,
    DateTime now, {
    String? number,
    String? name,
  }) {
    final call = _call;
    switch (e) {
      case PhoneEvent.ringing:
        if (call != null && _state == CallWireState.ring) {
          // Second broadcast of the same ring: it may carry the number.
          final n = number ?? call.number;
          final c = name ?? call.name;
          if (n == call.number && c == call.name) return false;
          _call = CallInfo(id: call.id, number: n, name: c);
          return true;
        }
        _call = CallInfo(
          id: now.millisecondsSinceEpoch,
          number: number,
          name: name,
        );
        _state = CallWireState.ring;
        _endedAt = null;
        _note = null;
        return true;
      case PhoneEvent.offhook:
        // Offhook without ringing first is an outgoing call: ignore it.
        if (call == null || _state != CallWireState.ring) return false;
        _state = CallWireState.answered;
        _endedAt = now;
        return true;
      case PhoneEvent.idle:
        if (call == null || _state != CallWireState.ring) return false;
        _state = CallWireState.ended;
        _endedAt = now;
        return true;
    }
  }

  /// The packet to send now, or null when there is nothing to report.
  CallPacket? outgoing(String deviceId, DateTime now) {
    final call = _call;
    if (call == null) return null;
    final endedAt = _endedAt;
    if (_state != CallWireState.ring &&
        endedAt != null &&
        now.difference(endedAt) > keepEndedFor) {
      _call = null;
      return null;
    }
    return CallPacket.call(
      deviceId: deviceId,
      callId: call.id,
      state: _state,
      number: call.number,
      name: call.name,
      note: _note,
    );
  }
}

enum CallAction {
  none,

  /// Start ringing for `call`.
  ring,

  /// Same call, caller text changed: update the ringing notification.
  update,

  /// Stop ringing (answered, silenced, or the link went quiet).
  stop,

  /// Stop ringing and show a "missed call" notice.
  missed,
}

class CallUpdate {
  const CallUpdate(this.action, [this.call]);

  final CallAction action;
  final CallInfo? call;

  static const CallUpdate nothing = CallUpdate(CallAction.none);
}

class CallReceiver {
  CallReceiver({this.timeout = const Duration(seconds: 15)});

  /// Stop ringing if no "ring" repeat arrives for this long.
  Duration timeout;

  CallInfo? _call;
  DateTime? _lastRing;
  bool _ringing = false;
  bool _silenced = false;
  bool _rejected = false;

  /// Calls already finished, so late or repeated packets are ignored.
  final List<int> _done = <int>[];

  CallInfo? get current => _ringing ? _call : null;

  /// True while a call is ringing on the calling phone, even if silenced here.
  bool get active => _ringing;
  bool get silenced => _silenced;

  CallUpdate onPacket(CallPacket p, DateTime now) {
    if (p.type != CallPacketType.call) return CallUpdate.nothing;
    if (_done.contains(p.callId)) return CallUpdate.nothing;
    final info = CallInfo(id: p.callId, number: p.number, name: p.name);
    final same = _call?.id == p.callId;

    switch (p.state!) {
      case CallWireState.ring:
        _lastRing = now;
        if (same && _ringing) {
          final old = _call!;
          if (old.number == info.number && old.name == info.name) {
            return CallUpdate.nothing;
          }
          _call = info;
          return _silenced
              ? CallUpdate.nothing
              : CallUpdate(CallAction.update, info);
        }
        _call = info;
        _ringing = true;
        _silenced = false;
        _rejected = false;
        return CallUpdate(CallAction.ring, info);
      case CallWireState.answered:
        _finish(p.callId);
        return same ? CallUpdate(CallAction.stop, info) : CallUpdate.nothing;
      case CallWireState.ended:
        final rejectedHere = same && _rejected;
        final seen = same ? _call : null;
        _finish(p.callId);
        if (rejectedHere) return CallUpdate(CallAction.stop, info);
        // Ended without being answered = missed. Shown even if the ring
        // packets were lost, so a call is never silently dropped.
        final best = seen != null && info.number == null && info.name == null
            ? seen
            : info;
        return CallUpdate(CallAction.missed, best);
    }
  }

  /// Call every second. Stops a ring whose repeats stopped arriving.
  CallUpdate tick(DateTime now) {
    final last = _lastRing;
    if (!_ringing || last == null) return CallUpdate.nothing;
    if (now.difference(last) <= timeout) return CallUpdate.nothing;
    final call = _call;
    _ringing = false;
    _call = null;
    return CallUpdate(CallAction.stop, call);
  }

  /// Stops the ring here only. Returns false if nothing is ringing.
  bool silence() {
    if (!_ringing || _silenced) return false;
    _silenced = true;
    return true;
  }

  /// Marks the call as rejected from here. Returns its id, or null.
  int? reject() {
    if (!_ringing) return null;
    _silenced = true;
    _rejected = true;
    return _call?.id;
  }

  /// Marks the call as answered from here (it is picked up on the calling
  /// phone). Stops the ring here. Returns its id, or null.
  int? answer() {
    if (!_ringing) return null;
    _silenced = true;
    _rejected = true; // no missed-call notice when it ends
    return _call?.id;
  }

  /// Link lost or role changed: drop any ringing call.
  CallUpdate reset() {
    final wasRinging = _ringing;
    final call = _call;
    _ringing = false;
    _call = null;
    _lastRing = null;
    return wasRinging ? CallUpdate(CallAction.stop, call) : CallUpdate.nothing;
  }

  void _finish(int id) {
    if (_call?.id == id) {
      _ringing = false;
      _call = null;
    }
    _done.add(id);
    if (_done.length > 20) _done.removeAt(0);
  }
}
