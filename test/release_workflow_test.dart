// Manual Release workflow contract: Ibrahim runs it himself and chooses
// all platforms, a family, or one exact leg. A failure must name its
// exact step in the job summary/annotation and keep other matrix legs
// running (fail-fast: false), with failure logs as an artifact.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  final workflow = File('.github/workflows/release.yml').readAsStringSync();

  test('platform dropdown offers every leg individually and all', () {
    for (final option in [
      'all',
      'windows-x64',
      'windows-arm64',
      'legacy-x86',
      'legacy-x64',
      'macos-arm64',
      'macos-x64',
      'macos-universal',
      'linux-x64',
      'linux-arm64',
      'store',
    ]) {
      expect(workflow, contains(option), reason: option);
    }
    expect(workflow, contains('type: choice'));
    expect(workflow, isNot(contains('push:')));
  });

  test('matrix legs do not cancel each other', () {
    expect('fail-fast: false'.allMatches(workflow).length,
        greaterThanOrEqualTo(3));
    expect(workflow, isNot(contains('fail-fast: true')));
  });

  test('every job names its exact failed step and uploads logs', () {
    expect(workflow, contains('Exact failed step'));
    expect(workflow, contains('GITHUB_STEP_SUMMARY'));
    expect(workflow, contains('::error title=MICS'));
    expect(workflow, contains('failure-logs-'));
    expect(workflow, contains('Run summary - selected platform'));
    expect('Job summary - exact failed step'.allMatches(workflow).length,
        greaterThanOrEqualTo(9));
  });
}
