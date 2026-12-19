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
  // engine's helper.install. SMAppService needs macOS 13+ and a
  // Developer ID build; free/ad-hoc builds and older macOS fall back to
  // the bundled classic-LaunchDaemon installer behind one standard
  // administrator prompt (install-helper-fallback.sh).
  private func registerHelperChannel(messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(
      name: "com.kullworks.mics/helper", binaryMessenger: messenger)
    channel.setMethodCallHandler { call, result in
      switch call.method {
      case "status":
        if #available(macOS 13.0, *) {
          let service = SMAppService.daemon(
            plistName: "com.kullworks.mics.helper.plist")
          result(Self.statusName(service.status))
        } else {
          result(Self.fallbackInstalled ? "enabled_fallback" : "not_registered")
        }
      case "register":
        if #available(macOS 13.0, *) {
          let service = SMAppService.daemon(
            plistName: "com.kullworks.mics.helper.plist")
          do {
            try service.register()
            if service.status == .notFound {
              Self.installFallback(result: result)
            } else {
              result(Self.statusName(service.status))
            }
          } catch {
            // Free/ad-hoc builds have no Developer ID, so SMAppService
            // registration is expected to fail there. Fall back to the
            // classic LaunchDaemon through one standard administrator
            // prompt instead of leaving protection without a helper.
            Self.installFallback(result: result)
          }
        } else {
          Self.installFallback(result: result)
        }
      case "unregister":
        if Self.fallbackInstalled {
          Self.runFallback(action: "uninstall", result: result)
        } else if #available(macOS 13.0, *) {
          let service = SMAppService.daemon(
            plistName: "com.kullworks.mics.helper.plist")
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
        } else {
          result("not_registered")
        }
      case "openLoginItems":
        if #available(macOS 13.0, *) {
          SMAppService.openSystemSettingsLoginItems()
        }
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  private static var fallbackInstalled: Bool {
    FileManager.default.fileExists(
      atPath: "/Library/LaunchDaemons/com.kullworks.mics.helper.plist")
  }

  private static func installFallback(result: @escaping FlutterResult) {
    guard Bundle.main.bundlePath == "/Applications/MICS.app" else {
      result(FlutterError(
        code: "move_to_applications",
        message: "Move MICS.app to Applications first, open it from there, "
          + "then install the helper again.",
        details: nil))
      return
    }
    runFallback(action: "install", result: result)
  }

  // Runs only the script bundled inside this app, with the app path as a
  // quoted argument, through macOS's own administrator prompt. No
  // quarantine removal and no Gatekeeper policy change.
  private static func runFallback(
    action: String, result: @escaping FlutterResult
  ) {
    guard let resources = Bundle.main.resourcePath else {
      result(FlutterError(
        code: "fallback_missing",
        message: "The bundled helper installer is missing from MICS.app.",
        details: nil))
      return
    }
    let script = resources + "/install-helper-fallback.sh"
    guard FileManager.default.fileExists(atPath: script) else {
      result(FlutterError(
        code: "fallback_missing",
        message: "The bundled helper installer is missing from MICS.app.",
        details: nil))
      return
    }
    func shellQuote(_ value: String) -> String {
      "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
    let command = "/bin/sh " + shellQuote(script) + " "
      + shellQuote(Bundle.main.bundlePath) + " " + action
    let appleScript = "do shell script \""
      + command
        .replacingOccurrences(of: "\\", with: "\\\\")
        .replacingOccurrences(of: "\"", with: "\\\"")
      + "\" with administrator privileges"
    DispatchQueue.global(qos: .userInitiated).async {
      let process = Process()
      process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
      process.arguments = ["-e", appleScript]
      let output = Pipe()
      process.standardOutput = output
      process.standardError = output
      do {
        try process.run()
        process.waitUntilExit()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        let text = String(data: data, encoding: .utf8) ?? ""
        DispatchQueue.main.async {
          if process.terminationStatus == 0 {
            result(action == "install" ? "enabled_fallback" : "not_registered")
          } else {
            result(FlutterError(
              code: "fallback_failed",
              message: text.isEmpty
                ? "Helper installation was cancelled or failed."
                : text.trimmingCharacters(in: .whitespacesAndNewlines),
              details: nil))
          }
        }
      } catch {
        DispatchQueue.main.async {
          result(FlutterError(
            code: "fallback_failed",
            message: "Helper installation failed: \(error.localizedDescription)",
            details: nil))
        }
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

