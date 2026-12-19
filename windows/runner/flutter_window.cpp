#include "flutter_window.h"

#include <dwmapi.h>
#include <shellapi.h>
#include <windows.h>

#include <optional>
#include <string>
#include <vector>

#include "flutter/generated_plugin_registrant.h"

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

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
      // set as the DWM border colour; the Flutter child covers the client
      // area, so only the frame strip keeps this colour. Corners stay
      // transparent: the window region clips them, nothing paints there.
      COLORREF colour = RGB(0x24, 0x18, 0x32);
      DwmGetWindowAttribute(hwnd, 34 /* DWMWA_BORDER_COLOR */, &colour,
                            sizeof(colour));
      HDC dc = GetWindowDC(hwnd);
      if (dc != nullptr) {
        RECT rect;
        GetWindowRect(hwnd, &rect);
        RECT fill{0, 0, rect.right - rect.left, rect.bottom - rect.top};
        HBRUSH brush = CreateSolidBrush(colour);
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

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
