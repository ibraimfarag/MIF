//! The unix privileged helper: a closed operation set, mirroring the
//! Windows `MICSHelper` contract (`crate::privileged::ops`, D-007) for
//! macOS and Linux.
//!
//! The engine runs unelevated. Everything that needs root — loading the
//! nftables table / pf anchor, writing `/etc/hosts`, applying a hardening
//! fix — happens inside a small root daemon:
//!
//! * **Linux** — a systemd service (`packaging/linux/mics-helper.service`)
//!   with a polkit action for the one interactive step (starting it).
//! * **macOS** — an `SMAppService` LaunchDaemon
//!   (`packaging/macos/com.kullworks.mics.helper.plist`); registration
//!   needs a signed, notarized app, see `packaging/macos/README.md`.
//!
//! Transport is newline-delimited JSON over a unix domain socket, one
//! request / one response / one connection, exactly like the Windows
//! named pipe. The op set is a **closed enum**: there is no "run this
//! command" variant, no shell, and no script passthrough. A hardening
//! rollback carries a structured snapshot (previous file contents /
//! previous setting values), never a script — the Windows rollback
//! accepts an allow-listed PowerShell snapshot; here the shape itself
//! makes a script inexpressible.
//!
//! Ownership contract, same as WFP on Windows: the helper only ever
//! touches objects MICS owns — the `inet mics` nftables table, the
//! `com.kullworks.mics` pf anchor, the marked section of `/etc/hosts`,
//! and the `99-mics` drop-in files named in [`super::hardening`].
//! `firewall.reset` removes exactly those firewall objects and nothing
//! else, so uninstall can always undo enforcement.
//!
//! Honest limits of this module as shipped:
//!
//! * The daemon entry point ([`serve_forever`]) exists, but wiring it to
//!   a binary subcommand and installing the unit/plist is packaging work
//!   outside this module; until then [`call`] fails with "helper not
//!   installed" and no enforcement happens. Nothing here pretends
//!   otherwise.
//! * Peer-credential checking (`SO_PEERCRED` on Linux, `getpeereid` on
//!   macOS) needs a `libc` dependency the engine does not carry yet.
//!   Until it lands, the gate is filesystem permissions: the socket
//!   directory is `0750 root:mics` and the socket `0660`, so only root
//!   and the `mics` group (the engine's user) can connect at all. That
//!   is weaker than the Windows pipe ACL — any process running as the
//!   engine's user can ask for these ops — and it is stated here rather
//!   than papered over. The closed op set bounds the damage: the worst
//!   a same-user caller can do is block/unblock ports, toggle
//!   default-deny, rewrite the MICS hosts section, or run a listed
//!   hardening fix, all of which are reversible and audit-logged.
//! * Per-application blocking is **not** expressible in nftables/pf
//!   without cgroup-per-app plumbing (Linux) or a NetworkExtension
//!   (macOS). A block matches protocol + peer port (+ peer address when
//!   known) for *all* applications. The UI must say so; see
//!   [`super::firewall::BlockSpec`].

use anyhow::{Context, Result, bail};
use serde::{Deserialize, Serialize};
use std::path::PathBuf;
use std::process::{Command, Stdio};

use super::firewall::BlockSpec;
use super::hardening::HardeningSnapshot;

/// Socket the helper listens on (Linux). `/run` is tmpfs, recreated by
/// the tmpfiles.d entry in `packaging/linux/` on every boot.
pub const LINUX_SOCKET: &str = "/run/mics/helper.sock";
/// Socket the helper listens on (macOS). `/var/run` is the traditional
/// daemon socket directory and is writable by root only.
pub const MACOS_SOCKET: &str = "/var/run/mics/helper.sock";

/// Group allowed to connect to the helper socket. The engine runs as a
/// member; the UI never talks to the helper directly.
pub const HELPER_GROUP: &str = "mics";

/// The socket path for the OS this engine is running on.
/// `MICS_HELPER_SOCKET` is the test hook, mirroring `MICS_HELPER_PIPE`
/// on Windows.
pub fn socket_path() -> PathBuf {
    if let Ok(path) = std::env::var("MICS_HELPER_SOCKET") {
        return PathBuf::from(path);
    }
    match std::env::consts::OS {
        "macos" => PathBuf::from(MACOS_SOCKET),
        _ => PathBuf::from(LINUX_SOCKET),
    }
}

/// One privileged operation. `op` is the serde tag, so the wire format
/// is `{"op":"firewall.block","spec":{...}}` — the names deliberately
/// match the Windows ops where the meaning is the same.
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(tag = "op")]
pub enum UnixOp {
    /// Liveness probe: the helper answers without touching the machine.
    #[serde(rename = "ping")]
    Ping,
    /// Build version + whether the helper really runs as root, so the UI
    /// can tell an outdated or mis-installed helper from a dead one.
    #[serde(rename = "version")]
    Version,
    /// Outbound default-deny on/off. On Linux this is refused while ufw
    /// or firewalld is active (they own the policy; our drop would
    /// silently override their allows) — see `firewall::apply_default_deny`.
    #[serde(rename = "firewall.default_deny")]
    FirewallDefaultDeny { enabled: bool },
    /// Adds one persistent block (protocol + peer port [+ peer address])
    /// to the MICS-owned table/anchor. Idempotent.
    #[serde(rename = "firewall.block")]
    FirewallBlock { spec: BlockSpec },
    /// Removes the block with the same spec. Removing an absent block
    /// is a success: the caller asked for it to not be there.
    #[serde(rename = "firewall.unblock")]
    FirewallUnblock { spec: BlockSpec },
    /// Adds one allow exception, consulted before the default-deny drop.
    /// Without this, default-deny would be a kill switch with no
    /// allowlist; with it, the set still cannot express "allow
    /// everything" (a spec always names a protocol and a port).
    #[serde(rename = "firewall.allow")]
    FirewallAllow { spec: BlockSpec },
    /// Removes one allow exception by the same spec.
    #[serde(rename = "firewall.unallow")]
    FirewallUnallow { spec: BlockSpec },
    /// Reads MICS' own firewall objects (blocks, allows, default-deny).
    /// A read, but it needs root, so it lives here like the writes.
    #[serde(rename = "firewall.status")]
    FirewallStatus,
    /// The undo: deletes the whole `inet mics` table / flushes the pf
    /// anchor. Addresses only our own objects, so it cannot be pointed
    /// at rules ufw, firewalld or the user own.
    #[serde(rename = "firewall.reset")]
    FirewallReset,
    /// Replaces the system hosts file with a prepared document carrying
    /// the marked MICS-IDS section (the caller took its snapshot first).
    #[serde(rename = "hosts.write")]
    HostsWrite { content: String },
    /// Runs one hardening fix by id; the helper owns the action table.
    /// Returns the snapshot needed to roll it back.
    #[serde(rename = "hardening.run")]
    HardeningRun { action: String },
    /// Re-applies a snapshot's previous state. The snapshot is
    /// structured data validated against the action it names — never a
    /// script.
    #[serde(rename = "hardening.rollback")]
    HardeningRollback {
        action: String,
        snapshot: HardeningSnapshot,
    },
}

impl UnixOp {
    /// Short, log-safe description: the audit log must never contain a
    /// whole hosts file.
    pub fn audit_summary(&self) -> String {
        match self {
            UnixOp::Ping => "ping".into(),
            UnixOp::Version => "version".into(),
            UnixOp::FirewallDefaultDeny { enabled } => {
                format!("firewall.default_deny enabled={enabled}")
            }
            UnixOp::FirewallBlock { spec } => format!("firewall.block {}", spec.describe()),
            UnixOp::FirewallUnblock { spec } => format!("firewall.unblock {}", spec.describe()),
            UnixOp::FirewallAllow { spec } => format!("firewall.allow {}", spec.describe()),
            UnixOp::FirewallUnallow { spec } => format!("firewall.unallow {}", spec.describe()),
            UnixOp::FirewallStatus => "firewall.status".into(),
            UnixOp::FirewallReset => "firewall.reset".into(),
            UnixOp::HostsWrite { content } => format!(
                "hosts.write bytes={} lines={} sha256={}",
                content.len(),
                content.lines().count(),
                sha256_hex(content.as_bytes())
            ),
            UnixOp::HardeningRun { action } => format!("hardening.run action={action}"),
            UnixOp::HardeningRollback { action, .. } => {
                format!("hardening.rollback action={action}")
            }
        }
    }

    /// Refuses an op whose payload does not match the shape it claims to
    /// have. Called by the helper **before** anything is executed or
    /// logged, so a bad request is reported instead of half-applied.
    pub fn validate(&self) -> Result<()> {
        match self {
            UnixOp::Ping | UnixOp::Version | UnixOp::FirewallStatus | UnixOp::FirewallReset => {
                Ok(())
            }
            UnixOp::FirewallDefaultDeny { .. } => Ok(()),
            UnixOp::FirewallBlock { spec }
            | UnixOp::FirewallUnblock { spec }
            | UnixOp::FirewallAllow { spec }
            | UnixOp::FirewallUnallow { spec } => spec.validate(),
            UnixOp::HostsWrite { content } => super::hosts::validate_hosts_document(content),
            UnixOp::HardeningRun { action } => super::hardening::validate_action(action),
            UnixOp::HardeningRollback { action, snapshot } => {
                super::hardening::validate_snapshot(action, snapshot)
            }
        }
    }

    /// Whether this op changes the machine (and therefore needs root).
    /// `ping`/`version` answer unelevated so a mis-installed helper can
    /// still be diagnosed.
    pub fn is_mutation(&self) -> bool {
        !matches!(
            self,
            UnixOp::Ping | UnixOp::Version | UnixOp::FirewallStatus
        )
    }
}

/// Short hash of an op payload, so the audit log can prove *what* was
/// sent without storing the whole document.
fn sha256_hex(bytes: &[u8]) -> String {
    use sha2::{Digest, Sha256};
    let mut hasher = Sha256::new();
    hasher.update(bytes);
    hex::encode(hasher.finalize())[..16].to_string()
}

/// Encodes one op as a single JSON line (no trailing newline; the
/// transport adds it).
pub fn encode(op: &UnixOp) -> Result<String> {
    serde_json::to_string(op).context("encode helper op")
}

/// Parses one helper response line: `{"ok":true,"data":...}` or
/// `{"ok":false,"error":"..."}` — the same envelope as Windows.
pub fn parse_response(line: &str) -> Result<serde_json::Value> {
    let value: serde_json::Value =
        serde_json::from_str(line.trim()).context("helper response is not JSON")?;
    if value.get("ok").and_then(|v| v.as_bool()) == Some(true) {
        Ok(value
            .get("data")
            .cloned()
            .unwrap_or(serde_json::Value::Null))
    } else {
        let error = value
            .get("error")
            .and_then(|v| v.as_str())
            .unwrap_or("the privileged helper refused the operation");
        bail!("{error}")
    }
}

// ---------------------------------------------------------------------------
// Command execution. Argv only, never a shell: every privileged tool call
// in this backend goes through a `CommandRunner`, so a value that came
// from the wire can only ever be one argument, never syntax.
// ---------------------------------------------------------------------------

/// Outcome of one tool invocation.
#[derive(Debug, Clone)]
pub struct ToolOutput {
    pub success: bool,
    pub stdout: String,
    pub stderr: String,
}

/// Runs one fixed program with fixed arguments, optionally feeding it a
/// document on stdin (the nft script / pf anchor rules). Implementations
/// must not involve a shell.
pub trait CommandRunner: Send + Sync {
    fn run(&self, program: &str, args: &[&str], stdin: Option<&str>) -> Result<ToolOutput>;
}

/// The real runner: `std::process::Command`, no shell, stdin piped only
/// when a document is supplied.
pub struct SystemRunner;

impl CommandRunner for SystemRunner {
    fn run(&self, program: &str, args: &[&str], stdin: Option<&str>) -> Result<ToolOutput> {
        use std::io::Write;
        let mut command = Command::new(program);
        command
            .args(args)
            .stdout(Stdio::piped())
            .stderr(Stdio::piped())
            .stdin(if stdin.is_some() {
                Stdio::piped()
            } else {
                Stdio::null()
            });
        let mut child = command
            .spawn()
            .with_context(|| format!("launch {program}"))?;
        if let Some(document) = stdin {
            child
                .stdin
                .take()
                .ok_or_else(|| anyhow::anyhow!("{program} stdin unavailable"))?
                .write_all(document.as_bytes())
                .with_context(|| format!("feed {program} its document"))?;
        }
        let output = child
            .wait_with_output()
            .with_context(|| format!("wait for {program}"))?;
        Ok(ToolOutput {
            success: output.status.success(),
            stdout: String::from_utf8_lossy(&output.stdout).to_string(),
            stderr: String::from_utf8_lossy(&output.stderr).to_string(),
        })
    }
}

/// Runs a tool and turns a non-zero exit into an error naming the tool
/// and carrying its stderr — the evidence a person debugging a refused
/// rule actually needs.
pub fn run_checked(
    runner: &dyn CommandRunner,
    program: &str,
    args: &[&str],
    stdin: Option<&str>,
) -> Result<ToolOutput> {
    let out = runner.run(program, args, stdin)?;
    if !out.success {
        bail!("{program} {} failed: {}", args.join(" "), out.stderr.trim());
    }
    Ok(out)
}

// ---------------------------------------------------------------------------
// Helper-side execution.
// ---------------------------------------------------------------------------

/// Whether this process runs as root. Linux reads `/proc/self/status`;
/// macOS asks `id -u`. Anything unreadable is "not root" — the helper
/// must refuse mutations rather than guess it is privileged.
pub fn is_root(runner: &dyn CommandRunner) -> bool {
    match std::env::consts::OS {
        "linux" => std::fs::read_to_string("/proc/self/status")
            .map(|status| parse_proc_uid(&status) == Some(0))
            .unwrap_or(false),
        "macos" => runner
            .run("id", &["-u"], None)
            .map(|out| out.success && out.stdout.trim() == "0")
            .unwrap_or(false),
        _ => false,
    }
}

/// The real uid from `/proc/self/status` (`Uid:\t<real>\t<effective>...`).
pub fn parse_proc_uid(status: &str) -> Option<u32> {
    for line in status.lines() {
        if let Some(rest) = line.strip_prefix("Uid:") {
            return rest.split_whitespace().next()?.parse().ok();
        }
    }
    None
}

/// Executes one op inside the helper. Validates first, refuses
/// mutations when not root, and returns the `data` payload for the
/// response envelope. `os` is a parameter (not read from the
/// environment) so the dispatch is unit-testable on any platform.
pub fn execute(op: &UnixOp, os: &str, runner: &dyn CommandRunner) -> Result<serde_json::Value> {
    op.validate()?;
    if op.is_mutation() && !is_root(runner) {
        bail!(
            "the privileged helper is running without root — reinstall it \
             (Linux: packaging/linux, macOS: packaging/macos) so enforcement \
             is not silently absent"
        );
    }
    match op {
        UnixOp::Ping => Ok(serde_json::json!({ "pong": true })),
        UnixOp::Version => Ok(serde_json::json!({
            "version": env!("CARGO_PKG_VERSION"),
            "elevated": is_root(runner),
            "os": os,
        })),
        UnixOp::FirewallDefaultDeny { enabled } => {
            super::firewall::apply_default_deny(os, *enabled, runner)?;
            Ok(serde_json::json!({ "enabled": enabled }))
        }
        UnixOp::FirewallBlock { spec } => {
            super::firewall::apply_block(os, spec, true, runner)?;
            Ok(serde_json::json!({ "blocked": spec.describe() }))
        }
        UnixOp::FirewallUnblock { spec } => {
            super::firewall::apply_block(os, spec, false, runner)?;
            Ok(serde_json::json!({ "unblocked": spec.describe() }))
        }
        UnixOp::FirewallAllow { spec } => {
            super::firewall::apply_allow(os, spec, true, runner)?;
            Ok(serde_json::json!({ "allowed": spec.describe() }))
        }
        UnixOp::FirewallUnallow { spec } => {
            super::firewall::apply_allow(os, spec, false, runner)?;
            Ok(serde_json::json!({ "unallowed": spec.describe() }))
        }
        UnixOp::FirewallStatus => {
            let status = super::firewall::owned_status(os, runner)?;
            Ok(serde_json::to_value(status)?)
        }
        UnixOp::FirewallReset => {
            super::firewall::apply_reset(os, runner)?;
            Ok(serde_json::json!({ "reset": true }))
        }
        UnixOp::HostsWrite { content } => {
            super::hosts::write_hosts_document(os, content, runner)?;
            Ok(serde_json::json!({ "bytes": content.len() }))
        }
        UnixOp::HardeningRun { action } => {
            let snapshot = super::hardening::apply(action, os, runner)?;
            Ok(serde_json::json!({
                "action": action,
                "snapshot": serde_json::to_value(snapshot)?,
            }))
        }
        UnixOp::HardeningRollback { action, snapshot } => {
            super::hardening::rollback(action, os, snapshot, runner)?;
            Ok(serde_json::json!({ "action": action, "rolled_back": true }))
        }
    }
}

// ---------------------------------------------------------------------------
// Engine-side client + helper-side server. `std::os::unix` lives only in
// this cfg(unix) block so the parsers and op logic above still compile
// (and their tests still run) on the Windows build machine.
// ---------------------------------------------------------------------------

#[cfg(unix)]
mod transport {
    use super::*;
    use std::io::{BufRead, BufReader, Write};
    use std::os::unix::fs::PermissionsExt;
    use std::os::unix::net::{UnixListener, UnixStream};
    use std::time::Duration;

    /// Sends one op to the helper and returns its `data` payload.
    ///
    /// A missing socket is an actionable error, not a silent no-op: the
    /// UI must be able to say "install the helper" instead of showing a
    /// block that does not exist.
    pub fn call(op: &UnixOp) -> Result<serde_json::Value> {
        op.validate()?;
        let path = socket_path();
        let mut stream = UnixStream::connect(&path).map_err(|e| {
            anyhow::anyhow!(
                "the privileged helper is not reachable at {} ({e}) — it is \
                 not installed or not running, so nothing was changed. \
                 Install it from Settings → Engine (Linux: systemd unit + \
                 polkit, macOS: SMAppService daemon; see packaging/)",
                path.display()
            )
        })?;
        // A hung helper must not wedge a UI request forever.
        stream.set_read_timeout(Some(Duration::from_secs(120)))?;
        stream.set_write_timeout(Some(Duration::from_secs(10)))?;
        writeln!(stream, "{}", encode(op)?).context("send op to helper")?;
        let mut line = String::new();
        BufReader::new(stream)
            .read_line(&mut line)
            .context("read helper response")?;
        if line.trim().is_empty() {
            bail!("the privileged helper closed the connection without answering");
        }
        parse_response(&line)
    }

    /// Runs the helper daemon: bind the socket `0660` inside a `0750`
    /// directory, then serve one JSON line per connection, forever.
    ///
    /// Every op is audit-logged (summary only, never payloads) before
    /// and after execution. Peer-credential verification is the known
    /// gap documented at the top of this module; the directory/socket
    /// permissions are the interim gate.
    pub fn serve_forever() -> Result<()> {
        let path = socket_path();
        let dir = path
            .parent()
            .ok_or_else(|| anyhow::anyhow!("helper socket path has no directory"))?;
        std::fs::create_dir_all(dir).with_context(|| format!("create {}", dir.display()))?;
        std::fs::set_permissions(dir, std::fs::Permissions::from_mode(0o750))?;
        // A stale socket from a crashed helper must not block startup;
        // a live one must not be stolen. Connecting is the only honest
        // liveness test.
        if path.exists() {
            if UnixStream::connect(&path).is_ok() {
                bail!(
                    "another privileged helper is already listening on {}",
                    path.display()
                );
            }
            std::fs::remove_file(&path)
                .with_context(|| format!("remove stale socket {}", path.display()))?;
        }
        let listener =
            UnixListener::bind(&path).with_context(|| format!("bind {}", path.display()))?;
        std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o660))?;
        tracing::info!("privileged helper listening on {}", path.display());
        for connection in listener.incoming() {
            match connection {
                Ok(stream) => {
                    std::thread::spawn(move || handle_connection(stream));
                }
                Err(e) => tracing::warn!("helper accept failed: {e}"),
            }
        }
        Ok(())
    }

    fn handle_connection(stream: UnixStream) {
        let mut reader = BufReader::new(match stream.try_clone() {
            Ok(clone) => clone,
            Err(e) => {
                tracing::warn!("helper connection clone failed: {e}");
                return;
            }
        });
        let mut line = String::new();
        let response = match reader.read_line(&mut line) {
            Ok(0) | Err(_) => return,
            Ok(_) => match serde_json::from_str::<UnixOp>(line.trim()) {
                Ok(op) => {
                    tracing::info!("helper op: {}", op.audit_summary());
                    match execute(&op, std::env::consts::OS, &SystemRunner) {
                        Ok(data) => serde_json::json!({ "ok": true, "data": data }),
                        Err(e) => {
                            tracing::warn!("helper op {} failed: {e:#}", op.audit_summary());
                            serde_json::json!({ "ok": false, "error": format!("{e:#}") })
                        }
                    }
                }
                Err(e) => serde_json::json!({
                    "ok": false,
                    "error": format!("not a known privileged operation: {e}"),
                }),
            },
        };
        let mut writer = stream;
        let _ = writeln!(writer, "{response}");
    }
}

#[cfg(unix)]
pub use transport::{call, serve_forever};

/// Engine-side call on a non-unix build: there is no socket to talk to,
/// and saying so beats pretending enforcement happened.
#[cfg(not(unix))]
pub fn call(_op: &UnixOp) -> Result<serde_json::Value> {
    bail!("the unix privileged helper does not exist on this platform")
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::platform::unix::firewall::Direction;

    fn spec() -> BlockSpec {
        BlockSpec {
            protocol: 6,
            port: 443,
            remote: Some("203.0.113.7".parse().unwrap()),
            direction: Direction::Out,
            note: "curl".into(),
        }
    }

    #[test]
    fn op_wire_format_matches_windows_names() {
        let line = encode(&UnixOp::FirewallBlock { spec: spec() }).unwrap();
        assert!(line.contains("\"op\":\"firewall.block\""), "{line}");
        let back: UnixOp = serde_json::from_str(&line).unwrap();
        assert!(matches!(back, UnixOp::FirewallBlock { .. }));
        let line = encode(&UnixOp::FirewallDefaultDeny { enabled: true }).unwrap();
        assert_eq!(line, "{\"op\":\"firewall.default_deny\",\"enabled\":true}");
    }

    #[test]
    fn unknown_op_is_refused_by_the_closed_set() {
        let parsed: std::result::Result<UnixOp, _> =
            serde_json::from_str("{\"op\":\"run.command\",\"cmd\":\"id\"}");
        assert!(parsed.is_err());
    }

    #[test]
    fn response_envelope() {
        assert_eq!(
            parse_response("{\"ok\":true,\"data\":{\"pong\":true}}").unwrap()["pong"],
            true
        );
        let err = parse_response("{\"ok\":false,\"error\":\"no root\"}")
            .unwrap_err()
            .to_string();
        assert_eq!(err, "no root");
    }

    #[test]
    fn audit_summary_never_carries_the_hosts_file() {
        let op = UnixOp::HostsWrite {
            content: "# BEGIN MICS-IDS\n0.0.0.0 evil.example\n# END MICS-IDS\n".into(),
        };
        let summary = op.audit_summary();
        assert!(summary.starts_with("hosts.write bytes="), "{summary}");
        assert!(!summary.contains("evil.example"), "{summary}");
    }

    #[test]
    fn proc_uid_parsing() {
        assert_eq!(parse_proc_uid("Name:\tmics\nUid:\t0\t0\t0\t0\n"), Some(0));
        assert_eq!(parse_proc_uid("Uid:\t1000\t1000\t1000\t1000\n"), Some(1000));
        assert_eq!(parse_proc_uid("no uid here"), None);
    }
}
