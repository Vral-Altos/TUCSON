import 'package:flutter/material.dart';

import '../theme.dart';

class MenuItem {
  const MenuItem(this.label, this.onTap, {this.icon, this.shortcut, this.color, this.enabled = true});
  const MenuItem.divider() : label = '', onTap = null, icon = null, shortcut = null, color = null, enabled = false;

  final String label;
  final VoidCallback? onTap;
  final IconData? icon;
  final String? shortcut;
  final Color? color;
  final bool enabled;

  bool get isDivider => label.isEmpty;
}

/// A compact right-click menu.
class ContextMenu extends StatelessWidget {
  const ContextMenu({super.key, required this.items, required this.onClose, this.title});

  final List<MenuItem> items;
  final VoidCallback onClose;
  final String? title;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Material(
      type: MaterialType.transparency,
      child: Container(
        width: 232,
        padding: const EdgeInsets.symmetric(vertical: 5),
        decoration: panelDecoration(p, radius: 10),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (title != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 4, 12, 6),
                child: Text(title!.toUpperCase(),
                    style: TextStyle(fontSize: 10, letterSpacing: 0.8, fontWeight: FontWeight.w700, color: p.faint)),
              ),
            for (final item in items)
              if (item.isDivider)
                Container(height: 1, color: p.border, margin: const EdgeInsets.symmetric(vertical: 4))
              else
                _Row(item: item, onClose: onClose),
          ],
        ),
      ),
    );
  }
}

class _Row extends StatefulWidget {
  const _Row({required this.item, required this.onClose});
  final MenuItem item;
  final VoidCallback onClose;

  @override
  State<_Row> createState() => _RowState();
}

class _RowState extends State<_Row> {
  bool hover = false;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final item = widget.item;
    final color = !item.enabled ? p.faint : (item.color ?? p.text);
    return MouseRegion(
      onEnter: (_) => setState(() => hover = true),
      onExit: (_) => setState(() => hover = false),
      cursor: item.enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: item.enabled
            ? () {
                widget.onClose();
                item.onTap?.call();
              }
            : null,
        child: Container(
          margin: const EdgeInsets.symmetric(horizontal: 5),
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          decoration: BoxDecoration(
            color: hover && item.enabled ? p.accent.withValues(alpha: 0.14) : null,
            borderRadius: BorderRadius.circular(6),
          ),
          child: Row(
            children: [
              SizedBox(width: 22, child: item.icon == null ? null : Icon(item.icon, size: 15, color: item.color ?? p.muted)),
              Expanded(child: Text(item.label, style: TextStyle(fontSize: 13, color: color))),
              if (item.shortcut != null) Text(item.shortcut!, style: TextStyle(fontSize: 11, color: p.faint)),
            ],
          ),
        ),
      ),
    );
  }
}
