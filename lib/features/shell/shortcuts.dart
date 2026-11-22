// The shell's keyboard shortcuts, as data.
//
// The key handler and the `?` help sheet both read [appShortcuts] — the handler
// matches against it, the sheet prints it — so the two can never disagree about
// what is bound. `test/shell/shortcuts_test.dart` walks the same list, fires the
// combination each spec advertises and asserts it resolves to that spec's id.
//
// The `keys` field is the physical combination as the operator types it. It is
// deliberately *not* translated (these are keys, not copy) and it is not stored
// in the language packs, so it stays out of the i18n audit.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// One binding: the id the handler switches on, the combination to press, and
/// the key whose translated label the help sheet prints beside it.
@immutable
class AppShortcut {
  const AppShortcut({
    required this.id,
    required this.keys,
    required this.labelKey,
    this.key,
    this.altKeys = const <LogicalKeyboardKey>[],
    this.ctrl = false,
    this.alt = false,
    this.shift = false,
    this.digitRange = false,
  });

  /// Stable id the handler switches on.
  final String id;

  /// Display string for the combination, e.g. `Ctrl+K`.
  final String keys;

  /// Translation key for what the shortcut does.
  final String labelKey;

  /// The logical key that fires this binding ([digitRange] specs leave it null).
  final LogicalKeyboardKey? key;

  /// Extra logical keys that mean the same thing as [key]. The help sheet's `?`
  /// needs it: on a US layout `?` is Shift+Slash, but some layouts report the
  /// dedicated `question` key instead.
  final List<LogicalKeyboardKey> altKeys;

  final bool ctrl;
  final bool alt;
  final bool shift;

  /// True for the `Ctrl+1..9` family: one spec that stands for nine bindings,
  /// resolved to the digit the operator pressed.
  final bool digitRange;
}

/// A resolved binding plus, for [AppShortcut.digitRange], which digit it was.
@immutable
class ShortcutHit {
  const ShortcutHit(this.id, {this.digit});

  final String id;
  final int? digit;

  /// The 0-based destination index a `Ctrl+<digit>` selects, or null.
  int? get moduleIndex => digit == null ? null : digit! - 1;
}

/// Every shortcut, in the order the help sheet prints them.
const appShortcuts = <AppShortcut>[
  AppShortcut(
      id: 'palette',
      keys: 'Ctrl+K',
      labelKey: 'shell.shortcut.palette',
      key: LogicalKeyboardKey.keyK,
      ctrl: true),
  AppShortcut(
      id: 'sidebar',
      keys: 'Ctrl+B',
      labelKey: 'shell.shortcut.sidebar',
      key: LogicalKeyboardKey.keyB,
      ctrl: true),
  AppShortcut(
      id: 'module',
      keys: 'Ctrl+1…9',
      labelKey: 'shell.shortcut.modules',
      ctrl: true,
      digitRange: true),
  AppShortcut(
      id: 'settings',
      keys: 'Ctrl+,',
      labelKey: 'nav.settings',
      key: LogicalKeyboardKey.comma,
      ctrl: true),
  AppShortcut(
      id: 'back',
      keys: 'Alt+←',
      labelKey: 'shell.shortcut.back',
      key: LogicalKeyboardKey.arrowLeft,
      alt: true),
  AppShortcut(
      id: 'forward',
      keys: 'Alt+→',
      labelKey: 'shell.shortcut.forward',
      key: LogicalKeyboardKey.arrowRight,
      alt: true),
  AppShortcut(
      id: 'help',
      keys: '?',
      labelKey: 'shell.shortcut.help',
      key: LogicalKeyboardKey.slash,
      altKeys: <LogicalKeyboardKey>[LogicalKeyboardKey.question],
      shift: true),
  AppShortcut(
      id: 'closeOverlay',
      keys: 'Esc',
      labelKey: 'shell.shortcut.close',
      key: LogicalKeyboardKey.escape),
];

/// The spec for [id], or null when nothing is bound to it.
AppShortcut? shortcutById(String id) {
  for (final shortcut in appShortcuts) {
    if (shortcut.id == id) return shortcut;
  }
  return null;
}

/// Which shortcut (if any) [event] fires.
///
/// Modifiers are read from [HardwareKeyboard], which is what both a real
/// keypress and `WidgetTester.sendKeyDownEvent` keep up to date, so the matcher
/// is exercised exactly as the running app calls it.
ShortcutHit? resolveShortcut(KeyEvent event) {
  final keyboard = HardwareKeyboard.instance;
  final ctrl = keyboard.isControlPressed;
  final alt = keyboard.isAltPressed;
  final shift = keyboard.isShiftPressed;
  for (final shortcut in appShortcuts) {
    if (shortcut.ctrl != ctrl ||
        shortcut.alt != alt ||
        shortcut.shift != shift) {
      continue;
    }
    if (shortcut.digitRange) {
      final digit = _digitOf(event.logicalKey);
      if (digit != null) return ShortcutHit(shortcut.id, digit: digit);
      continue;
    }
    if (shortcut.key == event.logicalKey ||
        shortcut.altKeys.contains(event.logicalKey)) {
      return ShortcutHit(shortcut.id);
    }
  }
  return null;
}

/// `1`..`9` for the top-row digit keys, else null. Ctrl+0 and the numpad are
/// deliberately left unbound.
int? _digitOf(LogicalKeyboardKey key) => _digits[key];

/// [LogicalKeyboardKey] overrides `==`, so this table cannot be `const`; it is
/// built once and only read.
final Map<LogicalKeyboardKey, int> _digits = <LogicalKeyboardKey, int>{
  LogicalKeyboardKey.digit1: 1,
  LogicalKeyboardKey.digit2: 2,
  LogicalKeyboardKey.digit3: 3,
  LogicalKeyboardKey.digit4: 4,
  LogicalKeyboardKey.digit5: 5,
  LogicalKeyboardKey.digit6: 6,
  LogicalKeyboardKey.digit7: 7,
  LogicalKeyboardKey.digit8: 8,
  LogicalKeyboardKey.digit9: 9,
};
