import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../core/theme/anchor_colors.dart';
import '../../core/theme/anchor_typography.dart';

/// Shows a newly generated recovery key once. The user must confirm they saved it.
Future<void> showRecoveryKeyDialog(BuildContext context, String recoveryKey) {
  return showDialog(
    context: context,
    barrierDismissible: false,
    builder: (ctx) {
      return AlertDialog(
        backgroundColor: AnchorColors.cardCreamElevated,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: const BorderSide(color: AnchorColors.borderSand),
        ),
        title: Text('Your Recovery Key', style: AnchorTypography.headlineMedium),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Write this down and keep it somewhere safe, offline. It is the only way back into your vault '
              'if you forget your master password. Anchor cannot show it again or reset it for you.',
              style: AnchorTypography.bodySmall,
            ),
            const SizedBox(height: 16),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: AnchorColors.creamBox,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: AnchorColors.borderSand),
              ),
              child: SelectableText(
                recoveryKey,
                key: const ValueKey('recovery-key-text'),
                textAlign: TextAlign.center,
                style: AnchorTypography.titleSmall.copyWith(
                  color: AnchorColors.primaryNavy,
                  fontWeight: FontWeight.bold,
                  letterSpacing: 1.2,
                  height: 1.5,
                ),
              ),
            ),
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton.icon(
                onPressed: () {
                  Clipboard.setData(ClipboardData(text: recoveryKey));
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('Recovery key copied'), backgroundColor: AnchorColors.primaryNavy),
                  );
                },
                icon: const Icon(Icons.copy_outlined, size: 18, color: AnchorColors.ceruleanTeal),
                label: Text('Copy', style: AnchorTypography.labelMedium.copyWith(color: AnchorColors.ceruleanTeal)),
              ),
            ),
          ],
        ),
        actions: [
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text('I Have Saved It', style: AnchorTypography.buttonText),
          ),
        ],
      );
    },
  );
}
