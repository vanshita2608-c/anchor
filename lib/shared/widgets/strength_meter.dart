import 'package:flutter/material.dart';

import '../../core/security/password_strength.dart';
import '../../core/theme/anchor_colors.dart';
import '../../core/theme/anchor_typography.dart';

/// Live strength bar: entropy in bits and estimated offline crack time.
class StrengthMeter extends StatelessWidget {
  final String password;
  const StrengthMeter({super.key, required this.password});

  @override
  Widget build(BuildContext context) {
    if (password.isEmpty) return const SizedBox.shrink();
    final e = PasswordStrength.estimate(password);
    final color = e.bits < 40
        ? AnchorColors.alertCoral
        : e.bits < 60
            ? const Color(0xFFD9922E)
            : AnchorColors.statusMint;
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Column(
        key: const ValueKey('strength-meter'),
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: LinearProgressIndicator(value: e.meter, minHeight: 6, color: color, backgroundColor: AnchorColors.creamBox),
          ),
          const SizedBox(height: 6),
          Text(
            '${e.verdict} • ${e.bits.round()} bits of entropy',
            style: AnchorTypography.bodySmall.copyWith(color: color, fontWeight: FontWeight.w700),
          ),
          Text(
            'A GPU guessing 10 billion passwords a second would need ${e.crackTimeLabel}.',
            key: const ValueKey('crack-time'),
            style: AnchorTypography.bodySmall,
          ),
          if (e.warnings.isNotEmpty)
            Text('⚠ ${e.warnings.first}', style: AnchorTypography.bodySmall.copyWith(color: AnchorColors.alertCoral)),
        ],
      ),
    );
  }
}
