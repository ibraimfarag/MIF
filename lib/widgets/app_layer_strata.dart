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
    this.figure,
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
  ///
  /// A share, not a score: it is what the layer itself measured, so a plate draws
  /// a bar for it. Layers that only ever report a *state* — a guard loop running
  /// or not, a scanner scheduled every 24 h — leave this null and give [figure]
  /// instead, because half of a bar nobody measured is a number the engine never
  /// said.
  final double? health;

  /// The layer's own number, already formatted by the caller: `12`, `ETW`,
  /// `24h`. Shown where the share would be; [figure] wins over the percentage
  /// read off [health].
  final String? figure;

  /// Where this layer's numbers live. Without one the stratum is inert rather
  /// than a dead button.
  final VoidCallback? onTap;
}

/// One stratum drawn on its own: the name, the state and the plate.
///
/// The dashboard's hero ([AppPostureBlock]) lays these out — one reading per
/// layer, each a way in — so the plate lives here, public, next to the data it
/// draws ([AppStratum]) rather than inside the block: the widget tests drive a
/// single plate to pin its contract (every plate drawn *and* stated in one line,
/// a control when it has somewhere to go and inert when it does not), which is
/// cheaper and sharper than reading the same rules off a composed hero.
class AppStratumPlate extends StatefulWidget {
  const AppStratumPlate({super.key, required this.stratum});

  final AppStratum stratum;

  @override
  State<AppStratumPlate> createState() => AppStratumPlateState();
}

class AppStratumPlateState extends State<AppStratumPlate> {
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
    // What the layer reported, in its own units: the engine's figure when it
    // gave one, else the share as a percentage, else nothing at all.
    final String? reading = stratum.figure ?? (health == null ? null : '$percent%');

    // A plate carries no text a reader could use, so the name, the state and the
    // figure are spelled out here as one line — and [excludeSemantics] keeps the
    // visible text from being announced a second time underneath it.
    return Semantics(
      label: '$label: $status',
      value: reading,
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
                      if (reading != null) ...<Widget>[
                        const SizedBox(width: AppSpace.sm),
                        // A number and not a caption, so the figures are tabular
                        // and a column of readings lines up under itself.
                        AppNumber(
                          reading,
                          slot: AppTextSlot.caption,
                          color: tone,
                        ),
                      ],
                    ],
                  ),
                  // Only a layer that measured a share gets a plate: an empty
                  // bar under the word "active" is a zero the engine never said.
                  if (health != null) ...<Widget>[
                    const SizedBox(height: AppSpace.sm),
                    _plate(tone, percent),
                  ],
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
  /// (`docs/CONTRAST.md`). This is only ever drawn for a share the layer
  /// reported: a measured 0 fills nothing, and a layer that reported no share
  /// carries no plate at all rather than a bar saying zero.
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
