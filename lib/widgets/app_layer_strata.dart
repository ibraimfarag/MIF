import 'package:flutter/material.dart';
import 'package:mics_app/core/theme/app_theme.dart';
import 'package:mics_app/core/theme/tokens.dart';

import 'app_layer_depth.dart';
import 'app_layer_icons.dart';
import 'app_text.dart';

/// One measured reading on a stratum: what it counts, the figure itself, and
/// the direction a rate moves in.
///
/// The [value] is already formatted by the caller (`9.0 MB/s`, `2`, `24h`) —
/// the plate draws it, it does not compute it. [arrow] is the direction the
/// reading moves in (`↓` bytes arriving, `↑` bytes leaving): a direction that
/// was measured, printed in the same pair in both languages so a figure reads
/// the same on the Arabic and the English card.
@immutable
class AppStratumMetric {
  const AppStratumMetric({
    this.labelKey,
    this.label,
    required this.value,
    this.arrow,
  }) : assert(labelKey != null || label != null,
            'a metric needs a name: a pack key or a literal');

  /// The pack key that names the reading (`layer.download`).
  final String? labelKey;

  /// The same name as a literal, for a caller that has already translated it
  /// or for a test. [label] wins over [labelKey].
  final String? label;

  /// The figure itself. A `0` here is real: the call succeeded and counted
  /// none, and printing it claims a measurement that actually happened.
  final String value;

  /// The measured direction, when the reading has one.
  final String? arrow;
}

/// One stratum: a layer, the word for what it is doing, and the readings the
/// engine published for it.
///
/// [health] is nullable because *unknown is not zero*. It decides only the
/// tone a layer's state is drawn in — nothing prints a percentage off it any
/// more, because a share built from a state word is a number nobody measured.
@immutable
class AppStratum {
  const AppStratum({
    this.id,
    this.labelKey,
    this.label,
    this.statusKey,
    this.status,
    required this.health,
    this.metrics = const <AppStratumMetric>[],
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
  /// knows what the state means for its own layer.
  final String? statusKey;

  /// The same word as a literal. [status] wins over [statusKey].
  final String? status;

  /// 0..1, or null when nothing has reported this layer yet.
  ///
  /// The word's own tone: the hue the layer's state is drawn in. It is not a
  /// share — no bar fills by it and no percentage is read off it.
  final double? health;

  /// The layer's readings, in the order the card prints them: the engine's own
  /// counts and rates, each one measured. A stratum with none shows none — the
  /// state word covers a layer that published nothing to read.
  final List<AppStratumMetric> metrics;

  /// Where this layer's numbers live. Without one the stratum is inert rather
  /// than a dead button.
  final VoidCallback? onTap;
}

/// Whether a layer's own state word says it is working: `active`, `partial`
/// and `watching` move; `idle` and `unknown` hold the rest pose (D-070). The
/// words map onto the health ladder the tone is drawn from (`active` 1,
/// `watching` 0.75, `partial` 0.5, `idle` 0.1, `unknown` null), and the
/// boundary between `partial` and `idle` is 0.5 — read here so a card's icon
/// and its chip can never disagree about the layer: an icon that sweeps while
/// the chip says idle is claiming work nobody did.
bool appLayerMoving(AppStratum stratum) => (stratum.health ?? 0) >= 0.5;

/// One stratum drawn on its own: the id, the name, the state and the readings.
///
/// The dashboard's hero ([AppPostureBlock]) lays these out — one reading per
/// layer, each a way in — so the plate lives here, public, next to the data it
/// draws ([AppStratum]) rather than inside the block: the widget tests drive a
/// single plate to pin its contract (every plate drawn *and* stated, a control
/// when it has somewhere to go and inert when it does not), which is cheaper
/// and sharper than reading the same rules off a composed hero.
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
    // What the layer measured, and nothing else: the engine's own readings, in
    // the order the caller gave them. A plate with no readings prints no number
    // — a share read off a state word is a figure nobody measured, and the
    // state word is where that silence lives.
    final List<AppStratumMetric> metrics = stratum.metrics;
    // The id leads the line, and leads it in the announcement too: it is how the
    // rail, the packs and the routes name this layer, so a reader who hears
    // "L1 Network Gate: active" can go straight to it.
    final String? id = stratum.id;
    // The readings are announced name first, so the value is never a bare
    // number: "download 9.0 MB/s" rather than "9.0 MB/s" of unknown what.
    final String reading = <String>[
      for (final AppStratumMetric metric in metrics)
        '${appLabel(context, key: metric.labelKey, text: metric.label)} '
            '${metric.value}',
    ].join(', ');

    // A plate carries no text a reader could use, so the id, the name, the state
    // and the readings are spelled out here — and [excludeSemantics] keeps the
    // visible text from being announced a second time underneath it.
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
                vertical: AppSpace.xs,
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
                  // The header line: the layer's drawn icon in its tile, the id,
                  // the name, and the state as a chip. One line — this is the
                  // line a column of five cards scans, so everything on it is
                  // identity and state, and the readings live under it.
                  Row(
                    children: <Widget>[
                      if (id != null) ...<Widget>[
                        AppLayerIconTile(
                          layer: appLayerIconOf(id),
                          tone: tone,
                          running: appLayerMoving(stratum),
                        ),
                        const SizedBox(width: AppSpace.sm),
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
                      _stateChip(status, tone, health),
                    ],
                  ),
                  // The readings the engine published, on one line under the
                  // header: name first, figure second, so a value is never a
                  // bare number of unknown what. A [Wrap], because a card has
                  // only the width it is given — the line gives way rather than
                  // clip, and no reading is dropped to fit.
                  if (metrics.isNotEmpty) ...<Widget>[
                    const SizedBox(height: AppSpace.xs),
                    Wrap(
                      spacing: AppSpace.lg,
                      runSpacing: AppSpace.xs,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: <Widget>[
                        for (final AppStratumMetric metric in metrics)
                          _metric(metric),
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// One reading on the figures line: its name in the caption ink, its figure
  /// in the body ink beside it.
  ///
  /// The figure is an [AppNumber] — tabular, and forced LTR, so a digit run is
  /// read the same way in Arabic and a column of readings lines up under
  /// itself. The arrow rides with the figure it names, inside that same
  /// left-to-right run.
  Widget _metric(AppStratumMetric metric) {    return Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Flexible(
          child: AppText.caption(
            appLabel(context, key: metric.labelKey, text: metric.label),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        const SizedBox(width: AppSpace.xs),
        AppNumber(
          metric.arrow == null ? metric.value : '${metric.arrow} ${metric.value}',
          slot: AppTextSlot.caption,
          color: AppColors.text,
        ),
      ],
    );
  }

  /// The state chip at the end of the header line: a dot in the state's tone,
  /// the state's word, on the wash that tone pairs with.
  ///
  /// The ground follows the same ladder the tone does — the tone is
  /// [AppColors.healthColor]'s green, orange or muted, and each pairs with the
  /// wash the palette has measured for it, the muted word on the sunken well.
  /// A chip and not a bare word because the state is the one thing on the
  /// header line that is a *status*: it earns the ground the other words
  /// deliberately do not have.
  Widget _stateChip(String status, Color tone, double? health) {
    final Color ground = health == null
        ? AppColors.surfaceSunken
        : health >= 0.9
            ? AppColors.successWash
            : AppColors.warningWash;
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpace.md,
        vertical: AppSpace.xs,
      ),
      decoration: BoxDecoration(color: ground, borderRadius: AppRadius.borderXs),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Container(
            width: AppSpace.sm,
            height: AppSpace.sm,
            decoration: BoxDecoration(color: tone, shape: BoxShape.circle),
          ),
          const SizedBox(width: AppSpace.xs),
          Text(
            status,
            style: context.textTheme.labelMedium!.copyWith(color: tone),
          ),
        ],
      ),
    );
  }
}
