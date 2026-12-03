import 'package:flutter_test/flutter_test.dart';
import 'package:phone_link/core/call_relay.dart';
import 'package:phone_link/core/protocol.dart';

void main() {
  final t0 = DateTime(2026, 11, 24, 10);
  DateTime at(int s) => t0.add(Duration(seconds: s));

  group('CallPacket', () {
    test('call round trip keeps name with separators and unicode', () {
      const p = CallPacket.call(
        deviceId: 'host1234',
        callId: 99,
        state: CallWireState.ring,
        number: '+91 98765 43210',
        name: 'Aai | Home 🏠',
      );
      final d = CallPacket.decode(p.encode('code1234'), 'code1234')!;
      expect(d.type, CallPacketType.call);
      expect(d.callId, 99);
      expect(d.state, CallWireState.ring);
      expect(d.number, '+91 98765 43210');
      expect(d.name, 'Aai | Home 🏠');
    });

    test('unknown caller round trip', () {
      const p = CallPacket.call(
        deviceId: 'h',
        callId: 1,
        state: CallWireState.ended,
      );
      final d = CallPacket.decode(p.encode('abcd'), 'abcd')!;
      expect(d.number, isNull);
      expect(d.name, isNull);
      expect(d.state, CallWireState.ended);
    });

    test('reject command round trip', () {
      const p = CallPacket.cmd(deviceId: 'c', callId: 7, command: 'reject');
      final d = CallPacket.decode(p.encode('abcd'), 'abcd')!;
      expect(d.type, CallPacketType.cmd);
      expect(d.callId, 7);
      expect(d.command, 'reject');
    });

    test('wrong code, junk and heartbeats are rejected', () {
      const p = CallPacket.cmd(deviceId: 'c', callId: 7, command: 'reject');
      expect(CallPacket.decode(p.encode('abcd'), 'zzzz'), isNull);
      for (final raw in [
        'PL1|HB|abcd|x|1|0|0',
        'PL1|CALL|abcd|x|1|bogus|',
        'PL1|CALL|abcd|x|one|ring|',
        'PL1|CALL|abcd|x|1|ring|!!notbase64',
        'PL1|CMD|abcd|x|1|dance|',
        'PL1|CMD|abcd|x|1|busy|!!notbase64',
      ]) {
        expect(CallPacket.decode(raw, 'abcd'), isNull, reason: raw);
      }
    });

    test('heartbeat decoder ignores call packets (old app versions)', () {
      const p = CallPacket.call(
        deviceId: 'h',
        callId: 1,
        state: CallWireState.ring,
      );
      expect(Packet.decode(p.encode('abcd'), 'abcd'), isNull);
    });
  });

  group('CallSender', () {
    test('ring, number arrives in second broadcast, then missed', () {
      final s = CallSender();
      expect(s.onPhoneEvent(PhoneEvent.ringing, at(0)), isTrue);
      expect(s.outgoing('h', at(0))!.number, isNull);
      expect(
        s.onPhoneEvent(PhoneEvent.ringing, at(0), number: '123', name: 'Ravi'),
        isTrue,
      );
      final ring = s.outgoing('h', at(1))!;
      expect(ring.state, CallWireState.ring);
      expect(ring.name, 'Ravi');
      // Duplicate broadcast: nothing new.
      expect(s.onPhoneEvent(PhoneEvent.ringing, at(2), number: '123'), isFalse);

      expect(s.onPhoneEvent(PhoneEvent.idle, at(10)), isTrue);
      final end = s.outgoing('h', at(11))!;
      expect(end.state, CallWireState.ended);
      expect(end.callId, ring.callId);
      expect(end.name, 'Ravi');
      // Repeated for a while, then dropped.
      expect(s.outgoing('h', at(24)), isNotNull);
      expect(s.outgoing('h', at(26)), isNull);
    });

    test('answered on the calling phone', () {
      final s = CallSender();
      s.onPhoneEvent(PhoneEvent.ringing, at(0), number: '1');
      expect(s.onPhoneEvent(PhoneEvent.offhook, at(3)), isTrue);
      expect(s.outgoing('h', at(3))!.state, CallWireState.answered);
      // Hanging up later is not a missed call.
      expect(s.onPhoneEvent(PhoneEvent.idle, at(60)), isFalse);
    });

    test('outgoing calls are ignored', () {
      final s = CallSender();
      expect(s.onPhoneEvent(PhoneEvent.offhook, at(0)), isFalse);
      expect(s.onPhoneEvent(PhoneEvent.idle, at(30)), isFalse);
      expect(s.outgoing('h', at(30)), isNull);
    });

    test('a new ring gets a new id', () {
      final s = CallSender();
      s.onPhoneEvent(PhoneEvent.ringing, at(0));
      final a = s.outgoing('h', at(0))!.callId;
      s.onPhoneEvent(PhoneEvent.idle, at(5));
      s.onPhoneEvent(PhoneEvent.ringing, at(8));
      expect(s.outgoing('h', at(8))!.callId, isNot(a));
    });
  });

  group('CallReceiver', () {
    CallPacket pkt(int id, CallWireState st, {String? number, String? name}) =>
        CallPacket.call(
          deviceId: 'h',
          callId: id,
          state: st,
          number: number,
          name: name,
        );

    test('rings once, updates caller, stops when answered', () {
      final r = CallReceiver();
      expect(r.onPacket(pkt(1, CallWireState.ring), at(0)).action,
          CallAction.ring);
      expect(r.onPacket(pkt(1, CallWireState.ring), at(3)).action,
          CallAction.none);
      final u = r.onPacket(pkt(1, CallWireState.ring, name: 'Ravi'), at(3));
      expect(u.action, CallAction.update);
      expect(u.call!.caller, 'Ravi');
      expect(r.onPacket(pkt(1, CallWireState.answered), at(6)).action,
          CallAction.stop);
      expect(r.active, isFalse);
      // Late repeats are ignored.
      expect(r.onPacket(pkt(1, CallWireState.answered), at(9)).action,
          CallAction.none);
      expect(r.onPacket(pkt(1, CallWireState.ring), at(9)).action,
          CallAction.none);
    });

    test('missed call keeps the caller seen while ringing', () {
      final r = CallReceiver();
      r.onPacket(pkt(1, CallWireState.ring, number: '123', name: 'Ravi'), at(0));
      final u = r.onPacket(pkt(1, CallWireState.ended), at(20));
      expect(u.action, CallAction.missed);
      expect(u.call!.caller, 'Ravi');
    });

    test('missed even if every ring packet was lost', () {
      final r = CallReceiver();
      final u = r.onPacket(pkt(5, CallWireState.ended, number: '9'), at(0));
      expect(u.action, CallAction.missed);
      expect(u.call!.caller, '9');
    });

    test('stops ringing on its own when repeats stop', () {
      final r = CallReceiver(timeout: const Duration(seconds: 15));
      r.onPacket(pkt(1, CallWireState.ring), at(0));
      r.onPacket(pkt(1, CallWireState.ring), at(3));
      expect(r.tick(at(18)).action, CallAction.none);
      expect(r.tick(at(19)).action, CallAction.stop);
      expect(r.active, isFalse);
    });

    test('silence keeps the call active but quiet', () {
      final r = CallReceiver();
      r.onPacket(pkt(1, CallWireState.ring), at(0));
      expect(r.silence(), isTrue);
      expect(r.silence(), isFalse);
      expect(r.active, isTrue);
      // Caller update while silenced does not ring again.
      expect(r.onPacket(pkt(1, CallWireState.ring, name: 'X'), at(3)).action,
          CallAction.none);
    });

    test('rejected here: no missed-call notice', () {
      final r = CallReceiver();
      r.onPacket(pkt(1, CallWireState.ring), at(0));
      expect(r.reject(), 1);
      expect(r.onPacket(pkt(1, CallWireState.ended), at(2)).action,
          CallAction.stop);
    });

    test('reject with nothing ringing returns null', () {
      expect(CallReceiver().reject(), isNull);
    });
  });
}
