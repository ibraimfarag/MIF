import Cocoa
import FlutterMacOS
import ServiceManagement

class MainFlutterWindow: NSWindow {
  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)
    registerHelperChannel(messenger: flutterViewController.engine.binaryMessenger)

    super.awakeFromNib()
  }

  // The privileged helper is an SMAppService LaunchDaemon
  // (Contents/Library/LaunchDaemons/com.kullworks.mics.helper.plist,
  // bundled by scripts/package-macos.sh). Only the signed app can
  // register it, and macOS then asks the user to approve it in
  // System Settings -> General -> Login Items & Extensions; the
  // engine cannot do this step, which is why it lives here and the
  // Dart side (helper_status.dart) calls it on macOS instead of the
  // engine's helper.install. SMAppService needs macOS 13+; on 12 the
  // channel answers with that fact instead of pretending.
  private func registerHelperChannel(messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(
      name: "com.kullworks.mics/helper", binaryMessenger: messenger)
    channel.setMethodCallHandler { call, result in
      guard #available(macOS 13.0, *) else {
        result(FlutterError(
          code: "unsupported",
          message: "the privileged helper needs macOS 13 or newer (SMAppService)",
          details: nil))
        return
      }
      let service = SMAppService.daemon(
        plistName: "com.kullworks.mics.helper.plist")
      switch call.method {
      case "status":
        result(Self.statusName(service.status))
      case "register":
        do {
          try service.register()
          result(Self.statusName(service.status))
        } catch {
          result(FlutterError(
            code: "register_failed",
            message: "helper registration failed: \(error.localizedDescription). "
              + "A Developer ID signed build in /Applications is required.",
            details: nil))
        }
      case "unregister":
        service.unregister { error in
          if let error = error {
            result(FlutterError(
              code: "unregister_failed",
              message: "helper unregistration failed: \(error.localizedDescription)",
              details: nil))
          } else {
            result(Self.statusName(service.status))
          }
        }
      case "openLoginItems":
        SMAppService.openSystemSettingsLoginItems()
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  @available(macOS 13.0, *)
  private static func statusName(_ status: SMAppService.Status) -> String {
    switch status {
    case .notRegistered: return "not_registered"
    case .enabled: return "enabled"
    case .requiresApproval: return "requires_approval"
    case .notFound: return "not_found"
    @unknown default: return "unknown"
    }
  }
}
