import 'package:flutter/material.dart';

class AppColors {
  // Neutral studio darks (zero purple/blue cast)
  static const Color bg = Color(0xFF0A0A0B);
  static const Color surface = Color(0xFF131316);
  static const Color surfaceAlt = Color(0xFF1B1B20);
  static const Color border = Color(0xFF26262D);
  static const Color borderStrong = Color(0xFF363640);

  // Neutral typography scale
  static const Color textPrimary = Color(0xFFFAFAFA);
  static const Color textSecondary = Color(0xFFA1A1AA);
  static const Color textMuted = Color(0xFF71717A);

  // Restrained focal accents
  static const Color crimson = Color(0xFFDC2626);
  static const Color crimsonSoft = Color(0xFF2A1215);
  static const Color crimsonBorder = Color(0xFF5C1D22);

  static const Color emerald = Color(0xFF059669);
  static const Color emeraldBright = Color(0xFF34D399);
  static const Color emeraldSoft = Color(0xFF0D231C);
  static const Color emeraldBorder = Color(0xFF194A39);
}

class AppTheme {
  static ThemeData buildDarkTheme() {
    const scheme = ColorScheme(
      brightness: Brightness.dark,
      primary: AppColors.crimson,
      onPrimary: Colors.white,
      primaryContainer: AppColors.crimsonSoft,
      onPrimaryContainer: Color(0xFFFEE2E2),
      secondary: AppColors.emerald,
      onSecondary: Colors.white,
      secondaryContainer: AppColors.emeraldSoft,
      onSecondaryContainer: Color(0xFFD1FAE5),
      error: Color(0xFFEF4444),
      onError: Colors.white,
      surface: AppColors.surface,
      onSurface: AppColors.textPrimary,
      surfaceContainerHighest: AppColors.surfaceAlt,
      onSurfaceVariant: AppColors.textSecondary,
      outline: AppColors.border,
      outlineVariant: AppColors.border,
      surfaceTint: Colors.transparent,
    );

    return ThemeData(
      useMaterial3: true,
      brightness: Brightness.dark,
      colorScheme: scheme,
      scaffoldBackgroundColor: AppColors.bg,
      canvasColor: AppColors.bg,
      cardColor: AppColors.surface,
      dividerColor: AppColors.border,
      splashColor: Colors.white.withValues(alpha: 0.05),
      highlightColor: Colors.white.withValues(alpha: 0.03),
      textSelectionTheme: TextSelectionThemeData(
        cursorColor: AppColors.textPrimary,
        selectionColor: Colors.white.withValues(alpha: 0.18),
        selectionHandleColor: AppColors.textPrimary,
      ),
      appBarTheme: const AppBarTheme(
        backgroundColor: AppColors.bg,
        foregroundColor: AppColors.textPrimary,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
      ),
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          elevation: 0,
          shadowColor: Colors.transparent,
          surfaceTintColor: Colors.transparent,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: AppColors.textPrimary,
          side: const BorderSide(color: AppColors.border),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        ),
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        elevation: 0,
        backgroundColor: AppColors.surfaceAlt,
        contentTextStyle: const TextStyle(color: AppColors.textPrimary, fontSize: 13),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(10),
          side: const BorderSide(color: AppColors.borderStrong),
        ),
      ),
    );
  }
}
