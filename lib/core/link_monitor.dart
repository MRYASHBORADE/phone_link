/// Pure Dart link state machine. No Flutter, no I/O, so it can be unit tested.
///
/// Feed it `peerSeen()` whenever a valid packet arrives from the other phone
/// and call `tick()` regularly. It decides the link state and the alarm phase.
library;

enum LinkState {
  /// Never connected in this session, so no alarm (prevents startup alarms).
  searching,
  connected,

  /// A few heartbeats missed. No alarm yet.
  warning,

  /// Peer gone for longer than interval x missLimit. Alarm runs.
  lost,

  /// User snoozed. No alarm until the pause ends.
  paused,

  /// Inside quiet hours. No alarm.
  quiet,

  /// Host only: the hotspot is off, so "peer lost" is expected.
  hotspotOff,
}

enum AlarmPhase {
  none,

  /// First seconds of a loss: vibration only.
  vibrating,

  /// Loud alarm on the alarm stream.
  ringing,

  /// Auto-silenced after ringing too long. Rings again after `retry`.
  resting,

  /// User pressed Stop. Silent until the link recovers.
  acknowledged,
}

class MonitorSettings {
  const MonitorSettings({
    this.interval = const Duration(seconds: 3),
    this.missLimit = 5,
    this.escalate = const Duration(seconds: 10),
    this.ring = const Duration(minutes: 2),
    this.retry = const Duration(minutes: 5),
  });

  /// Expected time between heartbeats.
  final Duration interval;

  /// Missed heartbeats before the link counts as lost.
  final int missLimit;

  /// Vibrate-only time before the sound starts. Zero rings immediately.
  final Duration escalate;

  /// How long one ring lasts before auto-silence. Zero rings until stopped.
  final Duration ring;

  /// Silence between rings while still lost.
  final Duration retry;

  Duration get lostAfter => interval * missLimit;

  Duration get warnAfter {
    final w = interval * 2;
    return w < lostAfter ? w : lostAfter;
  }
}

class MonitorSnapshot {
  const MonitorSnapshot({
    required this.state,
    required this.phase,
    this.sinceSeen,
    this.pausedUntil,
    this.lostSince,
  });

  final LinkState state;
  final AlarmPhase phase;
  final Duration? sinceSeen;
  final DateTime? pausedUntil;
  final DateTime? lostSince;
}

class LinkMonitor {
  LinkMonitor(this.settings);

  MonitorSettings settings;

  DateTime? lastSeen;
  bool armed = false;

  /// Pause is a last-writer-wins register so both phones can share it.
  DateTime? pausedUntil;
  int pauseSetAtMs = 0;

  bool hotspotOff = false;
  bool quietNow = false;

  AlarmPhase _phase = AlarmPhase.none;
  DateTime? _phaseStart;
  DateTime? _lostSince;

  AlarmPhase get phase => _phase;

  /// Re-arm after a service restart (the peer was seen shortly before it).
  ///
  /// The clock starts at the restart, not at the saved last-seen time: the
  /// saved time is up to 30 s stale and the restart itself takes seconds, so
  /// counting from it alarmed instantly on every restart, before the peer had
  /// a chance to answer. If the peer stays silent, it still alarms after the
  /// normal `lostAfter` window.
  void restore(DateTime now) {
    lastSeen = now;
    armed = true;
  }

  void peerSeen(DateTime now) {
    lastSeen = now;
    armed = true;
  }

  void disarm() {
    armed = false;
    lastSeen = null;
    _clearAlarm();
  }

  void pause(DateTime until, DateTime now) {
    pausedUntil = until;
    pauseSetAtMs = now.millisecondsSinceEpoch;
    _clearAlarm();
  }

  void resume(DateTime now) {
    pausedUntil = null;
    pauseSetAtMs = now.millisecondsSinceEpoch;
  }

  /// Adopt the other phone's pause if it was set more recently than ours.
  /// Returns true if anything changed.
  bool mergeRemotePause(int untilMs, int setAtMs) {
    if (setAtMs <= pauseSetAtMs) return false;
    pauseSetAtMs = setAtMs;
    pausedUntil =
        untilMs > 0 ? DateTime.fromMillisecondsSinceEpoch(untilMs) : null;
    if (pausedUntil != null) _clearAlarm();
    return true;
  }

  /// User pressed Stop: silence until the link comes back.
  void acknowledge(DateTime now) {
    if (_phase == AlarmPhase.none) return;
    _phase = AlarmPhase.acknowledged;
    _phaseStart = now;
  }

  MonitorSnapshot tick(DateTime now) {
    final until = pausedUntil;
    if (until != null && !now.isBefore(until)) {
      pausedUntil = null;
    }

    final seen = lastSeen;
    final since = seen == null ? null : now.difference(seen);

    LinkState raw;
    if (!armed || since == null) {
      raw = LinkState.searching;
    } else if (since >= settings.lostAfter) {
      raw = LinkState.lost;
    } else if (since >= settings.warnAfter) {
      raw = LinkState.warning;
    } else {
      raw = LinkState.connected;
    }

    var state = raw;
    final linkDown = raw == LinkState.lost || raw == LinkState.warning;
    if (linkDown && hotspotOff) {
      state = LinkState.hotspotOff;
    } else if (raw != LinkState.connected && pausedUntil != null) {
      state = LinkState.paused;
    } else if (raw != LinkState.connected && quietNow) {
      state = LinkState.quiet;
    } else if (raw == LinkState.connected && pausedUntil != null) {
      // Linked while paused: show paused so the user sees it is still active.
      state = LinkState.paused;
    }

    if (state != LinkState.lost) {
      _clearAlarm();
    } else {
      _lostSince ??= now;
      _advance(now);
    }

    return MonitorSnapshot(
      state: state,
      phase: _phase,
      sinceSeen: since,
      pausedUntil: pausedUntil,
      lostSince: _lostSince,
    );
  }

  void _advance(DateTime now) {
    final start = _phaseStart ?? now;
    final elapsed = now.difference(start);
    switch (_phase) {
      case AlarmPhase.none:
        _setPhase(
          settings.escalate > Duration.zero
              ? AlarmPhase.vibrating
              : AlarmPhase.ringing,
          now,
        );
      case AlarmPhase.vibrating:
        if (elapsed >= settings.escalate) _setPhase(AlarmPhase.ringing, now);
      case AlarmPhase.ringing:
        if (settings.ring > Duration.zero && elapsed >= settings.ring) {
          _setPhase(AlarmPhase.resting, now);
        }
      case AlarmPhase.resting:
        if (elapsed >= settings.retry) _setPhase(AlarmPhase.ringing, now);
      case AlarmPhase.acknowledged:
        break;
    }
  }

  void _setPhase(AlarmPhase p, DateTime now) {
    _phase = p;
    _phaseStart = now;
  }

  void _clearAlarm() {
    _phase = AlarmPhase.none;
    _phaseStart = null;
    _lostSince = null;
  }
}
