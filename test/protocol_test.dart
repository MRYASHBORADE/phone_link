import 'package:flutter_test/flutter_test.dart';
import 'package:phone_link/core/protocol.dart';

void main() {
  test('round trip', () {
    const p = Packet(
      type: PacketType.hb,
      deviceId: 'a1b2c3d4',
      seq: 42,
      pauseUntilMs: 123,
      pauseSetAtMs: 456,
    );
    final d = Packet.decode(p.encode('code1234'), 'code1234')!;
    expect(d.type, PacketType.hb);
    expect(d.deviceId, 'a1b2c3d4');
    expect(d.seq, 42);
    expect(d.pauseUntilMs, 123);
    expect(d.pauseSetAtMs, 456);
  });

  test('ack round trip', () {
    const p = Packet(type: PacketType.ack, deviceId: 'x', seq: 1);
    expect(Packet.decode(p.encode('abcd'), 'abcd')!.type, PacketType.ack);
  });

  test('wrong pairing code is rejected', () {
    const p = Packet(type: PacketType.hb, deviceId: 'x', seq: 1);
    expect(Packet.decode(p.encode('abcd'), 'zzzz'), isNull);
  });

  test('empty pairing code never matches', () {
    expect(Packet.decode('PL1|HB||x|1|0|0', ''), isNull);
  });

  test('malformed input is rejected', () {
    for (final raw in [
      '',
      'hello',
      'PL1|HB|abcd|x|1|0',
      'PL2|HB|abcd|x|1|0|0',
      'PL1|XX|abcd|x|1|0|0',
      'PL1|HB|abcd||1|0|0',
      'PL1|HB|abcd|x|one|0|0',
    ]) {
      expect(Packet.decode(raw, 'abcd'), isNull, reason: raw);
    }
  });
}
