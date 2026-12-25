import 'dart:js_interop';

@JS('window.location.pathname')
external String get _pathname;

@JS('window.location.search')
external String get _search;

@JS('window.history.replaceState')
external void _replaceState(JSAny? data, String unused, String url);

/// Immediately removes the `#fragment` from the current browser URL via
/// `window.history.replaceState` so out-of-band `#pair=` chart keys do not
/// linger in the address bar or browser session history.
void clearWebUrlFragment() {
  final path = _pathname.isEmpty ? '/' : _pathname;
  _replaceState(null, '', '$path$_search');
}
