import 'package:flutter_test/flutter_test.dart';
import 'package:phone_link/core/call_relay.dart';
import 'package:phone_link/core/protocol.dart';

void main() {
  final t0 = DateTime(2026, 12, 1, 10);

  test('answer and busy commands round trip, busy carries the text', () {
    const a = CallPacket.cmd(deviceId: 'c', callId: 7, command: 'answer');
    final da = CallPacket.decode(a.encode('abcd'), 'abcd')!;
    expect(da.command, 'answer');
    expect(da.text, isNull);

    const b = CallPacket.cmd(
      deviceId: 'c',
      callId: 7,
      command: 'busy',
      text: "Busy | call me on WhatsApp, it's fine",
    );
    final db = CallPacket.decode(b.encode('abcd'), 'abcd')!;
    expect(db.command, 'busy');
    expect(db.text, "Busy | call me on WhatsApp, it's fine");
  });

  test('result note rides on CALL packets', () {
    final s = CallSender();
    s.onPhoneEvent(PhoneEvent.ringing, t0, number: '+911234');
    final id = s.current!.id;
    s.onPhoneEvent(PhoneEvent.idle, t0);
    s.setNote(id, 'sms:sent');
    s.setNote(id + 1, 'sms:failed'); // other call: ignored
    final p = CallPacket.decode(s.outgoing('h', t0)!.encode('abcd'), 'abcd')!;
    expect(p.note, 'sms:sent');
    expect(p.state, CallWireState.ended);
    expect(p.number, '+911234');
  });

  test('a new ring clears the old note', () {
    final s = CallSender();
    s.onPhoneEvent(PhoneEvent.ringing, t0);
    s.setNote(s.current!.id, 'sms:sent');
    s.onPhoneEvent(PhoneEvent.idle, t0);
    s.onPhoneEvent(PhoneEvent.ringing, t0.add(const Duration(minutes: 1)));
    expect(s.outgoing('h', t0.add(const Duration(minutes: 1)))!.note, isNull);
  });

  test('answered here: stops ringing, no missed-call notice', () {
    final r = CallReceiver();
    r.onPacket(
        const CallPacket.call(
            deviceId: 'h', callId: 1, state: CallWireState.ring),
        t0);
    expect(r.answer(), 1);
    final u = r.onPacket(
        const CallPacket.call(
            deviceId: 'h', callId: 1, state: CallWireState.ended),
        t0);
    expect(u.action, CallAction.stop);
    expect(CallReceiver().answer(), isNull);
  });
}
