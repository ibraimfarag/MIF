import 'package:flutter/material.dart';
import 'package:mics_app/core/theme/tokens.dart';

import 'app_layer_card.dart';
import 'app_layer_orbit.dart';
import 'app_layer_strata.dart';
import 'app_score.dart';

/// Below this the shield and the column of layer cards stop sharing a row.
///
/// Two bounds meet here, and the wider one wins.
///
/// The ring is a fixed [_heroRingSize] sitting on [_ringFlex] of the row, so the
/// row can be no narrower than `200 / 0.4` = 500 px before the ring is squeezed
/// rather than centred. The cards take the other 60 %, and each of the five has to
/// show a whole line — id, name, state word, figure — so the bound that decides is
/// the longest name: measured on the five real names of both packs, in the
/// widget-test font (wider than `Cairo`, so the number errs on the safe side), the
/// card column clips `محركات الملفات` at 580 px and holds it at 600, where a card
/// is 350 px wide and its name has 334 of them. Narrower than that the row would
/// clip the reading rather than the layout, so the ring goes on top and the five
/// cards queue under it, full width.
///
/// This is the lower of the block's two bounds. The upper one is [AppBreak.compact],
/// and above it the row becomes [AppLayerOrbit]: there the five plates are no longer
/// read one under the next, so what decides the width is the room an orbit needs.
const double _sideBySideWidth = 600;

/// How the row is split when it is side by side: the score's share of the width
/// and the layers' share. The score is the headline, so it gets the bigger half of
/// the *attention* and the smaller half of the width; the five cards need room for
/// a line each, and are read one under the next.
const int _ringFlex = 2;
const int _cardsFlex = 3;

/// How big the score is when the block is the dashboard's hero. The layers are
/// the detail; the score is the headline.
const double _heroRingSize = AppSpace.giant * 5;

/// The protection block: **the shield, and the five layers it is a verdict on.**
///
/// The score leads the row and the layers follow it, in the order the two are
/// read: on a wide card the shield sits on the leading side with the five layers
/// stacked as cards ([AppLayerCard]) in the remaining width, so L1 is the top
/// card and L5 the bottom one. On a narrow one the ring goes on top and the same
/// five cards queue under it, top to bottom. The row is a `Row`, so it mirrors
/// itself for RTL: in Arabic the shield leads on the right and the cards follow on
/// the left, and the layer order is still the reading order in both.
///
/// What the score is *not* is a bare number in the middle of the block. The old
/// hero split the card in two and left the score with no place to belong; the
/// arrangement that replaced it is a list, and a card with the room for it closes
/// that list into a ring. [AppLayerOrbit] puts the shield at the centre of its own
/// space with one plate per layer around it, so the number is still read first and
/// the five readings are still drawn in order. Below [AppBreak.compact] there is no
/// room for the ring and the list comes back: plates beside the shield, and under it
/// when the card is narrower still.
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
    this.l1Pace = 0,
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

  /// Sits under the cards — where a caller says why a layer is silent, or when
  /// live state has not arrived at all.
  final Widget? note;

  final double ringSize;
  final double strokeWidth;

  /// The gap between a card and its neighbour, and between the cards' column and
  /// the ring.
  final double spacing;

  /// The L1 link's measured utilization (0..1), painted into the rig's beacon
  /// when the layers ride the ring. Zero is a resting or unmeasured link.
  final double l1Pace;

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
        // The score keeps its size and the cards need a line of their own: below
        // [_sideBySideWidth] they would be fighting for the same pixels, so they
        // stop sharing a row. Above [AppBreak.compact] there is room for the third
        // arrangement, and it is the one this block is named for: the shield with
        // its five layers around it, on the orbit that closes the list into a ring.
        //
        // A reader's text scale asks the same question again: a plate holds a line
        // at 1×, so at 2× the card is half as wide as it says. Both bounds are read
        // against the width the reader's text leaves rather than the raw pixels, so
        // at a large scale the ring goes back over its column and the cards take the
        // full width — which is where an enlarged line fits. The factor is taken at
        // unit size, exact for the linear scalers the platforms use; a curved one can
        // only move the arrangement, because the orbit checks its own geometry before
        // it draws a track.
        final double reader = MediaQuery.textScalerOf(context).scale(1);
        final double room = constraints.maxWidth / reader;
        final Widget layers;
        if (room >= AppBreak.compact) {
          layers = AppLayerOrbit(
            ring: ring,
            strata: strata,
            ringSize: ringSize,
            l1Pace: l1Pace,
          );
        } else {
          final Widget cards = _cards(context, strata);
          layers = room >= _sideBySideWidth
              ? Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: <Widget>[
                    // Leading side first in the child list, so it is read first:
                    // the score, then the layers it is a verdict on, in both
                    // directions, because the Row flips itself for RTL.
                    Expanded(flex: _ringFlex, child: Center(child: ring)),
                    SizedBox(width: spacing * 2),
                    Expanded(flex: _cardsFlex, child: cards),
                  ],
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    Center(child: ring),
                    SizedBox(height: spacing * 2),
                    cards,
                  ],
                );
        }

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

  /// The five layers, one card each, in layer order — L1 first.
  ///
  /// Stretched rather than centred: the cards are a column of equal-width rows,
  /// so they share the column's width the way a table's rows do. The column is
  /// centred vertically against the ring when the two share a row, so a short
  /// stack lines up with the dial instead of hanging off the top of the block.
  Widget _cards(BuildContext context, List<AppStratum> strata) {
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        for (int i = 0; i < strata.length; i++) ...<Widget>[
          AppLayerCard(stratum: strata[i]),
          if (i != strata.length - 1) SizedBox(height: spacing),
        ],
      ],
    );
  }
}
