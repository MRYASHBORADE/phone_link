/// Photo sync: new files in the photo phone's camera folder are copied to the
/// calling phone over the hotspot (TCP, same port number as the heartbeat).
///
/// Conversation on one TCP connection, repeated per file:
///   client: PL1|PHOTO|<code>|<deviceId>|<offer>\n   (offer = base64url JSON
///           {"n": file name, "s": size in bytes, "t": modified ms})
///   host:   SEND\n  (go ahead)  |  HAVE\n  (already saved)  |  NO\n  (refused)
///   client: <exactly s bytes>                  (only after SEND)
///   host:   OK\n  |  FAIL\n
///
/// Pure Dart (no Flutter, no dart:io) so it is unit tested.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'protocol.dart';

const int kMaxPhotoBytes = 4 * 1024 * 1024 * 1024; // 4 GiB
const int kMaxNameLength = 120;

/// Files younger than this may still be written by the camera.
const Duration kSettleTime = Duration(seconds: 8);

const Map<String, String> _mimeByExt = <String, String>{
  'jpg': 'image/jpeg',
  'jpeg': 'image/jpeg',
  'png': 'image/png',
  'heic': 'image/heic',
  'heif': 'image/heif',
  'webp': 'image/webp',
  'gif': 'image/gif',
  'dng': 'image/x-adobe-dng',
  'mp4': 'video/mp4',
  '3gp': 'video/3gpp',
  'mkv': 'video/x-matroska',
  'webm': 'video/webm',
  'mov': 'video/quicktime',
};

String _ext(String name) {
  final dot = name.lastIndexOf('.');
  return dot < 0 ? '' : name.substring(dot + 1).toLowerCase();
}

/// MIME type for a photo/video name, or null if it is not one we sync.
String? mediaMime(String name) => _mimeByExt[_ext(name)];

/// A plain file name we are willing to sync and to create on the host:
/// no path parts, not hidden (Android's in-progress `.pending-*` files are
/// hidden), and a known photo/video extension.
bool isSyncableName(String name) {
  if (name.isEmpty || name.length > kMaxNameLength) return false;
  if (name.startsWith('.')) return false;
  if (name.contains('/') || name.contains('\\') || name.contains('..')) {
    return false;
  }
  if (name.codeUnits.any((c) => c < 0x20 || c == 0x7f)) return false;
  return mediaMime(name) != null;
}

/// One file in the camera folder.
class MediaEntry {
  const MediaEntry({
    required this.path,
    required this.name,
    required this.size,
    required this.modifiedMs,
  });

  final String path;
  final String name;
  final int size;
  final int modifiedMs;
}

/// Everything up to and including (modifiedMs, name) has been delivered.
/// Ordering by time first, then name, so files with the same timestamp are
/// neither skipped nor sent twice.
class PhotoMark {
  const PhotoMark(this.modifiedMs, [this.name = '']);

  final int modifiedMs;
  final String name;

  bool isBefore(int ms, String n) =>
      modifiedMs < ms || (modifiedMs == ms && name.compareTo(n) < 0);

  Map<String, Object?> toJson() =>
      <String, Object?>{'t': modifiedMs, 'n': name};

  static PhotoMark? fromJson(Object? j) {
    if (j is! Map) return null;
    final t = j['t'];
    final n = j['n'];
    if (t is! num) return null;
    return PhotoMark(t.toInt(), n is String ? n : '');
  }
}

/// Files still to send, oldest first.
List<MediaEntry> pendingMedia(
  Iterable<MediaEntry> files,
  PhotoMark mark,
  DateTime now,
) {
  final settledBefore = now.subtract(kSettleTime).millisecondsSinceEpoch;
  final out = files
      .where((f) =>
          isSyncableName(f.name) &&
          f.size > 0 &&
          f.size <= kMaxPhotoBytes &&
          f.modifiedMs <= settledBefore &&
          mark.isBefore(f.modifiedMs, f.name))
      .toList()
    ..sort((a, b) {
      final c = a.modifiedMs.compareTo(b.modifiedMs);
      return c != 0 ? c : a.name.compareTo(b.name);
    });
  return out;
}

/// Names to try on the host, in order: `IMG.jpg`, `IMG (1).jpg`, ...
Iterable<String> candidateNames(String name, {int max = 50}) sync* {
  yield name;
  final dot = name.lastIndexOf('.');
  final base = dot < 0 ? name : name.substring(0, dot);
  final ext = dot < 0 ? '' : name.substring(dot);
  for (var i = 1; i <= max; i++) {
    yield '$base ($i)$ext';
  }
}

/// Header the photo phone sends before each file.
class PhotoOffer {
  const PhotoOffer({
    required this.deviceId,
    required this.name,
    required this.size,
    required this.modifiedMs,
  });

  final String deviceId;
  final String name;
  final int size;
  final int modifiedMs;

  String encode(String code) {
    final offer = base64Url.encode(utf8.encode(jsonEncode(<String, Object>{
      'n': name,
      's': size,
      't': modifiedMs,
    })));
    return '$kProtocolVersion|PHOTO|$code|$deviceId|$offer';
  }

  /// Returns null for anything malformed, unsafe or carrying the wrong code.
  static PhotoOffer? decode(String raw, String code) {
    final parts = raw.trim().split('|');
    if (parts.length != 5) return null;
    if (parts[0] != kProtocolVersion || parts[1] != 'PHOTO') return null;
    if (parts[2] != code || code.isEmpty) return null;
    final id = parts[3];
    if (id.isEmpty || id.length > 32) return null;
    try {
      final m = jsonDecode(utf8.decode(base64Url.decode(parts[4])));
      if (m is! Map) return null;
      final n = m['n'];
      final s = m['s'];
      final t = m['t'];
      if (n is! String || s is! int || t is! int) return null;
      if (!isSyncableName(n)) return null;
      if (s <= 0 || s > kMaxPhotoBytes || t < 0) return null;
      return PhotoOffer(deviceId: id, name: n, size: s, modifiedMs: t);
    } catch (_) {
      return null;
    }
  }
}

/// Host answers.
class PhotoReply {
  static const String send = 'SEND';
  static const String have = 'HAVE';
  static const String no = 'NO';
  static const String ok = 'OK';
  static const String fail = 'FAIL';
}

/// Reads newline-terminated lines and raw byte chunks from one byte stream
/// (a socket). Pulls one chunk at a time, so the sender is slowed down
/// instead of the whole file piling up in memory.
class ByteReader {
  ByteReader(Stream<List<int>> source) : _it = StreamIterator(source);

  final StreamIterator<List<int>> _it;
  List<int> _buf = const <int>[];
  int _pos = 0;

  Future<bool> _fill() async {
    while (_pos >= _buf.length) {
      if (!await _it.moveNext()) return false;
      _buf = _it.current;
      _pos = 0;
    }
    return true;
  }

  /// Next line without the newline, or null at end of stream or if the line
  /// is longer than [maxBytes].
  Future<String?> readLine({int maxBytes = 4096}) async {
    final out = BytesBuilder(copy: false);
    while (true) {
      if (!await _fill()) return null;
      final nl = _buf.indexOf(10, _pos);
      final end = nl < 0 ? _buf.length : nl;
      if (out.length + (end - _pos) > maxBytes) return null;
      out.add(_buf.sublist(_pos, end));
      _pos = end;
      if (nl >= 0) {
        _pos = nl + 1;
        final s = utf8.decode(out.takeBytes(), allowMalformed: true);
        return s.endsWith('\r') ? s.substring(0, s.length - 1) : s;
      }
    }
  }

  /// Up to [maxBytes] bytes, or null at end of stream.
  Future<List<int>?> read(int maxBytes) async {
    if (!await _fill()) return null;
    final end = min(_pos + maxBytes, _buf.length);
    final chunk = _buf.sublist(_pos, end);
    _pos = end;
    return chunk;
  }

  Future<void> cancel() => _it.cancel();
}
