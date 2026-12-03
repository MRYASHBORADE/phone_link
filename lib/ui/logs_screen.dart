import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/log_stats.dart';
import '../service/event_log.dart';

/// Event log plus the numbers you need for the real-world tests.
class LogsScreen extends StatefulWidget {
  const LogsScreen({super.key});

  @override
  State<LogsScreen> createState() => _LogsScreenState();
}

class _LogsScreenState extends State<LogsScreen> {
  List<String> _lines = const [];
  LogStats _stats = LogStats();
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final lines = await EventLog.readAll();
    if (!mounted) return;
    setState(() {
      _lines = lines;
      _stats = LogStats.parse(lines);
      _loading = false;
    });
  }

  Future<void> _copy() async {
    await Clipboard.setData(ClipboardData(text: _lines.join('\n')));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Log copied. Paste it into a chat or note.')),
    );
  }

  Future<void> _clear() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Clear the log?'),
        content: const Text('Do this before starting a new test run.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Clear'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    await EventLog.clear();
    await _load();
  }

  Widget _stat(String label, String value) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: Row(
          children: [
            Expanded(child: Text(label)),
            Text(value, style: const TextStyle(fontWeight: FontWeight.w600)),
          ],
        ),
      );

  @override
  Widget build(BuildContext context) {
    final s = _stats;
    final span = (s.firstEntry != null && s.lastEntry != null)
        ? s.lastEntry!.difference(s.firstEntry!)
        : Duration.zero;
    final recent = _lines.reversed.take(300).toList();

    return Scaffold(
      appBar: AppBar(
        title: const Text('Logs'),
        actions: [
          IconButton(
            tooltip: 'Refresh',
            icon: const Icon(Icons.refresh),
            onPressed: _load,
          ),
          IconButton(
            tooltip: 'Copy all',
            icon: const Icon(Icons.copy),
            onPressed: _lines.isEmpty ? null : _copy,
          ),
          IconButton(
            tooltip: 'Clear',
            icon: const Icon(Icons.delete_outline),
            onPressed: _clear,
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                Card(
                  elevation: 0,
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Summary',
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                        const SizedBox(height: 8),
                        _stat('Time covered',
                            '${span.inHours} h ${span.inMinutes % 60} min'),
                        _stat('Link lost', '${s.losses}'),
                        _stat('Recovered', '${s.recoveries}'),
                        _stat('Longest loss', '${s.longestLoss.inSeconds} s'),
                        _stat('Alarms rung', '${s.rings}'),
                        _stat('Stopped by you', '${s.userStops}'),
                        _stat('Auto-silenced', '${s.autoSilenced}'),
                        _stat('Snoozes', '${s.snoozes}'),
                        _stat('Service starts', '${s.serviceStarts}'),
                        _stat('Restarted by system', '${s.systemStarts}'),
                        _stat('Errors', '${s.errors}'),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                const Text(
                  'A "Restarted by system" count above 0 means Xiaomi killed '
                  'the service at least once. Re-check the phone setup.',
                ),
                const SizedBox(height: 16),
                Text(
                  'Latest events (newest first)',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                const SizedBox(height: 8),
                if (recent.isEmpty) const Text('No events yet.'),
                for (final line in recent)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 2),
                    child: SelectableText(
                      line,
                      style: const TextStyle(
                        fontFamily: 'monospace',
                        fontSize: 12,
                      ),
                    ),
                  ),
              ],
            ),
    );
  }
}
