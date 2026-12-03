/// Wire format (UDP, UTF-8 text):
///   PL1|HB|<code>|<deviceId>|<seq>|<pauseUntilMs>|<pauseSetAtMs>
///   PL1|ACK|<code>|<deviceId>|<seq>|<pauseUntilMs>|<pauseSetAtMs>
///   PL1|CALL|<code>|<deviceId>|<callId>|<ring|answered|ended>|<caller>
///   PL1|CMD|<code>|<deviceId>|<callId>|<reject|answer|busy>|<text>
///
/// CALL goes host -> client (incoming call on the calling phone), CMD goes
/// client -> host. <caller> is base64url JSON {"n": number, "c": name,
/// "x": note}, so a contact name can never contain the '|' separator.
/// <text> is the base64url SMS text for 'busy' (reject + text the caller),
/// empty otherwise. The note reports the result back, e.g. "sms:sent".
///
/// The client sends HB, the host answers ACK. Only packets carrying the same
/// pairing code count, so another phone or a different Wi-Fi network can
/// never fake a "connected" state.
library;

import 'dart:convert';

const String kProtocolVersion = 'PL1';
const int kDefaultPort = 45678;

enum PacketType { hb, ack }

class Packet {
  const Packet({
    required this.type,
    required this.deviceId,
    required this.seq,
    this.pauseUntilMs = 0,
    this.pauseSetAtMs = 0,
  });

  final PacketType type;
  final String deviceId;
  final int seq;
  final int pauseUntilMs;
  final int pauseSetAtMs;

  String encode(String code) {
    final t = type == PacketType.hb ? 'HB' : 'ACK';
    return '$kProtocolVersion|$t|$code|$deviceId|$seq|$pauseUntilMs|$pauseSetAtMs';
  }

  /// Returns null for anything malformed or carrying the wrong code.
  static Packet? decode(String raw, String code) {
    final parts = raw.trim().split('|');
    if (parts.length != 7) return null;
    if (parts[0] != kProtocolVersion) return null;
    if (parts[2] != code || code.isEmpty) return null;

    final PacketType type;
    if (parts[1] == 'HB') {
      type = PacketType.hb;
    } else if (parts[1] == 'ACK') {
      type = PacketType.ack;
    } else {
      return null;
    }

    final id = parts[3];
    if (id.isEmpty || id.length > 32) return null;

    final seq = int.tryParse(parts[4]);
    final until = int.tryParse(parts[5]);
    final setAt = int.tryParse(parts[6]);
    if (seq == null || until == null || setAt == null) return null;

    return Packet(
      type: type,
      deviceId: id,
      seq: seq,
      pauseUntilMs: until,
      pauseSetAtMs: setAt,
    );
  }
}

enum CallPacketType { call, cmd }

/// State of a call on the calling phone, as sent to the photo phone.
enum CallWireState { ring, answered, ended }

class CallPacket {
  const CallPacket.call({
    required this.deviceId,
    required this.callId,
    required CallWireState this.state,
    this.number,
    this.name,
    this.note,
  })  : type = CallPacketType.call,
        command = null,
        text = null;

  const CallPacket.cmd({
    required this.deviceId,
    required this.callId,
    required String this.command,
    this.text,
  })  : type = CallPacketType.cmd,
        state = null,
        number = null,
        name = null,
        note = null;

  final CallPacketType type;
  final String deviceId;
  final int callId;
  final CallWireState? state;
  final String? number;
  final String? name;

  /// Result of a command, carried on CALL packets (e.g. "sms:sent").
  final String? note;

  /// reject | answer | busy
  final String? command;

  /// SMS text for 'busy'.
  final String? text;

  static const Set<String> commands = <String>{'reject', 'answer', 'busy'};

  String encode(String code) {
    if (type == CallPacketType.cmd) {
      final t = text == null || text!.isEmpty
          ? ''
          : base64Url.encode(utf8.encode(text!));
      return '$kProtocolVersion|CMD|$code|$deviceId|$callId|$command|$t';
    }
    final caller = base64Url.encode(utf8.encode(jsonEncode(<String, String>{
      if (number != null) 'n': number!,
      if (name != null) 'c': name!,
      if (note != null) 'x': note!,
    })));
    return '$kProtocolVersion|CALL|$code|$deviceId|$callId|${state!.name}|'
        '$caller';
  }

  /// Returns null for anything malformed or carrying the wrong code.
  static CallPacket? decode(String raw, String code) {
    final parts = raw.trim().split('|');
    if (parts.length != 7) return null;
    if (parts[0] != kProtocolVersion) return null;
    if (parts[2] != code || code.isEmpty) return null;
    final id = parts[3];
    if (id.isEmpty || id.length > 32) return null;
    final callId = int.tryParse(parts[4]);
    if (callId == null) return null;

    if (parts[1] == 'CMD') {
      if (!commands.contains(parts[5])) return null;
      String? text;
      if (parts[6].isNotEmpty) {
        try {
          text = utf8.decode(base64Url.decode(parts[6]));
        } catch (_) {
          return null;
        }
        if (text.length > 320) text = text.substring(0, 320);
      }
      return CallPacket.cmd(
          deviceId: id, callId: callId, command: parts[5], text: text);
    }
    if (parts[1] != 'CALL') return null;

    CallWireState? state;
    for (final s in CallWireState.values) {
      if (s.name == parts[5]) state = s;
    }
    if (state == null) return null;

    String? number;
    String? name;
    String? note;
    if (parts[6].isNotEmpty) {
      try {
        final m = jsonDecode(utf8.decode(base64Url.decode(parts[6])));
        if (m is! Map) return null;
        number = _short(m['n']);
        name = _short(m['c']);
        note = _short(m['x']);
      } catch (_) {
        return null;
      }
    }
    return CallPacket.call(
      deviceId: id,
      callId: callId,
      state: state,
      number: number,
      name: name,
      note: note,
    );
  }

  static String? _short(Object? v) {
    if (v is! String || v.isEmpty) return null;
    return v.length > 64 ? v.substring(0, 64) : v;
  }
}
