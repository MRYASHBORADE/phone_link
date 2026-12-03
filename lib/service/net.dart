import 'dart:io';

import '../core/net_rules.dart';

class NetSnapshot {
  const NetSnapshot({
    required this.wifiAddresses,
    required this.hotspotLikely,
    required this.summary,
  });

  final List<String> wifiAddresses;
  final bool hotspotLikely;

  /// e.g. "wlan0=192.168.12.34, rmnet_data0=10.1.2.3"
  final String summary;
}

Future<NetSnapshot> readNetwork() async {
  final wifi = <String>[];
  final parts = <String>[];
  var hotspot = false;
  try {
    final ifs = await NetworkInterface.list(
      type: InternetAddressType.IPv4,
      includeLoopback: false,
    );
    for (final i in ifs) {
      for (final a in i.addresses) {
        parts.add('${i.name}=${a.address}');
        if (looksLikeWifi(i.name)) wifi.add(a.address);
        if (looksLikeHotspot(i.name, a.address)) hotspot = true;
      }
    }
  } catch (_) {
    // No network info: treat as no Wi-Fi.
  }
  parts.sort();
  return NetSnapshot(
    wifiAddresses: wifi,
    hotspotLikely: hotspot,
    summary: parts.isEmpty ? 'no network' : parts.join(', '),
  );
}
