import 'package:flutter/material.dart';
import 'package:mics_app/core/theme/app_theme.dart';
import 'package:mics_app/core/theme/tokens.dart';
import 'package:mics_app/widgets/widgets.dart';

/// One group of settings: a card with an icon, a name, and the fields below it.
class SettingsCard extends StatelessWidget {
  const SettingsCard({
    super.key,
    required this.icon,
    required this.titleKey,
    this.captionKey,
    required this.children,
  });

  final IconData icon;
  final String titleKey;
  final String? captionKey;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final rows = <Widget>[];
    for (var i = 0; i < children.length; i++) {
      if (i > 0) rows.add(AppSpace.gapLg);
      rows.add(children[i]);
    }
    return Material(
      color: AppTheme.isDark ? AppColors.surface : AppColors.surfaceSunken,
      clipBehavior: Clip.antiAlias,
      shape: const RoundedRectangleBorder(
        borderRadius: AppRadius.borderXxl,
      ),
      child: Padding(
        padding: const EdgeInsets.all(AppSpace.xxl),
        child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Icon(icon, size: AppIconSize.sm, color: AppColors.muted),
              AppSpace.gapMd,
              Expanded(
                child: AppSectionHeader(
                  titleKey: titleKey,
                  captionKey: captionKey,
                ),
              ),
            ],
          ),
          AppSpace.gapXl,
          ...rows,
        ],
        ),
      ),
    );
  }
}

/// The wrapper every field wears.
///
/// It carries the field's [id] — the same id the search index uses — and, when
/// the user arrived here from a search result, paints the field and scrolls it
/// into view. A search that only switches section and leaves the user to find the
/// field is a search that did half the job.
class SettingsField extends StatefulWidget {
  const SettingsField({
    super.key,
    required this.id,
    this.highlighted = false,
    required this.child,
  });

  final String id;

  /// True while this field is the one a search result pointed at.
  final bool highlighted;

  final Widget child;

  @override
  State<SettingsField> createState() => _SettingsFieldState();
}

class _SettingsFieldState extends State<SettingsField> {
  final GlobalKey _anchor = GlobalKey();

  @override
  void initState() {
    super.initState();
    if (widget.highlighted) _reveal();
  }

  @override
  void didUpdateWidget(SettingsField old) {
    super.didUpdateWidget(old);
    if (widget.highlighted && !old.highlighted) _reveal();
  }

  /// Brings the field into view once it is laid out. The page owns the scroll
  /// view, so this asks whichever one is above it — no scroll offset is written
  /// down here.
  void _reveal() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final anchor = _anchor.currentContext;
      if (!mounted || anchor == null) return;
      Scrollable.ensureVisible(
        anchor,
        alignment: 0.1,
        duration: AppMotion.of(context, AppMotion.calm),
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedContainer(
      key: _anchor,
      duration: AppMotion.of(context, AppMotion.quick),
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpace.sm,
        vertical: AppSpace.xs,
      ),
      decoration: BoxDecoration(
        color: widget.highlighted ? AppColors.accentWash : Colors.transparent,
        borderRadius: AppRadius.borderMd,
        border: Border.all(
          color: widget.highlighted ? AppColors.cyan : Colors.transparent,
        ),
      ),
      child: widget.child,
    );
  }
}

/// A [SettingsField] built from the id and the page's highlight id, so a section
/// reads as a list of fields rather than a list of wrappers.
Widget settingsField({
  required String id,
  required String? highlight,
  required Widget child,
}) {
  return SettingsField(id: id, highlighted: highlight == id, child: child);
}

/// A snack bar from a section action that calls the engine directly.
///
/// The messenger is passed in rather than taken from a context here: every
/// caller captures it before its first `await`, so no `BuildContext` is touched
/// after an async gap.
void showSettingsSnack(
  ScaffoldMessengerState messenger,
  String message, {
  bool error = false,
}) {
  messenger.showSnackBar(SnackBar(
    content: Text(message, maxLines: 3, overflow: TextOverflow.ellipsis),
    backgroundColor: error ? AppColors.red.withValues(alpha: 0.85) : null,
  ));
}
