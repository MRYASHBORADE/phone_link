import 'package:flutter/material.dart';

import '../core/config.dart';
import '../core/labels.dart';
import 'app_state.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  late AppConfig _c = AppState.config.value;
  late final TextEditingController _code =
      TextEditingController(text: _c.pairingCode);

  late final TextEditingController _busy =
      TextEditingController(text: _c.busyMessage);

  @override
  void dispose() {
    _code.dispose();
    _busy.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final code = _code.text.trim();
    if (!AppConfig.validPairingCode(code)) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Pairing code: 4-16 letters or digits.')),
      );
      return;
    }
    final busy = _busy.text.trim();
    await AppState.save(_c.copyWith(
      pairingCode: code,
      busyMessage: busy.isEmpty ? kDefaultBusyMessage : busy,
    ));
    if (mounted) Navigator.of(context).pop();
  }

  Future<void> _pickTime(bool start) async {
    final minutes = start ? _c.quietStartMin : _c.quietEndMin;
    final picked = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(hour: minutes ~/ 60, minute: minutes % 60),
    );
    if (picked == null) return;
    final m = picked.hour * 60 + picked.minute;
    setState(() {
      _c = start ? _c.copyWith(quietStartMin: m) : _c.copyWith(quietEndMin: m);
    });
  }

  String _fmtMin(int m) =>
      formatClock(DateTime(2000, 1, 1, m ~/ 60, m % 60));

  Widget _slider({
    required String title,
    required String valueText,
    required int value,
    required int min,
    required int max,
    required ValueChanged<int> onChanged,
    String? help,
  }) {
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(title,
                    style: Theme.of(context).textTheme.titleSmall),
              ),
              Text(valueText),
            ],
          ),
          Slider(
            value: value.clamp(min, max).toDouble(),
            min: min.toDouble(),
            max: max.toDouble(),
            divisions: max - min,
            label: valueText,
            onChanged: (v) => onChanged(v.round()),
          ),
          if (help != null)
            Text(help, style: Theme.of(context).textTheme.bodySmall),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Settings'),
        actions: [
          TextButton(onPressed: _save, child: const Text('Save')),
        ],
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Text('This phone', style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: 8),
            SegmentedButton<String>(
              segments: const [
                ButtonSegment(
                  value: 'host',
                  icon: Icon(Icons.wifi_tethering),
                  label: Text('Calling'),
                ),
                ButtonSegment(
                  value: 'client',
                  icon: Icon(Icons.photo_camera_outlined),
                  label: Text('Photo'),
                ),
              ],
              selected: <String>{_c.role},
              onSelectionChanged: (s) =>
                  setState(() => _c = _c.copyWith(role: s.first)),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _code,
              maxLength: 16,
              decoration: const InputDecoration(
                border: OutlineInputBorder(),
                labelText: 'Pairing code (same on both phones)',
              ),
            ),
            const Divider(height: 32),
            Text('Detection', style: Theme.of(context).textTheme.titleLarge),
            _slider(
              title: 'Heartbeat every',
              valueText: '${_c.intervalSec} s',
              value: _c.intervalSec,
              min: 2,
              max: 10,
              onChanged: (v) => setState(() => _c = _c.copyWith(intervalSec: v)),
              help: 'Lower reacts faster but uses more battery.',
            ),
            _slider(
              title: 'Missed heartbeats before alarm',
              valueText: '${_c.missLimit}',
              value: _c.missLimit,
              min: 3,
              max: 15,
              onChanged: (v) => setState(() => _c = _c.copyWith(missLimit: v)),
              help: 'Alarm after about ${_c.alarmAfterSec} s without signal. '
                  'Raise it if you get false alarms in a bag or behind walls.',
            ),
            const Divider(height: 32),
            Text('Alarm', style: Theme.of(context).textTheme.titleLarge),
            _slider(
              title: 'Vibrate first for',
              valueText: _c.escalateSec == 0 ? 'off' : '${_c.escalateSec} s',
              value: _c.escalateSec,
              min: 0,
              max: 30,
              onChanged: (v) => setState(() => _c = _c.copyWith(escalateSec: v)),
            ),
            _slider(
              title: 'Ring for',
              valueText: '${_c.ringSec} s',
              value: _c.ringSec,
              min: 30,
              max: 300,
              onChanged: (v) => setState(() => _c = _c.copyWith(ringSec: v)),
              help: 'Then goes silent to save battery, and rings again later.',
            ),
            _slider(
              title: 'Ring again after',
              valueText: '${_c.retryMin} min',
              value: _c.retryMin,
              min: 1,
              max: 30,
              onChanged: (v) => setState(() => _c = _c.copyWith(retryMin: v)),
            ),
            const Divider(height: 32),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Quiet hours'),
              subtitle: const Text('No alarm during these hours (e.g. night).'),
              value: _c.quietEnabled,
              onChanged: (v) =>
                  setState(() => _c = _c.copyWith(quietEnabled: v)),
            ),
            if (_c.quietEnabled)
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      onPressed: () => _pickTime(true),
                      child: Text('From ${_fmtMin(_c.quietStartMin)}'),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: OutlinedButton(
                      onPressed: () => _pickTime(false),
                      child: Text('To ${_fmtMin(_c.quietEndMin)}'),
                    ),
                  ),
                ],
              ),
            const Divider(height: 32),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Call alerts'),
              subtitle: Text(_c.role == 'host'
                  ? 'When someone calls this phone, the photo phone rings and '
                      'shows who it is. You can reject the call from there.'
                  : 'Ring here when someone calls the calling phone. Uses '
                      'your ringtone and follows silent mode.'),
              value: _c.callAlerts,
              onChanged: (v) => setState(() => _c = _c.copyWith(callAlerts: v)),
            ),
            if (_c.callAlerts && _c.role == 'client')
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: TextField(
                  controller: _busy,
                  maxLength: 300,
                  minLines: 2,
                  maxLines: 4,
                  decoration: const InputDecoration(
                    border: OutlineInputBorder(),
                    labelText: 'Busy message (sent by "Reject + busy message")',
                    helperText: 'Sent as an SMS from the calling phone\'s SIM.',
                  ),
                ),
              ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Photo sync'),
              subtitle: Text(_c.role == 'host'
                  ? 'Save new photos and videos from the photo phone camera '
                      'here, in the gallery album "Photo phone".'
                  : 'Copy new photos and videos from the camera to the '
                      'calling phone while the phones are linked. Only '
                      'photos taken after this is first on are sent.'),
              value: _c.photoSync,
              onChanged: (v) => setState(() => _c = _c.copyWith(photoSync: v)),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Network mode control'),
              subtitle: Text(_c.role == 'host'
                  ? 'Let the photo phone switch this phone between 5G only, '
                      '5G + 4G and 4G only. Needs the Shizuku app '
                      '(checklist). 5G only always switches back by itself.'
                  : 'Buttons to switch the calling phone between 5G only, '
                      '5G + 4G and 4G only.'),
              value: _c.netControl,
              onChanged: (v) => setState(() => _c = _c.copyWith(netControl: v)),
            ),
            const SizedBox(height: 24),
            FilledButton(onPressed: _save, child: const Text('Save')),
          ],
        ),
      ),
    );
  }
}
