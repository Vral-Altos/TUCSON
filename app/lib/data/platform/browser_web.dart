import 'dart:js_interop';

import 'package:web/web.dart' as web;

/// Tab belongs to TUCSON (new child node). The browser's own Tab moves DOM
/// focus off Flutter's hidden text input, which closes the text connection
/// and drops the editor's focus a moment later. Flutter still receives the key.
/// Opens a link in a new tab.
void openUrl(String url) => web.window.open(url, '_blank', 'noopener');

void installTabGuard() {
  web.window.addEventListener(
    'keydown',
    ((web.KeyboardEvent e) {
      if (e.key == 'Tab') e.preventDefault();
    }).toJS,
    true.toJS,
  );
}
