import 'package:service_mesh/service_mesh.dart';

/// The Secret Manager secret holding TUCSON's credentials, one JSON object.
/// Terraform creates the container; `tucson_mcp login-calendar` and
/// `tucson_mcp login-notion` add the values. Never in a file.
const credentialsSecret = 'tucson-credentials';

/// Keys of the credentials object.
abstract final class CredentialKeys {
  static const calendarClientId = 'calendarClientId';
  static const calendarClientSecret = 'calendarClientSecret';
  static const calendarRefreshToken = 'calendarRefreshToken';
  static const notionClientId = 'notionClientId';
  static const notionClientSecret = 'notionClientSecret';

  /// JSON: workspace id → [NotionWorkspace] (tokens, name, write root).
  static const notionWorkspaces = 'notionWorkspaces';
}

/// Where the credentials come from: Secret Manager in production, a map in
/// tests.
abstract interface class CredentialSource {
  Future<Map<String, String>> read();
  Future<void> update(void Function(Map<String, String> values) change);
}

class SecretCredentials implements CredentialSource {
  SecretCredentials(GoogleRest rest) : _secret = JsonSecret(rest, credentialsSecret);
  final JsonSecret _secret;
  @override
  Future<Map<String, String>> read() => _secret.read();
  @override
  Future<void> update(void Function(Map<String, String> values) change) => _secret.update(change);
}

/// Thrown when a credential is missing; the message says how to add it.
class NotConnected implements Exception {
  NotConnected(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Reads the credentials once and keeps them for [ttl], so a value added
/// while the server runs is picked up without a restart.
class Credentials {
  Credentials(this.source, {this.ttl = const Duration(minutes: 5)});

  final CredentialSource source;
  final Duration ttl;
  Map<String, String>? _values;
  DateTime _readAt = DateTime.fromMillisecondsSinceEpoch(0);

  Future<Map<String, String>> values({bool fresh = false}) async {
    if (fresh || _values == null || DateTime.now().difference(_readAt) > ttl) {
      _values = await source.read();
      _readAt = DateTime.now();
    }
    return _values!;
  }

  Future<void> update(void Function(Map<String, String> values) change) async {
    await source.update(change);
    _values = null;
  }
}
