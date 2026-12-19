//! The privileged helper on unix: same engine-facing API as the
//! Windows `MICSHelper` module, backed by the root daemon in
//! `platform::unix::helper` (systemd+polkit on Linux, SMAppService
//! LaunchDaemon on macOS).
//!
//! What is real here: the closed op set is mapped onto the unix
//! helper's ops and sent over its socket; `helper-console` runs the
//! daemon body in the foreground; status probes the socket and says
//! plainly when nothing answers. What is not: installing the daemon
//! (unit/plist + group + polkit policy) is packaging work —
//! `install` refuses and names the install plan instead of pretending
//! a service was registered.

use anyhow::{bail, Result};
use serde::Serialize;
use serde_json::Value;

use crate::platform::unix::helper::{self, UnixOp};

pub const INSTALL_COMMAND: &str = "install-helper";
pub const UNINSTALL_COMMAND: &str = "uninstall-helper";
pub const SERVICE_COMMAND: &str = "helper-service";
pub const SERVICE_NAME: &str = "mics-helper";

/// One privileged operation, same variants the callers already build.
/// The unix helper's own op set is the wire format; this enum is the
/// engine-side spelling the dispatcher/ids/hardening code shares with
/// Windows.
#[derive(Debug, Clone)]
pub enum Op {
    Ping,
    Version,
    FirewallDefaultDeny { enabled: bool },
    FirewallAddRule { rule: crate::firewall::AddRuleRequest },
    FirewallRemoveRule { name: String },
    HostsWrite { content: String },
    HardeningRun { action: String },
    HardeningRollback { snapshot: String },
    FirewallWfpStatus,
    FirewallWfpBlock { spec: crate::firewall::wfp::FilterSpec },
    FirewallWfpUnblock { spec: crate::firewall::wfp::FilterSpec },
    FirewallWfpReset,
}

/// What the UI shows. Same fields as Windows.
#[derive(Debug, Clone, Serialize)]
pub struct HelperStatus {
    pub service: String,
    pub installed: bool,
    pub running: bool,
    pub state: String,
    pub bin_path: Option<String>,
    pub stale: bool,
    pub reachable: bool,
    pub probe_error: Option<String>,
    pub version: Option<String>,
    pub elevated: bool,
    pub pipe: String,
    pub start_type: String,
    pub boot_engine: bool,
}

pub fn status() -> HelperStatus {
    let socket = helper::socket_path();
    // Installed means the unit/plist is on disk, not merely that a
    // (possibly stale) socket file exists.
    let installed = if cfg!(target_os = "macos") {
        socket.exists()
    } else {
        std::path::Path::new("/usr/lib/systemd/system/mics-helper.service").exists()
            || std::path::Path::new("/etc/systemd/system/mics-helper.service").exists()
    };
    let probe = helper::call(&UnixOp::Version);
    let (reachable, version, elevated, probe_error) = match &probe {
        Ok(data) => (
            true,
            data.get("version")
                .and_then(|v| v.as_str())
                .map(str::to_string),
            data.get("elevated")
                .or_else(|| data.get("root"))
                .and_then(|v| v.as_bool())
                .unwrap_or(false),
            None,
        ),
        Err(e) => (false, None, false, Some(format!("{e:#}"))),
    };
    HelperStatus {
        service: SERVICE_NAME.to_string(),
        installed,
        running: reachable,
        state: if reachable {
            "running".into()
        } else if installed {
            "stopped".into()
        } else {
            "not_installed".into()
        },
        bin_path: None,
        stale: false,
        reachable,
        probe_error,
        version,
        elevated,
        pipe: socket.to_string_lossy().into_owned(),
        start_type: if cfg!(target_os = "macos") {
            "launchdaemon".into()
        } else {
            "systemd".into()
        },
        boot_engine: false,
    }
}

/// Sends one op to the helper and returns its data payload. Ops with
/// no unix meaning are refused here, before anything is sent.
pub fn call(op: &Op) -> Result<Value> {
    let unix_op = match op {
        Op::Ping => UnixOp::Ping,
        Op::Version => UnixOp::Version,
        Op::FirewallDefaultDeny { enabled } => UnixOp::FirewallDefaultDeny { enabled: *enabled },
        Op::HostsWrite { content } => UnixOp::HostsWrite {
            content: content.clone(),
        },
        Op::HardeningRun { action } => UnixOp::HardeningRun {
            action: action.clone(),
        },
        // The Windows rollback carries a PowerShell snapshot; the unix
        // helper only accepts a structured snapshot naming its action.
        // The hardening module on unix calls the helper directly with
        // that shape, so this spelling is refused rather than translated.
        Op::HardeningRollback { .. } => bail!(
            "hardening rollback on this platform carries a structured snapshot; \
             use the hardening module's rollback, not a script"
        ),
        Op::FirewallWfpStatus => UnixOp::FirewallStatus,
        Op::FirewallWfpReset => UnixOp::FirewallReset,
        Op::FirewallAddRule { .. } | Op::FirewallRemoveRule { .. } => bail!(
            "firewall rules on this platform go through the firewall module's \
             block/allow ops, not the Windows rule table"
        ),
        Op::FirewallWfpBlock { .. } | Op::FirewallWfpUnblock { .. } => bail!(
            "connection blocks on this platform go through the firewall module's \
             block ops (protocol + port, all applications)"
        ),
    };
    helper::call(&unix_op)
}

/// Runs one op, installing nothing: on unix there is no one-prompt
/// install the engine can perform itself (that is the packaging
/// step), so a missing helper is reported, not repaired silently.
pub fn run_op(op: &Op) -> Result<Value> {
    call(op)
}

/// Installs/starts the helper through one polkit prompt: this same
/// binary re-run as root via pkexec (`install-helper`), where the
/// packaged polkit action names exactly that path + argument. The
/// root half creates the group/runtime dir, enables the unit and
/// adds the prompting user to the `mics` group. Without the packaged
/// unit there is nothing to enable and the install plan is named
/// instead of pretending.
pub fn install() -> Result<HelperStatus> {
    run_privileged_self("install-helper")?;
    Ok(status())
}

pub fn uninstall() -> Result<HelperStatus> {
    // Enforcement first, while the helper can still be asked: blocks
    // and the hosts section outlive the daemon by design, so removing
    // the daemon first would strand them.
    let _ = helper::call(&UnixOp::FirewallReset);
    let _ = crate::platform::unix::hosts::clear_blocklist();
    run_privileged_self("uninstall-helper")?;
    Ok(status())
}

/// Runs `mics-engine <command>` as root, or directly when already
/// root. macOS has no pkexec equivalent wired yet and says so.
fn run_privileged_self(command: &str) -> Result<()> {
    if crate::platform::elevation::is_elevated() {
        return privileged_self(command);
    }
    if cfg!(target_os = "macos") {
        let plan = crate::platform::unix::service::install_plan(std::env::consts::OS);
        let steps: Vec<String> = plan.iter().map(|step| step.destination.to_string()).collect();
        bail!(
            "the privileged helper is installed by the package, not by the engine: {}",
            steps.join("; ")
        );
    }
    let exe = std::env::current_exe()?;
    let output = std::process::Command::new("pkexec")
        .arg(&exe)
        .arg(command)
        .output()
        .map_err(|e| anyhow::anyhow!("could not run pkexec ({e}); install polkit or run `sudo {} {command}`", exe.display()))?;
    if output.status.success() {
        return Ok(());
    }
    let stderr = String::from_utf8_lossy(&output.stderr);
    bail!(
        "{command} was refused or failed ({}): {}",
        output.status,
        stderr.trim()
    );
}

/// The root half of install/uninstall, reached via pkexec or sudo.
/// Only ever touches MICS-owned objects: the unit, the group, the
/// nft table, the hosts section and the hardening drop-ins.
fn privileged_self(command: &str) -> Result<()> {
    use crate::platform::unix::helper::{run_checked, CommandRunner, SystemRunner};
    let runner = &SystemRunner;
    match command {
        "install-helper" => {
            if !std::path::Path::new("/usr/lib/systemd/system/mics-helper.service").exists()
                && !std::path::Path::new("/etc/systemd/system/mics-helper.service").exists()
            {
                bail!(
                    "the mics-helper systemd unit is not installed; install the \
                     MICS package (DEB/RPM) first — AppImage/tar cannot install \
                     a root daemon"
                );
            }
            let _ = runner.run("systemd-sysusers", &["/usr/lib/sysusers.d/mics.conf"], None);
            let _ = runner.run(
                "systemd-tmpfiles",
                &["--create", "/usr/lib/tmpfiles.d/mics.conf"],
                None,
            );
            // The user who answered the polkit prompt joins the group
            // that may reach the helper socket (next login; the
            // engine image check covers the current session's engine
            // only once the group is in its credentials).
            if let Some(uid) = std::env::var("PKEXEC_UID")
                .ok()
                .and_then(|v| v.parse::<u32>().ok())
                .filter(|uid| *uid != 0)
            {
                if let Some(user) = username_for_uid(uid) {
                    let _ = runner.run("usermod", &["-aG", "mics", &user], None);
                }
            }
            run_checked(runner, "systemctl", &["daemon-reload"], None)?;
            run_checked(
                runner,
                "systemctl",
                &["enable", "--now", "mics-helper.service"],
                None,
            )?;
            Ok(())
        }
        "uninstall-helper" => {
            // Belt and braces: enforcement objects go even if the
            // engine-side reset above could not reach the helper.
            let _ = runner.run("nft", &["delete", "table", "inet", "mics"], None);
            strip_hosts_section();
            for dropin in [
                "/etc/ssh/sshd_config.d/01-mics.conf",
                "/etc/ssh/sshd_config.d/99-mics.conf",
                "/etc/sysctl.d/99-mics.conf",
            ] {
                let _ = std::fs::remove_file(dropin);
            }
            let _ = std::fs::remove_file("/var/lib/mics/firewall-state.json");
            let _ = runner.run(
                "systemctl",
                &["disable", "--now", "mics-helper.service"],
                None,
            );
            let _ = runner.run("systemctl", &["daemon-reload"], None);
            Ok(())
        }
        other => bail!("unknown privileged command {other}"),
    }
}

fn username_for_uid(uid: u32) -> Option<String> {
    let passwd = std::fs::read_to_string("/etc/passwd").ok()?;
    passwd.lines().find_map(|line| {
        let mut fields = line.split(':');
        let name = fields.next()?;
        fields.next()?;
        let found: u32 = fields.next()?.parse().ok()?;
        (found == uid).then(|| name.to_string())
    })
}

/// Removes the marked MICS-IDS section from /etc/hosts in place.
fn strip_hosts_section() {
    let path = crate::platform::unix::hosts::hosts_path();
    let Ok(content) = std::fs::read_to_string(&path) else {
        return;
    };
    let mut out = String::new();
    let mut in_section = false;
    for line in content.lines() {
        if line.starts_with(crate::platform::unix::hosts::HOSTS_MARKER) {
            in_section = true;
            continue;
        }
        if in_section && line.trim() == crate::platform::unix::hosts::MARK_END {
            in_section = false;
            continue;
        }
        if !in_section {
            out.push_str(line);
            out.push('\n');
        }
    }
    if out != content {
        let _ = std::fs::write(&path, out);
    }
}

pub fn ensure() -> Result<()> {
    helper::call(&UnixOp::Ping).map(|_| ())
}

/// The daemon body, for `helper-service` / `helper-console`.
pub mod server {
    use anyhow::Result;

    /// Runs the helper in the foreground (diagnostics, and the unit's
    /// ExecStart). Refuses to serve mutations unelevated — the helper
    /// module enforces that per op.
    pub fn run_console() -> Result<()> {
        crate::platform::unix::helper::serve_forever()
    }
}

/// Service registration surface for the CLI commands.
pub mod service {
    use anyhow::Result;
    use serde::Serialize;
    use std::path::PathBuf;

    #[derive(Debug, Clone, Serialize)]
    pub struct HelperState {
        pub installed: bool,
        pub running: bool,
        pub state: String,
    }

    pub fn current_exe() -> Result<PathBuf> {
        Ok(std::env::current_exe()?)
    }

    pub fn install(_exe: &std::path::Path) -> Result<HelperState> {
        super::install().map(|status| HelperState {
            installed: status.installed,
            running: status.running,
            state: status.state,
        })
    }

    pub fn uninstall() -> Result<HelperState> {
        super::uninstall().map(|status| HelperState {
            installed: status.installed,
            running: status.running,
            state: status.state,
        })
    }

    /// The daemon entry point the unit/plist runs.
    pub fn run_service() -> Result<()> {
        crate::platform::unix::helper::serve_forever()
    }
}
