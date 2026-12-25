import 'package:freezed_annotation/freezed_annotation.dart';

part 'threads.freezed.dart';

/// One thread of work of the Standing Order as the operator set it: a name,
/// and what runs in it side by side with the others.
@freezed
abstract class ThreadSetting with _$ThreadSetting {
  const ThreadSetting._();

  const factory ThreadSetting({
    /// Empty: its first member's own name.
    @Default('') String name,

    /// `project:<node id>` and `area:<area>`; several: merged.
    required List<String> members,

    /// Not shown among the columns; its work still counts for scheduling.
    @Default(false) bool hidden,
  }) = _ThreadSetting;

  static final _member = RegExp(r'^(project|area):\S.{0,199}$');

  Map<String, Object?> toFields() => {'name': name, 'members': members, if (hidden) 'hidden': true};
}

/// The stored setting (`tucson_plan_settings/threads`): these threads first,
/// in this order; every other project and area is a thread of its own after
/// them.
@freezed
abstract class ThreadSettings with _$ThreadSettings {
  const ThreadSettings._();

  const factory ThreadSettings({@Default(<ThreadSetting>[]) List<ThreadSetting> threads}) = _ThreadSettings;

  static const docId = 'threads', maxThreads = 100;

  static String project(String id) => 'project:$id';
  static String area(String area) => 'area:$area';

  /// Why it cannot be stored, or null.
  String? get problem {
    if (threads.length > maxThreads) return 'at most $maxThreads threads';
    final seen = <String>{};
    for (final t in threads) {
      if (t.members.isEmpty) return 'a thread needs a member (project:<id> or area:<area>)';
      for (final m in t.members) {
        if (!ThreadSetting._member.hasMatch(m)) return '"$m" is not project:<id> or area:<area>';
        if (!seen.add(m)) return '"$m" is in two threads';
      }
    }
    return null;
  }

  Map<String, Object?> toFields() => {'threads': [for (final t in threads) t.toFields()]};

  static ThreadSettings fromFields(Map<String, Object?> f) => ThreadSettings(threads: [
    for (final t in f['threads'] is List ? f['threads'] as List : const [])
      if (t is Map && t['members'] is List)
        ThreadSetting(name: t['name'] is String ? t['name'] as String : '', members: [for (final m in t['members'] as List) if (m is String) m], hidden: t['hidden'] == true),
  ]);
}
