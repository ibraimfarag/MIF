import 'package:flutter/material.dart';
import 'package:mics_app/core/theme/tokens.dart';

import 'app_text.dart';

/// The body of every screen.
///
/// It owns the page padding ([AppSpace.page]), the scroll, and the header
/// hierarchy — an optional overline, the title, an optional subtitle and a row
/// of trailing actions — so two screens cannot disagree about where a title
/// sits or how much air is above it. Sizes come from the slots
/// ([AppText.micro]/[AppText.headline]/[AppText.body]), never from numbers.
///
/// [scroll] is on because a console page is usually taller than the window; a
/// screen that hosts its own scroller (a table with a sticky header) passes
/// `scroll: false` and takes responsibility for the overflow.
class AppPage extends StatelessWidget {
  const AppPage({
    super.key,
    this.title,
    this.titleKey,
    this.subtitle,
    this.subtitleKey,
    this.eyebrow,
    this.eyebrowKey,
    this.actions = const <Widget>[],
    this.scroll = true,
    required this.child,
  }) : assert(title != null || titleKey != null,
            'a page needs a title or a titleKey');

  final String? title;
  final String? titleKey;
  final String? subtitle;
  final String? subtitleKey;
  final String? eyebrow;
  final String? eyebrowKey;
  final List<Widget> actions;
  final bool scroll;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final body = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        _PageHeader(
          title: title,
          titleKey: titleKey,
          subtitle: subtitle,
          subtitleKey: subtitleKey,
          eyebrow: eyebrow,
          eyebrowKey: eyebrowKey,
          actions: actions,
        ),
        AppSpace.gapXl,
        child,
      ],
    );
    if (!scroll) return Padding(padding: AppSpace.page, child: body);
    return SingleChildScrollView(padding: AppSpace.page, child: body);
  }
}

class _PageHeader extends StatelessWidget {
  const _PageHeader({
    required this.title,
    required this.titleKey,
    required this.subtitle,
    required this.subtitleKey,
    required this.eyebrow,
    required this.eyebrowKey,
    required this.actions,
  });

  final String? title;
  final String? titleKey;
  final String? subtitle;
  final String? subtitleKey;
  final String? eyebrow;
  final String? eyebrowKey;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final hasEyebrow = eyebrow != null || eyebrowKey != null;
    final hasSubtitle = subtitle != null || subtitleKey != null;
    final heading = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        if (hasEyebrow) ...<Widget>[
          AppText.micro(appLabel(context, key: eyebrowKey, text: eyebrow)),
          AppSpace.gapXs,
        ],
        AppText.headline(appLabel(context, key: titleKey, text: title)),
        if (hasSubtitle) ...<Widget>[
          AppSpace.gapXs,
          AppText.body(appLabel(context, key: subtitleKey, text: subtitle)),
        ],
      ],
    );
    if (actions.isEmpty) return heading;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Expanded(child: heading),
        AppSpace.gapHLg,
        Wrap(spacing: AppSpace.md, children: actions),
      ],
    );
  }
}

/// An in-page section title: the smaller heading that separates blocks inside a
/// page (a `AppPage`'s title is the page, this is the section). An optional
/// [caption] carries the one-line explanation, and [action] the one control
/// that belongs to the whole section.
class AppSectionHeader extends StatelessWidget {
  const AppSectionHeader({
    super.key,
    this.title,
    this.titleKey,
    this.caption,
    this.captionKey,
    this.action,
  }) : assert(title != null || titleKey != null,
            'a section header needs a title or a titleKey');

  final String? title;
  final String? titleKey;
  final String? caption;
  final String? captionKey;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final hasCaption = caption != null || captionKey != null;
    final heading = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        AppText.title(appLabel(context, key: titleKey, text: title)),
        if (hasCaption) ...<Widget>[
          AppSpace.gapXs,
          AppText.caption(appLabel(context, key: captionKey, text: caption)),
        ],
      ],
    );
    if (action == null) return heading;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Expanded(child: heading),
        AppSpace.gapHLg,
        action!,
      ],
    );
  }
}

/// A responsive two-column layout: [primary] is the main column and
/// [secondary] the supporting one, and below [AppBreak.medium] they stack.
///
/// The gutter is [AppSpace.xxxl] in both directions, so a page reads the same
/// whether the columns sit side by side or one above the other.
class AppSplit extends StatelessWidget {
  const AppSplit({
    super.key,
    required this.primary,
    required this.secondary,
    this.primaryFlex = 2,
    this.secondaryFlex = 1,
  });

  final Widget primary;
  final Widget secondary;
  final int primaryFlex;
  final int secondaryFlex;

  @override
  Widget build(BuildContext context) {
    if (context.isMedium) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          primary,
          const SizedBox(height: AppSpace.xxxl),
          secondary,
        ],
      );
    }
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Expanded(flex: primaryFlex, child: primary),
        const SizedBox(width: AppSpace.xxxl),
        Expanded(flex: secondaryFlex, child: secondary),
      ],
    );
  }
}
