import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/services/sos_service.dart';
import '../../core/theme/anchor_colors.dart';
import '../../core/theme/anchor_typography.dart';
import '../family/activity_feed_screen.dart' show ActivityTile;
import 'sos_alert_screen.dart';
import 'sos_launcher.dart';

const Color _sosRed = Color(0xFFD63B3B);

/// Press and hold for two seconds to start SOS, so a stray tap can't.
class HoldToSosButton extends StatefulWidget {
  final bool compact;
  const HoldToSosButton({super.key, this.compact = false});

  @override
  State<HoldToSosButton> createState() => _HoldToSosButtonState();
}

class _HoldToSosButtonState extends State<HoldToSosButton> with SingleTickerProviderStateMixin {
  late final AnimationController _hold = AnimationController(vsync: this, duration: const Duration(seconds: 2))
    ..addStatusListener((s) {
      if (s == AnimationStatus.completed) {
        HapticFeedback.heavyImpact();
        _hold.reset();
        SosLauncher.open(countdownSeconds: 0);
      }
    });

  @override
  void dispose() {
    _hold.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      key: const ValueKey('hold-sos'),
      onLongPressStart: (_) {
        HapticFeedback.mediumImpact();
        _hold.forward(from: 0);
      },
      onLongPressEnd: (_) {
        if (_hold.status != AnimationStatus.completed) _hold.reverse();
      },
      onTap: () => ScaffoldMessenger.maybeOf(context)
          ?.showSnackBar(const SnackBar(content: Text('Press and hold for 2 seconds to send SOS.'))),
      child: AnimatedBuilder(
        animation: _hold,
        builder: (context, _) => Container(
          height: widget.compact ? 52 : 64,
          decoration: BoxDecoration(color: _sosRed.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(16)),
          clipBehavior: Clip.antiAlias,
          child: Stack(
            children: [
              FractionallySizedBox(widthFactor: _hold.value, child: Container(color: _sosRed)),
              Center(
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.sos, color: _hold.value > 0.5 ? Colors.white : _sosRed, size: 26),
                    const SizedBox(width: 10),
                    Text(
                      _hold.value > 0 ? 'Keep holding…' : 'Hold for SOS',
                      style: AnchorTypography.titleMedium.copyWith(color: _hold.value > 0.5 ? Colors.white : _sosRed),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// How to start SOS without opening Anchor first.
class SosShortcutCard extends StatelessWidget {
  const SosShortcutCard({super.key});

  static bool get _ios => !kIsWeb && Platform.isIOS;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: AnchorColors.cardWhite,
      borderRadius: BorderRadius.circular(16),
      child: ListTile(
        key: const ValueKey('sos-shortcut-setup'),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16), side: const BorderSide(color: AnchorColors.borderSand)),
        leading: const Icon(Icons.touch_app_outlined, color: _sosRed, size: 30),
        title: Text(_ios ? 'Trigger SOS with Back Tap' : 'Trigger SOS from your home screen', style: AnchorTypography.titleSmall),
        subtitle: Text(
          _ios ? 'Tap the back of your iPhone three times, or use Siri or the Action Button.' : 'Add a one-tap SOS shortcut.',
          style: AnchorTypography.bodySmall,
        ),
        trailing: const Icon(Icons.arrow_forward_ios, size: 14, color: AnchorColors.textMuted),
        onTap: () => showSosShortcutSetup(context),
      ),
    );
  }
}

Future<void> showSosShortcutSetup(BuildContext context) {
  final ios = SosShortcutCard._ios;
  final steps = ios
      ? [
          'Open the Shortcuts app and tap +.',
          'Add the action "Open URLs" and type ${SosLauncher.link}',
          'Name the shortcut "Anchor SOS" and tap Done.',
          'Open Settings → Accessibility → Touch → Back Tap → Triple Tap, and choose "Anchor SOS".',
          'Optional: Settings → Action Button → Shortcut → "Anchor SOS" (iPhone 15 Pro and later). "Hey Siri, Anchor SOS" also works.',
        ]
      : [
          'Install a shortcut app that can open links, or add a browser bookmark to your home screen.',
          'Point it at ${SosLauncher.link}',
          'Tapping it opens Anchor straight into SOS, with 5 seconds to cancel.',
        ];
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: AnchorColors.cardCreamElevated,
    shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
    builder: (ctx) => SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(24, 24, 24, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(ios ? 'Set Up Back Tap SOS' : 'Set Up an SOS Shortcut', style: AnchorTypography.headlineMedium),
            const SizedBox(height: 6),
            Text(
              'Apps can\'t detect the power-button Emergency SOS, so Anchor uses a shortcut instead. '
              'It opens SOS with a 5-second countdown to cancel accidental taps.',
              style: AnchorTypography.bodySmall,
            ),
            const SizedBox(height: 16),
            for (final (i, step) in steps.indexed)
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    CircleAvatar(
                      radius: 12,
                      backgroundColor: _sosRed,
                      child: Text('${i + 1}', style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.bold)),
                    ),
                    const SizedBox(width: 12),
                    Expanded(child: Text(step, style: AnchorTypography.bodyMedium)),
                  ],
                ),
              ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: () {
                      Clipboard.setData(const ClipboardData(text: SosLauncher.link));
                      ScaffoldMessenger.maybeOf(context)?.showSnackBar(const SnackBar(content: Text('Link copied')));
                    },
                    icon: const Icon(Icons.copy, size: 18),
                    label: const Text('Copy Link'),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: ElevatedButton.icon(
                    key: const ValueKey('sos-test'),
                    onPressed: () {
                      Navigator.pop(ctx);
                      SosLauncher.open(countdownSeconds: 5);
                    },
                    icon: const Icon(Icons.play_arrow, color: AnchorColors.onPrimary),
                    label: Text('Test It', style: AnchorTypography.buttonText),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text('"Test It" shows the countdown. Tap Cancel to stop before anything is sent.', style: AnchorTypography.bodySmall),
          ],
        ),
      ),
    ),
  );
}

/// Red banner for family members' active SOS alerts.
class ActiveSosBanner extends StatelessWidget {
  const ActiveSosBanner({super.key});

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: SosService(),
      builder: (context, _) {
        final alerts = SosService().activeAlerts;
        if (alerts.isEmpty) return const SizedBox.shrink();
        return Column(
          children: [
            for (final a in alerts)
              Padding(
                padding: const EdgeInsets.only(top: 14),
                child: Material(
                  color: _sosRed,
                  borderRadius: BorderRadius.circular(16),
                  child: ListTile(
                    key: ValueKey('sos-banner-${a.senderId}'),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                    leading: const Icon(Icons.sos, color: Colors.white, size: 32),
                    title: Text('${a.senderName} needs help', style: AnchorTypography.titleSmall.copyWith(color: Colors.white)),
                    subtitle: Text('SOS ${ActivityTile.when(a.startedAt)} · tap for live location',
                        style: AnchorTypography.bodySmall.copyWith(color: Colors.white)),
                    trailing: const Icon(Icons.arrow_forward_ios, size: 14, color: Colors.white),
                    onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => SosAlertScreen(alertKey: a.key))),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}
