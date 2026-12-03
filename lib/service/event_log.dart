import 'dart:io';

import 'storage.dart';

/// Append-only event log on disk, rotated at 512 KB (one old file kept).
/// Written by the service, read by the Logs screen.
class EventLog {
  EventLog._(this._file);

  final File _file;
  static const int _maxBytes = 512 * 1024;

  static Future<File> file() async =>
      File('${(await appDataDir()).path}/events.log');

  static Future<EventLog> open() async => EventLog._(await file());

  void add(String message) {
    try {
      if (_file.existsSync() && _file.lengthSync() > _maxBytes) {
        final old = File('${_file.path}.1');
        if (old.existsSync()) old.deleteSync();
        _file.renameSync(old.path);
      }
      _file.writeAsStringSync(
        '${DateTime.now().toIso8601String()} $message\n',
        mode: FileMode.append,
        flush: true,
      );
    } catch (_) {
      // Logging must never crash the service.
    }
  }

  static Future<List<String>> readAll() async {
    final f = await file();
    final old = File('${f.path}.1');
    final lines = <String>[];
    try {
      if (await old.exists()) lines.addAll(await old.readAsLines());
      if (await f.exists()) lines.addAll(await f.readAsLines());
    } catch (_) {}
    return lines;
  }

  static Future<void> clear() async {
    final f = await file();
    final old = File('${f.path}.1');
    try {
      if (await old.exists()) await old.delete();
      if (await f.exists()) await f.delete();
    } catch (_) {}
  }
}
