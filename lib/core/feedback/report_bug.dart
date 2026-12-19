import 'dart:io';

/// User-initiated feedback to KullWorks reception.
///
/// MICS never sends this itself: it only opens the operating system's default
/// mail composer with a prefilled draft. The user reviews and presses Send in
/// their own mail app. Diagnostics are an allow-list of non-secret facts —
/// no settings document, API keys, paths, host name, user name, scan targets,
/// quarantine contents, or crash-report bodies are included.
const reportBugRecipient = 'reception@kullworks.com';

class BugReportDraft {
  const BugReportDraft({
    required this.category,
    required this.description,
    required this.steps,
    required this.rating,
    required this.language,
    required this.includeDiagnostics,
    this.appVersion,
    this.engineConnected,
  });

  final String category;
  final String description;
  final String steps;

  /// 0 = not rated, otherwise 1..5.
  final int rating;
  final String language;
  final bool includeDiagnostics;
  final String? appVersion;
  final bool? engineConnected;

  String get subject {
    final first = description.trim().split('\n').first.trim();
    final suffix = first.isEmpty
        ? category
        : (first.length > 72 ? '${first.substring(0, 72)}…' : first);
    return '[MICS] $category: $suffix';
  }

  String body({String? operatingSystem, String? osVersion}) {
    final lines = <String>[
      'MICS bug report / feedback',
      '',
      'Category: $category',
      'Rating: ${rating == 0 ? 'not rated' : '$rating/5'}',
      '',
      'What happened:',
      description.trim().isEmpty ? '(please describe the problem)' : description.trim(),
      '',
      'Steps to reproduce:',
      steps.trim().isEmpty ? '(please add the steps)' : steps.trim(),
    ];
    if (includeDiagnostics) {
      lines.addAll(<String>[
        '',
        'Diagnostics (no secrets):',
        '- App: MICS${appVersion == null || appVersion!.isEmpty ? '' : ' $appVersion'}',
        '- Language: $language',
        '- Operating system: ${operatingSystem ?? Platform.operatingSystem}',
        if ((osVersion ?? '').isNotEmpty)
          '- OS version: ${osVersion!.trim()}',
        '- Engine connected: ${engineConnected == null ? 'unknown' : engineConnected! ? 'yes' : 'no'}',
      ]);
    }
    lines.addAll(<String>[
      '',
      'Please review this draft before sending. MICS did not send it automatically.',
    ]);
    return lines.join('\n');
  }

  Uri mailtoUri({String? operatingSystem, String? osVersion}) {
    return Uri(
      scheme: 'mailto',
      path: reportBugRecipient,
      queryParameters: <String, String>{
        'subject': subject,
        'body': body(operatingSystem: operatingSystem, osVersion: osVersion),
      },
    );
  }
}

/// Opens [uri] in the default mail app. Returns false when no handler could
/// be started, so the UI can offer Copy instead of claiming success.
Future<bool> openMailComposer(Uri uri) async {
  if (Platform.environment.containsKey('FLUTTER_TEST')) return false;
  try {
    final Process process;
    if (Platform.isWindows) {
      process = await Process.start(
        'rundll32.exe',
        <String>['url.dll,FileProtocolHandler', uri.toString()],
      );
    } else if (Platform.isMacOS) {
      process = await Process.start('open', <String>[uri.toString()]);
    } else {
      process = await Process.start('xdg-open', <String>[uri.toString()]);
    }
    // Handler launchers exit quickly; a non-zero exit means no mail app.
    final code = await process.exitCode.timeout(
      const Duration(seconds: 5),
      onTimeout: () => 0,
    );
    return code == 0;
  } catch (_) {
    return false;
  }
}
