/// Off the web there is no browser to tame.
void installTabGuard() {}

/// Opens a link (no-op off the web).
void openUrl(String url) {}

/// A named point on the page's performance timeline (no-op off the web).
void perfMark(String name) {}

/// Takes away the page's opening screen (no-op off the web).
void bootDone() {}

/// Loads the page again (no-op off the web).
void reloadPage() {}

/// The deployed build is newer than this page (never off the web).
Future<bool> updateWaiting() async => false;
