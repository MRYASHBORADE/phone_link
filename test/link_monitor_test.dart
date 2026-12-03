import 'package:flutter_test/flutter_test.dart';
import 'package:phone_link/core/link_monitor.dart';

void main() {
  const settings = MonitorSettings(
    interval: Duration(seconds: 3),
    missLimit: 5, // lost after 15 s, warning after 6 s
    escalate: Duration(seconds: 10),
    ring: Duration(seconds: 120),
    retry: Duration(minutes: 5),
  );
  final t0 = DateTime(2026, 11, 17, 10);
  DateTime at(int s) => t0.add(Duration(seconds: s));

  late LinkMonitor m;
  setUp(() => m = LinkMonitor(settings));

  test('never armed: searching, no alarm (no startup false alarm)', () {
    final s = m.tick(at(600));
    expect(s.state, LinkState.searching);
    expect(s.phase, AlarmPhase.none);
  });

  test('connected, then warning, then lost', () {
    m.peerSeen(at(0));
    expect(m.tick(at(2)).state, LinkState.connected);
    expect(m.tick(at(7)).state, LinkState.warning);
    expect(m.tick(at(7)).phase, AlarmPhase.none);
    expect(m.tick(at(15)).state, LinkState.lost);
  });

  test('full alarm cycle: vibrate, ring, auto-silence, ring again', () {
    m.peerSeen(at(0));
    expect(m.tick(at(15)).phase, AlarmPhase.vibrating);
    expect(m.tick(at(20)).phase, AlarmPhase.vibrating);
    expect(m.tick(at(25)).phase, AlarmPhase.ringing);
    expect(m.tick(at(100)).phase, AlarmPhase.ringing);
    expect(m.tick(at(145)).phase, AlarmPhase.resting);
    expect(m.tick(at(300)).phase, AlarmPhase.resting);
    expect(m.tick(at(445)).phase, AlarmPhase.ringing);
  });

  test('recovery clears the alarm', () {
    m.peerSeen(at(0));
    m.tick(at(15));
    m.tick(at(25));
    m.peerSeen(at(30));
    final s = m.tick(at(30));
    expect(s.state, LinkState.connected);
    expect(s.phase, AlarmPhase.none);
    expect(s.lostSince, isNull);
  });

  test('stop silences until the link recovers', () {
    m.peerSeen(at(0));
    m.tick(at(15));
    m.tick(at(25));
    m.acknowledge(at(26));
    expect(m.tick(at(27)).phase, AlarmPhase.acknowledged);
    expect(m.tick(at(1000)).phase, AlarmPhase.acknowledged);
    m.peerSeen(at(1001));
    expect(m.tick(at(1001)).phase, AlarmPhase.none);
    // A new loss alarms again.
    expect(m.tick(at(1016)).phase, AlarmPhase.vibrating);
  });

  test('acknowledge with no alarm does nothing', () {
    m.peerSeen(at(0));
    m.acknowledge(at(1));
    expect(m.tick(at(2)).phase, AlarmPhase.none);
  });

  test('snooze stops the alarm, and it returns after the snooze', () {
    m.peerSeen(at(0));
    m.tick(at(15));
    m.tick(at(25));
    m.pause(at(25 + 1800), at(25));
    final s = m.tick(at(26));
    expect(s.state, LinkState.paused);
    expect(s.phase, AlarmPhase.none);
    final after = m.tick(at(25 + 1801));
    expect(after.state, LinkState.lost);
    expect(after.phase, AlarmPhase.vibrating);
  });

  test('resume ends a snooze early', () {
    m.peerSeen(at(0));
    m.pause(at(3600), at(1));
    expect(m.tick(at(20)).state, LinkState.paused);
    m.resume(at(21));
    expect(m.tick(at(22)).state, LinkState.lost);
  });

  test('zero escalation rings immediately', () {
    m = LinkMonitor(const MonitorSettings(escalate: Duration.zero));
    m.peerSeen(at(0));
    expect(m.tick(at(15)).phase, AlarmPhase.ringing);
  });

  test('hotspot off on the host suppresses the alarm', () {
    m.peerSeen(at(0));
    m.hotspotOff = true;
    final s = m.tick(at(60));
    expect(s.state, LinkState.hotspotOff);
    expect(s.phase, AlarmPhase.none);
  });

  test('quiet hours suppress the alarm', () {
    m.peerSeen(at(0));
    m.quietNow = true;
    expect(m.tick(at(60)).state, LinkState.quiet);
    expect(m.tick(at(60)).phase, AlarmPhase.none);
  });

  test('restore re-arms after a service restart', () {
    m.restore(at(0));
    expect(m.tick(at(20)).state, LinkState.lost);
  });

  test('restore gives the peer a full window before alarming', () {
    m.restore(at(0));
    // Right after the restart: no instant alarm.
    expect(m.tick(at(1)).phase, AlarmPhase.none);
    // Peer answers within the window: linked, never alarmed.
    m.peerSeen(at(2));
    final s = m.tick(at(3));
    expect(s.state, LinkState.connected);
    expect(s.phase, AlarmPhase.none);
  });

  test('disarm returns to searching', () {
    m.peerSeen(at(0));
    m.disarm();
    expect(m.tick(at(60)).state, LinkState.searching);
  });

  group('shared snooze (last writer wins)', () {
    test('newer remote pause is adopted', () {
      final until = at(1800).millisecondsSinceEpoch;
      expect(m.mergeRemotePause(until, at(5).millisecondsSinceEpoch), isTrue);
      expect(m.pausedUntil, at(1800));
    });

    test('older remote pause is ignored', () {
      m.pause(at(600), at(10));
      expect(
        m.mergeRemotePause(
            at(1800).millisecondsSinceEpoch, at(5).millisecondsSinceEpoch),
        isFalse,
      );
      expect(m.pausedUntil, at(600));
    });

    test('newer remote resume clears our pause', () {
      m.pause(at(600), at(10));
      expect(m.mergeRemotePause(0, at(20).millisecondsSinceEpoch), isTrue);
      expect(m.pausedUntil, isNull);
    });
  });
}
