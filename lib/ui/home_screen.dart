import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';

import '../core/battery.dart';
import '../core/config.dart';
import '../core/labels.dart';
import '../core/link_monitor.dart';
import '../core/net_mode.dart';
import '../core/remote_lock.dart';
import '../service/service_control.dart';
import 'package:net_control/net_control.dart';
import 'app_state.dart';
import 'logs_screen.dart';
import 'settings_screen.dart';
import 'setup_screen.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> with WidgetsBindingObserver {
  Map<String, Object?>? _status;
  bool _running = false;
  bool _busy = false;
  Timer? _poll;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    FlutterForegroundTask.addTaskDataCallback(_onTaskData);
    _refreshRunning();
    _poll =
        Timer.periodic(const Duration(seconds: 3), (_) => _refreshRunning());
  }

  @override
  void dispose() {
    _poll?.cancel();
    FlutterForegroundTask.removeTaskDataCallback(_onTaskData);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      // Back from Accessibility settings: re-check the lock service now.
      ServiceControl.send(<String, Object?>{'cmd': 'lockReadyCheck'});
      _refreshRunning();
    }
  }

  void _onTaskData(Object data) {
    if (data is Map && mounted) {
      setState(() {
        _status = Map<String, Object?>.from(data);
        _running = true;
      });
    }
  }

  Future<void> _refreshRunning() async {
    final running = await ServiceControl.isRunning;
    if (!mounted) return;
    setState(() {
      _running = running;
      if (!running) _status = null;
    });
    if (running) ServiceControl.send(<String, Object?>{'cmd': 'status'});
  }

  Future<void> _start() async {
    setState(() => _busy = true);
    final error = await ServiceControl.start();
    if (!mounted) return;
    setState(() => _busy = false);
    if (error != null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not start: $error')),
      );
    }
    await _refreshRunning();
  }

  Future<void> _stop() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Stop protection?'),
        content: const Text(
          'The other phone will think this one is gone and may ring.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Stop'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    await ServiceControl.stop();
    await _refreshRunning();
  }

  void _send(String cmd, [Map<String, Object?> extra = const {}]) {
    ServiceControl.send(<String, Object?>{'cmd': cmd, ...extra});
  }

  DateTime _tomorrowMorning() {
    final now = DateTime.now();
    var t = DateTime(now.year, now.month, now.day, 7);
    if (!t.isAfter(now)) t = t.add(const Duration(days: 1));
    return t;
  }

  Color _stateColor(LinkState? s) => switch (s) {
        LinkState.connected => const Color(0xFF2E7D32),
        LinkState.warning => const Color(0xFFF9A825),
        LinkState.lost => const Color(0xFFC62828),
        LinkState.hotspotOff => const Color(0xFFEF6C00),
        LinkState.paused || LinkState.quiet => const Color(0xFF5C6BC0),
        LinkState.searching => const Color(0xFF546E7A),
        null => const Color(0xFF757575),
      };

  IconData _stateIcon(LinkState? s) => switch (s) {
        LinkState.connected => Icons.link,
        LinkState.warning => Icons.network_check,
        LinkState.lost => Icons.notifications_active,
        LinkState.hotspotOff => Icons.wifi_tethering_off,
        LinkState.paused => Icons.pause_circle,
        LinkState.quiet => Icons.bedtime,
        LinkState.searching => Icons.wifi_find,
        null => Icons.power_settings_new,
      };

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<AppConfig>(
      valueListenable: AppState.config,
      builder: (context, cfg, _) => _buildScaffold(context, cfg),
    );
  }

  Widget _buildScaffold(BuildContext context, AppConfig cfg) {
    final st = _status;
    final state = _running ? parseState(st?['state']) : null;
    final phase = parsePhase(st?['phase']);
    final sinceMs = (st?['sinceMs'] as num?)?.toInt();
    final pausedMs = (st?['pausedUntil'] as num?)?.toInt();
    final call = st?['call'] is Map
        ? Map<String, Object?>.from(st!['call'] as Map)
        : null;
    final alarmActive = phase == AlarmPhase.vibrating ||
        phase == AlarmPhase.ringing ||
        phase == AlarmPhase.resting;

    final setupKeys = setupItemKeysFor(cfg);
    final setupDone = setupKeys.where(cfg.setupDone.contains).length;

    String detail;
    if (!_running) {
      detail = 'Tap Start to protect your phones.';
    } else if (st == null) {
      detail = 'Starting...';
    } else if (state == LinkState.searching) {
      detail = cfg.isClient
          ? 'Join the calling phone\'s hotspot.'
          : 'Waiting for the photo phone to connect.';
    } else if (sinceMs != null) {
      detail = 'Last signal ${formatAgo(Duration(milliseconds: sinceMs))}'
          ' · alarm after ${cfg.alarmAfterSec}s';
    } else {
      detail = '';
    }
    if (pausedMs != null) {
      detail = 'Paused until '
          '${formatClock(DateTime.fromMillisecondsSinceEpoch(pausedMs))}. '
          '$detail';
    }

    final color = _stateColor(state);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Phone Link'),
        actions: [
          IconButton(
            tooltip: 'Phone setup',
            icon: Badge(
              isLabelVisible: setupDone < setupKeys.length,
              child: const Icon(Icons.checklist),
            ),
            onPressed: () => _push(const SetupScreen()),
          ),
          IconButton(
            tooltip: 'Logs',
            icon: const Icon(Icons.receipt_long),
            onPressed: () => _push(const LogsScreen()),
          ),
          IconButton(
            tooltip: 'Settings',
            icon: const Icon(Icons.tune),
            onPressed: () => _push(const SettingsScreen()),
          ),
        ],
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            // ---- status card
            Card(
              elevation: 0,
              color: color,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(24),
              ),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 28, 20, 24),
                child: Column(
                  children: [
                    Icon(_stateIcon(state), size: 64, color: Colors.white),
                    const SizedBox(height: 12),
                    Text(
                      state == null
                          ? (_running ? 'Starting...' : 'Not running')
                          : stateLabel(state),
                      textAlign: TextAlign.center,
                      style: Theme.of(context)
                          .textTheme
                          .headlineSmall
                          ?.copyWith(color: Colors.white),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      detail,
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: Colors.white),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 16),

            // ---- incoming call (relayed from the calling phone)
            if (_running && call != null) ...[
              _callCard(cfg, call),
              const SizedBox(height: 16),
            ],

            // ---- alarm controls
            if (alarmActive) ...[
              FilledButton.icon(
                style: FilledButton.styleFrom(
                  backgroundColor: const Color(0xFFC62828),
                  foregroundColor: Colors.white,
                  minimumSize: const Size.fromHeight(64),
                ),
                icon: const Icon(Icons.alarm_off, size: 28),
                label: const Text('STOP ALARM', style: TextStyle(fontSize: 18)),
                onPressed: () => _send('stopAlarm'),
              ),
              const SizedBox(height: 16),
            ],

            // ---- start / stop
            if (!_running)
              FilledButton.icon(
                style: FilledButton.styleFrom(
                  minimumSize: const Size.fromHeight(56),
                ),
                icon: _busy
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.play_arrow),
                label: const Text('Start protection'),
                onPressed: _busy ? null : _start,
              )
            else
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size.fromHeight(48),
                ),
                icon: const Icon(Icons.stop),
                label: const Text('Stop protection'),
                onPressed: _stop,
              ),

            // ---- snooze
            if (_running) ...[
              const SizedBox(height: 20),
              Text(
                'Leaving a phone on purpose?',
                style: Theme.of(context).textTheme.titleSmall,
              ),
              const SizedBox(height: 4),
              const Text(
                  'Snooze applies to both phones while they are linked.'),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  ActionChip(
                    avatar: const Icon(Icons.snooze, size: 18),
                    label: const Text('30 min'),
                    onPressed: () => _send('snooze', {'minutes': 30}),
                  ),
                  ActionChip(
                    avatar: const Icon(Icons.snooze, size: 18),
                    label: const Text('2 hours'),
                    onPressed: () => _send('snooze', {'minutes': 120}),
                  ),
                  ActionChip(
                    avatar: const Icon(Icons.wb_twilight, size: 18),
                    label: const Text('Until 7 AM'),
                    onPressed: () => _send('snoozeUntil', {
                      'until': _tomorrowMorning().millisecondsSinceEpoch,
                    }),
                  ),
                  if (pausedMs != null)
                    ActionChip(
                      avatar: const Icon(Icons.play_arrow, size: 18),
                      label: const Text('Resume now'),
                      onPressed: () => _send('resume'),
                    ),
                ],
              ),
            ],

            // ---- battery of both phones
            if (_running && st?['battery'] is Map) ...[
              const SizedBox(height: 20),
              _batteryCard(
                  cfg, Map<String, Object?>.from(st!['battery'] as Map)),
            ],

            // ---- lock the other phone's screen
            if (_running && st?['lock'] is Map) ...[
              const SizedBox(height: 20),
              _lockCard(cfg, Map<String, Object?>.from(st!['lock'] as Map)),
            ],

            // ---- calling phone network mode (5G only / 5G + 4G / 4G only)
            if (_running && cfg.netControl && st?['netMode'] is Map) ...[
              const SizedBox(height: 20),
              _netCard(cfg, Map<String, Object?>.from(st!['netMode'] as Map),
                  st['shizukuStart']),
            ],

            // ---- setup reminder
            if (setupDone < setupKeys.length) ...[
              const SizedBox(height: 20),
              Card(
                elevation: 0,
                color: Theme.of(context).colorScheme.tertiaryContainer,
                child: ListTile(
                  leading: const Icon(Icons.warning_amber),
                  title: Text('Phone setup $setupDone/${setupKeys.length}'),
                  subtitle: const Text(
                    'Xiaomi will kill the app unless every step is done.',
                  ),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => _push(const SetupScreen()),
                ),
              ),
            ],

            // ---- details
            const SizedBox(height: 20),
            _info('This phone', '${roleLabel(cfg.role)} · id ${cfg.deviceId}'),
            _info('Other phone', (st?['peerId'] as String?) ?? 'not seen yet'),
            if (cfg.isHost)
              _info('Hotspot', (st?['hotspot'] as String?) ?? '-'),
            _info('Network', (st?['net'] as String?) ?? '-'),
            if (_running && cfg.photoSync)
              _info('Photos', _photoText(cfg, st?['photos'])),
            if (_running && cfg.photoSync && cfg.isClient)
              Align(
                alignment: Alignment.centerLeft,
                child: OutlinedButton.icon(
                  icon: const Icon(Icons.photo_library_outlined),
                  label: const Text('Send older photos'),
                  onPressed: _sendOlderPhotos,
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _callCard(AppConfig cfg, Map<String, Object?> call) {
    final caller = (call['caller'] as String?) ?? 'Unknown number';
    final detail = call['detail'] as String?;
    final silenced = call['silenced'] == true;
    final scheme = Theme.of(context).colorScheme;
    final fg = scheme.onPrimaryContainer;
    return Card(
      elevation: 0,
      color: scheme.primaryContainer,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 20, 20, 16),
        child: Column(
          children: [
            Icon(Icons.phone_in_talk, size: 40, color: fg),
            const SizedBox(height: 8),
            Text(
              cfg.isClient ? 'Call on your calling phone' : 'Incoming call',
              style: TextStyle(color: fg),
            ),
            const SizedBox(height: 4),
            Text(
              caller,
              textAlign: TextAlign.center,
              style: Theme.of(context)
                  .textTheme
                  .headlineSmall
                  ?.copyWith(color: fg),
            ),
            if (detail != null) Text(detail, style: TextStyle(color: fg)),
            if (cfg.isClient) ...[
              const SizedBox(height: 16),
              Row(
                children: [
                  Expanded(
                    child: FilledButton.icon(
                      style: FilledButton.styleFrom(
                        backgroundColor: const Color(0xFF2E7D32),
                        foregroundColor: Colors.white,
                        minimumSize: const Size.fromHeight(52),
                      ),
                      icon: const Icon(Icons.call),
                      label: const Text('Answer'),
                      onPressed: _answerCall,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: FilledButton.icon(
                      style: FilledButton.styleFrom(
                        backgroundColor: const Color(0xFFC62828),
                        foregroundColor: Colors.white,
                        minimumSize: const Size.fromHeight(52),
                      ),
                      icon: const Icon(Icons.call_end),
                      label: const Text('Reject'),
                      onPressed: () => _send('rejectCall'),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              SizedBox(
                width: double.infinity,
                child: FilledButton.tonalIcon(
                  style: FilledButton.styleFrom(
                    minimumSize: const Size.fromHeight(52),
                  ),
                  icon: const Icon(Icons.sms_outlined),
                  label: const Text('Reject + busy message'),
                  onPressed: () => _send('busyCall'),
                ),
              ),
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  '"${cfg.busyMessage}"',
                  textAlign: TextAlign.center,
                  style: Theme.of(context)
                      .textTheme
                      .bodySmall
                      ?.copyWith(color: fg),
                ),
              ),
              const SizedBox(height: 8),
              SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size.fromHeight(44),
                  ),
                  icon: const Icon(Icons.volume_off),
                  label: Text(silenced ? 'Silenced here' : 'Silence here'),
                  onPressed: silenced ? null : () => _send('silenceCall'),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _lockCard(AppConfig cfg, Map<String, Object?> lock) {
    final theme = Theme.of(context);
    final state = lock['state'] as String?;
    final atMs = (lock['atMs'] as num?)?.toInt();
    final ready = lock['ready'] == true;
    final sending = state == 'sending';
    final ok = state == 'ok';
    // Show the result for a minute, then just the button.
    final recent = atMs != null &&
        DateTime.now().millisecondsSinceEpoch - atMs < 60000;
    final peerName = cfg.isHost ? 'photo phone' : 'calling phone';

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('Screen lock', style: theme.textTheme.titleMedium),
            const SizedBox(height: 12),
            FilledButton.tonalIcon(
              icon: sending
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.lock_outline),
              label: Text('Lock the $peerName'),
              onPressed: sending ? null : () => _send('lockPeer'),
            ),
            if (recent && state != null && !sending) ...[
              const SizedBox(height: 8),
              Text(
                lockStateLabel(state),
                style: TextStyle(
                  color: ok ? const Color(0xFF2E7D32) : theme.colorScheme.error,
                ),
              ),
            ],
            if (!ready) ...[
              const SizedBox(height: 12),
              Text(
                'This phone can\'t be locked from the other one yet. '
                'Turn on "Phone Link screen lock" in Accessibility.',
                style: theme.textTheme.bodySmall,
              ),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  icon: const Icon(Icons.accessibility_new),
                  label: const Text('Open Accessibility'),
                  onPressed: () => NetControl.openLockSettings(),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _batteryCard(AppConfig cfg, Map<String, Object?> bat) {
    final theme = Theme.of(context);
    final own = bat['own'] is Map ? BatteryInfo.fromJson(bat['own']) : null;
    final peer = bat['peer'] is Map ? BatteryInfo.fromJson(bat['peer']) : null;
    final peerAge = (bat['peerAge'] as num?)?.toInt();
    final peerName = cfg.isHost ? 'Photo phone' : 'Calling phone';

    Widget row(String name, BatteryInfo? b, {String? stale}) {
      final pct = b?.pct;
      final low = pct != null && pct <= 20 && !(b?.charging ?? false);
      final icon = b == null
          ? Icons.battery_unknown
          : b.charging || b.full
              ? Icons.battery_charging_full
              : low
                  ? Icons.battery_alert
                  : Icons.battery_std;
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(icon,
                size: 32,
                color: low
                    ? theme.colorScheme.error
                    : b?.charging ?? false
                        ? const Color(0xFF2E7D32)
                        : null),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                          child: Text(name, style: theme.textTheme.titleSmall)),
                      Text(
                        b?.percentText ?? '-',
                        style: theme.textTheme.titleLarge,
                      ),
                    ],
                  ),
                  if (b == null)
                    const Text('Waiting for data...')
                  else ...[
                    Text(b.stateText),
                    Text(b.detailText, style: theme.textTheme.bodySmall),
                  ],
                  if (stale != null)
                    Text(stale,
                        style: theme.textTheme.bodySmall
                            ?.copyWith(color: theme.colorScheme.error)),
                ],
              ),
            ),
          ],
        ),
      );
    }

    return Card(
      elevation: 0,
      color: theme.colorScheme.surfaceContainerHighest,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
        child: Column(
          children: [
            row('This phone', own),
            const Divider(height: 8),
            row(
              peerName,
              peer,
              stale: peer != null && peerAge != null && peerAge > 20
                  ? 'Last update ${formatAgo(Duration(seconds: peerAge))}'
                  : null,
            ),
          ],
        ),
      ),
    );
  }

  Widget _netCard(
      AppConfig cfg, Map<String, Object?> net, Object? shizukuStart) {
    final theme = Theme.of(context);
    final start = shizukuStart is Map ? shizukuStart : const {};
    final startState = start['state'] as String?;
    final startAt = (start['atMs'] as num?)?.toInt();
    final starting = startState == 'sending';
    final startRecent = startAt != null &&
        DateTime.now().millisecondsSinceEpoch - startAt < 120000;
    final shizuku = (net['s'] as String?) ?? 'unknown';
    final mode = net['m'] as String?;
    final rat = net['r'] as String?;
    final voice = net['v'] as bool?;
    final revertMs = (net['u'] as num?)?.toInt();
    final note = net['n'] as String?;
    final error = net['e'] as String?;
    final age = (net['age'] as num?)?.toInt();
    final waiting = net['waiting'] == true;
    final pending = NetMode.parse(net['pending']);
    final failed = net['failed'] == true;
    final heard = cfg.isHost || age != null;
    final stale = !cfg.isHost && (age == null || age > 15);
    final ready = shizuku == 'ok' && !stale;

    final lines = <String>[];
    if (!heard) {
      lines.add('No news from the calling phone yet. Is it linked and on this '
          'version?');
    } else {
      lines.add('Mode: ${netModeLabel(mode)}'
          '${revertMs != null ? ' · back to ${kFallbackMode.label} at '
              '${formatClock(DateTime.fromMillisecondsSinceEpoch(revertMs))}' : ''}');
      if (rat != null) {
        lines.add('Signal: $rat · calls '
            '${voice == null ? '?' : voice ? 'OK' : 'NO SERVICE'}');
      }
      if (shizuku != 'ok') {
        lines.add(shizukuLabel(shizuku) +
            (shizuku == 'disabled'
                ? ''
                : cfg.isHost
                    ? ' (checklist)'
                    : ' on the calling phone.'));
      }
      if (stale && age != null) lines.add('Last update ${age}s ago');
    }
    if (waiting && pending != null) {
      lines.add('Switching to ${pending.label}...');
    }
    if (failed) lines.add('No answer from the calling phone. Try again.');

    Widget choice(NetMode m) {
      final selected = (waiting ? pending?.wire : mode) == m.wire;
      return ChoiceChip(
        label: Text(m.label),
        tooltip: m.tech,
        selected: selected,
        onSelected: !ready || waiting || selected ? null : (_) => _setNet(m),
      );
    }

    return Card(
      elevation: 0,
      color: theme.colorScheme.surfaceContainerHighest,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.signal_cellular_alt),
                const SizedBox(width: 8),
                Text(
                  cfg.isHost ? 'Network mode' : 'Calling phone network',
                  style: theme.textTheme.titleSmall,
                ),
              ],
            ),
            const SizedBox(height: 6),
            for (final l in lines) Text(l),
            if (note != null)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(note, style: theme.textTheme.bodySmall),
              ),
            if (error != null)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  error,
                  style: theme.textTheme.bodySmall
                      ?.copyWith(color: theme.colorScheme.error),
                ),
              ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [for (final m in NetMode.values) choice(m)],
            ),
            // Shizuku stopped: start it again (calling phone runs it on its
            // own adbd; the photo phone asks the calling phone to).
            if (heard && (shizuku == 'off' || starting)) ...[
              const SizedBox(height: 8),
              FilledButton.icon(
                icon: starting
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.play_arrow),
                label: Text(starting
                    ? 'Starting Shizuku...'
                    : cfg.isHost
                        ? 'Start Shizuku'
                        : 'Start Shizuku on the calling phone'),
                onPressed: starting ? null : () => _send('startShizuku'),
              ),
            ],
            if (startRecent && !starting && startState != null) ...[
              const SizedBox(height: 4),
              Text(
                shizukuStartLabel(startState),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: startState == 'ok'
                      ? const Color(0xFF2E7D32)
                      : theme.colorScheme.error,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Future<void> _setNet(NetMode m) async {
    var minutes = 0;
    if (m == NetMode.nr) {
      final picked = await showDialog<int>(
        context: context,
        builder: (ctx) => SimpleDialog(
          title: const Text('5G only (NR) for how long?'),
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(24, 0, 24, 8),
              child: Text(
                'Only standalone 5G works in this mode. With Airtel / Vi, or '
                'where Jio has no 5G SA, the calling phone gets NO SIGNAL: '
                'no calls and no hotspot internet.\n\n'
                'It switches back to 5G + 4G by itself when the time is up, '
                'after 30 s without signal, or if this phone goes out of '
                'reach.',
              ),
            ),
            for (final mins in kNrOnlyMinuteChoices)
              SimpleDialogOption(
                onPressed: () => Navigator.pop(ctx, mins),
                child: Text(mins < 60
                    ? '$mins minutes'
                    : '${mins ~/ 60} hour${mins >= 120 ? 's' : ''}'),
              ),
          ],
        ),
      );
      if (picked == null || !mounted) return;
      minutes = picked;
    }
    _send('netSet', {'mode': m.wire, 'minutes': minutes});
  }

  void _answerCall() {
    _send('answerCall');
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Answered on the calling phone. Talk on that phone '
            '(or its Bluetooth headset).'),
        duration: Duration(seconds: 6),
      ),
    );
  }

  Future<void> _sendOlderPhotos() async {
    final now = DateTime.now();
    DateTime daysAgo(int d) => now.subtract(Duration(days: d));
    final choice = await showDialog<int>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: const Text('Send older camera photos'),
        children: [
          const Padding(
            padding: EdgeInsets.fromLTRB(24, 0, 24, 8),
            child: Text(
              'They are sent to the calling phone while the phones are '
              'linked. Photos already there are skipped. Videos make '
              'this slow; keep both phones close and charging.',
            ),
          ),
          SimpleDialogOption(
            onPressed: () =>
                Navigator.pop(ctx, daysAgo(7).millisecondsSinceEpoch),
            child: const Text('Last 7 days'),
          ),
          SimpleDialogOption(
            onPressed: () =>
                Navigator.pop(ctx, daysAgo(30).millisecondsSinceEpoch),
            child: const Text('Last 30 days'),
          ),
          SimpleDialogOption(
            onPressed: () => Navigator.pop(ctx, 0),
            child: const Text('Whole camera roll'),
          ),
        ],
      ),
    );
    if (choice == null || !mounted) return;
    _send('photoResend', {'fromMs': choice});
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Sending older photos. Progress: "waiting" below.'),
      ),
    );
  }

  String _photoText(AppConfig cfg, Object? raw) {
    if (raw is! Map) return '-';
    final n = ((cfg.isHost ? raw['received'] : raw['sent']) as num?)?.toInt();
    final lastMs = (raw['last'] as num?)?.toInt();
    final waiting = (raw['waiting'] as num?)?.toInt() ?? 0;
    final problem = raw['problem'] as String?;
    final parts = <String>[
      cfg.isHost ? '${n ?? 0} received' : '${n ?? 0} sent',
      if (lastMs != null)
        'last ${formatClock(DateTime.fromMillisecondsSinceEpoch(lastMs))}',
      if (!cfg.isHost && waiting > 0) '$waiting waiting',
      if (raw['busy'] == true) 'sending...',
      if (problem != null) problem,
    ];
    final album = cfg.isHost ? ' · album "Photo phone"' : '';
    return '${parts.join(' · ')}$album';
  }

  Widget _info(String label, String value) {
    return ListTile(
      dense: true,
      contentPadding: EdgeInsets.zero,
      title: Text(label),
      subtitle: Text(value),
    );
  }

  void _push(Widget page) {
    Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => page));
  }
}
