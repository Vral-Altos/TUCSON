import 'package:flutter/material.dart';

import '../../data/prefs.dart';
import '../theme.dart';

/// Bumped to put every panel back in its dock.
final panelResets = ValueNotifier<int>(0);

/// Forgets every panel's place: all back in their docks.
void resetPanels(Iterable<String> ids) {
  for (final id in ids) {
    Prefs.set('panel.$id', '');
  }
  panelResets.value++;
}

/// A floating panel over the canvas. Its header (a [PanelDragArea]) drags it
/// anywhere; the place is kept per panel in this browser, and clamped into
/// the window (again when the window changes size). Near a window edge it
/// snaps to the usual margin. Double-click its grip ([PanelGripIcon] or
/// [PanelGripBar]) to put it back in its [dock].
///
/// Give it the whole overlay area (e.g. [Positioned.fill]): only the panel
/// itself takes pointer events, the rest falls through to the canvas.
class FloatingPanel extends StatefulWidget {
  const FloatingPanel({super.key, required this.id, required this.dock, required this.child});

  final String id;

  /// Where it sits by default, for this window and panel size.
  final Offset Function(Size window, Size panel) dock;
  final Widget child;

  static const margin = 12.0;
  static const snap = 16.0;

  @override
  State<FloatingPanel> createState() => FloatingPanelState();
}

class FloatingPanelState extends State<FloatingPanel> {
  /// Where the operator put it (null: docked).
  Offset? place;

  /// Where it was last laid out (clamped).
  Offset _shown = Offset.zero;
  Size _window = Size.zero, _size = Size.zero;
  bool dragging = false;

  bool get isDocked => place == null;

  @override
  void initState() {
    super.initState();
    _load();
    panelResets.addListener(_onReset);
  }

  @override
  void dispose() {
    panelResets.removeListener(_onReset);
    super.dispose();
  }

  void _load() {
    final v = Prefs.get('panel.${widget.id}');
    final parts = v == null || v.isEmpty ? const <String>[] : v.split(',');
    final x = parts.length == 2 ? double.tryParse(parts[0]) : null, y = parts.length == 2 ? double.tryParse(parts[1]) : null;
    place = x == null || y == null ? null : Offset(x, y);
  }

  void _onReset() => setState(_load);

  void startDrag() {
    setState(() {
      dragging = true;
      place = _shown;
    });
  }

  void drag(Offset delta) => setState(() => place = (place ?? _shown) + delta);

  void endDrag() {
    final p = _clamp(place ?? _shown, _window, _size);
    const m = FloatingPanel.margin, s = FloatingPanel.snap;
    var x = p.dx, y = p.dy;
    if (x < m + s) x = m;
    if (y < m + s) y = m;
    if (_window.width - (x + _size.width) < m + s) x = _window.width - _size.width - m;
    if (_window.height - (y + _size.height) < m + s) y = _window.height - _size.height - m;
    final snapped = _clamp(Offset(x, y), _window, _size);
    setState(() {
      dragging = false;
      place = snapped;
    });
    Prefs.set('panel.${widget.id}', '${snapped.dx.toStringAsFixed(1)},${snapped.dy.toStringAsFixed(1)}');
  }

  /// Back to its dock.
  void dock() {
    Prefs.set('panel.${widget.id}', '');
    setState(() => place = null);
  }

  static Offset _clamp(Offset o, Size window, Size panel) => Offset(
    o.dx.clamp(0, (window.width - panel.width).clamp(0, double.infinity)).toDouble(),
    o.dy.clamp(0, (window.height - panel.height).clamp(0, double.infinity)).toDouble(),
  );

  @override
  Widget build(BuildContext context) => CustomSingleChildLayout(
    delegate: _PanelLayout(this, place),
    child: widget.child,
  );
}

class _PanelLayout extends SingleChildLayoutDelegate {
  _PanelLayout(this.panel, this.place);
  final FloatingPanelState panel;
  final Offset? place;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) => constraints.loosen();

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    final o = FloatingPanelState._clamp(place ?? panel.widget.dock(size, childSize), size, childSize);
    panel
      .._shown = o
      .._window = size
      .._size = childSize;
    return o;
  }

  @override
  bool shouldRelayout(_PanelLayout old) => true;
}

/// Drags the panel it is in (its header); nothing outside a [FloatingPanel].
class PanelDragArea extends StatelessWidget {
  const PanelDragArea({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final panel = context.findAncestorStateOfType<FloatingPanelState>();
    if (panel == null) return child;
    return MouseRegion(
      cursor: SystemMouseCursors.move,
      child: GestureDetector(
        behavior: HitTestBehavior.translucent,
        onPanStart: (_) => panel.startDrag(),
        onPanUpdate: (d) => panel.drag(d.delta),
        onPanEnd: (_) => panel.endDrag(),
        onPanCancel: () {
          if (panel.dragging) panel.endDrag();
        },
        child: child,
      ),
    );
  }
}

/// The grip icon in a panel's header: drag to move, double-click to dock.
class PanelGripIcon extends StatelessWidget {
  const PanelGripIcon({super.key});

  @override
  Widget build(BuildContext context) {
    final panel = context.findAncestorStateOfType<FloatingPanelState>();
    if (panel == null) return const SizedBox.shrink();
    return Tooltip(
      message: 'Drag to move · double-click to dock',
      waitDuration: const Duration(milliseconds: 600),
      child: GestureDetector(
        key: const ValueKey('panel-grip'),
        onDoubleTap: panel.dock,
        child: Padding(
          padding: const EdgeInsets.only(right: 4),
          child: Icon(Icons.drag_indicator_rounded, size: 16, color: VaColors.faint),
        ),
      ),
    );
  }
}

/// A thin grip strip on top of a panel without a header of its own.
class PanelGripBar extends StatelessWidget {
  const PanelGripBar({super.key});

  @override
  Widget build(BuildContext context) {
    final panel = context.findAncestorStateOfType<FloatingPanelState>();
    if (panel == null) return const SizedBox.shrink();
    return PanelDragArea(
      child: Tooltip(
        message: 'Drag to move · double-click to dock',
        waitDuration: const Duration(milliseconds: 600),
        child: GestureDetector(
          key: const ValueKey('panel-grip'),
          onDoubleTap: panel.dock,
          child: SizedBox(
            height: 14,
            child: Center(
              child: Container(width: 36, height: 4, decoration: BoxDecoration(color: VaColors.border, borderRadius: BorderRadius.circular(2))),
            ),
          ),
        ),
      ),
    );
  }
}

/// A floating panel's look: its header (drag it, close it) over its body.
class PanelFrame extends StatelessWidget {
  const PanelFrame({super.key, required this.title, required this.icon, required this.child, required this.width, this.height, this.maxHeight = 600, this.shortcut, this.onClose, this.actions = const [], this.highlight = false});
  final String title;
  final IconData icon;
  final Widget child;
  final double width, maxHeight;

  /// Null: as high as what is in it, up to [maxHeight].
  final double? height;
  final String? shortcut;
  final VoidCallback? onClose;
  final List<Widget> actions;
  final bool highlight;

  @override
  Widget build(BuildContext context) => Container(
    width: width,
    height: height,
    constraints: height == null ? BoxConstraints(maxHeight: maxHeight) : null,
    decoration: vaOverlayDecoration(radius: 14),
    foregroundDecoration: highlight ? BoxDecoration(borderRadius: BorderRadius.circular(14), border: Border.all(color: VaColors.accentText, width: 2)) : null,
    child: ClipRRect(
      borderRadius: BorderRadius.circular(14),
      child: Material(
        type: MaterialType.transparency,
        child: Column(mainAxisSize: height == null ? MainAxisSize.min : MainAxisSize.max, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          PanelDragArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(10, 8, 6, 4),
              child: Row(children: [
                const PanelGripIcon(),
                Icon(icon, size: 16, color: VaColors.accentText),
                const SizedBox(width: 8),
                Flexible(child: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: VaColors.text))),
                const Spacer(),
                ...actions,
                if (onClose != null)
                  IconButton(
                    tooltip: shortcut == null ? 'Close' : 'Close ($shortcut)',
                    visualDensity: VisualDensity.compact,
                    icon: Icon(Icons.close_rounded, size: 17, color: VaColors.muted),
                    onPressed: onClose,
                  ),
              ]),
            ),
          ),
          height == null ? Flexible(child: child) : Expanded(child: child),
        ]),
      ),
    ),
  );
}

/// Grey lines where a list will be, while the plan loads.
class ListSkeleton extends StatelessWidget {
  const ListSkeleton({super.key, this.rows = 6});
  final int rows;

  @override
  Widget build(BuildContext context) => Padding(
    key: const ValueKey('skeleton'),
    padding: const EdgeInsets.all(14),
    child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
      for (var i = 0; i < rows; i++)
        Container(
          height: 12,
          width: 220 - 30.0 * (i % 3),
          margin: const EdgeInsets.only(bottom: 14),
          decoration: BoxDecoration(color: VaColors.border.withValues(alpha: 0.6), borderRadius: BorderRadius.circular(4)),
        ),
    ]),
  );
}
