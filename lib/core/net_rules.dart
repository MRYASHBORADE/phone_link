/// Pure network heuristics (testable without a phone).
library;

/// Does this interface look like the phone's own hotspot?
///
/// Android names the hotspot interface differently per vendor (ap0, swlan0,
/// wlan1, softap0...). The phone hosting the hotspot usually owns the `.1`
/// address of the hotspot subnet. Verify on your phone in the Logs screen
/// (NET lines list every interface).
bool looksLikeHotspot(String name, String address) {
  final n = name.toLowerCase();
  if (RegExp(r'^(ap|swlan|softap|wigig)\d*$').hasMatch(n)) return true;
  if (RegExp(r'^wlan[1-9]$').hasMatch(n)) return true;
  if (n.startsWith('wlan') && address.endsWith('.1')) return true;
  return false;
}

/// Wi-Fi style interface (used by the photo phone to find its own address).
bool looksLikeWifi(String name) {
  final n = name.toLowerCase();
  return n.startsWith('wlan') ||
      n.startsWith('swlan') ||
      n.startsWith('ap') ||
      n.startsWith('softap');
}

/// Addresses the photo phone sends heartbeats to: the host address learned
/// from the last ACK, the usual gateway (.1) and the subnet broadcast (.255)
/// of every Wi-Fi address it has. Assumes a /24 hotspot subnet, which is what
/// Android hotspots use in practice.
List<String> heartbeatTargets(List<String> wifiAddresses, String? knownHost) {
  final out = <String>{};
  if (knownHost != null && knownHost.isNotEmpty) out.add(knownHost);
  for (final a in wifiAddresses) {
    final p = a.split('.');
    if (p.length != 4) continue;
    final prefix = '${p[0]}.${p[1]}.${p[2]}';
    out.add('$prefix.1');
    out.add('$prefix.255');
  }
  return out.toList();
}
