import 'package:freezed_annotation/freezed_annotation.dart';

import 'models.dart';

part 'processing.freezed.dart';

/// Why a node is on the Processing list.
enum ProcessingReason {
  /// Taken off the schedule: it needs a new time.
  unscheduled,

  /// Put there by hand (or by TUCSON): break it down or schedule it.
  added,

  /// Work that hangs from nothing: it needs a parent.
  noParent,

  /// A goal, project or milestone with nothing under it.
  noChildren,

  /// Its parent is at the wrong level.
  wrongLevel,

  /// An Event that reads like work.
  looksLikeWork,

  /// A milestone whose work does not fit before its date, or has no estimates.
  doesNotAddUp,

  /// Two objects that may be the same thing.
  duplicate;

  String get label => switch (this) {
    unscheduled => 'Needs a time',
    added => 'To process',
    noParent => 'No parent',
    noChildren => 'Nothing under it',
    wrongLevel => 'Wrong level',
    looksLikeWork => 'Event or work?',
    doesNotAddUp => 'Doesn\'t add up',
    duplicate => 'Duplicate?',
  };

  static ProcessingReason parse(Object? v) =>
      ProcessingReason.values.firstWhere((r) => r.name == v, orElse: () => ProcessingReason.added);
}

/// What TUCSON would do about an item: one tap accepts it.
@freezed
abstract class ProcessingSuggestion with _$ProcessingSuggestion {
  const ProcessingSuggestion._();

  const factory ProcessingSuggestion({
    /// `schedule`, `parent`, `convert`, `merge`, `drop` or `breakdown`.
    required String action,

    /// For the operator: "Put it under *Thesis draft*".
    required String text,

    /// What the action needs: `parentId`, `kind`, `startAt`, `endAt`,
    /// `otherId`, `titles`.
    @Default(<String, Object?>{}) Map<String, Object?> params,
  }) = _ProcessingSuggestion;

  Map<String, Object?> toFields() => {'action': action, 'text': text, if (params.isNotEmpty) 'params': params};

  static ProcessingSuggestion? parse(Object? v) => v is Map && v['action'] is String
      ? ProcessingSuggestion(
          action: v['action'] as String,
          text: v['text'] is String ? v['text'] as String : '',
          params: v['params'] is Map ? (v['params'] as Map).cast<String, Object?>() : const {},
        )
      : null;
}

/// Something he settled for good (`tucson_plan_answers`): an Event that
/// really is one, two objects that are not the same. TUCSON never asks again.
@freezed
abstract class PlanAnswer with _$PlanAnswer {
  const PlanAnswer._();

  const factory PlanAnswer({
    required String key,

    /// In words ("It really is an event").
    required String answer,
    @Default('operator') String by,
    DateTime? at,
  }) = _PlanAnswer;

  /// [a] and [b] are different things.
  static String differentKey(String a, String b) => a.compareTo(b) < 0 ? 'different:$a|$b' : 'different:$b|$a';

  /// The document's id for [key].
  static String idOf(String key) => key.replaceAll('/', '_');

  String get id => idOf(key);

  Map<String, Object?> toFields() => {'key': key, 'answer': answer, 'by': by, 'at': at};

  static PlanAnswer fromFields(Map<String, Object?> f) => PlanAnswer(
    key: '${f['key'] ?? ''}',
    answer: '${f['answer'] ?? ''}',
    by: f['by'] is String ? f['by'] as String : 'operator',
    at: f['at'] is DateTime ? f['at'] as DateTime : null,
  );
}

/// One node on the Processing list (`tucson_plan_processing`, the document id
/// is the node's id): objects to break down further, to schedule, or to
/// decide about.
@freezed
abstract class ProcessingItem with _$ProcessingItem {
  const ProcessingItem._();

  const factory ProcessingItem({
    required String nodeId,
    required ProcessingReason reason,

    /// One line on why, in words ("overlaps the work shift").
    @Default('') String detail,
    ProcessingSuggestion? suggestion,

    /// `operator`, `tucson` or `audit`.
    @Default('operator') String by,
    DateTime? createdAt,
    DateTime? updatedAt,
    DateTime? snoozedUntil,

    /// Dealt with (with [answer], when it was a question).
    DateTime? doneAt,
    String? answer,

    /// When TUCSON last asked about it.
    DateTime? askedAt,
  }) = _ProcessingItem;

  bool isSnoozed(DateTime now) => snoozedUntil != null && snoozedUntil!.isAfter(now);

  /// Still to be dealt with. Agent work is its director's, not his. An unscheduled node that has a time again is
  /// done, however it got it.
  bool isOpen(PlanNode? node, DateTime now) =>
      node != null &&
      !node.status.isClosed &&
      !node.isAgentWork &&
      doneAt == null &&
      !isSnoozed(now) &&
      !(reason == ProcessingReason.unscheduled && node.isTimed);

  Map<String, Object?> toFields() => {
    'reason': reason.name,
    'detail': detail,
    if (suggestion != null) 'suggestion': suggestion!.toFields(),
    'by': by,
    'createdAt': createdAt,
    'updatedAt': updatedAt,
    'snoozedUntil': snoozedUntil,
    'doneAt': doneAt,
    'answer': ?answer,
    'askedAt': ?askedAt,
  };

  static ProcessingItem fromFields(String nodeId, Map<String, Object?> f) {
    DateTime? time(Object? v) => v is DateTime ? v : null;
    String text(Object? v) => v is String ? v : '';
    return ProcessingItem(
      nodeId: nodeId,
      reason: ProcessingReason.parse(f['reason']),
      detail: text(f['detail']),
      suggestion: ProcessingSuggestion.parse(f['suggestion']),
      by: f['by'] is String ? f['by'] as String : 'operator',
      createdAt: time(f['createdAt']),
      updatedAt: time(f['updatedAt']),
      snoozedUntil: time(f['snoozedUntil']),
      doneAt: time(f['doneAt']),
      answer: f['answer'] as String?,
      askedAt: time(f['askedAt']),
    );
  }
}
