// The shell's back/forward stack.
//
// `go_router` can pop, but it has no forward stack — one is dropped the moment
// you leave it. Alt+Left and Alt+Right want one, so the shell keeps this small
// list beside the router: the shell records every location it builds, and
// back/forward move the cursor and return the location to go to.
//
// The trick that keeps it from fighting the router: move the cursor *first*,
// then navigate. The listener then sees the location it already points at and
// ignores it, so a back step is not recorded as new navigation.

/// A bounded back/forward history of locations.
class NavHistory {
  NavHistory([String? initial]) {
    if (initial != null) _entries.add(initial);
  }

  final List<String> _entries = <String>[];
  int _index = -1;

  /// How many locations are remembered. Deep enough to be useful, bounded so a
  /// long session cannot grow it without end.
  static const int limit = 50;

  String? get current => _index >= 0 ? _entries[_index] : null;

  bool get canGoBack => _index > 0;
  bool get canGoForward => _index >= 0 && _index < _entries.length - 1;

  /// Remembers [location] as the newest entry, dropping any forward stack.
  void record(String location) {
    if (_index >= 0 && _entries[_index] == location) return;
    if (_index < _entries.length - 1) {
      _entries.removeRange(_index + 1, _entries.length);
    }
    _entries.add(location);
    if (_entries.length > limit) _entries.removeAt(0);
    _index = _entries.length - 1;
  }

  /// Steps back and returns the location to show, or null at the start.
  String? back() {
    if (!canGoBack) return null;
    _index -= 1;
    return _entries[_index];
  }

  /// Steps forward and returns the location to show, or null at the end.
  String? forward() {
    if (!canGoForward) return null;
    _index += 1;
    return _entries[_index];
  }
}
