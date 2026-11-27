import 'package:flutter/material.dart';
import 'package:mics_app/core/theme/app_theme.dart';
import 'package:mics_app/core/theme/tokens.dart';

import 'app_text.dart';

/// Which of the three grounds a card sits on. Depth in this UI is a ground and,
/// where the ground is not enough to separate the card from what it sits on, a
/// 1 px edge — never a shadow.
enum AppCardVariant {
  /// On the page: `AppColors.surface`.
  surface,

  /// Floating above a card: `AppColors.surfaceRaised`.
  raised,

  /// A recessed well: `AppColors.surfaceSunken`.
  sunken,
}

/// The surface primitive: a rounded panel on one of the three grounds.
///
/// Every screen's card, stat tile, settings group and detail pane is one of
/// these, so radius, edge and ground cannot drift between them. It never
/// draws a shadow — [variant] carries the depth instead.
///
/// A tappable card ([onTap] set) adds ink, a pointer cursor and a
/// [AppColors.surfaceRaised] hover ground, and its selected state paints
/// [AppColors.accentWash]. The ground change animates through
/// [AppMotion.of], so a reduced-motion platform gets an instant switch.
class AppCard extends StatefulWidget {
  const AppCard({
    super.key,
    this.variant = AppCardVariant.surface,
    this.tight = false,
    this.onTap,
    this.selected = false,
    this.borderColor,
    this.padding,
    required this.child,
  });

  final AppCardVariant variant;

  /// Dense padding for a row-like card, `AppSpace.cardTight` instead of the
  /// full `AppSpace.card`.
  final bool tight;
  final VoidCallback? onTap;
  final bool selected;
  final Color? borderColor;
  final EdgeInsetsGeometry? padding;
  final Widget child;

  @override
  State<AppCard> createState() => _AppCardState();
}

class _AppCardState extends State<AppCard> {
  bool _hovered = false;

  Color get _base => switch (widget.variant) {
        AppCardVariant.surface => AppColors.surface,
        AppCardVariant.raised => AppColors.surfaceRaised,
        AppCardVariant.sunken => AppColors.surfaceSunken,
      };

  Color get _ground {
    if (widget.selected) return AppColors.accentWash;
    if (_hovered && widget.onTap != null) return AppColors.surfaceRaised;
    return _base;
  }

  /// The card's edge. A caller's own colour always wins — a state card in red,
  /// green or cyan is carrying information, not chrome. Otherwise the palette
  /// decides ([AppColors.cardEdge]), which is off in both modes: the ground alone
  /// separates the card from the page, and an outline around every block is what a
  /// screen of outlined blocks looks like.
  BorderSide get _edge {
    final own = widget.borderColor;
    if (own != null) return BorderSide(color: own);
    if (!AppColors.cardEdge) return BorderSide.none;
    return BorderSide(color: AppColors.border);
  }

  @override
  Widget build(BuildContext context) {
    final padding =
        widget.padding ?? (widget.tight ? AppSpace.cardTight : AppSpace.card);
    final content = Padding(padding: padding, child: widget.child);
    return TweenAnimationBuilder<Color?>(
      tween: ColorTween(end: _ground),
      duration: AppMotion.of(context, AppMotion.quick),
      curve: AppMotion.standard,
      builder: (BuildContext context, Color? color, Widget? child) => Material(
        color: color,
        elevation: 0,
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: AppRadius.borderLg,
          side: _edge,
        ),
        child: child,
      ),
      child: widget.onTap == null
          ? content
          : InkWell(
              onTap: widget.onTap,
              onHover: (bool hovering) => setState(() => _hovered = hovering),
              // The ground is animated by the builder above, so the ink layer
              // stays clear; only the splash and highlight are visible.
              hoverColor: Colors.transparent,
              mouseCursor: SystemMouseCursors.click,
              child: content,
            ),
    );
  }
}

/// A card's own title row: the title slot, an optional muted subtitle, and a
/// trailing cluster of controls.
class AppCardHeader extends StatelessWidget {
  const AppCardHeader({
    super.key,
    this.title,
    this.titleKey,
    this.subtitle,
    this.subtitleKey,
    this.trailing = const <Widget>[],
  }) : assert(title != null || titleKey != null,
            'a card header needs a title or a titleKey');

  final String? title;
  final String? titleKey;
  final String? subtitle;
  final String? subtitleKey;
  final List<Widget> trailing;

  @override
  Widget build(BuildContext context) {
    final hasSubtitle = subtitle != null || subtitleKey != null;
    final heading = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        AppText.title(appLabel(context, key: titleKey, text: title)),
        if (hasSubtitle) ...<Widget>[
          AppSpace.gapXs,
          AppText.caption(appLabel(context, key: subtitleKey, text: subtitle)),
        ],
      ],
    );
    if (trailing.isEmpty) return heading;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Expanded(child: heading),
        AppSpace.gapHLg,
        Wrap(spacing: AppSpace.md, children: trailing),
      ],
    );
  }
}
