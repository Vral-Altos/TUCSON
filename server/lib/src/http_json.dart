import 'dart:convert';
import 'dart:io';

/// A JSON response from a third-party API.
class ApiResponse {
  ApiResponse(this.status, this.body);
  final int status;
  final String body;
  bool get ok => status >= 200 && status < 300;
  Map<String, dynamic> get json =>
      body.isEmpty ? const {} : jsonDecode(body) as Map<String, dynamic>;
}

/// Raised when an API call fails; [message] is safe to show the agent.
class ApiException implements Exception {
  ApiException(this.status, this.message);
  final int status;
  final String message;
  @override
  String toString() => message;
}

/// Minimal JSON-over-HTTP client against one base URL. The base is
/// configurable so tests can point it at a local stand-in.
class JsonHttp {
  JsonHttp(this.base, {HttpClient? client}) : _client = client ?? HttpClient();

  final Uri base;
  final HttpClient _client;

  Uri url(String path, [Map<String, Object?> query = const {}]) {
    final params = <String, dynamic>{
      for (final e in query.entries)
        if (e.value != null) e.key: e.value is List ? [for (final v in e.value as List) '$v'] : '${e.value}',
    };
    final u = base.replace(path: '${base.path}$path');
    return params.isEmpty ? u : u.replace(queryParameters: params);
  }

  Future<ApiResponse> send(
    String method,
    Uri url, {
    Map<String, String> headers = const {},
    Object? json,
    String? form,
  }) async {
    final req = await _client.openUrl(method, url);
    headers.forEach(req.headers.set);
    req.headers.set('Accept', 'application/json');
    if (json != null) {
      req.headers.contentType = ContentType.json;
      req.add(utf8.encode(jsonEncode(json)));
    } else if (form != null) {
      req.headers.set('Content-Type', 'application/x-www-form-urlencoded');
      req.add(utf8.encode(form));
    }
    final r = await req.close();
    return ApiResponse(r.statusCode, await r.transform(utf8.decoder).join());
  }
}
