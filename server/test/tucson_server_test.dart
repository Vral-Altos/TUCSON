@Tags(['emulator'])
library;

import 'dart:convert';

import 'package:dart_mcp/client.dart';
import 'package:service_mesh/service_mesh.dart';
import 'package:service_mesh/testing.dart';
import 'package:stream_channel/stream_channel.dart';
import 'package:test/test.dart';
import 'package:tucson_server/tucson_server.dart';

import 'support/fake_apis.dart';

const root = '3c680c8d-827a-8069-915e-f72b3990b121';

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
}
