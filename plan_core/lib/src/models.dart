import 'package:freezed_annotation/freezed_annotation.dart';

import 'contexts.dart';
import 'processing.dart';
import 'reminders.dart';
import 'rollouts.dart';
import 'threads.dart';

part 'models.freezed.dart';

/// Firestore collections of the plan (platform database). The app writes them
/// under the owner-only client rules (`apps/console/firestore.rules`); the MCP
/// server reads and writes them with IAM.
abstract final class PlanCollections {
  static const nodes = 'tucson_plan_nodes';
  static const links = 'tucson_plan_links';
  static const canvases = 'tucson_plan_canvases';
  static const placements = 'tucson_plan_placements';

  /// The Processing list ([ProcessingItem], by node id).
  static const processing = 'tucson_plan_processing';

  /// What he settled for good ([PlanAnswer]).
  static const answers = 'tucson_plan_answers';

  /// Possible sequences of events ([Rollout]).
  static const rollouts = 'tucson_plan_rollouts';

  /// Contexts ([LetrContext]; the document `settings`: [ContextSettings]).
  static const contexts = 'tucson_contexts';

  /// Small settings of the plan; the document [ThreadSettings.docId]: the
  /// Standing Order's threads.
  static const settings = 'tucson_plan_settings';

  /// TUCSON's own edits, kept for review and revert ([AgentChange]).
  static const changes = 'tucson_plan_changes';
}

/// Where a node came from when TUCSON did not make it by hand.
abstract final class NodeSources {
  /// Has a Google Calendar event: title and times are the event's too.
  static const calendar = 'calendar';
}

/// Who does a piece of work, when it is not the operator.
abstract final class Executors {
  /// Agent sessions of Ironforge (`Ironforge/docs/blueprint.md` §5).
  static const ironforge = 'ironforge';
  static const all = [ironforge];
}

/// The node id of a mirrored calendar event: stable across syncs, and the
/// same on the Dart VM and the web.
String calendarNodeId(String calendarId, String eventId) {
  String hash(int seed) {
    var h = seed;
    for (final c in calendarId.codeUnits) {
      h = _mul32((h ^ c) & 0xFFFFFFFF, 0x01000193); // FNV-1a, 32-bit
    }
    return h.toRadixString(16).padLeft(8, '0');
  }

  return 'gcal_${hash(0x811c9dc5)}${hash(0x050c5d1f)}_$eventId';
}

/// (a × b) mod 2³², exact even where integers are doubles (the web).
int _mul32(int a, int b) {
  final lo = (a & 0xFFFF) * b;
  final hi = ((a >>> 16) * b) & 0xFFFF;
  return (lo + (hi << 16)) & 0xFFFFFFFF;
}

/// What a node is, in the order of the breakdown (Vral Altos 2.0: a goal
/// breaks down into sub-goals, those into strategies, and so on down to the
/// Sessions of a Task), then what stands beside it.
enum NodeKind {
  goal('Goal'),
  subgoal('Sub-Goal'),
  strategy('Strategy'),
  project('Project'),
  milestone('Milestone'),
  deliverable('Deliverable'),
  stratagem('Stratagem'),
  task('Task'),
  session('Session'),
  event('Event'),
  decision('Decision'),
  note('Note');

  const NodeKind(this.label);
  final String label;

  /// Depth in the goal → session breakdown; null for kinds outside it.
  int? get rank => index <= session.index ? index : null;

  /// A point in time (one instant on the timescale), not a span.
  bool get isPoint => this == milestone;

  /// May have a time, and a Google Calendar event: Milestones, Deliverables,
  /// Sessions and Events. Never a Task: it has a due date, and its Sessions
  /// have the time ([PlanRules]).
  bool get canHoldEvent => switch (this) {
    milestone || deliverable || session || event => true,
    _ => false,
  };

  /// Work Ironforge can be given ([PlanNode.isAgentWork]).
  bool get canBeAgentWork => this == session;

  /// A Feature of before 25/12/26 reads as a Deliverable and a Subtask as a
  /// Task: only backups and the change log still have them.
  static NodeKind parse(Object? v) => switch (v) {
    'feature' => deliverable,
    _ => NodeKind.values.firstWhere((k) => k.name == v, orElse: () => NodeKind.task),
  };
}

/// What a Deliverable is: something handed over, a feature of a product, or a
/// date something must be done by.
enum DeliverableForm {
  deliverable('Deliverable'),
  feature('Feature'),
  deadline('Deadline');

  const DeliverableForm(this.label);
  final String label;

  static DeliverableForm? parse(Object? v) => DeliverableForm.values.where((f) => f.name == v).firstOrNull;
}

/// How a Session ended.
enum OutcomeResult {
  done('Done'),
  partly('Partly'),
  failed('Failed'),
  blocked('Blocked');

  const OutcomeResult(this.label);
  final String label;

  static OutcomeResult? parse(Object? v) => OutcomeResult.values.where((r) => r.name == v).firstOrNull;
}

/// What came of a Session, written by the operator, or by Ironforge for its
/// own. TUCSON's agent gets one turn about each ([asked]) and chooses: close,
/// another Session, or more processing.
@freezed
abstract class SessionOutcome with _$SessionOutcome {
  const SessionOutcome._();

  const factory SessionOutcome({
    required OutcomeResult result,
    @Default('') String text,

    /// What it is about or left behind (`soc:…`, `forge:…`, a URL).
    @Default(<String>[]) List<String> refs,

    /// `operator`, `ironforge` or `tucson`.
    @Default('operator') String by,
    DateTime? at,

    /// TUCSON's agent was given its turn about it.
    @Default(false) bool asked,
  }) = _SessionOutcome;

  static const maxText = 4000, maxRefs = 50;

  Map<String, Object?> toFields() => {'result': result.name, 'text': text, 'refs': refs, 'by': by, 'at': at, 'asked': asked};

  static SessionOutcome? parse(Object? v) => v is Map && OutcomeResult.parse(v['result']) != null
      ? SessionOutcome(
          result: OutcomeResult.parse(v['result'])!,
          text: _str(v['text']),
          refs: [for (final r in v['refs'] is List ? v['refs'] as List : const []) if (r is String) r],
          by: _str(v['by'], 'operator'),
          at: _time(v['at']),
          asked: v['asked'] == true,
        )
      : null;
}

enum NodeStatus {
  planned,
  active,
  done,
  dropped;

  bool get isClosed => this == done || this == dropped;

  static NodeStatus parse(Object? v) =>
      NodeStatus.values.firstWhere((k) => k.name == v, orElse: () => NodeStatus.planned);
}

/// breakdown: parent → child (a goal into sub-goals, a task into Sessions).
/// dependency: `from` must finish before `to` can start.
/// branch: `to` is the scenario that follows `from` when [PlanLink.condition]
/// holds; its [PlanLink.outcome] says whether it did.
enum LinkKind {
  breakdown,
  dependency,
  branch;

  static LinkKind parse(Object? v) =>
      LinkKind.values.firstWhere((k) => k.name == v, orElse: () => LinkKind.dependency);
}

/// A branch's outcome: still open, taken (this scenario is the plan), or
/// rejected (the condition did not hold; what lies only behind it is off the plan).
enum BranchOutcome {
  pending,
  taken,
  rejected;

  static BranchOutcome parse(Object? v) =>
      BranchOutcome.values.firstWhere((k) => k.name == v, orElse: () => BranchOutcome.pending);
}

enum CanvasKind {
  flow,
  timescale;

  static CanvasKind parse(Object? v) =>
      CanvasKind.values.firstWhere((k) => k.name == v, orElse: () => CanvasKind.flow);
}

DateTime? _time(Object? v) => switch (v) {
  DateTime t => t,
  String s => DateTime.tryParse(s),
  _ => null,
};

String _str(Object? v, [String fallback = '']) => v is String ? v : fallback;

double _num(Object? v, [double fallback = 0]) => v is num ? v.toDouble() : fallback;

/// One thing in the plan. It exists once; canvases show it through
/// [Placement]s. Timed when it has [startAt] (and [endAt], except point kinds).
@freezed
abstract class PlanNode with _$PlanNode {
  const PlanNode._();

  const factory PlanNode({
    required String id,
    required NodeKind kind,
    required String title,
    @Default('') String notes,
    @Default(NodeStatus.planned) NodeStatus status,

    /// 0 none, 1 low, 2 medium, 3 high.
    @Default(0) int priority,
    DateTime? startAt,
    DateTime? endAt,
    DateTime? dueAt,

    /// [NodeSources.calendar] for a mirrored calendar event, else null.
    String? source,

    /// Its calendar. Without an [eventId]: the calendar it goes to once it
    /// has a time (an unscheduled event keeps its place there).
    String? calendarId,
    String? eventId,

    /// The event in Google Calendar.
    String? link,

    /// A mirrored event's colour in Google Calendar (`#rrggbb`): its own
    /// colour, else its calendar's.
    String? color,

    // ── Planning protocols (USO and Sessions; TUCSON vNext part 5) ──

    /// Non-project work's kind of work: [Areas] (project, admin, personal,
    /// recreational, …). Work under a project is the project's.
    String? area,

    /// Order within its project (or area) in the USO; lower first.
    double? sequence,

    /// Daily and recurring work: `daily`, `weekdays`, or an RRULE body
    /// (`FREQ=WEEKLY;BYDAY=MO,TH`).
    String? recurrence,

    /// On the USO's Pinboard, in this order (null: not pinned).
    double? pin,

    /// A Session's (or task's) estimated length in minutes.
    int? estMinutes,

    /// Outline and objective: what "done" means.
    String? objectives,

    /// What the work needs (LETR): see [WorkContext].
    WorkContext? context,

    /// Retired (22/12/26): a scheduled Session was once an untimed node
    /// beside an Event node, and this was that event's id. Now it carries its
    /// own times and event. Read only so old documents merge ([Reconciler]).
    String? scheduledEventId,

    // ── Push reminders (DECISIONS.md 11/12/26) ──

    /// TUCSON's reminders for this node: null = the defaults that apply
    /// ([ReminderSettings.defaultsFor]); empty = none.
    List<Reminder>? reminders,

    /// A mirrored event's own popup reminders in Google Calendar (minutes
    /// before its start); the calendar owns them.
    List<int>? googleReminders,

    /// A mirrored event that uses its calendar's default reminders in Google.
    @Default(false) bool googleDefault,

    /// A mirrored instance of a recurring event: the series' event id.
    String? seriesId,

    /// The Rollouts it belongs to ([Rollout] ids); none: Default, the same in
    /// all of them.
    @Default(<String>[]) List<String> rollouts,

    /// Who does it ([Executors]; a Session only); null: the operator. See
    /// [isAgentWork].
    String? executor,

    /// A Deliverable's form (null: [DeliverableForm.deliverable]).
    DeliverableForm? form,

    /// The SOC block with its text for people: reasoning, specification,
    /// notes (`soc:<block id>`, see [Refs]).
    String? soc,

    /// It is software work: Sessions made under it are Ironforge's unless the
    /// operator says otherwise. The nearest answer above a node counts
    /// ([PlanEdits.isSoftware]).
    bool? software,

    /// What came of a Session.
    SessionOutcome? outcome,
    DateTime? createdAt,
    DateTime? updatedAt,
  }) = _PlanNode;

  bool get isTimed => startAt != null;

  /// An Ironforge Session (IFS): agents do it. It has a planned start and
  /// length in a lane of its own, no Google event, and takes none of the
  /// operator's time.
  bool get isAgentWork => executor != null && kind.canBeAgentWork;

  /// May be given a time.
  bool get canSchedule => kind.canHoldEvent;

  /// May have an event in the operator's Google Calendar.
  bool get canHaveEvent => kind.canHoldEvent && !isAgentWork;

  /// Fills the operator's time while it lasts: an Event, or a Session that is
  /// his. Milestones and Deliverables mark a date.
  bool get takesTime => isTimed && (kind == NodeKind.event || kind == NodeKind.session) && !isAgentWork;

  /// "Task", "Feature" (a Deliverable's form), "Ironforge Session".
  String get label => switch (kind) {
    NodeKind.deliverable => (form ?? DeliverableForm.deliverable).label,
    NodeKind.session when isAgentWork => 'Ironforge Session',
    _ => kind.label,
  };

  /// Has a Google Calendar event ([calendarId]/[eventId]), whatever its kind:
  /// its title and times change there too.
  bool get isFromCalendar => source == NodeSources.calendar;

  /// An Event in Google Calendar (not work that is scheduled there).
  bool get isCalendarEvent => isFromCalendar && kind == NodeKind.event;

  /// The end used for layout and checks: [endAt], or [startAt] for points.
  DateTime? get effectiveEnd => endAt ?? startAt;

  Duration? get duration =>
      startAt != null && endAt != null ? endAt!.difference(startAt!) : null;

  /// The shape of a stored node. Raise it when nodes get a field or a meaning
  /// that older code would lose by writing the node back: the rules refuse a
  /// write of an older model over a newer one (a tab open since before).
  /// 3: Tasks and Sessions hold their own Google event.
  /// 4: nodes belong to Rollouts.
  /// 5: agent work ([executor]).
  /// 6: the levels of Vral Altos 2.0; only Milestones, Deliverables, Sessions
  /// and Events have a time; [form], [soc], [software], [outcome].
  static const model = 6;

  /// Plain fields as stored (timestamps as [DateTime]); `id` is the document id.
  Map<String, Object?> toFields() => {
    'model': model,
    'kind': kind.name,
    'title': title,
    'notes': notes,
    'status': status.name,
    'priority': priority,
    'startAt': startAt,
    'endAt': endAt,
    'dueAt': dueAt,
    'source': ?source,
    'calendarId': ?calendarId,
    'eventId': ?eventId,
    'link': ?link,
    'color': ?color,
    'area': ?area,
    'sequence': ?sequence,
    'recurrence': ?recurrence,
    'pin': ?pin,
    'estMinutes': ?estMinutes,
    'objectives': ?objectives,
    if (context != null && !context!.isEmpty) 'context': context!.toFields(),
    'scheduledEventId': ?scheduledEventId,
    if (reminders != null) 'reminders': Reminder.fieldsOf(reminders!),
    'googleReminders': ?googleReminders,
    if (googleDefault) 'googleDefault': true,
    'seriesId': ?seriesId,
    if (rollouts.isNotEmpty) 'rollouts': rollouts,
    'executor': ?executor,
    if (kind == NodeKind.deliverable) 'form': (form ?? DeliverableForm.deliverable).name,
    'soc': ?soc,
    'software': ?software,
    if (kind == NodeKind.session && outcome != null) 'outcome': outcome!.toFields(),
    'createdAt': createdAt,
    'updatedAt': updatedAt,
  };

  static PlanNode fromFields(String id, Map<String, Object?> f) => PlanNode(
    id: id,
    kind: NodeKind.parse(f['kind']),
    title: _str(f['title']),
    notes: _str(f['notes']),
    status: NodeStatus.parse(f['status']),
    priority: (f['priority'] is num) ? (f['priority'] as num).toInt().clamp(0, 3) : 0,
    startAt: _time(f['startAt']),
    endAt: _time(f['endAt']),
    dueAt: _time(f['dueAt']),
    source: f['source'] as String?,
    calendarId: f['calendarId'] as String?,
    eventId: f['eventId'] as String?,
    link: f['link'] as String?,
    color: f['color'] as String?,
    area: f['area'] as String?,
    sequence: (f['sequence'] as num?)?.toDouble(),
    recurrence: f['recurrence'] as String?,
    pin: (f['pin'] as num?)?.toDouble(),
    estMinutes: (f['estMinutes'] as num?)?.toInt(),
    objectives: f['objectives'] as String?,
    context: f['context'] is Map ? WorkContext.fromFields((f['context'] as Map).cast<String, Object?>()) : null,
    scheduledEventId: f['scheduledEventId'] as String?,
    reminders: f['reminders'] is List ? Reminder.listOf(f['reminders']) : null,
    googleReminders: f['googleReminders'] is List ? [for (final m in f['googleReminders'] as List) if (m is num) m.toInt()] : null,
    googleDefault: f['googleDefault'] == true,
    seriesId: f['seriesId'] as String?,
    rollouts: [for (final r in (f['rollouts'] is List ? f['rollouts'] as List : const [])) if (r is String) r],
    executor: Executors.all.contains(f['executor']) ? f['executor'] as String : null,
    form: DeliverableForm.parse(f['form'] ?? (f['kind'] == 'feature' ? 'feature' : null)),
    soc: f['soc'] as String?,
    software: f['software'] as bool?,
    outcome: SessionOutcome.parse(f['outcome']),
    createdAt: _time(f['createdAt']),
    updatedAt: _time(f['updatedAt']),
  );
}

/// Kinds of work outside projects (the USO's non-project section).
/// How a node repeats: `daily`, `weekdays`, or an RRULE (`FREQ=WEEKLY;BYDAY=MO,TH`).
abstract final class Recurrence {
  /// [v] as stored (null for none: empty or `none`); a [FormatException] when
  /// it is none of those.
  static String? normalize(String v) {
    final r = v.trim();
    if (r.isEmpty || r == 'none') return null;
    if (r == 'daily' || r == 'weekdays' || RegExp(r'^(RRULE:)?FREQ=(DAILY|WEEKLY|MONTHLY|YEARLY)(;[A-Z]+=[A-Z0-9,+-]+)*$').hasMatch(r)) {
      return r.replaceFirst('RRULE:', '');
    }
    throw const FormatException('recurrence: daily | weekdays | an RRULE like FREQ=WEEKLY;BYDAY=MO,TH');
  }
}

abstract final class Areas {
  static const project = 'project', school = 'school', ns = 'ns', admin = 'admin', home = 'home',
      personal = 'personal', recreational = 'recreational';

  /// In the order the Standing Order shows them.
  static const all = [project, school, ns, admin, home, personal, recreational];

  static String label(String area) => switch (area) {
    ns => 'NS',
    '' => 'Other',
    _ => '${area[0].toUpperCase()}${area.substring(1)}',
  };
}

/// References between the domains of Vral Altos: `<domain>:<id>[.<field>]`.
abstract final class Refs {
  static final _soc = RegExp(r'^soc:([a-z][a-z0-9]{11}|[A-Za-z0-9_-]+/[^\s#]+(#\S.*)?)$');

  /// `soc:<block id>`, or the older `soc:<project>/<path>#<section>`.
  static bool isSoc(String v) => v.length <= 500 && _soc.hasMatch(v);

  static String node(String id) => 'tucson:$id';

  static final _forge = RegExp(r'^forge:([\w-]+\.[\w-]+)(?:\.(\w+))?$');

  /// The session of Ironforge that `forge:<project>.<brief id>[.<field>]` names; null for anything else.
  static ({String session, String? field})? forge(String v) =>
      switch (_forge.firstMatch(v)) { final m? => (session: m[1]!, field: m[2]), null => null };

  /// Where [v] is opened: its owner's app, or itself when it is an address; null: nowhere.
  static Uri? link(String v) {
    if (v.startsWith('https://')) return Uri.tryParse(v);
    final app = switch (v.split(':').first) {
      'soc' when isSoc(v) => 'soc',
      'forge' when forge(v) != null => 'genie',
      'tucson' => 'tucson',
      'fsuite' => 'fsuite',
      _ => null,
    };
    return app == null ? null : Uri.https('$app.vraltos.dev', '/', {'ref': v});
  }
}

/// What a piece of work needs to get done (LETR: Location, Energy, Time,
/// Resources), and the operator's context block it belongs in.
@freezed
abstract class WorkContext with _$WorkContext {
  const WorkContext._();

  const factory WorkContext({
    /// The operator's context block (his definitions in TUCSON's
    /// preferences, e.g. `peak`, `admin`, `light`).
    String? block,
    String? location,

    /// Energy tier 1 (peak) … 4 (lowest).
    int? energyTier,

    /// The shortest uninterrupted stretch it needs.
    int? minBlockMinutes,

    /// Docs, repos, tools it needs.
    @Default(<String>[]) List<String> resources,
  }) = _WorkContext;

  bool get isEmpty => block == null && location == null && energyTier == null && minBlockMinutes == null && resources.isEmpty;

  Map<String, Object?> toFields() => {
    'block': ?block,
    'location': ?location,
    'energyTier': ?energyTier,
    'minBlockMinutes': ?minBlockMinutes,
    if (resources.isNotEmpty) 'resources': resources,
  };

  static WorkContext fromFields(Map<String, Object?> f) => WorkContext(
    block: f['block'] as String?,
    location: f['location'] as String?,
    energyTier: (f['energyTier'] as num?)?.toInt(),
    minBlockMinutes: (f['minBlockMinutes'] as num?)?.toInt(),
    resources: [for (final r in (f['resources'] is List ? f['resources'] as List : const [])) if (r is String) r],
  );
}

@freezed
abstract class PlanLink with _$PlanLink {
  const PlanLink._();

  const factory PlanLink({
    required String id,
    required String from,
    required String to,
    required LinkKind kind,

    /// For a branch: when this scenario applies ("visa approved", "rain").
    @Default('') String condition,
    @Default(BranchOutcome.pending) BranchOutcome outcome,
    DateTime? createdAt,
    DateTime? updatedAt,
  }) = _PlanLink;

  Map<String, Object?> toFields() => {
    'from': from,
    'to': to,
    'kind': kind.name,
    'condition': condition,
    'outcome': outcome.name,
    'createdAt': createdAt,
    'updatedAt': updatedAt,
  };

  static PlanLink fromFields(String id, Map<String, Object?> f) => PlanLink(
    id: id,
    from: _str(f['from']),
    to: _str(f['to']),
    kind: LinkKind.parse(f['kind']),
    condition: _str(f['condition']),
    outcome: BranchOutcome.parse(f['outcome']),
    createdAt: _time(f['createdAt']),
    updatedAt: _time(f['updatedAt']),
  );
}

/// A canvas (a tab). Its view (pan, zoom, time scale) is saved so the tab
/// reopens where it was left.
@freezed
abstract class PlanCanvas with _$PlanCanvas {
  const PlanCanvas._();

  const factory PlanCanvas({
    required String id,
    required String name,
    required CanvasKind kind,
    @Default(0) double order,

    /// Screen = world × [viewScale] + ([viewX], [viewY]).
    @Default(0) double viewX,
    @Default(0) double viewY,
    @Default(1) double viewScale,

    /// Timescale only: pixels per hour, and whether every timed node shows
    /// (not only those placed on this canvas).
    @Default(60) double pxPerHour,
    @Default(true) bool showAllTimed,

    /// Timescale only: time runs down the screen (short items on the left,
    /// all-day and longer ones on the right) instead of across it.
    @Default(false) bool vertical,

    /// Timescale only: calendars (ids) whose events are hidden here (the
    /// legend's toggles).
    @Default(<String>[]) List<String> hiddenCalendars,
    DateTime? createdAt,
    DateTime? updatedAt,
  }) = _PlanCanvas;

  Map<String, Object?> toFields() => {
    'name': name,
    'kind': kind.name,
    'order': order,
    'viewX': viewX,
    'viewY': viewY,
    'viewScale': viewScale,
    'pxPerHour': pxPerHour,
    'showAllTimed': showAllTimed,
    'vertical': vertical,
    if (hiddenCalendars.isNotEmpty) 'hiddenCalendars': hiddenCalendars,
    'createdAt': createdAt,
    'updatedAt': updatedAt,
  };

  static PlanCanvas fromFields(String id, Map<String, Object?> f) => PlanCanvas(
    id: id,
    name: _str(f['name'], 'Untitled'),
    kind: CanvasKind.parse(f['kind']),
    order: _num(f['order']),
    viewX: _num(f['viewX']),
    viewY: _num(f['viewY']),
    viewScale: _num(f['viewScale'], 1),
    pxPerHour: _num(f['pxPerHour'], 60),
    showAllTimed: f['showAllTimed'] is bool ? f['showAllTimed'] as bool : true,
    vertical: f['vertical'] == true,
    hiddenCalendars: [for (final c in (f['hiddenCalendars'] is List ? f['hiddenCalendars'] as List : const [])) if (c is String) c],
    createdAt: _time(f['createdAt']),
    updatedAt: _time(f['updatedAt']),
  );
}

/// Where a node sits on a canvas. Flow: [x], [y] in world pixels. Timescale:
/// [y] in pixels; [x] is a time (ms since epoch), used only while the node is
/// untimed, so it stays at the same moment however the scale changes.
@freezed
abstract class Placement with _$Placement {
  const Placement._();

  const factory Placement({
    required String canvasId,
    required String nodeId,
    required double x,
    required double y,

    /// A card's size on this canvas when the operator resized it (else the
    /// kind's default). Timed nodes on a timescale size by their times.
    double? w,
    double? h,
  }) = _Placement;

  String get id => placementId(canvasId, nodeId);

  Map<String, Object?> toFields() => {'canvasId': canvasId, 'nodeId': nodeId, 'x': x, 'y': y, 'w': ?w, 'h': ?h};

  static Placement fromFields(Map<String, Object?> f) => Placement(
    canvasId: _str(f['canvasId']),
    nodeId: _str(f['nodeId']),
    x: _num(f['x']),
    y: _num(f['y']),
    w: f['w'] is num ? (f['w'] as num).toDouble() : null,
    h: f['h'] is num ? (f['h'] as num).toDouble() : null,
  );
}

String placementId(String canvasId, String nodeId) => '${canvasId}__$nodeId';

/// The whole plan, as loaded.
class PlanData {
  PlanData({
    Map<String, PlanNode>? nodes,
    Map<String, PlanLink>? links,
    Map<String, PlanCanvas>? canvases,
    Map<String, Placement>? placements,
    Map<String, ProcessingItem>? processing,
    Map<String, PlanAnswer>? answers,
    Map<String, Rollout>? rollouts,
    Map<String, LetrContext>? contexts,
    this.contextSettings = const ContextSettings(),
    this.threads = const ThreadSettings(),
  }) : nodes = nodes ?? const {},
       links = links ?? const {},
       canvases = canvases ?? const {},
       placements = placements ?? const {},
       processing = processing ?? const {},
       answers = answers ?? const {},
       rollouts = rollouts ?? const {},
       contexts = contexts ?? const {};

  final Map<String, PlanNode> nodes;
  final Map<String, PlanLink> links;
  final Map<String, PlanCanvas> canvases;

  /// Keyed by [placementId].
  final Map<String, Placement> placements;

  /// The Processing list's items, by node id (dealt with and snoozed ones too).
  final Map<String, ProcessingItem> processing;

  /// Questions he answered for good, by [PlanAnswer.key]: never asked again.
  final Map<String, PlanAnswer> answers;

  /// Possible sequences of events, by id.
  final Map<String, Rollout> rollouts;

  /// What stretches of time are good for, by id, and what they share.
  final Map<String, LetrContext> contexts;
  final ContextSettings contextSettings;

  /// How the Standing Order's threads are merged, named and ordered.
  final ThreadSettings threads;

  /// The open items, oldest first.
  List<ProcessingItem> openProcessing(DateTime now) =>
      [for (final i in processing.values) if (i.isOpen(nodes[i.nodeId], now)) i]
        ..sort((a, b) => (a.createdAt ?? now).compareTo(b.createdAt ?? now));

  List<PlanCanvas> get orderedCanvases =>
      canvases.values.toList()..sort((a, b) => a.order.compareTo(b.order));

  Iterable<Placement> placementsOn(String canvasId) =>
      placements.values.where((p) => p.canvasId == canvasId);

  /// Links whose ends both exist.
  Iterable<PlanLink> get liveLinks =>
      links.values.where((l) => nodes.containsKey(l.from) && nodes.containsKey(l.to));
}
