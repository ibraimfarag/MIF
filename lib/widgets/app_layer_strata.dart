import 'package:flutter/material.dart';
import 'package:mics_app/core/theme/app_theme.dart';
import 'package:mics_app/core/theme/tokens.dart';

import 'app_text.dart';

/// How thick a plate is, in logical pixels.
///
/// Deliberately not an [AppSpace] step: a plate is a reading, not a gutter. Thin
/// enough to sit under a line of text as data, thick enough that a layer at a
/// third shows a third — and a hairline would say "divider", which this card
/// already has one of.
const double _plateThickness = 8;

/// One stratum: a layer, the word for what it is doing, and how healthy that is.
///
/// [health] is nullable because *unknown is not zero*. A layer nobody has
/// reported draws an empty plate and the word for silence; a layer at 0 % draws
/// an empty plate and the word for stopped. They read differently and they mean
/// different things: one is a measurement, the other is a hole in the record.
@immutable
class AppStratum {
  const AppStratum({
    this.labelKey,
    this.label,
    this.statusKey,
    this.status,
    required this.health,
    this.onTap,
  })  : assert(labelKey != null || label != null,
            'a stratum needs a name: layer.l1 ... layer.l5, or a literal'),
        assert(statusKey != null || status != null,
            'a stratum needs the word for its state');

  /// The layer's name — `layer.l1` ... `layer.l5`.
  final String? labelKey;

  /// The same name as a literal, for a caller that has already translated it or
  /// for a test. [label] wins over [labelKey].
  final String? label;

  /// The word for its state. The caller picks it (`layer.active`,
  /// `layer.partial`, `layer.idle`, `common.unknown`) because only the caller
  /// knows what 0.35 means for its own layer.
  final String? statusKey;

  /// The same word as a literal. [status] wins over [statusKey].
  final String? status;

  /// 0..1, or null when nothing has reported this layer yet.
  final double? health;

  /// Where this layer's numbers live. Without one the stratum is inert rather
  /// than a dead button.
  final VoidCallback? onTap;
}

/// The L1–L5 stack: five plates whose fill is a layer's health.
///
/// A list of *controls*, not a picture of five bars. A meter nobody can follow
/// up is a decoration, and these five layers are exactly the five places a user
/// has to be able to reach — so every stratum is tappable, every one is reachable
/// with Tab and answered by Enter or Space, and every one says its name, its
/// state and its figure in a single line. The stratum is drawn *and* stated,
/// never one without the other.
class AppLayerStrata extends StatelessWidget {
  const AppLayerStrata({
    super.key,
    required this.strata,
    this.spacing = AppSpace.md,
  });

  final List<AppStratum> strata;

  /// The mortar between plates. An argument because a caller that already spaced
  /// the stack under a heading may not want the same gap twice.
  final double spacing;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        for (int i = 0; i < strata.length; i++) ...<Widget>[
          _Stratum(stratum: strata[i]),
          if (i != strata.length - 1) SizedBox(height: spacing),
        ],
      ],
    );
  }
}

class _Stratum extends StatefulWidget {
  const _Stratum({required this.stratum});

  final AppStratum stratum;

  @override
  State<_Stratum> createState() => _StratumState();
}

class _StratumState extends State<_Stratum> {
  /// Pointer over it, or reached with the keyboard. One flag for both: a reader
  /// who tabbed here and a reader who pointed here are being told the same thing
  /// — *this is what Enter will press* — so they get the same highlight.
  bool _lit = false;
  bool _down = false;

  @override
  Widget build(BuildContext context) {
    final AppStratum stratum = widget.stratum;
    final double? health = stratum.health;
    final bool enabled = stratum.onTap != null;
    final bool highlighted = enabled && _lit;
    final Duration motion = AppMotion.of(context, AppMotion.quick);
    final String label =
        appLabel(context, key: stratum.labelKey, text: stratum.label);
    final String status =
        appLabel(context, key: stratum.statusKey, text: stratum.status);
    final Color tone =
        health == null ? AppColors.muted : AppColors.healthColor(health);
    final int percent =
        health == null ? 0 : (health.clamp(0.0, 1.0) * 100).round();

    // A plate carries no text a reader could use, so the name, the state and the
    // figure are spelled out here as one line — and [excludeSemantics] keeps the
    // visible text from being announced a second time underneath it.
    return Semantics(
      label: '$label: $status',
      value: health == null ? null : '$percent%',
      button: true,
      enabled: enabled,
      excludeSemantics: true,
      child: FocusableActionDetector(
        enabled: enabled,
        mouseCursor:
            enabled ? SystemMouseCursors.click : MouseCursor.defer,
        onShowFocusHighlight: (bool shown) => setState(() => _lit = shown),
        actions: <Type, Action<Intent>>{
          ActivateIntent: CallbackAction<ActivateIntent>(
            onInvoke: (ActivateIntent _) {
              stratum.onTap?.call();
              return null;
            },
          ),
        },
        onShowHoverHighlight: (bool over) => setState(() {
          _lit = over;
          if (!over) _down = false;
        }),
        child: GestureDetector(
          // The pointer's own way in: the action above answers Enter and Space,
          // this answers a click.
          onTap: stratum.onTap,
          onTapDown: enabled ? (_) => setState(() => _down = true) : null,
          onTapUp: enabled ? (_) => setState(() => _down = false) : null,
          onTapCancel: enabled ? () => setState(() => _down = false) : null,
          child: AnimatedScale(
            scale: _down ? 0.99 : 1,
            duration: motion,
            curve: Curves.easeOut,
            child: AnimatedContainer(
              duration: motion,
              curve: Curves.easeOut,
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpace.md,
                vertical: AppSpace.sm,
              ),
              decoration: BoxDecoration(
                color: highlighted
                    ? AppColors.surfaceRaised
                    : AppColors.surface,
                borderRadius: BorderRadius.circular(AppRadius.lg),
                border: Border.all(
                  color: _lit
                      ? tone.withValues(alpha: 0.45)
                      : AppColors.border.withValues(alpha: 0.22),
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  Row(
                    children: <Widget>[
                      Expanded(
                        child: AppText.body(
                          label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      const SizedBox(width: AppSpace.md),
                      AppText.caption(status, color: tone),
                      if (health != null) ...<Widget>[
                        const SizedBox(width: AppSpace.sm),
                        // A number and not a caption, so the figures are tabular
                        // and a column of readings lines up under itself.
                        AppNumber(
                          '$percent%',
                          slot: AppTextSlot.caption,
                          color: tone,
                        ),
                      ],
                    ],
                  ),
                  const SizedBox(height: AppSpace.sm),
                  _plate(tone, percent),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// The stratum itself: the filled share is the reading, the rest is the ground
  /// it sits on.
  ///
  /// Clipped and rounded rather than mixed with an alpha, because a colour
  /// diluted over another colour is a colour nobody measured
  /// (`docs/CONTRAST.md`). Nothing and 0 % both fill nothing — the difference
  /// between them lives in the words, which is where a difference between
  /// "unknown" and "stopped" belongs.
  Widget _plate(Color tone, int percent) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(_plateThickness / 2),
      child: SizedBox(
        height: _plateThickness,
        child: percent <= 0
            ? ColoredBox(color: AppColors.surfaceSunken)
            : Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  Expanded(flex: percent, child: ColoredBox(color: tone)),
                  if (percent < 100)
                    Expanded(
                      flex: 100 - percent,
                      child: ColoredBox(color: AppColors.surfaceSunken),
                    ),
                ],
              ),
      ),
    );
  }
}
