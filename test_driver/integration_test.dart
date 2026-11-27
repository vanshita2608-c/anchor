import 'dart:io';
import 'package:integration_test/integration_test_driver_extended.dart';

/// Runs on the host during `flutter drive` and saves screenshots the test takes.
Future<void> main() => integrationDriver(
      onScreenshot: (String name, List<int> bytes, [Map<String, Object?>? args]) async {
        final dir = Directory(Platform.environment['E2E_SHOT_DIR'] ?? 'build/e2e_screenshots')..createSync(recursive: true);
        File('${dir.path}/$name.png').writeAsBytesSync(bytes);
        return true;
      },
    );
