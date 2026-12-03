import 'package:flutter_test/flutter_test.dart';
import 'package:phone_link/core/config.dart';
import 'package:phone_link/core/log_stats.dart';
import 'package:phone_link/core/net_rules.dart';

void main() {
  group('config', () {
    test('json round trip keeps values', () {
      final c = AppConfig.initial().copyWith(
        role: 'client',
        pairingCode: 'yash2026',
        intervalSec: 4,
        setupDone: ['autostart'],
      );
      final back = AppConfig.fromJson(
          Map<String, dynamic>.from(c.toJson()));
      expect(back.role, 'client');
      expect(back.pairingCode, 'yash2026');
      expect(back.intervalSec, 4);
      expect(back.deviceId, c.deviceId);
      expect(back.setupDone, ['autostart']);
      expect(back.isConfigured, isTrue);
    });

    test('pairing code rules', () {
      expect(AppConfig.validPairingCode('abc'), isFalse);
      expect(AppConfig.validPairingCode('abcd'), isTrue);
      expect(AppConfig.validPairingCode('ab|cd'), isFalse);
      expect(AppConfig.validPairingCode('a' * 17), isFalse);
    });

    test('quiet hours across midnight', () {
      final c = AppConfig.initial().copyWith(
        quietEnabled: true,
        quietStartMin: 23 * 60,
        quietEndMin: 7 * 60,
      );
      expect(c.inQuietHours(DateTime(2026, 1, 1, 23, 30)), isTrue);
      expect(c.inQuietHours(DateTime(2026, 1, 1, 3)), isTrue);
      expect(c.inQuietHours(DateTime(2026, 1, 1, 7)), isFalse);
      expect(c.inQuietHours(DateTime(2026, 1, 1, 12)), isFalse);
    });

    test('quiet hours off', () {
      expect(AppConfig.initial().inQuietHours(DateTime(2026, 1, 1, 2)),
          isFalse);
    });
  });

  group('network rules', () {
    test('hotspot interface detection', () {
      expect(looksLikeHotspot('ap0', '192.168.5.1'), isTrue);
      expect(looksLikeHotspot('swlan0', '10.0.0.7'), isTrue);
      expect(looksLikeHotspot('wlan1', '192.168.5.1'), isTrue);
      expect(looksLikeHotspot('wlan0', '192.168.43.1'), isTrue);
      expect(looksLikeHotspot('wlan0', '192.168.1.105'), isFalse);
      expect(looksLikeHotspot('rmnet_data0', '10.1.2.1'), isFalse);
    });

    test('heartbeat targets', () {
      final t = heartbeatTargets(['192.168.5.23'], '192.168.5.1');
      expect(t, containsAll(['192.168.5.1', '192.168.5.255']));
      expect(t.length, 2);
      expect(heartbeatTargets([], null), isEmpty);
    });
  });

  test('log stats', () {
    final s = LogStats.parse([
      '2026-11-17T09:00:00.000 START starter=developer role=host id=a',
      '2026-11-17T10:00:00.000 LOST after=15s',
      '2026-11-17T10:00:25.000 RING',
      '2026-11-17T10:01:00.000 STOP_BY_USER',
      '2026-11-17T10:02:00.000 RECOVERED after=120s',
      '2026-11-17T11:00:00.000 START starter=system role=host id=a',
      'garbage',
    ]);
    expect(s.serviceStarts, 2);
    expect(s.systemStarts, 1);
    expect(s.losses, 1);
    expect(s.rings, 1);
    expect(s.userStops, 1);
    expect(s.recoveries, 1);
    expect(s.longestLoss, const Duration(seconds: 120));
  });
}
