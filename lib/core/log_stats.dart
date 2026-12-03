/// Summary of the event log, used for the Day 13 real-world test numbers.
class LogStats {
  int serviceStarts = 0;
  int systemStarts = 0;
  int losses = 0;
  int recoveries = 0;
  int rings = 0;
  int autoSilenced = 0;
  int userStops = 0;
  int snoozes = 0;
  int errors = 0;
  Duration longestLoss = Duration.zero;
  DateTime? firstEntry;
  DateTime? lastEntry;

  /// Lines look like: `2026-11-17T10:00:00.000 LOST after=15s`
  static LogStats parse(Iterable<String> lines) {
    final s = LogStats();
    for (final line in lines) {
      final sp = line.indexOf(' ');
      if (sp <= 0) continue;
      final ts = DateTime.tryParse(line.substring(0, sp));
      if (ts != null) {
        s.firstEntry ??= ts;
        s.lastEntry = ts;
      }
      final msg = line.substring(sp + 1);
      if (msg.startsWith('START')) {
        s.serviceStarts++;
        if (msg.contains('starter=system')) s.systemStarts++;
      } else if (msg.startsWith('LOST')) {
        s.losses++;
      } else if (msg.startsWith('RECOVERED')) {
        s.recoveries++;
        final m = RegExp(r'after=(\d+)s').firstMatch(msg);
        final secs = m == null ? null : int.tryParse(m.group(1)!);
        if (secs != null && secs > s.longestLoss.inSeconds) {
          s.longestLoss = Duration(seconds: secs);
        }
      } else if (msg.startsWith('RING')) {
        s.rings++;
      } else if (msg.startsWith('AUTO_SILENCE')) {
        s.autoSilenced++;
      } else if (msg.startsWith('STOP_BY_USER')) {
        s.userStops++;
      } else if (msg.startsWith('SNOOZE')) {
        s.snoozes++;
      } else if (msg.contains('ERROR') || msg.contains('FAIL')) {
        s.errors++;
      }
    }
    return s;
  }
}
