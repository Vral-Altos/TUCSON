/// Per-browser conveniences (open canvas, theme); in memory off the web.
abstract final class Prefs {
  static final _values = <String, String>{};
  static String? get(String key) => _values[key];
  static void set(String key, String value) => _values[key] = value;
}
