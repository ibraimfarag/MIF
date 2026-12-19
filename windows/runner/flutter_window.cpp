#include "flutter_window.h"

#include <dwmapi.h>
#include <shellapi.h>
#include <windows.h>

#include <cmath>
#include <optional>
#include <string>
#include <vector>

#include "flutter/generated_plugin_registrant.h"

namespace {

// The approved corner radius, in logical pixels. Dart mirrors this as
// WindowCorners.baseRadius; a test pins the two together.
constexpr int kWindowCornerRadius = 28;

// DWM attributes that may not be in older SDK headers.
#ifndef DWMWA_WINDOW_CORNER_PREFERENCE
#define DWMWA_WINDOW_CORNER_PREFERENCE 33
#endif
#ifndef DWMWA_BORDER_COLOR
#define DWMWA_BORDER_COLOR 34
#endif
#ifndef DWMWA_CAPTION_COLOR
#define DWMWA_CAPTION_COLOR 35
#endif
#ifndef DWMWA_COLOR_NONE
#define DWMWA_COLOR_NONE 0xFFFFFFFE
#endif
#ifndef DWMWCP_DONOTROUND
#define DWMWCP_DONOTROUND 1
#endif

// This same executable hosts two guest windows (desktop alert cards and
// Quick Control), started with these arguments. They keep their own shape;
// only the main window gets the corner region.
bool IsGuestWindow() {
  const wchar_t* command_line = GetCommandLineW();
  if (command_line == nullptr) return false;
  const std::wstring line(command_line);
  return line.find(L"--alert-window") != std::wstring::npos ||
         line.find(L"--quick-control-window") != std::wstring::npos;
}

// True when the window covers its whole monitor: full-screen, where the
// corners stay square exactly as they do while maximized.
bool CoversMonitor(HWND hwnd, const RECT& rect) {
  HMONITOR monitor = MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST);
  if (monitor == nullptr) return false;
  MONITORINFO info{};
  info.cbSize = sizeof(info);
  if (!GetMonitorInfoW(monitor, &info)) return false;
  return rect.left <= info.rcMonitor.left && rect.top <= info.rcMonitor.top &&
         rect.right >= info.rcMonitor.right &&
         rect.bottom >= info.rcMonitor.bottom;
}

}  // namespace

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  is_main_window_ = !IsGuestWindow();

  RECT frame = GetClientArea();

  // The size here must match the window dimensions to avoid unnecessary surface
  // creation / destruction in the startup path.
  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  // Ensure that basic setup of the controller was successful.
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  // Explorer drag-and-drop onto the window: the scanner takes the dropped
  // files/folders as custom targets. The message filter lets drops through
  // even when this process runs elevated (UIPI would otherwise refuse them).
  drop_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), "mics/drop",
          &flutter::StandardMethodCodec::GetInstance());
  DragAcceptFiles(GetHandle(), TRUE);
  ChangeWindowMessageFilterEx(GetHandle(), WM_DROPFILES, MSGFLT_ALLOW,
                              nullptr);
  ChangeWindowMessageFilterEx(GetHandle(), WM_COPYDATA, MSGFLT_ALLOW, nullptr);
  ChangeWindowMessageFilterEx(GetHandle(), 0x0049 /* WM_COPYGLOBALDATA */,
                              MSGFLT_ALLOW, nullptr);

  // Dart reports the theme so the non-client resize borders paint in the
  // surface colour. The shape itself is native (ApplyWindowCorners): Dart
  // only ever learned about a resize before it happened (window_manager
  // emits `resize` from WM_SIZING) or not at all (a programmatic setSize),
  // which left a region built for the old size clipping the new one — one
  // rounded corner and three square ones.
  window_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), "mics/window",
          &flutter::StandardMethodCodec::GetInstance());
  window_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        if (call.method_name() == "setFrameColour") {
          bool dark = true;
          if (const auto* args =
                  std::get_if<flutter::EncodableMap>(call.arguments())) {
            auto it = args->find(flutter::EncodableValue("dark"));
            if (it != args->end()) {
              if (const auto* value = std::get_if<bool>(&it->second)) {
                dark = *value;
              }
            }
          }
          // Dark surface #241832, light surface #FFFFFF (AppColors.surface).
          frame_colour_ = dark ? RGB(0x24, 0x18, 0x32) : RGB(0xFF, 0xFF, 0xFF);
          if (GetHandle() != nullptr) {
            RedrawWindow(GetHandle(), nullptr, nullptr,
                         RDW_INVALIDATE | RDW_FRAME | RDW_UPDATENOW);
          }
          result->Success();
        } else {
          result->NotImplemented();
        }
      });

  ApplyWindowCorners(GetHandle());

  // The window is created hidden and stays hidden until Dart shows it (D-059).
  // It used to be shown on the first frame, which is no longer proof that this
  // process is the window: a launch from Explorer's verb hands itself over to
  // the window that is already open and exits (D-041), and showing on the first
  // frame turned that handover into a window that appeared and vanished. Dart
  // shows it once the engine has answered and the handover has been decided.
  //
  // Flutter can complete the first frame before anything is registered. The
  // following call ensures a frame is pending; it is a no-op if the first frame
  // hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnDestroy() {
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

void FlutterWindow::ApplyWindowCorners(HWND hwnd) {
  if (!is_main_window_ || hwnd == nullptr || applying_corners_) return;
  if (IsIconic(hwnd)) return;  // Restored size arrives with its own WM_SIZE.

  RECT rect;
  if (!GetWindowRect(hwnd, &rect)) return;
  const int width = rect.right - rect.left;
  const int height = rect.bottom - rect.top;
  if (width <= 0 || height <= 0) return;

  // Maximized and full-screen stay square: a region would cut the corners
  // of a window that fills the screen.
  const bool rounded = !IsZoomed(hwnd) && !CoversMonitor(hwnd, rect);

  UINT dpi = GetDpiForWindow(hwnd);
  if (dpi < 72 || dpi > 480) dpi = 96;
  const int radius =
      static_cast<int>(std::lround(kWindowCornerRadius * dpi / 96.0));

  if (width == region_width_ && height == region_height_ &&
      radius == region_radius_ && rounded == region_rounded_) {
    return;
  }

  applying_corners_ = true;

  // Our region is the only clip, at exactly the approved radius:
  // DWM's own rounding (~8 px, and not adjustable) stays off, and no DWM
  // border or caption colour is drawn — that outline is the white/grey
  // line that used to trace the window, worst when it was inactive. The
  // corners outside the region are transparent, not outlined.
  DWORD corner_preference = DWMWCP_DONOTROUND;
  DwmSetWindowAttribute(hwnd, DWMWA_WINDOW_CORNER_PREFERENCE,
                        &corner_preference, sizeof(corner_preference));
  DWORD no_colour = DWMWA_COLOR_NONE;
  DwmSetWindowAttribute(hwnd, DWMWA_BORDER_COLOR, &no_colour,
                        sizeof(no_colour));
  DwmSetWindowAttribute(hwnd, DWMWA_CAPTION_COLOR, &no_colour,
                        sizeof(no_colour));

  bool installed = false;
  if (!rounded) {
    installed = SetWindowRgn(hwnd, nullptr, TRUE) != 0;
  } else {
    // +1 on width/height: a region excludes the right/bottom edge pixel.
    // The last two arguments are the ellipse width/height — diameters, so
    // twice the corner radius.
    HRGN region =
        CreateRoundRectRgn(0, 0, width + 1, height + 1, radius * 2, radius * 2);
    if (region != nullptr) {
      // Windows owns the region after SetWindowRgn succeeds.
      installed = SetWindowRgn(hwnd, region, TRUE) != 0;
      if (!installed) DeleteObject(region);
    }
  }

  applying_corners_ = false;

  if (installed) {
    region_width_ = width;
    region_height_ = height;
    region_radius_ = radius;
    region_rounded_ = rounded;
  }
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  // Give Flutter, including plugins, an opportunity to handle window messages.
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  switch (message) {
    case WM_NCPAINT:
    case WM_ERASEBKGND: {
      // The 8 px non-client resize borders window_manager leaves around the
      // client area are painted white by DWM — a white outline inside the
      // rounded region. Paint the frame in the theme surface colour Dart
      // reported; the Flutter child covers the client area, so only the
      // frame strip keeps this colour, flush with the header and sidebar.
      // Corners stay transparent: the window region clips them, nothing
      // paints there.
      HDC dc = GetWindowDC(hwnd);
      if (dc != nullptr) {
        RECT rect;
        GetWindowRect(hwnd, &rect);
        RECT fill{0, 0, rect.right - rect.left, rect.bottom - rect.top};
        HBRUSH brush = CreateSolidBrush(frame_colour_);
        FillRect(dc, &fill, brush);
        DeleteObject(brush);
        ReleaseDC(hwnd, dc);
      }
      return message == WM_ERASEBKGND ? 1 : 0;
    }
    case WM_DROPFILES: {
      HDROP drop = reinterpret_cast<HDROP>(wparam);
      const UINT count = DragQueryFileW(drop, 0xFFFFFFFF, nullptr, 0);
      flutter::EncodableList paths;
      for (UINT i = 0; i < count; i++) {
        const UINT length = DragQueryFileW(drop, i, nullptr, 0);
        std::vector<wchar_t> buffer(length + 1);
        if (DragQueryFileW(drop, i, buffer.data(), length + 1) == 0) continue;
        const int utf8_length = WideCharToMultiByte(
            CP_UTF8, 0, buffer.data(), -1, nullptr, 0, nullptr, nullptr);
        if (utf8_length <= 1) continue;
        std::vector<char> utf8(utf8_length);
        WideCharToMultiByte(CP_UTF8, 0, buffer.data(), -1, utf8.data(),
                            utf8_length, nullptr, nullptr);
        paths.emplace_back(std::string(utf8.data()));
      }
      DragFinish(drop);
      if (drop_channel_ && !paths.empty()) {
        drop_channel_->InvokeMethod(
            "paths",
            std::make_unique<flutter::EncodableValue>(std::move(paths)));
      }
      return 0;
    }
    case WM_FONTCHANGE:
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
  }

  const LRESULT result =
      Win32Window::MessageHandler(hwnd, message, wparam, lparam);

  // The corner region is built for one exact window size, so it is rebuilt
  // after every message that can have changed that size, the DPI, or the
  // maximized/full-screen state — a drag resize (WM_SIZE per step), a
  // programmatic setSize, the compact toggle, maximize/restore, a move to
  // another monitor. ApplyWindowCorners itself skips an unchanged shape.
  switch (message) {
    case WM_SIZE:
    case WM_WINDOWPOSCHANGED:
    case WM_DPICHANGED:
    case WM_STYLECHANGED:
    case WM_EXITSIZEMOVE:
    case WM_SHOWWINDOW:
      ApplyWindowCorners(hwnd);
      break;
    default:
      break;
  }

  return result;
}
