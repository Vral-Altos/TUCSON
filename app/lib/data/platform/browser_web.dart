import 'dart:js_interop';

import 'package:web/web.dart' as web;

/// Opens a link in a new tab.
void openUrl(String url) => web.window.open(url, '_blank', 'noopener');

/// A named point on the page's performance timeline (e2e/load_time.py).
void perfMark(String name) => web.window.performance.mark(name);

/// Takes away the page's opening screen (web/index.html): the app has drawn.
void bootDone() => web.document.getElementById('boot')?.remove();

void reloadPage() => web.window.location.reload();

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
