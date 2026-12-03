import 'package:flutter/services.dart';

/// Phone state of this phone, as reported by Android.
enum PhoneCallState { idle, ringing, offhook }

class PhoneCallEvent {
  const PhoneCallEvent(this.state, {this.number, this.name});

  final PhoneCallState state;

  /// Caller number. Needs READ_CALL_LOG; null on the first of Android's two
  /// broadcasts for the same ring.
  final String? number;

  /// Contact name. Needs READ_CONTACTS.
  final String? name;
}

class CallPermissions {
  const CallPermissions({
    required this.phoneState,
    required this.callLog,
    required this.contacts,
    required this.answer,
    required this.sms,
  });

  final bool phoneState;
  final bool callLog;
  final bool contacts;
  final bool answer;

  /// SEND_SMS, for the "busy" message.
  final bool sms;

  bool get all => phoneState && callLog && contacts && answer && sms;
}

class CallWatch {
  static const MethodChannel _methods = MethodChannel('phone_link/call');
  static const EventChannel _events = EventChannel('phone_link/call_events');

  static Stream<PhoneCallEvent> events() =>
      _events.receiveBroadcastStream().where((e) => e is Map).map((e) {
        final m = e as Map;
        final state = switch (m['state']) {
          'ringing' => PhoneCallState.ringing,
          'offhook' => PhoneCallState.offhook,
          _ => PhoneCallState.idle,
        };
        return PhoneCallEvent(
          state,
          number: m['number'] as String?,
          name: m['name'] as String?,
        );
      });

  /// Rejects the ringing call (or hangs up). Android 9+ with ANSWER_PHONE_CALLS.
  static Future<bool> endCall() async {
    try {
      return await _methods.invokeMethod<bool>('endCall') ?? false;
    } catch (_) {
      return false;
    }
  }

  /// Picks up the ringing call on this phone.
  static Future<bool> answerCall() async {
    try {
      return await _methods.invokeMethod<bool>('answerCall') ?? false;
    } catch (_) {
      return false;
    }
  }

  /// Texts [number]. Returns sent | nonumber | noperm | failed.
  static Future<String> sendSms(String? number, String text) async {
    try {
      return await _methods.invokeMethod<String>(
            'sendSms',
            <String, Object?>{'number': number, 'text': text},
          ) ??
          'failed';
    } catch (_) {
      return 'failed';
    }
  }

  static Future<CallPermissions> permissions() async {
    try {
      final m = await _methods.invokeMapMethod<String, Object?>('permissions');
      bool b(String k) => m?[k] == true;
      return CallPermissions(
        phoneState: b('phoneState'),
        callLog: b('callLog'),
        contacts: b('contacts'),
        answer: b('answer'),
        sms: b('sms'),
      );
    } catch (_) {
      return const CallPermissions(
        phoneState: false,
        callLog: false,
        contacts: false,
        answer: false,
        sms: false,
      );
    }
  }
}
