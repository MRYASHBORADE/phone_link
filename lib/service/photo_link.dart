import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:media_link/media_link.dart';

import '../core/photo_sync.dart';
import 'storage.dart';

typedef PhotoLog = void Function(String message);

/// Photo phone: sends new files from DCIM/Camera to the calling phone.
class PhotoSender {
  PhotoSender(this._log);

  final PhotoLog _log;

  PhotoMark? _mark;
  int _lastDirMtime = -1;
  DateTime _lastFullScan = DateTime.fromMillisecondsSinceEpoch(0);
  bool _behind = false; // something was left unsent last run

  /// Bumped by [restartFrom] so a run in progress stops and does not
  /// overwrite the new starting point.
  int _gen = 0;

  bool busy = false;
  int sentCount = 0;
  int waiting = 0;
  DateTime? lastSent;
  String? problem;

  static Future<Directory> cameraDir() async =>
      Directory('${await MediaLink.storageRoot()}/DCIM/Camera');

  /// One sync pass. Cheap when nothing changed: only the folder's own
  /// timestamp is read, with a full listing every 10 minutes as a backstop.
  Future<void> run({
    required InternetAddress host,
    required int port,
    required String code,
    required String deviceId,
  }) async {
    if (busy) return;
    busy = true;
    final startGen = _gen;
    try {
      if (!await MediaLink.canReadMedia()) {
        if (problem != 'no permission') {
          problem = 'no permission';
          _log('PHOTO_SYNC no photos permission (checklist step)');
        }
        return;
      }
      if (problem == 'no permission') problem = null;
      final mark = _mark ??= await _loadOrStartMark();

      final dir = await cameraDir();
      final now = DateTime.now();
      final dirMtime = (await dir.stat()).modified.millisecondsSinceEpoch;
      final full = now.difference(_lastFullScan) >= const Duration(minutes: 10);
      if (!_behind && !full && dirMtime == _lastDirMtime) return;

      final files = <MediaEntry>[];
      if (await dir.exists()) {
        await for (final e in dir.list(followLinks: false)) {
          if (e is! File) continue;
          final name = e.uri.pathSegments.last;
          if (!isSyncableName(name)) continue;
          try {
            final st = await e.stat();
            files.add(MediaEntry(
              path: e.path,
              name: name,
              size: st.size,
              modifiedMs: st.modified.millisecondsSinceEpoch,
            ));
          } catch (_) {}
        }
      }
      _lastFullScan = now;
      final pending = pendingMedia(files, mark, now);
      waiting = pending.length;
      // Files still settling show up next pass even if the folder is quiet.
      _behind = files.any((f) =>
          mark.isBefore(f.modifiedMs, f.name) &&
          f.modifiedMs > now.subtract(kSettleTime).millisecondsSinceEpoch);
      if (pending.isEmpty) {
        _lastDirMtime = dirMtime;
        return;
      }

      final done = await _send(pending, host, port, code, deviceId);
      waiting = pending.length - done;
      if (done == pending.length) {
        _lastDirMtime = dirMtime;
      } else {
        _behind = true;
      }
    } catch (e) {
      problem = 'error';
      _behind = true;
      _log('PHOTO_SYNC_ERROR $e');
    } finally {
      // Restarted mid-run: make sure the next pass rescans.
      if (startGen != _gen) _behind = true;
      busy = false;
    }
  }

  /// Send again everything modified at or after [fromMs] (0 = whole camera
  /// roll). Files the calling phone already has are skipped there (HAVE).
  Future<void> restartFrom(int fromMs) async {
    _gen++;
    final mark = PhotoMark(fromMs > 0 ? fromMs - 1 : -1);
    _mark = mark;
    _behind = true;
    await PhotoMarkStore.save(mark);
    _log('PHOTO_SYNC resend from '
        '${fromMs > 0 ? DateTime.fromMillisecondsSinceEpoch(fromMs).toIso8601String() : 'the start'}');
  }

  /// Default: only photos taken from now on. "Send older photos" moves it back.
  Future<PhotoMark> _loadOrStartMark() async {
    final saved = await PhotoMarkStore.load();
    if (saved != null) return saved;
    final start = PhotoMark(DateTime.now().millisecondsSinceEpoch);
    await PhotoMarkStore.save(start);
    _log('PHOTO_SYNC start from ${DateTime.now().toIso8601String()}');
    return start;
  }

  /// Returns how many files were delivered (in order).
  Future<int> _send(
    List<MediaEntry> files,
    InternetAddress host,
    int port,
    String code,
    String deviceId,
  ) async {
    Socket? sock;
    ByteReader? reader;
    var done = 0;
    final gen = _gen;
    try {
      sock = await Socket.connect(host, port,
          timeout: const Duration(seconds: 5));
      sock.setOption(SocketOption.tcpNoDelay, true);
      reader = ByteReader(sock);
      for (final f in files) {
        if (gen != _gen) break; // restarted from an earlier point
        final file = File(f.path);
        // Re-check: the file may have changed or gone since the listing.
        final st = await file.stat();
        if (st.type != FileSystemEntityType.file || st.size != f.size) break;

        final offer = PhotoOffer(
          deviceId: deviceId,
          name: f.name,
          size: f.size,
          modifiedMs: f.modifiedMs,
        );
        sock.add(utf8.encode('${offer.encode(code)}\n'));
        final answer =
            await reader.readLine().timeout(const Duration(seconds: 15));
        if (answer == PhotoReply.send) {
          // At least 128 KB/s, or give up and retry next pass.
          final limit = Duration(seconds: 30 + f.size ~/ (128 * 1024));
          await sock.addStream(file.openRead(0, f.size)).timeout(limit);
          final result =
              await reader.readLine().timeout(const Duration(seconds: 60));
          if (result != PhotoReply.ok) {
            _log('PHOTO_SEND_FAIL ${f.name} host=$result');
            break;
          }
          _log('PHOTO_SENT ${f.name} ${_kb(f.size)}');
          sentCount++;
          lastSent = DateTime.now();
        } else if (answer == PhotoReply.have) {
          // Already on the calling phone.
        } else {
          _log('PHOTO_SEND_FAIL ${f.name} host=$answer');
          break;
        }
        done++;
        if (gen != _gen) break;
        final mark = PhotoMark(f.modifiedMs, f.name);
        _mark = mark;
        await PhotoMarkStore.save(mark);
      }
      if (done == files.length) problem = null;
    } on SocketException catch (e) {
      problem = 'calling phone not reachable';
      _log('PHOTO_SEND_FAIL connect ${e.osError?.message ?? e.message}');
    } on TimeoutException {
      problem = 'transfer timed out';
      _log('PHOTO_SEND_FAIL timeout');
    } finally {
      await reader?.cancel();
      sock?.destroy();
    }
    return done;
  }

  Map<String, Object?> get status => <String, Object?>{
        'sent': sentCount,
        'waiting': waiting,
        'last': lastSent?.millisecondsSinceEpoch,
        'busy': busy,
        'problem': problem,
      };
}

/// Calling phone: accepts files and saves them to DCIM/Photo phone, where
/// the gallery shows them as an album.
class PhotoServer {
  PhotoServer(this._log, {this.onSaved});

  final PhotoLog _log;
  final void Function(String name)? onSaved;

  ServerSocket? _server;
  int _port = -1;
  String _code = '';
  String _ownId = '';
  final Set<Socket> _clients = <Socket>{};

  int receivedCount = 0;
  DateTime? lastReceived;
  String? problem;

  bool get running => _server != null;

  static Future<Directory> albumDir() async =>
      Directory('${await MediaLink.storageRoot()}/DCIM/Photo phone');

  Future<void> start({
    required int port,
    required String code,
    required String deviceId,
  }) async {
    _code = code;
    _ownId = deviceId;
    if (_server != null && _port == port) return;
    await stop();
    try {
      final s = await ServerSocket.bind(InternetAddress.anyIPv4, port,
          shared: true);
      _server = s;
      _port = port;
      s.listen(
        (sock) => unawaited(_serve(sock)),
        onError: (Object e) => _log('PHOTO_SERVER_ERROR $e'),
        onDone: () {
          if (identical(_server, s)) {
            _server = null;
            _port = -1;
          }
        },
      );
      problem = null;
      _log('PHOTO_SERVER on port=$port');
    } catch (e) {
      problem = 'could not open port';
      _log('PHOTO_SERVER_FAIL $e');
    }
  }

  Future<void> stop() async {
    final s = _server;
    _server = null;
    _port = -1;
    for (final c in _clients.toList()) {
      c.destroy();
    }
    _clients.clear();
    if (s != null) {
      await s.close();
      _log('PHOTO_SERVER off');
    }
  }

  Future<void> _serve(Socket sock) async {
    _clients.add(sock);
    final reader = ByteReader(sock);
    void reply(String s) => sock.add(utf8.encode('$s\n'));
    try {
      sock.setOption(SocketOption.tcpNoDelay, true);
      while (true) {
        final line =
            await reader.readLine().timeout(const Duration(seconds: 60));
        if (line == null) break; // photo phone is done
        final offer = PhotoOffer.decode(line, _code);
        if (offer == null || offer.deviceId == _ownId) {
          reply(PhotoReply.no);
          break; // wrong code or junk: drop the connection
        }

        final dir = await albumDir();
        await dir.create(recursive: true);
        File? target;
        var have = false;
        for (final n in candidateNames(offer.name)) {
          final f = File('${dir.path}/$n');
          if (!await f.exists()) {
            target = f;
            break;
          }
          if (await f.length() == offer.size) {
            have = true;
            break;
          }
        }
        if (have) {
          reply(PhotoReply.have);
          continue;
        }
        if (target == null) {
          reply(PhotoReply.no);
          break;
        }

        reply(PhotoReply.send);
        final ok = await _receive(reader, target, offer);
        reply(ok ? PhotoReply.ok : PhotoReply.fail);
        if (!ok) break;
      }
    } on TimeoutException {
      _log('PHOTO_RECEIVE_FAIL timeout');
    } catch (e) {
      _log('PHOTO_RECEIVE_FAIL $e');
    } finally {
      _clients.remove(sock);
      await reader.cancel();
      try {
        await sock.flush();
      } catch (_) {}
      sock.destroy();
    }
  }

  /// Writes exactly [PhotoOffer.size] bytes; deletes the file on failure so
  /// a half photo never stays in the gallery.
  Future<bool> _receive(ByteReader reader, File target, PhotoOffer offer) async {
    RandomAccessFile? raf;
    var left = offer.size;
    try {
      raf = await target.open(mode: FileMode.writeOnly);
      while (left > 0) {
        final chunk = await reader
            .read(left < 65536 ? left : 65536)
            .timeout(const Duration(seconds: 30));
        if (chunk == null) break;
        await raf.writeFrom(chunk);
        left -= chunk.length;
      }
      await raf.close();
      raf = null;
      if (left != 0) throw const FileSystemException('connection closed');

      try {
        // Keep the photo's own time so the gallery sorts it correctly.
        await target.setLastModified(
            DateTime.fromMillisecondsSinceEpoch(offer.modifiedMs));
      } catch (_) {}
      await MediaLink.scanFile(target.path, mediaMime(offer.name));

      receivedCount++;
      lastReceived = DateTime.now();
      problem = null;
      final name = target.uri.pathSegments.last;
      _log('PHOTO_IN $name ${_kb(offer.size)}');
      onSaved?.call(name);
      return true;
    } catch (e) {
      try {
        await raf?.close();
      } catch (_) {}
      try {
        if (await target.exists()) await target.delete();
      } catch (_) {}
      problem = 'could not save';
      _log('PHOTO_RECEIVE_FAIL ${offer.name} $e');
      return false;
    }
  }

  Map<String, Object?> get status => <String, Object?>{
        'received': receivedCount,
        'last': lastReceived?.millisecondsSinceEpoch,
        'on': running,
        'problem': problem,
      };
}

String _kb(int bytes) => bytes >= 1024 * 1024
    ? '${(bytes / (1024 * 1024)).toStringAsFixed(1)}MB'
    : '${(bytes / 1024).ceil()}KB';
