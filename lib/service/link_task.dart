import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:call_watch/call_watch.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:net_control/net_control.dart';

import '../core/battery.dart';
import '../core/call_relay.dart';
import '../core/config.dart';
import '../core/labels.dart';
import '../core/link_monitor.dart';
import '../core/net_mode.dart';
import '../core/net_rules.dart';
import '../core/protocol.dart';
import '../core/remote_lock.dart';
import 'alarm_notifier.dart';
import 'event_log.dart';
import 'net.dart';
import 'photo_link.dart';
import 'storage.dart';

/// Entry point of the background service isolate. Must stay top-level.
@pragma('vm:entry-point')
void startLinkCallback() {
  FlutterForegroundTask.setTaskHandler(LinkTaskHandler());
}

/// Runs inside the foreground service, ticking once per second.
///
/// Host (calling phone): listens on UDP, answers each HB with an ACK.
/// Client (photo phone): sends HB every `intervalSec`, counts ACKs.
/// Both run the same LinkMonitor, so either phone alarms when the other
/// goes quiet (out of range, Wi-Fi dropped, or its app was killed).
///
/// Call alerts: the host watches its own phone state (call_watch plugin) and
/// repeats a CALL packet to the client with every ACK while a call rings.
/// The client rings, and can send back a CMD to reject the call.
///
/// Photo sync: while linked, the client sends new DCIM/Camera files to the
/// host over TCP (same port number); the host saves them to DCIM/Photo phone.
///
/// Network mode: the client sends NET (5G only / 5G + 4G / 4G only); the host
/// switches through Shizuku and repeats NETST with every ACK. 5G only is
/// switched back to 5G + 4G by NrOnlyGuard (time up, no signal, link lost).
class LinkTaskHandler extends TaskHandler {
  static const List<NotificationButton> alarmButtons = [
    NotificationButton(id: 'stop', text: 'Stop alarm'),
    NotificationButton(id: 'snooze30', text: 'Snooze 30 min'),
    NotificationButton(id: 'lockPeer', text: 'Lock other'),
  ];
  // Android shows at most 3. Silence is on the in-app call card.
  static const List<NotificationButton> callButtons = [
    NotificationButton(id: 'callAnswer', text: 'Answer'),
    NotificationButton(id: 'callReject', text: 'Reject'),
    NotificationButton(id: 'callBusy', text: 'Busy msg'),
  ];

  AppConfig _cfg = AppConfig.initial();
  LinkMonitor _mon = LinkMonitor(const MonitorSettings());
  final AlarmNotifier _alarm = AlarmNotifier();
  EventLog? _log;

  RawDatagramSocket? _sock;
  int _boundPort = -1;
  String _boundRole = '';

  bool _ready = false;
  bool _busy = false;
  int _seq = 0;

  InternetAddress? _hostAddr;
  String? _peerId;
  NetSnapshot? _net;
  bool _hotspotSeenOn = false;

  // Call alerts
  final CallSender _callOut = CallSender();
  final CallReceiver _callIn = CallReceiver();
  StreamSubscription<PhoneCallEvent>? _callSub;
  InternetAddress? _clientAddr;
  int _clientPort = 0;
  bool _callButtonsShown = false;

  // Photo sync
  late final PhotoSender _photoOut = PhotoSender((m) => _log?.add(m));
  late final PhotoServer _photoIn =
      PhotoServer((m) => _log?.add(m), onSaved: _onPhotoSaved);
  DateTime _lastPhotoRun = _epoch;
  int _photosUnseen = 0;

  AlarmPhase _lastPhase = AlarmPhase.none;
  LinkState? _lastState;
  DateTime? _lostAt;

  // Network mode
  final NrOnlyGuard _nrGuard = NrOnlyGuard();
  final NetRequester _netReq = NetRequester();
  RadioStatus? _radio; // host: own radio
  NetStatus? _netRemote; // client: last NETST from the host
  DateTime? _netRemoteAt;
  int _netLastReqId = 0; // host: last request applied
  String? _netNote;
  String? _netError;
  bool _netFallbackFailLogged = false;
  String? _lastShizuku;
  bool? _shizukuWatch; // host: native "Shizuku stopped" alert armed
  bool _remoteShizukuAlert = false; // client: alert for the host's Shizuku shown
  String? _lastNetMode;
  DateTime _lastNetCheck0 = _epoch;

  // Remote screen lock (either phone can lock the other)
  final LockRequester _lockOut = LockRequester();
  // Photo phone -> calling phone: start Shizuku (may wait for a tap: 45 s).
  final LockRequester _shizukuOut = LockRequester(
      action: RemoteAction.shizuku, giveUpAfter: const Duration(seconds: 45));
  // Last command from the peer we acted on, and its result (sent to every copy).
  final Map<RemoteAction, int> _cmdInReqId = <RemoteAction, int>{};
  final Map<RemoteAction, String?> _cmdInResult = <RemoteAction, String?>{};
  // Calling phone: restart Shizuku by itself when it stops.
  DateTime _lastShizukuStart = _epoch;
  bool _shizukuAutoOff = false;
  bool _shizukuStarting = false;
  bool _lockReady = false; // this phone's lock service is on
  DateTime _lastLockReadyCheck = _epoch;

  // Battery (both phones send their own every 5 s)
  BatteryInfo? _batOwn;
  BatteryInfo? _batPeer;
  DateTime? _batPeerAt;
  DateTime _lastBat = _epoch;

  static final DateTime _epoch = DateTime.fromMillisecondsSinceEpoch(0);
  DateTime _lastHb = _epoch;
  DateTime _lastNetCheck = _epoch;
  DateTime _lastNotif = _epoch;
  DateTime _lastPersist = _epoch;

  // ---------------------------------------------------------------- lifecycle

  @override
  Future<void> onStart(DateTime timestamp, TaskStarter starter) async {
    _log = await EventLog.open();
    _cfg = await ConfigStore.load();
    _mon = LinkMonitor(_cfg.monitorSettings);

    // Re-arm after a restart (system kill, reboot) if the peer was seen
    // recently, so a restart while you're away still alarms.
    final last = await LinkStateStore.loadLastSeen();
    if (last != null &&
        DateTime.now().difference(last) < const Duration(minutes: 10)) {
      _mon.restore(DateTime.now());
    }

    await _alarm.init();
    _log?.add('START starter=${starter.name} role=${_cfg.role} '
        'id=${_cfg.deviceId}');
    await _refreshNetwork(DateTime.now());
    await _ensureSocket();
    await _syncCallWatch();
    await _syncPhotoServer();
    if (_cfg.isHost) {
      final until = await NrOnlyStore.load();
      if (until != null) {
        _nrGuard.restore(until);
        await NetControl.setShutdownRevert(true);
        _log?.add('NET_MODE 5G only active, ends ${formatClock(until)}');
      }
      await _netTick(null, DateTime.now(), force: true);
    }
    // A restart (app update, reboot) may keep an older button set.
    try {
      await FlutterForegroundTask.updateService(
          notificationButtons: alarmButtons);
    } catch (_) {}
    _lockReady = await NetControl.lockReady();
    _lastLockReadyCheck = DateTime.now();
    _ready = true;
  }

  @override
  void onRepeatEvent(DateTime timestamp) {
    if (!_ready) return;
    unawaited(_tick());
  }

  @override
  Future<void> onDestroy(DateTime timestamp, bool isTimeout) async {
    _log?.add('STOP_SERVICE timeout=$isTimeout');
    if (_shizukuWatch == true) await NetControl.watchShizuku(false);
    final seen = _mon.lastSeen;
    if (seen != null) await LinkStateStore.saveLastSeen(seen);
    // An insistent notification would ring forever without the service.
    await _alarm.cancelAll();
    await _alarm.cancelCall();
    await _callSub?.cancel();
    _callSub = null;
    await _photoIn.stop();
    _closeSocket();
  }

  @override
  void onReceiveData(Object data) {
    unawaited(_handleCommand(data));
  }

  @override
  void onNotificationButtonPressed(String id) {
    if (id == 'stop') {
      unawaited(_handleCommand(<String, Object?>{'cmd': 'stopAlarm'}));
    } else if (id == 'snooze30') {
      unawaited(
          _handleCommand(<String, Object?>{'cmd': 'snooze', 'minutes': 30}));
    } else if (id == 'callReject') {
      unawaited(_handleCommand(<String, Object?>{'cmd': 'rejectCall'}));
    } else if (id == 'callAnswer') {
      unawaited(_handleCommand(<String, Object?>{'cmd': 'answerCall'}));
    } else if (id == 'callBusy') {
      unawaited(_handleCommand(<String, Object?>{'cmd': 'busyCall'}));
    } else if (id == 'lockPeer') {
      unawaited(_handleCommand(<String, Object?>{'cmd': 'lockPeer'}));
    } else if (id == 'callSilence') {
      unawaited(_handleCommand(<String, Object?>{'cmd': 'silenceCall'}));
    }
  }

  @override
  void onNotificationPressed() {
    FlutterForegroundTask.launchApp('/');
  }

  // ------------------------------------------------------------------ socket

  Future<void> _ensureSocket() async {
    if (!_cfg.isConfigured) {
      _closeSocket();
      return;
    }
    final wantPort = _cfg.isHost ? _cfg.port : 0;
    if (_sock != null && _boundRole == _cfg.role && _boundPort == wantPort) {
      return;
    }
    _closeSocket();
    try {
      final s = await RawDatagramSocket.bind(
        InternetAddress.anyIPv4,
        wantPort,
        reuseAddress: true,
      );
      s.broadcastEnabled = true;
      s.listen(
        (event) {
          if (event != RawSocketEvent.read) return;
          while (true) {
            final d = s.receive();
            if (d == null) break;
            _onDatagram(d);
          }
        },
        onError: (Object e) {
          _log?.add('SOCKET_ERROR $e');
          if (identical(_sock, s)) _closeSocket();
        },
        onDone: () {
          if (identical(_sock, s)) {
            _sock = null;
            _boundPort = -1;
            _boundRole = '';
          }
        },
      );
      _sock = s;
      _boundRole = _cfg.role;
      _boundPort = wantPort;
      _log?.add('SOCKET bound port=${s.port}');
    } catch (e) {
      _log?.add('SOCKET_BIND_FAIL $e');
    }
  }

  void _closeSocket() {
    final s = _sock;
    _sock = null;
    _boundPort = -1;
    _boundRole = '';
    s?.close();
  }

  void _send(Packet p, InternetAddress to, int port) =>
      _sendRaw(p.encode(_cfg.pairingCode), to, port);

  void _sendRaw(String message, InternetAddress to, int port) {
    final s = _sock;
    if (s == null) return;
    try {
      s.send(utf8.encode(message), to, port);
    } catch (_) {
      // Unreachable address or network down: the monitor handles it.
    }
  }

  Packet _packet(PacketType type, int seq) {
    final until = _mon.pausedUntil;
    return Packet(
      type: type,
      deviceId: _cfg.deviceId,
      seq: seq,
      pauseUntilMs: until?.millisecondsSinceEpoch ?? 0,
      pauseSetAtMs: _mon.pauseSetAtMs,
    );
  }

  void _onDatagram(Datagram d) {
    final raw = utf8.decode(d.data, allowMalformed: true);
    final p = Packet.decode(raw, _cfg.pairingCode);
    if (p == null) {
      final b = BatteryPacket.decode(raw, _cfg.pairingCode);
      if (b != null) {
        if (b.deviceId != _cfg.deviceId) {
          _batPeer = b.info;
          _batPeerAt = DateTime.now();
        }
        return;
      }
      final n = NetPacket.decode(raw, _cfg.pairingCode);
      if (n != null) {
        if (n.deviceId != _cfg.deviceId) unawaited(_onNetPacket(n, d));
        return;
      }
      final l = LockPacket.decode(raw, _cfg.pairingCode);
      if (l != null) {
        if (l.deviceId != _cfg.deviceId) unawaited(_onLockPacket(l, d));
        return;
      }
      final c = CallPacket.decode(raw, _cfg.pairingCode);
      if (c != null && c.deviceId != _cfg.deviceId) unawaited(_onCallPacket(c));
      return;
    }
    // Ignore junk, wrong pairing code, and our own broadcast echo.
    if (p.deviceId == _cfg.deviceId) return;

    final now = DateTime.now();
    if (_cfg.isHost && p.type == PacketType.hb) {
      _accept(p, now);
      _clientAddr = d.address;
      _clientPort = d.port;
      _send(_packet(PacketType.ack, p.seq), d.address, d.port);
      _sendCallState(now);
      _sendNetStatus();
    } else if (_cfg.isClient && p.type == PacketType.ack) {
      _hostAddr = d.address;
      _accept(p, now);
    }
  }

  void _accept(Packet p, DateTime now) {
    if (_peerId != p.deviceId) {
      _peerId = p.deviceId;
      _log?.add('PEER id=${p.deviceId}');
    }
    _mon.peerSeen(now);
    if (_mon.mergeRemotePause(p.pauseUntilMs, p.pauseSetAtMs)) {
      final until = _mon.pausedUntil;
      _log?.add(until == null
          ? 'RESUME_FROM_PEER'
          : 'SNOOZE_FROM_PEER until=${until.toIso8601String()}');
    }
  }

  // -------------------------------------------------------------------- tick

  Future<void> _tick() async {
    if (_busy) return;
    _busy = true;
    try {
      final now = DateTime.now();

      if (now.difference(_lastNetCheck) >= const Duration(seconds: 10)) {
        await _refreshNetwork(now);
      }
      await _ensureSocket();

      if (_cfg.isClient &&
          now.difference(_lastHb) >= Duration(seconds: _cfg.intervalSec)) {
        _lastHb = now;
        _sendHeartbeat();
      }

      _mon.quietNow = _cfg.inQuietHours(now);
      final snap = _mon.tick(now);

      await _applyPhase(snap);

      if (_cfg.isClient) await _applyCall(_callIn.tick(now));

      if (_cfg.isHost) await _netTick(snap, now);

      await _batteryTick(now);

      _sendLock(now);
      if (now.difference(_lastLockReadyCheck) >= const Duration(seconds: 10)) {
        _lastLockReadyCheck = now;
        _lockReady = await NetControl.lockReady();
      }

      _maybeSendPhotos(snap, now);

      if (snap.state != _lastState) {
        _logStateChange(snap, now);
        _lastState = snap.state;
        await _updateNotification(snap, now);
      } else if (now.difference(_lastNotif) >= const Duration(seconds: 30)) {
        await _updateNotification(snap, now);
      }

      final seen = _mon.lastSeen;
      if (seen != null &&
          now.difference(_lastPersist) >= const Duration(seconds: 30)) {
        _lastPersist = now;
        await LinkStateStore.saveLastSeen(seen);
      }

      _pushStatus(snap, now);
    } catch (e) {
      _log?.add('TICK_ERROR $e');
    } finally {
      _busy = false;
    }
  }

  void _sendHeartbeat() {
    final net = _net;
    if (net == null || _sock == null) return;
    _seq++;
    final targets = heartbeatTargets(net.wifiAddresses, _hostAddr?.address);
    final p = _packet(PacketType.hb, _seq);
    for (final t in targets) {
      final addr = InternetAddress.tryParse(t);
      if (addr != null) _send(p, addr, _cfg.port);
    }
    _sendNetRequest(DateTime.now());
  }

  Future<void> _refreshNetwork(DateTime now) async {
    _lastNetCheck = now;
    final fresh = await readNetwork();
    final changed = _net?.summary != fresh.summary;
    _net = fresh;
    if (changed) {
      _log?.add('NET ${fresh.summary} hotspot=${fresh.hotspotLikely}');
      if (_cfg.isClient) {
        // New network: forget the old host and rebind on the new interface.
        _hostAddr = null;
        _closeSocket();
      }
    }
    if (_cfg.isHost) {
      if (fresh.hotspotLikely) _hotspotSeenOn = true;
      // Only trust "hotspot off" once detection has worked at least once,
      // otherwise a detection miss would silence the host forever.
      _mon.hotspotOff = _hotspotSeenOn && !fresh.hotspotLikely;
    } else {
      _mon.hotspotOff = false;
    }
  }

  // ------------------------------------------------------------------- alarm

  Future<void> _applyPhase(MonitorSnapshot snap) async {
    final phase = snap.phase;
    if (phase == _lastPhase) return;
    final prev = _lastPhase;
    _lastPhase = phase;

    final peer = peerLabel(_cfg.role);
    final title = 'Your $peer is left behind!';
    final body = _cfg.isHost
        ? 'No signal from the photo phone (out of reach, or its app stopped). '
            'Tap to stop.'
        : 'Lost the calling phone\'s hotspot. Tap to stop.';

    try {
      switch (phase) {
        case AlarmPhase.none:
          await _alarm.cancelAll();
          if (prev != AlarmPhase.none) _log?.add('ALARM_CLEAR');
        case AlarmPhase.vibrating:
          await _alarm.showWarning(title, body);
          _log?.add('ALARM_VIBRATE');
        case AlarmPhase.ringing:
          await _alarm.cancelWarning();
          await _alarm.showRing(title, body);
          _log?.add('RING');
        case AlarmPhase.resting:
          await _alarm.cancelRing();
          _log?.add('AUTO_SILENCE');
        case AlarmPhase.acknowledged:
          await _alarm.cancelAll();
          _log?.add('ACK');
      }
    } catch (e) {
      _log?.add('ALARM_ERROR $e');
    }
  }

  void _logStateChange(MonitorSnapshot snap, DateTime now) {
    final prev = _lastState;
    switch (snap.state) {
      case LinkState.lost:
        _lostAt = now;
        _log?.add('LOST after=${snap.sinceSeen?.inSeconds ?? 0}s');
      case LinkState.connected:
        final lostAt = _lostAt;
        if (lostAt != null) {
          _log?.add('RECOVERED after=${now.difference(lostAt).inSeconds}s');
          _lostAt = null;
        } else {
          _log?.add('STATE connected (from ${prev?.name ?? 'start'})');
        }
      default:
        _log?.add('STATE ${snap.state.name}');
    }
  }

  // ------------------------------------------------------------- call alerts

  /// Host with call alerts on: listen to phone state. Otherwise stop.
  Future<void> _syncCallWatch() async {
    final want = _cfg.isHost && _cfg.callAlerts;
    _callIn.timeout =
        Duration(seconds: _cfg.alarmAfterSec < 15 ? 15 : _cfg.alarmAfterSec);
    if (want && _callSub == null) {
      final perms = await CallWatch.permissions();
      if (!perms.phoneState) {
        _log?.add('CALL_WATCH no phone permission (checklist step)');
      }
      _callSub = CallWatch.events().listen(
        _onPhoneEvent,
        onError: (Object e) => _log?.add('CALL_WATCH_ERROR $e'),
      );
      _log?.add('CALL_WATCH on');
    } else if (!want && _callSub != null) {
      await _callSub?.cancel();
      _callSub = null;
      _log?.add('CALL_WATCH off');
    }
  }

  void _onPhoneEvent(PhoneCallEvent e) {
    final now = DateTime.now();
    final event = switch (e.state) {
      PhoneCallState.ringing => PhoneEvent.ringing,
      PhoneCallState.offhook => PhoneEvent.offhook,
      PhoneCallState.idle => PhoneEvent.idle,
    };
    final wasRinging = _callOut.ringing;
    if (!_callOut.onPhoneEvent(event, now, number: e.number, name: e.name)) {
      return;
    }
    if (!wasRinging && _callOut.ringing) {
      _log?.add('CALL_RING photoPhoneKnown=${_clientAddr != null}');
    } else if (wasRinging && !_callOut.ringing) {
      _log?.add(event == PhoneEvent.offhook ? 'CALL_ANSWERED' : 'CALL_ENDED');
    }
    _sendCallState(now);
  }

  /// Host: send the current call state to the photo phone, if any.
  void _sendCallState(DateTime now) {
    final to = _clientAddr;
    if (to == null) return;
    final p = _callOut.outgoing(_cfg.deviceId, now);
    if (p != null) _sendRaw(p.encode(_cfg.pairingCode), to, _clientPort);
  }

  Future<void> _onCallPacket(CallPacket p) async {
    final now = DateTime.now();
    if (_cfg.isHost && p.type == CallPacketType.cmd) {
      final call = _callOut.current;
      if (!_callOut.ringing || call?.id != p.callId) return;
      // The client repeats commands: act once per call.
      if (_callCmdDone == p.callId) return;
      _callCmdDone = p.callId;
      switch (p.command) {
        case 'reject':
          final ok = await CallWatch.endCall();
          _log?.add('CALL_REJECT_FROM_PEER ok=$ok');
        case 'answer':
          final ok = await CallWatch.answerCall();
          _log?.add('CALL_ANSWER_FROM_PEER ok=$ok');
          if (!ok) _callOut.setNote(p.callId, 'answer:failed');
        case 'busy':
          final ok = await CallWatch.endCall();
          final text = (p.text == null || p.text!.trim().isEmpty)
              ? _cfg.busyMessage
              : p.text!;
          final sms = await CallWatch.sendSms(call?.number, text);
          _callOut.setNote(p.callId, 'sms:$sms');
          _log?.add('CALL_BUSY_FROM_PEER rejected=$ok sms=$sms');
      }
      _sendCallState(DateTime.now());
    } else if (_cfg.isClient && p.type == CallPacketType.call) {
      if (!_cfg.callAlerts) return;
      await _applyCall(_callIn.onPacket(p, now));
      await _showCallNote(p);
    }
  }

  int? _callCmdDone; // host: call id a command was already applied to
  int? _noteShownFor; // client: call id whose result was already shown

  /// Client: tell the user how Answer / Busy went on the calling phone.
  Future<void> _showCallNote(CallPacket p) async {
    final note = p.note;
    if (note == null || _noteShownFor == p.callId) return;
    _noteShownFor = p.callId;
    final who = p.name ?? p.number ?? 'the caller';
    final (String title, String body) = switch (note) {
      'sms:sent' => ('Busy message sent', 'Texted $who from the calling phone.'),
      'sms:nonumber' => (
          'Call rejected, no message sent',
          'The number was hidden or unknown.'
        ),
      'sms:noperm' => (
          'Call rejected, no message sent',
          'Calling phone: checklist > Call alerts permissions > allow SMS.'
        ),
      'answer:failed' => (
          'Could not answer',
          'Pick up on the calling phone. ($who)'
        ),
      _ => ('Call rejected, message failed', 'Could not text $who.'),
    };
    _log?.add('CALL_NOTE $note');
    try {
      await _alarm.showMissed(title, body);
    } catch (_) {}
  }

  /// Client: send a call command to the host (UDP: a few copies).
  Future<bool> _sendCallCmd(String command, {String? text}) async {
    final id = command == 'answer' ? _callIn.answer() : _callIn.reject();
    final host = _hostAddr;
    if (id == null) return false;
    await _alarm.cancelCall();
    if (host != null) {
      final msg = CallPacket.cmd(
        deviceId: _cfg.deviceId,
        callId: id,
        command: command,
        text: text,
      ).encode(_cfg.pairingCode);
      for (var i = 0; i < 3; i++) {
        _sendRaw(msg, host, _cfg.port);
      }
    }
    _log?.add('CALL_${command.toUpperCase()} sent=${host != null}');
    await _syncCallButtons();
    return true;
  }

  /// Client: turn a relay decision into notifications.
  Future<void> _applyCall(CallUpdate u) async {
    if (u.action == CallAction.none) return;
    final call = u.call;
    try {
      switch (u.action) {
        case CallAction.none:
          break;
        case CallAction.ring:
          _log?.add('CALL_ALERT');
          await _showCall(call!);
        case CallAction.update:
          await _showCall(call!);
        case CallAction.stop:
          await _alarm.cancelCall();
          _log?.add('CALL_ALERT_STOP');
        case CallAction.missed:
          await _alarm.cancelCall();
          if (call != null) {
            final detail = call.detail;
            await _alarm.showMissed(
              'Missed call: ${call.caller}',
              'On the calling phone at ${formatClock(DateTime.now())}'
                  '${detail != null ? ' · $detail' : ''}',
            );
          }
          _log?.add('CALL_MISSED');
      }
    } catch (e) {
      _log?.add('CALL_ALERT_ERROR $e');
    }
    await _syncCallButtons();
  }

  Future<void> _showCall(CallInfo call) async {
    final detail = call.detail;
    await _alarm.showCall(
      call.caller,
      'Calling your calling phone${detail != null ? ' · $detail' : ''}',
    );
  }

  /// Swap the status notification's buttons while a call rings.
  Future<void> _syncCallButtons() async {
    final want = _callIn.active;
    if (want == _callButtonsShown) return;
    _callButtonsShown = want;
    try {
      await FlutterForegroundTask.updateService(
        notificationButtons: want ? callButtons : alarmButtons,
      );
    } catch (_) {}
  }

  Map<String, Object?>? get _callStatus {
    if (_cfg.isClient) {
      final c = _callIn.current;
      if (c == null) return null;
      return <String, Object?>{
        'id': c.id,
        'caller': c.caller,
        'detail': c.detail,
        'silenced': _callIn.silenced,
      };
    }
    final c = _callOut.current;
    if (c == null || !_callOut.ringing) return null;
    return <String, Object?>{'id': c.id, 'caller': c.caller};
  }

  // -------------------------------------------------------------- photo sync

  /// Host: accept photos while photo sync is on.
  Future<void> _syncPhotoServer() async {
    if (_cfg.isHost && _cfg.photoSync && _cfg.isConfigured) {
      await _photoIn.start(
        port: _cfg.port,
        code: _cfg.pairingCode,
        deviceId: _cfg.deviceId,
      );
    } else if (_photoIn.running) {
      await _photoIn.stop();
    }
  }

  /// Client: every 15 s while the calling phone answers, send new photos.
  void _maybeSendPhotos(MonitorSnapshot snap, DateTime now) {
    if (!_cfg.isClient || !_cfg.photoSync || _photoOut.busy) return;
    final host = _hostAddr;
    final since = snap.sinceSeen;
    if (host == null || since == null) return;
    if (since > Duration(seconds: _cfg.intervalSec * 2 + 2)) return;
    if (now.difference(_lastPhotoRun) < const Duration(seconds: 15)) return;
    _lastPhotoRun = now;
    unawaited(_photoOut.run(
      host: host,
      port: _cfg.port,
      code: _cfg.pairingCode,
      deviceId: _cfg.deviceId,
    ));
  }

  void _onPhotoSaved(String name) {
    final now = DateTime.now();
    final prev = _lastPhotoNotif;
    // A new batch after a quiet half hour starts the count again.
    if (prev == null || now.difference(prev) > const Duration(minutes: 30)) {
      _photosUnseen = 0;
    }
    _photosUnseen++;
    _lastPhotoNotif = now;
    unawaited(_alarm
        .showPhotos(
          _photosUnseen == 1
              ? 'New photo from the photo phone'
              : '$_photosUnseen new photos from the photo phone',
          'Gallery > album "Photo phone" · latest $name',
        )
        .catchError((Object _) {}));
  }

  DateTime? _lastPhotoNotif;

  Map<String, Object?>? get _photoStatus {
    if (!_cfg.photoSync) return null;
    if (_cfg.isClient) return _photoOut.status;
    if (_cfg.isHost) return _photoIn.status;
    return null;
  }

  // ------------------------------------------------------------ network mode

  /// Host, every 5 s: read the radio, run the 5G-only guard.
  Future<void> _netTick(MonitorSnapshot? snap, DateTime now,
      {bool force = false}) async {
    if (!force &&
        now.difference(_lastNetCheck0) < const Duration(seconds: 5)) {
      return;
    }
    _lastNetCheck0 = now;
    // Notify the moment Shizuku stops, while network control is in use.
    final watch = _cfg.netControl || _nrGuard.active;
    if (watch != _shizukuWatch) {
      _shizukuWatch = watch;
      await NetControl.watchShizuku(watch);
    }
    // The guard runs even with the feature off: it is the safety net.
    if (!_cfg.netControl && !_nrGuard.active) {
      _radio = null;
      return;
    }
    final r = await NetControl.status();
    _radio = r;
    if (r.shizuku != _lastShizuku) {
      _log?.add('SHIZUKU ${r.shizuku}');
      _lastShizuku = r.shizuku;
    }
    // Shizuku stopped: try to start it again by ourselves, at most every
    // 2 min, and not while the last try needs the user (no port / no tap).
    if (r.shizuku == 'off' &&
        !_shizukuAutoOff &&
        !_shizukuStarting &&
        now.difference(_lastShizukuStart) >= const Duration(minutes: 2)) {
      unawaited(_startShizukuHere('auto'));
    }
    if (r.mode != null && r.mode != _lastNetMode) {
      _log?.add('NET_MODE now=${r.mode} signal=${r.rat ?? '?'}');
      _lastNetMode = r.mode;
    }

    final wasActive = _nrGuard.active;
    final reason = _nrGuard.check(
      now,
      mode: r.mode,
      inService: r.inService,
      linkLost: snap?.state == LinkState.lost,
    );
    if (wasActive && !_nrGuard.active) {
      // Changed elsewhere (4636 or Settings): stop watching.
      _log?.add('NET_MODE changed outside the app to ${r.mode}');
      await _saveGuard();
      return;
    }
    if (reason == null) return;

    final err = await NetControl.setMode(kFallbackMode.wire);
    if (err == null) {
      _nrGuard.clear();
      await _saveGuard();
      _netNote = '5G only ended ($reason) at ${formatClock(now)}: '
          'back to ${kFallbackMode.label}';
      _netError = null;
      _netFallbackFailLogged = false;
      _log?.add('NET_MODE_FALLBACK reason=$reason');
      _radio = await NetControl.status();
    } else if (!_netFallbackFailLogged) {
      _netFallbackFailLogged = true;
      _netError = 'Could not leave 5G only ($reason): $err';
      _log?.add('NET_MODE_FALLBACK_FAIL reason=$reason err=$err');
    }
  }

  Future<void> _saveGuard() async {
    await NrOnlyStore.save(_nrGuard.until);
    await NetControl.setShutdownRevert(_nrGuard.active);
  }

  /// Host: switch this phone's mode (asked by the photo phone or own UI).
  Future<void> _applyNetMode(NetMode mode, int minutes, String from) async {
    final now = DateTime.now();
    if (!_cfg.netControl) {
      _netError = 'Network control is off in Settings on the calling phone';
      return;
    }
    final err = await NetControl.setMode(mode.wire);
    if (err != null) {
      _netError = 'Could not switch to ${mode.label}: $err';
      _log?.add('NET_MODE_SET_FAIL mode=${mode.wire} from=$from err=$err');
    } else {
      _netError = null;
      if (mode == NetMode.nr) {
        _nrGuard.start(now, Duration(minutes: minutes.clamp(1, 1440)));
        _netNote = null;
      } else {
        _nrGuard.clear();
      }
      await _saveGuard();
      _log?.add('NET_MODE_SET mode=${mode.wire} from=$from'
          '${mode == NetMode.nr ? ' minutes=$minutes' : ''}');
    }
    await _netTick(null, now, force: true);
  }

  NetStatus get _localNetStatus {
    final r = _radio;
    return NetStatus(
      shizuku: !_cfg.netControl ? 'disabled' : (r?.shizuku ?? 'unknown'),
      mode: r?.mode,
      voice: r?.voice,
      data: r?.data,
      rat: r?.rat,
      revertAtMs: _nrGuard.until?.millisecondsSinceEpoch,
      note: _netNote,
      error: _netError ?? r?.error,
    );
  }

  /// Host: repeat the network state with every ACK.
  void _sendNetStatus() {
    final to = _clientAddr;
    if (to == null) return;
    final p = NetPacket.status(
      deviceId: _cfg.deviceId,
      reqId: _netLastReqId,
      status: _localNetStatus,
    );
    _sendRaw(p.encode(_cfg.pairingCode), to, _clientPort);
  }

  /// Client: (re)send the pending request with each heartbeat.
  void _sendNetRequest(DateTime now) {
    final host = _hostAddr;
    final p = _netReq.due(now);
    if (p == null || host == null) return;
    _sendRaw(p.encode(_cfg.pairingCode), host, _cfg.port);
  }

  Future<void> _onNetPacket(NetPacket p, Datagram d) async {
    if (_cfg.isHost && p.type == NetPacketType.set) {
      // The client repeats a request until confirmed: apply it once.
      if (p.reqId > _netLastReqId) {
        _netLastReqId = p.reqId;
        await _applyNetMode(p.mode!, p.minutes, 'photo phone');
      }
      _sendNetStatus();
    } else if (_cfg.isClient && p.type == NetPacketType.status) {
      _netRemote = p.status;
      _netRemoteAt = DateTime.now();
      _netReq.confirmed(p.reqId);
      final st = p.status;
      if (st != null) await _syncRemoteShizukuAlert(st.shizuku);
    }
  }

  /// Client: tell this phone's user when the calling phone's Shizuku stops.
  Future<void> _syncRemoteShizukuAlert(String s) async {
    // 'disabled' / 'unknown' say nothing about Shizuku itself.
    final down = _cfg.netControl &&
        const <String>{'off', 'noperm', 'old', 'missing'}.contains(s);
    if (s != 'ok' && !down) return;
    if (down == _remoteShizukuAlert) return;
    _remoteShizukuAlert = down;
    try {
      if (down) {
        _log?.add('SHIZUKU_REMOTE $s');
        await _alarm.showShizukuDown(
          'Shizuku stopped on the calling phone',
          '${shizukuLabel(s)}. Network switching from here will not work '
              'until it is started again on that phone.',
        );
      } else {
        _log?.add('SHIZUKU_REMOTE ok');
        await _alarm.cancelShizukuDown();
      }
    } catch (e) {
      _log?.add('SHIZUKU_REMOTE_ERROR $e');
    }
  }

  Map<String, Object?>? _netStatusFor(DateTime now) {
    if (!_cfg.netControl) return null;
    if (_cfg.isHost) return <String, Object?>{..._localNetStatus.toJson()};
    final st = _netRemote;
    final at = _netRemoteAt;
    return <String, Object?>{
      if (st != null) ...st.toJson(),
      'age': at == null ? null : now.difference(at).inSeconds,
      'waiting': _netReq.waiting,
      'pending': _netReq.pendingMode?.wire,
      'failed': _netReq.failed,
    };
  }

  // ------------------------------------------------------------- remote lock

  /// The other phone's address, as far as we know it.
  (InternetAddress, int)? get _peerTarget {
    final to = _cfg.isHost ? _clientAddr : _hostAddr;
    final port = _cfg.isHost ? _clientPort : _cfg.port;
    if (to == null || port == 0) return null;
    return (to, port);
  }

  /// Send (or repeat) pending lock / start-Shizuku requests to the other phone.
  void _sendLock(DateTime now) {
    for (final out in <LockRequester>[_lockOut, _shizukuOut]) {
      final wasSending = out.sending;
      final p = out.due(_cfg.deviceId, now);
      if (wasSending && !out.sending) {
        _log?.add('${_tag(out.action)}_RESULT ${out.state}');
      }
      if (p == null) continue;
      final t = _peerTarget;
      if (t == null) continue; // keep trying until it gives up
      _sendRaw(p.encode(_cfg.pairingCode), t.$1, t.$2);
    }
  }

  static String _tag(RemoteAction a) =>
      a == RemoteAction.lock ? 'LOCK' : 'SHIZUKU_START';

  Future<void> _onLockPacket(LockPacket p, Datagram d) async {
    final now = DateTime.now();
    if (p.type == LockPacketType.result) {
      for (final out in <LockRequester>[_lockOut, _shizukuOut]) {
        if (out.answered(p, now)) {
          _log?.add('${_tag(out.action)}_RESULT ${p.result}');
        }
      }
      return;
    }
    final action = p.action!;
    // The sender repeats until answered: act once, answer every copy.
    if (p.reqId != (_cmdInReqId[action] ?? 0)) {
      if (p.reqId < (_cmdInReqId[action] ?? 0)) return; // late older copy
      _cmdInReqId[action] = p.reqId;
      _cmdInResult[action] = null;
      final String result;
      if (action == RemoteAction.lock) {
        final err = await NetControl.lockScreen();
        result = err ?? 'ok';
        if (err == 'noaccess') _lockReady = false;
        _log?.add('LOCK_BY_PEER result=$result');
      } else {
        result = await _startShizukuHere('photo phone');
      }
      _cmdInResult[action] = result;
    }
    final result = _cmdInResult[action];
    if (result == null) return; // still working; answer the next copy
    final r = LockPacket.result(
        deviceId: _cfg.deviceId, reqId: p.reqId, result: result);
    _sendRaw(r.encode(_cfg.pairingCode), d.address, d.port);
  }

  /// Calling phone: start Shizuku through its own adbd. Returns the result.
  Future<String> _startShizukuHere(String from) async {
    if (!_cfg.isHost) return 'nothost';
    if (_shizukuStarting) return 'busy';
    _shizukuStarting = true;
    _lastShizukuStart = DateTime.now();
    _log?.add('SHIZUKU_START from=$from');
    final String? err;
    try {
      err = await NetControl.startShizuku();
    } finally {
      _shizukuStarting = false;
    }
    final result = err ?? 'ok';
    _log?.add('SHIZUKU_START_RESULT $result');
    // Auto-restart would just repeat the prompt or the refusal: stop until
    // a manual start works.
    _shizukuAutoOff = err == 'noport' || err == 'noauth';
    if (err == null) {
      _shizukuAutoOff = false;
      // Let the server come up, then read the new state.
      await Future<void>.delayed(const Duration(seconds: 2));
      await _netTick(null, DateTime.now(), force: true);
    }
    return result;
  }

  // ----------------------------------------------------------------- battery

  /// Every 5 s: read this phone's battery and send it to the other phone.
  Future<void> _batteryTick(DateTime now) async {
    if (now.difference(_lastBat) < const Duration(seconds: 5)) return;
    _lastBat = now;
    final info = BatteryInfo.fromJson(await NetControl.battery());
    _batOwn = info;
    if (info.isEmpty) return;
    final to = _cfg.isHost ? _clientAddr : _hostAddr;
    final port = _cfg.isHost ? _clientPort : _cfg.port;
    if (to == null || port == 0) return;
    final p = BatteryPacket(
      deviceId: _cfg.deviceId,
      readAtMs: now.millisecondsSinceEpoch,
      info: info,
    );
    _sendRaw(p.encode(_cfg.pairingCode), to, port);
  }

  Map<String, Object?> _batteryStatus(DateTime now) {
    final at = _batPeerAt;
    return <String, Object?>{
      'own': _batOwn?.toJson(),
      'peer': _batPeer?.toJson(),
      'peerAge': at == null ? null : now.difference(at).inSeconds,
    };
  }

  // ---------------------------------------------------------------- outputs

  String _notifText(MonitorSnapshot snap, DateTime now) {
    final buf = StringBuffer(stateLabel(snap.state));
    final since = snap.sinceSeen;
    if (since != null && snap.state != LinkState.connected) {
      buf.write(' · seen ${formatAgo(since)}');
    }
    final until = snap.pausedUntil;
    if (until != null) buf.write(' · until ${formatClock(until)}');
    return buf.toString();
  }

  Future<void> _updateNotification(MonitorSnapshot snap, DateTime now) async {
    _lastNotif = now;
    await FlutterForegroundTask.updateService(
      notificationTitle: 'Phone Link · ${roleLabel(_cfg.role)}',
      notificationText: _notifText(snap, now),
    );
  }

  String get _hotspotText {
    if (!_cfg.isHost) return 'n/a';
    final net = _net;
    if (net == null) return 'unknown';
    if (net.hotspotLikely) return 'on';
    return _hotspotSeenOn ? 'off' : 'not detected';
  }

  void _pushStatus(MonitorSnapshot snap, DateTime now) {
    FlutterForegroundTask.sendDataToMain(<String, Object?>{
      'state': snap.state.name,
      'phase': snap.phase.name,
      'sinceMs': snap.sinceSeen?.inMilliseconds,
      'pausedUntil': snap.pausedUntil?.millisecondsSinceEpoch,
      'peerId': _peerId,
      'net': _net?.summary ?? '',
      'hotspot': _hotspotText,
      'role': _cfg.role,
      'socket': _sock != null,
      'alarmAfterSec': _cfg.alarmAfterSec,
      'call': _callStatus,
      'photos': _photoStatus,
      'netMode': _netStatusFor(now),
      'battery': _batteryStatus(now),
      'lock': <String, Object?>{
        'state': _lockOut.state,
        'atMs': _lockOut.stateAt?.millisecondsSinceEpoch,
        'ready': _lockReady,
      },
      'shizukuStart': <String, Object?>{
        'state': _shizukuStarting ? 'sending' : _shizukuOut.state,
        'atMs': _shizukuOut.stateAt?.millisecondsSinceEpoch,
      },
      'ts': now.millisecondsSinceEpoch,
    });
  }

  // ---------------------------------------------------------------- commands

  Future<void> _handleCommand(Object data) async {
    if (data is! Map) return;
    final cmd = data['cmd'];
    final now = DateTime.now();

    switch (cmd) {
      case 'stopAlarm':
        _mon.acknowledge(now);
        _log?.add('STOP_BY_USER');
      case 'snooze':
        final minutes = (data['minutes'] as num?)?.toInt() ?? 30;
        _mon.pause(now.add(Duration(minutes: minutes)), now);
        _log?.add('SNOOZE minutes=$minutes');
      case 'snoozeUntil':
        final ms = (data['until'] as num?)?.toInt();
        if (ms != null) {
          _mon.pause(DateTime.fromMillisecondsSinceEpoch(ms), now);
          _log?.add('SNOOZE until=${DateTime.fromMillisecondsSinceEpoch(ms)}');
        }
      case 'resume':
        _mon.resume(now);
        _log?.add('RESUME');
      case 'reload':
        final oldRole = _cfg.role;
        final oldCode = _cfg.pairingCode;
        _cfg = await ConfigStore.load();
        _mon.settings = _cfg.monitorSettings;
        if (_cfg.role != oldRole || _cfg.pairingCode != oldCode) {
          _mon.disarm();
          _mon.hotspotOff = false;
          _peerId = null;
          _hostAddr = null;
          _hotspotSeenOn = false;
          _lostAt = null;
          _clientAddr = null;
          await LinkStateStore.clear();
          _closeSocket();
        }
        if (!_cfg.isClient || !_cfg.callAlerts) {
          await _applyCall(_callIn.reset());
        }
        await _syncCallWatch();
        await _syncPhotoServer();
        _log?.add('RELOAD role=${_cfg.role}');
        await _refreshNetwork(now);
        await _ensureSocket();
      case 'testAlarm':
        _log?.add('TEST_ALARM');
        await _alarm.showRing(
          'Test alarm',
          'This is how the alarm sounds. It stops in 5 seconds.',
        );
        unawaited(Future<void>.delayed(const Duration(seconds: 5), () async {
          if (_lastPhase != AlarmPhase.ringing) await _alarm.cancelRing();
        }));
      case 'rejectCall':
        await _sendCallCmd('reject');
      case 'answerCall':
        await _sendCallCmd('answer');
      case 'busyCall':
        await _sendCallCmd('busy', text: _cfg.busyMessage);
      case 'silenceCall':
        if (_callIn.silence()) {
          await _alarm.cancelCall();
          _log?.add('CALL_SILENCE');
        }
      case 'testCall':
        _log?.add('TEST_CALL');
        await _alarm.showCall(
          'Test call',
          'This is how a call to the calling phone rings here. '
              'It stops in 5 seconds.',
        );
        unawaited(Future<void>.delayed(const Duration(seconds: 5), () async {
          if (!_callIn.active) await _alarm.cancelCall();
        }));
      case 'photoResend':
        final from = (data['fromMs'] as num?)?.toInt() ?? 0;
        if (_cfg.isClient) {
          await _photoOut.restartFrom(from);
          _lastPhotoRun = _epoch; // start right away if linked
        }
      case 'netSet':
        final mode = NetMode.parse(data['mode']);
        final minutes = (data['minutes'] as num?)?.toInt() ?? 30;
        if (mode == null) break;
        if (_cfg.isHost) {
          await _applyNetMode(mode, minutes, 'this phone');
        } else if (_cfg.isClient) {
          _netReq.request(_cfg.deviceId, mode, minutes, now);
          _log?.add('NET_MODE_ASK mode=${mode.wire}'
              '${mode == NetMode.nr ? ' minutes=$minutes' : ''}');
          _sendNetRequest(now);
        }
      case 'lockPeer':
        _lockOut.request(now);
        _log?.add('LOCK_ASK');
        _sendLock(now);
      case 'startShizuku':
        if (_cfg.isHost) {
          // Runs here; don't block the tick while it waits for adbd.
          // (Status shows 'sending' from _shizukuStarting meanwhile.)
          unawaited(_startShizukuHere('this phone').then((r) {
            _shizukuOut.done(r, DateTime.now());
          }));
        } else {
          _shizukuOut.request(now);
          _log?.add('SHIZUKU_START_ASK');
          _sendLock(now);
        }
      case 'lockReadyCheck':
        _lastLockReadyCheck = _epoch; // re-read on this tick
      case 'status':
        break;
      default:
        return;
    }
    await _tick();
  }
}
