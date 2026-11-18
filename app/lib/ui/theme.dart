import 'package:flutter/material.dart';
import 'package:plan_core/plan_core.dart';

export 'package:ui_mesh/ui_mesh.dart';

/// TUCSON's own colours, on top of the VA system (`ui_mesh`): the canvas grid
/// and a hue per node kind. Everything else is `VaColors`.
abstract final class TucsonCanvas {
  /// Minor grid lines and lanes, a shade above the canvas.
  static const grid = Color(0xFF101A28);

  /// Major grid lines (weeks, months), ruler ticks.
  static const gridStrong = Color(0xFF1C2B3F);

  /// Weekend columns on the Timescale.
  static const weekend = Color(0x08F1FAEE);
}

/// A hue per node kind, tuned to read on the navy canvas.
Color kindColor(NodeKind k) => switch (k) {
  NodeKind.goal => const Color(0xFFF5B342),
  NodeKind.project => const Color(0xFF9D8CFF),
  NodeKind.milestone => const Color(0xFFF7709F),
  NodeKind.feature => const Color(0xFF46C2D6),
  NodeKind.task => const Color(0xFF6B9BFF),
  NodeKind.subtask => const Color(0xFF93A3C8),
  NodeKind.session => const Color(0xFF3DCB91),
  NodeKind.event => const Color(0xFFF4874B),
  NodeKind.decision => const Color(0xFFE9CB4F),
  NodeKind.note => const Color(0xFF9DA2AB),
};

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
