import 'package:flutter/material.dart';
import 'package:mics_app/core/theme/tokens.dart';

import 'app_layer_strata.dart';
import 'app_score.dart';

/// Below this the ring and the plates stop sharing a row and stack instead.
///
/// The number is the arithmetic of the widest row the block ever draws: two
/// plate columns that still show a name, a plate and a state without wrapping
/// (~200 each), the ring at its default size, and the gaps between them. Narrower
/// than that and the columns would clip the reading rather than the layout, so
/// the ring goes on top and the five plates queue up under it.
const double _sideBySideWidth = 640;

/// How big the score is when the block is the dashboard's hero. The layers are
/// the detail; the score is the headline.
const double _heroRingSize = AppSpace.giant * 4;

/// The protection block: **the score in the middle of the card and the five
/// layers around it.**
///
/// The old hero split the card in two — score on one side, layer health on the
/// other — which said the two were separate readings and left the score with no
/// place to belong. Here the score *is* the centre: on a wide card the plates
/// flank the ring (L1–L3 down the leading side, L4–L5 down the trailing one), so
/// the ring lands in the middle of the block horizontally; on a narrow one the
/// plates queue under a centred ring. Either way [strata] is read in layer order
/// — L1 first, L5 last — and the score is read between L3 and L4, where it sits.
///
/// This widget draws and arranges; it does not decide. [score] and every
/// stratum's `health` are computed by the caller from live subsystem state, so
/// the ring and the plates can only ever tell one story.
class AppPostureBlock extends StatelessWidget {
  const AppPostureBlock({
    super.key,
    required this.score,
    required this.strata,
    this.captionKey,
    this.caption,
    this.verdictKey,
    this.verdict,
    this.header,
    this.note,
    this.ringSize = _heroRingSize,
    this.strokeWidth = AppSpace.lg,
    this.spacing = AppSpace.md,
  }) : assert(strata.length == 5, 'the posture block is the five layers, L1–L5');

  /// 0..100. The ring clamps what it is given, so a bad number can not blank the
  /// hero — it just reads as a bad score.
  final int score;

  /// The five layers in order, L1 first. Each one carries its own name, its own
  /// word for its state and its own health (or `null` when nothing has reported
  /// it yet).
  final List<AppStratum> strata;

  final String? captionKey;
  final String? caption;

  /// The word under the number. Left unset, the ring picks the verdict its own
  /// colour implies, so the two can not disagree.
  final String? verdictKey;
  final String? verdict;

  /// Sits above the block — where a caller puts the section's own title, a
  /// timestamp, or a refresh.
  final Widget? header;

  /// Sits under the plates — where a caller says why a layer is silent, or when
  /// live state has not arrived at all.
  final Widget? note;

  final double ringSize;
  final double strokeWidth;

  /// The gap between a plate and its neighbour, and between a plate column and
  /// the ring.
  final double spacing;

  @override
  Widget build(BuildContext context) {
    final Widget ring = AppScoreRing(
      score: score,
      captionKey: captionKey,
      caption: caption,
      verdictKey: verdictKey,
      verdict: verdict,
      variant: AppRingVariant.shield,
      size: ringSize,
      strokeWidth: strokeWidth,
    );

    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        // A column of plates wide enough for its own line of text, and a ring
        // that keeps its size: below [_sideBySideWidth] they would be fighting
        // for the same pixels, so they stop sharing a row.
        final bool sideBySide = constraints.maxWidth >= _sideBySideWidth;
        final Widget layers = sideBySide
            ? Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: <Widget>[
                  // Leading column first in the child list, so it is also read
                  // first: layer order survives the rearrangement, in both
                  // directions, because the Row flips itself for RTL.
                  Expanded(child: _column(context, strata.sublist(0, 3))),
                  SizedBox(width: spacing * 2),
                  ring,
                  SizedBox(width: spacing * 2),
                  Expanded(child: _column(context, strata.sublist(3))),
                ],
              )
            : Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  Center(child: ring),
                  SizedBox(height: spacing * 2),
                  _column(context, strata),
                ],
              );

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            if (header != null) ...<Widget>[header!, SizedBox(height: spacing)],
            layers,
            if (note != null) ...<Widget>[SizedBox(height: spacing), note!],
          ],
        );
      },
    );
  }

  /// A run of plates, vertically centred so a short column of two lines up with
  /// a long one of three instead of hanging off the top of the block.
  Widget _column(BuildContext context, List<AppStratum> plates) {
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        for (int i = 0; i < plates.length; i++) ...<Widget>[
          AppStratumPlate(stratum: plates[i]),
          if (i != plates.length - 1) SizedBox(height: spacing),
        ],
      ],
    );
  }
}
