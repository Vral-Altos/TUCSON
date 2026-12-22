import 'dart:convert';
import 'dart:js_interop';

import 'package:web/web.dart' as web;

/// Opens a link in a new tab.
void openUrl(String url) => web.window.open(url, '_blank', 'noopener');

/// A named point on the page's performance timeline (e2e/load_time.py).
void perfMark(String name) => web.window.performance.mark(name);

/// Takes away the page's opening screen (web/index.html): the app has drawn.
void bootDone() => web.document.getElementById('boot')?.remove();

void reloadPage() => web.window.location.reload();

/// The deployed build is newer than this page (tool/version_build.py names
/// both: `/v/<hash>/`). False when it can't be told: offline, a local build.
Future<bool> updateWaiting() async {
  final own = web.document.querySelector('link[rel="preload"][as="script"][href^="/v/"]')?.getAttribute('href');
  if (own == null) return false;
  try {
    final r = await web.window.fetch('/build.json'.toJS, web.RequestInit(cache: 'no-store')).toDart;
    if (!r.ok) return false;
    final build = (jsonDecode((await r.text().toDart).toDart) as Map)['build'];
    return build is String && build.startsWith('v/') && !own.startsWith('/$build/');
  } catch (_) {
    return false;
  }
}

/// Tab belongs to TUCSON (new child node). The browser's own Tab moves DOM
/// focus off Flutter's hidden text input, which closes the text connection
/// and drops the editor's focus a moment later. Flutter still receives the key.
void installTabGuard() {
  web.window.addEventListener(
    'keydown',
    ((web.KeyboardEvent e) {
      if (e.key == 'Tab') e.preventDefault();
    }).toJS,
    true.toJS,
  );
}
