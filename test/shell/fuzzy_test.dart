import 'package:flutter_test/flutter_test.dart';
import 'package:mics_app/features/shell/fuzzy.dart';

/// The command palette's matcher. It is what decides whether typing "set" finds
/// Settings, so the cases below are the ones an operator actually types.
void main() {
  test('an empty query matches everything, with no preference', () {
    expect(fuzzyScore('', 'Settings'), 0);
    expect(fuzzyScore('   ', 'Settings'), 0);
  });

  test('matching is case-insensitive', () {
    expect(fuzzyScore('settings', 'Settings'), isNotNull);
    expect(fuzzyScore('SETTINGS', 'Settings'), isNotNull);
  });

  test('the query must be a subsequence, not a set of letters', () {
    expect(fuzzyScore('set', 'Settings'), isNotNull);
    expect(fuzzyScore('tse', 'Settings'), isNull,
        reason: 'out of order is not a match');
    expect(fuzzyScore('setx', 'Settings'), isNull,
        reason: 'a character that is not there at all is not a match');
  });

  test('a leading match outranks a scattered one', () {
    final leading = fuzzyScore('net', 'Network & Firewall')!;
    final scattered = fuzzyScore('net', 'Hardening Center')!;
    expect(leading, greaterThan(scattered));
  });

  test('an adjacent run outranks the same letters spread out', () {
    // Both are real labels from the pack: "Settings" and "System Audit".
    final adjacent = fuzzyScore('set', 'Settings')!;
    final scattered = fuzzyScore('set', 'System Audit')!;
    expect(adjacent, greaterThan(scattered));
  });

  test('bestFuzzyScore takes the strongest of several spellings', () {
    expect(bestFuzzyScore('settings', ['الإعدادات', 'Settings']), isNotNull);
    expect(bestFuzzyScore('zzz', ['الإعدادات', 'Settings']), isNull);
    expect(
      bestFuzzyScore('hard', ['مركز التقوية', 'Hardening Center']),
      fuzzyScore('hard', 'Hardening Center'),
    );
  });
}
