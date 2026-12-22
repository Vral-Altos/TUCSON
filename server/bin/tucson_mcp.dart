import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:dart_mcp/stdio.dart';
import 'package:service_mesh/service_mesh.dart';
import 'package:tucson_server/tucson_server.dart';

/// `tucson_mcp` — TUCSON's MCP server over stdio (no arguments), plus the
/// operator's one-time credential commands:
///
///   tucson_mcp login-calendar
///       Google consent in the browser (loopback + PKCE) with the Desktop
///       OAuth client in vral-altos; the client secret comes from
///       `GCP_DESKTOP_CLIENT_SECRET` (environment, else `$VA_ROOT/.env`).
///       Stores the client and refresh token in Secret Manager.
///   tucson_mcp login-notion
///       Notion consent in the browser for one workspace (repeat per
///       workspace): the shared connection every agent's va-mesh notion_*
///       tools use, each agent limited to its scope (set in Genie). The
///       client secret comes from `NOTION_CONNECTOR_SECRET` (environment,
///       else `$VA_ROOT/.env`).
///   tucson_mcp check
///       Verifies both connections (counts only, no content).
///   tucson_mcp sync-calendar
///       Mirrors Google Calendar into the plan, then makes one object of what
///       is there twice (the cloud runner runs it on its sweep, every 30
///       minutes).
///   tucson_mcp reconcile [--apply] [--all]
///       Lists the plan's duplicates, or merges them; --all: also those of
///       more than two weeks ago.
///   tucson_mcp reminders
///       Push reminders (each sweep, and the ticks it schedules).
///   tucson_mcp processing-digest
///       Pushes TUCSON's open questions about the plan, at most once a day and
///       only at a free moment (each sweep).
///   tucson_mcp schedule-sessions [--daily] [--days N]
///       Schedules unscheduled Sessions for the next N days (default 7) and
///       commits under the operator's standing approval (a confirmed
///       preference to schedule Sessions daily; without one it only
///       proposes). --daily: once a day, from 06:30 local (the runner's
///       sweep calls it every 30 minutes).
///   tucson_mcp set-context-blocks FILE
///       Replaces the context blocks with FILE (JSON, as
///       tucson_set_context_blocks takes; e.g. context_blocks.json).
///
///   tucson_mcp backup DIR
///       Every TUCSON collection as JSON files in DIR (before a migration).
///
/// Google access: the operator's application-default login on the Mac, the
/// runner's service account in the cloud. Project: `TUCSON_PROJECT`
/// (default `vral-altos`).
Future<void> main(List<String> args) async {
  final rest = GoogleRest(
    project: Platform.environment['TUCSON_PROJECT'] ?? 'vral-altos',
    tokens: GoogleTokenProvider(),
  );
  final credentials = Credentials(SecretCredentials(rest, credentialsSecret));
  final calendar = CalendarApi(credentials);
  final notion = NotionApi(Credentials(SecretCredentials(rest, NotionKeys.secret)));

  switch (args.firstOrNull) {
    case null:
      final db = Firestore(rest);
      TucsonServer(
        stdioChannel(input: stdin, output: stdout),
        calendar: calendar,
        db: db,
        // stdout is the MCP channel; telemetry prints to stderr.
        telemetry: Telemetry(source: 'tucson-mcp', db: db),
      );
    case 'login-calendar':
      await _loginCalendar(credentials);
      exit(0);
    case 'login-notion':
      await _loginNotion(notion);
      exit(0);
    case 'sync-calendar':
      final db = Firestore(rest);
      try {
        await RolloutService(PlanStore(db), Schedule(calendar, db), calendar).follow(why: 'Sweep');
        final r = await CalendarMirror(calendar, db).sync();
        stderr.writeln('Calendar mirrored: ${r['events']} events in ${r['calendars']} calendars; '
            '${r['created']} new, ${r['updated']} changed, ${r['dropped']} gone, ${r['linked']} of Tasks and Sessions, ${r['unscheduled']} to reschedule.');
        final changed = ['created', 'updated', 'linked'].any((k) => r[k] != 0);
        final m = await _reconcile(db, calendar).afterSync(changed: changed);
        if (m != null) stderr.writeln('Reconciled: ${(m['merged'] as List).length} merged, ${(m['toAsk'] as List).length} to ask about.');
        exit(0);
      } catch (e) {
        stderr.writeln('Calendar mirror failed: $e');
        exit(1);
      }
    case 'reconcile':
      try {
        final r = await _reconcile(Firestore(rest), calendar).run(apply: args.contains('--apply'), all: args.contains('--all'));
        stdout.writeln(const JsonEncoder.withIndent(' ').convert(r));
        exit(0);
      } catch (e) {
        stderr.writeln('Reconcile failed: $e');
        exit(1);
      }
    case 'schedule-sessions':
      final db = Firestore(rest);
      final scheduler = SessionScheduler(db, PlanStore(db), Schedule(calendar, db), calendar);
      final i = args.indexOf('--days');
      final days = i < 0 || i + 1 >= args.length ? 7 : (int.tryParse(args[i + 1]) ?? 7).clamp(1, 28);
      try {
        final cfg = await scheduler.blocks();
        if (cfg == null) _fail('No context blocks defined (tucson_mcp set-context-blocks FILE).');
        final now = DateTime.now().toUtc();
        final local = now.add(cfg.offset);
        final today = '${local.year}-${local.month.toString().padLeft(2, '0')}-${local.day.toString().padLeft(2, '0')}';
        const state = SessionScheduler.statusPath;
        if (args.contains('--daily')) {
          final last = (await db.get(state))?.data['lastDailyRun'];
          if (local.hour * 60 + local.minute < 6 * 60 + 30 || last == today) {
            stderr.writeln('Sessions: not due (daily from 06:30; last $last).');
            exit(0);
          }
        }
        // His standing approval: a confirmed rule to schedule Sessions daily.
        final standing = [
          for (final d in await db.list(TucsonCollections.preferences))
            if (d.data['status'] == 'confirmed' && '${d.data['rule']}'.toLowerCase().contains('schedule unscheduled sessions')) d,
        ].firstOrNull;
        final approval = standing == null ? null : 'Standing approval (tucson_preferences/${standing.id}): ${standing.data['rule']}';
        final r = await scheduler.run(from: now, to: now.add(Duration(days: days)), approval: approval, trigger: 'daily sweep');
        if (r['committed'] != null) await CalendarMirror(calendar, db).sync();
        await db.set(state, {'lastDailyRun': today, 'lastRunAt': now, 'placed': (r['placed'] as List).length, 'unplaced': (r['unplaced'] as List).length,
          'committed': r['committed'] != null}, mask: ['lastDailyRun', 'lastRunAt', 'placed', 'unplaced', 'committed']);
        stderr.writeln('Sessions: ${(r['placed'] as List).length} placed${approval == null ? ' (proposed only: no standing approval)' : ''}, '
            '${(r['unplaced'] as List).length} not placed, ${r['kept']} kept.');
        exit(0);
      } catch (e) {
        stderr.writeln('Sessions failed: $e');
        exit(1);
      }
    case 'reminders':
      // From the runner's /sweep (VA_SWEEP_COMMANDS) and the ticks it asks
      // for (/tick, VA_TICK_COMMANDS).
      final db = Firestore(rest);
      final env = Platform.environment;
      final (runner, queue, invoker) = (env['VA_RUNNER_URL'], env['VA_DISPATCH_QUEUE'], env['VA_INVOKER']);
      final tasks = runner == null || queue == null || invoker == null ? null : CloudTasks(rest: rest, queue: queue, invoker: invoker);
      try {
        stderr.writeln(await Reminders(
          db,
          PushSender(db: db, send: PushSender.fcm(rest)),
          tick: tasks == null ? null : (at, name) => tasks.schedule(Uri.parse('$runner/tick'), const {}, at: at, name: name),
        ).run());
        exit(0);
      } catch (e) {
        stderr.writeln('Reminders failed: $e');
        exit(1);
      }
    case 'processing-digest':
      final db = Firestore(rest);
      try {
        stderr.writeln(await ProcessingDigest(db, PushSender(db: db, send: PushSender.fcm(rest))).run());
        exit(0);
      } catch (e) {
        stderr.writeln('Processing digest failed: $e');
        exit(1);
      }
    case 'set-context-blocks':
      if (args.length < 2) _fail('usage: tucson_mcp set-context-blocks FILE');
      final db = Firestore(rest);
      final fields = (jsonDecode(await File(args[1]).readAsString()) as Map).cast<String, Object?>();
      final saved = await SessionScheduler(db, PlanStore(db), Schedule(calendar, db), calendar)
          .setBlocks(fields, reason: '${fields['reason'] ?? 'set from ${args[1]}'}');
      stderr.writeln('Context blocks: ${(saved['blocks'] as List).length} saved.');
      exit(0);
    case 'backup':
      if (args.length < 2) _fail('usage: tucson_mcp backup DIR');
      final counts = await Backup.save(Firestore(rest), Directory(args[1]), calendar: calendar);
      stderr.writeln('Backed up to ${args[1]}: ${counts.entries.map((e) => '${e.key} ${e.value}').join(', ')}.');
      exit(0);
    case 'check':
      var ok = true;
      try {
        stderr.writeln('Calendar: ${(await calendar.listCalendars()).length} calendars visible.');
      } catch (e) {
        ok = false;
        stderr.writeln('Calendar: $e');
      }
      try {
        final all = await notion.workspaces();
        if (all.isEmpty) throw NotConnected(NotionApi.notConnected);
        for (final ws in all) {
          final hits = await notion.search('', limit: 100, only: ws);
          stderr.writeln('Notion ${ws.name}: ${hits.length} pages/databases visible.');
        }
      } catch (e) {
        ok = false;
        stderr.writeln('Notion: $e');
      }
      exit(ok ? 0 : 1);
    default:
      _fail('Unknown command ${args.first}. Commands: login-calendar, login-notion, check, sync-calendar, reconcile, schedule-sessions, reminders, processing-digest, set-context-blocks, backup (none = serve).');
  }
}

Reconcile _reconcile(Firestore db, CalendarApi calendar) => Reconcile(db, PlanStore(db), Schedule(calendar, db), calendar);

Never _fail(String message) {
  stderr.writeln(message);
  exit(64);
}

String _random(int bytes) {
  final r = Random.secure();
  return base64Url.encode([for (var i = 0; i < bytes; i++) r.nextInt(256)]).replaceAll('=', '');
}

/// The Desktop OAuth client in vral-altos (Google Auth Platform).
const _calendarClientId = '869655882631-kj697ls7p9fc0pvl5rl1bt750pfptas0.apps.googleusercontent.com';

Future<void> _loginCalendar(Credentials credentials) async {
  final secret = _envSecret('GCP_DESKTOP_CLIENT_SECRET');
  final String refresh;
  try {
    refresh = await googleLoopbackConsent(
      clientId: _calendarClientId,
      clientSecret: secret,
      scopes: ['https://www.googleapis.com/auth/calendar'],
      log: stderr.writeln,
    );
  } on Exception catch (e) {
    _fail('$e');
  }
  await credentials.update((v) {
    v[CredentialKeys.calendarClientId] = _calendarClientId;
    v[CredentialKeys.calendarClientSecret] = secret;
    v[CredentialKeys.calendarRefreshToken] = refresh;
  });
  final count = (await CalendarApi(credentials).listCalendars()).length;
  stderr.writeln('Stored in Secret Manager (tucson-credentials). $count calendars visible.');
}

/// Notion's public connection, in the operator's Notion settings.
const _notionClientId = '410d872b-594c-81dc-b9b9-003791526a29';
const _notionPort = 8765;
const _notionRedirect = 'http://localhost:$_notionPort/notion/callback';

/// A secret from the environment or Vral_Altos/.env; never stored in a file
/// by this tool.
String _envSecret(String key) => envValue(key) ?? _fail('$key is not set (environment or Vral_Altos/.env).');

Future<void> _loginNotion(NotionApi notion) async {
  final secret = _envSecret('NOTION_CONNECTOR_SECRET');
  final client = {NotionKeys.clientId: _notionClientId, NotionKeys.clientSecret: secret};

  // localhost may resolve to either loopback address: listen on both.
  final servers = [
    await HttpServer.bind(InternetAddress.loopbackIPv4, _notionPort),
    await HttpServer.bind(InternetAddress.loopbackIPv6, _notionPort, v6Only: true),
  ];
  final state = _random(16);
  final url = Uri.https('api.notion.com', '/v1/oauth/authorize', {
    'client_id': _notionClientId,
    'response_type': 'code',
    'owner': 'user',
    'redirect_uri': _notionRedirect,
    'state': state,
  });
  stderr.writeln('Opening Notion consent in the browser. Pick the workspace and the pages TUCSON may see '
      '(every page any agent may need; each agent is then limited to its scope). If it does not open, visit:\n$url');
  if (Platform.isMacOS) await Process.run('open', [url.toString()]);

  final code = Completer<String>();
  final subs = [
    for (final server in servers)
      server.listen((req) async {
        if (req.uri.path != '/notion/callback') {
          req.response.statusCode = 404;
          await req.response.close();
          return;
        }
        final q = req.uri.queryParameters;
        final good = q['state'] == state && q['code'] != null;
        req.response.headers.contentType = ContentType.html;
        req.response.write(good
            ? '<p>TUCSON is connected to Notion. You can close this tab.</p>'
            : '<p>Consent failed: ${const HtmlEscape().convert(q['error'] ?? 'bad response')}.</p>');
        await req.response.close();
        if (!code.isCompleted) {
          good ? code.complete(q['code']) : code.completeError(StateError('consent failed: ${q['error']}'));
        }
      }),
  ];
  final String authCode;
  try {
    authCode = await code.future.timeout(const Duration(minutes: 15));
  } on TimeoutException {
    _fail('No answer from Notion within 15 minutes; nothing was stored. If you approved, the browser '
        'could not reach $_notionRedirect — check the redirect URI in the Notion connection settings.');
  }
  for (final s in subs) {
    await s.cancel();
  }
  for (final s in servers) {
    await s.close(force: true);
  }

  final t = await notion.tokenRequest(
      {'grant_type': 'authorization_code', 'code': authCode, 'redirect_uri': _notionRedirect},
      client: client);
  await notion.credentials.update((v) => v.addAll(client));
  final ws = NotionWorkspace(
    id: t['workspace_id'] as String,
    name: t['workspace_name'] as String? ?? t['workspace_id'] as String,
    accessToken: t['access_token'] as String,
    refreshToken: t['refresh_token'] as String?,
    expiresAt: t['expires_in'] == null
        ? null
        : DateTime.now().add(Duration(seconds: (t['expires_in'] as num).toInt() - 60)),
  );
  await notion.save(ws);
  final seen = (await notion.search('', limit: 100, only: ws)).length;
  stderr.writeln('Connected Notion workspace "${ws.name}": $seen pages/databases visible. Stored in Secret '
      'Manager; each agent reaches only its Notion scope (Genie → agent → MCP → Notion scope).');
}
