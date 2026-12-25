/// WVT theme: WMP graphite surfaces with the mint-green accent
/// taken from the app icon (#61FFCC family). Same shape language
/// as WMP: rounded rectangles, never pills/capsules; no tooltips;
/// selected state is an accent container, never a checkmark.
library;

import 'package:material_ui/material_ui.dart';

import 'design_tokens.dart';

/// Icon mint, used for progress / selected accents only, never
/// as a large-area fill.
const Color accentMint = Color(0xFF61FFCC);

ThemeData wvtTheme() {
  const scheme = ColorScheme.dark(
    primary: accentMint,
    onPrimary: Color(0xFF06231A),
    primaryContainer: Color(0xFF14532D),
    onPrimaryContainer: Color(0xFFD9FFF1),
    secondary: Color(0xFF9FB8AC),
    secondaryContainer: Color(0xFF2A3A33),
    onSecondaryContainer: Color(0xFFE8F2EC),
    surface: Color(0xFF0C0F13),
    onSurface: Color(0xFFEDF0F3),
    onSurfaceVariant: Color(0xFFB4C0CC),
    surfaceContainerLowest: Color(0xFF080A0D),
    surfaceContainerLow: Color(0xFF141920),
    surfaceContainer: Color(0xFF1D242E),
    surfaceContainerHigh: Color(0xFF28313D),
    surfaceContainerHighest: Color(0xFF333E4B),
    outline: Color(0xFF6B7A89),
    outlineVariant: Color(0xFF3D4856),
    error: Color(0xFFFF8A80),
    errorContainer: Color(0xFF5C1A14),
    onErrorContainer: Color(0xFFFFDAD4),
    onError: Color(0xFF2B0B08),
  );
  return ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    scaffoldBackgroundColor: scheme.surface,
    fontFamilyFallback: const ['Noto Sans TC', 'Microsoft JhengHei'],
    textTheme: TextTheme(
      titleLarge: TextStyle(
        fontSize: 17,
        fontWeight: FontWeight.w700,
        letterSpacing: -0.2,
        color: scheme.onSurface,
      ),
      titleMedium: TextStyle(
        fontSize: 14,
        fontWeight: FontWeight.w600,
        color: scheme.onSurface,
      ),
      bodyMedium: TextStyle(fontSize: 13, color: scheme.onSurface),
      bodySmall: TextStyle(fontSize: 11.5, color: scheme.onSurfaceVariant),
      labelLarge: TextStyle(fontSize: 13, color: scheme.onSurface),
    ),
    cardTheme: CardThemeData(
      color: scheme.surfaceContainer,
      elevation: 0,
      clipBehavior: Clip.antiAlias,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(cardRadius),
        side: BorderSide(color: scheme.outlineVariant, width: 0.7),
      ),
    ),
    iconTheme: IconThemeData(color: scheme.onSurface, size: 20),
    iconButtonTheme: IconButtonThemeData(
      style: ButtonStyle(
        foregroundColor: WidgetStatePropertyAll(scheme.onSurface),
        visualDensity: VisualDensity.compact,
        shape: WidgetStatePropertyAll(
          RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(innerRadius),
          ),
        ),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: ButtonStyle(
        shape: WidgetStatePropertyAll(
          RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(controlRadius),
          ),
        ),
        textStyle: const WidgetStatePropertyAll(
          TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w600,
            fontFamilyFallback: ['Noto Sans TC', 'Microsoft JhengHei'],
          ),
        ),
        visualDensity: VisualDensity.compact,
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: ButtonStyle(
        shape: WidgetStatePropertyAll(
          RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(controlRadius),
          ),
        ),
        textStyle: const WidgetStatePropertyAll(
          TextStyle(
            fontSize: 13,
            fontFamilyFallback: ['Noto Sans TC', 'Microsoft JhengHei'],
          ),
        ),
        visualDensity: VisualDensity.compact,
      ),
    ),
    chipTheme: ChipThemeData(
      backgroundColor: scheme.surfaceContainerHighest,
      selectedColor: scheme.primaryContainer,
      checkmarkColor: scheme.onPrimaryContainer,
      showCheckmark: false,
      side: BorderSide(color: scheme.outlineVariant, width: 0.7),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(chipRadius),
      ),
      labelStyle: TextStyle(fontSize: 12, color: scheme.onSurface),
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
    ),
    popupMenuTheme: PopupMenuThemeData(
      color: scheme.surfaceContainerHigh,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: scheme.outlineVariant, width: 0.7),
      ),
      textStyle: TextStyle(fontSize: 13, color: scheme.onSurface),
    ),
    progressIndicatorTheme: ProgressIndicatorThemeData(
      color: scheme.primary,
      linearTrackColor: scheme.surfaceContainerHighest,
    ),
    appBarTheme: AppBarTheme(
      titleSpacing: 16,
      leadingWidth: 48,
      centerTitle: false,
      backgroundColor: scheme.surface,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      scrolledUnderElevation: 0,
      titleTextStyle: TextStyle(
        fontSize: 17,
        fontWeight: FontWeight.w700,
        letterSpacing: -0.2,
        color: scheme.onSurface,
      ),
      iconTheme: IconThemeData(color: scheme.onSurface, size: 20),
      actionsIconTheme: IconThemeData(color: scheme.onSurface, size: 20),
    ),
    segmentedButtonTheme: SegmentedButtonThemeData(
      style: ButtonStyle(
        shape: WidgetStatePropertyAll(
          RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(innerRadius),
          ),
        ),
        backgroundColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.selected)
              ? scheme.primaryContainer
              : scheme.surfaceContainerHighest,
        ),
        foregroundColor: WidgetStatePropertyAll(scheme.onSurface),
        side: WidgetStatePropertyAll(BorderSide(color: scheme.outline)),
        visualDensity: VisualDensity.compact,
        padding: const WidgetStatePropertyAll(
          EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        ),
        textStyle: const WidgetStatePropertyAll(
          TextStyle(
            fontSize: 13,
            fontFamilyFallback: ['Noto Sans TC', 'Microsoft JhengHei'],
          ),
        ),
      ),
    ),
    sliderTheme: SliderThemeData(
      activeTrackColor: scheme.primary,
      thumbColor: scheme.primary,
      inactiveTrackColor: scheme.surfaceContainerHighest,
    ),
    switchTheme: SwitchThemeData(
      thumbColor: WidgetStateProperty.resolveWith(
        (states) => states.contains(WidgetState.selected)
            ? scheme.onPrimary
            : scheme.onSurfaceVariant,
      ),
      trackColor: WidgetStateProperty.resolveWith(
        (states) => states.contains(WidgetState.selected)
            ? scheme.primary
            : scheme.surfaceContainerHighest,
      ),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: scheme.surfaceContainerHigh,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(dialogRadius),
        side: BorderSide(color: scheme.outlineVariant, width: 0.7),
      ),
      titleTextStyle: TextStyle(
        fontSize: 16,
        fontWeight: FontWeight.w700,
        color: scheme.onSurface,
      ),
      contentTextStyle: TextStyle(fontSize: 13, color: scheme.onSurfaceVariant),
    ),
    dividerTheme: DividerThemeData(color: scheme.outlineVariant),
    listTileTheme: ListTileThemeData(
      dense: true,
      visualDensity: VisualDensity.compact,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(cardRadius),
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      isDense: true,
      filled: true,
      fillColor: scheme.surfaceContainerHighest,
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(innerRadius),
        borderSide: BorderSide.none,
      ),
      contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      hintStyle: TextStyle(fontSize: 12.5, color: scheme.onSurfaceVariant),
    ),
    // No tooltips anywhere in the app (same rule as WMP).
    tooltipTheme: const TooltipThemeData(
      triggerMode: TooltipTriggerMode.manual,
      showDuration: Duration.zero,
      waitDuration: Duration(days: 365),
    ),
  );
}
