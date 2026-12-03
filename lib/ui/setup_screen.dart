import 'package:call_watch/call_watch.dart';
import 'package:flutter/material.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:media_link/media_link.dart';
import 'package:net_control/net_control.dart';

import '../core/config.dart';
import '../service/service_control.dart';
import 'app_state.dart';

/// One step of the Xiaomi hardening checklist.
class SetupItem {
  const SetupItem({
    required this.key,
    required this.title,
    required this.howTo,
    this.settingKey,
    this.hostOnly = false,
    this.clientOnly = false,
  });

  final String key;
  final String title;
  final String howTo;

  /// Key understood by MainActivity.openSetting (null = no button).
  final String? settingKey;
  final bool hostOnly;
  final bool clientOnly;

  bool appliesTo(AppConfig c) =>
      !(hostOnly && !c.isHost) && !(clientOnly && !c.isClient);
}

/// Steps that can't be read back from the system, so the user ticks them.
const List<SetupItem> manualSetupItems = [
  SetupItem(
    key: 'autostart',
    title: 'Autostart: ON',
    howTo: 'Lets the service come back after a reboot or a kill.',
    settingKey: 'autostart',
  ),
  SetupItem(
    key: 'battery_saver',
    title: 'Battery saver: No restrictions',
    howTo: 'App info > Battery saver > No restrictions.',
    settingKey: 'battery',
  ),
  SetupItem(
    key: 'lock_recents',
    title: 'Lock the app in Recents',
    howTo: 'Open Recents, long-press the Phone Link card, tap the lock icon. '
        '"Clear all" then leaves it alone.',
  ),
  SetupItem(
    key: 'lock_screen',
    title: 'Show on Lock screen + Pop-ups in background',
    howTo: 'App info > Other permissions: allow "Show on Lock screen" and '
        '"Display pop-up windows while running in the background".',
    settingKey: 'otherPerms',
  ),
  SetupItem(
    key: 'notif_channels',
    title: 'Alarm notifications allowed',
    howTo: 'Notifications: keep "Phone left behind alarm" ON with sound, '
        'pop-up and lock screen allowed.',
    settingKey: 'notifications',
  ),
  SetupItem(
    key: 'hotspot_settings',
    title: 'Hotspot: never turn off automatically, 2.4 GHz',
    howTo: 'Hotspot settings: disable "Turn off hotspot automatically" '
        '(when no devices are connected), set AP band to 2.4 GHz for range.',
    settingKey: 'hotspot',
    hostOnly: true,
  ),
  SetupItem(
    key: 'wifi_autojoin',
    title: 'Prefer the hotspot over other Wi-Fi',
    howTo: 'On college/home Wi-Fi this phone may leave the hotspot and ring. '
        'Turn off auto-connect for other saved networks you pass in the day.',
    settingKey: 'wifi',
    clientOnly: true,
  ),
];

/// Keys of everything counted on the checklist badge for this role.
List<String> setupItemKeysFor(AppConfig c) => <String>[
      'notif_perm',
      'battery_opt',
      'alarm_volume',
      if (c.isHost && c.callAlerts) 'call_perm',
      if (c.isClient && c.photoSync) 'photo_perm',
      if (c.isHost && c.netControl) 'shizuku',
      ...manualSetupItems.where((i) => i.appliesTo(c)).map((i) => i.key),
    ];

class SetupScreen extends StatefulWidget {
  const SetupScreen({super.key});

  @override
  State<SetupScreen> createState() => _SetupScreenState();
}

class _SetupScreenState extends State<SetupScreen> with WidgetsBindingObserver {
  bool? _notifOk;
  bool? _batteryOk;
  (int, int)? _volume;
  bool? _callPermOk;
  bool? _photoPermOk;
  String? _shizuku;

  String get _shizukuHelp => switch (_shizuku) {
        'ok' => 'Ready. The photo phone can switch 5G only / 5G + 4G / '
            '4G only.',
        'noperm' => 'Shizuku is running. Tap Allow, then "Allow all the '
            'time".',
        'off' => 'Shizuku is installed but stopped (it stops at every '
            'reboot). Wireless debugging needs this phone on Wi-Fi: turn the '
            'hotspot off, join any Wi-Fi, open Shizuku > Start, then turn '
            'the hotspot back on. It keeps running until the next reboot.',
        'missing' => 'Install Shizuku (Play Store), open it and pair with '
            'Wireless debugging once. Needed to change the network mode.',
        'old' => 'Update Shizuku from the Play Store.',
        _ => 'Checking...',
      };
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _refreshAuto();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Coming back from a settings screen: re-check what we can.
    if (state == AppLifecycleState.resumed) _refreshAuto();
  }

  Future<void> _refreshAuto() async {
    final notif = await FlutterForegroundTask.checkNotificationPermission() ==
        NotificationPermission.granted;
    final battery = await FlutterForegroundTask.isIgnoringBatteryOptimizations;
    final vol = await NativeBridge.alarmVolume();
    final callPerm = (await CallWatch.permissions()).all;
    final photoPerm = await MediaLink.canReadMedia();
    final shizuku = (await NetControl.status()).shizuku;
    if (!mounted) return;
    setState(() {
      _notifOk = notif;
      _batteryOk = battery;
      _volume = vol;
      _callPermOk = callPerm;
      _photoPermOk = photoPerm;
      _shizuku = shizuku;
    });
    // Mirror auto checks into the saved list so the home badge is right.
    final c = AppState.config.value;
    final done = c.setupDone.toSet();
    void mark(String k, bool ok) => ok ? done.add(k) : done.remove(k);
    mark('notif_perm', notif);
    mark('battery_opt', battery);
    mark('alarm_volume', vol != null && vol.$1 >= vol.$2);
    mark('call_perm', callPerm);
    mark('photo_perm', photoPerm);
    mark('shizuku', shizuku == 'ok');
    if (done.length != c.setupDone.length ||
        !done.containsAll(c.setupDone)) {
      await AppState.save(c.copyWith(setupDone: done.toList()));
    }
  }

  Future<void> _open(String key) async {
    final ok = await NativeBridge.openSetting(key);
    if (!ok && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Could not open that screen. Use App info instead.'),
        ),
      );
    }
  }

  Widget _autoTile({
    required String title,
    required String subtitle,
    required bool? ok,
    required String button,
    required VoidCallback onPressed,
  }) {
    return Card(
      elevation: 0,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
        child: Row(
          children: [
            Icon(
              ok == true ? Icons.check_circle : Icons.error_outline,
              color: ok == true ? const Color(0xFF2E7D32) : Colors.orange,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: Theme.of(context).textTheme.titleSmall),
                  const SizedBox(height: 2),
                  Text(subtitle),
                ],
              ),
            ),
            if (ok != true)
              TextButton(onPressed: onPressed, child: Text(button)),
          ],
        ),
      ),
    );
  }

  Widget _manualTile(SetupItem item, AppConfig cfg) {
    final done = cfg.setupDone.contains(item.key);
    return Card(
      elevation: 0,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(4, 8, 16, 8),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Checkbox(
              value: done,
              onChanged: (v) => AppState.toggleSetupItem(item.key, v ?? false),
            ),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.only(top: 10),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      item.title,
                      style: Theme.of(context).textTheme.titleSmall,
                    ),
                    const SizedBox(height: 2),
                    Text(item.howTo),
                    if (item.settingKey != null)
                      Align(
                        alignment: Alignment.centerLeft,
                        child: TextButton.icon(
                          style: TextButton.styleFrom(
                            padding: EdgeInsets.zero,
                          ),
                          icon: const Icon(Icons.open_in_new, size: 18),
                          label: const Text('Open settings'),
                          onPressed: () => _open(item.settingKey!),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<AppConfig>(
      valueListenable: AppState.config,
      builder: (context, cfg, _) {
        final vol = _volume;
        final volText = vol == null
            ? 'Could not read the alarm volume.'
            : 'Alarm volume ${vol.$1}/${vol.$2}. The alarm uses this volume.';
        return Scaffold(
          appBar: AppBar(title: const Text('Phone setup')),
          body: SafeArea(
            child: ListView(
              padding: const EdgeInsets.all(12),
              children: [
                const Padding(
                  padding: EdgeInsets.fromLTRB(4, 4, 4, 12),
                  child: Text(
                    'Do every step on BOTH phones. MIUI and HyperOS kill '
                    'background apps; these settings are what keep the '
                    'link alive.',
                  ),
                ),
                _autoTile(
                  title: 'Notifications allowed',
                  subtitle: 'Needed for the alarm and the status bar icon.',
                  ok: _notifOk,
                  button: 'Allow',
                  onPressed: () async {
                    await FlutterForegroundTask.requestNotificationPermission();
                    await _refreshAuto();
                  },
                ),
                _autoTile(
                  title: 'Battery optimization off',
                  subtitle: 'Android will not pause the app to save battery.',
                  ok: _batteryOk,
                  button: 'Allow',
                  onPressed: () async {
                    await FlutterForegroundTask
                        .requestIgnoreBatteryOptimization();
                    await _refreshAuto();
                  },
                ),
                _autoTile(
                  title: 'Alarm volume at max',
                  subtitle: volText,
                  ok: vol != null && vol.$1 >= vol.$2,
                  button: 'Set max',
                  onPressed: () async {
                    await NativeBridge.setAlarmVolumeMax();
                    await _refreshAuto();
                  },
                ),
                if (cfg.isHost && cfg.callAlerts)
                  _autoTile(
                    title: 'Call alerts: phone permissions',
                    subtitle: 'Lets the photo phone ring for your calls and '
                        'show who is calling, and answer or text back from '
                        'there. Allow Phone, Call logs, Contacts and SMS. '
                        'If MIUI keeps refusing: App info > '
                        'Permissions.',
                    ok: _callPermOk,
                    button: 'Allow',
                    onPressed: () async {
                      final ok = await NativeBridge.requestCallPermissions();
                      if (!ok) await NativeBridge.openSetting('app');
                      await _refreshAuto();
                    },
                  ),
                if (cfg.isClient && cfg.photoSync)
                  _autoTile(
                    title: 'Photo sync: photos permission',
                    subtitle: 'Lets new camera photos and videos be copied to '
                        'the calling phone. Allow "Photos and videos" '
                        '(all, not "selected").',
                    ok: _photoPermOk,
                    button: 'Allow',
                    onPressed: () async {
                      final ok = await NativeBridge.requestMediaPermissions();
                      if (!ok) await NativeBridge.openSetting('app');
                      await _refreshAuto();
                    },
                  ),
                if (cfg.isHost && cfg.netControl)
                  _autoTile(
                    title: 'Network mode: Shizuku',
                    subtitle: _shizukuHelp,
                    ok: _shizuku == 'ok',
                    button: _shizuku == 'noperm'
                        ? 'Allow'
                        : _shizuku == 'missing'
                            ? 'Install'
                            : 'Open',
                    onPressed: () async {
                      if (_shizuku == 'noperm') {
                        await NetControl.requestPermission();
                      } else {
                        await NetControl.openShizuku();
                      }
                      await _refreshAuto();
                    },
                  ),
                for (final item in manualSetupItems)
                  if (item.appliesTo(cfg)) _manualTile(item, cfg),
                const SizedBox(height: 12),
                OutlinedButton.icon(
                  icon: const Icon(Icons.volume_up),
                  label: const Text('Test the alarm (5 seconds)'),
                  onPressed: () async {
                    if (!await ServiceControl.isRunning) {
                      if (!context.mounted) return;
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(
                          content: Text('Start protection first.'),
                        ),
                      );
                      return;
                    }
                    ServiceControl.send(
                      <String, Object?>{'cmd': 'testAlarm'},
                    );
                  },
                ),
                if (cfg.isClient && cfg.callAlerts) ...[
                  const SizedBox(height: 8),
                  OutlinedButton.icon(
                    icon: const Icon(Icons.ring_volume),
                    label: const Text('Test the call ringtone (5 seconds)'),
                    onPressed: () async {
                      if (!await ServiceControl.isRunning) {
                        if (!context.mounted) return;
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(
                            content: Text('Start protection first.'),
                          ),
                        );
                        return;
                      }
                      ServiceControl.send(
                        <String, Object?>{'cmd': 'testCall'},
                      );
                    },
                  ),
                ],
                const SizedBox(height: 8),
                const Padding(
                  padding: EdgeInsets.all(4),
                  child: Text(
                    'Tip: put the phone on silent and run the test. It should '
                    'still ring. Then lock the screen and test again.',
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
