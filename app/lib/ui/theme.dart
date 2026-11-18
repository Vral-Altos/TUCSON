import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:plan_core/plan_core.dart';

/// TUCSON's colours: a quiet canvas, one accent, and a hue per node kind.
@immutable
class Palette extends ThemeExtension<Palette> {
  const Palette({
    required this.canvas,
    required this.surface,
    required this.surfaceRaised,
    required this.border,
    required this.text,
    required this.muted,
    required this.faint,
    required this.accent,
    required this.danger,
    required this.warning,
    required this.success,
    required this.grid,
    required this.gridStrong,
    required this.weekend,
    required this.dark,
  });

  final Color canvas, surface, surfaceRaised, border, text, muted, faint;
  final Color accent, danger, warning, success, grid, gridStrong, weekend;
  final bool dark;

  static const darkPalette = Palette(
    canvas: Color(0xFF0D0E11),
    surface: Color(0xFF16171B),
    surfaceRaised: Color(0xFF1D1F24),
    border: Color(0xFF2A2C33),
    text: Color(0xFFE9EAEE),
    muted: Color(0xFF8D919C),
    faint: Color(0xFF5A5E68),
    accent: Color(0xFF8AA4FF),
    danger: Color(0xFFFF6B6B),
    warning: Color(0xFFF2B84B),
    success: Color(0xFF4CC38A),
    grid: Color(0xFF1E2026),
    gridStrong: Color(0xFF2E3139),
    weekend: Color(0x08FFFFFF),
    dark: true,
  );

  static const lightPalette = Palette(
    canvas: Color(0xFFF6F6F3),
    surface: Color(0xFFFFFFFF),
    surfaceRaised: Color(0xFFFFFFFF),
    border: Color(0xFFE2E2DD),
    text: Color(0xFF1B1C1F),
    muted: Color(0xFF6A6E77),
    faint: Color(0xFFA4A7AE),
    accent: Color(0xFF3D63DD),
    danger: Color(0xFFD93F3F),
    warning: Color(0xFFC98A12),
    success: Color(0xFF218358),
    grid: Color(0xFFE6E6E1),
    gridStrong: Color(0xFFD3D3CD),
    weekend: Color(0x06000000),
    dark: false,
  );

  Color kind(NodeKind k) => switch (k) {
    NodeKind.goal => dark ? const Color(0xFFF5B342) : const Color(0xFFD08A0B),
    NodeKind.project => dark ? const Color(0xFF9D8CFF) : const Color(0xFF6E56CF),
    NodeKind.milestone => dark ? const Color(0xFFF7709F) : const Color(0xFFD6336C),
    NodeKind.feature => dark ? const Color(0xFF46C2D6) : const Color(0xFF0E8EA3),
    NodeKind.task => dark ? const Color(0xFF6B9BFF) : const Color(0xFF3D63DD),
    NodeKind.subtask => dark ? const Color(0xFF93A3C8) : const Color(0xFF5B6B92),
    NodeKind.session => dark ? const Color(0xFF3DCB91) : const Color(0xFF218358),
    NodeKind.event => dark ? const Color(0xFFF4874B) : const Color(0xFFD9601A),
    NodeKind.decision => dark ? const Color(0xFFE9CB4F) : const Color(0xFFA68A0C),
    NodeKind.note => dark ? const Color(0xFF9DA2AB) : const Color(0xFF80858E),
  };

  @override
  Palette copyWith() => this;

  @override
  Palette lerp(Palette? other, double t) => t < 0.5 || other == null ? this : other;
}

extension PaletteOf on BuildContext {
  Palette get palette => Theme.of(this).extension<Palette>()!;
}

IconData kindIcon(NodeKind k) => switch (k) {
  NodeKind.goal => Icons.flag_outlined,
  NodeKind.project => Icons.folder_outlined,
  NodeKind.milestone => Icons.diamond_outlined,
  NodeKind.feature => Icons.extension_outlined,
  NodeKind.task => Icons.check_box_outline_blank_rounded,
  NodeKind.subtask => Icons.subdirectory_arrow_right_rounded,
  NodeKind.session => Icons.timer_outlined,
  NodeKind.event => Icons.event_outlined,
  NodeKind.decision => Icons.call_split_rounded,
  NodeKind.note => Icons.notes_rounded,
};

ThemeData tucsonTheme(Brightness brightness, {bool fonts = true}) {
  final p = brightness == Brightness.dark ? Palette.darkPalette : Palette.lightPalette;
  final base = ThemeData(
    brightness: brightness,
    useMaterial3: true,
    colorScheme: ColorScheme.fromSeed(
      seedColor: p.accent,
      brightness: brightness,
      surface: p.surface,
      primary: p.accent,
      error: p.danger,
    ),
    scaffoldBackgroundColor: p.canvas,
    extensions: [p],
    splashFactory: NoSplash.splashFactory,
    tooltipTheme: TooltipThemeData(
      waitDuration: const Duration(milliseconds: 500),
      decoration: BoxDecoration(color: p.surfaceRaised, borderRadius: BorderRadius.circular(6), border: Border.all(color: p.border)),
      textStyle: TextStyle(color: p.text, fontSize: 12),
    ),
    textSelectionTheme: TextSelectionThemeData(cursorColor: p.accent, selectionColor: p.accent.withValues(alpha: 0.3)),
    inputDecorationTheme: InputDecorationTheme(
      isDense: true,
      filled: true,
      fillColor: p.canvas.withValues(alpha: p.dark ? 0.6 : 0.5),
      contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
      hintStyle: TextStyle(color: p.faint),
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide(color: p.border)),
      enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide(color: p.border)),
      focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide(color: p.accent, width: 1.4)),
    ),
  );
  final text = base.textTheme.apply(bodyColor: p.text, displayColor: p.text);
  return base.copyWith(textTheme: fonts ? GoogleFonts.interTextTheme(text) : text);
}

/// Floating panel chrome shared by every overlay.
BoxDecoration panelDecoration(Palette p, {double radius = 12}) => BoxDecoration(
  color: p.surface.withValues(alpha: p.dark ? 0.94 : 0.97),
  borderRadius: BorderRadius.circular(radius),
  border: Border.all(color: p.border),
  boxShadow: [
    BoxShadow(color: Colors.black.withValues(alpha: p.dark ? 0.45 : 0.08), blurRadius: 24, offset: const Offset(0, 8)),
  ],
);
