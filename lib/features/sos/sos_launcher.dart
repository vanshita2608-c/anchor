import 'dart:async';

import 'package:app_links/app_links.dart';
import 'package:flutter/material.dart';

import '../../core/security/key_hierarchy_manager.dart';
import '../../core/services/sos_service.dart';
import '../../shared/widgets/anchor_nav_shell.dart';
import 'sos_alert_screen.dart';
import 'sos_screen.dart';

/// Opens the SOS screen from anywhere: the in-app button, the lock screen,
/// or the `anchor://sos` link that an iPhone Back Tap / Action Button /
/// Siri shortcut (or an Android home-screen shortcut) opens.
class SosLauncher {
  SosLauncher._();

  /// The app's navigator, so SOS can open over whatever is showing.
  static final GlobalKey<NavigatorState> navigatorKey = GlobalKey<NavigatorState>();

  static const String link = 'anchor://sos';

  static bool _ready = false;
  static int? _pendingCountdown;
  static bool _screenOpen = false;
  static bool _openedWhileLocked = false;
  static StreamSubscription<Uri>? _links;

  /// True while SOS is showing or about to: the lock screen holds back its
  /// own Face ID prompt, and auto-lock is skipped, so nothing replaces it.
  static bool get busy => _screenOpen || _pendingCountdown != null || SosService().isActive;

  /// Call once at start-up.
  static void init() {
    _links ??= AppLinks().uriLinkStream.listen(handleLink, onError: (Object e) => debugPrint('SOS link notice: $e'));
    SosService.onIncomingAlert = showAlert;
  }

  static void handleLink(Uri uri) {
    if (uri.scheme == 'anchor' && (uri.host == 'sos' || uri.path.replaceAll('/', '') == 'sos')) {
      open(countdownSeconds: 5);
    }
  }

  /// Called by the first real screen after the splash (lock screen, sign-in
  /// or home), so a link that cold-started the app isn't replaced by it.
  static void markReady() {
    if (_ready) return;
    _ready = true;
    final pending = _pendingCountdown;
    if (pending != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _pendingCountdown = null;
        open(countdownSeconds: pending);
      });
    }
  }

  /// [countdownSeconds] gives time to cancel an accidental trigger.
  static void open({int countdownSeconds = 5}) {
    if (_screenOpen) return;
    final nav = navigatorKey.currentState;
    if (!_ready || nav == null) {
      _pendingCountdown = countdownSeconds;
      return;
    }
    _screenOpen = true;
    _openedWhileLocked = !KeyHierarchyManager().isVaultUnlocked;
    nav.push(MaterialPageRoute(builder: (_) => SosScreen(countdownSeconds: countdownSeconds), fullscreenDialog: true));
  }

  /// Leaves the SOS screen. If SOS unlocked the vault from the lock screen,
  /// carry on into the app instead of back to the lock screen.
  static void close() {
    _screenOpen = false;
    final nav = navigatorKey.currentState;
    if (nav == null) return;
    if (_openedWhileLocked && KeyHierarchyManager().isVaultUnlocked) {
      nav.pushAndRemoveUntil(MaterialPageRoute(builder: (_) => const AnchorNavShell()), (_) => false);
    } else {
      nav.pop();
    }
  }

  /// Shows someone else's SOS full screen (from a live event).
  static void showAlert(SosAlert alert) {
    navigatorKey.currentState?.push(MaterialPageRoute(builder: (_) => SosAlertScreen(alertKey: alert.key)));
  }
}
