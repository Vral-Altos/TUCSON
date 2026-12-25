import 'package:flutter/material.dart';
import 'package:plan_core/plan_core.dart';
import 'package:ui_mesh/ui_mesh.dart';

export 'package:ui_mesh/ui_mesh.dart';

/// TUCSON's own colour on top of the VA system (`ui_mesh`): a hue per node
/// kind. The canvas grid is the shared schedule views' (`VaScheduleColors`).
Color kindColor(NodeKind k) => switch (k) {
  NodeKind.goal => const Color(0xFFF5B342),
  NodeKind.subgoal => const Color(0xFFE0A45C),
  NodeKind.strategy => const Color(0xFFC98BE0),
  NodeKind.project => const Color(0xFF9D8CFF),
  NodeKind.milestone => const Color(0xFFF7709F),
  NodeKind.deliverable => const Color(0xFF46C2D6),
  NodeKind.stratagem => const Color(0xFF93A3C8),
  NodeKind.task => const Color(0xFF6B9BFF),
  NodeKind.session => const Color(0xFF3DCB91),
  NodeKind.event => const Color(0xFFF4874B),
  NodeKind.decision => const Color(0xFFE9CB4F),
  NodeKind.note => const Color(0xFF9DA2AB),
};

/// A node's colour on the canvas: a calendar event's colour in Google
/// Calendar (its own, else its calendar's), otherwise its kind's.
Color nodeHue(PlanNode n) => calendarColor(n.color) ?? workHue(n);

/// A node's colour by kind; an Ironforge Session's is mostly drained of it.
Color workHue(PlanNode n) => n.isAgentWork ? Color.lerp(kindColor(n.kind), VaColors.faint, 0.65)! : kindColor(n.kind);

/// A node's icon: its kind's, or Ironforge's.
IconData workIcon(PlanNode n) => n.isAgentWork ? Icons.smart_toy_outlined : kindIcon(n.kind);

/// On the schedule, an Event in a calendar is filled with its calendar's
/// colour (its own colour first, as Google shows it); everything else sits on
/// a neutral surface with its kind's colour as outline and icon.
bool calendarColoured(PlanNode n) => n.isFromCalendar && calendarColor(n.color) != null;

/// `#rrggbb` → a colour, or null.
Color? calendarColor(String? hex) {
  if (hex == null || !RegExp(r'^#[0-9a-fA-F]{6}$').hasMatch(hex)) return null;
  return Color(0xFF000000 | int.parse(hex.substring(1), radix: 16));
}

IconData kindIcon(NodeKind k) => switch (k) {
  NodeKind.goal => Icons.flag_outlined,
  NodeKind.subgoal => Icons.outlined_flag_rounded,
  NodeKind.strategy => Icons.route_outlined,
  NodeKind.project => Icons.folder_outlined,
  NodeKind.milestone => Icons.diamond_outlined,
  NodeKind.deliverable => Icons.inventory_2_outlined,
  NodeKind.stratagem => Icons.extension_outlined,
  NodeKind.task => Icons.check_box_outline_blank_rounded,
  NodeKind.session => Icons.timer_outlined,
  NodeKind.event => Icons.event_outlined,
  NodeKind.decision => Icons.call_split_rounded,
  NodeKind.note => Icons.notes_rounded,
};
