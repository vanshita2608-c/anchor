import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'anchor_colors.dart';
import 'anchor_typography.dart';

class AnchorTheme {
  AnchorTheme._();

  static ThemeData get lightTheme {
    final baseTextTheme = TextTheme(
      displayLarge: AnchorTypography.displayLarge,
      displayMedium: AnchorTypography.displayMedium,
      headlineLarge: AnchorTypography.headlineLarge,
      headlineMedium: AnchorTypography.headlineMedium,
      titleLarge: AnchorTypography.titleLarge,
      titleMedium: AnchorTypography.titleMedium,
      titleSmall: AnchorTypography.titleSmall,
      bodyLarge: AnchorTypography.bodyLarge,
      bodyMedium: AnchorTypography.bodyMedium,
      bodySmall: AnchorTypography.bodySmall,
      labelLarge: AnchorTypography.labelLarge,
      labelMedium: AnchorTypography.labelMedium,
    );

    return ThemeData(
      useMaterial3: true,
      brightness: Brightness.dark,
      primaryColor: AnchorColors.primaryNavy,
      scaffoldBackgroundColor: AnchorColors.bgWarmCream,
      textTheme: baseTextTheme,
      primaryTextTheme: baseTextTheme,
      colorScheme: const ColorScheme.dark(
        primary: AnchorColors.primaryNavy,
        secondary: AnchorColors.ceruleanTeal,
        surface: AnchorColors.cardCreamElevated,
        background: AnchorColors.bgWarmCream,
        error: AnchorColors.alertCoral,
        onPrimary: AnchorColors.onPrimary,
        onSecondary: AnchorColors.onPrimary,
        onError: Colors.white,
        onSurface: AnchorColors.textPrimary,
        onBackground: AnchorColors.textPrimary,
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: AnchorColors.cardWhite,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: const BorderSide(color: AnchorColors.borderSand, width: 1.2),
        ),
      ),
      bottomSheetTheme: const BottomSheetThemeData(
        backgroundColor: AnchorColors.cardWhite,
        surfaceTintColor: Colors.transparent,
        modalBackgroundColor: AnchorColors.cardWhite,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
        ),
      ),
      appBarTheme: AppBarTheme(
        backgroundColor: AnchorColors.bgWarmCream,
        elevation: 0,
        centerTitle: true,
        scrolledUnderElevation: 0,
        titleTextStyle: AnchorTypography.headlineLarge,
        iconTheme: const IconThemeData(color: AnchorColors.primaryNavy),
        systemOverlayStyle: SystemUiOverlayStyle.light,
      ),
      cardTheme: CardThemeData(
        color: AnchorColors.cardWhite,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: const BorderSide(color: AnchorColors.borderSand, width: 1),
        ),
      ),
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          backgroundColor: AnchorColors.primaryNavy,
          foregroundColor: AnchorColors.onPrimary,
          elevation: 0,
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
          textStyle: AnchorTypography.buttonText,
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: AnchorColors.primaryNavy,
          side: const BorderSide(color: AnchorColors.borderSand, width: 1.5),
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
          textStyle: AnchorTypography.buttonText.copyWith(
            color: AnchorColors.primaryNavy,
          ),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: AnchorColors.cardCreamElevated,
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: AnchorColors.borderSand),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: AnchorColors.borderSand),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: AnchorColors.ceruleanTeal, width: 1.8),
        ),
        errorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: AnchorColors.alertCoral),
        ),
        hintStyle: AnchorTypography.bodyMedium.copyWith(color: AnchorColors.textMuted),
        labelStyle: AnchorTypography.labelLarge,
      ),
      snackBarTheme: SnackBarThemeData(
        backgroundColor: AnchorColors.creamBox,
        contentTextStyle: AnchorTypography.bodyMedium.copyWith(color: AnchorColors.textPrimary),
        actionTextColor: AnchorColors.primaryNavy,
        behavior: SnackBarBehavior.floating,
      ),
      dividerTheme: const DividerThemeData(color: AnchorColors.borderSand),
      progressIndicatorTheme: const ProgressIndicatorThemeData(color: AnchorColors.primaryNavy),
      floatingActionButtonTheme: const FloatingActionButtonThemeData(
        backgroundColor: AnchorColors.primaryNavy,
        foregroundColor: AnchorColors.onPrimary,
      ),
      chipTheme: ChipThemeData(
        backgroundColor: AnchorColors.cardCreamElevated,
        selectedColor: AnchorColors.primaryNavy,
        side: const BorderSide(color: AnchorColors.borderSand),
        labelStyle: AnchorTypography.bodySmall.copyWith(color: AnchorColors.textPrimary),
        checkmarkColor: AnchorColors.onPrimary,
      ),
      textSelectionTheme: TextSelectionThemeData(
        cursorColor: AnchorColors.primaryNavy,
        selectionColor: AnchorColors.primaryNavy.withValues(alpha: 0.35),
        selectionHandleColor: AnchorColors.primaryNavy,
      ),
      bottomNavigationBarTheme: BottomNavigationBarThemeData(
        backgroundColor: AnchorColors.cardCream,
        selectedItemColor: AnchorColors.primaryNavy,
        unselectedItemColor: AnchorColors.textSecondary,
        type: BottomNavigationBarType.fixed,
        elevation: 4,
        selectedLabelStyle: AnchorTypography.labelMedium.copyWith(fontWeight: FontWeight.bold),
        unselectedLabelStyle: AnchorTypography.labelMedium,
      ),
    );
  }
}
