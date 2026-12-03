import 'package:flutter_test/flutter_test.dart';
import 'package:phone_link/core/battery.dart';
import 'package:phone_link/core/net_mode.dart';
import 'package:phone_link/core/protocol.dart';

void main() {
  test('round trip', () {
    const info = BatteryInfo(
      pct: 87,
      mv: 4210,
      ma: -412,
      plug: null,
      temp10: 315,
    );
    const p = BatteryPacket(deviceId: 'abc', readAtMs: 5, info: info);
    final d = BatteryPacket.decode(p.encode('code1'), 'code1')!;
    expect(d.deviceId, 'abc');
    expect(d.readAtMs, 5);
    expect(d.info.pct, 87);
    expect(d.info.mv, 4210);
    expect(d.info.ma, -412);
    expect(d.info.charging, isFalse);
    expect(d.info.temp10, 315);
  });

  test('wrong code and junk rejected', () {
    const p = BatteryPacket(
        deviceId: 'abc', readAtMs: 5, info: BatteryInfo(pct: 50));
    expect(BatteryPacket.decode(p.encode('code1'), 'zzz'), isNull);
    expect(BatteryPacket.decode('PL1|BAT|code1|abc|5|v1|!!', 'code1'), isNull);
    expect(BatteryPacket.decode('PL1|BAT|code1|abc|x|v1|e30', 'code1'), isNull);
  });

  test('other decoders ignore BAT packets', () {
    final raw = const BatteryPacket(
            deviceId: 'abc', readAtMs: 5, info: BatteryInfo(pct: 50))
        .encode('code1');
    expect(Packet.decode(raw, 'code1'), isNull);
    expect(NetPacket.decode(raw, 'code1'), isNull);
  });

  test('out of range values are dropped', () {
    final b = BatteryInfo.fromJson(
        <String, Object?>{'pct': 150, 'mv': 5, 'ma': 999999, 'temp10': 5000});
    expect(b.pct, isNull);
    expect(b.mv, isNull);
    expect(b.ma, isNull);
    expect(b.temp10, isNull);
    expect(b.isEmpty, isTrue);
  });

  test('text', () {
    const b = BatteryInfo(
        pct: 40, mv: 4000, ma: 1500, charging: true, plug: 'AC', temp10: 300);
    expect(b.percentText, '40%');
    expect(b.stateText, 'Charging (AC)');
    expect(b.detailText, '4.00 V · +1500 mA · 6.00 W · 30.0 °C');
    expect(const BatteryInfo(pct: 9).stateText, 'On battery');
  });

  test('estimated current is marked and survives the wire', () {
    const b = BatteryInfo(mv: 4000, ma: -500, estimated: true);
    expect(b.detailText, '4.00 V · ≈-500 mA · ≈2.00 W');
    final d = BatteryPacket.decode(
        const BatteryPacket(deviceId: 'a', readAtMs: 1, info: b).encode('c1'),
        'c1')!;
    expect(d.info.estimated, isTrue);
    expect(d.info.ma, -500);
  });
}
