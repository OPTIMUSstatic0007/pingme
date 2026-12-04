import 'package:flutter/material.dart';

/// PingMe's look: the greens of the "Ping P" logo, light and dark,
/// shared by every screen.
abstract final class Brand {
  /// Logo green: buttons, links, the selected tab (light mode).
  static const primary = Color(0xFF0C7A5F);

  /// Logo tile green: sent bubbles end, call screen.
  static const deep = Color(0xFF0C5045);

  /// Logo lime: read ticks, highlights; the primary colour in dark mode.
  static const lime = Color(0xFFC9F560);

  /// Logo ink: headings.
  static const ink = Color(0xFF0B2E2A);

  /// Accept call, connected.
  static const green = Color(0xFF22C55E);
  static const red = Color(0xFFEF4444);

  /// Sent bubbles, the send button.
  static const gradient = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [primary, deep],
  );

  /// Avatar colours, picked from the name so a person always gets the same one.
  static const avatarPairs = <(Color, Color)>[
    (Color(0xFF10B981), Color(0xFF0C7A5F)),
    (Color(0xFF0EA5E9), Color(0xFF0C7A5F)),
    (Color(0xFF14B8A6), Color(0xFF0EA5E9)),
    (Color(0xFF22C55E), Color(0xFF14B8A6)),
    (Color(0xFFF59E0B), Color(0xFFEF4444)),
    (Color(0xFF84CC16), Color(0xFF0C7A5F)),
    (Color(0xFFF97316), Color(0xFFEC4899)),
  ];
}

/// Spacing and corner radii, so screens line up with each other.
abstract final class Space {
  static const xs = 4.0;
  static const sm = 8.0;
  static const md = 12.0;
  static const lg = 16.0;
  static const xl = 24.0;
  static const xxl = 32.0;
}

abstract final class Radii {
  static const sm = 10.0;
  static const md = 16.0;
  static const lg = 22.0;
  static const pill = 999.0;
}

abstract final class AppTheme {
  static ThemeData light() => _build(Brightness.light);
  static ThemeData dark() => _build(Brightness.dark);

  static ThemeData _build(Brightness brightness) {
    final dark = brightness == Brightness.dark;
    final scheme = ColorScheme.fromSeed(
      seedColor: Brand.primary,
      brightness: brightness,
      primary: dark ? Brand.lime : Brand.primary,
      onPrimary: dark ? Brand.ink : Colors.white,
      secondary: dark ? const Color(0xFF7FD6B4) : Brand.deep,
      surface: dark ? const Color(0xFF0A1412) : const Color(0xFFF2F7F3),
      onSurface: dark ? const Color(0xFFE6EFEA) : Brand.ink,
      error: Brand.red,
    ).copyWith(
      surfaceContainerLowest: dark ? const Color(0xFF060D0B) : Colors.white,
      surfaceContainerLow: dark ? const Color(0xFF101D1A) : const Color(0xFFEAF1EC),
      surfaceContainer: dark ? const Color(0xFF142320) : const Color(0xFFE4ECE6),
      surfaceContainerHigh: dark ? const Color(0xFF1A2B27) : const Color(0xFFDDE7E0),
      surfaceContainerHighest: dark ? const Color(0xFF22352F) : const Color(0xFFD5E0D8),
      outlineVariant: dark ? const Color(0xFF213430) : const Color(0xFFD6E2DA),
    );

    final base = ThemeData(useMaterial3: true, colorScheme: scheme, brightness: brightness);
    final text = base.textTheme.copyWith(
      headlineLarge: base.textTheme.headlineLarge?.copyWith(fontWeight: FontWeight.w700, letterSpacing: -0.8),
      headlineMedium: base.textTheme.headlineMedium?.copyWith(fontWeight: FontWeight.w700, letterSpacing: -0.6),
      headlineSmall: base.textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w700, letterSpacing: -0.4),
      titleLarge: base.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700, letterSpacing: -0.2),
      titleMedium: base.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600),
      labelLarge: base.textTheme.labelLarge?.copyWith(fontWeight: FontWeight.w600),
    );

    return base.copyWith(
      scaffoldBackgroundColor: scheme.surface,
      textTheme: text,
      splashFactory: InkSparkle.splashFactory,
      appBarTheme: AppBarTheme(
        backgroundColor: scheme.surface,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: false,
        titleTextStyle: text.titleLarge?.copyWith(color: scheme.onSurface),
      ),
      navigationBarTheme: NavigationBarThemeData(
        height: 68,
        backgroundColor: scheme.surfaceContainerLow,
        surfaceTintColor: Colors.transparent,
        indicatorColor: scheme.primary.withValues(alpha: dark ? 0.22 : 0.14),
        labelTextStyle: WidgetStateProperty.resolveWith(
          (states) => text.labelMedium?.copyWith(
            fontWeight: states.contains(WidgetState.selected) ? FontWeight.w700 : FontWeight.w500,
          ),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: scheme.surfaceContainerHigh,
        hintStyle: TextStyle(color: scheme.onSurfaceVariant),
        contentPadding: const EdgeInsets.symmetric(horizontal: Space.lg, vertical: 14),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(Radii.md),
          borderSide: BorderSide.none,
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(Radii.md),
          borderSide: BorderSide.none,
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(Radii.md),
          borderSide: BorderSide(color: scheme.primary, width: 1.5),
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          minimumSize: const Size(64, 52),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(Radii.md)),
          textStyle: text.labelLarge?.copyWith(fontSize: 16),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          minimumSize: const Size(64, 48),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(Radii.md)),
          side: BorderSide(color: scheme.outlineVariant),
        ),
      ),
      floatingActionButtonTheme: FloatingActionButtonThemeData(
        backgroundColor: scheme.primary,
        foregroundColor: scheme.onPrimary,
        elevation: 2,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(Radii.lg)),
      ),
      listTileTheme: const ListTileThemeData(
        contentPadding: EdgeInsets.symmetric(horizontal: Space.lg, vertical: 2),
      ),
      cardTheme: CardThemeData(
        color: scheme.surfaceContainerLow,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(Radii.lg)),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: scheme.surfaceContainerLow,
        surfaceTintColor: Colors.transparent,
        showDragHandle: true,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
        ),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: scheme.surfaceContainerLow,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(Radii.lg)),
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(Radii.sm)),
      ),
      dividerTheme: DividerThemeData(color: scheme.outlineVariant, thickness: 1, space: 1),
      segmentedButtonTheme: SegmentedButtonThemeData(
        style: SegmentedButton.styleFrom(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(Radii.sm)),
        ),
      ),
      pageTransitionsTheme: const PageTransitionsTheme(
        builders: {TargetPlatform.android: PredictiveBackPageTransitionsBuilder()},
      ),
    );
  }
}

/// Looping animations (pulsing call ring) are switched off in widget tests,
/// where they would keep the test waiting forever.
abstract final class Motion {
  static bool loops = true;
  static const fast = Duration(milliseconds: 160);
  static const medium = Duration(milliseconds: 260);
}
