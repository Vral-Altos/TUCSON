import 'package:flutter/foundation.dart';
import 'package:plan_core/plan_core.dart';

/// Which contexts hold over the stretch of time on screen, for the
/// timescale's background: worked out once per plan and stretch, and again as
/// an event they depend on is dragged.
class ContextLane {
  PlanData _data = PlanData();
  String? _rolloutId;
  ContextResolver? _base, _moved;
  Map<String, PlanNode> _overrides = const {};
  (DateTime, DateTime, List<ContextSegment>)? _held;

  /// Below this a day is a few pixels: contexts would be noise.
  static const minPxPerHour = 1.5;

  /// Counts up whenever the answer may differ.
  int version = 0;

  /// The plan now, the context being edited in place of what it was, and the
  /// Rollout in focus.
  void update(PlanData data, {LetrContext? preview, String? rolloutId}) {
    if (identical(data, _source) && preview == _preview && rolloutId == _rolloutId) return;
    _source = data;
    _preview = preview;
    _rolloutId = rolloutId;
    _data = preview == null
        ? data
        : PlanData(nodes: data.nodes, links: data.links, rollouts: data.rollouts, contexts: {...data.contexts, preview.id: preview}, contextSettings: data.contextSettings);
    _base = _moved = null;
    _forget();
  }

  PlanData? _source;
  LetrContext? _preview;

  /// Nodes as a drag has them.
  set overrides(Map<String, PlanNode> nodes) {
    if (mapEquals(nodes, _overrides)) return;
    final before = _moved != null;
    _overrides = nodes;
    _moved = null;
    if (before || _matter) _forget();
  }

  bool get _matter => _data.contexts.isNotEmpty && _overrides.values.any((n) => _resolver.matters(n));
  ContextResolver get _resolver => _base ??= ContextResolver(_data, rolloutId: _rolloutId);

  void _forget() {
    _held = null;
    version++;
  }

  List<ContextSegment> segments(DateTime from, DateTime to) {
    if (_data.contexts.isEmpty || !to.isAfter(from)) return const [];
    if (_held case (final a, final b, final s) when !a.isAfter(from) && !b.isBefore(to)) return s;
    final moving = _overrides.isNotEmpty && _matter;
    final r = moving ? _moved ??= ContextResolver(_data, nodes: _overrides, rolloutId: _rolloutId) : _resolver;
    // A margin, so panning asks seldom; none while dragging, which asks often.
    final margin = moving ? Duration.zero : to.difference(from);
    final a = from.subtract(margin), b = to.add(margin);
    final s = r.segments(a, b);
    _held = (a, b, s);
    return s;
  }

  ContextSegment? at(DateTime t) => segments(t, t.add(const Duration(seconds: 1))).where((s) => !s.start.isAfter(t) && s.end.isAfter(t)).firstOrNull;
}
