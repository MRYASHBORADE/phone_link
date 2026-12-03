import 'link_monitor.dart';

String roleLabel(String role) => switch (role) {
      'host' => 'Calling phone (hotspot)',
      'client' => 'Photo phone',
      _ => 'Not set',
    };

String peerLabel(String role) =>
    role == 'host' ? 'photo phone' : 'calling phone';

String stateLabel(LinkState s) => switch (s) {
      LinkState.searching => 'Waiting for the other phone',
      LinkState.connected => 'Linked',
      LinkState.warning => 'Signal weak...',
      LinkState.lost => 'Other phone left behind!',
      LinkState.paused => 'Paused',
      LinkState.quiet => 'Quiet hours',
      LinkState.hotspotOff => 'Hotspot is off',
    };

LinkState? parseState(Object? name) {
  for (final s in LinkState.values) {
    if (s.name == name) return s;
  }
  return null;
}

AlarmPhase parsePhase(Object? name) {
  for (final p in AlarmPhase.values) {
    if (p.name == name) return p;
  }
  return AlarmPhase.none;
}

String formatAgo(Duration d) {
  if (d.inSeconds < 60) return '${d.inSeconds}s ago';
  if (d.inMinutes < 60) return '${d.inMinutes} min ago';
  return '${d.inHours} h ${d.inMinutes % 60} min ago';
}

String formatClock(DateTime t) {
  final h = t.hour.toString().padLeft(2, '0');
  final m = t.minute.toString().padLeft(2, '0');
  return '$h:$m';
}
