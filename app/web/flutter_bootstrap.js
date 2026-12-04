// Loads the app without Flutter's service worker: that one unregisters
// itself and would take TUCSON's push worker (/sw.js, same scope) with it.
{{flutter_js}}
{{flutter_build_config}}
_flutter.loader.load();
