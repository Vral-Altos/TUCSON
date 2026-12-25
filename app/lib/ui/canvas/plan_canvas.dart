import 'dart:async';
import 'dart:math' as math;

import 'package:clock/clock.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:plan_core/plan_core.dart';

import '../../data/google_calendar.dart';
import '../../data/plan_repository.dart';
import '../../data/platform/browser.dart';
import '../../data/prefs.dart';
import '../../data/providers.dart';
import '../actions.dart';
import '../format.dart';
import '../phone/phone_edit.dart';
import '../theme.dart';
import '../overlays/contexts.dart' show ContextTip;
import 'context_lane.dart';
import 'proposal_layer.dart';
import 'context_menu.dart';
import 'inline_editor.dart';
import 'layout.dart';
import 'node_card.dart';
import 'painters.dart';
import 'view.dart';

/// One canvas, fullscreen: Flow (free 2-D) or Timescale (x is time).
///
/// Rendering: the background, links and interaction layers are painters that
/// repaint on view changes; nodes are widgets in a [Flow] that paints only the
/// visible ones with the view transform. Panning and zooming rebuild nothing.
/// Hit-testing is done here against the layout, not by the widgets.
class PlanCanvasView extends ConsumerStatefulWidget {
  const PlanCanvasView({super.key, required this.canvas, this.readOnly = false, this.onNodeTap, this.phoneEvents = false, this.onCreateRange, this.phoneEdit, this.onBackgroundTap, this.viewPrefsKey});

  final PlanCanvas canvas;

  /// Phone: pan, pinch and tap only (but see [phoneEvents]).
  final bool readOnly;
  final void Function(String nodeId)? onNodeTap;

  /// Phone, timescale: Events can still be made and moved. A long press on
  /// empty time, then a drag, sweeps a range ([onCreateRange] opens the
  /// event sheet); a long press on an Event, then a drag, moves it (Google
  /// Calendar first, as on the desktop).
  final bool phoneEvents;
  final void Function(DateTime start, DateTime end, double laneY)? onCreateRange;

  /// Phone: the Event open in the sheet. It gets grab handles at its start
  /// and end (a drag resizes it, written on release; a new one is only a
  /// draft until saved), and the sheet follows its times live.
  final ValueNotifier<PhoneEdit?>? phoneEdit;

  /// Phone: a tap on empty canvas.
  final VoidCallback? onBackgroundTap;

  /// A split's second pane: its own view (pan, zoom, time scale), kept in
  /// this browser under this key instead of with the canvas.
  final String? viewPrefsKey;

  @override
  ConsumerState<PlanCanvasView> createState() => PlanCanvasState();
}

sealed class _Drag {}

class _PanDrag extends _Drag {}

class _MoveDrag extends _Drag {
  _MoveDrag(this.startWorld, this.ids, this.boxes, this.grabbed);

  /// The node under the pointer (its times show in the ruler).
  final String grabbed;
  final Offset startWorld;
  final Set<String> ids;

  /// Each node's box when the drag began.
  final Map<String, NodeBox> boxes;
  bool moved = false;

  /// ⇧/⌘ pressed on a selected node: a click (no move) deselects it.
  String? toggleOnClick;
}

class _ResizeDrag extends _Drag {
  _ResizeDrag(this.id, this.edges, this.node, this.start);
  final String id;
  final Edges edges;
  final PlanNode node;

  /// The node's box (world) when the drag began.
  final Rect start;
}

class _LinkDrag extends _Drag {
  _LinkDrag(this.from, this.startScreen);
  final String from;
  final Offset startScreen;
}

class _MarqueeDrag extends _Drag {
  _MarqueeDrag(this.startWorld, this.base);
  final Offset startWorld;
  final Set<String> base;
  Rect? rect;
}

class _RangeDrag extends _Drag {
  _RangeDrag(this.startWorld, this.startScreen, {this.event = false, this.armed = false});
  final Offset startWorld, startScreen;

  /// A plain drag on empty timescale (touch: long-press, then drag): the
  /// range becomes an Event; ⌘-drag: a time block (a task).
  final bool event;

  /// Set once the pointer has gone far enough (6 px or a snap step): a
  /// click creates nothing.
  bool armed;
  (DateTime, DateTime)? range;
  double laneY = 0;
}

/// The inline editor's job.
sealed class _Edit {
  const _Edit(this.screenAnchor);
  final Offset Function() screenAnchor;
}

class _CreateEdit extends _Edit {
  const _CreateEdit(super.screenAnchor, {required this.world, this.kindHint, this.linkFrom, this.linkFromKind, this.time});
  final Offset world;
  final NodeKind? kindHint;
  final String? linkFrom;
  final NodeKind? linkFromKind;
  final (DateTime, DateTime?)? time;
}

class _RenameEdit extends _Edit {
  const _RenameEdit(super.screenAnchor, this.nodeId);
  final String nodeId;
}

class _ConditionEdit extends _Edit {
  const _ConditionEdit(super.screenAnchor, this.linkId);
  final String linkId;
}

class PlanCanvasState extends ConsumerState<PlanCanvasView> {
  late CanvasView view;
  final layout = ValueNotifier(CanvasLayout.empty);
  final interaction = ValueNotifier(const InteractionState());
  final rulerMark = ValueNotifier<RulerMark?>(null);
  final selectedNodes = ValueNotifier<Set<String>>(const {});
  final focus = FocusNode(debugLabel: 'canvas');

  _Drag? _drag;
  _Edit? _editValue;

  _Edit? get _edit => _editValue;

  set _edit(_Edit? e) {
    _editValue = e;
    ref.read(editingProvider.notifier).set(e != null);
  }

  /// Bumped for every new edit; the one node editor resets on it and keeps focus.
  int _editSession = 0;
  ({Offset at, List<MenuItem> items, String? title})? _menu;

  /// Told when the open menu goes away without a choice (the recurring
  /// event question).
  VoidCallback? _onMenuGone;

  void _dropMenu() {
    _menu = null;
    final gone = _onMenuGone;
    _onMenuGone = null;
    gone?.call();
  }

  /// A calendar write is on its way: the moved bars stay where they were put.
  bool _calendarBusy = false;

  /// The vertical layout's width when last laid out.
  double _laidOutWidth = 0;
  Map<String, Placement> _placementOverrides = const {};
  Map<String, PlanNode> _nodeOverrides = const {};

  /// The contexts behind the timescale's labels, and the one pointed at.
  final contextLane = ContextLane();
  final contextTip = ValueNotifier<(Offset, ContextSegment)?>(null);
  bool _clearOverridesOnData = false;
  Timer? _overrideTimeout;
  Timer? _saveView;
  bool _spaceHeld = false;
  bool _framed = false;
  Offset _pointer = Offset.zero;
  DateTime _lastDown = DateTime(0);
  Offset _lastDownAt = Offset.zero;
  String? _hoveredLink;
  MouseCursor _cursor = SystemMouseCursors.basic;
  final _cards = <String, (Object, Widget)>{};
  int _layoutEpoch = -1;

  bool get isTimescale => widget.canvas.kind == CanvasKind.timescale;

  bool get _cmd => HardwareKeyboard.instance.isMetaPressed || HardwareKeyboard.instance.isControlPressed;

  bool get _shift => HardwareKeyboard.instance.isShiftPressed;

  /// Touch on empty timescale: held still this long, the drag sweeps an Event.
  static const longPressDelay = Duration(milliseconds: 450);
  Timer? _longPress;
  Offset _touchDownAt = Offset.zero;

  @override
  void initState() {
    super.initState();
    final c = widget.canvas;
    final own = _ownView();
    if (widget.viewPrefsKey != null) {
      view = CanvasView(
        timescale: isTimescale,
        vertical: c.vertical,
        pan: own == null ? Offset.zero : Offset(own.$1, own.$2),
        scale: own?.$3 ?? 1,
        pxPerHour: own?.$4 ?? c.pxPerHour,
      );
      _framed = own != null;
    } else {
      view = CanvasView(timescale: isTimescale, vertical: c.vertical, pan: Offset(c.viewX, c.viewY), scale: c.viewScale, pxPerHour: c.pxPerHour);
      // A saved view belongs to the desktop; a phone frames the content itself.
      _framed = !widget.readOnly && (c.viewX != 0 || c.viewY != 0 || c.viewScale != 1);
    }
    view.addListener(_onView);
  }

  @override
  void didUpdateWidget(PlanCanvasView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.canvas.vertical != view.vertical) view.setVertical(widget.canvas.vertical);
  }

  bool get isVertical => isTimescale && view.vertical;

  /// Turns this timescale's time axis (saved with the canvas).
  void toggleVertical() {
    if (!isTimescale || widget.readOnly) return;
    _apply(ref.read(editsProvider).updateCanvas(widget.canvas.copyWith(vertical: !widget.canvas.vertical),
        label: widget.canvas.vertical ? 'Horizontal timescale' : 'Vertical timescale'));
    view.setVertical(!widget.canvas.vertical); // at once; the saved canvas follows
  }

  @override
  void dispose() {
    view.removeListener(_onView);
    if (_editValue != null) WidgetsBinding.instance.addPostFrameCallback((_) => _editingFlag?.set(false));
    _flushViewSave();
    _overrideTimeout?.cancel();
    _longPress?.cancel();
    _anim?.cancel();
    phoneHandle.dispose();
    focus.dispose();
    super.dispose();
  }

  /// Node widgets exist only for this world rect (the view plus a margin);
  /// leaving it rebuilds. Null until the canvas has a size.
  Rect? _window;

  /// Loads the Events on screen, a week ahead of where he pans.
  void _loadVisible() {
    if (!isTimescale || view.size.isEmpty) return;
    final (from, to) = visibleTimes();
    const margin = Duration(days: 7);
    ref.read(repositoryProvider)?.ensureRange(from.subtract(margin), to.add(margin));
  }

  void _onView() {
    if (mounted) _loadVisible();
    if (mounted && !view.size.isEmpty) {
      final vis = view.visibleWorld;
      final w = _window;
      if (w == null || !w.contains(vis.topLeft) || !w.contains(vis.bottomRight)) setState(() {});
    }
    if (view.timeEpoch != _layoutEpoch) {
      // The time scale changed: bars change width, so lay out and rebuild.
      _layoutEpoch = view.timeEpoch;
      if (mounted) setState(() {});
    }
    if (widget.readOnly) return;
    _saveView?.cancel();
    _saveView = Timer(const Duration(milliseconds: 700), _saveViewNow);
  }

  /// Kept from the last build: the view is also saved from dispose(), where `ref` is gone.
  PlanRepository? _repo;
  FlagNotifier? _editingFlag;

  /// Saves a pending view change now (on dispose, before the timer fires).
  void _flushViewSave() {
    if (_saveView?.isActive != true) return;
    _saveView!.cancel();
    _saveViewNow();
  }

  /// This pane's own saved view: x, y, scale, px an hour.
  (double, double, double, double)? _ownView() {
    final k = widget.viewPrefsKey;
    final v = k == null ? null : Prefs.get(k)?.split(',').map(double.tryParse).toList();
    if (v == null || v.length != 4 || v.contains(null)) return null;
    return (v[0]!, v[1]!, v[2]!, v[3]!);
  }

  void _saveViewNow() {
    if (widget.readOnly) return;
    if (widget.viewPrefsKey case final k?) {
      Prefs.set(k, [view.pan.dx, view.pan.dy, view.scale, view.pxPerHour].map((x) => x.toStringAsFixed(4)).join(','));
      return;
    }
    _repo?.saveView(widget.canvas.id,
        x: view.pan.dx, y: view.pan.dy, scale: view.scale, pxPerHour: isTimescale ? view.pxPerHour : null);
  }

  PlanData get _data => ref.read(planProvider);

  HistoryNotifier get _history => ref.read(historyProvider.notifier);

  void _apply(Change c) => _history.apply(c);

  // ───────────────────────────── layout ─────────────────────────────

  /// Each node's last level-of-detail state on this canvas (hysteresis).
  final _lodVisible = <String, bool>{};

  /// The timescale shows what happens and what may; with a Rollout in focus,
  /// that one's sequence only.
  bool Function(PlanNode)? _rolloutFilter(PlanData data) {
    if (data.rollouts.isEmpty) return null;
    final r = ref.read(rolloutsProvider), focus = ref.read(focusedRolloutProvider);
    return (n) => focus == null ? r.stateOf(n) != RolloutState.off : r.happensIn(n, focus.id);
  }

  CanvasLayout _computeLayout(PlanData data) => CanvasLayout.of(
    shows: _rolloutFilter(data),
    data: data,
    canvas: widget.canvas,
    pxPerHour: view.pxPerHour,
    placementOverrides: _placementOverrides,
    nodeOverrides: _nodeOverrides,
    vertical: isVertical,
    width: view.size.width > 0 ? view.size.width : 1200,
    lod: Lod(
      // Never culled: what the operator is working with.
      exempt: {
        ...ref.read(selectionProvider).nodes,
        ?interaction.value.hovered,
        if (_drag case _MoveDrag(:final ids)) ...ids,
        if (_drag case _ResizeDrag(:final id)) id,
        if (_editValue case _RenameEdit(:final nodeId)) nodeId,
      },
      visible: _lodVisible,
      now: ref.read(nowProvider),
    ),
  );

  void _relayout({bool rebuild = false}) {
    if (rebuild) {
      setState(() {});
    } else {
      layout.value = _computeLayout(_data);
    }
  }

  void _setOverrides(Map<String, Placement> placements, Map<String, PlanNode> nodes, {bool sizes = false}) {
    _placementOverrides = placements;
    _nodeOverrides = nodes;
    contextLane.overrides = nodes;
    _relayout(rebuild: sizes);
  }

  /// Keeps drag overrides until the written data comes back, so nothing jumps.
  void _releaseOverridesAfterWrite() {
    _clearOverridesOnData = true;
    _overrideTimeout?.cancel();
    _overrideTimeout = Timer(const Duration(seconds: 2), () {
      if (!mounted) return;
      _clearOverridesOnData = false;
      _setOverrides(const {}, const {}, sizes: true);
    });
  }

  // ───────────────────────────── public commands ─────────────────────────────

  Offset get viewCenter => Offset(view.size.width / 2, view.size.height / 2);

  /// Frames everything (or [ids]).
  void fit([Set<String>? ids]) {
    final l = layout.value;
    Rect? r;
    for (final id in ids ?? l.boxes.keys.toSet()) {
      final b = l.boxes[id];
      if (b != null) r = r == null ? b.rect : r.expandToInclude(b.rect);
    }
    if (r == null) return;
    if (widget.readOnly && !isTimescale) {
      // A phone: fill the width, but stay readable; start at the top left.
      final s = ((view.size.width - 32) / r.width).clamp(0.4, 1.0);
      final fitsAll = r.width * s <= view.size.width - 32 && r.height * s <= view.size.height - 32;
      final pan = fitsAll
          ? Offset(view.size.width / 2, view.size.height / 2) - r.center * s
          : Offset(16 - r.left * s, 16 - r.top * s);
      _animateTo(pan, s);
      return;
    }
    final f = view.framing(r.inflate(isTimescale ? 40 : 0));
    _animateTo(f.pan + (isTimescale && !isVertical ? Offset(0, RulerPainter.height / 2) : Offset.zero), f.scale);
  }

  /// Phone: pans so the open Event sits in view above the sheet.
  void revealPhoneTarget(double bottomInset) {
    if (_sheetInset != bottomInset) setState(() => _sheetInset = bottomInset);
    final w = phoneTarget();
    if (w == null) return;
    final r = view.rectToScreen(w);
    final top = (isVertical ? 0.0 : RulerPainter.height) + 40, bottom = view.size.height - bottomInset - 40;
    var dx = 0.0, dy = 0.0;
    if (r.bottom > bottom) {
      dy = bottom - r.bottom;
    } else if (r.top < top) {
      dy = top - r.top;
    }
    if (!isVertical && r.width < view.size.width - 80) {
      if (r.left < 40) {
        dx = 40 - r.left;
      } else if (r.right > view.size.width - 40) {
        dx = view.size.width - 40 - r.right;
      }
    }
    if (dx != 0 || dy != 0) _animateTo(view.pan + Offset(dx, dy), view.scale);
  }

  /// Phone, horizontal timescale: the first lane free over [start]–[end].
  double freeLaneY(DateTime start, DateTime end) {
    if (isVertical) return 0;
    final a = view.time.xOf(start), b = view.time.xOf(end);
    final top = view.toWorld(const Offset(0, RulerPainter.height)).dy;
    var lane = _laneY(math.max(0, top) + laneHeight - 1);
    final boxes = layout.value.boxes.values.map((x) => x.rect).toList();
    for (var i = 0; i < 200; i++) {
      final r = Rect.fromLTRB(a, lane, b, lane + barHeight);
      if (!boxes.any((x) => x.overlaps(r))) return lane;
      lane += laneHeight;
    }
    return lane;
  }

  /// The times at the start and end of the view (timescale).
  (DateTime, DateTime) visibleTimes() {
    final a = view.toWorld(isVertical ? const Offset(0, RulerPainter.height) : Offset.zero);
    final b = view.toWorld(Offset(view.size.width, view.size.height));
    return (view.timeAtWorld(a), view.timeAtWorld(b));
  }

  void flyTo(String nodeId) {
    final b = layout.value.boxes[nodeId];
    if (b == null) return;
    final scale = isTimescale ? 1.0 : math.max(view.scale, 0.8);
    _animateTo(Offset(view.size.width / 2, view.size.height / 2) - b.rect.center * scale, scale);
    ref.read(selectionProvider.notifier).nodes({nodeId});
  }

  /// Brings [start] to the middle of the timescale.
  void flyToTime(DateTime start, [DateTime? end]) {
    if (!isTimescale) return;
    final mid = end == null ? start : start.add(end.difference(start) ~/ 2);
    final pos = view.timePos(mid);
    _animateTo(isVertical ? Offset(0, view.size.height * 0.45 - pos) : Offset(view.size.width / 2 - pos, view.pan.dy), 1);
  }

  void goToday() {
    if (!isTimescale) return;
    if (isVertical) {
      _animateTo(Offset(0, view.size.height * 0.3 - view.timePos(DateTime.now())), 1);
      return;
    }
    final x = view.time.xOf(DateTime.now());
    _animateTo(Offset(view.size.width * 0.3 - x, view.pan.dy), 1);
  }

  /// Puts an existing node on this canvas at the centre and selects it.
  void place(String nodeId) {
    final world = view.toWorld(viewCenter);
    final node = _data.nodes[nodeId];
    if (node == null) return;
    final size = cardSize(node.kind);
    final x = isTimescale ? view.timeAtWorld(world).millisecondsSinceEpoch.toDouble() : world.dx - size.width / 2;
    final y = isTimescale ? (isVertical ? 0.0 : _laneY(world.dy)) : world.dy - size.height / 2;
    final edits = ref.read(editsProvider);
    _apply(edits.move(placements: [Placement(canvasId: widget.canvas.id, nodeId: nodeId, x: x, y: y)], label: 'Place'));
    ref.read(selectionProvider.notifier).nodes({nodeId});
  }

  /// Starts creating a node at the pointer (or the centre).
  void quickCreate({NodeKind? kind}) {
    final screen = (_pointer == Offset.zero || !(Offset.zero & view.size).contains(_pointer)) ? viewCenter : _pointer;
    _startCreate(view.toWorld(screen), kindHint: kind);
  }

  Timer? _anim;

  void _animateTo(Offset pan, double scale) {
    _anim?.cancel();
    final from = view.pan, fromScale = view.scale;
    const frames = 20; // ~320 ms
    _anim = Timer.periodic(const Duration(milliseconds: 16), (t) {
      final k = (t.tick / frames).clamp(0.0, 1.0);
      final e = Curves.easeOutCubic.transform(k);
      view.set(pan: Offset.lerp(from, pan, e), scale: fromScale + (scale - fromScale) * e);
      if (k >= 1) t.cancel();
    });
  }

  // ───────────────────────────── creation & editing ─────────────────────────────

  double _laneY(double y) => (y / laneHeight).floorToDouble() * laneHeight;

  void _startCreate(Offset world,
      {NodeKind? kindHint, String? linkFrom, NodeKind? linkFromKind, (DateTime, DateTime?)? time, double? laneY}) {
    if (widget.readOnly) return;
    if (isTimescale && time == null) {
      final t = TimeScale.snap(view.timeAtWorld(world), view.time.snapStep);
      time = (t, t.add(const Duration(hours: 1)));
    }
    final anchorWorld = isTimescale && !isVertical ? Offset(world.dx, laneY ?? _laneY(world.dy)) : world;
    setState(() {
      _dropMenu();
      _editSession++;
      if (_edit is! _CreateEdit) _editRollout = ref.read(focusedRolloutProvider)?.id;
      _edit = _CreateEdit(() => view.toScreen(anchorWorld),
          world: anchorWorld, kindHint: kindHint, linkFrom: linkFrom, linkFromKind: linkFromKind ?? _data.nodes[linkFrom]?.kind, time: time);
    });
  }

  /// The Rollout what is being typed goes in (null: Default); the focused one
  /// to begin with.
  String? _editRollout;

  /// What `?token` names, else the one picked under the editor.
  List<String> _rolloutsFor(String? token) {
    if (token == null) return [?_editRollout];
    final match = matchRollout(token, _data);
    if (!match.matched) _tell('No Rollout matches ?$token: it is in the Default one.');
    return [?match.id];
  }

  void _commitCreate(_CreateEdit e, String text, Continuation next) {
    final now = DateTime.now();
    final q = QuickEntry.parse(text, now: now, day: e.time?.$1, kindHint: e.kindHint);
    final kind = q.kind ?? e.kindHint ?? NodeKind.task;
    var start = q.startAt, end = q.endAt;
    if (start == null && e.time != null) {
      start = e.time!.$1;
      end = kind.isPoint ? null : (q.duration != null ? start.add(q.duration!) : e.time!.$2);
    }
    // A level too far down (or an Event in the breakdown): say so, and leave
    // the editor as it is.
    if (e.linkFromKind case final from? when inferLinkKind(from, kind) == LinkKind.breakdown) {
      if (Cascade.refuse(from, kind) case final why?) return _tell(why);
    }
    final size = cardSize(kind);
    final double x, y;
    if (isTimescale) {
      x = (start ?? view.timeAtWorld(e.world)).millisecondsSinceEpoch.toDouble();
      y = isVertical ? 0 : e.world.dy;
    } else {
      x = e.world.dx;
      y = e.world.dy - size.height / 2;
    }
    // Vertical: every timed node shows by its time; a placement would only
    // pin it to a lane of the horizontal layout.
    final place = !(isVertical && widget.canvas.showAllTimed && start != null);
    final title = q.title.isEmpty ? text : q.title;
    final rollouts = _rolloutsFor(q.rollout);
    final Change change;
    final String id;
    if (kind == NodeKind.event || kind == NodeKind.task && start != null || (kind.canHoldEvent && start != null && end != null)) {
      // What has a time goes in a calendar: `+name`, else the one used last.
      (change, id) = ref.read(eventEditsProvider).create(
        kind: kind, title: title, canvasId: widget.canvas.id, x: x, y: y, startAt: start, endAt: end, priority: q.priority ?? 0,
        dueAt: q.dueAt, linkFrom: e.linkFrom, linkFromKind: e.linkFromKind, place: place,
        calendar: _calendarFor(q.calendar, remember: true), rollouts: rollouts,
      );
    } else {
      (change, id) = ref.read(editsProvider).createNode(
        kind: kind, title: title, canvasId: widget.canvas.id, x: x, y: y, priority: q.priority ?? 0, startAt: start, endAt: end,
        dueAt: q.dueAt, linkFrom: e.linkFrom, linkFromKind: e.linkFromKind, place: place, rollouts: rollouts,
      );
    }
    _apply(change);
    ref.read(selectionProvider.notifier).nodes({id});
    if (next == Continuation.none) {
      setState(() => _edit = null);
      focus.requestFocus();
    } else {
      // Continue from the node just made; the plan may not show it yet.
      final made = PlanNode(id: id, kind: kind, title: q.title, startAt: start, endAt: end);
      final world = isVertical && start != null
          ? Rect.fromLTWH(e.world.dx, view.timePos(start), 200, end == null ? verticalPointHeight : view.time.widthOf(end.difference(start)))
          : isTimescale && start != null
          ? Rect.fromLTWH(view.time.xOf(start), e.world.dy, end == null ? pointWidthFor(q.title) : view.time.widthOf(end.difference(start)), barHeight)
          : Rect.fromLTWH(e.world.dx, y, size.width, size.height);
      // At once, so the editor never loses focus between nodes.
      if (next == Continuation.child) {
        _addChild(id, assumeWorld: world, assumeNode: made);
      } else {
        _addSibling(id, assumeWorld: world, assumeNode: made, parent: e.linkFrom, parentKind: e.linkFromKind);
      }
    }
  }

  /// A new node linked from [parentId], to its right, below its other children.
  void _addChild(String parentId, {Rect? assumeWorld, PlanNode? assumeNode}) {
    final box = layout.value.boxes[parentId]?.rect ?? assumeWorld;
    final parent = _data.nodes[parentId] ?? assumeNode;
    if (box == null || parent == null) return;
    final kids = _data.liveLinks.where((l) => l.from == parentId).map((l) => layout.value.boxes[l.to]?.rect).whereType<Rect>();
    final childKind = _childKind(parent.kind);
    if (isVertical) {
      final start = parent.effectiveEnd ?? view.timeAtWorld(box.bottomLeft);
      _startCreate(Offset(box.left, view.timePos(start)), kindHint: childKind, linkFrom: parentId, linkFromKind: parent.kind,
          time: (start, start.add(const Duration(hours: 1))));
      return;
    }
    if (isTimescale) {
      final start = parent.effectiveEnd ?? view.time.timeAt(box.right + 40);
      final lane = kids.isEmpty ? box.top : kids.map((r) => r.bottom).reduce(math.max) + (laneHeight - barHeight);
      _startCreate(Offset(view.time.xOf(start), lane), kindHint: childKind, linkFrom: parentId, linkFromKind: parent.kind,
          time: (start, start.add(const Duration(hours: 1))), laneY: lane);
      return;
    }
    final y = kids.isEmpty ? box.center.dy : kids.map((r) => r.bottom).reduce(math.max) + 16 + cardSize(childKind).height / 2;
    final x = box.right + (parent.kind == NodeKind.decision ? 170 : 72);
    _ensureVisible(Rect.fromLTWH(x, y - 30, 320, 120));
    _startCreate(Offset(x, y), kindHint: childKind, linkFrom: parentId, linkFromKind: parent.kind);
  }

  /// A new node under [id], with the same parent.
  void _addSibling(String id, {Rect? assumeWorld, PlanNode? assumeNode, String? parent, NodeKind? parentKind}) {
    final box = layout.value.boxes[id]?.rect ?? assumeWorld;
    final node = _data.nodes[id] ?? assumeNode;
    if (box == null || node == null) return;
    parent ??= _data.liveLinks.where((l) => l.to == id).map((l) => l.from).firstOrNull;
    parentKind ??= _data.nodes[parent]?.kind;
    if (isVertical) {
      final start = node.effectiveEnd ?? view.timeAtWorld(box.bottomLeft);
      _startCreate(Offset(box.left, view.timePos(start)), kindHint: node.kind, linkFrom: parent, linkFromKind: parentKind,
          time: (start, start.add(node.duration ?? const Duration(hours: 1))));
      return;
    }
    if (isTimescale) {
      final start = node.effectiveEnd ?? view.time.timeAt(box.right);
      _startCreate(Offset(view.time.xOf(start), box.top), kindHint: node.kind, linkFrom: parent, linkFromKind: parentKind,
          time: (start, start.add(node.duration ?? const Duration(hours: 1))), laneY: box.top);
      return;
    }
    final y = box.bottom + 16 + cardSize(node.kind).height / 2;
    _ensureVisible(Rect.fromLTWH(box.left, y - 30, 320, 120));
    _startCreate(Offset(box.left, y), kindHint: node.kind, linkFrom: parent, linkFromKind: parentKind);
  }

  NodeKind _childKind(NodeKind k) => Cascade.childrenOf(k).firstOrNull ?? NodeKind.task;

  void _ensureVisible(Rect world) {
    final s = view.rectToScreen(world);
    final bounds = Offset.zero & view.size;
    if (bounds.deflate(24).contains(s.topLeft) && bounds.deflate(24).contains(s.bottomRight)) return;
    var d = Offset.zero;
    if (s.right > bounds.right - 300) d += Offset(bounds.right - 300 - s.right, 0);
    if (s.left < 24) d += Offset(24 - s.left, 0);
    if (s.bottom > bounds.bottom - 120) d += Offset(0, bounds.bottom - 120 - s.bottom);
    if (s.top < 80) d += Offset(0, 80 - s.top);
    _animateTo(view.pan + d, view.scale);
  }

  void _tell(String message) => ScaffoldMessenger.maybeOf(context)
      ?.showSnackBar(SnackBar(content: Text(message), duration: const Duration(seconds: 3)));

  /// Builds a change that may read Google Calendar first, then applies it
  /// (failures show as any unsaved edit does).
  Future<Object?> _applyCalendar(Future<Change> Function() build) => _history.applyFrom(build);

  /// The calendar `+token` names (null token: the one used last); a token
  /// that matches nothing falls back to that, and says so.
  CalendarInfo? _calendarFor(String? token, {bool remember = false}) {
    final calendars = ref.read(calendarsProvider);
    if (token == null) return LastCalendar.of(calendars);
    final (matched, c) = CalendarInfo.match(token, calendars);
    if (!matched) {
      _tell('No calendar matches +$token; using the last one.');
      return LastCalendar.of(calendars);
    }
    if (remember) LastCalendar.set(c);
    return c;
  }

  void _startRename(String nodeId) {
    if (widget.readOnly || _data.nodes[nodeId] == null) return;
    setState(() {
      _dropMenu();
      _editSession++;
      _edit = _RenameEdit(() {
        final b = layout.value.boxes[nodeId];
        return b == null ? viewCenter : view.toScreen(b.rect.topLeft);
      }, nodeId);
    });
  }

  void _commitRename(String nodeId, String text, Continuation next) {
    final node = _data.nodes[nodeId];
    if (next == Continuation.none || node == null) {
      setState(() => _edit = null);
      focus.requestFocus();
    }
    if (node == null) return;
    final q = QuickEntry.parse(text, now: DateTime.now(), day: node.startAt, kindHint: node.kind);
    var updated = node.copyWith(
      title: q.title.isEmpty ? node.title : q.title,
      kind: q.kind ?? node.kind,
      priority: q.priority ?? node.priority,
      dueAt: q.dueAt ?? node.dueAt,
    );
    if (q.startAt != null) {
      updated = updated.copyWith(startAt: q.startAt, endAt: updated.kind.isPoint ? null : q.endAt);
    } else if (q.duration != null && node.startAt != null) {
      updated = updated.copyWith(endAt: node.startAt!.add(q.duration!));
    }
    // A calendar event's new title or times go to Google Calendar too; `+name`
    // puts it in that calendar.
    final events = ref.read(eventEditsProvider);
    final calendar = q.calendar != null && updated.canSchedule ? _calendarFor(q.calendar, remember: true) : null;
    _applyCalendar(() => events.update(node, updated, label: 'Rename')).then((_) {
      if (q.calendar == null || !updated.canSchedule || !mounted) return;
      // As just written (the plan may not show it yet).
      _applyCalendar(() => ref.read(eventEditsProvider).setCalendar(updated, calendar));
    });
    if (next == Continuation.child) _addChild(nodeId);
    if (next == Continuation.sibling) _addSibling(nodeId);
  }

  void _startCondition(String linkId) {
    if (widget.readOnly) return;
    setState(() {
      _dropMenu();
      _editSession++;
      _edit = _ConditionEdit(() {
        final r = LinksPainter.labelRects[linkId];
        if (r != null) return view.toScreen(r.topLeft);
        final l = _data.links[linkId];
        final a = l == null ? null : layout.value.boxes[l.from], b = l == null ? null : layout.value.boxes[l.to];
        if (a == null || b == null) return viewCenter;
        return view.toScreen(LinkPath.between(a.anchorRect, b.anchorRect).at(0.5));
      }, linkId);
    });
  }

  /// Commits whatever is being edited now. Read at commit time, not when the
  /// editor was last built: typing can outrun a frame.
  void _commitEditor(String text, Continuation next) {
    switch (_edit) {
      case final _CreateEdit e:
        _commitCreate(e, text, next);
      case final _RenameEdit e:
        _commitRename(e.nodeId, text, next);
      case _ConditionEdit() || null:
        break;
    }
  }

  void _cancelEdit() {
    setState(() => _edit = null);
    focus.requestFocus();
  }

  // ───────────────────────────── node operations ─────────────────────────────

  Set<String> get _selected => ref.read(selectionProvider).nodes;

  void _setStatus(Set<String> ids, NodeStatus status) {
    final nodes = [for (final id in ids) if (_data.nodes[id] case final n?) n.copyWith(status: status)];
    _apply(ref.read(editsProvider).updateNodes(nodes, label: 'Mark ${status.name}'));
  }

  void _toggleDone(Set<String> ids) {
    final allDone = ids.every((id) => _data.nodes[id]?.status == NodeStatus.done);
    _setStatus(ids, allDone ? NodeStatus.planned : NodeStatus.done);
  }

  void _setPriority(Set<String> ids, int p) {
    final nodes = [for (final id in ids) if (_data.nodes[id] case final n?) n.copyWith(priority: p)];
    _apply(ref.read(editsProvider).updateNodes(nodes, label: 'Priority'));
  }

  /// Off the schedule and onto the Processing list, whatever the kind;
  /// Google events go too (⌘Z brings everything back).
  void _unschedule(Set<String> ids) => unscheduleNodes(context, ref, ids);

  void _process(Set<String> ids) {
    _apply(ref.read(editsProvider).process(ids));
    _tell(ids.length == 1 ? 'In Processing' : '${ids.length} in Processing');
  }

  void _deleteSelection() {
    final sel = ref.read(selectionProvider);
    final edits = ref.read(editsProvider);
    if (sel.nodes.isNotEmpty) {
      // Calendar events go from Google Calendar too (⌘Z brings them back).
      final ids = sel.nodes;
      _applyCalendar(() => ref.read(eventEditsProvider).delete(ids));
    } else if (sel.links.isNotEmpty) {
      _apply(edits.deleteLinks(sel.links));
    }
    ref.read(selectionProvider.notifier).clear();
  }

  void _duplicateSelection() {
    final ids = _selected;
    if (ids.isEmpty) return;
    final (change, copies) = ref.read(editsProvider).duplicate(ids, widget.canvas.id, dx: isTimescale ? 0 : 32, dy: isTimescale ? laneHeight : 32);
    _apply(change);
    ref.read(selectionProvider.notifier).nodes(copies);
  }

  void _linkSelection() {
    final ids = _selected.toList();
    if (ids.length < 2) return;
    final edits = ref.read(editsProvider);
    final writes = <DocWrite>[];
    for (final to in ids.skip(1)) {
      writes.addAll(edits.createLink(ids.first, to).$1.writes);
    }
    _apply(Change('Link', writes));
  }

  void _nudge(Offset d) {
    final ids = _selected;
    if (ids.isEmpty) return;
    final l = layout.value;
    final placements = <Placement>[];
    final nodes = <PlanNode>[];
    for (final id in ids) {
      final b = l.boxes[id];
      final n = _data.nodes[id];
      if (b == null || n == null) continue;
      final along = isVertical ? d.dy : d.dx;
      if (isTimescale && n.isTimed && (along != 0 || isVertical) && n.isFromCalendar) {
        continue; // calendar events move by dragging (Google Calendar is written then)
      } else if (isVertical && n.isTimed && along == 0) {
        continue; // no lanes to move between
      } else if (isTimescale && n.isTimed && along != 0) {
        final step = view.time.snapStep * (along.sign.toInt());
        nodes.add(n.copyWith(startAt: n.startAt!.add(step), endAt: n.endAt?.add(step)));
      } else if (isTimescale) {
        final p = _data.placements[placementId(widget.canvas.id, id)];
        final x = p?.x ?? n.startAt?.millisecondsSinceEpoch.toDouble() ?? 0;
        placements.add(Placement(canvasId: widget.canvas.id, nodeId: id,
            x: n.isTimed ? x : x + d.dx / view.pxPerHour * 3600000, y: b.rect.top + d.dy.sign * laneHeight * (d.dy == 0 ? 0 : 1)));
      } else {
        final p = _data.placements[placementId(widget.canvas.id, id)];
        if (p != null) placements.add(p.copyWith(x: p.x + d.dx, y: p.y + d.dy));
      }
    }
    _apply(ref.read(editsProvider).move(placements: placements, nodes: nodes, label: 'Nudge'));
  }

  // ───────────────────────────── pointer ─────────────────────────────

  bool _nearHandle(Offset screen) {
    final h = interaction.value.hovered;
    if (h == null || !interaction.value.showHandle) return false;
    final b = layout.value.boxes[h];
    if (b == null || b.shape == NodeShape.point) return false;
    return (screen - InteractionPainter.handleOf(view.rectToScreen(b.rect))).distance <= 9;
  }

  /// The resize grip under the pointer: which edges of which node it moves.
  /// A bar's ends change its times (a calendar event's in Google Calendar
  /// too); a card's edges and corners change its size on this canvas.
  /// Milestones have no size.
  (NodeBox, Edges)? _gripAt(Offset screen) {
    if (widget.readOnly) return null;
    final boxes = layout.value.boxes;
    final world = view.toWorld(screen);
    // The hovered or selected node's grips first (they sit on its edge).
    final candidates = [
      ?boxes[interaction.value.hovered],
      for (final id in ref.read(selectionProvider).nodes) ?boxes[id],
      ?layout.value.hit(world, slop: 4 / view.scale),
    ];
    for (final b in candidates) {
      final e = _edgesAt(b, screen);
      if (e != null) return (b, e);
    }
    return null;
  }

  Edges? _edgesAt(NodeBox b, Offset screen) {
    final r = view.rectToScreen(b.rect);
    if (b.shape == NodeShape.point) return null;
    if (b.shape == NodeShape.bar && isVertical) {
      if (r.height < 18) return null;
      if (screen.dx < r.left || screen.dx > r.right) return null;
      if (screen.dy >= r.top - 3 && screen.dy <= r.top + 6) return const Edges(top: true);
      if (screen.dy >= r.bottom - 6 && screen.dy <= r.bottom + 3) return const Edges(bottom: true);
      return null;
    }
    if (b.shape == NodeShape.bar) {
      if (r.width < 18) return null;
      if (screen.dy < r.top || screen.dy > r.bottom) return null;
      if (screen.dx >= r.left - 3 && screen.dx <= r.left + 7) return Edges.start;
      if (screen.dx >= r.right - 7 && screen.dx <= r.right + 3) return Edges.end;
      return null;
    }
    if (!r.inflate(4).contains(screen)) return null;
    final corner = 9.0;
    final nearL = screen.dx <= r.left + (screen.dy <= r.top + corner || screen.dy >= r.bottom - corner ? corner : 5);
    final nearR = screen.dx >= r.right - (screen.dy <= r.top + corner || screen.dy >= r.bottom - corner ? corner : 6);
    final nearT = screen.dy <= r.top + (nearL || nearR ? corner : 4);
    final nearB = screen.dy >= r.bottom - (nearL || nearR ? corner : 5);
    final e = Edges(left: nearL, top: nearT, right: nearR && !nearL, bottom: nearB && !nearT);
    return e.any ? e : null;
  }

  String? _linkAt(Offset world) {
    for (final MapEntry(key: id, value: r) in LinksPainter.labelRects.entries) {
      if (r.contains(world)) return id;
    }
    final boxes = layout.value.boxes;
    final tolerance = 6 / view.scale;
    String? best;
    var bestD = tolerance;
    for (final l in _data.liveLinks) {
      final a = boxes[l.from], b = boxes[l.to];
      if (a == null || b == null) continue;
      final path = LinkPath.between(a.anchorRect, b.anchorRect);
      if (!a.rect.expandToInclude(b.rect).inflate(80).contains(world)) continue;
      final d = path.distanceTo(world);
      if (d < bestD) {
        bestD = d;
        best = l.id;
      }
    }
    return best;
  }

  void _onDown(PointerDownEvent e) {
    focus.requestFocus();
    _pointer = e.localPosition;
    contextTip.value = null;
    if (_edit != null) return; // the editor commits as it loses focus
    if (_menu != null) {
      setState(() => _dropMenu());
      return;
    }
    if (_calendarBusy) return; // a calendar write is on its way
    final world = view.toWorld(e.localPosition);
    if (e.buttons & kSecondaryMouseButton != 0) {
      _openMenu(e.localPosition, world);
      return;
    }
    if (e.buttons & kMiddleMouseButton != 0 || _spaceHeld) {
      _drag = _PanDrag();
      _setCursor(SystemMouseCursors.grabbing);
      return;
    }
    final now = clock.now();
    final isDouble = now.difference(_lastDown).inMilliseconds < 350 && (e.localPosition - _lastDownAt).distance < 6;
    _lastDown = isDouble ? DateTime(0) : now;
    _lastDownAt = e.localPosition;
    final selection = ref.read(selectionProvider.notifier);

    if (_nearHandle(e.localPosition)) {
      _drag = _LinkDrag(interaction.value.hovered!, e.localPosition);
      return;
    }
    final grip = _gripAt(e.localPosition);
    if (grip != null && _data.nodes[grip.$1.id] != null) {
      final (box, edges) = grip;
      selection.nodes({box.id});
      if (isDouble && box.shape == NodeShape.card) {
        // Double-click a card's grip: back to its kind's size.
        _apply(ref.read(editsProvider).resize(widget.canvas.id, box.id));
        return;
      }
      _drag = _ResizeDrag(box.id, edges, _data.nodes[box.id]!, box.rect);
      return;
    }
    final hit = layout.value.hit(world);
    if (hit != null) {
      if (isDouble) {
        _startRename(hit.id);
        return;
      }
      final sel = ref.read(selectionProvider);
      final wasSelected = sel.nodes.contains(hit.id);
      if ((_shift || _cmd) && !wasSelected) {
        selection.toggleNode(hit.id);
      } else if (!wasSelected) {
        selection.nodes({hit.id});
      }
      final ids = ref.read(selectionProvider).nodes.where(layout.value.boxes.containsKey).toSet();
      if (ids.contains(hit.id)) {
        // ⌘ may be held through a drag (free move; a recurring event's own
        // instance only), so a selected node is toggled off only by a click.
        _drag = _MoveDrag(world, ids, {for (final id in ids) id: layout.value.boxes[id]!}, hit.id)
          ..toggleOnClick = (_shift || _cmd) && wasSelected ? hit.id : null;
      }
      return;
    }
    final link = _linkAt(world);
    if (link != null) {
      if (isDouble && _data.links[link]?.kind == LinkKind.branch) {
        _startCondition(link);
        return;
      }
      selection.link(link);
      return;
    }
    if (isDouble) {
      _startCreate(world);
      return;
    }
    if (isTimescale && (_cmd || (!_shift && e.kind != PointerDeviceKind.touch))) {
      // Like Google Calendar: a plain drag on empty time sweeps an Event;
      // ⌘-drag a time block. ⇧-drag selects (adding to the selection).
      _drag = _RangeDrag(world, e.localPosition, event: !_cmd);
      return;
    }
    _drag = _MarqueeDrag(world, _shift ? ref.read(selectionProvider).nodes : const {});
    if (isTimescale && e.kind == PointerDeviceKind.touch) {
      // Touch: a long press on empty timescale, then a drag, sweeps an Event.
      _touchDownAt = e.localPosition;
      _longPress?.cancel();
      _longPress = Timer(longPressDelay, () {
        if (!mounted || _drag is! _MarqueeDrag) return;
        HapticFeedback.selectionClick();
        final d = _RangeDrag(world, e.localPosition, event: true, armed: true);
        _drag = d;
        interaction.value = const InteractionState();
        _sweepRange(d, world);
      });
    }
  }

  void _onMove(PointerMoveEvent e) {
    _pointer = e.localPosition;
    if (_longPress != null && (e.localPosition - _touchDownAt).distance > 8) {
      _longPress!.cancel(); // moved first: a marquee, as before
      _longPress = null;
    }
    final drag = _drag;
    final world = view.toWorld(e.localPosition);
    switch (drag) {
      case null:
        return;
      case _PanDrag():
        view.panBy(e.delta);
      case _MoveDrag():
        _dragMove(drag, world, e.localPosition);
      case _ResizeDrag():
        _dragResize(drag, world);
      case _LinkDrag():
        final target = layout.value.hit(world, slop: 6 / view.scale);
        interaction.value = InteractionState(
          linkFrom: drag.from,
          linkTo: world,
          linkTarget: target?.id == drag.from ? null : target?.id,
        );
      case _MarqueeDrag():
        drag.rect = Rect.fromPoints(drag.startWorld, world);
        selectedNodes.value = {...drag.base, ...layout.value.within(drag.rect!)};
        interaction.value = InteractionState(marquee: drag.rect);
      case _RangeDrag():
        if (!drag.armed) {
          final along = isVertical ? (world.dy - drag.startWorld.dy) : (world.dx - drag.startWorld.dx);
          final step = view.time.snapStep.inMilliseconds / 3600000 * view.pxPerHour;
          if ((e.localPosition - drag.startScreen).distance < 6 && along.abs() < step) return;
          drag.armed = true;
        }
        _sweepRange(drag, world);
    }
  }

  /// A range drag reached [world]: its range, snapped to the zoom's step
  /// (along the vertical axis when time runs down), drawn as a draft.
  void _sweepRange(_RangeDrag drag, Offset world) {
    final step = view.time.snapStep;
    final t0 = view.timeAtWorld(drag.startWorld), t1 = view.timeAtWorld(world);
    var a = TimeScale.snap(t0.isBefore(t1) ? t0 : t1, step);
    var b = TimeScale.snap(t0.isBefore(t1) ? t1 : t0, step);
    if (!b.isAfter(a)) b = a.add(step);
    drag.range = (a, b);
    rulerMark.value = RulerMark(a, b);
    if (isVertical) {
      final r = verticalRegions(view.size.width);
      interaction.value = InteractionState(rangeDraft: Rect.fromLTRB(r.shortLeft, view.timePos(a), r.shortRight, view.timePos(b)));
    } else {
      drag.laneY = _laneY(drag.startWorld.dy);
      interaction.value = InteractionState(
        rangeDraft: Rect.fromLTRB(view.time.xOf(a), drag.laneY, view.time.xOf(b), drag.laneY + barHeight),
      );
    }
  }

  Offset _globalOf(Offset local) => (context.findRenderObject()! as RenderBox).localToGlobal(local);

  /// Dropped on the Processing list: off the schedule and onto the list; the
  /// cards stay where they were.
  void _toProcessing(_MoveDrag drag) {
    ref.read(processingHoverProvider.notifier).set(false);
    _setOverrides(const {}, const {}, sizes: true);
    final ids = drag.boxes.keys.where(_data.nodes.containsKey).toSet();
    final timed = {for (final id in ids) if (_data.nodes[id]!.isTimed) id};
    if (timed.isNotEmpty) _unschedule(timed);
    if (timed.length < ids.length) _process(ids.difference(timed));
  }

  // ── A row of the Processing list held over the timescale ──

  (DateTime, DateTime?) _incomingTimes(PlanNode n, Offset local) {
    final start = TimeScale.snap(view.timeAtWorld(view.toWorld(local)), view.time.snapStep);
    return (start, n.kind.isPoint ? null : start.add(Duration(minutes: n.estMinutes ?? 60)));
  }

  void _incomingMove(DragTargetDetails<String> d) {
    final n = _data.nodes[d.data];
    if (n == null) return;
    final local = (context.findRenderObject()! as RenderBox).globalToLocal(d.offset);
    final (start, end) = _incomingTimes(n, local);
    rulerMark.value = RulerMark(start, end);
    final e = end ?? start.add(const Duration(minutes: 15));
    if (isVertical) {
      final r = verticalRegions(view.size.width);
      interaction.value = InteractionState(rangeDraft: Rect.fromLTRB(r.shortLeft, view.timePos(start), r.shortRight, view.timePos(e)));
    } else {
      final lane = _laneY(view.toWorld(local).dy);
      interaction.value = InteractionState(rangeDraft: Rect.fromLTRB(view.time.xOf(start), lane, view.time.xOf(e), lane + barHeight));
    }
  }

  void _incomingEnd() {
    rulerMark.value = null;
    interaction.value = const InteractionState();
  }

  void _incomingDrop(DragTargetDetails<String> d) {
    _incomingEnd();
    final n = _data.nodes[d.data];
    if (n == null) return;
    final local = (context.findRenderObject()! as RenderBox).globalToLocal(d.offset);
    if (!isTimescale) {
      final size = cardSize(n.kind), world = view.toWorld(local);
      _apply(ref.read(editsProvider).move(placements: [
        Placement(canvasId: widget.canvas.id, nodeId: n.id, x: world.dx - size.width / 2, y: world.dy - size.height / 2),
      ], label: 'Place'));
    } else if (n.isTimed) {
      return _tell('"${n.title}" is on the schedule already');
    } else {
      final (start, end) = _incomingTimes(n, local);
      final calendars = ref.read(calendarsProvider);
      var change = ref.read(eventEditsProvider).schedule(n.id, start, end, fallback: LastCalendar.of(calendars));
      if (!isVertical) {
        final place = ref.read(editsProvider).move(placements: [
          Placement(canvasId: widget.canvas.id, nodeId: n.id, x: start.millisecondsSinceEpoch.toDouble(), y: _laneY(view.toWorld(local).dy)),
        ]);
        change = change is CalendarChange
            ? CalendarChange(change.label, [...change.writes, ...place.writes], change.steps)
            : change.merge(place);
      }
      _apply(change);
    }
    ref.read(selectionProvider.notifier).nodes({n.id});
    focus.requestFocus();
  }

  void _dragMove(_MoveDrag drag, Offset world, Offset screen) {
    final over = overProcessing(_globalOf(screen));
    ref.read(processingHoverProvider.notifier).set(over && drag.moved);
    final delta = world - drag.startWorld;
    if (!drag.moved) {
      if ((delta * view.scale).distance < 3) return;
      drag.moved = true;
      _setCursor(SystemMouseCursors.grabbing);
    }
    final placements = <String, Placement>{};
    final nodes = <String, PlanNode>{};
    final cid = widget.canvas.id;
    final snapOff = _cmd; // timed: ⌘ moves freely; untimed: ⌘ snaps onto the timescale
    RulerMark? mark; // the grabbed block's times
    for (final MapEntry(key: id, value: box) in drag.boxes.entries) {
      final n = _data.nodes[id];
      if (n == null) continue;
      if (!isTimescale) {
        placements[id] = Placement(canvasId: cid, nodeId: id, x: box.rect.left + delta.dx, y: box.rect.top + delta.dy);
        continue;
      }
      final y = snapOff ? box.rect.top + delta.dy : _laneY(box.rect.top + delta.dy + laneHeight / 2);
      if (n.isTimed) {
        // Along the time axis (a calendar event's too: Google Calendar is
        // written on the drop). Horizontal: up and down change its lane.
        final along = isVertical ? delta.dy : delta.dx;
        final shift = Duration(milliseconds: (along / view.pxPerHour * 3600000).round());
        var start = n.startAt!.add(shift);
        if (!snapOff) start = TimeScale.snap(start, view.time.snapStep);
        final moved = n.copyWith(startAt: start, endAt: n.endAt?.add(start.difference(n.startAt!)));
        if (start != n.startAt) nodes[id] = moved;
        if (!isVertical) placements[id] = Placement(canvasId: cid, nodeId: id, x: start.millisecondsSinceEpoch.toDouble(), y: y);
        if (mark == null || id == drag.grabbed) mark = RulerMark(moved.startAt!, moved.endAt, was: n.startAt);
      } else if (isVertical) {
        continue; // untimed nodes are not on the vertical timescale
      } else if (snapOff) {
        // ⌘ while dragging an untimed card: drop it onto the timescale.
        final start = TimeScale.snap(view.time.timeAt(box.rect.left + delta.dx), view.time.snapStep);
        final timed = n.copyWith(startAt: start, endAt: n.kind.isPoint ? null : start.add(const Duration(hours: 1)));
        nodes[id] = timed;
        placements[id] = Placement(canvasId: cid, nodeId: id, x: start.millisecondsSinceEpoch.toDouble(), y: _laneY(box.rect.top + delta.dy + laneHeight / 2));
        if (mark == null || id == drag.grabbed) mark = RulerMark(timed.startAt!, timed.endAt);
      } else {
        final t = view.time.timeAt(box.rect.left + delta.dx);
        placements[id] = Placement(canvasId: cid, nodeId: id, x: t.millisecondsSinceEpoch.toDouble(), y: box.rect.top + delta.dy);
      }
    }
    rulerMark.value = mark;
    // The cards are rebuilt when a (snapped) time changes: they state it too.
    final before = _nodeOverrides;
    final sizeChange = nodes.length != before.length || nodes.entries.any((e) => before[e.key]?.startAt != e.value.startAt);
    _setOverrides(placements, nodes, sizes: sizeChange);
    // Drags near an edge scroll the canvas.
    const margin = 36.0;
    var pan = Offset.zero;
    if (screen.dx < margin) pan += const Offset(8, 0);
    if (screen.dx > view.size.width - margin) pan += const Offset(-8, 0);
    if (screen.dy < margin + (isTimescale && !isVertical ? RulerPainter.height : 0)) pan += const Offset(0, 8);
    if (screen.dy > view.size.height - margin) pan += const Offset(0, -8);
    if (pan != Offset.zero) view.panBy(pan);
  }

  void _dragResize(_ResizeDrag drag, Offset world) {
    final n = drag.node;
    if (n.isTimed && isTimescale) {
      // A bar: its ends are its start and end times.
      final step = view.time.snapStep;
      var t = view.timeAtWorld(world);
      if (!_cmd) t = TimeScale.snap(t, step);
      PlanNode next;
      final minLen = _cmd ? const Duration(minutes: 5) : step;
      if (drag.edges.left || drag.edges.top) {
        final latest = n.endAt!.subtract(minLen);
        next = n.copyWith(startAt: t.isAfter(latest) ? latest : t);
      } else {
        final earliest = n.startAt!.add(minLen);
        next = n.copyWith(endAt: t.isBefore(earliest) ? earliest : t);
      }
      rulerMark.value = RulerMark(next.startAt!, next.endAt, was: n.startAt);
      _setOverrides(const {}, {drag.id: next}, sizes: true);
      return;
    }
    // A card: its size on this canvas (8 px steps; ⌘ for free).
    final p = _data.placements[placementId(widget.canvas.id, drag.id)];
    if (p == null) return;
    double snap(double v) => _cmd ? v : (v / 8).roundToDouble() * 8;
    final st = drag.start;
    var l = st.left, t = st.top, r = st.right, b = st.bottom;
    if (drag.edges.left) l = snap(world.dx).clamp(r - maxCardWidth, r - minCardWidth);
    if (drag.edges.right) r = snap(world.dx).clamp(l + minCardWidth, l + maxCardWidth);
    if (drag.edges.top) t = snap(world.dy).clamp(b - maxCardHeight, b - minCardHeight);
    if (drag.edges.bottom) b = snap(world.dy).clamp(t + minCardHeight, t + maxCardHeight);
    final x = isTimescale ? view.time.timeAt(l).millisecondsSinceEpoch.toDouble() : l;
    _setOverrides({drag.id: p.copyWith(x: x, y: t, w: r - l, h: b - t)}, const {}, sizes: true);
  }

  void _onUp(PointerUpEvent e) {
    _longPress?.cancel();
    _longPress = null;
    final drag = _drag;
    _drag = null;
    rulerMark.value = null;
    final world = view.toWorld(e.localPosition);
    switch (drag) {
      case null || _PanDrag():
        break;
      case _MoveDrag():
        if (drag.moved && ref.read(processingHoverProvider)) {
          _toProcessing(drag);
        } else if (drag.moved) {
          _commitTimes(_nodeOverrides.isEmpty ? 'Move' : 'Reschedule', e.localPosition);
        } else if (drag.toggleOnClick != null) {
          ref.read(selectionProvider.notifier).toggleNode(drag.toggleOnClick!);
        } else if (!_shift && !_cmd) {
          final hit = layout.value.hit(world);
          if (hit != null) {
            ref.read(selectionProvider.notifier).nodes({hit.id});
            widget.onNodeTap?.call(hit.id);
          }
        }
      case _ResizeDrag():
        _commitTimes('Resize', e.localPosition);
      case _LinkDrag():
        final target = interaction.value.linkTarget;
        interaction.value = const InteractionState();
        if (target != null) {
          final (change, linkId) = ref.read(editsProvider).createLink(drag.from, target);
          final refused = Cascade.refusal(_data, change) != null;
          _apply(change); // says why, when refused
          if (linkId != null && !refused) ref.read(selectionProvider.notifier).link(linkId);
        } else if ((e.localPosition - drag.startScreen).distance > 24) {
          // Dropped on empty canvas: create the next node right there.
          _startCreate(world, linkFrom: drag.from, kindHint: _childKind(_data.nodes[drag.from]?.kind ?? NodeKind.task));
        }
      case _MarqueeDrag():
        interaction.value = const InteractionState();
        if (drag.rect == null || (drag.rect!.size * view.scale).longestSide < 4) {
          if (!_shift) ref.read(selectionProvider.notifier).clear();
        } else {
          ref.read(selectionProvider.notifier).nodes(selectedNodes.value);
        }
      case _RangeDrag():
        interaction.value = const InteractionState();
        if (!drag.armed) {
          // A click on empty time: nothing is made; the selection clears.
          ref.read(selectionProvider.notifier).clear();
        } else if (drag.range != null) {
          final kind = drag.event ? NodeKind.event : null;
          if (isVertical) {
            _startCreate(Offset(verticalRegions(view.size.width).shortLeft, view.timePos(drag.range!.$1)), time: drag.range, kindHint: kind);
          } else {
            _startCreate(Offset(view.time.xOf(drag.range!.$1), drag.laneY), time: drag.range, laneY: drag.laneY, kindHint: kind);
          }
        }
    }
    _updateHover(e.localPosition);
  }

  /// Writes a drag's result: plan nodes and placements at once; when it
  /// moved calendar events in time, Google Calendar first (asking which
  /// events of a recurring one, unless ⌘ is held: this one only).
  void _commitTimes(String label, Offset at) {
    final edits = ref.read(editsProvider);
    final plain = edits.move(placements: _placementOverrides.values, nodes: _nodeOverrides.values, label: label);
    final calendar = {
      for (final n in _nodeOverrides.values)
        if (_data.nodes[n.id] case final old? when old.isFromCalendar && (old.startAt != n.startAt || old.endAt != n.endAt)) old: (n.startAt!, n.endAt),
    };
    if (calendar.isEmpty) {
      _apply(ref.read(eventEditsProvider).rescheduled(plain));
      _releaseOverridesAfterWrite();
      return;
    }
    final recurring = calendar.keys.any((n) => isRecurringInstance(n.eventId));
    if (!recurring || _cmd) {
      _writeCalendar(calendar, RecurrenceScope.thisEvent, plain, label);
      return;
    }
    _calendarBusy = true;
    setState(() {
      _onMenuGone = _calendarCancelled;
      _menu = (
        at: Offset(math.min(at.dx, view.size.width - 240), math.min(at.dy, math.max(8, view.size.height - 160))),
        title: 'Recurring event',
        items: [
          for (final s in RecurrenceScope.values)
            MenuItem(s.label, () {
              _onMenuGone = null;
              _writeCalendar(calendar, s, plain, label);
            }, icon: s == RecurrenceScope.thisEvent ? Icons.event_outlined : Icons.event_repeat_outlined),
        ],
      );
    });
  }

  void _calendarCancelled() {
    _calendarBusy = false;
    _setOverrides(const {}, const {}, sizes: true);
  }

  Future<bool> _writeCalendar(Map<PlanNode, (DateTime, DateTime?)> moves, RecurrenceScope scope, Change plain, String label) async {
    _calendarBusy = true;
    final client = ref.read(calendarClientProvider);
    Object? error;
    try {
      if (client == null) throw CalendarWriteError('Google Calendar is not available in this build.');
      final cal = await CalendarRescheduler(client).reschedule(moves, data: _data, scope: scope, label: label);
      // One undo step: the calendar, the events' nodes, and the rest of the drag.
      final calIds = {for (final w in cal.writes) w.id};
      error = await _history.apply(CalendarChange(label, [
        ...cal.writes,
        for (final w in plain.writes)
          if (!(w.collection == PlanCollections.nodes && calIds.contains(w.id))) w,
      ], cal.steps));
    } catch (e) {
      error = e;
    }
    if (!mounted) return false;
    _calendarBusy = false;
    if (error != null) {
      _setOverrides(const {}, const {}, sizes: true);
      _tell(error is CalendarWriteError ? error.message : 'Google Calendar: $error');
    } else {
      _releaseOverridesAfterWrite();
    }
    return error == null;
  }

  void _onCancel(PointerCancelEvent e) {
    _longPress?.cancel();
    _longPress = null;
    if (_calendarBusy) return;
    _drag = null;
    rulerMark.value = null;
    interaction.value = const InteractionState();
    _setOverrides(const {}, const {}, sizes: true);
  }

  /// Shows the context of the timescale under [screen] (none: hides it).
  /// True when [screen] is on the timescale's labels.
  bool _pointContext(Offset screen) {
    final on = isTimescale && (isVertical ? screen.dx < VaTimeAxis.gutterWidth : screen.dy < RulerPainter.height);
    final s = !on || view.pxPerHour < ContextLane.minPxPerHour ? null : contextLane.at(view.timeAtScreen(screen));
    contextTip.value = s == null ? null : (screen, s);
    return on;
  }

  void _updateHover(Offset screen) {
    _pointer = screen;
    if (_drag == null) _pointContext(screen);
    if (_drag != null) return;
    final world = view.toWorld(screen);
    final hit = layout.value.hit(world);
    var hovered = hit?.id;
    var handle = false;
    // Keep the hovered node while the pointer is on its handle, just outside it.
    final prev = interaction.value.hovered;
    if (hit == null && prev != null && interaction.value.showHandle && _nearHandle(screen)) {
      hovered = prev;
      handle = true;
    } else if (hit == null && prev != null && layout.value.boxes[prev] != null &&
        _edgesAt(layout.value.boxes[prev]!, screen) != null) {
      hovered = prev; // on a grip just outside its edge
      handle = true;
    } else if (hit != null) {
      handle = true; // any hovered card offers its connector handle
    }
    final link = hit == null ? _linkAt(world) : null;
    if (link != _hoveredLink) setState(() => _hoveredLink = link);
    final next = InteractionState(hovered: hovered, showHandle: handle && !widget.readOnly);
    final cur = interaction.value;
    if (cur.hovered != next.hovered || cur.showHandle != next.showHandle || cur.marquee != null || cur.linkFrom != null) {
      interaction.value = next;
    }
    MouseCursor cursor = SystemMouseCursors.basic;
    if (_spaceHeld) {
      cursor = SystemMouseCursors.grab;
    } else if (_nearHandle(screen)) {
      cursor = SystemMouseCursors.precise;
    } else if (_gripAt(screen) case (_, final e)?) {
      cursor = e.cursor;
    } else if (hit != null || link != null) {
      cursor = SystemMouseCursors.click;
    }
    _setCursor(cursor);
  }

  void _setCursor(MouseCursor c) {
    if (c != _cursor) setState(() => _cursor = c);
  }

  void _onSignal(PointerSignalEvent e) {
    if (e is PointerScrollEvent) {
      GestureBinding.instance.pointerSignalResolver.register(e, (event) {
        final s = event as PointerScrollEvent;
        if (_cmd) {
          view.zoomAt(s.localPosition, math.exp(-s.scrollDelta.dy / 400));
        } else {
          var d = s.scrollDelta;
          if (_shift && d.dx == 0) d = Offset(d.dy, 0);
          view.panBy(-d);
        }
        if (_menu != null) setState(() => _dropMenu());
      });
    } else if (e is PointerScaleEvent) {
      view.zoomAt(e.localPosition, e.scale);
    }
  }

  // ───────────────────────────── keyboard ─────────────────────────────

  KeyEventResult _onKey(FocusNode _, KeyEvent e) {
    // Keys typed into an editor bubble up through here: leave them alone.
    if (FocusManager.instance.primaryFocus != focus) return KeyEventResult.ignored;
    final key = e.logicalKey;
    if (key == LogicalKeyboardKey.space) {
      if (e is KeyDownEvent || e is KeyRepeatEvent) {
        if (!_spaceHeld) {
          _spaceHeld = true;
          _setCursor(SystemMouseCursors.grab);
        }
      } else if (e is KeyUpEvent) {
        _spaceHeld = false;
        _setCursor(SystemMouseCursors.basic);
      }
      return KeyEventResult.handled;
    }
    if (e is KeyUpEvent) return KeyEventResult.ignored;
    if (widget.readOnly) return KeyEventResult.ignored;
    final sel = ref.read(selectionProvider);
    final one = sel.singleNode;
    final cmd = _cmd, shift = _shift;
    final repeat = e is KeyRepeatEvent;

    if (key == LogicalKeyboardKey.escape) {
      if (_menu != null) {
        setState(() => _dropMenu());
      } else if (_drag != null) {
        _onCancel(const PointerCancelEvent());
      } else {
        ref.read(selectionProvider.notifier).clear();
      }
      return KeyEventResult.handled;
    }
    if (cmd && key == LogicalKeyboardKey.keyZ) {
      shift ? _history.redo() : _history.undo();
      return KeyEventResult.handled;
    }
    if (cmd && key == LogicalKeyboardKey.keyY) {
      _history.redo();
      return KeyEventResult.handled;
    }
    if (cmd && key == LogicalKeyboardKey.keyA) {
      ref.read(selectionProvider.notifier).nodes(layout.value.boxes.keys);
      return KeyEventResult.handled;
    }
    if (cmd && key == LogicalKeyboardKey.keyD) {
      if (!repeat) _duplicateSelection();
      return KeyEventResult.handled;
    }
    if (cmd && (key == LogicalKeyboardKey.equal || key == LogicalKeyboardKey.add)) {
      view.zoomAt(viewCenter, 1.25);
      return KeyEventResult.handled;
    }
    if (cmd && key == LogicalKeyboardKey.minus) {
      view.zoomAt(viewCenter, 0.8);
      return KeyEventResult.handled;
    }
    if (cmd && key == LogicalKeyboardKey.digit0) {
      if (isTimescale) {
        view.zoomAt(viewCenter, 60 / view.pxPerHour);
      } else {
        view.zoomAt(viewCenter, 1 / view.scale);
      }
      return KeyEventResult.handled;
    }
    if (cmd && key == LogicalKeyboardKey.enter && one != null) {
      _addSibling(one);
      return KeyEventResult.handled;
    }
    if (cmd) return KeyEventResult.ignored; // ⌘K, ⌘1… belong to the workspace

    if (key == LogicalKeyboardKey.delete || key == LogicalKeyboardKey.backspace) {
      _deleteSelection();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.tab) {
      if (one != null) _addChild(one);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.enter || key == LogicalKeyboardKey.f2) {
      if (one != null) {
        _startRename(one);
      } else if (sel.singleLink != null && _data.links[sel.singleLink]?.kind == LinkKind.branch) {
        _startCondition(sel.singleLink!);
      }
      return KeyEventResult.handled;
    }
    final arrows = {
      LogicalKeyboardKey.arrowLeft: const Offset(-1, 0),
      LogicalKeyboardKey.arrowRight: const Offset(1, 0),
      LogicalKeyboardKey.arrowUp: const Offset(0, -1),
      LogicalKeyboardKey.arrowDown: const Offset(0, 1),
    };
    if (arrows[key] case final d? when sel.nodes.isNotEmpty) {
      _nudge(d * (shift ? 80 : 8));
      return KeyEventResult.handled;
    }
    if (repeat) return KeyEventResult.ignored;
    switch (e.character?.toLowerCase()) {
      case 'n':
        quickCreate();
      case 'd' when sel.nodes.isNotEmpty:
        _toggleDone(sel.nodes);
      case 'a' when sel.nodes.isNotEmpty:
        _setStatus(sel.nodes, NodeStatus.active);
      case 'x' when sel.nodes.isNotEmpty:
        _setStatus(sel.nodes, NodeStatus.dropped);
      case 'l':
        _linkSelection();
      case 'f':
        fit(sel.nodes.isEmpty ? null : sel.nodes);
      case 't':
        goToday();
      case 'v' when isTimescale:
        toggleVertical();
      case 'u' when sel.nodes.isNotEmpty:
        _unschedule(sel.nodes);
      // Alone, Q opens T-Processing (the workspace's).
      case 'q' when sel.nodes.isNotEmpty && HardwareKeyboard.instance.isShiftPressed:
        _process(sel.nodes);
      case 'p' when sel.nodes.isNotEmpty:
        _togglePin(sel.nodes);
      case '0' || '1' || '2' || '3' when sel.nodes.isNotEmpty:
        _setPriority(sel.nodes, int.parse(e.character!));
      case 'y' when sel.singleLink != null:
        resolveBranchLink(context, ref, sel.singleLink!, BranchOutcome.taken);
      case 'k' when sel.singleLink != null:
        _cycleLinkKind(sel.singleLink!);
      default:
        return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  /// Pins the selection to the Standing Order, or unpins it when all of it is pinned.
  void _togglePin(Set<String> ids) {
    final edits = ref.read(editsProvider);
    _apply(ids.every((id) => _data.nodes[id]?.pin != null) ? edits.unpin(ids.toList()) : edits.pin(ids.toList()));
  }

  void _cycleLinkKind(String id) {
    final l = _data.links[id];
    if (l == null) return;
    final next = LinkKind.values[(l.kind.index + 1) % LinkKind.values.length];
    _apply(ref.read(editsProvider).updateLinks([l.copyWith(kind: next)], label: 'Link kind'));
  }

  // ───────────────────────────── context menu ─────────────────────────────

  void _openMenu(Offset screen, Offset world) {
    final hit = layout.value.hit(world);
    final edits = ref.read(editsProvider);
    List<MenuItem> items;
    String? title;
    if (hit != null) {
      if (!_selected.contains(hit.id)) ref.read(selectionProvider.notifier).nodes({hit.id});
      final ids = _selected.contains(hit.id) ? _selected : {hit.id};
      final n = _data.nodes[hit.id]!;
      title = ids.length > 1 ? '${ids.length} nodes' : n.label;
      final open = ref.read(listedProvider);
      items = [
        if (ids.length == 1) MenuItem('Rename', () => _startRename(hit.id), icon: Icons.edit_outlined, shortcut: '↵'),
        if (ids.length == 1 && n.isFromCalendar && n.link != null)
          MenuItem('Open in Google Calendar', () => openUrl(n.link!), icon: Icons.open_in_new_rounded),
        if (ids.length == 1) MenuItem('Add child', () => _addChild(hit.id), icon: Icons.subdirectory_arrow_right_rounded, shortcut: 'Tab'),
        if (ids.length == 1) MenuItem('Add sibling', () => _addSibling(hit.id), icon: Icons.add_rounded, shortcut: '⌘↵'),
        const MenuItem.divider(),
        MenuItem(n.status == NodeStatus.done ? 'Reopen' : 'Mark done', () => _toggleDone(ids), icon: Icons.check_circle_outline_rounded, shortcut: 'D'),
        MenuItem('Mark active', () => _setStatus(ids, NodeStatus.active), icon: Icons.play_circle_outline_rounded, shortcut: 'A'),
        MenuItem('Drop', () => _setStatus(ids, NodeStatus.dropped), icon: Icons.block_rounded, shortcut: 'X'),
        if (ids.any((id) => _data.nodes[id]?.isTimed ?? false))
          MenuItem('Unschedule', () => _unschedule(ids), icon: Icons.event_busy_outlined, shortcut: 'U'),
        if (!n.isAgentWork && ids.any((id) => !open.contains(id)))
          MenuItem('To Processing', () => _process(ids), icon: Icons.inbox_outlined, shortcut: 'Q'),
        if (Cascade.parentsOf(n.kind).isNotEmpty && ids.every((id) => _data.nodes[id]?.kind == n.kind))
          MenuItem('Move under…', () => chooseParent(context, ref, ids), icon: Icons.account_tree_outlined),
        if (ids.every((id) => _data.nodes[id]?.kind.canBeAgentWork ?? false))
          n.isAgentWork
              ? MenuItem('Do it myself', () => assignNodes(context, ref, ids, agents: false), icon: Icons.person_outline_rounded)
              : MenuItem('Give to Ironforge', () => assignNodes(context, ref, ids, agents: true), icon: Icons.smart_toy_outlined),
        if (n.kind == NodeKind.event)
          for (final k in const [NodeKind.session, NodeKind.task])
            MenuItem('Make it a ${k.label}…', () => convertNodes(context, ref, ids, k), icon: kindIcon(k)),
        if (_data.rollouts.isNotEmpty) MenuItem('Rollout…', () => showRolloutPicker(context, ref, ids), icon: Icons.alt_route_rounded),
        if (ids.length > 1) MenuItem('Link first → others', _linkSelection, icon: Icons.trending_flat_rounded, shortcut: 'L'),
        MenuItem('Duplicate', _duplicateSelection, icon: Icons.copy_rounded, shortcut: '⌘D'),
        MenuItem(ids.every((id) => _data.nodes[id]?.pin != null) ? 'Unpin from the Standing Order' : 'Pin to the Standing Order',
            () => _togglePin(ids), icon: Icons.push_pin_outlined, shortcut: 'P'),
        const MenuItem.divider(),
        MenuItem('Remove from canvas', () => _apply(edits.unplace(widget.canvas.id, ids)), icon: Icons.visibility_off_outlined,
            enabled: ids.any((id) => _data.placements.containsKey(placementId(widget.canvas.id, id)))),
        MenuItem('Delete', () => _applyCalendar(() => ref.read(eventEditsProvider).delete(ids)), icon: Icons.delete_outline_rounded,
            shortcut: '⌫', color: VaColors.danger),
      ];
    } else if (_linkAt(world) case final linkId?) {
      ref.read(selectionProvider.notifier).link(linkId);
      final l = _data.links[linkId]!;
      title = '${l.kind.name} link';
      items = [
        for (final k in LinkKind.values)
          MenuItem(k.name[0].toUpperCase() + k.name.substring(1), () => _apply(edits.updateLinks([l.copyWith(kind: k)], label: 'Link kind')),
              icon: l.kind == k ? Icons.radio_button_checked_rounded : Icons.radio_button_unchecked_rounded),
        if (l.kind == LinkKind.branch) ...[
          const MenuItem.divider(),
          MenuItem('Edit condition', () => _startCondition(linkId), icon: Icons.edit_outlined, shortcut: '↵'),
          MenuItem('Take this branch', () => resolveBranchLink(context, ref, linkId, BranchOutcome.taken), icon: Icons.check_rounded, shortcut: 'Y', color: VaColors.success),
          MenuItem('Reject', () => resolveBranchLink(context, ref, linkId, BranchOutcome.rejected), icon: Icons.close_rounded),
          MenuItem('Back to pending', () => resolveBranchLink(context, ref, linkId, BranchOutcome.pending), icon: Icons.help_outline_rounded),
        ],
        const MenuItem.divider(),
        MenuItem('Delete link', () => _apply(edits.deleteLinks({linkId})), icon: Icons.delete_outline_rounded, color: VaColors.danger),
      ];
    } else {
      title = 'Add';
      items = [
        for (final k in NodeKind.values)
          MenuItem(k.label, () => _startCreate(world, kindHint: k), icon: kindIcon(k), color: null),
        const MenuItem.divider(),
        MenuItem('Zoom to fit', fit, icon: Icons.fit_screen_outlined, shortcut: 'F'),
        if (isTimescale) MenuItem('Today', goToday, icon: Icons.today_outlined, shortcut: 'T'),
        if (isTimescale)
          MenuItem(isVertical ? 'Horizontal timescale' : 'Vertical timescale', toggleVertical,
              icon: isVertical ? Icons.view_timeline_outlined : Icons.view_agenda_outlined, shortcut: 'V'),
      ];
    }
    final size = view.size;
    final at = Offset(math.min(screen.dx, size.width - 240), math.min(screen.dy, math.max(8, size.height - 36.0 * items.length - 40)));
    setState(() => _menu = (at: at, items: items, title: title));
  }

  // ───────────────────────────── build ─────────────────────────────

  Widget _card(PlanNode node, NodeBox box, PlanAnalysis a, ReminderSettings reminders, DateTime now) {
    // Its own, whether or not the plan has caught up with a drag.
    final condition = node.rollouts.isEmpty ? null : ref.read(rolloutsProvider).conditionOf(node);
    final flags = NodeFlags.of(node.id, a, reminds: condition == null && reminders.remindAt(node, now) != null, condition: condition);
    final key = (node, flags, box.shape, box.rect.size);
    final cached = _cards[node.id];
    if (cached != null && cached.$1 == key) return cached.$2;
    final w = NodeCard(key: ValueKey(node.id), node: node, flags: flags, shape: box.shape, size: box.rect.size, schedule: isTimescale);
    _cards[node.id] = (key, w);
    return w;
  }

  @override
  Widget build(BuildContext context) {
    _repo = ref.watch(repositoryProvider);
    _editingFlag = ref.read(editingProvider.notifier);
    final data = ref.watch(planProvider);
    final analysis = ref.watch(analysisProvider);
    final now = ref.watch(nowProvider);
    final reminders = ref.watch(reminderSettingsProvider);
    ref.watch(focusedRolloutProvider); // which nodes show
    final selection = ref.watch(selectionProvider);
    if (_clearOverridesOnData) {
      // The written data is here: drop the drag overrides.
      final settled = _nodeOverrides.entries.every((e) => data.nodes[e.key] == e.value || data.nodes[e.key] == null) &&
          _placementOverrides.values.every((pl) => data.placements[pl.id] == pl);
      if (settled) {
        _clearOverridesOnData = false;
        _overrideTimeout?.cancel();
        _placementOverrides = const {};
        _nodeOverrides = const {};
        contextLane.overrides = const {};
      }
    }
    if (isTimescale) contextLane.update(data, preview: ref.watch(contextPreviewProvider), rolloutId: ref.read(focusedRolloutProvider)?.id);
    final l = _computeLayout(data);
    layout.value = l;
    selectedNodes.value = selection.nodes;
    _layoutEpoch = view.timeEpoch;

    final nodesOnCanvas = l.order;
    _cards.removeWhere((id, _) => !l.boxes.containsKey(id));
    final dragging = _drag is _MoveDrag ? (_drag as _MoveDrag).ids : const <String>{};
    // Widgets only near the view (a calendar can bring hundreds of events).
    final vis = view.size.isEmpty ? null : view.visibleWorld;
    _window = vis?.inflate(math.max(vis.width, vis.height));
    final inWindow = _window == null ? null : l.overlapping(_window!);
    bool near(String id) => inWindow == null || dragging.contains(id) || inWindow.contains(id);
    final shown = nodesOnCanvas.where(near);
    final paintOrder = [...shown.where((id) => !dragging.contains(id)), ...shown.where(dragging.contains)];
    final children = [
      for (final id in paintOrder) _card(_nodeOverrides[id] ?? data.nodes[id]!, l.boxes[id]!, analysis, reminders, now),
    ];
    final links = data.liveLinks.toList();

    return LayoutBuilder(builder: (context, constraints) {
      if (view.size != constraints.biggest) WidgetsBinding.instance.addPostFrameCallback((_) => mounted ? _loadVisible() : null);
      view.size = constraints.biggest;
      if (isVertical && view.size.width != _laidOutWidth) {
        // The regions follow the width: lay out again for this one.
        _laidOutWidth = view.size.width;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) setState(() {});
        });
      }
      if (!_framed && view.size.width > 0) {
        _framed = true;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          if (isVertical) {
            view.set(pan: Offset(0, view.size.height * 0.3 - view.timePos(DateTime.now())));
          } else if (isTimescale) {
            final x = view.time.xOf(DateTime.now());
            view.set(pan: Offset(view.size.width * 0.3 - x, RulerPainter.height + 20));
          } else if (layout.value.boxes.isNotEmpty) {
            fit();
          } else {
            view.set(pan: viewCenter);
          }
        });
      }
      final canvasLayers = Stack(
        fit: StackFit.expand,
        children: [
          ColoredBox(color: VaColors.canvas),
          RepaintBoundary(
            child: CustomPaint(painter: isTimescale ? TimeGridPainter(view, now) : FlowGridPainter(view)),
          ),
          RepaintBoundary(
            child: CustomPaint(
              painter: LinksPainter(
                view: view,
                layout: layout,
                links: links,
                analysis: analysis,
                selected: selection.links,
                hovered: _hoveredLink,
                timescale: isTimescale,
                repaint: layout,
              ),
            ),
          ),
          IgnorePointer(
            child: Flow(
              clipBehavior: Clip.hardEdge,
              delegate: _NodesDelegate(view, layout, paintOrder),
              children: children,
            ),
          ),
          if (isTimescale)
            IgnorePointer(
              child: CustomPaint(
                painter: StickyLabelsPainter(view: view, layout: layout, nodes: data.nodes, analysis: analysis, conditions: {
                  if (data.rollouts.isNotEmpty)
                    for (final n in data.nodes.values)
                      if (n.rollouts.isNotEmpty) n.id: ?ref.read(rolloutsProvider).conditionOf(n),
                }),
              ),
            ),
          IgnorePointer(
            child: CustomPaint(
              painter: InteractionPainter(
                view: view,
                layout: layout,
                state: interaction,
                selected: selectedNodes,
                readOnly: widget.readOnly,
                resizable: (_) => true,
              ),
            ),
          ),
          if (widget.phoneEdit != null && _phoneEditable)
            IgnorePointer(
              child: CustomPaint(
                painter: _PhoneHandlesPainter(this, Listenable.merge([view, layout, widget.phoneEdit, phoneHandle])),
              ),
            ),
          if (isVertical)
            Positioned(
              left: 0,
              top: 0,
              bottom: 0,
              width: VaTimeAxis.gutterWidth,
              child: IgnorePointer(child: CustomPaint(painter: RulerPainter(view, now, rulerMark, bottomInset: widget.phoneEdit?.value != null ? _sheetInset : (widget.readOnly ? 0 : 56), contexts: contextLane))),
            )
          else if (isTimescale)
            Positioned(
              left: 0,
              right: 0,
              top: 0,
              height: RulerPainter.height,
              child: IgnorePointer(child: CustomPaint(painter: RulerPainter(view, now, rulerMark, contexts: contextLane))),
            ),
          if (isTimescale) ContextTip(tip: contextTip, vertical: isVertical, size: view.size),
          if (data.nodes.isEmpty && !widget.readOnly) const _EmptyHint(),
        ],
      );

      final proposal = isTimescale ? ProposalLayer(view: view, layout: layout, data: data) : null;
      if (widget.readOnly) {
        final body = _readOnlyGestures(canvasLayers);
        return proposal == null ? body : Stack(fit: StackFit.expand, children: [body, proposal]);
      }

      return Focus(
        focusNode: focus,
        autofocus: true,
        onKeyEvent: _onKey,
        child: Stack(
          fit: StackFit.expand,
          children: [
            MouseRegion(
              cursor: _cursor,
              onHover: (e) => _updateHover(e.localPosition),
              onExit: (_) {
                contextTip.value = null;
                if (interaction.value.hovered != null) interaction.value = const InteractionState();
              },
              child: Listener(
                behavior: HitTestBehavior.opaque,
                onPointerDown: _onDown,
                onPointerMove: _onMove,
                onPointerUp: _onUp,
                onPointerCancel: _onCancel,
                onPointerSignal: _onSignal,
                onPointerPanZoomUpdate: (e) {
                  if (e.scale != 1) {
                    view.zoomAt(e.localPosition, 1 + (e.scale - 1) * 0.15);
                  } else {
                    view.panBy(e.panDelta);
                  }
                },
                child: canvasLayers,
              ),
            ),
            ?proposal,
            if (_edit != null) _editorOverlay(_edit!, data),
            if (_menu != null)
              Positioned(
                left: _menu!.at.dx,
                top: _menu!.at.dy,
                child: ContextMenu(items: _menu!.items, title: _menu!.title, onClose: () => setState(() => _dropMenu())),
              ),
            // A row of the Processing list dropped here (presses go through).
            DragTarget<String>(
              hitTestBehavior: HitTestBehavior.translucent,
              onMove: isTimescale ? _incomingMove : null,
              onLeave: (_) => _incomingEnd(),
              onAcceptWithDetails: _incomingDrop,
              builder: (_, _, _) => const SizedBox.expand(),
            ),
          ],
        ),
      );
    });
  }

  /// The calendar what is being typed goes in, for the editor's preview.
  (String, String?)? _calendarChip(String? token) {
    final calendars = ref.read(calendarsProvider);
    final (matched, c) = token == null ? (true, LastCalendar.of(calendars)) : CalendarInfo.match(token, calendars);
    if (!matched) return ('+$token: no such calendar', null);
    return c == null ? ('No calendar (plan only)', null) : (c.name, c.color);
  }

  Widget _editorOverlay(_Edit edit, PlanData data) {
    final now = DateTime.now();
    final Widget editor;
    switch (edit) {
      case _CreateEdit():
        editor = InlineEditor(
          key: const ValueKey('node-editor'),
          session: _editSession,
          initial: '',
          now: now,
          day: edit.time?.$1,
          kindHint: edit.kindHint,
          fixedTime: edit.time,
          calendarChip: _calendarChip,
          rollouts: [for (final r in Rollouts.ordered(data)) if (ref.read(rolloutsProvider).statusOf(r) != RolloutStatus.rejected) (r.id, r.name)],
          rollout: _editRollout,
          matchRollout: (token) => matchRollout(token, data).id,
          onRollout: (id) => setState(() => _editRollout = id),
          placeholder: edit.linkFrom != null
              ? 'Next: ${(edit.kindHint ?? NodeKind.task).label.toLowerCase()}…'
              : 'New ${(edit.kindHint ?? NodeKind.task).label.toLowerCase()}…',
          onSubmit: _commitEditor,
          onCancel: _cancelEdit,
        );
      case _RenameEdit():
        final n = data.nodes[edit.nodeId];
        editor = InlineEditor(
          key: const ValueKey('node-editor'),
          session: _editSession,
          initial: n?.title ?? '',
          now: now,
          day: n?.startAt,
          kindHint: n?.kind,
          calendarChip: (token) => token == null ? null : _calendarChip(token),
          onSubmit: _commitEditor,
          onCancel: _cancelEdit,
          width: math.max(300, (layout.value.boxes[edit.nodeId]?.rect.width ?? 0) * view.scale),
        );
      case _ConditionEdit():
        editor = InlineEditor(
          key: ValueKey('cond-${edit.linkId}'),
          initial: data.links[edit.linkId]?.condition ?? '',
          now: now,
          parse: false,
          width: 260,
          placeholder: 'When does this branch apply?',
          onSubmit: (text, _) {
            final l = _data.links[edit.linkId];
            setState(() => _edit = null);
            focus.requestFocus();
            if (l != null) _apply(ref.read(editsProvider).updateLinks([l.copyWith(condition: text)], label: 'Condition'));
          },
          onCancel: _cancelEdit,
        );
    }
    return AnimatedBuilder(
      animation: view,
      builder: (context, child) {
        final a = edit.screenAnchor();
        final left = a.dx.clamp(8.0, math.max(8.0, view.size.width - 320)).toDouble();
        final top = a.dy.clamp(8.0 + (isTimescale && !isVertical ? RulerPainter.height : 0), math.max(8.0, view.size.height - 140)).toDouble();
        return Stack(children: [Positioned(left: left, top: top - (edit is _CreateEdit ? 18 : 6), child: child!)]);
      },
      child: editor,
    );
  }

  // Phone: one finger pans, two pinch (time on the timescale), a tap opens.
  Offset _gestureFocal = Offset.zero;
  double _gestureScale = 1;

  /// A long press on an Event on a phone, then a drag: its new times.
  ({String id, PlanNode node, Offset startWorld})? _phoneMove;

  /// The height the phone's Event sheet covers.
  double _sheetInset = 0;

  bool get _phoneEditable => widget.phoneEvents && isTimescale;

  void _phoneLongPressStart(LongPressStartDetails d) {
    if (_phoneHandleAt(_downAt) case final isStart?) {
      _phoneHandleStart(isStart);
      return;
    }
    final world = view.toWorld(d.localPosition);
    final hit = layout.value.hit(world, slop: 8);
    final n = hit == null ? null : _data.nodes[hit.id];
    if (n != null) {
      if (!n.kind.canHoldEvent || n.kind.isPoint || !n.isTimed || n.status == NodeStatus.dropped) return;
      HapticFeedback.selectionClick();
      ref.read(selectionProvider.notifier).nodes({n.id});
      _phoneMove = (id: n.id, node: n, startWorld: world);
      return;
    }
    HapticFeedback.selectionClick();
    final r = _RangeDrag(world, d.localPosition, event: true, armed: true);
    _drag = r;
    _sweepRange(r, world);
  }

  void _phoneLongPressMove(LongPressMoveUpdateDetails d) {
    if (_phoneHandle != null) return _phoneHandleMove(d.localPosition);
    final world = view.toWorld(d.localPosition);
    if (_drag case final _RangeDrag r) {
      _sweepRange(r, world);
      return;
    }
    final m = _phoneMove;
    if (m == null) return;
    final along = isVertical ? world.dy - m.startWorld.dy : world.dx - m.startWorld.dx;
    final n = m.node;
    final start = TimeScale.snap(n.startAt!.add(Duration(milliseconds: (along / view.pxPerHour * 3600000).round())), view.time.snapStep);
    final moved = n.copyWith(startAt: start, endAt: n.endAt?.add(start.difference(n.startAt!)));
    final p = _data.placements[placementId(widget.canvas.id, n.id)];
    rulerMark.value = RulerMark(moved.startAt!, moved.endAt, was: n.startAt);
    _setOverrides({
      if (p != null && !isVertical) p.id: p.copyWith(x: start.millisecondsSinceEpoch.toDouble()),
    }, {if (start != n.startAt) n.id: moved}, sizes: true);
    _followSheet(n.id, moved.startAt!, moved.endAt);
  }

  void _phoneLongPressEnd(LongPressEndDetails d) {
    if (_phoneHandle != null) return _phoneHandleEnd();
    rulerMark.value = null;
    if (_drag case final _RangeDrag r) {
      _drag = null;
      interaction.value = const InteractionState();
      if (r.range != null) widget.onCreateRange?.call(r.range!.$1, r.range!.$2, isVertical ? 0 : r.laneY);
      return;
    }
    final m = _phoneMove;
    _phoneMove = null;
    if (m == null) return;
    final moved = _nodeOverrides[m.id];
    if (moved == null) {
      _setOverrides(const {}, const {}, sizes: true);
      return;
    }
    _phoneCommit(m.node, moved, 'Move');
  }

  /// One undo step: Google Calendar first for a calendar event (a repeating
  /// one: this instance only, as ⌘ does on the desktop). Refused, the open
  /// sheet goes back to the event's times.
  Future<void> _phoneCommit(PlanNode original, PlanNode moved, String label) async {
    final plain = ref.read(editsProvider).move(placements: _placementOverrides.values, nodes: [moved], label: label);
    if (original.isFromCalendar) {
      final ok = await _writeCalendar({original: (moved.startAt!, moved.endAt)}, RecurrenceScope.thisEvent, plain, label);
      if (!ok && mounted) _followSheet(original.id, original.startAt!, original.endAt);
    } else {
      _apply(plain);
      _releaseOverridesAfterWrite();
    }
  }

  void _followSheet(String id, DateTime start, DateTime? end) {
    final e = widget.phoneEdit;
    if (e == null || e.value?.nodeId != id || end == null) return;
    e.value = e.value!.withTimes(start, end);
  }

  // ── Phone grab handles on the open Event ──

  /// Where the last finger came down (a gesture's own start comes after its slop).
  Offset _downAt = Offset.zero;

  /// The handle being dragged: its start (true) or end (false).
  final phoneHandle = ValueNotifier<bool?>(null);
  bool? get _phoneHandle => phoneHandle.value;
  PlanNode? _handleNode;

  /// From the finger to the edge it moves (so the edge doesn't jump to it).
  Offset _handleGrab = Offset.zero;

  static const handleHitRadius = 24.0; // a 48 px target
  static const handleOffset = 12.0;

  /// The open Event's rect (world): its bar, or the draft of a new one.
  Rect? phoneTarget() {
    final e = widget.phoneEdit?.value;
    if (e == null || !_phoneEditable) return null;
    if (e.nodeId != null) return layout.value.boxes[e.nodeId]?.rect;
    if (isVertical) {
      final r = verticalRegions(view.size.width);
      return Rect.fromLTRB(r.shortLeft, view.timePos(e.start), r.shortRight, view.timePos(e.end));
    }
    return Rect.fromLTRB(view.time.xOf(e.start), e.laneY, view.time.xOf(e.end), e.laneY + barHeight);
  }

  /// The two handles (screen): start, end.
  (Offset, Offset)? phoneHandles() {
    final w = phoneTarget();
    if (w == null) return null;
    final r = view.rectToScreen(w);
    return isVertical
        ? (Offset(r.center.dx, r.top - handleOffset), Offset(r.center.dx, r.bottom + handleOffset))
        : (Offset(r.left - handleOffset, r.center.dy), Offset(r.right + handleOffset, r.center.dy));
  }

  bool? _phoneHandleAt(Offset screen) {
    final h = phoneHandles();
    if (h == null) return null;
    final a = (screen - h.$1).distance, b = (screen - h.$2).distance;
    if (math.min(a, b) > handleHitRadius) return null;
    return a < b;
  }

  void _phoneHandleStart(bool isStart) {
    final e = widget.phoneEdit?.value;
    if (e == null) return;
    HapticFeedback.selectionClick();
    _handleNode = e.nodeId == null ? null : _data.nodes[e.nodeId];
    if (e.nodeId != null && _handleNode?.startAt == null) return;
    final r = view.rectToScreen(phoneTarget()!);
    final edge = isVertical ? Offset(_downAt.dx, isStart ? r.top : r.bottom) : Offset(isStart ? r.left : r.right, _downAt.dy);
    _handleGrab = edge - _downAt;
    phoneHandle.value = isStart;
  }

  void _phoneHandleMove(Offset screen) {
    final isStart = _phoneHandle;
    final e = widget.phoneEdit?.value;
    if (isStart == null || e == null) return;
    final n = _handleNode;
    final from = n?.startAt ?? e.start, to = n?.endAt ?? e.end;
    final allDay = _isAllDay(from, to);
    final step = allDay ? const Duration(days: 1) : view.time.snapStep;
    var t = view.timeAtWorld(view.toWorld(screen + _handleGrab));
    t = allDay ? DateTime(t.year, t.month, t.day + (t.hour >= 12 ? 1 : 0)) : TimeScale.snap(t, step);
    var start = from, end = to;
    if (isStart) {
      final latest = to.subtract(step);
      start = t.isAfter(latest) ? latest : t;
    } else {
      final earliest = from.add(step);
      end = t.isBefore(earliest) ? earliest : t;
    }
    rulerMark.value = RulerMark(start, end, was: from);
    if (n != null) {
      final next = n.copyWith(startAt: start, endAt: end);
      final p = _data.placements[placementId(widget.canvas.id, n.id)];
      _setOverrides({
        if (p != null && !isVertical && start != n.startAt) p.id: p.copyWith(x: start.millisecondsSinceEpoch.toDouble()),
      }, {if (next != n) n.id: next}, sizes: true);
    }
    widget.phoneEdit!.value = e.withTimes(start, end);
  }

  void _phoneHandleEnd() {
    phoneHandle.value = null;
    rulerMark.value = null;
    final n = _handleNode;
    _handleNode = null;
    if (n == null) return; // a draft: the sheet has its times
    final moved = _nodeOverrides[n.id];
    if (moved == null) {
      _setOverrides(const {}, const {}, sizes: true);
      return;
    }
    _phoneCommit(n, moved, 'Resize');
  }

  static bool _isAllDay(DateTime a, DateTime b) =>
      a.hour == 0 && a.minute == 0 && b.hour == 0 && b.minute == 0 && b.difference(a).inHours >= 24;

  Widget _readOnlyGestures(Widget child) => Listener(
    onPointerDown: (e) {
      _downAt = e.localPosition;
      contextTip.value = null;
    },
    child: _readOnlyDetector(child),
  );

  Widget _readOnlyDetector(Widget child) => GestureDetector(
    behavior: HitTestBehavior.opaque,
    onLongPressStart: _phoneEditable ? _phoneLongPressStart : null,
    onLongPressMoveUpdate: _phoneEditable ? _phoneLongPressMove : null,
    onLongPressEnd: _phoneEditable ? _phoneLongPressEnd : null,
    onLongPressCancel: _phoneEditable
        ? () {
            if (_phoneHandle != null) return; // a handle drag goes on as a pan
            if (_drag == null && _phoneMove == null) return; // a tap or a pan: nothing began
            _drag = null;
            _phoneMove = null;
            rulerMark.value = null;
            interaction.value = const InteractionState();
            _setOverrides(const {}, const {}, sizes: true);
          }
        : null,
    onScaleStart: (d) {
      _gestureFocal = d.localFocalPoint;
      _gestureScale = 1;
      if (_phoneHandle == null && d.pointerCount == 1 && _phoneEditable) {
        if (_phoneHandleAt(_downAt) case final isStart?) _phoneHandleStart(isStart);
      }
    },
    onScaleEnd: (_) {
      if (_phoneHandle != null) _phoneHandleEnd();
    },
    onScaleUpdate: (d) {
      if (_phoneHandle != null) return _phoneHandleMove(d.localFocalPoint);
      view.panBy(d.localFocalPoint - _gestureFocal);
      _gestureFocal = d.localFocalPoint;
      if (d.pointerCount > 1) {
        final s = isVertical ? d.verticalScale : (isTimescale ? d.horizontalScale : d.scale);
        view.zoomAt(d.localFocalPoint, s / _gestureScale);
        _gestureScale = s;
      }
    },
    onTapUp: (d) {
      if (_phoneHandleAt(d.localPosition) != null) return; // on a handle: nothing
      if (_pointContext(d.localPosition) && contextTip.value != null) return; // the timescale: its context
      final hit = layout.value.hit(view.toWorld(d.localPosition), slop: 8);
      if (hit != null) {
        ref.read(selectionProvider.notifier).nodes({hit.id});
        widget.onNodeTap?.call(hit.id);
      } else {
        ref.read(selectionProvider.notifier).clear();
        widget.onBackgroundTap?.call();
      }
    },
    child: child,
  );
}

/// Paints only the nodes in view, each with the view's transform.
class _NodesDelegate extends FlowDelegate {
  _NodesDelegate(this.view, this.layout, this.ids) : super(repaint: Listenable.merge([view, layout]));

  final CanvasView view;
  final ValueNotifier<CanvasLayout> layout;
  final List<String> ids;

  @override
  BoxConstraints getConstraintsForChild(int i, BoxConstraints constraints) {
    final b = layout.value.boxes[ids[i]];
    return b == null ? const BoxConstraints.tightFor(width: 0, height: 0) : BoxConstraints.tight(b.rect.size);
  }

  @override
  void paintChildren(FlowPaintingContext context) {
    final screen = Offset.zero & context.size;
    final boxes = layout.value.boxes;
    final s = view.scale;
    for (var i = 0; i < ids.length; i++) {
      final b = boxes[ids[i]];
      if (b == null) continue;
      final r = view.rectToScreen(b.rect);
      if (!r.overlaps(screen)) continue;
      context.paintChild(i, transform: Matrix4.identity()
        ..translateByDouble(r.left, r.top, 0, 1)
        ..scaleByDouble(s, s, 1, 1));
    }
  }

  @override
  bool shouldRelayout(_NodesDelegate old) => true;

  @override
  bool shouldRepaint(_NodesDelegate old) => true;
}

class _EmptyHint extends StatelessWidget {
  const _EmptyHint();

  @override
  Widget build(BuildContext context) {
    final style = TextStyle(color: VaColors.muted, fontSize: 13, height: 1.6);
    return IgnorePointer(
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.blur_on_rounded, size: 34, color: VaColors.faint),
            const SizedBox(height: 10),
            Text('No plan yet', style: TextStyle(color: VaColors.text, fontSize: 16, fontWeight: FontWeight.w600)),
            const SizedBox(height: 6),
            Text('Double-click anywhere (or press N) and type.', style: style),
            Text('Ship v1 #milestone ^fri !!      Gym @tmr @7-8am', style: style.copyWith(fontFamily: VaType.mono, fontSize: 12, color: VaColors.faint)),
            Text('Press ? for every shortcut.', style: style),
          ],
        ),
      ),
    );
  }
}

/// Which edges of a node a resize grip moves.
class Edges {
  const Edges({this.left = false, this.top = false, this.right = false, this.bottom = false});
  /// A bar's start and end.
  static const Edges start = Edges(left: true), end = Edges(right: true);
  final bool left, top, right, bottom;
  bool get any => left || top || right || bottom;

  MouseCursor get cursor {
    if ((left && top) || (right && bottom)) return SystemMouseCursors.resizeUpLeftDownRight;
    if ((right && top) || (left && bottom)) return SystemMouseCursors.resizeUpRightDownLeft;
    if (left || right) return SystemMouseCursors.resizeLeftRight;
    return SystemMouseCursors.resizeUpDown;
  }
}

/// A phone's open Event: a new one's draft, and its start and end handles
/// (a time readout on the one being dragged).
class _PhoneHandlesPainter extends CustomPainter {
  _PhoneHandlesPainter(this.canvas, Listenable repaint) : super(repaint: repaint);
  final PlanCanvasState canvas;

  @override
  void paint(Canvas c, Size size) {
    final e = canvas.widget.phoneEdit?.value;
    final world = canvas.phoneTarget();
    final h = canvas.phoneHandles();
    if (e == null || world == null || h == null) return;
    final accent = VaColors.accentText;
    final r = canvas.view.rectToScreen(world);
    if (e.isNew) {
      final rr = RRect.fromRectAndRadius(r, const Radius.circular(8));
      c.drawRRect(rr, Paint()..color = accent.withValues(alpha: 0.22));
      c.drawRRect(rr, Paint()
        ..color = accent
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.6);
    } else {
      c.drawRRect(RRect.fromRectAndRadius(r.inflate(2), const Radius.circular(10)), Paint()
        ..color = accent
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2);
    }
    final active = canvas.phoneHandle.value;
    for (final (isStart, at) in [(true, h.$1), (false, h.$2)]) {
      final edge = canvas.isVertical ? Offset(at.dx, isStart ? r.top : r.bottom) : Offset(isStart ? r.left : r.right, at.dy);
      c.drawLine(edge, at, Paint()
        ..color = accent
        ..strokeWidth = 2);
      c.drawCircle(at, active == isStart ? 11 : 9, Paint()..color = const Color(0xFFFFFFFF));
      c.drawCircle(at, active == isStart ? 11 : 9, Paint()
        ..color = accent
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3);
      if (active == isStart) {
        final tp = TextPainter(
          text: TextSpan(text: formatTime(isStart ? e.start : e.end), style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: VaColors.text)),
          textDirection: TextDirection.ltr,
        )..layout();
        final box = Rect.fromCenter(center: at + const Offset(0, -34), width: tp.width + 16, height: tp.height + 8);
        final shifted = box.shift(Offset((8 - box.left).clamp(0, double.infinity) + (size.width - 8 - box.right).clamp(double.negativeInfinity, 0), 0));
        c.drawRRect(RRect.fromRectAndRadius(shifted, const Radius.circular(6)), Paint()..color = VaColors.panel);
        c.drawRRect(RRect.fromRectAndRadius(shifted, const Radius.circular(6)), Paint()
          ..color = accent
          ..style = PaintingStyle.stroke);
        tp.paint(c, shifted.topLeft + const Offset(8, 4));
      }
    }
  }

  @override
  bool shouldRepaint(_PhoneHandlesPainter old) => true;
}
