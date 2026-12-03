import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:phone_link/core/photo_sync.dart';

MediaEntry _e(String name, int ms, [int size = 100]) =>
    MediaEntry(path: '/x/$name', name: name, size: size, modifiedMs: ms);

void main() {
  group('names', () {
    test('only plain photo/video names are synced', () {
      expect(isSyncableName('IMG_20261129_101010.jpg'), isTrue);
      expect(isSyncableName('VID_20261129_101010.mp4'), isTrue);
      expect(isSyncableName('IMG_1_HDR.HEIC'), isTrue);
      expect(isSyncableName('.pending-1700000000-IMG_1.jpg'), isFalse);
      expect(isSyncableName('../evil.jpg'), isFalse);
      expect(isSyncableName('a/b.jpg'), isFalse);
      expect(isSyncableName('notes.txt'), isFalse);
      expect(isSyncableName('noext'), isFalse);
      expect(isSyncableName('${'a' * 130}.jpg'), isFalse);
      expect(isSyncableName('bad\nname.jpg'), isFalse);
    });

    test('mime types', () {
      expect(mediaMime('a.JPG'), 'image/jpeg');
      expect(mediaMime('a.mp4'), 'video/mp4');
      expect(mediaMime('a.txt'), isNull);
    });

    test('candidate names on the host', () {
      expect(candidateNames('IMG.jpg', max: 2).toList(),
          ['IMG.jpg', 'IMG (1).jpg', 'IMG (2).jpg']);
    });
  });

  group('pending files', () {
    final now = DateTime.fromMillisecondsSinceEpoch(1000000);
    final old = now.millisecondsSinceEpoch - 60000;

    test('oldest first, after the mark, settled, non-empty', () {
      final files = [
        _e('b.jpg', old + 2),
        _e('a.jpg', old + 1),
        _e('before.jpg', old - 10),
        _e('fresh.jpg', now.millisecondsSinceEpoch - 1000), // still writing
        _e('empty.jpg', old + 3, 0),
        _e('.pending-x.jpg', old + 4),
      ];
      final out = pendingMedia(files, PhotoMark(old), now);
      expect(out.map((f) => f.name), ['a.jpg', 'b.jpg']);
    });

    test('same timestamp: names after the mark only', () {
      final files = [_e('a.jpg', old), _e('b.jpg', old), _e('c.jpg', old)];
      final out = pendingMedia(files, PhotoMark(old, 'a.jpg'), now);
      expect(out.map((f) => f.name), ['b.jpg', 'c.jpg']);
    });

    test('mark json round trip', () {
      final m = PhotoMark.fromJson(
          jsonDecode(jsonEncode(const PhotoMark(5, 'x.jpg').toJson())));
      expect(m?.modifiedMs, 5);
      expect(m?.name, 'x.jpg');
      expect(PhotoMark.fromJson('junk'), isNull);
    });
  });

  group('offer', () {
    test('round trip', () {
      const o = PhotoOffer(
          deviceId: 'abc123', name: 'IMG_1.jpg', size: 12345, modifiedMs: 99);
      final back = PhotoOffer.decode(o.encode('code1'), 'code1');
      expect(back?.name, 'IMG_1.jpg');
      expect(back?.size, 12345);
      expect(back?.modifiedMs, 99);
      expect(back?.deviceId, 'abc123');
    });

    test('wrong code, bad names and junk are refused', () {
      const o = PhotoOffer(
          deviceId: 'abc123', name: 'IMG_1.jpg', size: 1, modifiedMs: 1);
      expect(PhotoOffer.decode(o.encode('code1'), 'other'), isNull);
      const bad = PhotoOffer(
          deviceId: 'abc123', name: '../x.jpg', size: 1, modifiedMs: 1);
      expect(PhotoOffer.decode(bad.encode('code1'), 'code1'), isNull);
      const zero = PhotoOffer(
          deviceId: 'abc123', name: 'x.jpg', size: 0, modifiedMs: 1);
      expect(PhotoOffer.decode(zero.encode('code1'), 'code1'), isNull);
      expect(PhotoOffer.decode('PL1|PHOTO|code1|abc|!!!', 'code1'), isNull);
      expect(PhotoOffer.decode('PL1|HB|code1|abc|1|0|0', 'code1'), isNull);
    });
  });

  group('byte reader', () {
    test('lines and bytes split across chunks', () async {
      final c = StreamController<List<int>>();
      final r = ByteReader(c.stream);
      c.add(utf8.encode('HEL'));
      c.add(utf8.encode('LO\r\nab'));
      c.add(utf8.encode('cdeNEXT\n'));
      unawaited(c.close());
      expect(await r.readLine(), 'HELLO');
      final got = <int>[];
      while (got.length < 5) {
        got.addAll((await r.read(5 - got.length))!);
      }
      expect(utf8.decode(got), 'abcde');
      expect(await r.readLine(), 'NEXT');
      expect(await r.readLine(), isNull);
    });

    test('over-long line is refused', () async {
      final r = ByteReader(Stream.value(utf8.encode('${'x' * 100}\n')));
      expect(await r.readLine(maxBytes: 10), isNull);
    });
  });

  test('protocol over a real socket', () async {
    // Minimal host using the same rules as PhotoServer: SEND, then bytes, OK.
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final received = Completer<List<int>>();
    server.listen((sock) async {
      final r = ByteReader(sock);
      final offer = PhotoOffer.decode((await r.readLine())!, 'code1')!;
      sock.add(utf8.encode('${PhotoReply.send}\n'));
      final body = <int>[];
      while (body.length < offer.size) {
        body.addAll((await r.read(offer.size - body.length))!);
      }
      sock.add(utf8.encode('${PhotoReply.ok}\n'));
      received.complete(body);
      await sock.flush();
      await r.cancel();
      sock.destroy();
    });

    final data = List<int>.generate(300000, (i) => i % 251);
    final sock = await Socket.connect(InternetAddress.loopbackIPv4, server.port);
    final r = ByteReader(sock);
    final offer = PhotoOffer(
        deviceId: 'abc', name: 'IMG.jpg', size: data.length, modifiedMs: 1);
    sock.add(utf8.encode('${offer.encode('code1')}\n'));
    expect(await r.readLine(), PhotoReply.send);
    await sock.addStream(Stream.value(data));
    expect(await r.readLine(), PhotoReply.ok);
    expect(await received.future, data);
    await r.cancel();
    sock.destroy();
    await server.close();
  });
}
