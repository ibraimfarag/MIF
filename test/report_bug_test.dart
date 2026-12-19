import 'package:flutter_test/flutter_test.dart';
import 'package:mics_app/core/feedback/report_bug.dart';

void main() {
  test('report bug mailto targets reception with rating and safe diagnostics',
      () {
    const draft = BugReportDraft(
      category: 'Bug',
      description: 'Scanner button does nothing',
      steps: 'Open Scanner\nPress Scan',
      rating: 4,
      language: 'en',
      includeDiagnostics: true,
      appVersion: '0.2.0',
      engineConnected: true,
    );
    final uri = draft.mailtoUri(
      operatingSystem: 'windows',
      osVersion: 'Windows 11',
    );
    expect(uri.scheme, 'mailto');
    expect(uri.path, 'reception@kullworks.com');
    expect(uri.queryParameters['subject'], contains('Scanner button'));
    final body = uri.queryParameters['body']!;
    expect(body, contains('Rating: 4/5'));
    expect(body, contains('MICS 0.2.0'));
    expect(body, contains('Engine connected: yes'));
    expect(body.toLowerCase(), isNot(contains('api_key')));
    expect(body.toLowerCase(), isNot(contains('password')));
  });

  test('diagnostics can be omitted and rating is optional', () {
    const draft = BugReportDraft(
      category: 'Feedback',
      description: 'Nice and calm',
      steps: '',
      rating: 0,
      language: 'ar',
      includeDiagnostics: false,
    );
    final body = draft.body(operatingSystem: 'linux');
    expect(body, contains('Rating: not rated'));
    expect(body, isNot(contains('Diagnostics (no secrets):')));
  });
}
