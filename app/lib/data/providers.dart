import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:freezed_annotation/freezed_annotation.dart';
import 'package:plan_core/plan_core.dart';

import 'chat.dart';
import 'plan_repository.dart';
import 'prefs.dart';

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

/// TUCSON's recent edits to the plan.
final chatRepositoryProvider = Provider<ChatRepository?>((ref) {
  final db = ref.watch(firestoreProvider);
  return db == null ? null : ChatRepository(db);
});

/// TUCSON's conversations (the Console's), most recent first.
final tucsonThreadsProvider = StreamProvider<List<ChatThread>>((ref) {
  final repo = ref.watch(chatRepositoryProvider);
  return repo == null ? Stream.value(const []) : repo.watchThreads();
});

final chatMessagesProvider = StreamProvider.family<List<ChatMessage>, String>((ref, threadId) {
  final repo = ref.watch(chatRepositoryProvider);
  return repo == null ? Stream.value(const []) : repo.watchMessages(threadId);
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

/// Edits against the plan as it is when read (`ref.read(editsProvider)`).
final editsProvider = Provider<PlanEdits>((ref) {
  final repo = ref.watch(repositoryProvider);
  var fallback = 0;
  return PlanEdits(ref.watch(planProvider), (c) => repo?.newId(c) ?? 'local-${fallback++}');
});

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

  Future<void> apply(Change change) async {
    if (change.isEmpty) return;
    final undo = [...state.undo, change];
    state = HistoryState(undo: undo.length > _limit ? undo.sublist(undo.length - _limit) : undo);
    await _write(change);
  }

  Future<void> undo() async {
    if (state.undo.isEmpty) return;
    final c = state.undo.last;
    state = HistoryState(undo: state.undo.sublist(0, state.undo.length - 1), redo: [...state.redo, c]);
    await _write(c.inverse);
  }

  Future<void> redo() async {
    if (state.redo.isEmpty) return;
    final c = state.redo.last;
    state = HistoryState(undo: [...state.undo, c], redo: state.redo.sublist(0, state.redo.length - 1));
    await _write(c);
  }

  void clearError() => state = HistoryState(undo: state.undo, redo: state.redo);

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
      _ => null,
    };
    final now = {for (final w in c.change.writes) w.path: current(w)};
    final drifted = c.driftedPaths(now);
    if (drifted.isNotEmpty) {
      return 'Changed since TUCSON made it (${drifted.length} item${drifted.length == 1 ? '' : 's'}); not reverted.';
    }
    await apply(Change('Revert TUCSON: ${c.summary}', [
      for (final w in c.change.writes.reversed) DocWrite(w.collection, w.id, before: now[w.path], after: w.before),
    ]));
    await ref.read(repositoryProvider)?.markReverted(c.id);
    return null;
  }

  Future<void> _write(Change c) async {
    final repo = ref.read(repositoryProvider);
    if (repo == null) return;
    try {
      await repo.apply(c);
    } catch (e) {
      state = HistoryState(undo: state.undo, redo: state.redo, error: e);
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
}

/// A node is being typed in place (the inspector stays out of the way).
final editingProvider = NotifierProvider<FlagNotifier, bool>(FlagNotifier.new);

class FlagNotifier extends Notifier<bool> {
  @override
  bool build() => false;

  void set(bool v) {
    if (state != v) state = v;
  }
}

final inspectorOpenProvider = NotifierProvider<ToggleNotifier, bool>(() => ToggleNotifier('inspector', true));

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

final themeModeProvider = NotifierProvider<ThemeModeNotifier, ThemeMode>(ThemeModeNotifier.new);

class ThemeModeNotifier extends Notifier<ThemeMode> {
  @override
  ThemeMode build() => ThemeMode.values.firstWhere((m) => m.name == Prefs.get('theme'), orElse: () => ThemeMode.system);

  void cycle() {
    state = switch (state) { ThemeMode.system => ThemeMode.dark, ThemeMode.dark => ThemeMode.light, _ => ThemeMode.system };
    Prefs.set('theme', state.name);
  }
}
