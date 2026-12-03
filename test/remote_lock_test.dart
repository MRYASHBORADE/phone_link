import 'package:flutter_test/flutter_test.dart';
import 'package:phone_link/core/remote_lock.dart';

void main() {
  const code = 'abc123';

  test('lock and result packets round-trip', () {
    const l = LockPacket.lock(deviceId: 'd1', reqId: 42);
    final dl = LockPacket.decode(l.encode(code), code)!;
    expect(dl.type, LockPacketType.lock);
    expect(dl.deviceId, 'd1');
    expect(dl.reqId, 42);

    const r = LockPacket.result(deviceId: 'd2', reqId: 42, result: 'noaccess');
    final dr = LockPacket.decode(r.encode(code), code)!;
    expect(dr.type, LockPacketType.result);
    expect(dr.result, 'noaccess');
  });

  test('wrong code, junk and other packets are rejected', () {
    const l = LockPacket.lock(deviceId: 'd1', reqId: 42);
    expect(LockPacket.decode(l.encode(code), 'other'), isNull);
    expect(LockPacket.decode('PL1|LOCK|abc123|d1|x|lock|0', code), isNull);
    expect(LockPacket.decode('PL1|LOCKR|abc123|d1|5|maybe|0', code), isNull);
    expect(LockPacket.decode('PL1|HB|abc123|d1|5|0|0', code), isNull);
    expect(LockPacket.decode('PL1|LOCK|abc123|d1|0|lock|0', code), isNull);
  });

  test('requester repeats until answered', () {
    final r = LockRequester();
    final t0 = DateTime(2026, 12, 2, 20);
    r.request(t0);
    final p1 = r.due('me', t0)!;
    expect(r.due('me', t0.add(const Duration(milliseconds: 300))), isNull);
    final p2 = r.due('me', t0.add(const Duration(seconds: 1)))!;
    expect(p2.reqId, p1.reqId);

    // An answer to an older request is ignored.
    expect(
      r.answered(
        LockPacket.result(deviceId: 'x', reqId: p1.reqId - 1, result: 'ok'),
        t0,
      ),
      isFalse,
    );
    expect(
      r.answered(
        LockPacket.result(deviceId: 'x', reqId: p1.reqId, result: 'ok'),
        t0.add(const Duration(seconds: 1)),
      ),
      isTrue,
    );
    expect(r.state, 'ok');
    expect(r.due('me', t0.add(const Duration(seconds: 2))), isNull);
  });

  test('shizuku command round-trips and keeps its action', () {
    const s = LockPacket.lock(
        deviceId: 'd1', reqId: 7, action: RemoteAction.shizuku);
    final d = LockPacket.decode(s.encode(code), code)!;
    expect(d.action, RemoteAction.shizuku);
    expect(LockPacket.decode('PL1|LOCK|abc123|d1|7|reboot|0', code), isNull);

    final r = LockRequester(
        action: RemoteAction.shizuku, giveUpAfter: const Duration(seconds: 45));
    final t0 = DateTime(2026, 12, 2, 20);
    r.request(t0);
    expect(r.due('me', t0)!.action, RemoteAction.shizuku);
    // Still waiting at 30 s (the calling phone may wait for a tap).
    expect(r.due('me', t0.add(const Duration(seconds: 30))), isNotNull);
    expect(r.state, 'sending');
    for (final res in ['noport', 'noauth', 'missing', 'nothost']) {
      final p = LockPacket.result(deviceId: 'x', reqId: 1, result: res);
      expect(LockPacket.decode(p.encode(code), code)!.result, res);
    }
  });

  test('requester gives up without an answer', () {
    final r = LockRequester();
    final t0 = DateTime(2026, 12, 2, 20);
    r.request(t0);
    r.due('me', t0);
    expect(r.due('me', t0.add(const Duration(seconds: 11))), isNull);
    expect(r.state, 'noreply');
  });

  test('a new request gets a higher id even in the same millisecond', () {
    final r = LockRequester();
    final t0 = DateTime(2026, 12, 2, 20);
    r.request(t0);
    final a = r.due('me', t0)!.reqId;
    r.request(t0);
    final b = r.due('me', t0)!.reqId;
    expect(b, greaterThan(a));
  });
}
