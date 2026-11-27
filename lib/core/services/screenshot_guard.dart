import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../security/key_hierarchy_manager.dart';
import '../theme/anchor_colors.dart';
import 'vault_repository.dart';

/// Screen-capture detection (data-loss prevention): when a screenshot is taken
/// while the vault is open, warn the user and record it in the tamper-evident
/// audit log. iOS reports screenshots after they happen; apps can't block them.
class ScreenshotGuard {
  ScreenshotGuard._();

  static const channel = MethodChannel('anchor/screen_events');
  static final messengerKey = GlobalKey<ScaffoldMessengerState>();

  static void install() {
    channel.setMethodCallHandler((call) async {
      if (call.method == 'screenshot') await onScreenshot();
    });
  }

  static Future<void> onScreenshot() async {
    if (!KeyHierarchyManager().isVaultUnlocked) return; // nothing sensitive on screen
    messengerKey.currentState?.showSnackBar(const SnackBar(
      key: ValueKey('screenshot-warning'),
      duration: Duration(seconds: 5),
      backgroundColor: AnchorColors.alertCoral,
      content: Text('Screenshot detected. It may contain vault data, and it was recorded in your security audit log.'),
    ));
    await VaultRepository().logEvent('SCREENSHOT_TAKEN');
  }
}
