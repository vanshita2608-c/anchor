import 'package:flutter/material.dart';
import 'anchor_colors.dart';

/// Anchor Typography System — Plus Jakarta Sans, bundled in assets/fonts
/// (SIL Open Font License) so it works offline.
class AnchorTypography {
  AnchorTypography._();

  static const String fontPrimary = 'Plus Jakarta Sans';

  // 1. BRAND & LOGO
  static TextStyle get brandTitle => const TextStyle(
        fontFamily: fontPrimary,
        fontSize: 34,
        fontWeight: FontWeight.w800,
        letterSpacing: 3.0,
        color: AnchorColors.primaryNavy,
      );

  static TextStyle get brandSubtitle => const TextStyle(
        fontFamily: fontPrimary,
        fontSize: 14,
        fontWeight: FontWeight.w600,
        letterSpacing: 1.2,
        color: AnchorColors.ceruleanTeal,
      );

  // 2. DISPLAY & HEADINGS
  static TextStyle get displayLarge => const TextStyle(
        fontFamily: fontPrimary,
        fontSize: 28,
        fontWeight: FontWeight.w800,
        height: 1.2,
        color: AnchorColors.textPrimary,
      );

  static TextStyle get displayMedium => const TextStyle(
        fontFamily: fontPrimary,
        fontSize: 24,
        fontWeight: FontWeight.bold,
        height: 1.25,
        color: AnchorColors.textPrimary,
      );

  static TextStyle get headlineLarge => const TextStyle(
        fontFamily: fontPrimary,
        fontSize: 22,
        fontWeight: FontWeight.bold,
        color: AnchorColors.textPrimary,
      );

  static TextStyle get headlineMedium => const TextStyle(
        fontFamily: fontPrimary,
        fontSize: 19,
        fontWeight: FontWeight.w600,
        color: AnchorColors.textPrimary,
      );

  // 3. CARD TITLES & SECTION HEADERS
  static TextStyle get titleLarge => const TextStyle(
        fontFamily: fontPrimary,
        fontSize: 18,
        fontWeight: FontWeight.w600,
        color: AnchorColors.textPrimary,
      );

  static TextStyle get titleMedium => const TextStyle(
        fontFamily: fontPrimary,
        fontSize: 16,
        fontWeight: FontWeight.w600,
        color: AnchorColors.textPrimary,
      );

  static TextStyle get titleSmall => const TextStyle(
        fontFamily: fontPrimary,
        fontSize: 14,
        fontWeight: FontWeight.w600,
        color: AnchorColors.textPrimary,
      );

  // 4. BODY TEXT
  static TextStyle get bodyLarge => const TextStyle(
        fontFamily: fontPrimary,
        fontSize: 15,
        fontWeight: FontWeight.normal,
        height: 1.4,
        color: AnchorColors.textPrimary,
      );

  static TextStyle get bodyMedium => const TextStyle(
        fontFamily: fontPrimary,
        fontSize: 14,
        fontWeight: FontWeight.normal,
        height: 1.4,
        color: AnchorColors.textPrimary,
      );

  static TextStyle get bodySmall => const TextStyle(
        fontFamily: fontPrimary,
        fontSize: 12,
        fontWeight: FontWeight.normal,
        color: AnchorColors.textSecondary,
      );

  // 5. BUTTONS & LABELS
  static TextStyle get buttonText => const TextStyle(
        fontFamily: fontPrimary,
        fontSize: 15,
        fontWeight: FontWeight.w700,
        letterSpacing: 0.5,
        // No colour: the label takes the button's foreground colour, so it
        // reads on gold (slate text) and on red / green buttons (white text).
      );

  static TextStyle get labelLarge => const TextStyle(
        fontFamily: fontPrimary,
        fontSize: 14,
        fontWeight: FontWeight.w600,
        color: AnchorColors.textPrimary,
      );

  static TextStyle get labelMedium => const TextStyle(
        fontFamily: fontPrimary,
        fontSize: 12,
        fontWeight: FontWeight.w500,
        color: AnchorColors.textSecondary,
      );

  // 6. NUMBERS & SECURITY SCORE
  static TextStyle get securityScore => const TextStyle(
        fontFamily: fontPrimary,
        fontSize: 38,
        fontWeight: FontWeight.bold,
        color: AnchorColors.primaryNavy,
      );

  static TextStyle get statNumber => const TextStyle(
        fontFamily: fontPrimary,
        fontSize: 24,
        fontWeight: FontWeight.bold,
        color: AnchorColors.textPrimary,
      );
}
