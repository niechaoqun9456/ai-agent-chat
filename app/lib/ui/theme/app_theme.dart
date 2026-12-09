import 'package:material_ui/material_ui.dart';

/// Semantic design tokens shared across all chat UI surfaces.
/// Provides a cohesive editorial-indigo palette in both light and dark modes,
/// with a safe fallback when a widget is rendered inside a plain MaterialApp.
@immutable
class AppPalette extends ThemeExtension<AppPalette> {
  const AppPalette({
    required this.canvas,
    required this.sidebar,
    required this.surface,
    required this.surfaceMuted,
    required this.surfaceHover,
    required this.border,
    required this.borderStrong,
    required this.ink,
    required this.inkSecondary,
    required this.inkMuted,
    required this.accent,
    required this.accentStrong,
    required this.accentSoft,
    required this.accentBorder,
    required this.interactionHover,
    required this.interactionPressed,
    required this.userGradientStart,
    required this.userGradientEnd,
    required this.userOnBubble,
    required this.success,
    required this.successSoft,
    required this.successBorder,
    required this.danger,
    required this.dangerSoft,
    required this.dangerBorder,
    required this.warning,
    required this.warningSoft,
    required this.codeBg,
    required this.shadowColor,
  });

  final Color canvas;
  final Color sidebar;
  final Color surface;
  final Color surfaceMuted;
  final Color surfaceHover;
  final Color border;
  final Color borderStrong;
  final Color ink;
  final Color inkSecondary;
  final Color inkMuted;
  final Color accent;
  final Color accentStrong;
  final Color accentSoft;
  final Color accentBorder;

  /// Translucent accent overlays for hover and press feedback.
  ///
  /// These are separate from [accentSoft] because that token is opaque in light
  /// mode but already low-alpha in dark mode; reusing it with `withValues(alpha:)`
  /// replaces its alpha and turns dark surfaces into saturated indigo slabs.
  final Color interactionHover;
  final Color interactionPressed;
  final Color userGradientStart;
  final Color userGradientEnd;
  final Color userOnBubble;
  final Color success;
  final Color successSoft;
  final Color successBorder;
  final Color danger;
  final Color dangerSoft;
  final Color dangerBorder;
  final Color warning;
  final Color warningSoft;
  final Color codeBg;
  final Color shadowColor;

  static const AppPalette light = AppPalette(
    canvas: Color(0xFFF7F8FC),
    sidebar: Color(0xFFF1F3F9),
    surface: Color(0xFFFFFFFF),
    surfaceMuted: Color(0xFFF4F6FA),
    surfaceHover: Color(0xFFEAEEF6),
    border: Color(0xFFE4E8F1),
    borderStrong: Color(0xFFD0D7E5),
    ink: Color(0xFF0F172A),
    inkSecondary: Color(0xFF475569),
    inkMuted: Color(0xFF8492A6),
    accent: Color(0xFF4361EE),
    accentStrong: Color(0xFF3349D6),
    accentSoft: Color(0xFFEEF2FF),
    accentBorder: Color(0xFFC7D2FE),
    interactionHover: Color(0x0F4361EE),
    interactionPressed: Color(0x1A4361EE),
    userGradientStart: Color(0xFF4F6DF5),
    userGradientEnd: Color(0xFF3A52D9),
    userOnBubble: Color(0xFFFFFFFF),
    success: Color(0xFF059669),
    successSoft: Color(0xFFECFDF5),
    successBorder: Color(0xFFA7F3D0),
    danger: Color(0xFFDC2626),
    dangerSoft: Color(0xFFFEF2F2),
    dangerBorder: Color(0xFFFECACA),
    warning: Color(0xFFD97706),
    warningSoft: Color(0xFFFFFBEB),
    codeBg: Color(0xFFF3F5FA),
    shadowColor: Color(0x0E0F172A),
  );

  static const AppPalette dark = AppPalette(
    canvas: Color(0xFF0C101A),
    sidebar: Color(0xFF101624),
    surface: Color(0xFF151C2C),
    surfaceMuted: Color(0xFF1A2336),
    surfaceHover: Color(0xFF212C43),
    border: Color(0xFF243047),
    borderStrong: Color(0xFF334361),
    ink: Color(0xFFF1F5F9),
    inkSecondary: Color(0xFFA8B5CA),
    inkMuted: Color(0xFF6B7A94),
    accent: Color(0xFF6B85FF),
    accentStrong: Color(0xFF859BFF),
    accentSoft: Color(0x246B85FF),
    accentBorder: Color(0x556B85FF),
    interactionHover: Color(0x1A6B85FF),
    interactionPressed: Color(0x2E6B85FF),
    userGradientStart: Color(0xFF5570F6),
    userGradientEnd: Color(0xFF3D55DC),
    userOnBubble: Color(0xFFFFFFFF),
    success: Color(0xFF34D399),
    successSoft: Color(0x2010B981),
    successBorder: Color(0x4D34D399),
    danger: Color(0xFFF87171),
    dangerSoft: Color(0x24EF4444),
    dangerBorder: Color(0x55F87171),
    warning: Color(0xFFFBBF24),
    warningSoft: Color(0x20F59E0B),
    codeBg: Color(0xFF0E1422),
    shadowColor: Color(0x40000000),
  );

  static AppPalette of(BuildContext context) {
    final ext = Theme.of(context).extension<AppPalette>();
    if (ext != null) return ext;
    return Theme.of(context).brightness == Brightness.dark ? dark : light;
  }

  @override
  AppPalette copyWith({
    Color? canvas,
    Color? sidebar,
    Color? surface,
    Color? surfaceMuted,
    Color? surfaceHover,
    Color? border,
    Color? borderStrong,
    Color? ink,
    Color? inkSecondary,
    Color? inkMuted,
    Color? accent,
    Color? accentStrong,
    Color? accentSoft,
    Color? accentBorder,
    Color? interactionHover,
    Color? interactionPressed,
    Color? userGradientStart,
    Color? userGradientEnd,
    Color? userOnBubble,
    Color? success,
    Color? successSoft,
    Color? successBorder,
    Color? danger,
    Color? dangerSoft,
    Color? dangerBorder,
    Color? warning,
    Color? warningSoft,
    Color? codeBg,
    Color? shadowColor,
  }) {
    return AppPalette(
      canvas: canvas ?? this.canvas,
      sidebar: sidebar ?? this.sidebar,
      surface: surface ?? this.surface,
      surfaceMuted: surfaceMuted ?? this.surfaceMuted,
      surfaceHover: surfaceHover ?? this.surfaceHover,
      border: border ?? this.border,
      borderStrong: borderStrong ?? this.borderStrong,
      ink: ink ?? this.ink,
      inkSecondary: inkSecondary ?? this.inkSecondary,
      inkMuted: inkMuted ?? this.inkMuted,
      accent: accent ?? this.accent,
      accentStrong: accentStrong ?? this.accentStrong,
      accentSoft: accentSoft ?? this.accentSoft,
      accentBorder: accentBorder ?? this.accentBorder,
      interactionHover: interactionHover ?? this.interactionHover,
      interactionPressed: interactionPressed ?? this.interactionPressed,
      userGradientStart: userGradientStart ?? this.userGradientStart,
      userGradientEnd: userGradientEnd ?? this.userGradientEnd,
      userOnBubble: userOnBubble ?? this.userOnBubble,
      success: success ?? this.success,
      successSoft: successSoft ?? this.successSoft,
      successBorder: successBorder ?? this.successBorder,
      danger: danger ?? this.danger,
      dangerSoft: dangerSoft ?? this.dangerSoft,
      dangerBorder: dangerBorder ?? this.dangerBorder,
      warning: warning ?? this.warning,
      warningSoft: warningSoft ?? this.warningSoft,
      codeBg: codeBg ?? this.codeBg,
      shadowColor: shadowColor ?? this.shadowColor,
    );
  }

  @override
  AppPalette lerp(covariant ThemeExtension<AppPalette>? other, double t) {
    if (other is! AppPalette) return this;
    return AppPalette(
      canvas: Color.lerp(canvas, other.canvas, t)!,
      sidebar: Color.lerp(sidebar, other.sidebar, t)!,
      surface: Color.lerp(surface, other.surface, t)!,
      surfaceMuted: Color.lerp(surfaceMuted, other.surfaceMuted, t)!,
      surfaceHover: Color.lerp(surfaceHover, other.surfaceHover, t)!,
      border: Color.lerp(border, other.border, t)!,
      borderStrong: Color.lerp(borderStrong, other.borderStrong, t)!,
      ink: Color.lerp(ink, other.ink, t)!,
      inkSecondary: Color.lerp(inkSecondary, other.inkSecondary, t)!,
      inkMuted: Color.lerp(inkMuted, other.inkMuted, t)!,
      accent: Color.lerp(accent, other.accent, t)!,
      accentStrong: Color.lerp(accentStrong, other.accentStrong, t)!,
      accentSoft: Color.lerp(accentSoft, other.accentSoft, t)!,
      accentBorder: Color.lerp(accentBorder, other.accentBorder, t)!,
      interactionHover: Color.lerp(
        interactionHover,
        other.interactionHover,
        t,
      )!,
      interactionPressed: Color.lerp(
        interactionPressed,
        other.interactionPressed,
        t,
      )!,
      userGradientStart:
          Color.lerp(userGradientStart, other.userGradientStart, t)!,
      userGradientEnd: Color.lerp(userGradientEnd, other.userGradientEnd, t)!,
      userOnBubble: Color.lerp(userOnBubble, other.userOnBubble, t)!,
      success: Color.lerp(success, other.success, t)!,
      successSoft: Color.lerp(successSoft, other.successSoft, t)!,
      successBorder: Color.lerp(successBorder, other.successBorder, t)!,
      danger: Color.lerp(danger, other.danger, t)!,
      dangerSoft: Color.lerp(dangerSoft, other.dangerSoft, t)!,
      dangerBorder: Color.lerp(dangerBorder, other.dangerBorder, t)!,
      warning: Color.lerp(warning, other.warning, t)!,
      warningSoft: Color.lerp(warningSoft, other.warningSoft, t)!,
      codeBg: Color.lerp(codeBg, other.codeBg, t)!,
      shadowColor: Color.lerp(shadowColor, other.shadowColor, t)!,
    );
  }
}

class AppTheme {
  const AppTheme._();

  static ThemeData light() => _build(Brightness.light, AppPalette.light);

  static ThemeData dark() => _build(Brightness.dark, AppPalette.dark);

  static ThemeData _build(Brightness brightness, AppPalette palette) {
    final colorScheme = ColorScheme.fromSeed(
      seedColor: palette.accent,
      brightness: brightness,
      surface: palette.surface,
    ).copyWith(
      primary: palette.accent,
      surface: palette.surface,
      onSurface: palette.ink,
      onSurfaceVariant: palette.inkSecondary,
      outline: palette.borderStrong,
      outlineVariant: palette.border,
      error: palette.danger,
      errorContainer: palette.dangerSoft,
      onErrorContainer: palette.danger,
    );

    return ThemeData(
      useMaterial3: true,
      brightness: brightness,
      colorScheme: colorScheme,
      scaffoldBackgroundColor: palette.canvas,
      hoverColor: palette.interactionHover,
      focusColor: palette.interactionHover,
      highlightColor: palette.interactionPressed,
      splashColor: palette.accent.withValues(alpha: 0.08),
      extensions: [palette],
      appBarTheme: AppBarTheme(
        backgroundColor: palette.canvas,
        foregroundColor: palette.ink,
        elevation: 0,
        scrolledUnderElevation: 0,
        surfaceTintColor: Colors.transparent,
        centerTitle: false,
        titleTextStyle: TextStyle(
          color: palette.ink,
          fontSize: 16,
          fontWeight: FontWeight.w600,
          letterSpacing: -0.2,
        ),
      ),
      dividerTheme: DividerThemeData(
        color: palette.border,
        thickness: 1,
        space: 1,
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: palette.surface,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: BorderSide(color: palette.border),
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: palette.accent,
          foregroundColor: Colors.white,
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: palette.inkSecondary,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        ),
      ),
      iconButtonTheme: IconButtonThemeData(
        style: IconButton.styleFrom(
          foregroundColor: palette.inkSecondary,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
          ),
        ),
      ),
      tooltipTheme: TooltipThemeData(
        waitDuration: const Duration(milliseconds: 450),
        decoration: BoxDecoration(
          color: palette.ink,
          borderRadius: BorderRadius.circular(8),
        ),
        textStyle: TextStyle(
          color: palette.surface,
          fontSize: 12,
          fontWeight: FontWeight.w500,
        ),
      ),
    );
  }
}
