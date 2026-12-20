import 'package:flutter/material.dart';
import 'package:fluentui_system_icons/fluentui_system_icons.dart';
import 'package:mics_app/core/i18n/app_i18n.dart';

/// The destinations the Settings page is split into.
///
/// The page used to be one column of ten groups: reaching the engine meant
/// scrolling past six of them, and nothing but the scrollbar said how much was
/// below. A section is now a place the user can go to — one row of the rail on a
/// wide window, the picker on a narrow one, `?section=<id>` for a link, and one
/// entry in the search index.
///
/// [icon] and [titleKey] are all a destination needs: the rail, the picker, a
/// search result and the section header all read them from here, so a section
/// cannot appear in one of those places and go missing in another.
enum SettingsSection {
  general('general', FluentIcons.options_24_regular, 'settings.general', 'settings.generalHint'),
  appearance('appearance', FluentIcons.color_24_regular, 'settings.appearance', null),
  protection('protection', FluentIcons.shield_24_regular, 'settings.protection', null),
  detection('detection', FluentIcons.target_24_regular, 'settings.detection', null),
  notifications(
      'notifications', FluentIcons.alert_24_regular, 'settings.notifications', null),
  privacy('privacy', FluentIcons.cloud_sync_24_regular, 'settings.privacy', null),
  updates('updates', FluentIcons.arrow_sync_circle_24_regular, 'settings.updates', null),
  engine('engine', FluentIcons.ram_20_regular, 'settings.engine', null),
  diagnostics(
      'diagnostics', FluentIcons.bug_24_regular, 'settings.diagnostics', null),
  about('about', FluentIcons.info_24_regular, 'settings.about', null);

  const SettingsSection(this.id, this.icon, this.titleKey, this.hintKey);

  /// The stable name of the section in a location (`?section=engine`).
  final String id;

  /// The rail, picker and result-row glyph.
  final IconData icon;

  /// The section's name, in the page's language pack.
  final String titleKey;

  /// One line saying what the section is for, when the name alone is not enough.
  final String? hintKey;

  /// The section a location names, or null when it names nothing we know.
  static SettingsSection? byId(String? id) {
    if (id == null) return null;
    for (final section in values) {
      if (section.id == id) return section;
    }
    return null;
  }
}

/// One field a search can land on.
///
/// The index is written by hand, so the price of a field is one line here; the
/// label and hint keys are the same ones the field itself renders, which is what
/// keeps the index from claiming a field the section no longer has. The keys are
/// looked up in the *current* pack, so a search in Arabic matches the Arabic
/// labels without a second index.
class SettingsFieldRef {
  const SettingsFieldRef(
    this.id,
    this.section,
    this.labelKey, {
    this.hintKey,
    this.words = const <String>[],
  });

  /// The id the field's own `SettingsField` wrapper carries.
  final String id;

  final SettingsSection section;
  final String labelKey;
  final String? hintKey;

  /// Latin words a user is likely to type for this field — «nvd», «ioc», «csv» —
  /// which are not in the visible copy in either language.
  final List<String> words;
}

/// Every field a search can find, in the order the sections are laid out.
const List<SettingsFieldRef> settingsSearchIndex = <SettingsFieldRef>[
  // general
  SettingsFieldRef('closeToTray', SettingsSection.general,
      'settings.closeToTray',
      hintKey: 'settings.closeToTrayHint', words: <String>['tray', 'close']),
  SettingsFieldRef('guidedTour', SettingsSection.general, 'settings.tour',
      hintKey: 'settings.tourHint',
      words: <String>['tour', 'guide', 'welcome', 'help']),
  SettingsFieldRef('autoResume', SettingsSection.general,
      'settings.autoResume',
      hintKey: 'settings.autoResumeHint', words: <String>['resume', 'scan']),
  // appearance
  SettingsFieldRef('theme', SettingsSection.appearance, 'settings.appearance',
      words: <String>['theme', 'dark', 'light', 'system']),
  SettingsFieldRef('language', SettingsSection.appearance, 'settings.language',
      words: <String>['language', 'locale', 'arabic']),
  // protection
  SettingsFieldRef('guardAutostart', SettingsSection.protection,
      'settings.guardAutostart',
      hintKey: 'settings.guardAutostartHint',
      words: <String>['guard', 'autostart', 'boot']),
  SettingsFieldRef('explorerMenu', SettingsSection.protection,
      'settings.explorerMenu',
      hintKey: 'settings.explorerMenuHint',
      words: <String>['explorer', 'context', 'menu', 'shell']),
  // detection
  SettingsFieldRef('scanHours', SettingsSection.detection, 'settings.scanHours',
      hintKey: 'settings.scanHoursHint',
      words: <String>['schedule', 'interval', 'hours']),
  SettingsFieldRef(
      'scanTarget', SettingsSection.detection, 'settings.scanTarget',
      hintKey: 'settings.scanTargetHint',
      words: <String>['folder', 'path', 'scan']),
  SettingsFieldRef(
      'canaryPaths', SettingsSection.detection, 'settings.canaryPaths',
      hintKey: 'settings.canaryPathsHint',
      words: <String>['canary', 'honeypot', 'decoy']),
  SettingsFieldRef('autoQuarantine', SettingsSection.detection,
      'settings.autoQuarantine',
      hintKey: 'settings.autoQuarantineHint',
      words: <String>['quarantine', 'auto', 'aes']),
  // notifications & sounds
  SettingsFieldRef('dnd', SettingsSection.notifications, 'settings.dnd',
      hintKey: 'settings.dndHint',
      words: <String>['silence', 'disturb', 'quiet']),
  SettingsFieldRef('toasts', SettingsSection.notifications, 'settings.toasts',
      hintKey: 'settings.toastsHint', words: <String>['toast', 'notification']),
  SettingsFieldRef('sounds', SettingsSection.notifications, 'settings.sounds',
      hintKey: 'settings.soundsHint', words: <String>['sound', 'audio']),
  SettingsFieldRef(
      'alertSound', SettingsSection.notifications, 'settings.alertSound',
      hintKey: 'settings.alertSoundHint',
      words: <String>['sound', 'bell', 'glass', 'alert', 'choose']),
  SettingsFieldRef('volume', SettingsSection.notifications, 'settings.volume',
      words: <String>['volume', 'loud']),
  SettingsFieldRef('testToast', SettingsSection.notifications,
      'settings.testToast', words: <String>['test', 'toast']),
  SettingsFieldRef('testSound', SettingsSection.notifications,
      'settings.testSound', words: <String>['test', 'sound']),
  // privacy & intel
  SettingsFieldRef('syncHours', SettingsSection.privacy, 'settings.syncHours',
      words: <String>['sync', 'interval', 'hours', 'feed']),
  SettingsFieldRef('nvdKey', SettingsSection.privacy, 'settings.nvdKey',
      words: <String>['nvd', 'api', 'key', 'cve']),
  SettingsFieldRef('iocFeedUrl', SettingsSection.privacy, 'settings.iocFeedUrl',
      hintKey: 'settings.iocFeedHint',
      words: <String>['ioc', 'feed', 'url', 'hash', 'csv']),
  SettingsFieldRef(
      'iocFeedKey', SettingsSection.privacy, 'settings.iocFeedKey',
      words: <String>['ioc', 'auth', 'key', 'feed']),
  SettingsFieldRef('syncNow', SettingsSection.privacy, 'settings.syncNow',
      words: <String>['sync', 'now', 'intel']),
  // updates
  SettingsFieldRef(
      'manifestUrl', SettingsSection.updates, 'settings.manifestUrl',
      hintKey: 'settings.manifestHint',
      words: <String>['manifest', 'url', 'update', 'feed']),
  SettingsFieldRef('channel', SettingsSection.updates, 'settings.channel',
      words: <String>['channel', 'stable', 'beta']),
  SettingsFieldRef('updateCheck', SettingsSection.updates, 'settings.checkNow',
      words: <String>['update', 'check', 'download']),
  // engine
  SettingsFieldRef('enginePath', SettingsSection.engine, 'settings.enginePath',
      words: <String>['engine', 'binary', 'path', 'exe']),
  SettingsFieldRef('engineState', SettingsSection.engine, 'settings.engine',
      words: <String>['engine', 'state', 'running']),
  SettingsFieldRef('helper', SettingsSection.engine, 'helper.title',
      hintKey: 'helper.hint',
      words: <String>['helper', 'service', 'admin', 'uac']),
  SettingsFieldRef(
      'serviceInstall', SettingsSection.engine, 'settings.startupEnable',
      hintKey: 'settings.startupDisable',
      words: <String>['service', 'startup', 'boot', 'autostart']),
  SettingsFieldRef(
      'settingsFile', SettingsSection.engine, 'settings.settingsFile',
      words: <String>['settings', 'json', 'file', 'programdata']),
  // diagnostics
  SettingsFieldRef(
      'reportBug', SettingsSection.diagnostics, 'feedback.title',
      hintKey: 'feedback.hint',
      words: <String>['bug', 'report', 'feedback', 'rating', 'email', 'support']),
  SettingsFieldRef(
      'crashReports', SettingsSection.diagnostics, 'settings.diagnostics',
      hintKey: 'settings.diagnosticsHint',
      words: <String>['crash', 'report', 'panic', 'hang', 'bug']),
  // about
  SettingsFieldRef('about', SettingsSection.about, 'settings.about',
      words: <String>['about', 'version', 'licence', 'license']),
  SettingsFieldRef('integrity', SettingsSection.about, 'settings.integrityOk',
      words: <String>['integrity', 'signature', 'tamper', 'manifest']),
];

/// Folds a search string: case, Arabic diacritics, and the letter variants a
/// searcher cannot be asked to type (أ for ا, ة for ه). A search box that needs
/// the right hamza is a search box that does not find anything.
String foldForSearch(String value) {
  const diacritics = '\u064B\u064C\u064D\u064E\u064F\u0650\u0651\u0652\u0653\u0670';
  return value
      .toLowerCase()
      .replaceAll(RegExp('[$diacritics]'), '')
      .replaceAll('أ', 'ا')
      .replaceAll('إ', 'ا')
      .replaceAll('آ', 'ا')
      .replaceAll('ى', 'ي')
      .replaceAll('ة', 'ه')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
}

/// The fields whose label, hint, section name or Latin keywords contain
/// [query], in index order.
List<SettingsFieldRef> matchSettingsFields(BuildContext context, String query) {
  final needle = foldForSearch(query);
  if (needle.isEmpty) return const <SettingsFieldRef>[];
  final hits = <SettingsFieldRef>[];
  for (final field in settingsSearchIndex) {
    final haystack = <String>[
      context.tr(field.labelKey),
      if (field.hintKey != null) context.tr(field.hintKey!),
      context.tr(field.section.titleKey),
      field.id,
      ...field.words,
    ];
    if (haystack.any((text) => foldForSearch(text).contains(needle))) {
      hits.add(field);
    }
  }
  return hits;
}
