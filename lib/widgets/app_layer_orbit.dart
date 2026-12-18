import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';
import 'package:mics_app/core/i18n/app_i18n.dart';
import 'package:mics_app/core/theme/app_theme.dart';
import 'package:mics_app/core/theme/tokens.dart';

import 'app_layer_depth.dart';
import 'app_layer_strata.dart';

/// 260 px — how wide one node's plate is at the reader's own text size.
///
/// A plate on the orbit has no column of its siblings to lean on, so it has to
/// hold a whole line by itself: id, name, state word and figure. On the five real
/// names of both packs, in the widget-test font (wider than `Cairo`, so the number
/// errs on the safe side), 260 leaves the longest of them — `محركات الملفات` — its
/// whole line with room for the id in front of it.
///
/// It is a slot at 1×, not a fixed slot: it is a line of text, and a line grows
/// with the reader. [build] scales it by the reader's text scale and hands the
/// scaled value to [_OrbitLayout], so that a large-text plate has the room its line
/// needs instead of overflowing the track.
const double _nodeWidth = 260;

/// The five places the nodes sit, in degrees, in reading order for LTR: upper
/// left, left, under the point, right, upper right.
///
/// Symmetric about the vertical axis, and no node at the top. The crest is the part
/// of the shield that has to stay clear — it is where the eye lands first — and L3
/// takes the place under the point, where the silhouette comes to it. So the five
/// read as a ring around the shield without ever covering the crest. RTL keeps the
/// same five places and reverses the *order*, because the shield is its own mirror
/// image and slipping between those two is what puts L1 at the Arabic reader's
/// first corner.
///
/// These are the places at phase 0. The lap carries the five round the ellipse
/// from here, in the reader's own direction, so the widest gap on the ring — the
/// one across the crest — is what passes behind the shield's head.
const List<double> _angles = <double>[234, 162, 90, 18, -54];

/// The ellipse's height as a share of its width. Flat enough to read as an orbit
/// seen slightly from above, deep enough that the node under the point sits on its
/// own line rather than in a row with the two beside it.
const double _orbitFlatten = 0.42;

/// 72 — the height of the tallest card the orbit mounts: the two-line mini-panel
/// (icon tile, header line, one readings line) with the readings wrapped once,
/// which is what L1's four readings do in the narrower of the two packs. Measured
/// at the default text scale, not assumed, and the floors below are derived from
/// it. The card grows with the reader's scale, so this is scaled with theirs
/// before it is used; a card that grows for any other reason — a state word that
/// wraps, a new reading — is the thing to re-measure here.
const double _nodeLineHeight = 72;

/// The 3D model standing over each plate: a complete model per layer
/// (satellite, radar station, sentry robot, file scanner, brain), in the
/// shape Settings chose and the theme's artwork.
const double _modelHeight = 96;

/// How far the ellipse's semi-axes may reach, as a multiple of the shield's
/// radius. Past this the nodes drift out into the card's margins and the shield
/// reads as a small thing in a large empty ring.
const double _orbitReach = 1.58;

/// 0.28 — the track's share of the border ink: present enough to read as the orbit
/// the five sit on, faint enough that it never looks like a control of its own.
const double _trackInk = 0.28;

/// 0.16 — the inner ellipse, at a little over half the track's strength, which is
/// what makes two rings read as depth and one ring read as a diagram.
const double _trackInnerInk = 0.16;

/// 0.55 and 0.10 — a wire's ink at the shield and at the node. The gradient runs
/// inward, so the drawing says the same thing the data does: the layers report to
/// the shield, and the light of that report travels with them.
const double _wireNearInk = 0.55;
const double _wireFarInk = 0.10;

/// 3 px — the dot at the shield end of a wire. A wire that stops a few pixels
/// outside the silhouette's ink would otherwise look unplugged; a port it meets
/// makes the stop a joint.
const double _portRadius = 3;

/// 2.2 — how sharply a plate gives way to the depth. The cue runs on where a plate
/// is on the ellipse rather than on how far round the lap it is, so it is the same
/// at every phase: the plate at the bottom of the ring is its own size, one beside
/// the shield is a shade under, and one going over the top is [_behindScale] and
/// [_behindInk]. The curve is what keeps the two upper places — the ones the reader
/// starts at — close to full size while the crest still sends a plate well back.
const double _depthPower = 2.2;

/// 0.72 and 0.16 — a plate at the top of the ring, where the orbit passes behind
/// the shield's head. It is drawn there too (see [_OrbitLayout.paintChildren]), so
/// what crosses the crest is a small faint plate behind the shield and never an
/// opaque one on the crown the eye lands on first.
const double _behindScale = 0.72;
const double _behindInk = 0.16;

/// 0.5 — how much of the wire's own tone the head of a run carries. The head's
/// size is [AppOrbit.wireHead], so what a reader sees move is the wire reaching
/// rather than a second thing travelling along it.
const double _wireHeadInk = 0.5;

/// The layer id used when the orbit lays its children out. Node `i` uses `i`.
const int _ringId = -1;

/// 2π — one whole turn, in the units both a hand's angle and a lap's phase use.
const double _turn = 2 * math.pi;

/// 0.04 — the friction a release is spent against, read the way
/// [FrictionSimulation] reads it: the hand's own speed is multiplied by this
/// once a second, so a flick coasts for about a second and a bit before the
/// ambient lap is the only motion left. Steeper than a scroll's fling on
/// purpose — a ring that kept coasting would read as a wheel come loose.
const double _spinDrag = 0.04;

/// 0.05 turns a second — under this a release is a stop, not a spin. The ring
/// keeps its ambient lap rather than creeping on for a few more degrees nobody
/// asked for.
const double _momentumFloor = 0.05;

/// **The shield in the middle of its five layers, and not beside them.**
///
/// The block's other arrangements are lists: the shield on the leading side with
/// the five cards under each other, or the shield on top of the same column. This
/// one is the arrangement the hero is worth: the shield at the centre of its
/// space, a faint track around it, and one node per layer on that track — each
/// node a [AppStratumPlate], so it carries the same reading, the same focus ring
/// and the same announcement it does anywhere else.
///
/// **The ring turns.** The five go round the ellipse as one piece — their angles
/// plus one lap, never drifting among themselves — so the composition a reader
/// settles on is the composition that comes back, and a still frame is exactly
/// phase 0. The lap is [AppOrbit.revolution] long and rides the hero's one loop:
/// the same [AppAura.looping] gate, and thirty aura cycles to a lap so the plates
/// and the light behind them never beat against each other.
///
/// This replaces an earlier decision to keep the ring still, which was made on the
/// grounds that a moving ring is a second thing asking for attention beside the
/// shield. What makes it safe is the speed: a lap takes two minutes, about fifteen
/// pixels a second, so the plates are found where the last pass left them.
///
/// **The pointer no longer stops it, and the hand can turn it.** The track used to
/// hold still whenever a cursor sat on it, on the theory that a plate sliding out
/// from under a reaching hand was the one thing a ring of live plates must not do.
/// Measured live, that hold was the whole reason the cards read as frozen: the
/// pointer rests on the hero almost all the time, so the phase stood still and the
/// five icons drawn off it stood still with it (D-071). The hold is gone. The ring
/// is grabbable instead: a drag on the track turns it by the angle the hand sweeps,
/// and a release carries that speed on while it decays back into the ambient lap. A
/// plate under the hand is not slid away from — it is in the hand. The light is
/// still the shield's, D-062 untouched: the plates move, but no light follows
/// anything.
///
/// The ring is also where the depth comes from. A plate on the far half is drawn
/// smaller, fainter and *behind* the shield, so the five read as a ring in space
/// rather than five cards on a curve — and the orbit's far side passes behind the
/// head, which is how a plate can go over the crest without covering it: over the
/// top it is at its smallest and faintest, a ghost of a plate rather than the plate.
///
/// The geometry is an ellipse about the shield's centre, its reach capped by
/// [_orbitReach] so that the composition stays a composition on a very wide card
/// and its floor ([_nodeWidth] between the nodes and the shield) is what the
/// caller's breakpoint has to guarantee. Both of those grow with the reader's text
/// scale, and the caller's breakpoint is chosen on the width the reader's text
/// leaves. At a scale where even that reaches the crest, the orbit falls back to
/// just the ring rather than overflow or cover the shield: see [build].
class AppLayerOrbit extends StatefulWidget {
  const AppLayerOrbit({
    super.key,
    required this.ring,
    required this.strata,
    this.ringSize = AppSpace.giant * 5,
    this.heroStyle = HeroStyle.islands,
  }) : assert(
         strata.length == _angles.length,
         'the orbit is the five layers, L1–L5',
       );

  /// The shield itself, painted and animated by its own widget.
  final Widget ring;

  /// The five layers in order, L1 first. Each becomes one node on the track.
  final List<AppStratum> strata;

  /// The shield's side, in pixels. The ellipse is built out from it, so the block
  /// and the orbit agree about how much room the centre takes.
  final double ringSize;

  /// Which 3D shape stands over each plate, from Settings.
  final HeroStyle heroStyle;

  /// How much of its run wire [i] has drawn out at [phase]: 1 out at its plate,
  /// down to `1 - [AppOrbit.wireRetract]` at the far end of the swing.
  ///
  /// Public because it is the ring's arithmetic rather than its painting. The
  /// painter draws from this and the tests hold it to the ring's own numbers; a
  /// second copy of it inside the painter is exactly the drift nothing would catch.
  @visibleForTesting
  static double wireReach(double phase, int i) {
    final double swing = 1 - math.cos(2 * math.pi * _wirePhase(phase, i));
    return 1 - AppOrbit.wireRetract * swing / 2;
  }

  /// Where wire [i] is in its own [AppOrbit.wire] cycle at [phase], 0..1. The
  /// stagger is a fraction of a cycle rather than of the lap, so the wave it makes
  /// is the same at any speed the lap is given.
  static double _wirePhase(double phase, int i) {
    final double cycles =
        AppOrbit.revolution.inMicroseconds / AppOrbit.wire.inMicroseconds;
    final double t = phase * cycles - i * AppOrbit.wireLag;
    return t - t.floorToDouble();
  }

  @override
  State<AppLayerOrbit> createState() => _AppLayerOrbitState();
}

class _AppLayerOrbitState extends State<AppLayerOrbit>
    with TickerProviderStateMixin, WidgetsBindingObserver {
  /// One lap. It rides the hero's own loop: [AppAura.looping] is the gate, so a
  /// suite or a capture that has to settle gets a still ring at phase 0.
  late final AnimationController _lap = AnimationController(
    vsync: this,
    duration: AppOrbit.revolution,
  );

  /// The turns the hand has added to the lap, in whole and partial turns. Held
  /// beside the lap rather than folded into it because the two are one phase —
  /// `lap + spin` — and neither must ever be able to reset or stop the other.
  late final ValueNotifier<double> _spin = ValueNotifier<double>(0);

  /// The turns a release carried on after the hand let go, off the release pose.
  /// They decay into the ambient lap over about a second; the ring never stops.
  late final AnimationController _momentum =
      AnimationController.unbounded(vsync: this);

  /// The models' own small life: an eight-second loop each layer reads at
  /// its own stagger — the radar's sweep, the conveyor's run, the
  /// satellite's float, the robot's breath, the brain's pulse. It rides
  /// the same gates as the lap, so reduced motion, a backgrounded app or
  /// a capture that has to settle holds every model still.
  late final AnimationController _life = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 8),
  );

  /// One clock for the frame: the lap, the hand and the release, so a drag and a
  /// coast each rebuild the ring without anyone calling `setState`.
  late final Listenable _clock =
      Listenable.merge(<Listenable>[_lap, _spin, _momentum]);

  /// Where the hand last touched the track, in the block's own coordinates, or
  /// null when no drag is in flight. The angle from this point to the next is the
  /// turn the hand made.
  Offset? _grabbedAt;

  /// Whether the controller is running, so the gates can be idempotent.
  bool _lapping = false;

  /// The app is in front. A backgrounded app keeps its tickers unless something
  /// stops them, and a lap that ran on in the background would come back to a
  /// composition the reader did not leave.
  bool _foreground = true;

  /// Reduced motion, or a subtree with its tickers off — a route pushed over the
  /// hero, a tab in the background. Read where dependencies are read, and kept here
  /// for the gates that are not dependency-driven.
  bool _still = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _foreground = _isForeground(WidgetsBinding.instance.lifecycleState);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _still =
        MediaQuery.disableAnimationsOf(context) ||
        !TickerMode.valuesOf(context).enabled;
    _syncLap();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final bool foreground = _isForeground(state);
    if (foreground == _foreground) return;
    _foreground = foreground;
    // A rebuild, not only a `_syncLap`: the hand's handle is mounted on whether
    // the lap runs, so a backgrounded ring has to take it down with the clock.
    setState(_syncLap);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _lap.dispose();
    _life.dispose();
    _momentum.dispose();
    _spin.dispose();
    super.dispose();
  }

  static bool _isForeground(AppLifecycleState? state) =>
      state != AppLifecycleState.paused &&
      state != AppLifecycleState.hidden &&
      state != AppLifecycleState.detached;

  /// Start or stop the lap to match the gates. Stopping leaves the phase where it
  /// is: the ring keeps the composition the reader was looking at rather than
  /// snapping back to phase 0 under their eyes. The pointer is not one of the
  /// gates any more — a track that froze under the cursor is what read as a still
  /// drawing (D-071).
  void _syncLap() {
    if (!mounted) return;
    final bool run = AppAura.looping && !_still && _foreground;
    if (run == _lapping) return;
    _lapping = run;
    if (run) {
      _lap.repeat();
      _life.repeat();
    } else {
      _lap.stop();
      _life.stop();
      // A release still in flight is the hand, not the lap: a gate that stops the
      // ambient clock stops it too, and the phase holds where both left it.
      _momentum.stop();
    }
  }

  /// Take the ring where the hand lands. Any coast still in flight is folded into
  /// the committed turns first, so a second grab keeps the speed it interrupts.
  void _onGrab(DragStartDetails details, Offset centre, Rect track) {
    _grabbedAt = track.topLeft + details.localPosition;
    _spin.value += _momentum.value;
    _momentum.stop();
    _momentum.value = 0;
  }

  /// Turn the ring by the angle the hand swept about the centre since the last
  /// frame. The sweep is taken the short way round, so a pointer crossing the axis
  /// continues instead of jumping a whole turn.
  void _onTurn(DragUpdateDetails details, Offset centre, Rect track, bool rtl) {
    final Offset at = track.topLeft + details.localPosition;
    final Offset? was = _grabbedAt;
    _grabbedAt = at;
    if (was == null) return;
    // The layout negates the lap in RTL so the ring turns the reader's way. The
    // hand is negated here for the same reason, then travels that same path — so
    // the plates follow the direction of the pull, not of the writing.
    final double swept = _shortest(_angleOf(at, centre) - _angleOf(was, centre));
    _spin.value += (rtl ? -swept : swept) / _turn;
  }

  /// Let the ring carry the hand's speed on. The velocity is the hand's own, taken
  /// about the centre: only its tangential part turns the ring, and the arm from
  /// the centre to the release point is the lever that converts it to turns. A
  /// release on the axis has no lever and carries nothing.
  void _onRelease(DragEndDetails details, Offset centre, bool rtl) {
    final Offset? at = _grabbedAt;
    _grabbedAt = null;
    if (at == null) return;
    final Offset arm = at - centre;
    final double reach = arm.distanceSquared;
    if (reach < 1) return;
    final Offset v = details.velocity.pixelsPerSecond;
    // The 2-D cross product's z: positive is a rising screen angle, which is the
    // direction a clockwise hand turns the plates in.
    double speed = (arm.dx * v.dy - arm.dy * v.dx) / reach / _turn;
    if (rtl) speed = -speed;
    if (speed.abs() < _momentumFloor) return;
    _momentum.value = 0;
    _momentum.animateWith(FrictionSimulation(_spinDrag, 0, speed));
  }

  static double _angleOf(Offset point, Offset centre) =>
      math.atan2(point.dy - centre.dy, point.dx - centre.dx);

  /// [radians] folded into (-π, π]: the short way round.
  static double _shortest(double radians) {
    final double turns = radians / _turn;
    return (turns - (turns + 0.5).floorToDouble()) * _turn;
  }

  /// The plates, built once per arrangement and reused for every frame of the lap:
  /// a plate is a row of text with a health bar, and handing the same widget back is
  /// what keeps its element — and its laid-out text — alive across a revolution.
  List<Widget>? _plates;
  List<AppStratum>? _platesFrom;
  String? _platesArt;

  /// Whether two handed-over lists carry the same layers.
  ///
  /// [AppStratum] has no `==`, and a caller reading live health builds the five again
  /// on every rebuild — so identity would rebuild every plate on every frame of the
  /// lap and the memo above would never hold, which is the whole point of it. The
  /// fields that reach a plate are compared one by one; a callback is compared by
  /// identity, which is the conservative answer — an unequal closure rebuilds rather
  /// than leaving a stale one behind the tap.
  bool _sameLayers(List<AppStratum>? was, List<AppStratum> now) {
    if (was == null || was.length != now.length) return false;
    for (int i = 0; i < now.length; i++) {
      final AppStratum before = was[i];
      final AppStratum after = now[i];
      if (before.id != after.id ||
          before.label != after.label ||
          before.labelKey != after.labelKey ||
          before.status != after.status ||
          before.statusKey != after.statusKey ||
          before.health != after.health ||
          !_sameMetrics(before.metrics, after.metrics) ||
          before.onTap != after.onTap) {
        return false;
      }
    }
    return true;
  }

  /// Whether two handed-over metric lists carry the same readings — the
  /// plate-side twin of the layer comparison above: a live caller rebuilds its
  /// list every refresh, and a changed rate has to reach the plate even when
  /// the layer it belongs to did not.
  static bool _sameMetrics(List<AppStratumMetric> a, List<AppStratumMetric> b) {
    if (a.length != b.length) return false;
    for (int i = 0; i < a.length; i++) {
      if (a[i].labelKey != b[i].labelKey ||
          a[i].label != b[i].label ||
          a[i].value != b[i].value ||
          a[i].arrow != b[i].arrow) {
        return false;
      }
    }
    return true;
  }

  @override
  Widget build(BuildContext context) {
    // The gates are read again here, not only where the dependencies are read:
    // [AppAura.looping] is the clock and cannot be listened to, so without this
    // the lap would stay stopped when the aura's loop came back on, and would
    // only move again on the next dependency change.
    _syncLap();
    final double ringSize = widget.ringSize;
    final bool rtl = Directionality.of(context) == TextDirection.rtl;
    final List<AppStratum> ordered = rtl
        ? widget.strata.reversed.toList(growable: false)
        : widget.strata;
    // A caller is free to hand over a fresh list of the same layers; the plates are
    // only rebuilt when the arrangement it is drawn from is a different one.
    final HeroStyle heroStyle = widget.heroStyle;
    final bool dark = Theme.of(context).brightness == Brightness.dark;
    final String artKey = '${heroStyle.name}-${dark ? 'dark' : 'light'}';
    if (!_sameLayers(_platesFrom, widget.strata) || _platesArt != artKey) {
      _platesFrom = widget.strata;
      _platesArt = artKey;
      _plates = null;
    }
    final Widget ring = widget.ring;
    return LayoutBuilder(
        builder: (BuildContext context, BoxConstraints constraints) {
          final double widest = constraints.maxWidth;
          // The plate's own line, at the reader's text scale: the estimate the floor
          // is built from moves with the reader the same way the plate does. Its slot
          // on the track grows with it too — a plate is a line of text with an id and a
          // figure beside it, and a slot fixed at [_nodeWidth] is what overflows on a
          // large-text reader.
          final double nodeLine = MediaQuery.textScalerOf(context)
              .scale(_nodeLineHeight) + _modelHeight;
          final double reader =
              (nodeLine - _modelHeight) / _nodeLineHeight;
          final double nodeWidth = _nodeWidth * reader;
          final double reach = math.min(
            (widest - nodeWidth) / 2 - AppSpace.xxl,
            ringSize * _orbitReach * reader,
          );
          // The caller decides the arrangement from [AppBreak], but a card can still
          // be squeezed — a dragged window, a column inside a column. Where the
          // ellipse would put a node on top of the shield, the track is dropped
          // rather than drawn wrong; the ring alone is still the hero.
          if (!reach.isFinite || reach <= ringSize / 2) {
            return Center(child: ring);
          }

          final double rx = reach;
          // Flat where the card is wide, and never so flat that a node arrives at the
          // ring: the two beside the shield are the ones with the least room, and the
          // floor is the ring's radius, half a one-line plate and a breath between
          // them. So the depth is [AppSpace] aside from the shape on a wide card, and
          // the shape gives way to the fit on a narrow one.
          final double ry = math.max(
            reach * _orbitFlatten,
            ringSize / 2 + nodeLine / 2 + AppSpace.md,
          );
          // Tall enough for a node above and a node below, each centred on the
          // ellipse — a node's box is as tall as its card, and half of that
          // reaches past the ellipse on each side — plus the block's own margin.
          final double height = 2 * ry + nodeLine + AppSpace.giant * 2;
          final Offset centre = Offset(widest / 2, height / 2);
          final List<Offset> points = <Offset>[
            for (final double degrees in _angles)
              centre + _onEllipse(rx, ry, degrees),
          ];
          final List<Offset> ports = <Offset>[
            for (final double degrees in _angles)
              centre + _onEllipse(ringSize / 2, ringSize / 2, degrees),
          ];
          // The one thing on the track that must not give way: the crest — the top band
          // of the shield, the part the eye lands on first (the painter's own
          // `_crestWidth` and `_crestHeight`, which its silhouette is built from). A
          // node's box is centred on its point and as tall as the plate's own line, so
          // the check is that box against the band. The two upper nodes are the ones
          // that can reach it: at a large text scale their plates are wide enough to
          // span the centre line, and where they do the track is dropped rather than
          // drawn over the shield's head. The estimate is the plate's height at 1×
          // (measured) and therefore errs tall as the scale grows, which is the side to
          // err on.
          //
          // This is the composition's own guard, taken once at phase 0: it decides
          // whether there is a track at all. A plate that *travels* over the band while
          // the lap is running is a different thing, and by then it is behind the
          // shield at [_behindScale] and [_behindInk] — the ring's far side, not the
          // plate covering the crown.
          final Rect crest = Rect.fromLTWH(
            centre.dx - ringSize / 6,
            centre.dy - ringSize / 2,
            ringSize / 3,
            ringSize / 10,
          );
          for (final Offset point in points) {
            final Rect box = Rect.fromCenter(
              center: point,
              width: nodeWidth,
              height: nodeLine,
            );
            if (box.overlaps(crest)) return Center(child: ring);
          }
          // The plates are built once here, outside the lap's builder, and the
          // builder hands the same five widgets back on every frame: a plate is a
          // line of text with a bar under it, and rebuilding it sixty times a second
          // to move it would be work for nothing. What the lap rebuilds is the
          // wrapper around each plate — where it stands, and how far back.
          final List<Widget> plates = _plates ??= <Widget>[
            for (int i = 0; i < ordered.length; i++)
              SizedBox(
                width: nodeWidth,
                // The card is the node's whole content: the same two-line
                // mini-panel the stacked block mounts, and nothing mounted above
                // it — the identity a layer carries is drawn *in* its card now,
                // by the icon tile in its own header.
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    _LivingModel(
                      asset: 'assets/models/${heroStyle.name}-'
                          '${dark ? 'dark' : 'light'}-'
                          '${ordered[i].id?.toLowerCase() ?? 'l1'}.png',
                      layer: ordered[i].id?.toLowerCase() ?? 'l1',
                      tone: _toneOf(ordered[i]),
                      clock: _life,
                      stagger: i,
                    ),
                    AppStratumPlate(stratum: ordered[i]),
                  ],
                ),
              ),
          ];
          final List<Color> tones = <Color>[
            for (final AppStratum stratum in ordered) _toneOf(stratum),
          ];
          // The hand's handle on the ring (D-071): the track's own little ellipse,
          // laid *under* the plates, so a plate's tap, chip or button is hit first
          // and a drag can only ever start on the track itself. Opaque on purpose —
          // the rest of the block stays the page's to scroll, and a ring with its
          // ambient clock stopped (reduced motion, no ticker, backgrounded) mounts
          // no handle at all, so the drag is inert there.
          final Rect track = Rect.fromCenter(
            center: centre,
            width: rx * 2,
            height: ry * 2,
          );
          return SizedBox(
            height: height,
            child: AnimatedBuilder(
              animation: _clock,
              child: ring,
              builder: (BuildContext context, Widget? shield) {
                // The lap and the hand are one phase: whichever advanced, the ring
                // is further round than it was, and neither can rewind or stop the
                // other. Phase 0 is the pose the icons were drawn in, which is why
                // a still capture still finds the rest pose.
                final double phase =
                    (_lap.value + _spin.value + _momentum.value) % 1;
                // RTL takes the same composition round the other way: the ring turns
                // the way its reader reads, as the places themselves already do.
                final double lap = rtl ? -phase : phase;
                final List<Offset> moved = <Offset>[
                  for (final double degrees in _angles)
                    centre + _onEllipse(rx, ry, degrees + lap * 360),
                ];
                // Taken from the moved point's own height, negated: the ellipse's own
                // y is `+ry sin(θ)`, so a plate up at the crest is the *negative* one,
                // and the far side — the side the shield's head is in front of — is up.
                final List<double> depths = <double>[
                  for (final Offset point in moved)
                    ((centre.dy - point.dy) / ry).clamp(-1.0, 1.0),
                ];
                // Far side first, back to front, with the shield between the halves:
                // the list this makes *is* the paint order, and it is why a plate
                // travelling behind the shield is hidden by the shield's own body
                // rather than drawn over its head. Within each half, the further from
                // the near side is the further back, so two plates that come close
                // land the way a ring does.
                final List<int> byDepth = <int>[
                  for (int i = 0; i < moved.length; i++) i,
                ]..sort((int a, int b) => depths[b].compareTo(depths[a]));
                final List<int> far = <int>[
                  for (final int i in byDepth)
                    if (depths[i] > 0) i,
                ];
                final List<int> near = <int>[
                  for (final int i in byDepth)
                    if (depths[i] <= 0) i,
                ];
                Widget node(int i) => _OrbitNode(
                      depth: depths[i],
                      phase: phase,
                      child: plates[i],
                    );
                return Stack(
                  clipBehavior: Clip.none,
                  children: <Widget>[
                    Positioned.fill(
                      child: CustomPaint(
                        painter: _OrbitPainter(
                          centre: centre,
                          rx: rx,
                          ry: ry,
                          points: moved,
                          ports: ports,
                          tones: tones,
                          reaches: <double>[
                            for (int i = 0; i < moved.length; i++)
                              AppLayerOrbit.wireReach(phase, i),
                          ],
                        ),
                      ),
                    ),
                    Positioned.fill(
                      child: CustomMultiChildLayout(
                        delegate: _OrbitLayout(
                          points: moved,
                          ringSize: ringSize,
                          nodeWidth: nodeWidth,
                        ),
                        children: <Widget>[
                          for (final int i in far)
                            LayoutId(id: i, child: node(i)),
                          LayoutId(id: _ringId, child: shield!),
                          for (final int i in near)
                            LayoutId(id: i, child: node(i)),
                        ],
                      ),
                    ),
                    // The hand sits over everything the ring carries, and is
                    // translucent about it: a pull that starts on a plate turns the
                    // ring like a pull on the empty track, while the plate's own tap
                    // still reaches it — the pan loses the arena to a tap that never
                    // moved, and a tap is what the plates are for.
                    if (_lapping)
                      Positioned.fromRect(
                        rect: track,
                        child: GestureDetector(
                          behavior: HitTestBehavior.translucent,
                          onPanStart: (DragStartDetails d) =>
                              _onGrab(d, centre, track),
                          onPanUpdate: (DragUpdateDetails d) =>
                              _onTurn(d, centre, track, rtl),
                          onPanEnd: (DragEndDetails d) =>
                              _onRelease(d, centre, rtl),
                        ),
                      ),
                  ],
                );
              },
            ),
          );
        },
    );
  }

  /// A point on the ellipse, at [degrees] clockwise from the +x axis, with the
  /// screen's y pointing down. Any angle, wrapped or not: the lap adds its own
  /// degrees to these, and a lap is a whole number of turns.
  Offset _onEllipse(double rx, double ry, double degrees) {
    final double radians = degrees * math.pi / 180;
    return Offset(rx * math.cos(radians), ry * math.sin(radians));
  }
}

/// The same tone rule the plates use: the health band's colour, and the muted ink
/// when the layer has not reported. Shared by the wires, so a wire is never a
/// colour the node it leads to is not.
Color _toneOf(AppStratum stratum) {
  final double? health = stratum.health;
  return health == null ? AppColors.muted : AppColors.healthColor(health);
}

/// One plate on the track, with the depth the ellipse gives it.
///
/// The cue says where the plate stands, not how far the lap has come: the plate at
/// the bottom of the ring is at its own size and ink, one passing behind the shield
/// is smaller and paler, and it is the same at every phase. That is what keeps the
/// composition the same arrangement of five however the ring is turned — the layers
/// a state defines, and no claim the plates do not make themselves.
///
/// Nothing here moves the plate: the layout puts it on its point and this scales it
/// where it stands, so the plate is always centred on the track. The cue is handed
/// down rather than painted over: an [Opacity] here dimmed a plate's whole row with
/// it — its id, its name, its figures, its bar — and a far plate's text is not what
/// the depth is about. The plate spends the cue on its own ground and edge and keeps
/// every word at full ink. And a [RepaintBoundary], so a plate's row of text is not
/// re-recorded sixty times a second to be redrawn at a value it already had.
class _OrbitNode extends StatelessWidget {
  const _OrbitNode({
    required this.depth,
    required this.phase,
    required this.child,
  });

  /// -1 at the bottom of the ring, 1 at the top, 0 beside the shield.
  final double depth;

  /// Where the ring's own lap stands, handed to the card icons that move with
  /// it (D-070). The lap's raw phase, not the RTL-negated one: the phase is a
  /// clock, not a direction, and a sweep reads the same either way round.
  final double phase;

  final Widget child;

  @override
  Widget build(BuildContext context) {
    // The cue is the same `sin(θ)` the ellipse's own y is drawn from, so it is exact
    // rather than eyeballed, and it is the far half only: `depth` is positive up at
    // the crest and negative across the whole near half — the half the reader is
    // looking at. Taking its magnitude set the near side back too, and the plate
    // under the point, the one nearest the eye, came out smallest and faintest.
    // `_depthPower` sharpens the cue toward the crest, where it says the most.
    final double cue = math.pow(math.max(0.0, depth), _depthPower).toDouble();
    return RepaintBoundary(
      child: AppLayerDepthScope(
        groundLoss: (1 - _behindInk) * cue,
        phase: phase,
        child: Transform.scale(
          scale: 1 + (_behindScale - 1) * cue,
          child: child,
        ),
      ),
    );
  }
}


/// Centres the ring on the box and each node on its point on the ellipse.
///
/// A delegate rather than `Positioned`, because a node's height is its text's
/// height: the plate grows with the reader's text scale, and centring it on a
/// point means measuring it first. That is one line here and a fixed height
/// everywhere else, and a fixed height is what clips a name at 2× text scale. The
/// width a node is laid out to is handed in for the same reason — the slot is a
/// line of text too, so the caller scales it rather than this delegate fixing it.
class _OrbitLayout extends MultiChildLayoutDelegate {
  _OrbitLayout({
    required this.points,
    required this.ringSize,
    required this.nodeWidth,
  });

  final List<Offset> points;
  final double ringSize;
  final double nodeWidth;

  @override
  void performLayout(Size size) {
    layoutChild(
      _ringId,
      BoxConstraints.tightFor(width: ringSize, height: ringSize),
    );
    positionChild(
      _ringId,
      Offset((size.width - ringSize) / 2, (size.height - ringSize) / 2),
    );
    for (int i = 0; i < points.length; i++) {
      // Width, not a box: the plate is one line and states its own height. A
      // bounded max height would let its column stretch to fill the node, which
      // is how a plate becomes a card of empty ground with the reading stranded
      // at the top.
      final Size node = layoutChild(i, BoxConstraints(maxWidth: nodeWidth));
      positionChild(i, points[i] - Offset(node.width / 2, node.height / 2));
    }
  }

  @override
  bool shouldRelayout(_OrbitLayout old) =>
      old.ringSize != ringSize ||
      old.nodeWidth != nodeWidth ||
      old.points.length != points.length ||
      !_samePoints(old.points, points);

  static bool _samePoints(List<Offset> a, List<Offset> b) {
    for (int i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
}

/// The track, the second ring and the wires — everything the nodes sit on.
class _OrbitPainter extends CustomPainter {
  const _OrbitPainter({
    required this.centre,
    required this.rx,
    required this.ry,
    required this.points,
    required this.ports,
    required this.tones,
    required this.reaches,
  });

  final Offset centre;
  final double rx;
  final double ry;
  final List<Offset> points;
  final List<Offset> ports;
  final List<Color> tones;

  /// How much of each wire is drawn out, 0..1: 1 the whole run to its plate, and
  /// [AppOrbit.wireRetract] short of it at the far end of the swing.
  final List<double> reaches;

  @override
  void paint(Canvas canvas, Size size) {
    final Paint hairline = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;
    canvas
      ..drawOval(
        Rect.fromCenter(center: centre, width: rx * 2, height: ry * 2),
        hairline..color = AppColors.border.withValues(alpha: _trackInk),
      )
      ..drawOval(
        Rect.fromCenter(center: centre, width: rx * 1.24, height: ry * 1.24),
        hairline..color = AppColors.border.withValues(alpha: _trackInnerInk),
      );

    for (int i = 0; i < points.length; i++) {
      final Color tone = tones[i];
      final Offset port = ports[i];
      // The wire runs from the port to its plate. Drawn to [reaches] of that run it
      // ends on its own line whether or not the plate has swung off it, so the wire
      // stays the shield's: anchored at the port, its head out in the ring, and never
      // a rope tied to a moving plate.
      final Offset head = Offset.lerp(port, points[i], reaches[i])!;
      canvas
        ..drawLine(
          port,
          head,
          Paint()
            ..strokeWidth = 1
            ..shader = ui.Gradient.linear(port, head, <Color>[
              tone.withValues(alpha: _wireNearInk),
              tone.withValues(alpha: _wireFarInk),
            ]),
        )
        ..drawCircle(
          port,
          _portRadius,
          Paint()..color = tone.withValues(alpha: _wireNearInk),
        );
      // The head is the tip of a run that has not arrived: [AppOrbit.wireHead] wide,
      // hidden under the plate at a full reach and fading in as the wire pulls back.
      // In the wire's own tone rather than a light of its own — D-062: the light is
      // the shield's, and this is the shield's wire reporting.
      if (reaches[i] < 1) {
        canvas.drawCircle(
          head,
          AppOrbit.wireHead,
          Paint()..color = tone.withValues(alpha: _wireHeadInk * reaches[i]),
        );
      }
    }
  }

  @override
  bool shouldRepaint(_OrbitPainter old) =>
      old.centre != centre ||
      old.rx != rx ||
      old.ry != ry ||
      old.points.length != points.length ||
      !_samePoints(old.points, points) ||
      !_samePoints(old.ports, ports) ||
      !_sameTones(old.tones, tones) ||
      !_sameReaches(old.reaches, reaches);

  static bool _samePoints(List<Offset> a, List<Offset> b) {
    for (int i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  static bool _sameTones(List<Color> a, List<Color> b) {
    for (int i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  static bool _sameReaches(List<double> a, List<double> b) {
    for (int i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
}


/// One layer's model, alive in its own small way.
///
/// The artwork is a single semi-cartoon model per layer, so the life is
/// whole-model motion plus a painted overlay that reads as the part that
/// moves: the radar (L2) sweeps an arc and sends rings out, the file
/// scanner (L4) runs dots and a sheet along its conveyor, the satellite
/// (L1) floats and tilts, the robot (L3) breathes, and the brain (L5)
/// pulses with rings of its own. Everything is slow and small — eight
/// seconds a cycle, a few pixels of travel — and the clock is the
/// orbit's gated loop, so a still hero is a still model.
class _LivingModel extends StatelessWidget {
  const _LivingModel({
    required this.asset,
    required this.layer,
    required this.tone,
    required this.clock,
    required this.stagger,
  });

  final String asset;
  final String layer;
  final Color tone;
  final Animation<double> clock;
  final int stagger;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: _modelHeight,
      child: AnimatedBuilder(
        animation: clock,
        builder: (BuildContext context, Widget? child) {
          final double t = (clock.value + stagger * 0.17) % 1;
          final double wave = math.sin(t * _turn);
          double dy = 0;
          double tilt = 0;
          double scale = 1;
          switch (layer) {
            case 'l1':
              dy = wave * 3.5;
              tilt = wave * 0.035;
            case 'l3':
              dy = wave * 1.6;
              scale = 1 + wave * 0.018;
            case 'l5':
              scale = 1 + wave * 0.035;
            default:
              dy = wave * 1.2;
          }
          return Transform.translate(
            offset: Offset(0, dy),
            child: Transform.rotate(
              angle: tilt,
              child: Transform.scale(
                scale: scale,
                child: Stack(
                  alignment: Alignment.center,
                  children: <Widget>[
                    child!,
                    if (layer == 'l2' || layer == 'l4' || layer == 'l5')
                      Positioned.fill(
                        child: CustomPaint(
                          painter: _ModelFxPainter(
                            layer: layer,
                            t: t,
                            tone: tone,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          );
        },
        child: Image.asset(
          asset,
          height: _modelHeight,
          fit: BoxFit.contain,
          // A missing artwork must not blank the hero: the plate under
          // it still tells the whole story.
          errorBuilder: (context, error, stack) =>
              const SizedBox(height: _modelHeight),
        ),
      ),
    );
  }
}

/// The moving part of a model, painted over its artwork: the radar's
/// sweep and rings, the conveyor's travelling dots and sheet, the
/// brain's pulse rings. Coordinates are shares of the model's box, so
/// the effect sits on the artwork at any size the orbit gives it.
class _ModelFxPainter extends CustomPainter {
  const _ModelFxPainter({
    required this.layer,
    required this.t,
    required this.tone,
  });

  final String layer;
  final double t;
  final Color tone;

  @override
  void paint(Canvas canvas, Size size) {
    final Paint ink = Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round;
    if (layer == 'l2') {
      // The dish sits high in the artwork; the sweep turns about it and
      // a ring leaves it once a cycle, fading as it grows.
      final Offset dish = Offset(size.width * 0.52, size.height * 0.24);
      final double radius = size.height * 0.34;
      canvas.drawArc(
        Rect.fromCircle(center: dish, radius: radius * 0.72),
        t * _turn,
        1.15,
        false,
        ink
          ..strokeWidth = 2.4
          ..color = tone.withValues(alpha: 0.55),
      );
      for (int ring = 0; ring < 2; ring++) {
        final double p = (t + ring * 0.5) % 1;
        canvas.drawCircle(
          dish,
          radius * (0.25 + p * 0.85),
          ink
            ..strokeWidth = 1.4
            ..color = tone.withValues(alpha: 0.34 * (1 - p)),
        );
      }
    } else if (layer == 'l4') {
      // The conveyor runs from lower-left up into the scanner arch:
      // dots travel that line and a sheet rides it, easing in and out.
      final Offset from = Offset(size.width * 0.30, size.height * 0.78);
      final Offset to = Offset(size.width * 0.56, size.height * 0.58);
      final Paint dot = Paint()..color = tone.withValues(alpha: 0.75);
      for (int i = 0; i < 4; i++) {
        final double p = (t + i * 0.25) % 1;
        canvas.drawCircle(Offset.lerp(from, to, p)!, 2.1, dot);
      }
      final double ride = (math.sin(t * _turn) + 1) / 2;
      final Offset sheet = Offset.lerp(from, to, 0.18 + ride * 0.55)!;
      canvas.save();
      canvas.translate(sheet.dx, sheet.dy - size.height * 0.07);
      canvas.rotate(-0.32);
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromCenter(
            center: Offset.zero,
            width: size.width * 0.13,
            height: size.height * 0.11,
          ),
          const Radius.circular(2),
        ),
        Paint()..color = Colors.white.withValues(alpha: 0.88),
      );
      canvas.restore();
    } else if (layer == 'l5') {
      final Offset brain = Offset(size.width * 0.5, size.height * 0.30);
      for (int ring = 0; ring < 2; ring++) {
        final double p = (t + ring * 0.5) % 1;
        canvas.drawCircle(
          brain,
          size.height * (0.14 + p * 0.30),
          ink
            ..strokeWidth = 1.4
            ..color = tone.withValues(alpha: 0.30 * (1 - p)),
        );
      }
    }
  }

  @override
  bool shouldRepaint(_ModelFxPainter old) =>
      old.layer != layer || old.t != t || old.tone != tone;
}
