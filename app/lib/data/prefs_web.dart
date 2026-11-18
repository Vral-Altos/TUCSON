import 'package:web/web.dart' as web;

/// Per-browser conveniences (open canvas, theme) in localStorage; never the
/// plan itself. Storage can be unavailable (private mode): then nothing is kept.
abstract final class Prefs {
  static String? get(String key) {
    try {
      return web.window.localStorage.getItem('tucson.$key');
    } catch (_) {
      return null;
    }
  }

  static void set(String key, String value) {
    try {
      web.window.localStorage.setItem('tucson.$key', value);
    } catch (_) {}
  }
}
