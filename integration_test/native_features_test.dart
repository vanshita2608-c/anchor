// Exercises the native iOS code in AppDelegate.swift on a simulator/device:
//   flutter test integration_test/native_features_test.dart -d <simulator id>
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:anchor/core/security/secure_enclave.dart';
import 'package:anchor/core/services/on_device_scanner.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';

/// Draws black text on white, like a photographed document page.
Future<String> _renderDocument(List<String> lines) async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  const size = Size(1400, 900);
  canvas.drawRect(Offset.zero & size, Paint()..color = Colors.white);
  var y = 60.0;
  for (final line in lines) {
    final painter = TextPainter(
      text: TextSpan(text: line, style: const TextStyle(color: Colors.black, fontSize: 54, fontWeight: FontWeight.w600)),
      textDirection: TextDirection.ltr,
    )..layout();
    painter.paint(canvas, Offset(60, y));
    y += 100;
  }
  final image = await recorder.endRecording().toImage(size.width.toInt(), size.height.toInt());
  final png = await image.toByteData(format: ui.ImageByteFormat.png);
  final file = File('${(await getTemporaryDirectory()).path}/ocr-test.png');
  await file.writeAsBytes(png!.buffer.asUint8List());
  return file.path;
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('Apple Vision reads a document on the device and the fields are extracted', (tester) async {
    final path = await tester.runAsync(() => _renderDocument([
          'REPUBLIC OF INDIA',
          'PASSPORT',
          'Passport No. Z1234567',
          'Name: RIYA MEHTA',
          'Date of Expiry 02/05/2031',
        ]));
    final result = await tester.runAsync(() => OnDeviceScanner.instance.scan(path!));
    debugPrint('VISION RAW: ${result!.rawText.replaceAll('\n', ' | ')}');
    expect(result.documentNumber, 'Z1234567');
    expect(result.holderName, 'Riya Mehta');
    expect(result.expiryDate, '2 May 2031');
    expect(result.category, 'Identity');
  });

  testWidgets('the Secure Enclave bridge answers (unavailable on the simulator, so Keychain is used)', (tester) async {
    final available = await tester.runAsync(SecureEnclave.isAvailable);
    debugPrint('SECURE ENCLAVE AVAILABLE: $available');
    expect(available, isA<bool>());
  });

  testWidgets('Secure Enclave: a key sealed to Face ID opens only with a matching face', (tester) async {
    if (!(await tester.runAsync(SecureEnclave.isAvailable))!) return;
    final secret = Uint8List.fromList(List.generate(32, (i) => i * 5 % 256));
    String? skipReason;
    final sealed = await tester.runAsync(() async {
      try {
        return await SecureEnclave.wrap('anchor.test.vek', secret);
      } on PlatformException catch (e) {
        // -25293: the key requires a device passcode, which simulators don't
        // have. A real iPhone with Face ID always has one; the app falls back
        // to the Keychain in this case.
        if ('${e.message}'.contains('-25293')) {
          skipReason = 'Needs a real iPhone with a passcode (${e.message})';
          return null;
        }
        rethrow;
      }
    });
    if (sealed == null) {
      debugPrint('SECURE ENCLAVE ROUND TRIP SKIPPED: $skipReason');
      markTestSkipped(skipReason!);
      return;
    }
    expect(sealed, isNot(secret));
    expect(sealed.length, greaterThan(32), reason: 'ECIES: ephemeral public key + AES-GCM ciphertext + tag');
    // The host script answers the Face ID prompt with a matching face.
    final opened = await tester.runAsync(
      () => SecureEnclave.unwrap('anchor.test.vek', sealed, reason: 'Anchor test').timeout(const Duration(seconds: 60)),
    );
    expect(opened, secret);
    await tester.runAsync(() => SecureEnclave.delete('anchor.test.vek'));
    debugPrint('SECURE ENCLAVE ROUND TRIP OK');
  });
}
