import 'package:flutter/material.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';

import 'core/config.dart';
import 'service/service_control.dart';
import 'ui/app_state.dart';
import 'ui/home_screen.dart';
import 'ui/role_screen.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  FlutterForegroundTask.initCommunicationPort();
  ServiceControl.init();
  runApp(const PhoneLinkApp());
}

class PhoneLinkApp extends StatelessWidget {
  const PhoneLinkApp({super.key});

  static const Color _seed = Color(0xFF3949AB);

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Phone Link',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(colorSchemeSeed: _seed, useMaterial3: true),
      darkTheme: ThemeData(
        colorSchemeSeed: _seed,
        brightness: Brightness.dark,
        useMaterial3: true,
      ),
      home: const Bootstrap(),
    );
  }
}

/// Loads the config, then shows first-run setup or the home screen.
class Bootstrap extends StatefulWidget {
  const Bootstrap({super.key});

  @override
  State<Bootstrap> createState() => _BootstrapState();
}

class _BootstrapState extends State<Bootstrap> {
  late final Future<void> _loading = AppState.load();

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<void>(
      future: _loading,
      builder: (context, snap) {
        if (snap.connectionState != ConnectionState.done) {
          return const Scaffold(
            body: Center(child: CircularProgressIndicator()),
          );
        }
        return ValueListenableBuilder<AppConfig>(
          valueListenable: AppState.config,
          builder: (context, cfg, _) =>
              cfg.isConfigured ? const HomeScreen() : const RoleScreen(),
        );
      },
    );
  }
}
