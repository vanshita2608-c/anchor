import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Bridge to the Secure Enclave code in ios/Runner/AppDelegate.swift.
/// Everywhere else (Android, the iOS Simulator, tests) it reports unavailable
/// and callers fall back to the Keychain.
class SecureEnclave {
  SecureEnclave._();

  static const _channel = MethodChannel('anchor/secure_enclave');

  static Future<bool> isAvailable() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.iOS) return false;
    try {
      return await _channel.invokeMethod<bool>('isAvailable') ?? false;
    } catch (_) {
      return false;
    }
  }

  /// Encrypts [data] to a new hardware key bound to the current Face ID.
  static Future<Uint8List> wrap(String tag, Uint8List data) async =>
      (await _channel.invokeMethod<Uint8List>('wrap', {'tag': tag, 'data': data}))!;

  /// Decrypts inside the Secure Enclave. Shows the Face ID prompt; throws if
  /// it's cancelled, fails, or the enrolled faces changed.
  static Future<Uint8List> unwrap(String tag, Uint8List data, {required String reason}) async =>
      (await _channel.invokeMethod<Uint8List>('unwrap', {'tag': tag, 'data': data, 'reason': reason}))!;

  static Future<void> delete(String tag) async {
    try {
      await _channel.invokeMethod('delete', {'tag': tag});
    } catch (_) {}
  }
}
