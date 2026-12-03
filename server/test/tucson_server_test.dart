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

  setUpAll(() async => emulator = await FirestoreEmulator.start());
  tearDownAll(() => emulator.stop());

  Future<void> connect(Map<String, String> creds) async {
    secret = MemoryCredentials(creds);
    final credentials = Credentials(secret);
    final pipe = StreamChannelController<String>();
    TucsonServer(
      pipe.foreign,
      calendar: CalendarApi(credentials, apiBase: apis.calendarBase, tokenEndpoint: apis.tokenEndpoint),
      notion: NotionApi(credentials, apiBase: apis.notionBase),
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

  setUp(() async {
    env.clear();
    apis = await FakeApis.start();
    db = Firestore(emulator.client());
    await connect({
      CredentialKeys.calendarClientId: 'client',
      CredentialKeys.calendarClientSecret: 'shh',
      CredentialKeys.calendarRefreshToken: 'refresh-1',
      CredentialKeys.notionClientId: 'notion-client',
      CredentialKeys.notionClientSecret: 'notion-secret',
      CredentialKeys.notionWorkspaces: jsonEncode({
        'wsA': NotionWorkspace(id: 'wsA', name: 'Mission Control', accessToken: 'acc-wsA-0',
            refreshToken: 'ref-wsA-0', root: root).toJson(),
        'wsB': NotionWorkspace(id: 'wsB', name: 'Uni', accessToken: 'acc-wsB-0', refreshToken: 'ref-wsB-0').toJson(),
      }),
    });
    apis.notionTokens.addAll({'acc-wsA-0': 'wsA', 'acc-wsB-0': 'wsB'});
    apis.notionRefresh.addAll({'ref-wsA-0': 'wsA', 'ref-wsB-0': 'wsB'});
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

    test('propose writes nothing; commit applies all and records a version', () async {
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

      final again = await fails('calendar_commit', {'proposalId': p['proposalId'], 'approval': 'yes'});
      expect(again['error'], contains('committed, not pending'));

      final versions = await ok('calendar_versions');
      final v = (versions['list'] as List).single as Map;
      expect(v['versionId'], c['versionId']);
      expect(v['trigger'], 'gym moved to 8pm tonight');
    });

    test('Full Permissions Granted: committed without an approval, recorded as the grant', () async {
      final gym = apis.addEvent('Gym', '2026-11-06T18:00:00+08:00', '2026-11-06T19:30:00+08:00');
      final p = await ok('calendar_propose', {
        'summary': 's', 'reason': 'r',
        'changes': [{'action': 'delete', 'eventId': gym['id']}],
      });
      expect((await fails('calendar_commit', {'proposalId': p['proposalId']}))['error'], contains('does not have Full Permissions'));
      final turn = await db.add('messages', {'threadId': 'fp', 'status': 'running', 'grant': 'full'});
      env[FullPermissions.variable] = turn.id;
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

  group('notion', () {
    setUp(() {
      apis.addNotionPage(root, 'TUCSON');
      apis.addNotionPage('aaaa', 'Sauron Blueprint', parentPage: root);
      apis.addNotionDatabase('dbdb', 'Session Log', parentPage: root);
      apis.addNotionPage('ssss', 'Standing Order', parentPage: 'outside');
      apis.addNotionPage('outside', 'Mission Control');
      apis.notionChildren['ssss'] = [
        {'id': 'b1', 'type': 'heading_2', 'heading_2': {'rich_text': [{'plain_text': 'Standing Order'}]}},
        {'id': 'b2', 'type': 'numbered_list_item', 'numbered_list_item': {'rich_text': [{'plain_text': 'Letterpress'}]}},
      ];
    });

    test('reads shared pages with content and writability', () async {
      final hits = (await ok('notion_search', {'query': 'standing'}))['list'] as List;
      expect(hits.single['title'], 'Standing Order');
      final page = await ok('notion_read', {'id': 'ssss'});
      expect(page['content'], '## Standing Order\n1. Letterpress');
      expect(page['writable'], isFalse);
      final dbInfo = await ok('notion_read', {'id': 'dbdb'});
      expect(dbInfo['type'], 'database');
    });

    test('reads table rows, even in a table nested deep in toggles', () async {
      Map<String, dynamic> text(String t) => {'plain_text': t};
      Map<String, dynamic> row(String id, String a, String b) => {
            'id': id,
            'type': 'table_row',
            'table_row': {
              'cells': [
                [text(a)],
                [text(b)],
              ],
            },
          };
      apis.notionChildren['ssss'] = [
        {'id': 't1', 'type': 'toggle', 'has_children': true, 'toggle': {'rich_text': [text('Orders')]}},
      ];
      apis.notionChildren['t1'] = [
        {'id': 't2', 'type': 'toggle', 'has_children': true, 'toggle': {'rich_text': [text('Current')]}},
      ];
      apis.notionChildren['t2'] = [
        {'id': 'tb', 'type': 'table', 'has_children': true, 'table': {'table_width': 2}},
      ];
      apis.notionChildren['tb'] = [row('r1', 'Rank', 'Project'), row('r2', '1', 'Letterpress')];
      final page = await ok('notion_read', {'id': 'ssss'});
      expect(page['content'], 'Orders\n  Current\n    [table]\n      | Rank | Project |\n      | 1 | Letterpress |');
    });

    test('writes beneath the root; refuses everywhere else', () async {
      final created = await ok('notion_create_page', {
        'parentId': 'dbdb', 'title': '06/11 session', 'content': '# Summary\n- moved gym',
      });
      expect(apis.notion[created['id']]!['properties']['Name'], isNotNull);
      final rows = (await ok('notion_query_database', {'databaseId': 'dbdb'}))['list'] as List;
      expect(rows.single['Name'], '06/11 session');
      await ok('notion_append', {'pageId': 'aaaa', 'content': 'note'});
      expect(apis.notionChildren['aaaa'], hasLength(1));

      final refused = await fails('notion_append', {'pageId': 'ssss', 'content': 'x'});
      expect(refused['error'], contains('Refused'));
      expect(apis.notionChildren['ssss'], hasLength(2));
      await fails('notion_create_page', {'parentId': 'outside', 'title': 'x'});
      await fails('notion_update_properties', {'pageId': 'ssss', 'properties': {}});
    });

    test('spans workspaces; a workspace without a write root is read-only', () async {
      apis.addNotionPage('uuuu', 'Uni timetable', ws: 'wsB');
      final ws = (await ok('notion_workspaces'))['list'] as List;
      expect({for (final w in ws) w['name']: w['writeRoot']}, {'Mission Control': root, 'Uni': null});
      final hits = (await ok('notion_search', {'query': ''}))['list'] as List;
      expect(hits.map((h) => h['workspace']).toSet(), {'Mission Control', 'Uni'});
      final onlyUni = (await ok('notion_search', {'query': '', 'workspace': 'uni'}))['list'] as List;
      expect(onlyUni.single['title'], 'Uni timetable');
      final page = await ok('notion_read', {'id': 'uuuu'});
      expect(page['workspace'], 'Uni');
      final refused = await fails('notion_append', {'pageId': 'uuuu', 'content': 'x'});
      expect(refused['error'], contains('read-only'));
    });

    test('an expired token is refreshed once, and the rotated refresh token is stored', () async {
      apis.notionTokens.remove('acc-wsA-0'); // Notion expired it.
      await ok('notion_read', {'id': 'aaaa'});
      expect(apis.notionRefreshes, 1);
      final stored = (jsonDecode(secret.values[CredentialKeys.notionWorkspaces]!) as Map)['wsA'] as Map;
      expect(stored['refreshToken'], 'ref-wsA-1');
      expect(stored['accessToken'], 'acc-wsA-1');
      // Concurrent calls after another expiry still redeem only once.
      apis.notionTokens.remove('acc-wsA-1');
      await Future.wait([for (var i = 0; i < 3; i++) ok('notion_read', {'id': 'aaaa'})]);
      expect(apis.notionRefreshes, 2);
      expect(apis.notionRevoked, isFalse);
    });

    test('says plainly when Notion is not connected', () async {
      await server.shutdown();
      await connect({});
      final r = await fails('notion_search', {'query': 'x'});
      expect(r['error'], contains('Notion is not connected'));
      expect((await fails('notion_workspaces'))['error'], contains('login-notion'));
    });
  });

  group('plan', () {
    // The app writes these; the agent reads and resolves them.
    Future<void> put(String collection, String id, Map<String, Object?> fields) =>
        db.set('$collection/$id', fields);

    setUp(() async {
      for (final c in [PlanCollections.nodes, PlanCollections.links, PlanCollections.canvases, PlanCollections.placements]) {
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
        PlanNode(id: 'pack', kind: NodeKind.task, title: 'Pack', startAt: t, endAt: t.add(const Duration(hours: 2))),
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

      await ok('plan_update_node', {'id': nodeId, 'kind': 'subtask', 'priority': 3, 'notes': 'compare two quotes'});
      final node = (await db.get('${PlanCollections.nodes}/$nodeId'))!.data;
      expect((node['kind'], node['priority'], node['notes'], node['title']), ('subtask', 3, 'compare two quotes', 'Get travel insurance'));

      final l = await ok('plan_create_link', {'from': 'g', 'to': nodeId, 'kind': 'breakdown'});
      await ok('plan_update_link', {'id': l['linkId'], 'kind': 'dependency'});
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
      expect(log.length, 14);
      expect(log.last['summary'], 'Added task "Get travel insurance"');
      expect(log.last['reason'], 'needed before flying');
      await fails('plan_create_node', {'title': 'x', 'kind': 'epic'});
      await fails('plan_create_node', {'title': 'x', 'startAt': '2026-11-20T10:00:00Z', 'endAt': '2026-11-20T09:00:00Z'});
      await fails('plan_delete_canvas', {'canvas': 'Plan'}); // the last one stays
    });

    test('reverting an edit restores it exactly; edits made since block it unless forced', () async {
      final made = await ok('plan_create_node', {'title': 'Sell the car', 'parentId': 'g'});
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

    test('the calendar mirror: events become Event nodes, keep the operator\'s fields, drop when gone, link to their node', () async {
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
      expect((r['calendars'], r['events'], r['created'], r['linked']), (1, 3, 3, 1));
      final sid = calendarNodeId('primary', standup['id'] as String);
      var n = (await db.get('${PlanCollections.nodes}/$sid'))!.data;
      expect((n['kind'], n['title'], n['source'], n['link']), ('event', 'Standup', 'calendar', 'https://calendar.google.com/x'));
      expect(n['color'], '#a2845e'); // its calendar's colour
      expect((await db.get('${PlanCollections.nodes}/${calendarNodeId('primary', block['id'] as String)}'))!.data['color'],
          '#dc2127'); // its own colour (event palette)
      final offsite = (await db.get('${PlanCollections.nodes}/${calendarNodeId('primary', allDay['id'] as String)}'))!.data;
      expect(offsite['startAt'], DateTime.parse('${day}T00:00:00+08:00').toUtc()); // local midnight
      final bid = calendarNodeId('primary', block['id'] as String);
      expect((await db.get('${PlanCollections.links}/gcal_link_$bid'))!.data['from'], 'pack');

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

    test('the USO: frontload a task (subtasks, Sessions, context) atomically; uso_get lists it; pin, reorder', () async {
      await put(PlanCollections.nodes, 'proj', const PlanNode(id: 'proj', kind: NodeKind.project, title: 'Relocation', priority: 3).toFields());
      await put(PlanCollections.links, 'k2', const PlanLink(id: 'k2', from: 'proj', to: 'fly', kind: LinkKind.breakdown).toFields());
      await put(PlanCollections.links, 'k3', const PlanLink(id: 'k3', from: 'proj', to: 'pack', kind: LinkKind.breakdown).toFields());
      final r = await ok('plan_frontload', {
        'reason': 'USO changed',
        'items': [
          {
            'taskId': 'fly',
            'objectives': 'Tickets booked, refundable',
            'estMinutes': 60,
            'context': {'block': 'admin', 'energyTier': 3, 'resources': ['Skyscanner']},
            'subtasks': [{'title': 'Compare fares'}],
            'sessions': [
              {'title': 'Book flights + pack list', 'estMinutes': 90, 'tasks': ['pack'], 'context': {'block': 'admin', 'minBlockMinutes': 60}},
            ],
          },
        ],
      });
      final made = ((r['created'] as Map)['fly'] as List).cast<String>();
      expect(made, hasLength(2));
      final session = PlanNode.fromFields(made[1], (await db.get('${PlanCollections.nodes}/${made[1]}'))!.data);
      expect((session.kind, session.startAt, session.estMinutes, session.context!.minBlockMinutes), (NodeKind.session, null, 90, 60));
      final links = [for (final d in await db.list(PlanCollections.links)) d.data];
      expect(links.where((l) => l['to'] == made[1]).map((l) => l['from']).toSet(), {'fly', 'pack'});
      final fly = (await db.get('${PlanCollections.nodes}/fly'))!.data;
      expect((fly['objectives'], (fly['context'] as Map)['block']), ('Tickets booked, refundable', 'admin'));
      // One logged change; it reverts as one.
      expect(((await ok('plan_changes'))['list'] as List).first['summary'], 'Frontloaded "Book flights"');
      await fails('plan_frontload', {'items': [{'taskId': 'fly', 'sessions': [{'title': 'No estimate'}]}]});

      var uso = await ok('uso_get');
      final proj = (uso['projects'] as List).single;
      expect(proj['title'], 'Relocation');
      final order = [for (final t in proj['tasks'] as List) t['title']];
      expect(order.indexOf('Book flights') < order.indexOf('Pack'), isTrue); // dependency first
      expect(order, containsAll(['Compare fares', 'Book flights + pack list']));

      await ok('uso_reorder', {'ids': [made[1], 'fly']});
      expect((await db.get('${PlanCollections.nodes}/fly'))!.data['sequence'], 2);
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

    test('schedule_sessions: Sessions into their context blocks around the rota, committed and linked; again changes nothing', () async {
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
      for (final (id, est) in [('s1', 90), ('s2', 60)]) {
        await put(PlanCollections.nodes, id, PlanNode(id: id, kind: NodeKind.session, title: 'Draft $id', estMinutes: est,
            objectives: 'Section $id', context: const WorkContext(block: 'peak'), createdAt: DateTime.utc(2026, 1, id == 's1' ? 1 : 2)).toFields());
        await put(PlanCollections.links, 'p$id', PlanLink(id: 'p$id', from: 'proj', to: id, kind: LinkKind.breakdown).toFields());
      }
      await put(PlanCollections.links, 'dep', const PlanLink(id: 'dep', from: 's1', to: 's2', kind: LinkKind.dependency).toFields());
      await ok('calendar_sync');

      expect((await fails('schedule_sessions'))['error'], contains('No context blocks'));
      await fails('tucson_set_context_blocks', {'reason': 'x', 'blocks': [{'name': 'peak', 'start': '18:00', 'end': '17:00'}]});
      await ok('tucson_set_context_blocks', {
        'reason': 'doctrine §4',
        'blocks': [{'name': 'peak', 'tier': 1, 'start': '18:00', 'end': '22:30'}],
        'offDay1Start': '11:00',
        'bufferMinutes': 10,
        'areaCalendars': {'project': 'primary'},
      });
      expect(((await ok('tucson_context_blocks'))['blocks'] as List).single['name'], 'peak');
      expect(((await call('tucson_preferences')).content.single as TextContent).text, isNot(contains('peak'))); // not a rule

      // Proposed only: nothing written.
      final proposed = await ok('schedule_sessions', {'days': 5});
      final placed = proposed['placed'] as List;
      expect([for (final p in placed) (p['sessionId'], p['start'])],
          [('s1', '${day(1)}T19:10:00+08:00'), ('s2', '${day(1)}T20:50:00+08:00')]); // after dinner + 10; s2 after s1
      expect(((proposed['days'] as Map)[day(0)], (proposed['days'] as Map)[day(1)]), ('shift', 'off1'));
      expect(apis.calendars['primary']!.values.where((e) => e['summary'] == 'Draft s1'), isEmpty);

      final done = await ok('schedule_sessions', {'days': 5, 'commit': true, 'approval': 'yes, schedule them'});
      expect((done['committed'] as Map)['versionId'], isNotNull);
      final made = apis.calendars['primary']!.values.where((e) => '${e['summary']}'.startsWith('Draft')).toList();
      expect(made, hasLength(2));
      expect(made.first['extendedProperties']['private']['tucsonNode'], 's1');
      expect(made.first['description'], 'Section s1');
      final s1 = (await db.get('${PlanCollections.nodes}/s1'))!.data;
      expect(s1['scheduledEventId'], made.first['id']);
      expect(s1['startAt'], isNull); // the Session stays date-agnostic; its event has the time

      final again = await ok('schedule_sessions', {'days': 5, 'commit': true, 'approval': 'yes'});
      expect(again['placed'], isEmpty);
      expect((again['kept'], again['proposal']), (2, null));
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
