import 'package:flutter/material.dart';
import 'package:mics_app/core/theme/app_theme.dart';
import 'package:mics_app/core/theme/tokens.dart';

import 'app_layer_depth.dart';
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
    this.id,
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

  /// The layer's own identifier, `L1` ... `L5`, when the caller has one.
  ///
  /// Printed ahead of the name and announced with it, so a line of five reads as
  /// a table of layers rather than five names: the id is how the rail, the packs
  /// (`layer.l1`) and the routes already name this layer, and it is not a
  /// translation — it stays `L1` in every language.
  final String? id;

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

/// One stratum drawn on its own: the id, the name, the state and the plate.
///
/// The dashboard's hero ([AppPostureBlock]) lays these out — one reading per
/// layer, each a way in — so the plate lives here, public, next to the data it
/// draws ([AppStratum]) rather than inside the block: the widget tests drive a
/// single plate to pin its contract (every plate drawn *and* stated in one line,
/// a control when it has somewhere to go and inert when it does not), which is
/// cheaper and sharper than reading the same rules off a composed hero.
class AppStratumPlate extends StatefulWidget {
  const AppStratumPlate({super.key, required this.stratum, this.framed = true});

  final AppStratum stratum;

  /// Whether the plate draws its own ground and edge.
  ///
  /// True when it is the surface a reading sits on. False inside a card
  /// ([AppLayerCard]): the card is the frame then, and a plate that drew a
  /// second one would be two panels nested in each other. What it keeps
  /// either way is its own highlight — the light that says *this is what Enter
  /// will press* — so the hover and focus treatment is one behaviour, not two.
  final bool framed;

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
    // Where the ring this plate stands on has set it back, if it stands on one.
    final double groundLoss = AppLayerDepthScope.of(context);
    final int percent =
        health == null ? 0 : (health.clamp(0.0, 1.0) * 100).round();
    // What the layer reported, in its own units: the engine's figure when it
    // gave one, else the share as a percentage, else nothing at all.
    final String? reading = stratum.figure ?? (health == null ? null : '$percent%');
    // The id leads the line, and leads it in the announcement too: it is how the
    // rail, the packs and the routes name this layer, so a reader who hears
    // "L1 Network Gate: active" can go straight to it.
    final String? id = stratum.id;

    // A plate carries no text a reader could use, so the id, the name, the state
    // and the figure are spelled out here as one line — and [excludeSemantics]
    // keeps the visible text from being announced a second time underneath it.
    return Semantics(
      label: '${id == null ? '' : '$id '}$label: $status',
      value: reading,
      button: true,
      enabled: enabled,
      // [excludeSemantics] drops the child's own semantics — its tap action
      // included — so the node has to carry the action itself. Without this a
      // reader is told "button, enabled" and has nothing to activate.
      onTap: enabled ? stratum.onTap : null,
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
                // Frameless, the ground is only ever the highlight: the card
                // underneath is what the row sits on. Framed, it is also the
                // ground the ring has set it on: sunk toward the page by the cue
                // it was handed, and no further — the words on it keep full ink.
                color: highlighted
                    ? AppColors.surfaceRaised
                    : (widget.framed
                          ? Color.lerp(
                              AppColors.surface,
                              AppColors.background,
                              groundLoss,
                            )!
                          : null),
                borderRadius: BorderRadius.circular(AppRadius.lg),
                border: widget.framed
                    ? Border.all(
                        // A highlight the reader raised themselves stays at its
                        // own ink, pointer and keyboard alike; the edge at rest
                        // dissolves into the ground it is standing on.
                        color: _lit
                            ? tone.withValues(alpha: 0.45)
                            : Color.lerp(
                                AppColors.border.withValues(alpha: 0.22),
                                AppColors.surface,
                                groundLoss,
                              )!,
                      )
                    : null,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  Row(
                    children: <Widget>[
                      if (id != null) ...<Widget>[
                        // The id is data, not a state: a quiet label ahead of the
                        // name, in the slot the reader scans first.
                        AppText.caption(id, color: AppColors.muted),
                        const SizedBox(width: AppSpace.sm),
                      ],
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
