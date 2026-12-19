// Rounded window corners for the frameless MICS window, at an exact radius.
//
// The shape itself is native, in the Windows runner
// (`windows/runner/flutter_window.cpp`): a `CreateRoundRectRgn` region at
// exactly [baseRadius] logical px, rebuilt after every size, DPI, or
// maximized/full-screen change, and removed while maximized so that state
// stays square. DWM's own rounding stays off and no DWM border/caption
// colour is drawn, so the corners are transparent with no white outline.
//
// It has to be native. From Dart the region could only be rebuilt on
// window_manager's events, and those arrive at the wrong time: `resize`
// is emitted from WM_SIZING, before the window has its new size, and a
// programmatic setSize (the compact toggle, a scripted resize) emits no
// resize event at all. The region then stayed built for the old size —
// one rounded corner and three square ones, or the new bounds clipped.
//
// Dart's one remaining job is the theme: the runner paints the 8 px
// non-client resize borders in the surface colour, and only Dart knows
// whether that is the dark plum or the light white.

import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';

class WindowCorners {
  /// The approved corner radius, in logical pixels. The runner mirrors
  /// this as `kWindowCornerRadius` and scales it by the window DPI; a
  /// test pins the two together.
  static const int baseRadius = 28;

  static const MethodChannel _channel = MethodChannel('mics/window');

  /// Tells the runner which surface colour to paint the window frame in.
  /// Best-effort: on a platform without the runner channel the frame
  /// simply keeps the colour it already has.
  static void apply({required bool dark}) {
    if (!Platform.isWindows) return;
    unawaited(
      _channel
          .invokeMethod<void>('setFrameColour', <String, dynamic>{
            'dark': dark,
          })
          .catchError((Object _) {}),
    );
  }
}
