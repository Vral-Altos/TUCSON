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
///   tucson_mcp set-notion
///       Reads the Notion internal integration token from stdin.
///   tucson_mcp check
///       Verifies both connections (counts only, no content).
///
/// Google access: the operator's application-default login on the Mac, the
/// runner's service account in the cloud. Project: `TUCSON_PROJECT`
/// (default `vral-altos`). Notion write root: `TUCSON_NOTION_ROOT`.
Future<void> main(List<String> args) async {
  final rest = GoogleRest(
    project: Platform.environment['TUCSON_PROJECT'] ?? 'vral-altos',
    tokens: GoogleTokenProvider(),
  );
  final credentials = Credentials(SecretCredentials(rest));
  final calendar = CalendarApi(credentials);
  final notion = NotionApi(credentials, root: Platform.environment['TUCSON_NOTION_ROOT']);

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
    case 'set-notion':
      stderr.write('Notion integration token (input hidden): ');
      if (stdin.hasTerminal) stdin.echoMode = false;
      final token = stdin.readLineSync()?.trim() ?? '';
      if (stdin.hasTerminal) stdin.echoMode = true;
      stderr.writeln();
      if (token.isEmpty) _fail('No token given.');
      await credentials.update((v) => v[CredentialKeys.notionToken] = token);
      final me = await notion.me();
      stderr.writeln('Stored. Notion integration: ${me['name'] ?? me['id']}.');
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
        final me = await notion.me();
        final pages = await notion.search('', limit: 100);
        final root = await notion
            .page(notion.root)
            .then((p) => 'reachable ("${pageTitle(p)}")', onError: (Object e) => 'NOT reachable: $e');
        stderr.writeln('Notion: integration ${me['name'] ?? me['id']}; ${pages.length} pages/databases shared; '
            'TUCSON root $root.');
      } catch (e) {
        ok = false;
        stderr.writeln('Notion: $e');
      }
      exit(ok ? 0 : 1);
    default:
      _fail('Unknown command ${args.first}. Commands: login-calendar, set-notion, check (none = serve).');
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
