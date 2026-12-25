@Tags(['emulator'])
library;

import 'dart:convert';

import 'package:dart_mcp/client.dart';
import 'package:plan_core/plan_core.dart';
import 'package:service_mesh/service_mesh.dart' hide Placement;
import 'package:service_mesh/testing.dart';
import 'package:stream_channel/stream_channel.dart';
import 'package:test/test.dart';
import 'package:tucson_server/tucson_server.dart';

import 'support/fake_apis.dart';

const root = '3c680c8d-827a-8069-915e-f72b3990b121';

/// The server's environment; a test sets VA_MESSAGE_ID in it.
final env = <String, String>{};

void main() {
  late FirestoreEmulator emulator;
  late FakeApis apis;
  late Firestore db;
  late MemoryCredentials secret;
  late ServerConnection server;
  late CalendarApi calendar;

  setUpAll(() async => emulator = await FirestoreEmulator.start());
  tearDownAll(() => emulator.stop());

  Future<void> connect(Map<String, String> creds) async {
    secret = MemoryCredentials(creds);
    final credentials = Credentials(secret);
    final pipe = StreamChannelController<String>();
    calendar = CalendarApi(credentials, apiBase: apis.calendarBase, tokenEndpoint: apis.tokenEndpoint);
    TucsonServer(
      pipe.foreign,
      calendar: calendar,
      db: db,
      environment: env,
    );
    server = MCPClient(Implementation(name: 'test', version: '0')).connectServer(pipe.local);
    await server.initialize(InitializeRequest(
      protocolVersion: ProtocolVersion.latestSupported,
      capabilities: ClientCapabilities(),
      clientInfo: Implementation(name: 'test', version: '0'),
    ));
    server.notifyInitialized();
  }

  /// TUCSON's app is on his screen (or was, [ago]).
  Future<void> looking({Duration ago = Duration.zero}) =>
      db.set(Proposals.presencePath, {'at': DateTime.now().toUtc().subtract(ago)});

  setUp(() async {
    env.clear();
    apis = await FakeApis.start();
    db = Firestore(emulator.client());
    await db.set(PlanModel.path, PlanModel.mark(PlanNode.model, DateTime.utc(2026)));
    await connect({
      CredentialKeys.calendarClientId: 'client',
      CredentialKeys.calendarClientSecret: 'shh',
      CredentialKeys.calendarRefreshToken: 'refresh-1',
    });
  });

  tearDown(() async {
    await server.shutdown();
    await apis.close();
  });

  Future<CallToolResult> call(String tool, [Map<String, Object?> args = const {}]) =>
      server.callTool(CallToolRequest(name: tool, arguments: args));
  Object? json(CallToolResult r) => jsonDecode((r.content.single as TextContent).text);
  Future<Map<String, dynamic>> ok(String tool, [Map<String, Object?> args = const {}]) async {
    final r = await call(tool, args);
    expect(r.isError, isNot(true), reason: (r.content.single as TextContent).text);
    final v = json(r);
    return v is Map ? v.cast<String, dynamic>() : {'list': v};
  }
  Future<Map<String, dynamic>> fails(String tool, [Map<String, Object?> args = const {}]) async {
    final r = await call(tool, args);
    expect(r.isError, isTrue, reason: (r.content.single as TextContent).text);
    return (json(r) as Map).cast<String, dynamic>();
  }

  Map<String, dynamic> event(String id) => apis.calendars['primary']![id]!;

  test('Ironforge Sessions: only Sessions; those of software work by themselves; a time, but no event', () async {
    final gym = apis.addEvent('Gym', '2026-11-06T20:00:00+08:00', '2026-11-06T21:30:00+08:00');
    expect((await fails('plan_create_node', {'kind': 'task', 'title': 'Build it', 'area': 'admin', 'executor': 'ironforge'}))['error'], contains('Session'));
    final task = await ok('plan_create_node', {'kind': 'task', 'title': 'Build it', 'area': 'admin', 'software': true});
    final one = await ok('plan_create_node', {'kind': 'session', 'title': 'Part one', 'parentId': task['nodeId']});
    final his = await ok('plan_create_node', {'kind': 'session', 'title': 'Try it', 'parentId': task['nodeId'], 'executor': 'none'});
    Future<Map<String, Object?>> node(Object? id) async => (await db.get('tucson_plan_nodes/$id'))!.data;
    expect([for (final x in [one, his]) (await node(x['nodeId']))['executor']], ['ironforge', null]);
    await ok('plan_update_node', {'id': one['nodeId'], 'startAt': '2026-11-06T20:00:00+08:00', 'endAt': '2026-11-06T21:00:00+08:00'});
    expect((await node(one['nodeId']))['startAt'], isNotNull);
    for (final id in [one['nodeId'], task['nodeId']]) {
      expect((await fails('calendar_propose', {'summary': 's', 'reason': 'r', 'changes': [
        {'action': 'update', 'eventId': gym['id'], 'event': {'extendedProperties': {'private': {'tucsonNode': id}}}},
        {'action': 'create', 'event': {'summary': 'x', 'start': {'dateTime': '2026-11-07T20:00:00+08:00'}, 'end': {'dateTime': '2026-11-07T21:00:00+08:00'},
          'extendedProperties': {'private': {'tucsonNode': id}}}},
      ]}))['error'], anyOf(contains('Ironforge Session'), contains('Make a Session')));
    }
    expect(apis.writes, isEmpty);
  });

  test('a plan of another model: nothing is read or written by this build', () async {
    await db.set('${PlanCollections.nodes}/old', {'model': 5, 'kind': 'feature', 'title': 'Old'});
    for (final model in [null, 5, PlanNode.model + 1]) {
      model == null ? await db.delete(PlanModel.path) : await db.set(PlanModel.path, {'model': model});
      for (final (tool, args) in [('plan_overview', <String, Object?>{}), ('plan_create_node', {'title': 'x', 'area': 'admin'}), ('calendar_sync', <String, Object?>{})]) {
        expect((await fails(tool, args))['error'], allOf(contains('model'), contains('nothing was read or changed')));
      }
    }
    expect(await db.list(PlanCollections.nodes), hasLength(1));
    // An empty one is of the newest from the first look on.
    await db.delete('${PlanCollections.nodes}/old');
    await db.delete(PlanModel.path);
    await ok('plan_create_node', {'title': 'x', 'area': 'admin'});
    await ok('plan_overview');
  });

  group('calendar', () {
    test('lists calendars and events with one token redemption', () async {
      apis.addEvent('Gym', '2026-11-06T20:00:00+08:00', '2026-11-06T21:30:00+08:00');
      final cals = await ok('calendar_list_calendars');
      expect((cals['list'] as List).single['id'], 'primary');
      final events = await ok('calendar_list_events',
          {'timeMin': '2026-11-06T00:00:00+08:00', 'timeMax': '2026-11-07T00:00:00+08:00'});
      expect((events['primary'] as List).single['summary'], 'Gym');
      expect(apis.tokenRedemptions, 1);
    });

    test('says plainly when Calendar is not connected', () async {
      await server.shutdown();
      await connect({});
      final r = await fails('calendar_list_calendars');
      expect(r['error'], contains('not connected'));
    });

    test('he is looking: propose writes nothing; commit applies all and records a version', () async {
      await looking();
      final gym = apis.addEvent('Gym', '2026-11-06T18:00:00+08:00', '2026-11-06T19:30:00+08:00');
      final p = await ok('calendar_propose', {
        'summary': 'Gym to 2000; undercurrents into the peak block',
        'reason': 'Gym moved to 8pm by the operator; 1800–2000 is tier 1.',
        'trigger': 'gym moved to 8pm tonight',
        'changes': [
          {'action': 'update', 'eventId': gym['id'], 'event': {
            'start': {'dateTime': '2026-11-06T20:00:00+08:00'},
            'end': {'dateTime': '2026-11-06T21:30:00+08:00'},
          }},
          {'action': 'create', 'event': {
            'summary': 'undercurrents draft',
            'start': {'dateTime': '2026-11-06T18:00:00+08:00'},
            'end': {'dateTime': '2026-11-06T20:00:00+08:00'},
          }, 'why': 'tier 1, contiguous'},
        ],
      });
      expect(apis.writes, isEmpty);
      expect(p['diff'], hasLength(2));
      expect((p['diff'] as List).first, startsWith('~ "Gym"'));

      final c = await ok('calendar_commit', {'proposalId': p['proposalId'], 'approval': 'yes'});
      expect(c['applied'], hasLength(2));
      expect(event(gym['id'] as String)['start'], {'dateTime': '2026-11-06T20:00:00+08:00'});
      expect(apis.calendars['primary']!.values.where((e) => e['summary'] == 'undercurrents draft'), hasLength(1));

      final again = await ok('calendar_commit', {'proposalId': p['proposalId'], 'approval': 'yes'});
      expect(again, {'versionId': c['versionId'], 'note': contains('already')});

      final versions = await ok('calendar_versions');
      final v = (versions['list'] as List).single as Map;
      expect(v['versionId'], c['versionId']);
      expect(v['trigger'], 'gym moved to 8pm tonight');
    });

    test('without his words nothing is committed over his canvas, Full Permissions or not', () async {
      await looking();
      final gym = apis.addEvent('Gym', '2026-11-06T18:00:00+08:00', '2026-11-06T19:30:00+08:00');
      final p = await ok('calendar_propose', {
        'summary': 's', 'reason': 'r',
        'changes': [{'action': 'delete', 'eventId': gym['id']}],
      });
      expect((await fails('calendar_commit', {'proposalId': p['proposalId']}))['error'], contains('does not have Full Permissions'));
      final turn = await db.add('messages', {'threadId': 'fp', 'status': 'running', 'grant': 'full'});
      env[FullPermissions.variable] = turn.id;
      expect((await ok('calendar_commit', {'proposalId': p['proposalId']}))['status'], 'waiting');
      expect(apis.writes, isEmpty);
      await looking(ago: const Duration(minutes: 5));
      final c = await ok('calendar_commit', {'proposalId': p['proposalId']});
      expect(c['applied'], hasLength(1));
      final version = await db.get('${TucsonCollections.versions}/${c['versionId']}');
      expect(version!.data['approval'], 'Full Permissions Granted (conversation fp)');
    });

    test('rejects invalid changes before anything is stored', () async {
      final r = await fails('calendar_propose', {
        'summary': 's', 'reason': 'r',
        'changes': [
          {'action': 'create', 'event': {
            'summary': 'x',
            'start': {'dateTime': '2026-11-06T20:00:00+08:00'},
            'end': {'dateTime': '2026-11-06T19:00:00+08:00'},
          }},
        ],
      });
      expect(r['error'], contains('end must be after start'));
      final missing = await fails('calendar_propose', {
        'summary': 's', 'reason': 'r',
        'changes': [{'action': 'delete', 'eventId': 'nope'}],
      });
      expect(missing['error'], contains('does not exist'));
      expect(await db.list(TucsonCollections.proposals), isEmpty);
    });

    test('an operator edit after the proposal blocks the commit (override)', () async {
      await looking();
      final gym = apis.addEvent('Gym', '2026-11-06T18:00:00+08:00', '2026-11-06T19:30:00+08:00');
      final p = await ok('calendar_propose', {
        'summary': 's', 'reason': 'r',
        'changes': [{'action': 'delete', 'eventId': gym['id']}],
      });
      apis.operatorEdit(gym['id'] as String, {'summary': 'Gym (with Ravi)'});
      final r = await fails('calendar_commit', {'proposalId': p['proposalId'], 'approval': 'ok'});
      expect(r['error'], contains('changed since the proposal'));
      expect(event(gym['id'] as String)['status'], 'confirmed');
      expect(apis.writes, isEmpty);
    });

    test('a failure midway reverses what was already applied', () async {
      await looking();
      final a = apis.addEvent('A', '2026-11-06T09:00:00+08:00', '2026-11-06T10:00:00+08:00');
      final b = apis.addEvent('B', '2026-11-06T11:00:00+08:00', '2026-11-06T12:00:00+08:00');
      final p = await ok('calendar_propose', {
        'summary': 's', 'reason': 'r',
        'changes': [
          {'action': 'update', 'eventId': a['id'], 'event': {'summary': 'A2'}},
          {'action': 'delete', 'eventId': b['id']},
        ],
      });
      apis.failWriteIn = 2; // The delete fails.
      final r = await fails('calendar_commit', {'proposalId': p['proposalId'], 'approval': 'ok'});
      expect(r['error'], contains('reversed'));
      expect(event(a['id'] as String)['summary'], 'A');
      expect(event(b['id'] as String)['status'], 'confirmed');
      final proposal = await db.get('${TucsonCollections.proposals}/${p['proposalId']}');
      expect(proposal!.data['status'], 'failed');
    });

    test('rollback restores exactly, is itself a version, and can be undone', () async {
      await looking();
      final a = apis.addEvent('Deep work', '2026-11-06T18:00:00+08:00', '2026-11-06T20:00:00+08:00');
      final b = apis.addEvent('Errand', '2026-11-06T14:00:00+08:00', '2026-11-06T15:00:00+08:00');
      final originalA = Map.of(event(a['id'] as String));
      final p = await ok('calendar_propose', {
        'summary': 's', 'reason': 'r',
        'changes': [
          {'action': 'update', 'eventId': a['id'], 'event': {'summary': 'LP', 'description': 'new'}},
          {'action': 'delete', 'eventId': b['id']},
          {'action': 'create', 'event': {
            'summary': 'Nap',
            'start': {'dateTime': '2026-11-06T13:30:00+08:00'},
            'end': {'dateTime': '2026-11-06T14:10:00+08:00'},
          }},
        ],
      });
      final c = await ok('calendar_commit', {'proposalId': p['proposalId'], 'approval': 'approve'});
      final napId = apis.calendars['primary']!.values.firstWhere((e) => e['summary'] == 'Nap')['id'] as String;

      final rb = await ok('calendar_rollback', {'versionId': c['versionId'], 'reason': 'undo the last change'});
      expect(rb['restored'], 3);
      final restoredA = event(a['id'] as String);
      expect(restoredA['summary'], originalA['summary']);
      expect(restoredA.containsKey('description'), isFalse);
      expect(restoredA['start'], originalA['start']);
      expect(event(b['id'] as String)['status'], 'confirmed');
      expect(event(napId)['status'], 'cancelled');

      final versions = (await ok('calendar_versions'))['list'] as List;
      expect(versions.first['kind'], 'rollback');
      expect(versions.last['status'], 'rolled-back');

      // Undo the undo.
      await ok('calendar_rollback', {'versionId': rb['rollbackVersionId'], 'reason': 'redo'});
      expect(event(a['id'] as String)['summary'], 'LP');
      expect(event(b['id'] as String)['status'], 'cancelled');
    });

    test('rollback refuses to overwrite later edits unless forced', () async {
      final a = apis.addEvent('Deep work', '2026-11-06T18:00:00+08:00', '2026-11-06T20:00:00+08:00');
      final p = await ok('calendar_propose', {
        'summary': 's', 'reason': 'r',
        'changes': [{'action': 'update', 'eventId': a['id'], 'event': {'summary': 'LP'}}],
      });
      final c = await ok('calendar_commit', {'proposalId': p['proposalId'], 'approval': 'ok'});
      apis.operatorEdit(a['id'] as String, {'summary': 'LP (moved by hand)'});
      final r = await fails('calendar_rollback', {'versionId': c['versionId'], 'reason': 'undo'});
      expect(r['details'].toString(), contains('edited since'));
      expect(event(a['id'] as String)['summary'], 'LP (moved by hand)');
      final forced = await ok('calendar_rollback', {'versionId': c['versionId'], 'reason': 'undo', 'force': true});
      expect(forced['overwritten'], hasLength(1));
      expect(event(a['id'] as String)['summary'], 'Deep work');
    });

    test('an event put back exactly is not a later edit: undo a move, then the create', () async {
      await looking();
      final p1 = await ok('calendar_propose', {
        'summary': 's', 'reason': 'r',
        'changes': [{'action': 'create', 'event': {'summary': 'Test',
          'start': {'dateTime': '2026-11-21T02:00:00+08:00'}, 'end': {'dateTime': '2026-11-21T02:30:00+08:00'}}}],
      });
      final v1 = await ok('calendar_commit', {'proposalId': p1['proposalId'], 'approval': 'ok'});
      final id = (v1['applied'] as List).single['eventId'] as String;
      final p2 = await ok('calendar_propose', {
        'summary': 's', 'reason': 'r',
        'changes': [{'action': 'update', 'eventId': id, 'event': {
          'start': {'dateTime': '2026-11-21T03:00:00+08:00'}, 'end': {'dateTime': '2026-11-21T03:30:00+08:00'}}}],
      });
      final v2 = await ok('calendar_commit', {'proposalId': p2['proposalId'], 'approval': 'ok'});
      // The create cannot be undone while the move stands.
      await fails('calendar_rollback', {'versionId': v1['versionId'], 'reason': 'undo'});
      await ok('calendar_rollback', {'versionId': v2['versionId'], 'reason': 'undo move'});
      expect(event(id)['start'], {'dateTime': '2026-11-21T02:00:00+08:00'});
      await ok('calendar_rollback', {'versionId': v1['versionId'], 'reason': 'undo create'});
      expect(event(id)['status'], 'cancelled');
    });

    test('changes_since tells TUCSON\'s edits from the operator\'s', () async {
      final since = DateTime.now().toUtc().subtract(const Duration(seconds: 1)).toIso8601String();
      final a = apis.addEvent('A', '2026-11-06T09:00:00+08:00', '2026-11-06T10:00:00+08:00');
      final b = apis.addEvent('B', '2026-11-06T11:00:00+08:00', '2026-11-06T12:00:00+08:00');
      final p = await ok('calendar_propose', {
        'summary': 's', 'reason': 'r',
        'changes': [{'action': 'update', 'eventId': a['id'], 'event': {'summary': 'A2'}}],
      });
      await ok('calendar_commit', {'proposalId': p['proposalId'], 'approval': 'ok'});
      apis.operatorEdit(b['id'] as String, {'summary': 'B by hand'});
      final r = await ok('calendar_changes_since', {'since': since});
      final byId = {for (final e in r['primary'] as List) e['id']: e['byTucson']};
      expect(byId, {a['id']: true, b['id']: false});
    });
  });

  group('override and preference log', () {
    test('records overrides and rules', () async {
      final o = await ok('tucson_log_override', {
        'situation': 'Thu evening LP block',
        'proposed': 'LP 1800–2100',
        'actual': 'moved LP to Fri',
        'rationale': 'Thursday has a fixed family dinner',
        'rationaleSource': 'stated',
      });
      expect(o['overrideId'], isNotEmpty);
      final pref = await ok('tucson_set_preference', {
        'rule': 'No project blocks on Thursday evenings', 'status': 'candidate', 'evidence': o['overrideId'],
      });
      await ok('tucson_set_preference', {'id': pref['id'], 'rule': 'No project blocks on Thursday evenings', 'status': 'confirmed'});
      final prefs = (await ok('tucson_preferences'))['list'] as List;
      expect(prefs.single['status'], 'confirmed');
      expect(((await ok('tucson_overrides'))['list'] as List).single['rationaleSource'], 'stated');
      await fails('tucson_log_override', {
        'situation': 's', 'proposed': 'p', 'actual': 'a', 'rationale': 'r', 'rationaleSource': 'guess',
      });
    });
  });

  group('plan', () {
    // The app writes these; the agent reads and resolves them.
    Future<void> put(String collection, String id, Map<String, Object?> fields) =>
        db.set('$collection/$id', fields);

    setUp(() async {
      for (final c in [PlanCollections.nodes, PlanCollections.links, PlanCollections.canvases, PlanCollections.placements, PlanCollections.processing, PlanCollections.answers]) {
        for (final d in await db.list(c)) {
          await db.delete(d.path);
        }
      }
      final t = DateTime.utc(2026, 11, 19, 1); // 09:00 +08:00
      await put(PlanCollections.canvases, 'flow', const PlanCanvas(id: 'flow', name: 'Plan', kind: CanvasKind.flow).toFields());
      for (final n in [
        const PlanNode(id: 'g', kind: NodeKind.goal, title: 'Move to Berlin'),
        const PlanNode(id: 'visa', kind: NodeKind.decision, title: 'Visa outcome'),
        const PlanNode(id: 'fly', kind: NodeKind.task, title: 'Book flights', priority: 2),
        const PlanNode(id: 'appeal', kind: NodeKind.task, title: 'File an appeal'),
        PlanNode(id: 'pack', kind: NodeKind.session, title: 'Pack', startAt: t, endAt: t.add(const Duration(hours: 2))),
        PlanNode(id: 'late', kind: NodeKind.task, title: 'Renew passport', dueAt: DateTime.utc(2026, 11, 1)),
      ]) {
        await put(PlanCollections.nodes, n.id, n.toFields());
      }
      for (final l in [
        const PlanLink(id: 'k1', from: 'g', to: 'visa', kind: LinkKind.breakdown),
        const PlanLink(id: 'b1', from: 'visa', to: 'fly', kind: LinkKind.branch, condition: 'approved'),
        const PlanLink(id: 'b2', from: 'visa', to: 'appeal', kind: LinkKind.branch, condition: 'refused'),
        const PlanLink(id: 'd1', from: 'fly', to: 'pack', kind: LinkKind.dependency),
      ]) {
        await put(PlanCollections.links, l.id, l.toFields());
      }
      await put(PlanCollections.placements, 'flow__g', const Placement(canvasId: 'flow', nodeId: 'g', x: 0, y: 0).toFields());
    });

    test('overview interprets the plan: contingent scenarios, an open decision, blocked and overdue', () async {
      final o = await ok('plan_overview');
      final nodes = {for (final n in o['nodes'] as List) n['id']: n};
      expect(nodes['fly']['flags'], ['contingent']);
      expect(nodes['pack']['flags'], containsAll(['contingent', 'blocked']));
      expect(nodes['pack']['blockedBy'], ['Book flights']);
      expect(nodes['late']['flags'], ['overdue']);
      expect(nodes['visa']['flags'], ['openDecision']);
      final decision = (o['openDecisions'] as List).single;
      expect([for (final b in decision['branches'] as List) (b['condition'], b['leadsTo'])],
          unorderedEquals([('approved', 'Book flights'), ('refused', 'File an appeal')]));
      expect((o['nextActions'] as List).first['title'], 'Renew passport'); // overdue first
      expect(o['counts'], containsPair('openDecisions', 1));
      // One canvas: only what is placed there.
      final onCanvas = await ok('plan_overview', {'canvas': 'Plan'});
      expect([for (final n in onCanvas['nodes'] as List) n['id']], ['g']);
      await fails('plan_overview', {'canvas': 'Nope'});
    });

    test('overview leaves mirrored events out (count + next 48 h), includes them by date range on request, and pages', () async {
      final now = DateTime.now().toUtc();
      for (var i = 0; i < 30; i++) {
        final t = now.add(Duration(hours: 6 * i + 1));
        final e = PlanNode(id: calendarNodeId('primary', 'e$i'), kind: NodeKind.event, title: 'Event $i', source: NodeSources.calendar,
            calendarId: 'primary', eventId: 'e$i', startAt: t, endAt: t.add(const Duration(hours: 1)));
        await put(PlanCollections.nodes, e.id, e.toFields());
      }
      final o = await ok('plan_overview');
      final titles = [for (final n in o['nodes'] as List) n['title'] as String];
      expect(titles.where((t) => t.startsWith('Event')), isEmpty);
      expect(titles, contains('Book flights'));
      final events = o['events'] as Map;
      expect((events['count'], events['included']), (30, false));
      expect([for (final e in events['next48h'] as List) e['title']], [for (var i = 0; i < 8; i++) 'Event $i']); // 1 h, 7 h … 43 h
      expect(o['counts'], containsPair('calendarEvents', 30));
      expect(o.containsKey('nextCursor'), isFalse);

      // Events in a range: the third day only.
      final day3 = now.add(const Duration(hours: 48));
      final ranged = await ok('plan_overview', {
        'includeEvents': true, 'from': day3.toIso8601String(), 'to': day3.add(const Duration(hours: 24)).toIso8601String(), 'limit': 500,
      });
      final inRange = [for (final n in ranged['nodes'] as List) if (n['fromCalendar'] != null) n['title']];
      expect(inRange, [for (var i = 8; i < 12; i++) 'Event $i']);
      await fails('plan_overview', {'includeEvents': true, 'from': day3.toIso8601String(), 'to': now.toIso8601String()});

      // Pages of 2: every node once, the summaries on the first page only.
      final seen = <String>[];
      String? cursor;
      var pages = 0;
      do {
        final page = await ok('plan_overview', {'limit': 2, 'cursor': ?cursor});
        expect(page.containsKey('events'), pages == 0);
        seen.addAll([for (final n in page['nodes'] as List) n['id'] as String]);
        cursor = page['nextCursor'] as String?;
        pages++;
      } while (cursor != null);
      expect(seen, [for (final n in o['nodes'] as List) n['id']]);
      expect(pages, ((o['total'] as int) / 2).ceil());
    });

    test('taking a branch rejects the alternative and puts its scenario off the plan', () async {
      final r = await ok('plan_resolve_branch', {'linkId': 'b1', 'outcome': 'taken', 'reason': '"Visa came through!"'});
      expect([for (final c in r['changed'] as List) (c['linkId'], c['outcome'])], unorderedEquals([('b1', 'taken'), ('b2', 'rejected')]));
      expect(r['nowOffPlan'], ['File an appeal']);
      expect((await db.get('${PlanCollections.links}/b2'))!.data['outcome'], 'rejected');
      final o = await ok('plan_overview');
      final nodes = {for (final n in o['nodes'] as List) n['id']: n};
      expect(nodes['fly']['flags'], isEmpty); // no longer contingent
      expect(nodes['appeal']['flags'], ['offPlan']);
      expect(o['openDecisions'], isEmpty);
      // Back to pending: the appeal returns to the plan.
      final back = await ok('plan_resolve_branch', {'linkId': 'b2', 'outcome': 'pending', 'reason': 'undo'});
      expect(back['backOnPlan'], ['File an appeal']);
      await fails('plan_resolve_branch', {'linkId': 'd1', 'outcome': 'taken', 'reason': 'x'});
      await fails('plan_resolve_branch', {'linkId': 'b1', 'outcome': 'maybe'});
    });

    test('the agent creates, edits and deletes nodes, links and canvases; each edit is logged', () async {
      final made = await ok('plan_create_node', {'kind': 'task', 'title': 'Get travel insurance', 'parentId': 'fly', 'reason': 'needed before flying'});
      final nodeId = made['nodeId'] as String;
      expect(made['canvas'], 'Plan');
      final link = (await db.get('${PlanCollections.links}/${made['linkId']}'))!.data;
      expect((link['from'], link['to'], link['kind']), ('fly', nodeId, 'dependency')); // task → task
      // Placed on the Plan canvas (beside its parent if the parent is there, else below the rest).
      expect(await db.get('${PlanCollections.placements}/flow__$nodeId'), isNotNull);

      await fails('plan_update_node', {'id': nodeId, 'kind': 'subtask'}); // gone
      await ok('plan_update_node', {'id': nodeId, 'priority': 3, 'notes': 'compare two quotes'});
      final node = (await db.get('${PlanCollections.nodes}/$nodeId'))!.data;
      expect((node['kind'], node['priority'], node['notes'], node['title']), ('task', 3, 'compare two quotes', 'Get travel insurance'));

      // A goal does not break down into a task.
      expect((await fails('plan_create_link', {'from': 'g', 'to': nodeId, 'kind': 'breakdown'}))['error'], 'A Task goes under a Stratagem, a Deliverable or a Milestone, not under a Goal.');
      final l = await ok('plan_create_link', {'from': 'g', 'to': nodeId, 'kind': 'dependency'});
      await fails('plan_update_link', {'id': l['linkId'], 'kind': 'breakdown'});
      expect((await db.get('${PlanCollections.links}/${l['linkId']}'))!.data['kind'], 'dependency');
      await fails('plan_create_link', {'from': 'g', 'to': nodeId}); // already linked
      await ok('plan_update_link', {'id': 'b1', 'outcome': 'taken'});
      expect((await db.get('${PlanCollections.links}/b2'))!.data['outcome'], 'rejected');
      await fails('plan_update_link', {'id': 'd1', 'outcome': 'taken'}); // not a branch

      final c = await ok('plan_create_canvas', {'name': 'Berlin move', 'kind': 'flow'});
      await ok('plan_place', {'canvas': 'Berlin move', 'nodeIds': ['g', 'visa']});
      expect(await db.get('${PlanCollections.placements}/${c['canvasId']}__visa'), isNotNull);
      // Sizing a card it placed: it stays put and keeps the size when moved.
      final at = (await db.get('${PlanCollections.placements}/${c['canvasId']}__g'))!.data;
      await ok('plan_place', {'canvas': 'Berlin move', 'nodeIds': ['g'], 'w': 400, 'h': 9000});
      final sized = (await db.get('${PlanCollections.placements}/${c['canvasId']}__g'))!.data;
      expect((sized['x'], sized['y'], sized['w'], sized['h']), (at['x'], at['y'], 400, 480)); // h clamped
      await ok('plan_place', {'canvas': 'Berlin move', 'nodeIds': ['g'], 'x': 600, 'y': 0});
      expect((await db.get('${PlanCollections.placements}/${c['canvasId']}__g'))!.data['w'], 400);
      await ok('plan_update_canvas', {'canvas': 'Berlin move', 'name': 'Berlin'});
      await ok('plan_unplace', {'canvas': 'Berlin', 'nodeIds': ['visa']});
      expect(await db.get('${PlanCollections.placements}/${c['canvasId']}__visa'), isNull);
      await ok('plan_delete_canvas', {'canvas': 'Berlin'});
      expect(await db.get('${PlanCollections.placements}/${c['canvasId']}__g'), isNull);
      expect(await db.get('${PlanCollections.nodes}/g'), isNotNull); // nodes stay

      await ok('plan_delete_nodes', {'ids': [nodeId]});
      expect(await db.get('${PlanCollections.nodes}/$nodeId'), isNull);
      expect(await db.get('${PlanCollections.links}/${made['linkId']}'), isNull);
      await ok('plan_delete_links', {'ids': ['d1']});
      expect(await db.get('${PlanCollections.links}/d1'), isNull);

      final log = (await ok('plan_changes', {'limit': 50}))['list'] as List;
      expect(log.length, 13);
      expect(log.last['summary'], 'Added task "Get travel insurance"');
      expect(log.last['reason'], 'needed before flying');
      await fails('plan_create_node', {'title': 'x', 'kind': 'epic'});
      await fails('plan_create_node', {'title': 'x', 'startAt': '2026-11-20T10:00:00Z', 'endAt': '2026-11-20T09:00:00Z'});
      await fails('plan_delete_canvas', {'canvas': 'Plan'}); // the last one stays
    });

    test('reverting an edit restores it exactly; edits made since block it unless forced', () async {
      final made = await ok('plan_create_node', {'title': 'Sell the car', 'area': 'personal'});
      final id = made['nodeId'] as String;
      final del = await ok('plan_delete_nodes', {'ids': ['pack']});
      final r = await ok('plan_revert', {'changeId': del['changeId']});
      expect(r['reverted'], 'Deleted "Pack"');
      expect((await db.get('${PlanCollections.nodes}/pack'))!.data['title'], 'Pack');
      expect((await db.get('${PlanCollections.links}/d1'))!.data['from'], 'fly'); // its link is back
      await fails('plan_revert', {'changeId': del['changeId']}); // already reverted
      // The revert is itself a change that can be reverted.
      expect(((await ok('plan_changes'))['list'] as List).first['summary'], 'Reverted: Deleted "Pack"');

      // The operator edits the node afterwards: reverting its creation would lose that.
      await db.set('${PlanCollections.nodes}/$id', {'notes': 'ask Sam first'}, mask: ['notes']);
      final refused = await fails('plan_revert', {'changeId': made['changeId']});
      expect(refused['error'], contains('changed since'));
      final forced = await ok('plan_revert', {'changeId': made['changeId'], 'force': true});
      expect(forced['overwrote'], ['${PlanCollections.nodes}/$id']);
      expect(await db.get('${PlanCollections.nodes}/$id'), isNull);
      expect(await db.get('${PlanCollections.links}/${made['linkId']}'), isNull);
    });

    test('the calendar mirror: events become Event nodes, keep the operator\'s fields, drop when gone; one made for a Session is that Session', () async {
      final now = DateTime.now().toUtc();
      String at(int h) => now.add(Duration(hours: h)).toIso8601String();
      final standup = apis.addEvent('Standup', at(20), at(21));
      apis.calendars['primary']![standup['id']]!['htmlLink'] = 'https://calendar.google.com/x';
      final allDay = apis.addEvent('Offsite', at(0), at(0));
      final day = now.add(const Duration(days: 3)).toIso8601String().substring(0, 10);
      allDay['start'] = {'date': day};
      allDay['end'] = {'date': now.add(const Duration(days: 4)).toIso8601String().substring(0, 10)};
      final block = apis.addEvent('Pack (TUCSON)', at(30), at(32));
      block['colorId'] = '11';
      apis.calendarColors['primary'] = '#A2845E';
      block['extendedProperties'] = {'private': {'tucsonNode': 'pack'}};
      apis.addEvent('Hidden thing', at(5), at(6), calendarId: 'family');
      apis.hidden.add('family');

      final r = await ok('calendar_sync');
      expect((r['calendars'], r['events'], r['created'], r['linked']), (1, 3, 2, 1));
      final sid = calendarNodeId('primary', standup['id'] as String);
      var n = (await db.get('${PlanCollections.nodes}/$sid'))!.data;
      expect((n['kind'], n['title'], n['source'], n['link']), ('event', 'Standup', 'calendar', 'https://calendar.google.com/x'));
      expect(n['color'], '#a2845e'); // its calendar's colour
      final offsite = (await db.get('${PlanCollections.nodes}/${calendarNodeId('primary', allDay['id'] as String)}'))!.data;
      expect(offsite['startAt'], DateTime.parse('${day}T00:00:00+08:00').toUtc()); // local midnight
      // Made for a Session: the Session has its time and its event; no second node.
      const bid = 'pack';
      final pack = (await db.get('${PlanCollections.nodes}/pack'))!.data;
      expect((pack['kind'], pack['eventId'], pack['startAt'], pack['color']), ('session', block['id'], DateTime.parse(at(30)), '#dc2127')); // its own colour (event palette)
      expect(await db.get('${PlanCollections.nodes}/${calendarNodeId('primary', block['id'] as String)}'), isNull);

      // The operator's own fields survive; the calendar's change follows.
      await db.set('${PlanCollections.nodes}/$sid', {'notes': 'bring numbers', 'status': 'done'}, mask: ['notes', 'status']);
      apis.calendars['primary']![standup['id']]!['summary'] = 'Standup (moved)';
      expect((await ok('calendar_sync'))['updated'], 1);
      n = (await db.get('${PlanCollections.nodes}/$sid'))!.data;
      expect((n['title'], n['notes'], n['status']), ('Standup (moved)', 'bring numbers', 'done'));
      expect((await ok('calendar_sync'))['updated'], 0); // nothing changed: nothing written
      apis.calendarColors['primary'] = '#16a765'; // the operator recolours the calendar
      expect((await ok('calendar_sync'))['updated'], 2); // both events without their own colour

      // Gone from the calendar: dropped (kept for what the operator added to
      // it), or deleted when there was nothing of theirs on it.
      apis.calendars['primary']![standup['id']]!['status'] = 'cancelled';
      apis.calendars['primary']![allDay['id']]!['status'] = 'cancelled';
      final gone = await ok('calendar_sync');
      expect((gone['dropped'], gone['deleted']), (1, 1));
      expect((await db.get('${PlanCollections.nodes}/$sid'))!.data['status'], 'dropped');
      expect(await db.get('${PlanCollections.nodes}/${calendarNodeId('primary', allDay['id'] as String)}'), isNull);
      expect((await db.get(CalendarMirror.statusPath))!.data['events'], 1);

      // The agent cannot retitle, move or delete a calendar event.
      await fails('plan_update_node', {'id': bid, 'title': 'Other'});
      await fails('plan_delete_nodes', {'ids': [bid]});
      await ok('plan_update_node', {'id': bid, 'notes': 'fine to edit'});
      expect((await ok('calendar_sync'))['updated'], 0); // the mirror leaves its kind alone

      // One for a milestone is that Milestone's own; a second one for it, and
      // one for a Task, are Events, to ask about.
      await db.set('${PlanCollections.nodes}/ms', const PlanNode(id: 'ms', kind: NodeKind.milestone, title: 'Draft in').toFields());
      for (final (title, node) in [('Pack more', 'pack'), ('Write draft', 'ms'), ('For late', 'late')]) {
        apis.addEvent(title, at(50), at(51))['extendedProperties'] = {'private': {'tucsonNode': node}};
      }
      final more = await ok('calendar_sync');
      expect((more['created'], more['linked']), (2, 1));
      expect((await db.get('${PlanCollections.nodes}/ms'))!.data['startAt'], isNotNull);
      final asked = {for (final d in await db.list(PlanCollections.processing)) (d.data['reason'], ((d.data['suggestion'] as Map)['params'] as Map)['parentId'])};
      expect(asked, {('looksLikeWork', null), ('looksLikeWork', 'late')});

      // Deleted in Google: the open Session waits for a new time, itself intact.
      block['status'] = 'cancelled';
      expect((await ok('calendar_sync'))['unscheduled'], 1);
      final off = (await db.get('${PlanCollections.nodes}/pack'))!.data;
      expect((off['kind'], off['status'], off['startAt'], off['eventId'], off['notes']), ('session', 'planned', null, null, 'fine to edit'));
      expect((await db.get('${PlanCollections.processing}/pack'))!.data['reason'], 'unscheduled');
      expect((await ok('calendar_sync'))['unscheduled'], 0);
    });

    test('the calendar mirror: Google reminders, calendar defaults, a series\' TUCSON reminders, remindAt; TUCSON\'s own kept', () async {
      final now = DateTime.now().toUtc();
      String at(int h) => now.add(Duration(hours: h)).toIso8601String();
      apis.calendarDefaultReminders['primary'] = [30];
      final popup = apis.addEvent('Dentist', at(10), at(11));
      popup['reminders'] = {'useDefault': false, 'overrides': [{'method': 'popup', 'minutes': 60}, {'method': 'email', 'minutes': 1440}]};
      final dflt = apis.addEvent('Standup', at(20), at(21));
      dflt['reminders'] = {'useDefault': true};
      final weekly = apis.addEvent('Gym', at(30), at(31));
      weekly['recurringEventId'] = 'gymseries';
      await ok('calendar_sync');
      String id(Map e) => calendarNodeId('primary', e['id'] as String);
      Future<Map<String, Object?>> node(Map e) async => (await db.get('${PlanCollections.nodes}/${id(e)}'))!.data;
      var n = await node(popup);
      expect(n['googleReminders'], [60]); // popups only
      expect(n['googleDefault'], isNull);
      expect(n['remindAt'], isNull);
      n = await node(dflt);
      expect((n['googleDefault'], n['remindAt']), (true, null)); // Google's own to remind of
      expect((((await db.get(CalendarMirror.statusPath))!.data['calendarList'] as List).first as Map)['defaultReminders'], [30]);
      expect((await node(weekly))['seriesId'], 'gymseries');

      // TUCSON reminders on the series, and a default of a calendar.
      await fails('tucson_set_reminder_settings', {'calendars': {'primary': ['30m']}}); // no TUCSON user yet
      await db.set('users/u1/notifyPrefs/tucson', {'enabled': true, 'deadlines': true});
      await ok('tucson_set_reminder_settings', {'calendars': {'primary': ['30m']}});
      await ok('plan_update_node', {'id': id(weekly), 'reminders': ['2h', '10m end']});
      n = await node(weekly);
      expect(n['remindAt'], DateTime.parse(at(30)).subtract(const Duration(hours: 2))); // stamped by the MCP write
      final next = apis.addEvent('Gym', at(30 + 168), at(31 + 168));
      next['recurringEventId'] = 'gymseries';
      apis.calendars['primary']![dflt['id']]!['summary'] = 'Standup (moved)';
      await ok('calendar_sync');
      n = await node(next);
      expect(Reminder.listOf(n['reminders']).map((r) => r.short), ['2h', '10m end']); // a new occurrence takes the series'
      expect(n['remindAt'], DateTime.parse(at(30 + 168)).subtract(const Duration(hours: 2)));
      n = await node(dflt);
      expect(n['remindAt'], DateTime.parse(at(20)).subtract(const Duration(minutes: 30))); // his default for its calendar
      expect(Reminder.listOf((await node(weekly))['reminders']).map((r) => r.short), ['2h', '10m end']); // kept by the mirror

      final settings = await ok('tucson_reminder_settings');
      expect(settings['deadlines'], ['1d@09:00 due', '0d@09:00 due']);
    });

    test('the calendar mirror: an event made in the app (or moved to another calendar) comes back as the same node; calendars are listed', () async {
      final now = DateTime.now().toUtc();
      String at(int h) => now.add(Duration(hours: h)).toIso8601String();
      final e = apis.addEvent('Dentist', at(10), at(11));
      // The app made it: its node has its own id and stores the event id.
      await db.set('${PlanCollections.nodes}/app1', PlanNode(
        id: 'app1', kind: NodeKind.event, title: 'Dentist', source: NodeSources.calendar, calendarId: 'primary',
        eventId: e['id'] as String, startAt: DateTime.parse(at(10)), endAt: DateTime.parse(at(11)), notes: 'x',
      ).toFields());
      var r = await ok('calendar_sync');
      expect(r['created'], 0);
      expect(await db.get('${PlanCollections.nodes}/${calendarNodeId('primary', e['id'] as String)}'), isNull);
      expect((await db.get('${PlanCollections.nodes}/app1'))!.data['title'], 'Dentist');
      // Moved to another calendar in the app: the node says so; the mirror keeps it.
      apis.addEvent('Other', at(40), at(41), calendarId: 'work');
      final moved = apis.calendars['primary']!.remove(e['id'])!;
      apis.calendars['work']![e['id'] as String] = moved;
      await db.set('${PlanCollections.nodes}/app1', {'calendarId': 'work'}, mask: ['calendarId']);
      r = await ok('calendar_sync');
      expect((r['created'], r['deleted'], r['dropped']), (1, 0, 0)); // only "Other" is new
      expect((await db.get('${PlanCollections.nodes}/app1'))!.data['calendarId'], 'work');
      final list = ((await db.get(CalendarMirror.statusPath))!.data['calendarList'] as List).cast<Map>();
      expect(list.map((c) => (c['id'], c['primary'], c['writable'])).toSet(), {('primary', true, true), ('work', false, true)});
      expect(list.first['color'], startsWith('#'));
    });

    test('the cascade: what TUCSON adds hangs from its level above; an Event becomes work in place', () async {
      expect((await fails('plan_create_node', {'title': 'Pack boxes'}))['error'],
          allOf(contains('A Task goes under a Stratagem, a Deliverable or a Milestone'), contains('area'), contains('make it first')));
      final p = await ok('plan_create_node', {'kind': 'project', 'title': 'Flat', 'parentId': 'g'});
      final m = await ok('plan_create_node', {'kind': 'milestone', 'title': 'Moved in', 'parentId': p['nodeId']});
      expect((await fails('plan_create_node', {'title': 'Pack boxes'}))['error'], contains('milestone "Moved in" (${m['nodeId']})'));
      await fails('plan_create_node', {'title': 'Pack boxes', 'parentId': p['nodeId']}); // straight under a project
      final t = await ok('plan_create_node', {'title': 'Pack boxes', 'parentId': m['nodeId']});
      await ok('plan_create_node', {'title': 'If refused, appeal', 'parentId': 'visa'}); // a decision leads to it
      await ok('plan_create_node', {'title': 'Water plants', 'recurrence': 'daily'});

      // A weekly event that is work: this one, and the ones still to come.
      final now = DateTime.now().toUtc();
      Map<String, dynamic> weekly(int h) => apis.addEvent('Boxes', now.add(Duration(hours: h)).toIso8601String(), now.add(Duration(hours: h + 1)).toIso8601String())
        ..['recurringEventId'] = 'boxes';
      String id(Map e) => calendarNodeId('primary', e['id'] as String);
      final one = weekly(5);
      await ok('calendar_sync');
      await fails('plan_update_node', {'id': id(one), 'kind': 'session', 'parentId': p['nodeId']}); // a Session under a Project
      await ok('plan_update_node', {'id': id(one), 'kind': 'session', 'parentId': t['nodeId']});
      final two = weekly(5 + 168);
      await ok('calendar_sync');
      for (final e in [one, two]) {
        final n = (await db.get('${PlanCollections.nodes}/${id(e)}'))!.data;
        expect((n['kind'], n['eventId']), ('session', e['id']));
        final up = [for (final l in await db.list(PlanCollections.links)) if (l.data['to'] == id(e)) (l.data['from'], l.data['kind'])];
        expect(up, [(t['nodeId'], 'breakdown')]);
      }
      expect((await ok('calendar_sync'))['created'], 0);
    });

    test('Rollouts: only possible ones stay out of Google; taking one writes its events, removes what it leaves out, and rejects its alternative', () async {
      final now = DateTime.now().toUtc();
      String at(int h) => now.add(Duration(hours: h)).toIso8601String();
      final run = apis.addEvent('Run', at(30), at(31));
      await ok('calendar_sync');
      final runId = calendarNodeId('primary', run['id'] as String);

      final rain = ((await ok('rollout_create', {'name': 'Rain', 'conditions': ['it rains']}))['rollout'] as Map)['id'];
      await fails('rollout_create', {'name': 'rain', 'conditions': []});
      await ok('rollout_create', {'name': 'Dry', 'conditions': ['it is dry'], 'alternativeTo': 'Rain'});
      final gym = await ok('plan_create_node', {'kind': 'event', 'title': 'Gym', 'startAt': at(30), 'endAt': at(32), 'rollouts': ['Rain'], 'calendarId': 'primary'});
      final swim = await ok('plan_create_node', {'kind': 'event', 'title': 'Swim', 'startAt': at(33), 'endAt': at(34), 'rollouts': ['dry'], 'calendarId': 'primary'});
      await fails('plan_create_node', {'kind': 'event', 'title': 'x', 'rollouts': ['Snow']});
      final edited = await ok('rollout_update', {'rollout': 'Rain', 'leaveOut': [runId]});
      expect(edited['calendar'], isNull); // nothing is decided yet
      expect(apis.calendars['primary']!.values.map((e) => e['summary']), ['Run']);

      var r = ((await ok('rollout_list'))['rollouts'] as List).cast<Map>();
      expect(r.map((x) => (x['name'], x['status'], (x['nodes'] as List).length, (x['leavesOut'] as List).length)), [('Rain', 'possible', 1, 1), ('Dry', 'possible', 1, 0)]);
      expect(r.first['alternatives'], ['Dry']);
      expect(((await ok('plan_overview'))['nodes'] as List).cast<Map>().where((n) => (n['flags'] as List).contains('possible')).map((n) => n['title']).toSet(), {'Gym', 'Swim'});

      final taken = await ok('rollout_resolve', {'rollout': 'Rain', 'status': 'taken', 'reason': 'forecast'});
      expect((taken['calendar'] as Map)['added'], ['Gym']);
      expect((taken['calendar'] as Map)['removed'], ['Run']);
      Iterable<Object?> live() => apis.calendars['primary']!.values.where((e) => e['status'] != 'cancelled').map((e) => e['summary']);
      expect(live(), ['Gym']);
      Future<Map<String, Object?>> node(Object? id) async => (await db.get('${PlanCollections.nodes}/$id'))!.data;
      expect((await node(gym['nodeId']))['eventId'], isNotNull);
      expect((await node(runId))['eventId'], isNull);
      expect((await node(runId))['startAt'], isNotNull); // it may still come back
      expect((await db.get('${PlanCollections.rollouts}/$rain'))!.data['status'], 'taken');
      expect((await ok('calendar_sync'))['created'], 0); // held by its node, not mirrored twice

      // Open again: back as it was.
      await ok('rollout_resolve', {'rollout': 'Rain', 'status': 'possible'});
      expect(live(), ['Run']);
      expect((await node(gym['nodeId']))['eventId'], isNull);
      r = ((await ok('rollout_list'))['rollouts'] as List).cast<Map>();
      expect(r.last['status'], 'rejected'); // his to reopen

      // Into a Rollout, then back to Default.
      await ok('plan_update_node', {'id': swim['nodeId'], 'rollouts': <String>[]});
      expect(live().toSet(), {'Run', 'Swim'});
      await ok('rollout_delete', {'rollout': 'Rain'});
      expect(await db.get('${PlanCollections.nodes}/${gym['nodeId']}'), isNull);
    });

    test('Processing: the audit and TUCSON\'s questions in one list; an answer is not asked again', () async {
      final first = await ok('processing_list');
      List<Map> entries(Map r) => (r['entries'] as List).cast<Map>();
      Iterable<(Object?, Object?)> brief(Map r) => entries(r).map((e) => (e['reason'], ((e['nodes'] as List).first as Map)['id']));
      expect(brief(first).toSet(), {('noParent', 'pack'), ('noParent', 'late'), ('wrongLevel', 'visa'), ('noChildren', 'appeal'), ('noChildren', 'fly')});

      await fails('processing_add', {'nodeIds': ['late'], 'reason': 'nope'});
      await fails('processing_add', {'nodeIds': ['late'], 'suggestion': {'action': 'explode', 'text': 'x'}});
      await ok('processing_add', {'nodeIds': ['late'], 'reason': 'doesNotAddUp', 'detail': 'due before the visa', 'suggestion': {'action': 'breakdown', 'text': 'Split it'}, 'why': 'late'});
      final item = (await db.get('${PlanCollections.processing}/late'))!.data;
      expect((item['by'], item['detail'], (item['suggestion'] as Map)['action']), ('tucson', 'due before the visa', 'breakdown'));

      await ok('processing_answer', {'nodeIds': ['pack'], 'answer': 'done', 'note': 'It stands alone'});
      await ok('processing_answer', {'nodeIds': ['visa'], 'answer': 'snooze', 'until': DateTime.now().add(const Duration(days: 2)).toUtc().toIso8601String()});
      final l = await ok('processing_list', {'snoozed': true});
      expect(brief(l).map((e) => e.$2), isNot(anyOf(contains('pack'), contains('visa'))));
      expect(((l['snoozed'] as List).single as Map)['id'], 'visa');
      expect((await fails('processing_add', {'nodeIds': ['pack'], 'reason': 'noParent'}))['error'], contains('It stands alone'));
      await fails('processing_answer', {'nodeIds': ['pack'], 'answer': 'done'}); // not on it
    });

    test('reconcile: pairs become one, the second Google event goes; doubts are asked once; both undo; guests are never touched', () async {
      final now = DateTime.now().toUtc();
      final base = DateTime.utc(now.year, now.month, now.day, now.hour).add(const Duration(days: 1));
      DateTime at(int h) => base.add(Duration(hours: h));
      Map<String, dynamic> google(String title, int from, int to) => apis.addEvent(title, at(from).toIso8601String(), at(to).toIso8601String());
      Future<void> put(PlanNode n) => db.set('${PlanCollections.nodes}/${n.id}', n.toFields());
      Future<Map<String, Object?>?> node(String id) async => (await db.get('${PlanCollections.nodes}/$id'))?.data;
      PlanNode mirrored(Map<String, dynamic> e, {String notes = ''}) => PlanNode(
        id: calendarNodeId('primary', e['id'] as String), kind: NodeKind.event, title: e['summary'] as String, notes: notes,
        startAt: DateTime.parse((e['start'] as Map)['dateTime'] as String), endAt: DateTime.parse((e['end'] as Map)['dateTime'] as String),
        source: NodeSources.calendar, calendarId: 'primary', eventId: e['id'] as String);

      // Before one object was one node: a Session and the Event beside it.
      final e1 = google('Draft intro', 1, 2);
      await put(mirrored(e1, notes: 'quiet room'));
      await put(PlanNode(id: 'ses', kind: NodeKind.session, title: 'Draft intro', scheduledEventId: e1['id'] as String));
      await db.set('${PlanCollections.links}/gcal_link_${mirrored(e1).id}', PlanLink(id: '', from: 'ses', to: mirrored(e1).id, kind: LinkKind.breakdown).toFields());
      // The same dinner twice in Google.
      final e2 = google('Dinner with Ann', 5, 6), e3 = google('Dinner with Ann', 5, 6);
      e3['description'] = 'Table for four';
      await put(mirrored(e2, notes: 'bring the book'));
      await put(mirrored(e3));
      // The same, but with a guest.
      final e4 = google('Budget review', 9, 10), e5 = google('Budget review', 9, 10);
      for (final e in [e4, e5]) {
        e['attendees'] = [{'email': 'a@example.com'}];
        await put(mirrored(e));
      }
      // Perhaps the same.
      await put(mirrored(google('Weekly budget planning', 14, 15)));
      await put(PlanNode(id: 'maybe', kind: NodeKind.event, title: 'Budget planning', startAt: at(14), endAt: at(16)));

      final dry = await ok('calendar_reconcile');
      expect(((dry['merged'] as List).length, (dry['toAsk'] as List).length), (2, 2));
      expect(await node(mirrored(e1).id), isNotNull);
      expect(apis.calendars['primary']![e3['id']]!['status'], 'confirmed'); // nothing written

      expect(await Reconcile(db, PlanStore(db), Schedule(calendar, db), calendar).afterSync(changed: true), isNull); // not before a run by hand
      final done = await ok('calendar_reconcile', {'apply': true});
      expect((done['merged'] as List), hasLength(2));
      final ses = (await node('ses'))!;
      expect((ses['kind'], ses['eventId'], ses['startAt'], ses['notes'], ses['scheduledEventId']), ('session', e1['id'], at(1), 'quiet room', null));
      expect(await node(mirrored(e1).id), isNull);
      expect(apis.calendars['primary']![e1['id']]!['status'], 'confirmed'); // its one event stays
      expect(apis.calendars['primary']![e3['id']]!['status'], 'cancelled');
      expect((await node(mirrored(e2).id))!['notes'], allOf(contains('bring the book'), contains('Table for four')));
      expect([for (final e in [e4, e5]) apis.calendars['primary']![e['id']]!['status']], ['confirmed', 'confirmed']);
      final items = [for (final d in await db.list(PlanCollections.processing)) d.data];
      expect(items.map((i) => i['reason']), ['duplicate', 'duplicate']);

      // Again: nothing to do, nothing asked twice, and the mirror agrees.
      final again = await ok('calendar_reconcile', {'apply': true});
      expect([again['merged'], again['toAsk'], again['planChanges']], [isEmpty, isEmpty, null]);
      final sync = await ok('calendar_sync');
      expect((sync['created'], sync['dropped'], sync['deleted']), (0, 0, 0));
      expect(await Reconcile(db, PlanStore(db), Schedule(calendar, db), calendar).afterSync(changed: true), isNotNull);

      // Undone exactly, in the plan and in Google.
      await ok('calendar_rollback', {'versionId': (done['calendarVersions'] as List).single, 'reason': 'test'});
      expect(apis.calendars['primary']![e3['id']]!['status'], 'confirmed');
      await ok('plan_revert', {'changeId': (done['planChanges'] as List).single, 'force': true});
      expect(((await node(mirrored(e1).id))!['notes'], (await node('ses'))!['scheduledEventId']), ('quiet room', e1['id']));
    });

    test('an edit made while a change was worked out is not overwritten', () async {
      final store = PlanStore(db);
      final base = await store.load();
      final n = base.nodes['pack']!;
      final change = PlanEdits(base, store.newId).updateNodes([n.copyWith(notes: 'mine')]);
      await db.set('${PlanCollections.nodes}/pack', {'notes': 'his'}, mask: ['notes']);
      await expectLater(store.apply(change, base: base, summary: 'x'), throwsA(isA<PreconditionFailed>()));
      expect((await db.get('${PlanCollections.nodes}/pack'))!.data['notes'], 'his');
      expect(await store.apply(change, base: await store.load(), summary: 'x'), isNotNull);
    });

    test('the Standing Order: frontload a Task (Sessions, context) atomically; uso_get shows threads, never Sessions; pin, reorder, merge', () async {
      for (final n in [
        const PlanNode(id: 'proj', kind: NodeKind.project, title: 'Relocation', priority: 3),
        const PlanNode(id: 'ms', kind: NodeKind.milestone, title: 'Moved'),
        const PlanNode(id: 'del', kind: NodeKind.deliverable, title: 'Flat signed'),
        const PlanNode(id: 'boxes', kind: NodeKind.task, title: 'Fill boxes'),
      ]) {
        await put(PlanCollections.nodes, n.id, n.toFields());
      }
      for (final (a, b) in [('proj', 'ms'), ('ms', 'del'), ('del', 'fly'), ('ms', 'boxes')]) {
        await put(PlanCollections.links, '$a-$b', PlanLink(id: '$a-$b', from: a, to: b, kind: LinkKind.breakdown).toFields());
      }
      final r = await ok('plan_frontload', {
        'reason': 'USO changed',
        'items': [
          {
            'taskId': 'fly',
            'objectives': 'Tickets booked, refundable',
            'estMinutes': 60,
            'context': {'block': 'admin', 'energyTier': 3, 'resources': ['Skyscanner']},
            'sessions': [
              {'title': 'Book flights + boxes list', 'estMinutes': 90, 'tasks': ['boxes'], 'context': {'block': 'admin', 'minBlockMinutes': 60}},
            ],
          },
        ],
      });
      final made = ((r['created'] as Map)['fly'] as List).cast<String>();
      expect(made, hasLength(1));
      final session = PlanNode.fromFields(made[0], (await db.get('${PlanCollections.nodes}/${made[0]}'))!.data);
      expect((session.kind, session.startAt, session.estMinutes, session.context!.minBlockMinutes), (NodeKind.session, null, 90, 60));
      final links = [for (final d in await db.list(PlanCollections.links)) d.data];
      expect(links.where((l) => l['to'] == made[0]).map((l) => l['from']).toSet(), {'fly', 'boxes'});
      final fly = (await db.get('${PlanCollections.nodes}/fly'))!.data;
      expect((fly['objectives'], (fly['context'] as Map)['block']), ('Tickets booked, refundable', 'admin'));
      // One logged change; it reverts as one.
      expect(((await ok('plan_changes'))['list'] as List).first['summary'], 'Frontloaded "Book flights"');
      await fails('plan_frontload', {'items': [{'taskId': 'fly', 'sessions': [{'title': 'No estimate'}]}]});
      // The other Task's: 3 h, so two of them; none has a time, all wait for one.
      await ok('plan_update_node', {'id': 'late', 'area': 'home', 'estMinutes': 180});
      await ok('plan_add_sessions', {'taskIds': ['late']});
      final queue = [for (final e in (await ok('schedule_queue'))['list'] as List) (e as Map)['title']];
      expect(queue, hasLength(3));

      var uso = await ok('uso_get');
      Map threadOf(String id) => (uso['threads'] as List).cast<Map>().firstWhere((t) => t['id'] == id);
      final proj = threadOf('project:proj');
      expect([for (final i in proj['items'] as List) (i['kind'], i['title'], [for (final t in i['tasks'] as List? ?? const []) t['title']].join())],
          unorderedEquals([('deliverable', 'Flat signed', 'Book flights'), ('task', 'Fill boxes', '')]));
      expect(jsonEncode(uso), isNot(contains('"session"')));
      expect(threadOf('area:home')['name'], 'Home');
      await ok('uso_threads', {'threads': [{'name': 'Moving', 'members': ['project:proj', 'area:home']}]});
      uso = await ok('uso_get');
      expect(((uso['threads'] as List).first as Map)['name'], 'Moving');
      expect([for (final i in (uso['threads'] as List).first['items'] as List) i['title']], contains('Renew passport'));
      await fails('uso_threads', {'threads': [{'members': ['proj']}]});
      await ok('uso_threads', {'threads': <Object?>[]});

      await ok('uso_reorder', {'ids': ['boxes', 'del']});
      expect((await db.get('${PlanCollections.nodes}/del'))!.data['sequence'], 2);
      await ok('uso_pin', {'ids': ['late', 'appeal']});
      await ok('uso_reorder', {'ids': ['appeal', 'late'], 'pinboard': true});
      uso = await ok('uso_get');
      expect([for (final i in uso['pinboard'] as List) i['id']], ['appeal', 'late']);
      await ok('uso_unpin', {'ids': ['late']});
      await fails('uso_reorder', {'ids': ['late'], 'pinboard': true}); // not pinned
      await ok('plan_update_node', {'id': 'late', 'recurrence': 'FREQ=WEEKLY;BYDAY=MO', 'area': 'Admin'});
      uso = await ok('uso_get');
      expect([for (final i in uso['recurring'] as List) i['id']], ['late']);
      await fails('plan_update_node', {'id': 'late', 'recurrence': 'every monday'});
      await ok('plan_update_node', {'id': 'late', 'clear': ['recurrence']});
      expect((await db.get('${PlanCollections.nodes}/late'))!.data.containsKey('recurrence'), isFalse);
    });

    test('a Task gets no time by any tool, whatever kind it was or becomes', () async {
      const time = {'startAt': '2026-11-20T10:00:00+08:00', 'endAt': '2026-11-20T11:00:00+08:00'};
      Future<void> no(String tool, Map<String, Object?> args) async => expect('${(await fails(tool, args))['error']}', contains('Session'), reason: '$tool $args');
      await no('plan_create_node', {'title': 'x', 'area': 'admin', ...time});
      await no('plan_update_node', {'id': 'late', ...time});
      await no('plan_update_node', {'id': 'late', 'startAt': time['startAt']});
      await no('calendar_propose', {'summary': 's', 'reason': 'r', 'changes': [
        {'action': 'plan_update', 'nodeId': 'late', 'node': time},
      ]});
      await no('calendar_propose', {'summary': 's', 'reason': 'r', 'changes': [
        {'action': 'create', 'event': {'summary': 'x', 'start': {'dateTime': time['startAt']}, 'end': {'dateTime': time['endAt']}, 'extendedProperties': {'private': {'tucsonNode': 'late'}}}},
      ]});
      await fails('processing_add', {'nodeIds': ['late'], 'suggestion': {'action': 'schedule', 'text': 'x', 'params': time}});
      // A Session with a time does not become one either.
      await call('plan_update_node', {'id': 'pack', 'kind': 'task', 'area': 'admin'});
      final pack = (await db.get('${PlanCollections.nodes}/pack'))!.data;
      expect((pack['kind'], pack['startAt'] != null), ('session', true));
      // An event of Google's that names one stays an Event; the Task is untouched.
      final soon = DateTime.now().toUtc().add(const Duration(hours: 5));
      apis.addEvent('For it', soon.toIso8601String(), soon.add(const Duration(hours: 1)).toIso8601String())['extendedProperties'] = {'private': {'tucsonNode': 'late'}};
      await ok('calendar_sync');
      final late = (await db.get('${PlanCollections.nodes}/late'))!.data;
      expect((late['kind'], late['startAt'], late['eventId']), ('task', null, null));
      // And when somebody wrote one all the same, nothing builds on it.
      await db.set('${PlanCollections.nodes}/late', {'startAt': soon}, mask: ['startAt']);
      expect(jsonEncode(await ok('schedule_queue')), isNot(contains('"late"')));
    });

    test('an outcome: said by him or by Ironforge; done closes the Session; what is no Session has none', () async {
      await ok('plan_update_node', {'id': 'pack', 'outcome': {'result': 'done', 'text': 'All packed', 'refs': ['soc:abc']}});
      final n = PlanNode.fromFields('pack', (await db.get('${PlanCollections.nodes}/pack'))!.data);
      expect((n.status, n.outcome!.result, n.outcome!.text, n.outcome!.asked), (NodeStatus.done, OutcomeResult.done, 'All packed', true)); // the agent's own words are no news to it
      await fails('plan_update_node', {'id': 'late', 'outcome': {'result': 'done'}});
      await fails('plan_update_node', {'id': 'pack', 'outcome': {'result': 'great'}});
    });

    test('schedule_sessions: Sessions into their contexts around the rota, committed and linked; again changes nothing', () async {
      // Today (Singapore) is a shift; tomorrow is off-shift day 1.
      final sg = DateTime.now().toUtc().add(const Duration(hours: 8));
      String day(int plus) {
        final d = DateTime.utc(sg.year, sg.month, sg.day).add(Duration(days: plus));
        return '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
      }
      final shift = apis.addEvent('Shift', '', '');
      shift['start'] = {'date': day(0)};
      shift['end'] = {'date': day(1)};
      apis.addEvent('Dinner', '${day(1)}T18:00:00+08:00', '${day(1)}T19:00:00+08:00');
      await put(PlanCollections.nodes, 'proj', const PlanNode(id: 'proj', kind: NodeKind.project, title: 'Thesis', priority: 3).toFields());
      await put(PlanCollections.nodes, 'write', const PlanNode(id: 'write', kind: NodeKind.task, title: 'Write').toFields());
      await put(PlanCollections.links, 'pw', const PlanLink(id: 'pw', from: 'proj', to: 'write', kind: LinkKind.breakdown).toFields());
      for (final (id, est) in [('s1', 90), ('s2', 60)]) {
        await put(PlanCollections.nodes, id, PlanNode(id: id, kind: NodeKind.session, title: 'Draft $id', estMinutes: est,
            objectives: 'Section $id', context: const WorkContext(block: 'peak'), createdAt: DateTime.utc(2026, 1, id == 's1' ? 1 : 2)).toFields());
        await put(PlanCollections.links, 'p$id', PlanLink(id: 'p$id', from: 'write', to: id, kind: LinkKind.breakdown).toFields());
      }
      await put(PlanCollections.links, 'dep', const PlanLink(id: 'dep', from: 's1', to: 's2', kind: LinkKind.dependency).toFields());
      await ok('calendar_sync');

      expect((await fails('schedule_sessions'))['error'], contains('No contexts'));
      await fails('context_save', {'reason': 'x', 'name': 'peak', 'rules': [{'type': 'window', 'start': '18:00'}]});
      await fails('context_save', {'reason': 'x', 'name': 'peak', 'tier': 7});
      await ok('context_save', {
        'reason': 'doctrine §4',
        'name': 'peak', 'tier': 1,
        'rules': [{'type': 'window', 'days': ['off1', 'off2'], 'start': '18:00', 'end': '22:30'}],
      });
      await ok('context_settings', {'reason': 'doctrine §5', 'offDay1Start': '11:00', 'bufferMinutes': 10, 'areaCalendars': {'project': 'primary'}});
      await fails('context_save', {'reason': 'x', 'name': 'Peak'}); // there is one already
      // One more, that changes others; what they come to; then gone.
      await ok('context_save', {'reason': 'he works better after it', 'name': 'after dinner', 'tierDelta': 1, 'rules': [{'type': 'event', 'match': 'dinner', 'toMinutes': 60}]});
      var seen = await ok('context_list', {'from': '${day(1)}T18:00:00+08:00', 'to': '${day(1)}T23:00:00+08:00'});
      expect([for (final c in seen['contexts'] as List) (c['name'], c['by'])], unorderedEquals([('peak', 'tucson'), ('after dinner', 'tucson')]));
      expect([for (final x in seen['segments'] as List) x['energy']], [1, 2, 1]);
      await ok('context_delete', {'context': 'after dinner', 'reason': 'wrong'});
      seen = await ok('context_list', {'from': '${day(1)}T18:00:00+08:00', 'to': '${day(1)}T23:00:00+08:00'});
      expect((seen['segments'] as List).single['context'], 'peak');

      // Proposed only: nothing written.
      final proposed = await ok('schedule_sessions', {'days': 5, 'dryRun': true});
      final placed = proposed['placed'] as List;
      expect([for (final p in placed) (p['sessionId'], p['start'])],
          [('s1', '${day(1)}T19:10:00+08:00'), ('s2', '${day(1)}T20:50:00+08:00')]); // after dinner + 10; s2 after s1
      expect(((proposed['days'] as Map)[day(0)], (proposed['days'] as Map)[day(1)]), ('shift', 'off1'));
      expect(apis.calendars['primary']!.values.where((e) => e['summary'] == 'Draft s1'), isEmpty);

      final done = await ok('schedule_sessions', {'days': 5});
      expect((done['proposal'] as Map)['status'], 'applied');
      final made = apis.calendars['primary']!.values.where((e) => '${e['summary']}'.startsWith('Draft')).toList();
      expect(made, hasLength(2));
      expect(made.first['extendedProperties']['private']['tucsonNode'], 's1');
      expect(made.first['description'], 'Section s1');
      final s1 = (await db.get('${PlanCollections.nodes}/s1'))!.data;
      // One object: the Session has the time and the event; no Event beside it.
      expect((s1['kind'], s1['eventId'], s1['startAt']), ('session', made.first['id'], DateTime.parse('${day(1)}T19:10:00+08:00').toUtc()));
      expect([for (final d in await db.list(PlanCollections.nodes)) d.data['title']].where((t) => t == 'Draft s1'), hasLength(1));

      final again = await ok('schedule_sessions', {'days': 5});
      expect(again['placed'], isEmpty);
      expect((again['kept'], again['proposal']), (3, null));
      expect(apis.calendars['primary']!.values.where((e) => '${e['summary']}'.startsWith('Draft')), hasLength(2));
    });

    test('updating a node: done unblocks its dependants; times are validated', () async {
      await ok('plan_update_node', {'id': 'fly', 'status': 'done'});
      final next = (await ok('plan_next_actions'))['list'] as List;
      expect(next.map((n) => n['title']), contains('Pack'));
      final moved = await ok('plan_update_node', {'id': 'pack', 'startAt': '2026-11-20T10:00:00+08:00', 'endAt': '2026-11-20T12:30:00+08:00'});
      expect(moved['startAt'], '2026-11-20T02:00:00.000Z');
      final stored = (await db.get('${PlanCollections.nodes}/pack'))!.data;
      expect(stored['title'], 'Pack'); // other fields kept
      expect(stored['endAt'], DateTime.utc(2026, 11, 20, 4, 30));
      await ok('plan_update_node', {'id': 'pack', 'clear': ['startAt', 'endAt']});
      expect((await db.get('${PlanCollections.nodes}/pack'))!.data['startAt'], isNull);
      await fails('plan_update_node', {'id': 'pack', 'endAt': '2026-11-20T12:30:00+08:00'}); // an end needs a start
      await fails('plan_update_node', {'id': 'fly', 'status': 'finished'});
      await fails('plan_update_node', {'id': 'nope', 'status': 'done'});
    });
  });
}
