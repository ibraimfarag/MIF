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
    let installed = socket.exists();
    let probe = helper::call(&UnixOp::Version);
    let (reachable, version, elevated, probe_error) = match &probe {
        Ok(data) => (
            true,
            data.get("version")
                .and_then(|v| v.as_str())
                .map(str::to_string),
            data.get("root").and_then(|v| v.as_bool()).unwrap_or(false),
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
            "socket present but not answering".into()
        } else {
            "not installed".into()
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

/// Refused with the install plan named: registering a root daemon is
/// a packaging/administrator step (systemd unit + polkit policy on
/// Linux, a signed SMAppService LaunchDaemon on macOS), and an
/// unelevated engine must not claim it did it.
pub fn install() -> Result<HelperStatus> {
    let plan = crate::platform::unix::service::install_plan(std::env::consts::OS);
    let steps: Vec<String> = plan.iter().map(|step| step.destination.to_string()).collect();
    bail!(
        "the privileged helper is installed by the package, not by the engine: {}",
        steps.join("; ")
    )
}

pub fn uninstall() -> Result<HelperStatus> {
    bail!(
        "the privileged helper is removed by the package manager / administrator \
         (it owns the firewall table/anchor reset); the engine cannot unregister it"
    )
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
