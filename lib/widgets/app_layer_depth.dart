import 'package:flutter/widgets.dart';

/// How far the ring has set a plate back, handed down to the plate itself.
///
/// Ambient rather than a parameter because the ring wraps a plate it did not
/// build: a plate is the same widget at every phase of the lap — that identity is
/// what keeps a turn of the ring from rebuilding the five plates sixty times a
/// second — so the cue has to travel beside it rather than through its
/// constructor.
///
/// Zero is the crest of the ring: the plate at the bottom of the ellipse, under
/// the reader's eye, and nothing about it has given way.
class AppLayerDepthScope extends InheritedWidget {
  const AppLayerDepthScope({
    super.key,
    required this.groundLoss,
    required super.child,
  });

  /// How far the plate's own ground has given way toward the page behind it.
  ///
  /// It is spent on the ground and the edge — never on the reading: the label,
  /// the figures and the health bar are what a reader came to the plate for, and
  /// a far plate's text is not what the depth is about. A plate inside no ring is
  /// at the crest, and reads as it does there.
  final double groundLoss;

  static double of(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<AppLayerDepthScope>()
          ?.groundLoss ??
      0;

  @override
  bool updateShouldNotify(AppLayerDepthScope oldWidget) =>
      oldWidget.groundLoss != groundLoss;
}
