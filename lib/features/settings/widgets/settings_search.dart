import 'package:flutter/material.dart';
import 'package:fluentui_system_icons/fluentui_system_icons.dart';
import 'package:mics_app/core/i18n/app_i18n.dart';
import 'package:mics_app/core/theme/tokens.dart';
import 'package:mics_app/widgets/widgets.dart';
import '../settings_sections.dart';
import 'settings_layout.dart';

/// The box that finds a field in any section.
class SettingsSearchBar extends StatefulWidget {
  const SettingsSearchBar({
    super.key,
    required this.onQuery,
    required this.onCleared,
  });

  final ValueChanged<String> onQuery;

  /// The box was emptied — the page goes back to the section it was showing.
  final VoidCallback onCleared;

  @override
  State<SettingsSearchBar> createState() => _SettingsSearchBarState();
}

class _SettingsSearchBarState extends State<SettingsSearchBar> {
  final TextEditingController _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _onChanged(String value) {
    if (value.trim().isEmpty) {
      widget.onCleared();
    } else {
      widget.onQuery(value);
    }
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final empty = _controller.text.isEmpty;
    return AppTextField(
      hintKey: 'settings.searchHint',
      controller: _controller,
      onChanged: _onChanged,
      suffix: empty
          ? null
          : IconButton(
              tooltip: context.tr('settings.searchClear'),
              icon: const Icon(FluentIcons.dismiss_24_regular, size: AppIconSize.sm),
              onPressed: () {
                _controller.clear();
                _onChanged('');
              },
            ),
    );
  }
}

/// What the search found: a row per field, named by the field and placed by its
/// section, so a hit says both what it is and where it lives.
class SettingsSearchResults extends StatelessWidget {
  const SettingsSearchResults({
    super.key,
    required this.query,
    required this.results,
    required this.onPick,
  });

  final String query;
  final List<SettingsFieldRef> results;
  final ValueChanged<SettingsFieldRef> onPick;

  @override
  Widget build(BuildContext context) {
    if (results.isEmpty) {
      return AppInlineNotice(
        message: context
            .tr('settings.searchNoResults')
            .replaceAll('{query}', query.trim()),
      );
    }
    return SettingsCard(
      icon: FluentIcons.search_24_regular,
      titleKey: 'settings.searchResults',
      children: <Widget>[
        for (final field in results)
          AppListRow(
            icon: field.section.icon,
            titleKey: field.labelKey,
            subtitleKey: field.section.titleKey,
            onTap: () => onPick(field),
          ),
      ],
    );
  }
}
