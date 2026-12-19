import 'package:flutter/material.dart';

import 'app_card.dart';
import 'app_layer_strata.dart';

/// One layer as a card: a row of the table the hero's five layers are.
///
/// The plate is already the whole reading — the header line (icon, id, name,
/// state chip) over the readings the engine published — so this widget does not
/// draw one: it puts the plate on a real [AppCard]
/// and hands it the same [AppStratum] it was given, in `framed: false` because on
/// a card the card is the frame. Nothing here re-reads `health`, `metrics` or
/// the words; a card and a bare plate can not disagree about a layer.
///
/// **The card is not the control.** Where the layer has somewhere to go the
/// *plate* is the way in — focusable, answering Enter and Space, lighting on hover
/// or focus — exactly as it is on its own ([AppStratumPlate]), so the behaviour
/// is defined once and a screen that uses one or the other gets the same thing.
/// A layer with nowhere to go draws a card of text, not a dead button.
///
/// The ground is the sunken well rather than [AppCardVariant.surface]: five of
/// these sit inside the hero's own surface card, and `AppColors.cardEdge` is off
/// in both modes, so a surface card on a surface card would be a boundary only
/// the eye can not see. The well is the palette's own token for a panel recessed
/// into another one, and it leaves `surfaceRaised` free as the highlight.
class AppLayerCard extends StatelessWidget {
  const AppLayerCard({super.key, required this.stratum});

  final AppStratum stratum;

  @override
  Widget build(BuildContext context) {
    return AppCard(
      variant: AppCardVariant.surface,
      // No padding of the plate's own: the highlight that says "this is what
      // Enter will press" has to reach the card's edges, so the inset lives
      // inside the thing that lights up.
      padding: EdgeInsets.zero,
      child: AppStratumPlate(stratum: stratum, framed: false),
    );
  }
}
