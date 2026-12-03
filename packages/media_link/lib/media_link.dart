import 'package:flutter/services.dart';

/// Shared-storage helpers for photo sync (see MediaLinkPlugin.kt).
class MediaLink {
  static const MethodChannel _methods = MethodChannel('phone_link/media');

  /// Shared storage root, e.g. /storage/emulated/0.
  static Future<String> storageRoot() async {
    try {
      final r = await _methods.invokeMethod<String>('storageRoot');
      if (r != null && r.isNotEmpty) return r;
    } catch (_) {}
    return '/storage/emulated/0';
  }

  /// Photos and videos read permission (photo phone).
  static Future<bool> canReadMedia() async {
    try {
      return await _methods.invokeMethod<bool>('canReadMedia') ?? false;
    } catch (_) {
      return false;
    }
  }

  /// Tells the gallery about a file this app just wrote (calling phone).
  static Future<bool> scanFile(String path, String? mime) async {
    try {
      return await _methods.invokeMethod<bool>(
            'scanFile',
            <String, Object?>{'path': path, 'mime': mime},
          ) ??
          false;
    } catch (_) {
      return false;
    }
  }
}
