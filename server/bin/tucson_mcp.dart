import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:dart_mcp/stdio.dart';
import 'package:service_mesh/service_mesh.dart';
import 'package:tucson_server/tucson_server.dart';

/// `tucson_mcp` — TUCSON's MCP server over stdio (no arguments), plus the
/// operator's one-time credential commands:
///
///   tucson_mcp login-calendar --client `oauth-client.json`
///       Google consent in the browser (loopback + PKCE); stores the client
///       and refresh token in Secret Manager. The JSON file is not copied.
///   tucson_mcp login-notion [--root PAGE_ID]
///       Notion consent in the browser for one workspace (repeat per
///       workspace). The client secret comes from `NOTION_CONNECTOR_SECRET`
///       (environment, else `$VA_ROOT/.env`). The workspace that can see the
///       TUCSON root gets it as its write root; others are read-only unless
///       --root is given.
///   tucson_mcp notion-root WORKSPACE [PAGE_ID]
///       Sets (or, without PAGE_ID, clears) a workspace's write root.
///   tucson_mcp check
///       Verifies both connections (counts only, no content).
///
/// Google access: the operator's application-default login on the Mac, the
/// runner's service account in the cloud. Project: `TUCSON_PROJECT`
/// (default `vral-altos`).
Future<void> main(List<String> args) async {
  final rest = GoogleRest(
    project: Platform.environment['TUCSON_PROJECT'] ?? 'vral-altos',
    tokens: GoogleTokenProvider(),
  );
  final credentials = Credentials(SecretCredentials(rest));
  final calendar = CalendarApi(credentials);
  final notion = NotionApi(credentials);

  switch (args.firstOrNull) {
    case null:
      final db = Firestore(rest);
      TucsonServer(
        stdioChannel(input: stdin, output: stdout),
        calendar: calendar,
        notion: notion,
        db: db,
        // stdout is the MCP channel; telemetry prints to stderr.
        telemetry: Telemetry(source: 'tucson-mcp', db: db),
      );
    case 'login-calendar':
      final i = args.indexOf('--client');
      if (i < 0 || i + 1 >= args.length) _fail('usage: tucson_mcp login-calendar --client <oauth-client.json>');
      await _loginCalendar(credentials, File(args[i + 1]));
      exit(0);
    case 'login-notion':
      final i = args.indexOf('--root');
      await _loginNotion(credentials, notion, root: i < 0 || i + 1 >= args.length ? null : args[i + 1]);
      exit(0);
    case 'notion-root':
      if (args.length < 2) _fail('usage: tucson_mcp notion-root WORKSPACE [PAGE_ID]');
      final ws = await notion.workspace(args[1]);
      ws.root = args.length > 2 ? args[2] : null;
      await notion.save(ws);
      stderr.writeln(ws.root == null ? '${ws.name} is read-only.' : '${ws.name} write root: ${ws.root}.');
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
          final root = ws.root == null
              ? 'read-only'
              : await notion.page(ws, ws.root!).then((p) => 'write root "${pageTitle(p)}"',
                  onError: (Object e) => 'write root NOT reachable: $e');
          stderr.writeln('Notion ${ws.name}: ${hits.length} pages/databases visible; $root.');
        }
      } catch (e) {
        ok = false;
        stderr.writeln('Notion: $e');
      }
      exit(ok ? 0 : 1);
    default:
      _fail('Unknown command ${args.first}. Commands: login-calendar, login-notion, notion-root, check (none = serve).');
  }
}

Never _fail(String message) {
  stderr.writeln(message);
  exit(64);
}

String _random(int bytes) {
  final r = Random.secure();
  return base64Url.encode([for (var i = 0; i < bytes; i++) r.nextInt(256)]).replaceAll('=', '');
}

Future<void> _loginCalendar(Credentials credentials, File clientFile) async {
  final json = jsonDecode(await clientFile.readAsString()) as Map<String, dynamic>;
  final client = (json['installed'] ?? json['web']) as Map<String, dynamic>?;
  final id = client?['client_id'] as String?;
  final secret = client?['client_secret'] as String?;
  if (id == null || secret == null) _fail('Not an OAuth client file (no installed/web client_id and client_secret).');

  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  final redirect = 'http://127.0.0.1:${server.port}';
  final state = _random(16);
  final verifier = _random(48);
  final challenge = base64Url.encode(sha256.convert(utf8.encode(verifier)).bytes).replaceAll('=', '');
  final url = Uri.https('accounts.google.com', '/o/oauth2/v2/auth', {
    'client_id': id,
    'redirect_uri': redirect,
    'response_type': 'code',
    'scope': 'https://www.googleapis.com/auth/calendar',
    'access_type': 'offline',
    'prompt': 'consent',
    'state': state,
    'code_challenge': challenge,
    'code_challenge_method': 'S256',
  });
  stderr.writeln('Opening Google consent in the browser. If it does not open, visit:\n$url');
  if (Platform.isMacOS) await Process.run('open', [url.toString()]);

  final code = Completer<String>();
  final sub = server.listen((req) async {
    final q = req.uri.queryParameters;
    final good = q['state'] == state && q['code'] != null;
    req.response.headers.contentType = ContentType.html;
    req.response.write(good
        ? '<p>TUCSON is connected to Google Calendar. You can close this tab.</p>'
        : '<p>Consent failed: ${const HtmlEscape().convert(q['error'] ?? 'bad response')}.</p>');
    await req.response.close();
    if (!code.isCompleted) {
      good ? code.complete(q['code']) : code.completeError(StateError('consent failed: ${q['error']}'));
    }
  });
  final authCode = await code.future.timeout(const Duration(minutes: 5));
  await sub.cancel();
  await server.close(force: true);

  final r = await JsonHttp(Uri.parse('https://oauth2.googleapis.com/token')).send(
    'POST',
    Uri.parse('https://oauth2.googleapis.com/token'),
    form: Uri(queryParameters: {
      'client_id': id,
      'client_secret': secret,
      'code': authCode,
      'code_verifier': verifier,
      'redirect_uri': redirect,
      'grant_type': 'authorization_code',
    }).query,
  );
  final refresh = r.json['refresh_token'] as String?;
  if (!r.ok || refresh == null) _fail('Token exchange failed (HTTP ${r.status}): ${r.json['error'] ?? r.body}');
  await credentials.update((v) {
    v[CredentialKeys.calendarClientId] = id;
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

String? _notionSecret() {
  final env = Platform.environment['NOTION_CONNECTOR_SECRET'];
  if (env != null && env.isNotEmpty) return env;
  final root = Platform.environment['VA_ROOT'] ??
      '${Platform.environment['HOME']}/Downloads/Shelves/VSCode/Repositories/Vral_Altos';
  final file = File('$root/.env');
  if (!file.existsSync()) return null;
  for (final line in file.readAsLinesSync()) {
    final m = RegExp(r'^\s*NOTION_CONNECTOR_SECRET\s*=\s*(.*?)\s*$').firstMatch(line);
    if (m != null) {
      var v = m[1]!;
      if (v.length >= 2 && (v.startsWith('"') && v.endsWith('"') || v.startsWith("'") && v.endsWith("'"))) {
        v = v.substring(1, v.length - 1);
      }
      return v;
    }
  }
  return null;
}

Future<void> _loginNotion(Credentials credentials, NotionApi notion, {String? root}) async {
  final secret = _notionSecret();
  if (secret == null) _fail('NOTION_CONNECTOR_SECRET is not set (environment or Vral_Altos/.env).');
  final client = {CredentialKeys.notionClientId: _notionClientId, CredentialKeys.notionClientSecret: secret};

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
      '(include the TUCSON root and your strategy pages). If it does not open, visit:\n$url');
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
  await credentials.update((v) => v.addAll(client));
  final ws = NotionWorkspace(
    id: t['workspace_id'] as String,
    name: t['workspace_name'] as String? ?? t['workspace_id'] as String,
    accessToken: t['access_token'] as String,
    refreshToken: t['refresh_token'] as String?,
    expiresAt: t['expires_in'] == null
        ? null
        : DateTime.now().add(Duration(seconds: (t['expires_in'] as num).toInt() - 60)),
  );
  final previous = (await notion.workspaces(fresh: true)).where((w) => w.id == ws.id).firstOrNull;
  ws.root = root ?? previous?.root;
  if (ws.root == null) {
    try {
      await notion.page(ws, defaultNotionRoot);
      ws.root = defaultNotionRoot;
    } on ApiException {
      // The TUCSON root is not in (or not shared with) this workspace.
    }
  }
  await notion.save(ws);
  final seen = (await notion.search('', limit: 100, only: ws)).length;
  stderr.writeln('Connected Notion workspace "${ws.name}": $seen pages/databases visible; '
      '${ws.root == null ? 'read-only (no write root)' : 'write root ${ws.root}'}. Stored in Secret Manager.');
}
