import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import '../core/config.dart';
import '../core/photo_sync.dart';

/// Files are used instead of shared_preferences because the UI and the
/// background service run in separate isolates, and a file is read fresh
/// every time (no stale in-memory cache).
Future<Directory> appDataDir() => getApplicationSupportDirectory();

class ConfigStore {
  static Future<File> _file() async =>
      File('${(await appDataDir()).path}/config.json');

  static Future<AppConfig> load() async {
    try {
      final f = await _file();
      if (await f.exists()) {
        final data = jsonDecode(await f.readAsString());
        if (data is Map<String, dynamic>) return AppConfig.fromJson(data);
      }
    } catch (_) {
      // Corrupt file: fall through and recreate.
    }
    final c = AppConfig.initial();
    await save(c);
    return c;
  }

  static Future<void> save(AppConfig c) async {
    final f = await _file();
    final tmp = File('${f.path}.tmp');
    await tmp.writeAsString(jsonEncode(c.toJson()), flush: true);
    await tmp.rename(f.path);
  }
}

/// Remembers when the peer was last seen, so a restarted service can re-arm.
class LinkStateStore {
  static Future<File> _file() async =>
      File('${(await appDataDir()).path}/last_seen.txt');

  static Future<void> saveLastSeen(DateTime t) async {
    try {
      final f = await _file();
      await f.writeAsString('${t.millisecondsSinceEpoch}', flush: true);
    } catch (_) {}
  }

  static Future<DateTime?> loadLastSeen() async {
    try {
      final f = await _file();
      if (!await f.exists()) return null;
      final ms = int.tryParse((await f.readAsString()).trim());
      return ms == null ? null : DateTime.fromMillisecondsSinceEpoch(ms);
    } catch (_) {
      return null;
    }
  }

  static Future<void> clear() async {
    try {
      final f = await _file();
      if (await f.exists()) await f.delete();
    } catch (_) {}
  }
}

/// Photo phone: newest camera file already delivered to the calling phone.
class PhotoMarkStore {
  static Future<File> _file() async =>
      File('${(await appDataDir()).path}/photo_mark.json');

  static Future<PhotoMark?> load() async {
    try {
      final f = await _file();
      if (!await f.exists()) return null;
      return PhotoMark.fromJson(jsonDecode(await f.readAsString()));
    } catch (_) {
      return null;
    }
  }

  static Future<void> save(PhotoMark m) async {
    try {
      final f = await _file();
      final tmp = File('${f.path}.tmp');
      await tmp.writeAsString(jsonEncode(m.toJson()), flush: true);
      await tmp.rename(f.path);
    } catch (_) {}
  }
}

/// Calling phone: when 5G only must end, so a restarted service still
/// switches back to 5G + 4G.
class NrOnlyStore {
  static Future<File> _file() async =>
      File('${(await appDataDir()).path}/nr_only_until.txt');

  static Future<void> save(DateTime? until) async {
    try {
      final f = await _file();
      if (until == null) {
        if (await f.exists()) await f.delete();
      } else {
        await f.writeAsString('${until.millisecondsSinceEpoch}', flush: true);
      }
    } catch (_) {}
  }

  static Future<DateTime?> load() async {
    try {
      final f = await _file();
      if (!await f.exists()) return null;
      final ms = int.tryParse((await f.readAsString()).trim());
      return ms == null ? null : DateTime.fromMillisecondsSinceEpoch(ms);
    } catch (_) {
      return null;
    }
  }
}
