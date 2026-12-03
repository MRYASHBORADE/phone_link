import 'package:flutter_test/flutter_test.dart';
import 'package:phone_link/core/net_mode.dart';
import 'package:phone_link/core/protocol.dart';

void main() {
  final t0 = DateTime(2026, 12, 1, 10);

  group('NetPacket', () {
    test('set round trip', () {
      const p = NetPacket.set(
          deviceId: 'abc', reqId: 99, mode: NetMode.nr, minutes: 30);
      final d = NetPacket.decode(p.encode('code1'), 'code1')!;
      expect(d.type, NetPacketType.set);
      expect(d.mode, NetMode.nr);
      expect(d.minutes, 30);
      expect(d.reqId, 99);
      expect(d.deviceId, 'abc');
    });

    test('status round trip', () {
      const st = NetStatus(
        shizuku: 'ok',
        mode: 'nr',
        voice: false,
        data: true,
        rat: '5G SA',
        revertAtMs: 123,
        note: 'a|b', // separator inside the JSON must not break parsing
      );
      const p = NetPacket.status(deviceId: 'h', reqId: 7, status: st);
      final d = NetPacket.decode(p.encode('code1'), 'code1')!;
      expect(d.type, NetPacketType.status);
      expect(d.reqId, 7);
      expect(d.status!.mode, 'nr');
      expect(d.status!.voice, false);
      expect(d.status!.data, true);
      expect(d.status!.rat, '5G SA');
      expect(d.status!.revertAtMs, 123);
      expect(d.status!.note, 'a|b');
    });

    test('rejects wrong code, bad mode, junk', () {
      const p =
          NetPacket.set(deviceId: 'abc', reqId: 1, mode: NetMode.lte);
      expect(NetPacket.decode(p.encode('code1'), 'other'), isNull);
      expect(NetPacket.decode('PL1|NET|code1|abc|1|gsm|0', 'code1'), isNull);
      expect(NetPacket.decode('PL1|NET|code1|abc|x|nr|0', 'code1'), isNull);
      expect(
          NetPacket.decode('PL1|NETST|code1|abc|1|v1|!!!', 'code1'), isNull);
      expect(NetPacket.decode('PL1|NET|code1|abc|1|nr', 'code1'), isNull);
    });

    test('other packet decoders ignore NET packets', () {
      final raw = const NetPacket.set(
              deviceId: 'abc', reqId: 1, mode: NetMode.nr, minutes: 10)
          .encode('code1');
      expect(Packet.decode(raw, 'code1'), isNull);
      expect(CallPacket.decode(raw, 'code1'), isNull);
    });
  });

  group('NrOnlyGuard', () {
    test('inactive guard never fires', () {
      final g = NrOnlyGuard();
      expect(g.check(t0, inService: false, linkLost: true), isNull);
    });

    test('time is up', () {
      final g = NrOnlyGuard()..start(t0, const Duration(minutes: 10));
      expect(g.check(t0.add(const Duration(minutes: 9)), mode: 'nr'), isNull);
      expect(g.check(t0.add(const Duration(minutes: 10)), mode: 'nr'),
          'time is up');
    });

    test('no signal for the grace period', () {
      final g = NrOnlyGuard(noSignalGrace: const Duration(seconds: 30))
        ..start(t0, const Duration(hours: 1));
      expect(g.check(t0, inService: false), isNull);
      expect(g.check(t0.add(const Duration(seconds: 20)), inService: false),
          isNull);
      expect(g.check(t0.add(const Duration(seconds: 30)), inService: false),
          'no signal');
    });

    test('signal coming back resets the no-signal timer', () {
      final g = NrOnlyGuard(noSignalGrace: const Duration(seconds: 30))
        ..start(t0, const Duration(hours: 1));
      g.check(t0, inService: false);
      g.check(t0.add(const Duration(seconds: 20)), inService: true);
      expect(g.check(t0.add(const Duration(seconds: 40)), inService: false),
          isNull);
      expect(g.check(t0.add(const Duration(seconds: 70)), inService: false),
          'no signal');
    });

    test('unknown signal does not reset or fire', () {
      final g = NrOnlyGuard(noSignalGrace: const Duration(seconds: 30))
        ..start(t0, const Duration(hours: 1));
      g.check(t0, inService: false);
      g.check(t0.add(const Duration(seconds: 10)), inService: null);
      expect(g.check(t0.add(const Duration(seconds: 30)), inService: false),
          'no signal');
    });

    test('photo phone out of reach', () {
      final g = NrOnlyGuard()..start(t0, const Duration(hours: 1));
      expect(g.check(t0, linkLost: true), 'photo phone out of reach');
    });

    test('mode changed elsewhere lets go', () {
      final g = NrOnlyGuard()..start(t0, const Duration(minutes: 1));
      expect(g.check(t0, mode: 'nrlte'), isNull);
      expect(g.active, isFalse);
      expect(g.check(t0.add(const Duration(hours: 1))), isNull);
    });

    test('unknown mode keeps watching', () {
      final g = NrOnlyGuard()..start(t0, const Duration(minutes: 1));
      expect(g.check(t0.add(const Duration(minutes: 2)), mode: null),
          'time is up');
    });

    test('restore after restart fires if already past', () {
      final g = NrOnlyGuard()..restore(t0);
      expect(g.check(t0.add(const Duration(seconds: 1))), 'time is up');
    });
  });

  group('NetRequester', () {
    test('repeats until confirmed', () {
      final r = NetRequester();
      final p = r.request('c', NetMode.nr, 30, t0);
      expect(r.due(t0.add(const Duration(seconds: 3))), same(p));
      r.confirmed(p.reqId - 1); // older request: still waiting
      expect(r.waiting, isTrue);
      r.confirmed(p.reqId);
      expect(r.waiting, isFalse);
      expect(r.due(t0.add(const Duration(seconds: 6))), isNull);
      expect(r.failed, isFalse);
    });

    test('gives up and reports failure', () {
      final r = NetRequester(giveUpAfter: const Duration(seconds: 15));
      r.request('c', NetMode.lte, 0, t0);
      expect(r.due(t0.add(const Duration(seconds: 16))), isNull);
      expect(r.failed, isTrue);
      expect(r.waiting, isFalse);
    });

    test('ids strictly increase; minutes only for 5G only', () {
      final r = NetRequester();
      final a = r.request('c', NetMode.nr, 30, t0);
      final b = r.request('c', NetMode.lte, 30, t0);
      expect(b.reqId, greaterThan(a.reqId));
      expect(a.minutes, 30);
      expect(b.minutes, 0);
    });
  });
}
