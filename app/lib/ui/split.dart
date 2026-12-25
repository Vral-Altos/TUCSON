import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/prefs.dart';
import '../data/providers.dart';

/// Below this width a split stacks its panes (one above the other).
const splitSideBySideWidth = 1100.0;

/// What a pane can show instead of a canvas. It never takes the focus: the
/// canvas in the other pane is the active one.
const paneViews = {'view:uso': 'USO', 'view:today': 'Today'};
bool isPaneView(String id) => paneViews.containsKey(id);

/// Two canvases side by side, or a canvas and one of [paneViews]. The focused pane's canvas is always the
/// active canvas (so the tabs, shortcuts, panels and chat follow it); this
/// keeps the other pane's canvas, the divider and which side has the focus.
@immutable
class SplitState {
  const SplitState({required this.other, this.ratio = 0.5, this.focused = 0});

  /// The canvas in the pane without the focus.
  final String other;

  /// The first pane's share of the width (or height).
  final double ratio;

  /// 0: the first pane (left, or top) has the focus; 1: the second.
  final int focused;

  SplitState copyWith({String? other, double? ratio, int? focused}) =>
      SplitState(other: other ?? this.other, ratio: ratio ?? this.ratio, focused: focused ?? this.focused);

  String encode() => '$other|${ratio.toStringAsFixed(3)}|$focused';

  static SplitState? decode(String? v) {
    final p = v == null || v.isEmpty ? const <String>[] : v.split('|');
    if (p.length != 3 || p[0].isEmpty) return null;
    final r = double.tryParse(p[1]), f = int.tryParse(p[2]);
    if (r == null || f == null) return null;
    return SplitState(other: p[0], ratio: r.clamp(0.2, 0.8), focused: f == 1 ? 1 : 0);
  }

  @override
  bool operator ==(Object other) => other is SplitState && other.other == this.other && other.ratio == ratio && other.focused == focused;

  @override
  int get hashCode => Object.hash(other, ratio, focused);
}

/// The split (null: one canvas), kept in this browser.
final splitProvider = NotifierProvider<SplitNotifier, SplitState?>(SplitNotifier.new);

class SplitNotifier extends Notifier<SplitState?> {
  @override
  SplitState? build() => SplitState.decode(Prefs.get('split'));

  void _set(SplitState? s) {
    state = s;
    Prefs.set('split', s?.encode() ?? '');
  }

  /// A second pane with [other] (the first pane keeps the focus).
  void open(String other) => _set(SplitState(other: other, ratio: state?.ratio ?? 0.5));

  void close() => _set(null);

  /// Pane [pane] (0 or 1) takes the focus: its canvas becomes the active one.
  void focus(int pane) {
    final s = state;
    if (s == null || s.focused == pane || isPaneView(s.other)) return;
    final active = ref.read(activeCanvasProvider);
    ref.read(activeCanvasProvider.notifier).focus(s.other);
    _set(SplitState(other: active ?? s.other, ratio: s.ratio, focused: pane));
  }

  /// The pane without the focus shows [canvasId].
  void showOther(String canvasId) {
    final s = state;
    if (s != null) _set(s.copyWith(other: canvasId));
  }

  /// Pane [pane] shows the view [id]; the canvas stays (or goes) in the other.
  void showView(int pane, String id) {
    final s = state;
    if (s == null) return;
    if (pane == s.focused && !isPaneView(s.other)) ref.read(activeCanvasProvider.notifier).focus(s.other);
    _set(SplitState(other: id, ratio: s.ratio, focused: 1 - pane));
  }

  /// While the divider is dragged (kept on [commitRatio]).
  void setRatio(double r) {
    final s = state;
    if (s != null) state = s.copyWith(ratio: r.clamp(0.2, 0.8));
  }

  void commitRatio() => _set(state);

  /// Closes pane [pane]: the other one stays, as the only canvas.
  void closePane(int pane) {
    final s = state;
    if (s == null) return;
    if (pane == s.focused && !isPaneView(s.other)) ref.read(activeCanvasProvider.notifier).focus(s.other);
    close();
  }
}
