import 'package:flutter/material.dart';

import '../core/config.dart';
import 'app_state.dart';

/// First run: pick this phone's role and the shared pairing code.
class RoleScreen extends StatefulWidget {
  const RoleScreen({super.key});

  @override
  State<RoleScreen> createState() => _RoleScreenState();
}

class _RoleScreenState extends State<RoleScreen> {
  late String _role = AppState.config.value.role;
  late final TextEditingController _code =
      TextEditingController(text: AppState.config.value.pairingCode);

  @override
  void dispose() {
    _code.dispose();
    super.dispose();
  }

  bool get _valid =>
      (_role == 'host' || _role == 'client') &&
      AppConfig.validPairingCode(_code.text.trim());

  Future<void> _continue() async {
    final c = AppState.config.value;
    await AppState.save(c.copyWith(role: _role, pairingCode: _code.text.trim()));
  }

  Widget _roleCard({
    required String value,
    required IconData icon,
    required String title,
    required String subtitle,
  }) {
    final selected = _role == value;
    final cs = Theme.of(context).colorScheme;
    return Card(
      elevation: 0,
      color: selected ? cs.primaryContainer : cs.surfaceContainerHighest,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(
          color: selected ? cs.primary : Colors.transparent,
          width: 2,
        ),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: () => setState(() => _role = value),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Row(
            children: [
              Icon(icon, size: 36, color: cs.primary),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title, style: Theme.of(context).textTheme.titleMedium),
                    const SizedBox(height: 4),
                    Text(subtitle),
                  ],
                ),
              ),
              if (selected) Icon(Icons.check_circle, color: cs.primary),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Set up Phone Link')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Text(
              'Which phone is this?',
              style: Theme.of(context).textTheme.titleLarge,
            ),
            const SizedBox(height: 12),
            _roleCard(
              value: 'host',
              icon: Icons.wifi_tethering,
              title: 'Calling phone',
              subtitle: 'Has the SIM and runs the hotspot (Redmi Note 10T)',
            ),
            const SizedBox(height: 8),
            _roleCard(
              value: 'client',
              icon: Icons.photo_camera_outlined,
              title: 'Photo phone',
              subtitle: 'No SIM, joins the hotspot (Redmi Note 11S)',
            ),
            const SizedBox(height: 24),
            Text(
              'Pairing code',
              style: Theme.of(context).textTheme.titleLarge,
            ),
            const SizedBox(height: 4),
            const Text(
              'Type the same code on both phones. 4-16 letters or digits.',
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _code,
              maxLength: 16,
              decoration: const InputDecoration(
                border: OutlineInputBorder(),
                labelText: 'Pairing code',
                hintText: 'e.g. yash2026',
              ),
              onChanged: (_) => setState(() {}),
            ),
            const SizedBox(height: 16),
            FilledButton(
              onPressed: _valid ? _continue : null,
              child: const Padding(
                padding: EdgeInsets.all(12),
                child: Text('Continue'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
