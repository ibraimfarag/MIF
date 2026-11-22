import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mics_app/core/i18n/app_i18n.dart';
import 'package:mics_app/core/ipc/ipc_client.dart';
import 'package:mics_app/core/theme/tokens.dart';
import 'package:mics_app/widgets/widgets.dart';

import '../sections/about_section.dart';
import '../sections/appearance_section.dart';
import '../sections/detection_section.dart';
import '../sections/diagnostics_section.dart';
import '../sections/engine_section.dart';
import '../sections/general_section.dart';
import '../sections/notifications_section.dart';
import '../sections/privacy_section.dart';
import '../sections/protection_section.dart';
import '../sections/updates_section.dart';
import '../settings_sections.dart';
import '../widgets/settings_rail.dart';
import '../widgets/settings_search.dart';

/// Complete application settings (D-008).
///
/// Every control writes through `settings.set`, which the engine validates and
/// persists in `%PROGRAMDATA%\MICS\settings.json`. There is no local-only
/// preference: what you see here is exactly what the engine uses.
///
/// The page is a shell around the sections: ten groups, one open at a time, a
/// rail to move between them on a wide window and the same choice as a picker on
/// a narrow one. A search box sits above both, because the engine's file has
/// around forty fields and «which card was the manifest URL on» is not something
/// an operator should have to remember.
///
/// The page scrolls as one document - ten sections of controls in a single
/// column - so the open section stays reachable in a window shorter than it.
class SettingsScreen extends ConsumerStatefulWidget {
  const SettingsScreen({super.key, this.section});

  /// The section to open first, from `?section=` in the route — the command
  /// palette and links use it. An unknown or missing id opens General.
  final String? section;

  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends ConsumerState<SettingsScreen> {
  /// Wide enough for the longest name a rail row has to hold
  /// («Notifications & sounds»). Tokens carry no layout widths, and this is the
  /// only place that needs one.
  static const double _railWidth = 232;

  late SettingsSection _open;
  String _query = '';
  String? _highlight;

  @override
  void initState() {
    super.initState();
    _open =
        SettingsSection.byId(widget.section) ?? SettingsSection.values.first;
  }

  @override
  void didUpdateWidget(covariant SettingsScreen old) {
    super.didUpdateWidget(old);
    // A new ?section= while the page is on screen — the palette navigating to a
    // setting — moves the page without rebuilding its state.
    if (widget.section != old.section) {
      final next = SettingsSection.byId(widget.section);
      if (next != null) _open = next;
    }
  }

  /// Open a section, and optionally mark the field that sent us here so it
  /// scrolls into view and flashes its wash.
  void _goTo(SettingsSection section, {String? highlight}) {
    setState(() {
      _open = section;
      _highlight = highlight;
      _query = '';
    });
  }

  @override
  Widget build(BuildContext context) {
    final async = ref.watch(settingsProvider);
    final ipc = ref.watch(engineIpcProvider);

    return AppPage(
      titleKey: 'nav.settings',
      subtitleKey: 'settings.subtitle',
      child: async.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (Object e, _) => Center(
          child: AppInlineNotice(
            tone: AppNoticeTone.error,
            message: '${context.tr('settings.loadFailed')}: $e',
          ),
        ),
        data: (AppSettings s) => _body(context, s, ipc),
      ),
    );
  }

  Widget _body(BuildContext context, AppSettings s, EngineIpc ipc) {
    final searching = _query.trim().isNotEmpty;
    final pane = searching
        ? SettingsSearchResults(
            query: _query,
            results: matchSettingsFields(context, _query),
            onPick: (SettingsFieldRef field) =>
                _goTo(field.section, highlight: field.id),
          )
        : _section(context, s, ipc);

    // One document, scrolled by the page: a section taller than a short window
    // stays reachable, and nothing here assumes it was handed the window's
    // height - [AppPage] passes its child the unbounded height a [Column] gives
    // every non-flex child.
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        SettingsSearchBar(
          onQuery: (String value) => setState(() => _query = value),
          onCleared: () => setState(() {
            _query = '';
            _highlight = null;
          }),
        ),
        AppSpace.gapMd,
        if (context.isMedium) ...[
          SettingsSectionPicker(
            selected: _open,
            onSelected: (SettingsSection section) => _goTo(section),
          ),
          AppSpace.gapMd,
          pane,
        ] else
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              SizedBox(
                width: _railWidth,
                child: SettingsRail(
                  selected: _open,
                  onSelected: (SettingsSection section) => _goTo(section),
                ),
              ),
              AppSpace.gapHLg,
              Expanded(child: pane),
            ],
          ),
        // Clears the last control from the window edge, where a snack bar lands.
        AppSpace.gapXl,
      ],
    );
  }

  Widget _section(BuildContext context, AppSettings s, EngineIpc ipc) {
    return switch (_open) {
      SettingsSection.general => GeneralSection(s: s, highlight: _highlight),
      SettingsSection.appearance => AppearanceSection(
        s: s,
        highlight: _highlight,
      ),
      SettingsSection.protection => ProtectionSection(
        s: s,
        highlight: _highlight,
      ),
      SettingsSection.detection => DetectionSection(
        s: s,
        highlight: _highlight,
      ),
      SettingsSection.notifications => NotificationsSection(
        s: s,
        highlight: _highlight,
        ipc: ipc,
      ),
      SettingsSection.privacy => PrivacySection(
        s: s,
        highlight: _highlight,
        ipc: ipc,
      ),
      SettingsSection.updates => UpdatesSection(
        s: s,
        highlight: _highlight,
        ipc: ipc,
      ),
      SettingsSection.engine => EngineSection(highlight: _highlight, ipc: ipc),
      SettingsSection.diagnostics => DiagnosticsSection(highlight: _highlight),
      SettingsSection.about => AboutSection(highlight: _highlight),
    };
  }
}
