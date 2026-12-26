import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/widgets.dart' show GlobalKey, Offset, RenderBox;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:freezed_annotation/freezed_annotation.dart';
import 'package:plan_core/plan_core.dart';

import 'package:chat_mesh/chat_mesh.dart';
import 'calendar_events.dart';
import 'google_calendar.dart';
import 'plan_repository.dart';
import 'prefs.dart';

export 'calendar_events.dart' show CalendarInfo, EventEdits, LastCalendar;

part 'providers.freezed.dart';

/// Overridden in main() with the configured services (null: none configured).
final firebaseAuthProvider = Provider<FirebaseAuth?>((ref) => null);
final firestoreProvider = Provider<FirebaseFirestore?>((ref) => null);

final authStateProvider = StreamProvider<User?>((ref) {
  final auth = ref.watch(firebaseAuthProvider);
  return auth == null ? Stream.value(null) : auth.authStateChanges();
});

final repositoryProvider = Provider<PlanRepository?>((ref) {
  final db = ref.watch(firestoreProvider);
  return db == null ? null : PlanRepository(db);
});

final planStreamProvider = StreamProvider<(PlanData, SyncState)>((ref) {
  final repo = ref.watch(repositoryProvider);
  return repo == null ? const Stream.empty() : repo.watch();
});

/// The plan as loaded (empty until it is).
final planProvider = Provider<PlanData>((ref) => ref.watch(planStreamProvider).value?.$1 ?? PlanData());

final syncStateProvider = Provider<SyncState>((ref) {
  final s = ref.watch(planStreamProvider);
  if (s.hasError) return SyncState(error: s.error);
  return s.value?.$2 ?? const SyncState();
});

/// When the calendar mirror last ran (null: never, or no database).
final calendarSyncProvider = StreamProvider<Map<String, Object?>?>((ref) {
  final repo = ref.watch(repositoryProvider);
  return repo == null ? Stream.value(null) : repo.watchCalendarSync();
});

/// The signed-in user's TUCSON preferences (`users/{uid}/notifyPrefs/tucson`;
/// null: none yet, or not signed in).
final tucsonPrefsProvider = StreamProvider<Map<String, Object?>?>((ref) {
  final db = ref.watch(firestoreProvider);
  final uid = ref.watch(uidProvider);
  if (db == null || uid == null) return Stream.value(null);
  return db.doc(tucsonPrefsPath(uid)).snapshots().map((d) => d.data() == null ? null : PlanRepository.plain(d.data()!));
});

/// The signed-in user's id (null: signed out).
final uidProvider = Provider<String?>((ref) => ref.watch(authStateProvider).value?.uid);

String tucsonPrefsPath(String uid) => 'users/$uid/notifyPrefs/tucson';

/// The operator's reminder settings (DECISIONS.md 11/12/26): his defaults
/// and presets.
final reminderSettingsProvider = Provider<ReminderSettings>(
  (ref) => ReminderSettings.from(ref.watch(tucsonPrefsProvider).value),
);

/// Saves reminder settings (merged into the preference document); false
/// when not signed in.
Future<bool> saveReminderSettings(WidgetRef ref, ReminderSettings s) async {
  final db = ref.read(firestoreProvider);
  final uid = ref.read(uidProvider);
  if (db == null || uid == null) return false;
  await db.doc(tucsonPrefsPath(uid)).set({...s.toPrefs(), 'updatedAt': FieldValue.serverTimestamp()}, SetOptions(merge: true));
  return true;
}

/// The chat (meshes/chat_mesh) on the platform database, as TUCSON: put
/// in every ProviderScope that shows the chat panel (main, tests).
final tucsonChatOverrides = [
  chatRepositoryProvider.overrideWith((ref) {
    final db = ref.watch(firestoreProvider);
    return db == null ? null : ChatRepository(db, source: 'tucson');
  }),
  appContextSummaryProvider.overrideWithValue(tucsonContextSummary),
];

/// `Plan · 2 selected` for TUCSON's context line (the sent message's chip).
String tucsonContextSummary(String line) {
  final canvas = RegExp(r'canvas "([^"]*)"').firstMatch(line)?.group(1) ?? 'canvas';
  final ids = RegExp(r'\(id [^)]+\)').allMatches(line).length;
  final more = int.tryParse(RegExp(r'and (\d+) more').firstMatch(line)?.group(1) ?? '') ?? 0;
  final n = ids + more;
  return n <= 0 ? canvas : '$canvas · $n selected';
}

/// TUCSON's conversations (Genie's Mission Control), most recent first.
final tucsonThreadsProvider = StreamProvider<List<ChatThread>>((ref) {
  final repo = ref.watch(chatRepositoryProvider);
  return repo == null ? Stream.value(const []) : repo.threadsOf('tucson');
});

/// The chat overlay: open or not, and which conversation (null: the most
/// recent, or a new one on the first message).
final chatOpenProvider = NotifierProvider<FlagNotifier, bool>(FlagNotifier.new);
final chatThreadProvider = NotifierProvider<ChatThreadNotifier, String?>(ChatThreadNotifier.new);

class ChatThreadNotifier extends Notifier<String?> {
  @override
  String? build() => null;

  void open(String? id) => state = id;
}

final agentChangesProvider = StreamProvider<List<AgentChange>>((ref) {
  final repo = ref.watch(repositoryProvider);
  return repo == null ? Stream.value(const []) : repo.watchAgentChanges();
});

/// The current minute (overdue, the now line).
final nowProvider = NotifierProvider<NowNotifier, DateTime>(NowNotifier.new);

class NowNotifier extends Notifier<DateTime> {
  @override
  DateTime build() {
    final timer = Timer.periodic(const Duration(seconds: 30), (_) => state = DateTime.now());
    ref.onDispose(timer.cancel);
    return DateTime.now();
  }
}

final analysisProvider = Provider<PlanAnalysis>(
  (ref) => PlanAnalysis.of(ref.watch(planProvider), now: ref.watch(nowProvider)),
);

/// What the Rollouts mean for each node.
final rolloutsProvider = Provider<Rollouts>((ref) => Rollouts(ref.watch(planProvider)));

/// The Rollout looked at as one sequence with the Default (null: all of
/// them), kept in this browser.
final focusRolloutProvider = NotifierProvider<FocusRolloutNotifier, String?>(FocusRolloutNotifier.new);

class FocusRolloutNotifier extends Notifier<String?> {
  static const _key = 'rollout.focus';

  @override
  String? build() {
    final id = Prefs.get(_key);
    return id == null || id.isEmpty ? null : id;
  }

  void set(String? id) {
    state = id;
    Prefs.set(_key, id ?? '');
  }
}

/// The focused Rollout, while it exists.
final focusedRolloutProvider = Provider<Rollout?>((ref) => ref.watch(planProvider).rollouts[ref.watch(focusRolloutProvider)]);

/// The Rollouts panel (W): open or not, kept in this browser.
final rolloutsOpenProvider = NotifierProvider<ToggleNotifier, bool>(() => ToggleNotifier('rollouts', false));

/// The Contexts panel (E): open or not, kept in this browser.
final contextsOpenProvider = NotifierProvider<ToggleNotifier, bool>(() => ToggleNotifier('contexts', false));

/// The context being edited, as the form has it: the timescale shows it.
final contextPreviewProvider = NotifierProvider<ContextPreviewNotifier, LetrContext?>(ContextPreviewNotifier.new);

class ContextPreviewNotifier extends Notifier<LetrContext?> {
  @override
  LetrContext? build() => null;
  void set(LetrContext? c) => state = c;
}

/// Edits against the plan as it is when read (`ref.read(editsProvider)`).
final editsProvider = Provider<PlanEdits>((ref) {
  final repo = ref.watch(repositoryProvider);
  var fallback = 0;
  return PlanEdits(ref.watch(planProvider), (c) => repo?.newId(c) ?? 'local-${fallback++}');
});

/// Google Calendar, written from the canvas with the operator's own token.
final calendarAccessProvider = Provider<CalendarAccess?>((ref) {
  final auth = ref.watch(firebaseAuthProvider);
  return auth == null ? null : CalendarAccess(auth);
});

final calendarClientProvider = Provider<GoogleCalendarClient?>((ref) {
  final access = ref.watch(calendarAccessProvider);
  return access == null ? null : GoogleCalendarClient(access);
});

/// The calendars Events can go in (the mirror's list; see [CalendarInfo.fromMirror]).
final calendarsProvider = Provider<List<CalendarInfo>>(
  (ref) => CalendarInfo.fromMirror(ref.watch(calendarSyncProvider).value, ref.watch(planProvider)),
);

/// Edits of Events that keep Google Calendar in step (`ref.read`).
final eventEditsProvider = Provider<EventEdits>(
  (ref) => EventEdits(ref.watch(calendarClientProvider), ref.watch(planProvider), ref.watch(editsProvider), calendars: ref.watch(calendarsProvider)),
);

/// Undo and redo over [Change]s; every edit goes through [apply].
final historyProvider = NotifierProvider<HistoryNotifier, HistoryState>(HistoryNotifier.new);

class HistoryState {
  const HistoryState({this.undo = const [], this.redo = const [], this.error});
  final List<Change> undo;
  final List<Change> redo;

  /// The last write that failed (shown, then cleared).
  final Object? error;
}

class HistoryNotifier extends Notifier<HistoryState> {
  static const _limit = 200;

  @override
  HistoryState build() => const HistoryState();

  /// Applies [change]; returns the error when it could not be written (a
  /// change that writes Google Calendar then leaves no history behind).
  /// What a plan may not hold is refused before anything is written
  /// ([PlanRules]: a time on a Task, a wrong level).
  Future<Object?> apply(Change change) async {
    if (change.isEmpty) return null;
    if (PlanRules.refusal(ref.read(planProvider), change) case final why?) return _refuse(why);
    return _apply(change);
  }

  Object _refuse(String why) {
    final e = CascadeError(why);
    state = HistoryState(undo: state.undo, redo: state.redo, error: e);
    return e;
  }

  Future<Object?> _apply(Change change) async {
    final before = state;
    final undo = [...state.undo, change];
    state = HistoryState(undo: undo.length > _limit ? undo.sublist(undo.length - _limit) : undo);
    final e = await _write(change);
    if (e != null && change is CalendarChange) state = HistoryState(undo: before.undo, redo: before.redo, error: e);
    return e;
  }

  Future<Object?> undo() async {
    if (state.undo.isEmpty) return null;
    final before = state;
    final c = state.undo.last;
    state = HistoryState(undo: state.undo.sublist(0, state.undo.length - 1), redo: [...state.redo, c]);
    final e = await _write(c.inverse);
    if (e != null && c is CalendarChange) state = HistoryState(undo: before.undo, redo: before.redo, error: e);
    return e;
  }

  Future<Object?> redo() async {
    if (state.redo.isEmpty) return null;
    final before = state;
    final c = state.redo.last;
    state = HistoryState(undo: [...state.undo, c], redo: state.redo.sublist(0, state.redo.length - 1));
    final e = await _write(c);
    if (e != null && c is CalendarChange) state = HistoryState(undo: before.undo, redo: before.redo, error: e);
    return e;
  }

  void clearError() => state = HistoryState(undo: state.undo, redo: state.redo);

  /// Builds a change that reads Google Calendar first (refused when an event
  /// changed there), then applies it. A refusal is reported like a failed
  /// write.
  Future<Object?> applyFrom(Future<Change> Function() build) async {
    final Change change;
    try {
      change = await build();
    } catch (e) {
      state = HistoryState(undo: state.undo, redo: state.redo, error: e);
      return e;
    }
    return apply(change);
  }

  /// Reverts one of TUCSON's edits, as an edit of the operator's own (so ⌘Z
  /// brings it back). Refused — returns why — when those documents changed
  /// since TUCSON wrote them.
  Future<String?> revertAgentChange(AgentChange c) async {
    if (c.revertedAt != null) return 'Already reverted.';
    final data = ref.read(planProvider);
    Map<String, Object?>? current(DocWrite w) => switch (w.collection) {
      PlanCollections.nodes => data.nodes[w.id]?.toFields(),
      PlanCollections.links => data.links[w.id]?.toFields(),
      PlanCollections.canvases => data.canvases[w.id]?.toFields(),
      PlanCollections.placements => data.placements[w.id]?.toFields(),
      PlanCollections.processing => data.processing[w.id]?.toFields(),
      PlanCollections.rollouts => data.rollouts[w.id]?.toFields(),
      PlanCollections.settings => data.threads == const ThreadSettings() ? null : data.threads.toFields(),
      PlanCollections.answers => data.answers.values.where((a) => a.id == w.id).firstOrNull?.toFields(),
      _ => null,
    };
    final now = {for (final w in c.change.writes) w.path: current(w)};
    final drifted = c.driftedPaths(now);
    if (drifted.isNotEmpty) {
      return 'Changed since TUCSON made it (${drifted.length} item${drifted.length == 1 ? '' : 's'}); not reverted.';
    }
    final undo = Change('Revert TUCSON: ${c.summary}', [
      for (final w in c.change.writes.reversed) DocWrite(w.collection, w.id, before: now[w.path], after: w.before),
    ]);
    // Back to something from before the levels of today: not any more.
    if (PlanRules.refusal(data, undo, undo: true) case final why?) return why;
    await _apply(undo);
    await ref.read(repositoryProvider)?.markReverted(c.id);
    return null;
  }

  /// Calendar first (a refused Calendar write leaves the plan as it was),
  /// then the plan.
  Future<Object?> _write(Change c) async {
    final repo = ref.read(repositoryProvider);
    if (repo == null) return null;
    try {
      if (c is CalendarChange && c.steps.isNotEmpty) {
        final client = ref.read(calendarClientProvider);
        if (client == null) throw CalendarWriteError('Google Calendar is not available in this build.');
        final done = <CalendarStep>[];
        try {
          for (final s in c.steps) {
            await s.run(client);
            done.add(s);
          }
        } catch (_) {
          // All or nothing: put back what was already written.
          for (final s in done.reversed) {
            try {
              await s.inverse.run(client);
            } catch (_) {}
          }
          rethrow;
        }
      }
      // Each node written carries its next reminder (`remindAt`) for the sender.
      await repo.apply(ref.read(reminderSettingsProvider).stamp(c, ref.read(nowProvider)));
      return null;
    } catch (e) {
      state = HistoryState(undo: state.undo, redo: state.redo, error: e);
      return e;
    }
  }
}

@freezed
abstract class Selection with _$Selection {
  const Selection._();
  const factory Selection({@Default({}) Set<String> nodes, @Default({}) Set<String> links}) = _Selection;

  bool get isEmpty => nodes.isEmpty && links.isEmpty;
  String? get singleNode => nodes.length == 1 && links.isEmpty ? nodes.first : null;
  String? get singleLink => links.length == 1 && nodes.isEmpty ? links.first : null;
}

final selectionProvider = NotifierProvider<SelectionNotifier, Selection>(SelectionNotifier.new);

/// The node a notification opened TUCSON on (`/?n=<id>`), selected first.
/// A link waiting to be shown: a reference (`tucson:<node>[.<field>]`), from
/// the address or a notification. The workspace takes it once the plan is here.
final linkProvider = NotifierProvider<LinkNotifier, String?>(LinkNotifier.new);

class LinkNotifier extends Notifier<String?> {
  LinkNotifier([this.initial]);
  final String? initial;

  @override
  String? build() => initial;

  void set(String? reference) => state = reference;
}

class SelectionNotifier extends Notifier<Selection> {
  @override
  Selection build() => const Selection();

  void set(Selection s) => state = s;
  void clear() => state = const Selection();
  void nodes(Iterable<String> ids) => state = Selection(nodes: ids.toSet());
  void link(String id) => state = Selection(links: {id});
  void toggleNode(String id) {
    final n = {...state.nodes};
    if (!n.remove(id)) n.add(id);
    state = state.copyWith(nodes: n);
  }
}

/// The open canvas (remembered on this browser).
final activeCanvasProvider = NotifierProvider<ActiveCanvasNotifier, String?>(ActiveCanvasNotifier.new);

class ActiveCanvasNotifier extends Notifier<String?> {
  @override
  String? build() => Prefs.get('canvas');

  void open(String id) {
    if (state == id) return;
    state = id;
    Prefs.set('canvas', id);
    ref.read(selectionProvider.notifier).clear();
  }

  /// A split's other pane takes the focus: its canvas is active now; the
  /// selection stays (it is plan-wide, and the click goes on to select).
  void focus(String id) {
    if (state == id) return;
    state = id;
    Prefs.set('canvas', id);
  }
}

/// A node is being typed in place (the inspector stays out of the way).
final editingProvider = NotifierProvider<FlagNotifier, bool>(FlagNotifier.new);

class FlagNotifier extends Notifier<bool> {
  FlagNotifier([this.initial = false]);
  final bool initial;

  @override
  bool build() => initial;

  void set(bool v) {
    if (state != v) state = v;
  }
}

final inspectorOpenProvider = NotifierProvider<ToggleNotifier, bool>(() => ToggleNotifier('inspector', true));

/// The Unified Standing Order (O): open or not, kept in this browser.
final usoOpenProvider = NotifierProvider<ToggleNotifier, bool>(() => ToggleNotifier('uso', false));

/// T-Processing (Q): open or not, kept in this browser.
final processingOpenProvider = NotifierProvider<ToggleNotifier, bool>(() => ToggleNotifier('processing', false));

/// What does not add up in the plan ([PlanAudit]), looked at again when the
/// plan changes and every quarter of an hour.
final auditProvider = Provider<List<PlanFinding>>((ref) {
  final now = ref.watch(nowProvider.select((t) => DateTime(t.year, t.month, t.day, t.hour, t.minute ~/ 15 * 15)));
  return PlanAudit.of(ref.watch(planProvider), now: now);
});

/// The Processing list as shown: what was put there, then what the audit asks.
final processingProvider = Provider<List<ProcessingEntry>>(
  (ref) => PlanProcessing.of(ref.watch(planProvider), now: ref.watch(nowProvider), findings: ref.watch(auditProvider)),
);

/// What waits for a time: scheduling's to give, not processing's.
final waitingProvider = Provider<List<ProcessingEntry>>((ref) => [
  for (final q in SchedulingQueue.of(ref.watch(planProvider), now: ref.watch(nowProvider), analysis: ref.watch(analysisProvider)))
    ProcessingEntry(reason: ProcessingReason.unscheduled, nodeIds: [q.node.id], detail: q.detail, suggestion: q.suggestion, item: q.item),
]);

/// How much T-Processing asks about.
final processingCountProvider = Provider<int>((ref) => ref.watch(processingProvider).length);

/// How Ironforge's Sessions were last planned (`tucson_plan_sync/ifs`): the
/// estimate of each, and why one has no time. Null: never.
final ifsPlanProvider = StreamProvider<Map<String, Object?>?>((ref) {
  final repo = ref.watch(repositoryProvider);
  return repo == null ? Stream.value(null) : repo.watchIfsPlan();
});

/// The nodes put on the list by hand or by TUCSON (not the audit's).
final listedProvider = Provider<Set<String>>(
  (ref) => {for (final i in ref.watch(planProvider).openProcessing(ref.watch(nowProvider))) if (i.by != 'audit') i.nodeId},
);

/// Where a card dropped from the canvas goes to Processing: the open panel, or
/// its button (their keys), and whether one is being held over them.
final processingDropKeys = [GlobalKey(debugLabel: 'processing-panel-drop'), GlobalKey(debugLabel: 'processing-button-drop'), GlobalKey(debugLabel: 'scheduling-panel-drop')];
final processingHoverProvider = NotifierProvider<FlagNotifier, bool>(FlagNotifier.new);

/// A notification asked for the Processing list (the workspace opens it).
final processingLinkProvider = NotifierProvider<FlagNotifier, bool>(FlagNotifier.new);

bool overProcessing(Offset global) => processingDropKeys.any((k) {
  final box = k.currentContext?.findRenderObject();
  return box is RenderBox && box.attached && (box.localToGlobal(Offset.zero) & box.size).contains(global);
});

/// The quarter of an hour it is: for what does not change by the minute.
final quarterProvider = Provider<DateTime>((ref) => ref.watch(nowProvider.select((t) => DateTime(t.year, t.month, t.day, t.hour, t.minute ~/ 15 * 15))));

/// The Unified Standing Order, generated from the plan (`plan_core` [Uso]):
/// worked out again when the plan changes and every quarter of an hour.
final usoProvider = Provider<Uso>((ref) => Uso.of(ref.watch(planProvider), now: ref.watch(quarterProvider),
    horizon: ref.watch(usoAllProvider) ? null : const Duration(days: 21)));

/// The Standing Order with what is due later than three weeks from now.
final usoAllProvider = NotifierProvider<ToggleNotifier, bool>(() => ToggleNotifier('uso.all', false));

/// Today's list ([Today]), by the minute.
final todayProvider = Provider<Today>((ref) => Today.of(ref.watch(planProvider), now: ref.watch(nowProvider), analysis: ref.watch(analysisProvider)));

/// Sessions that failed or were blocked, still open.
final failedSessionsProvider = Provider<List<PlanNode>>((ref) => Today.failedSessions(ref.watch(planProvider), now: ref.watch(quarterProvider)));

/// The cascade as a tree, with what it lacks ([Breakdown]).
final breakdownProvider = Provider<Breakdown>((ref) => Breakdown(ref.watch(planProvider), now: ref.watch(quarterProvider)));

/// The Today panel (J), what waits for a time, and Notifications (B).
final todayOpenProvider = NotifierProvider<ToggleNotifier, bool>(() => ToggleNotifier('today', false));
final schedulingOpenProvider = NotifierProvider<FlagNotifier, bool>(FlagNotifier.new);
final notificationsOpenProvider = NotifierProvider<FlagNotifier, bool>(FlagNotifier.new);

/// The model of a new conversation with TUCSON (operator, 25/12/26: Sonnet
/// 5.6, medium), as last chosen in this browser.
typedef ChatModel = ({String model, String effort});
final chatModelProvider = NotifierProvider<ChatModelNotifier, ChatModel>(ChatModelNotifier.new);

class ChatModelNotifier extends Notifier<ChatModel> {
  static const usual = (model: 'claude-sonnet-5-6', effort: 'medium');

  @override
  ChatModel build() {
    final v = (Prefs.get('chat.model') ?? '').split('|');
    return v.length == 2 && chatModels.contains(v[0]) && chatEfforts.contains(v[1]) ? (model: v[0], effort: v[1]) : usual;
  }

  void set({String? model, String? effort}) {
    state = (model: model ?? usual.model, effort: effort ?? usual.effort);
    Prefs.set('chat.model', '${state.model}|${state.effort}');
  }
}

class ToggleNotifier extends Notifier<bool> {
  ToggleNotifier(this.key, this.initial);
  final String key;
  final bool initial;

  @override
  bool build() => switch (Prefs.get(key)) { 'true' => true, 'false' => false, _ => initial };

  void toggle() => set(!state);
  void set(bool v) {
    state = v;
    Prefs.set(key, '$v');
  }
}
