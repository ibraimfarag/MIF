// macOS free-build install contract: no Apple subscription is required to
// package or first-open MICS, but the easy path must stay the official
// one — drag to Applications, Open Anyway in Privacy & Security, then
// SMAppService or the bundled administrator-prompt fallback for the
// helper. These files are the contract; a rename on either side would
// silently strand a Mac user at a Gatekeeper dialog with no guide.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('DMG carries localized first-open guides and drag target', () {
    final script = File('scripts/package-macos.sh').readAsStringSync();
    expect(script, contains('ln -s /Applications'));
    expect(script, contains('FIRST-OPEN-AR.txt'));
    expect(script, contains('FIRST-OPEN-EN.txt'));
    expect(script, contains('Start here - first open.txt'));

    final en = File('packaging/macos/FIRST-OPEN-EN.txt').readAsStringSync();
    final ar = File('packaging/macos/FIRST-OPEN-AR.txt').readAsStringSync();
    for (final guide in [en, ar]) {
      expect(guide, contains('Applications'));
      expect(guide, contains('Privacy & Security'));
      expect(guide, contains('Open Anyway'));
      expect(guide, contains('Gatekeeper'));
    }
  });

  test('helper falls back when SMAppService cannot register', () {
    final swift =
        File('macos/Runner/MainFlutterWindow.swift').readAsStringSync();
    expect(swift, contains('SMAppService.daemon'));
    expect(swift, contains('installFallback'));
    expect(swift, contains('install-helper-fallback.sh'));
    expect(swift, contains('with administrator privileges'));
    expect(swift, contains('/Applications/MICS.app'));

    final fallback =
        File('packaging/macos/install-helper-fallback.sh').readAsStringSync();
    expect(fallback, contains('/Library/LaunchDaemons/'));
    expect(fallback, contains('launchctl bootstrap system'));
    expect(fallback, contains('helper-authorized-uid'));
    expect(fallback, contains('pfctl -nf /etc/pf.conf'));
  });

  test('no Gatekeeper bypass hacks in the macOS install path', () {
    final paths = [
      'scripts/package-macos.sh',
      'packaging/macos/install-helper-fallback.sh',
      'packaging/macos/FIRST-OPEN-EN.txt',
      'packaging/macos/FIRST-OPEN-AR.txt',
      'macos/Runner/MainFlutterWindow.swift',
    ];
    for (final path in paths) {
      final text = File(path).readAsStringSync();
      expect(text, isNot(contains('xattr -d')), reason: path);
      expect(text, isNot(contains('spctl --master-disable')), reason: path);
      expect(text, isNot(contains('com.apple.quarantine')), reason: path);
    }
  });

  test('nested code is ad-hoc signed inside-out before the app', () {
    final script = File('scripts/package-macos.sh').readAsStringSync();
    expect(script, contains('codesign --force --sign -'));
    expect(script, contains("find \"\$APP/Contents\" -depth -type f"));
    expect(script, contains('codesign --verify --deep --strict'));
  });
}
