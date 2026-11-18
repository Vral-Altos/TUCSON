import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:freezed_annotation/freezed_annotation.dart';

part 'chat.freezed.dart';

/// Conversations with TUCSON go through the Console's mailbox (`threads`,
/// `messages` in the platform database; apps/console/firestore.rules): a
/// queued operator message is run by the Mac worker or the cloud runner,
/// which streams progress onto it and adds TUCSON's reply. The same
/// conversations show in the Console.
const tucsonAgent = 'tucson';

/// Appended to a message sent from the app: where the operator is and what
/// they have selected. The chat shows it as a chip, not as text.
const appContextMarker = '\n\n— TUCSON app context: ';

@freezed
abstract class ChatThread with _$ChatThread {
  const factory ChatThread({
    required String id,
    required String title,
    DateTime? updatedAt,
    @Default(false) bool closed,
    @Default(false) bool archived,
    String? lastMessage,
  }) = _ChatThread;

  static ChatThread fromDoc(String id, Map<String, Object?> d) => ChatThread(
    id: id,
    title: (d['title'] as String?)?.trim().isNotEmpty == true ? d['title'] as String : 'New conversation',
    updatedAt: _time(d['updatedAt']) ?? _time(d['createdAt']),
    closed: d['closed'] == true,
    archived: d['archived'] == true,
    lastMessage: d['lastMessage'] as String?,
  );
}

enum ChatRole { operator, agent }

@freezed
abstract class ChatMessage with _$ChatMessage {
  const ChatMessage._();

  const factory ChatMessage({
    required String id,
    required ChatRole role,
    required String text,
    DateTime? createdAt,

    /// Operator messages: queued → running → done | failed | cancelled.
    String? status,

    /// While running: TUCSON's reply so far and what it is doing.
    String? partial,
    String? activity,
    String? error,
    @Default(false) bool cancelRequested,

    /// Agent replies cut short by the operator.
    @Default(false) bool stopped,
    @Default(false) bool isClose,
  }) = _ChatMessage;

  bool get pending => role == ChatRole.operator && (status == 'queued' || status == 'running');

  /// The text the operator typed, without the app's context trailer.
  String get body => text.contains(appContextMarker) ? text.substring(0, text.indexOf(appContextMarker)) : text;

  /// The app's context trailer, if any.
  String? get appContext =>
      text.contains(appContextMarker) ? text.substring(text.indexOf(appContextMarker) + appContextMarker.length) : null;

  static ChatMessage fromDoc(String id, Map<String, Object?> d) => ChatMessage(
    id: id,
    role: d['role'] == 'agent' ? ChatRole.agent : ChatRole.operator,
    text: d['text'] as String? ?? '',
    createdAt: _time(d['createdAt']),
    status: d['status'] as String?,
    partial: d['partial'] as String?,
    activity: d['activity'] as String?,
    error: d['error'] as String?,
    cancelRequested: d['cancelRequested'] == true,
    stopped: d['stopped'] == true,
    isClose: d['kind'] == 'close',
  );
}

DateTime? _time(Object? v) => v is Timestamp ? v.toDate() : (v is DateTime ? v : null);

class ChatRepository {
  ChatRepository(this.db);
  final FirebaseFirestore db;

  CollectionReference<Map<String, dynamic>> get _threads => db.collection('threads');
  CollectionReference<Map<String, dynamic>> get _messages => db.collection('messages');

  /// TUCSON's conversations, most recent first (archived ones left out).
  Stream<List<ChatThread>> watchThreads() => _threads.where('agent', isEqualTo: tucsonAgent).snapshots().map((s) {
    final list = [
      for (final d in s.docs)
        if (d.data()['archived'] != true) ChatThread.fromDoc(d.id, d.data()),
    ]..sort((a, b) => (b.updatedAt ?? DateTime(0)).compareTo(a.updatedAt ?? DateTime(0)));
    return list;
  });

  Stream<List<ChatMessage>> watchMessages(String threadId) => _messages
      .where('threadId', isEqualTo: threadId)
      .orderBy('createdAt')
      .snapshots()
      .map((s) => [for (final d in s.docs) ChatMessage.fromDoc(d.id, d.data())]);

  /// A new conversation with TUCSON, in the Console's TUCSON project.
  Future<String> startThread(String title) async {
    final thread = _threads.doc();
    await thread.set({
      'agent': tucsonAgent,
      'title': title.length > 200 ? '${title.substring(0, 199)}…' : title,
      'createdAt': FieldValue.serverTimestamp(),
      'updatedAt': FieldValue.serverTimestamp(),
      'closed': false,
      'project': 'TUCSON',
      'projectSet': true,
    });
    return thread.id;
  }

  /// Queues the operator's turn; TUCSON's worker picks it up.
  Future<void> send(String threadId, String text) => _messages.add({
    'threadId': threadId,
    'role': 'operator',
    'kind': 'turn',
    'text': text,
    'status': 'queued',
    'createdAt': FieldValue.serverTimestamp(),
  });

  /// Stops a turn: withdrawn if not started, else the worker ends it and
  /// keeps what TUCSON had written.
  Future<void> stop(ChatMessage m) => m.status == 'queued'
      ? _messages.doc(m.id).update({'status': 'cancelled'})
      : _messages.doc(m.id).update({'cancelRequested': true});

  /// A new conversation with its first message. Returns the thread id.
  Future<String> ask({required String title, required String text}) async {
    final id = await startThread(title);
    await send(id, text);
    return id;
  }
}
