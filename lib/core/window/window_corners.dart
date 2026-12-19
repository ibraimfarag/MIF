// Rounded window corners for the frameless MICS window, at an exact radius.
//
// The approved radius is 28 logical px — noticeably larger than the Windows 11
// system rounding (~8 px), which `DWMWA_WINDOW_CORNER_PREFERENCE` cannot be
// told to exceed: that attribute only picks round / small-round / square. So
// the exact shape is a native window region (`CreateRoundRectRgn`, whose
// ellipse width/height are diameters — twice the radius), installed on every
// Windows version, and DWM corner preference is pinned to DONOTROUND so the
// compositor never adds a second, smaller clip inside ours.
//
// No DWM frame extension: extending the frame paints a light non-client
// outline around the region (the white border this once shipped with), and
// the corners must be transparent, not outlined. The region alone clips;
// DWM still shadows the window outline.
//
// A region is never left installed while maximized (it would cut the corners
// of a full-screen window): maximized is square, and the region is re-applied
// — at the then-current size — on restore and on every resize. Failures are
// non-fatal: the window simply stays rectangular on an OS that refuses.

import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:mics_app/core/window/app_identity.dart';

class WindowCorners {
  /// The approved corner radius, in logical pixels. Scaled by the window DPI
  /// before use; the region ellipse is twice this (a diameter).
  static const int baseRadius = 28;

  static bool _regionInstalled = false;

  /// Applies (or removes) the exact rounded corners on the main window.
  ///
  /// [rounded] is false while maximized, which stays square.
  static void apply({required bool rounded, bool dark = true}) {
    if (!Platform.isWindows) return;
    try {
      final user32 = DynamicLibrary.open('user32.dll');
      final dwmapi = DynamicLibrary.open('dwmapi.dll');

      final findWindow = user32.lookupFunction<
          IntPtr Function(Pointer<Utf16>, Pointer<Utf16>),
          int Function(Pointer<Utf16>, Pointer<Utf16>)>('FindWindowW');
      final title = appDisplayName.toNativeUtf16();
      final hwnd = findWindow(Pointer.fromAddress(0), title);
      malloc.free(title);
      if (hwnd == 0) return;

      final dpr = _dpiScale(user32, hwnd);

      // Pin DWM's own rounding off: our region is the only clip, at exactly
      // [baseRadius], on Windows 11 and 10 alike.
      final setAttr = dwmapi.lookupFunction<
          IntPtr Function(IntPtr, IntPtr, Pointer<Void>, IntPtr),
          int Function(int, int, Pointer<Void>, int)>('DwmSetWindowAttribute');
      final pref = malloc<Uint32>();
      pref.value = 1; // DWMWCP_DONOTROUND
      setAttr(hwnd, 33 /* DWMWA_WINDOW_CORNER_PREFERENCE */, pref.cast(), 4);
      // The non-client resize frame sits inside the region; left alone DWM
      // paints it white — the white outline around the window. Paint caption
      // and border in the theme's surface colour instead (COLORREF is BGR):
      // dark plum #241832, light white. The corners stay transparent because
      // the region, not the frame, defines the outline.
      pref.value = dark ? 0x00321824 : 0x00FFFFFF;
      setAttr(hwnd, 34 /* DWMWA_BORDER_COLOR */, pref.cast(), 4);
      setAttr(hwnd, 35 /* DWMWA_CAPTION_COLOR */, pref.cast(), 4);
      malloc.free(pref);

      if (!rounded) {
        _applyRegion(user32, hwnd, 0);
        return;
      }
      _applyRegion(user32, hwnd, (baseRadius * dpr).round());
    } catch (_) {
      // Older Windows: square corners, no failure surfaced to the user.
    }
  }

  /// Installs a round-rect region of corner [radiusPx] device pixels, or
  /// removes the region when [radiusPx] is 0 (maximized / square).
  static void _applyRegion(DynamicLibrary user32, int hwnd, int radiusPx) {
    final setWindowRgn = user32.lookupFunction<
        Int32 Function(IntPtr, IntPtr, Int32),
        int Function(int, int, int)>('SetWindowRgn');
    if (radiusPx <= 0) {
      if (_regionInstalled) setWindowRgn(hwnd, 0, 1);
      _regionInstalled = false;
      return;
    }
    final getRect = user32.lookupFunction<
        Int32 Function(IntPtr, Pointer<Int32>),
        int Function(int, Pointer<Int32>)>('GetWindowRect');
    final rect = malloc<Int32>(4);
    if (getRect(hwnd, rect) == 0) {
      malloc.free(rect);
      return;
    }
    final w = rect[2] - rect[0];
    final h = rect[3] - rect[1];
    malloc.free(rect);
    if (w <= 0 || h <= 0) return;

    final gdi32 = DynamicLibrary.open('gdi32.dll');
    final createRoundRectRgn = gdi32.lookupFunction<
        IntPtr Function(Int32, Int32, Int32, Int32, Int32, Int32),
        int Function(int, int, int, int, int, int)>('CreateRoundRectRgn');
    // +1 on width/height: a region excludes the right/bottom edge pixel.
    // The last two arguments are the ellipse width/height — diameters, so
    // twice the corner radius. (Passing the radius itself, as this file once
    // did, silently halves the corner.)
    final diameter = radiusPx * 2;
    final rgn = createRoundRectRgn(0, 0, w + 1, h + 1, diameter, diameter);
    if (rgn == 0) return;
    // Windows owns the region after SetWindowRgn succeeds.
    _regionInstalled = setWindowRgn(hwnd, rgn, 1) != 0;
  }

  /// Device pixel ratio of the window (96 DPI = 1.0).
  static double _dpiScale(DynamicLibrary user32, int hwnd) {
    try {
      final getDpi = user32.lookupFunction<Uint32 Function(IntPtr),
          int Function(int)>('GetDpiForWindow');
      final dpi = getDpi(hwnd);
      if (dpi >= 72 && dpi <= 480) return dpi / 96.0;
    } catch (_) {}
    return 1.0;
  }
}
