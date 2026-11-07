/// The Secret Manager secret holding TUCSON's credentials, one JSON object.
/// Terraform creates the container; `tucson_mcp login-calendar` and
/// `tucson_mcp login-notion` add the values. Never in a file. The
/// credential machinery itself (Credentials, SecretCredentials,
/// NotConnected) is shared, in service_mesh.
const credentialsSecret = 'tucson-credentials';

/// Keys of the credentials object.
abstract final class CredentialKeys {
  static const calendarClientId = 'calendarClientId';
  static const calendarClientSecret = 'calendarClientSecret';
  static const calendarRefreshToken = 'calendarRefreshToken';
  static const notionClientId = 'notionClientId';
  static const notionClientSecret = 'notionClientSecret';

  /// JSON: workspace id → NotionWorkspace (tokens, name, write root).
  static const notionWorkspaces = 'notionWorkspaces';
}
