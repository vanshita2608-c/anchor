import 'package:flutter/material.dart';

/// Anchor Color System — built from the app logo:
///   logo background  Slate      #1B2430  → the app's main background
///   anchor           Light Gold #E7BF6A  → primary (text accents, buttons, icons)
///   waves            Deep Gold  #B68A2B  → secondary accent (links, badges)
/// Surfaces are lighter steps of the same slate; body text is warm ivory.
///
/// The constant names predate the dark theme (navy / cream) and are kept so
/// every screen picks up the new palette without renaming 400+ call sites:
/// read `primaryNavy` as "primary", `bgWarmCream` as "background",
/// `cardWhite` / `cardCream*` / `creamBox` as surfaces.
class AnchorColors {
  AnchorColors._();

  // Logo colours
  static const Color logoSlate = Color(0xFF1B2430);
  static const Color logoGold = Color(0xFFE7BF6A);
  static const Color logoWaveGold = Color(0xFFB68A2B);

  // Primary (anchor gold)
  static const Color primaryNavy = logoGold;
  static const Color navySurface = Color(0xFFF1D594); // lighter gold, gradient partner
  static const Color navyDark = logoWaveGold;

  /// Text and icons drawn on top of a primary (gold) fill.
  static const Color onPrimary = logoSlate;

  /// White or slate, whichever reads better on [background].
  static Color on(Color background) =>
      background.computeLuminance() > 0.4 ? onPrimary : Colors.white;

  // Secondary accent (wave gold)
  static const Color ceruleanTeal = logoWaveGold;
  static const Color ceruleanLight = Color(0xFFF1D594);
  static const Color ceruleanTint = Color(0xFF3A3526);

  // Background & surfaces (slate steps)
  static const Color bgWarmCream = logoSlate;
  static const Color cardWhite = Color(0xFF243042); // dialogs, sheets, raised cards
  static const Color cardCream = Color(0xFF212C3B); // bottom bar, containers
  static const Color cardCreamElevated = Color(0xFF243042); // tiles, inputs
  static const Color creamBox = Color(0xFF2F3C50); // icon boxes, chips

  // Hero cards
  static const Color cardNavy = logoGold;

  // Borders & dividers
  static const Color borderSand = Color(0xFF36445A);
  static const Color borderSandLight = Color(0xFF2B3748);

  // Soft tinted containers
  static Color navyTint = logoGold.withValues(alpha: 0.12);
  static Color tealTint = logoWaveGold.withValues(alpha: 0.16);
  static Color mintTint = const Color(0xFF10B981).withValues(alpha: 0.14);
  static Color coralTint = const Color(0xFFEF4444).withValues(alpha: 0.14);
  static Color amberTint = const Color(0xFFF59E0B).withValues(alpha: 0.14);

  // Kept for existing references
  static const Color bgDarkAbyssal = Color(0xFF121821);
  static const Color cardDarkSurface = cardWhite;
  static const Color borderDarkNavy = borderSand;

  // Text (warm ivory — the old logo background)
  static const Color textPrimary = Color(0xFFF3ECDD);
  static const Color textSecondary = Color(0xFFB4BDCA);
  static const Color textMuted = Color(0xFF8593A7);
  static const Color textDarkPrimary = textPrimary;
  static const Color textDarkSecondary = textSecondary;

  // Status colours, brightened for a dark background
  static const Color statusMint = Color(0xFF10B981);
  static const Color statusMintLight = Color(0xFF173A31);
  static const Color alertCoral = Color(0xFFEF4444);
  static const Color alertCoralLight = Color(0xFF3F2327);
  static const Color warningAmber = Color(0xFFF59E0B);
  static const Color warningAmberLight = Color(0xFF3D311B);
}
