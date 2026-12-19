//! Autostart, service units, and tray/notification ownership on
//! macOS/Linux.
//!
//! Three processes, three owners — the split that keeps privilege and
//! UI apart:
//!
//! | piece | runs as | started by | owns |
//! |---|---|---|---|
//! | privileged helper | root | systemd system unit / SMAppService LaunchDaemon | nft table, pf anchor, `/etc/hosts` section, hardening drop-ins |
//! | engine | the user | systemd user unit / LaunchAgent | collectors, guard poll, IPC to the UI |
//! | Flutter UI | the user | XDG autostart / LaunchAgent (login item) | **tray icon and notifications** |
//!
//! Tray/notification ownership is not negotiable per-OS: the UI owns
//! both on every platform ([`super::TRAY_OWNER`],
//! [`super::NOTIFICATION_OWNER`]). The engine's toast path
//! (`crate::notify`) is Windows-only and the helper must never notify —
//! a root daemon popping UI into a user session is both a security
//! smell and, on macOS, impossible from a LaunchDaemon. Consequences
//! the UI must honour: quitting from the tray stops the UI (and, by
//! policy, asks the engine to stop), but never the helper — enforcement
//! (blocks, default-deny, hosts section) deliberately outlives the UI,
//! exactly like the persistent WFP filters on Windows. Removing
//! enforcement is `firewall.reset` + clearing the hosts section, an
//! explicit action, not a side effect of closing a window.
//!
//! The unit/plist/policy texts below are the single source the
//! packaging files under `packaging/linux/` and `packaging/macos/`
//! mirror; a unit test reads those files and fails on drift, so the
//! shipped files can never quietly diverge from the reviewed text.

/// systemd system unit for the root helper (Linux).
/// `packaging/linux/mics-helper.service`.
pub const LINUX_HELPER_UNIT: &str = "\
[Unit]
Description=MICS privileged helper (firewall, hosts, hardening)
Documentation=https://kullworks.com
After=network-pre.target
Before=network.target

[Service]
Type=simple
ExecStart=/usr/lib/mics/mics-engine helper-service
Restart=on-failure
RestartSec=2
# Group mics owns the socket directory/file, so group members (the
# engine's user) can connect; the helper additionally checks peer
# credentials and the engine image per connection.
Group=mics
RuntimeDirectory=mics
RuntimeDirectoryMode=0750
# Persisted firewall state + hosts backup; re-applied at startup so
# enforcement survives a reboot.
StateDirectory=mics
StateDirectoryMode=0700
# The helper needs CAP_NET_ADMIN for nft and root for /etc/hosts and the
# hardening drop-ins; everything else is taken away.
CapabilityBoundingSet=CAP_NET_ADMIN CAP_DAC_OVERRIDE CAP_CHOWN CAP_MAC_ADMIN CAP_SYS_ADMIN
AmbientCapabilities=CAP_NET_ADMIN
NoNewPrivileges=true
ProtectSystem=strict
ReadWritePaths=/etc/hosts /etc/ssh/sshd_config.d /etc/sysctl.d /etc/selinux /run/mics /var/lib/mics
ProtectHome=true
PrivateTmp=true
PrivateDevices=true
ProtectKernelTunables=false
ProtectKernelModules=true
ProtectControlGroups=true
ProtectHostname=true
ProtectClock=true
RestrictAddressFamilies=AF_UNIX AF_NETLINK
LockPersonality=true
MemoryDenyWriteExecute=true
RestrictSUIDSGID=true

[Install]
WantedBy=multi-user.target
";

/// tmpfiles.d entry creating the helper socket directory at boot.
/// `packaging/linux/mics.tmpfiles.conf`.
pub const LINUX_TMPFILES: &str = "\
# MICS helper socket directory: root-owned, group-accessible only.
d /run/mics 0750 root mics -
";

/// sysusers.d entry for the group allowed to reach the helper socket.
/// `packaging/linux/mics.sysusers.conf`.
pub const LINUX_SYSUSERS: &str = "\
# MICS: group whose members may connect to the privileged helper socket.
g mics -
";

/// polkit action for the one interactive step: starting/stopping the
/// helper from Settings. Day-to-day ops go over the socket and never
/// prompt. `packaging/linux/com.kullworks.mics.helper.policy`.
pub const LINUX_POLKIT_POLICY: &str = "\
<?xml version=\"1.0\" encoding=\"UTF-8\"?>
<!DOCTYPE policyconfig PUBLIC
 \"-//freedesktop//DTD PolicyKit Policy Configuration 1.0//EN\"
 \"http://www.freedesktop.org/standards/polkit/policyconfig-1.dtd\">
<policyconfig>
  <vendor>KullWorks</vendor>
  <vendor_url>https://kullworks.com</vendor_url>
  <!-- pkexec matches these annotations: only this exact binary with
       this exact first argument gets this action; anything else
       falls back to the default pkexec action. -->
  <action id=\"com.kullworks.mics.helper.install\">
    <description>Install and start the MICS privileged helper</description>
    <message>Authentication is required to install the MICS privileged helper</message>
    <defaults>
      <allow_any>auth_admin</allow_any>
      <allow_inactive>auth_admin</allow_inactive>
      <allow_active>auth_admin_keep</allow_active>
    </defaults>
    <annotate key=\"org.freedesktop.policykit.exec.path\">/usr/lib/mics/mics-engine</annotate>
    <annotate key=\"org.freedesktop.policykit.exec.argv1\">install-helper</annotate>
  </action>
  <action id=\"com.kullworks.mics.helper.uninstall\">
    <description>Stop and remove the MICS privileged helper</description>
    <message>Authentication is required to remove the MICS privileged helper</message>
    <defaults>
      <allow_any>auth_admin</allow_any>
      <allow_inactive>auth_admin</allow_inactive>
      <allow_active>auth_admin_keep</allow_active>
    </defaults>
    <annotate key=\"org.freedesktop.policykit.exec.path\">/usr/lib/mics/mics-engine</annotate>
    <annotate key=\"org.freedesktop.policykit.exec.argv1\">uninstall-helper</annotate>
  </action>
</policyconfig>
";

/// systemd user unit for the unelevated engine (Linux).
/// `packaging/linux/mics-engine.service` (installed to
/// `~/.config/systemd/user/` or `/usr/lib/systemd/user/`).
pub const LINUX_ENGINE_USER_UNIT: &str = "\
[Unit]
Description=MICS engine (collectors, guard, UI IPC)
After=network.target

[Service]
Type=simple
ExecStart=/usr/lib/mics/mics-engine service
Restart=on-failure
RestartSec=2
# The IPC socket lives in %t/mics (RuntimeDirectory), mirroring the
# path the UI computes from XDG_RUNTIME_DIR.
RuntimeDirectory=mics
RuntimeDirectoryMode=0700
NoNewPrivileges=true
# Not ProtectSystem=strict / ProtectHome=read-only: the engine's job
# is scanning and quarantining the user's own files, which a
# read-only home would silently break. /etc and /boot stay read-only.
ProtectSystem=full
ProtectHome=false

[Install]
WantedBy=default.target
";

/// XDG autostart entry for the UI (tray + notifications owner).
/// `packaging/linux/mics.desktop` (installed to
/// `~/.config/autostart/` or `/etc/xdg/autostart/`).
pub const LINUX_AUTOSTART_DESKTOP: &str = "\
[Desktop Entry]
Type=Application
Name=MICS
Comment=Machine Intel Cyber Security — tray and alerts
Exec=/usr/lib/mics/mics_app --tray
Icon=mics
Terminal=false
X-GNOME-Autostart-enabled=true
Categories=System;Security;
";

/// LaunchDaemon plist for the root helper (macOS), registered with
/// `SMAppService.daemon(plistName:)` from the signed app — see
/// `packaging/macos/README.md` for the signing/approval requirements.
/// `packaging/macos/com.kullworks.mics.helper.plist`.
pub const MACOS_HELPER_PLIST: &str = "\
<?xml version=\"1.0\" encoding=\"UTF-8\"?>
<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">
<plist version=\"1.0\">
<dict>
  <key>Label</key>
  <string>com.kullworks.mics.helper</string>
  <key>BundleProgram</key>
  <string>Contents/MacOS/mics-engine</string>
  <key>ProgramArguments</key>
  <array>
    <string>mics-engine</string>
    <string>helper-service</string>
  </array>
  <key>RunAtLoad</key>
  <true/>
  <key>KeepAlive</key>
  <true/>
  <key>ThrottleInterval</key>
  <integer>10</integer>
  <key>AssociatedBundleIdentifiers</key>
  <array>
    <string>com.kullworks.micsApp</string>
  </array>
  <key>MachServices</key>
  <dict>
    <key>com.kullworks.mics.helper</key>
    <true/>
  </dict>
  <key>StandardOutPath</key>
  <string>/var/log/mics-helper.log</string>
  <key>StandardErrorPath</key>
  <string>/var/log/mics-helper.log</string>
</dict>
</plist>
";

/// LaunchAgent plist for the unelevated engine (macOS login session).
/// `packaging/macos/com.kullworks.mics.engine.plist`.
pub const MACOS_ENGINE_PLIST: &str = "\
<?xml version=\"1.0\" encoding=\"UTF-8\"?>
<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">
<plist version=\"1.0\">
<dict>
  <key>Label</key>
  <string>com.kullworks.mics.engine</string>
  <key>ProgramArguments</key>
  <array>
    <string>/Applications/MICS.app/Contents/MacOS/mics-engine</string>
    <string>service</string>
  </array>
  <key>RunAtLoad</key>
  <true/>
  <key>KeepAlive</key>
  <dict>
    <key>SuccessfulExit</key>
    <false/>
  </dict>
  <key>ThrottleInterval</key>
  <integer>10</integer>
</dict>
</plist>
";

/// The two lines the macOS install step adds to `/etc/pf.conf` (with a
/// timestamped backup first), so the MICS anchor is evaluated.
/// `packaging/macos/pf.conf.snippet`.
pub const MACOS_PF_CONF_SNIPPET: &str = "\
# BEGIN MICS (managed — remove these lines to uninstall the anchor)
anchor \"com.kullworks.mics\"
load anchor \"com.kullworks.mics\" from \"/etc/pf.anchors/com.kullworks.mics\"
# END MICS
";

/// One file an installer places, and how uninstall removes it. The
/// plan is data so packaging scripts and the in-app installer read the
/// same list the tests check.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct InstallStep {
    pub source: &'static str,
    pub destination: &'static str,
    pub mode: &'static str,
    pub removal: &'static str,
}

/// Install plan per OS. Enforcement objects (nft table / pf anchor /
/// hosts section) are removed by helper ops, not by deleting files —
/// the last step of each plan says so, because an uninstall that only
/// deletes files would leave blocks running with no UI to lift them.
pub fn install_plan(os: &str) -> Vec<InstallStep> {
    match os {
        "linux" => vec![
            InstallStep {
                source: "packaging/linux/mics.sysusers.conf",
                destination: "/usr/lib/sysusers.d/mics.conf",
                mode: "0644",
                removal: "delete file; group remains until groupdel mics",
            },
            InstallStep {
                source: "packaging/linux/mics.tmpfiles.conf",
                destination: "/usr/lib/tmpfiles.d/mics.conf",
                mode: "0644",
                removal: "delete file and /run/mics",
            },
            InstallStep {
                source: "packaging/linux/mics-helper.service",
                destination: "/usr/lib/systemd/system/mics-helper.service",
                mode: "0644",
                removal: "systemctl disable --now mics-helper; delete file",
            },
            InstallStep {
                source: "packaging/linux/com.kullworks.mics.helper.policy",
                destination: "/usr/share/polkit-1/actions/com.kullworks.mics.helper.policy",
                mode: "0644",
                removal: "delete file",
            },
            InstallStep {
                source: "packaging/linux/mics-engine.service",
                destination: "/usr/lib/systemd/user/mics-engine.service",
                mode: "0644",
                removal: "systemctl --user disable --now mics-engine; delete file",
            },
            InstallStep {
                source: "packaging/linux/mics.desktop",
                destination: "/etc/xdg/autostart/mics.desktop",
                mode: "0644",
                removal: "delete file",
            },
            InstallStep {
                source: "(helper op)",
                destination: "nft table inet mics + /etc/hosts MICS-IDS section",
                mode: "-",
                removal: "firewall.reset + clear hosts section BEFORE stopping the helper",
            },
        ],
        "macos" => vec![
            InstallStep {
                source: "packaging/macos/com.kullworks.mics.helper.plist",
                destination: "MICS.app/Contents/Library/LaunchDaemons/com.kullworks.mics.helper.plist",
                mode: "0644",
                removal: "SMAppService unregister; user may also remove it in System Settings → Login Items",
            },
            InstallStep {
                source: "packaging/macos/com.kullworks.mics.engine.plist",
                destination: "/Library/LaunchAgents/com.kullworks.mics.engine.plist (PKG) or ~/Library/LaunchAgents/ (DMG, manual)",
                mode: "0644",
                removal: "launchctl bootout gui/$UID/com.kullworks.mics.engine; delete file",
            },
            InstallStep {
                source: "packaging/macos/pf.conf.snippet",
                destination: "/etc/pf.conf (appended, backup kept)",
                mode: "0644",
                removal: "remove the BEGIN/END MICS lines; pfctl -f /etc/pf.conf",
            },
            InstallStep {
                source: "(helper op)",
                destination: "pf anchor com.kullworks.mics + /etc/pf.anchors/com.kullworks.mics + /etc/hosts section",
                mode: "-",
                removal: "firewall.reset + clear hosts section BEFORE unregistering the daemon",
            },
        ],
        _ => Vec::new(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// The packaging files must mirror the reviewed constants exactly.
    /// Skipped (not failed) when the packaging tree is absent, e.g. a
    /// source tarball of the engine alone.
    fn assert_packaging_matches(relative: &str, expected: &str) {
        let path = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
            .join("..")
            .join(relative);
        match std::fs::read_to_string(&path) {
            Ok(actual) => assert_eq!(
                actual.replace("\r\n", "\n"),
                expected,
                "{relative} drifted from service.rs"
            ),
            Err(_) => eprintln!("skipping packaging drift check for {relative} (absent)"),
        }
    }

    #[test]
    fn packaging_files_mirror_the_constants() {
        assert_packaging_matches("packaging/linux/mics-helper.service", LINUX_HELPER_UNIT);
        assert_packaging_matches("packaging/linux/mics.tmpfiles.conf", LINUX_TMPFILES);
        assert_packaging_matches("packaging/linux/mics.sysusers.conf", LINUX_SYSUSERS);
        assert_packaging_matches(
            "packaging/linux/com.kullworks.mics.helper.policy",
            LINUX_POLKIT_POLICY,
        );
        assert_packaging_matches(
            "packaging/linux/mics-engine.service",
            LINUX_ENGINE_USER_UNIT,
        );
        assert_packaging_matches("packaging/linux/mics.desktop", LINUX_AUTOSTART_DESKTOP);
        assert_packaging_matches(
            "packaging/macos/com.kullworks.mics.helper.plist",
            MACOS_HELPER_PLIST,
        );
        assert_packaging_matches(
            "packaging/macos/com.kullworks.mics.engine.plist",
            MACOS_ENGINE_PLIST,
        );
        assert_packaging_matches("packaging/macos/pf.conf.snippet", MACOS_PF_CONF_SNIPPET);
    }

    #[test]
    fn macos_plists_run_the_real_subcommands() {
        // `serve` is stdio and `helper` does not exist: either spelling
        // here is a daemon that exits at once and restart-loops.
        assert!(MACOS_HELPER_PLIST.contains("<string>helper-service</string>"));
        assert!(MACOS_ENGINE_PLIST.contains("<string>service</string>"));
        assert!(!MACOS_ENGINE_PLIST.contains("<string>serve</string>"));
        assert!(MACOS_ENGINE_PLIST
            .contains("/Applications/MICS.app/Contents/MacOS/mics-engine"));
    }

    #[test]
    fn helper_unit_is_sandboxed_and_never_a_shell() {
        assert!(LINUX_HELPER_UNIT.contains("NoNewPrivileges=true"));
        assert!(LINUX_HELPER_UNIT.contains("ProtectSystem=strict"));
        assert!(!LINUX_HELPER_UNIT.contains("/bin/sh"));
        assert!(LINUX_HELPER_UNIT.contains("ExecStart=/usr/lib/mics/mics-engine helper-service"));
    }

    #[test]
    fn install_plans_end_with_enforcement_removal() {
        for os in ["linux", "macos"] {
            let plan = install_plan(os);
            assert!(!plan.is_empty());
            let last = plan.last().unwrap();
            assert!(
                last.removal.contains("firewall.reset"),
                "{os} plan must remove enforcement before the helper: {last:?}"
            );
        }
        assert!(install_plan("windows").is_empty());
    }
}
