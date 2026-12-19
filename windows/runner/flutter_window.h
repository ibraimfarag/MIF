#ifndef RUNNER_FLUTTER_WINDOW_H_
#define RUNNER_FLUTTER_WINDOW_H_

#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>

#include <memory>

#include "win32_window.h"

// A window that does nothing but host a Flutter view.
class FlutterWindow : public Win32Window {
 public:
  // Creates a new FlutterWindow hosting a Flutter view running |project|.
  explicit FlutterWindow(const flutter::DartProject& project);
  virtual ~FlutterWindow();

 protected:
  // Win32Window:
  bool OnCreate() override;
  void OnDestroy() override;
  LRESULT MessageHandler(HWND window, UINT const message, WPARAM const wparam,
                         LPARAM const lparam) noexcept override;

 private:
  // Rebuilds the main window's rounded-corner region for its current size
  // (or removes it while maximized / full-screen). A no-op for the guest
  // windows this same executable hosts (alert cards, Quick Control).
  void ApplyWindowCorners(HWND hwnd);

  // The project to run.
  flutter::DartProject project_;

  // The Flutter instance hosted by this window.
  std::unique_ptr<flutter::FlutterViewController> flutter_controller_;

  // Forwards Explorer drag-and-drop paths to Dart (`mics/drop`).
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      drop_channel_;

  // Receives the theme's frame colour from Dart (`mics/window`), used to
  // paint the non-client resize borders so they match the surface.
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      window_channel_;

  // False for the guest windows (alert cards, Quick Control): only the main
  // window carries the approved 28 px corner region.
  bool is_main_window_ = true;

  // The non-client frame colour; dark surface until Dart reports the theme.
  COLORREF frame_colour_ = RGB(0x24, 0x18, 0x32);

  // The shape the installed region was built for, so a size/DPI/state change
  // that changes nothing does not reinstall it (SetWindowRgn itself posts a
  // position-changed message, which would otherwise loop).
  int region_width_ = -1;
  int region_height_ = -1;
  int region_radius_ = -1;
  bool region_rounded_ = false;
  bool applying_corners_ = false;
};

#endif  // RUNNER_FLUTTER_WINDOW_H_
