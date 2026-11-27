import 'package:flutter/material.dart';
import 'package:mics_app/core/theme/app_theme.dart';
import 'package:mics_app/core/theme/tokens.dart';

import 'app_text.dart';

/// A quick action: an icon in a tinted well with its label under it.
///
/// The dashboard's answer to "what do I do now?" — the report says what is
/// wrong, and this row is where the user goes next. Every tile names its
/// destination with the same key the rail uses (`nav.*`), so a tile and the
/// rail entry it opens can never drift apart, and a tile with no [onTap] is
/// inert rather than a dead button.
///
/// Motion is feedback only: a 2 % lift on hover, a 3 % dip while pressed, both
/// through [AppMotion.of], so reduced-motion users get a colour change instead
/// of movement.
class AppActionTile extends StatefulWidget {
  const AppActionTile({
    super.key,
    this.label,
    this.labelKey,
    required this.icon,
    this.accent,
    this.onTap,
  }) : assert(label != null || labelKey != null,
            'a tile needs a label or a labelKey');

  final String? label;
  final String? labelKey;
  final IconData icon;

  /// The tile's colour. Defaults to the palette accent; pass a semantic colour
  /// ([AppColors.orange] for a scan that changes nothing, and so on).
  final Color? accent;
  final VoidCallback? onTap;

  @override
  State<AppActionTile> createState() => _AppActionTileState();
}

class _AppActionTileState extends State<AppActionTile> {
  bool _hover = false;
  bool _down = false;

  @override
  Widget build(BuildContext context) {
    final Color accent = widget.accent ?? AppColors.cyan;
    final bool enabled = widget.onTap != null;
    final bool lit = enabled && _hover;
    final String text = appLabel(context, key: widget.labelKey, text: widget.label);
    final Duration motion = AppMotion.of(context, AppMotion.quick);

    // [excludeSemantics] because the label above already says the tile's name:
    // without it a reader announces "Later, Later" from the visible text. It also
    // drops the child's tap action, so the node carries the action itself.
    return Semantics(
      button: true,
      enabled: enabled,
      onTap: enabled ? widget.onTap : null,
      excludeSemantics: true,
      label: text,
      child: MouseRegion(
        cursor: enabled ? SystemMouseCursors.click : MouseCursor.defer,
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() {
          _hover = false;
          _down = false;
        }),
        child: GestureDetector(
          onTapDown: enabled ? (_) => setState(() => _down = true) : null,
          onTapUp: enabled ? (_) => setState(() => _down = false) : null,
          onTapCancel: enabled ? () => setState(() => _down = false) : null,
          onTap: widget.onTap,
          child: AnimatedScale(
            scale: _down ? 0.97 : (lit ? 1.02 : 1),
            duration: motion,
            curve: Curves.easeOut,
            child: AnimatedContainer(
              duration: motion,
              curve: Curves.easeOut,
              padding: const EdgeInsets.symmetric(
                  vertical: AppSpace.lg, horizontal: AppSpace.md),
              decoration: BoxDecoration(
                color: lit ? AppColors.surfaceRaised : AppColors.surface,
                borderRadius: BorderRadius.circular(AppRadius.lg),
                // No edge, hover or not: the tile's ground already lifts on hover
                // and its label brightens, and a 1 px box around a tile that sits
                // on a card is chrome on chrome. The lit state used to tint its
                // edge with [accent] as well — that edge is what a dashboard full
                // of tiles turns into a grid of coloured boxes.
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Container(
                    width: AppSpace.giant,
                    height: AppSpace.giant,
                    decoration: BoxDecoration(
                      color: accent.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(AppRadius.md),
                    ),
                    child: Icon(widget.icon, size: AppSpace.xxl, color: accent),
                  ),
                  AppSpace.gapMd,
                  AppText.label(
                    text,
                    color: lit ? AppColors.textStrong : AppColors.text,
                    textAlign: TextAlign.center,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A row of [AppActionTile]s, equal width, in the reading order of the locale.
class AppActionBar extends StatelessWidget {
  const AppActionBar({super.key, required this.actions});

  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    // [IntrinsicHeight] because [CrossAxisAlignment.stretch] is what keeps the
    // tiles the same height when one label wraps, and stretch needs a bounded
    // height — a bar sitting in a Column has none to offer.
    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          for (int i = 0; i < actions.length; i++) ...<Widget>[
            if (i > 0) AppSpace.gapHMd,
            Expanded(child: actions[i]),
          ],
        ],
      ),
    );
  }
}