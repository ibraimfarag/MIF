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
//! Caller gate, in layers: the socket directory is `0750 root:mics`
//! and the socket `0660 root:mics`, so only root and the `mics` group
//! can connect; on top of that the helper checks the peer credentials
//! the kernel reports (`SO_PEERCRED` / `getpeereid`, see
//! `super::caller`) and only answers root or this product's own engine
//! image for the recorded installer account. A group member running
//! some other binary gets a refusal, not the op set.
//!
//! Honest limits of this module as shipped:
//!
//! * The daemon entry point ([`serve_forever`]) is the
//!   `helper-service` subcommand; installing/registering it is the
//!   package's job (SMAppService on macOS, systemd on Linux). Until
//!   that has happened [`call`] fails with "helper not installed" and
//!   no enforcement happens. Nothing here pretends otherwise.
//! * Who may ask: on Linux the socket is `0660 root:mics` in a
//!   `0750 root:mics` directory (the package creates the group and
//!   the unit chowns both); on macOS, where no `mics` group exists,
//!   it is world-connectable (`0666` in a `0755` directory). Either
//!   way the authorization gate is the peer
//!   check in `handle_connection`: kernel peer credentials
//!   (`SO_PEERCRED` / `getpeereid`, see `super::caller`) name the uid
//!   and pid, the peer image must be this very engine binary, and
//!   when the installer recorded an authorized uid
//!   (`helper-authorized-uid` in the machine data directory, written
//!   by the PKG postinstall) the peer uid must be that uid or root.
//!   `ping`/`version` answer any peer so a mis-installed helper can
//!   be diagnosed; every mutation and `firewall.status` need the
//!   full check. Residual gap, stated plainly: with no authorized-uid
//!   record (the DMG path), another local user who runs the installed
//!   engine/UI passes the image check — the closed, reversible,
//!   audit-logged op set bounds that, it does not erase it.
//! * Per-application blocking is **not** expressible in nftables/pf
//!   without cgroup-per-app plumbing (Linux) or a NetworkExtension
//!   (macOS). A block matches protocol + peer port (+ peer address when
//!   known) for *all* applications. The UI must say so; see
//!   [`super::firewall::BlockSpec`].
//! * The engine image check is path identity, not a code signature:
//!   there is no signed-package story on unix yet (see
//!   `super::signature`), so a same-user process that can write the
//!   installed engine path could impersonate it — but that user could
//!   already replace the helper's own binary, so the boundary that
//!   matters (other users, other binaries) is the one enforced.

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
        if !path.trim().is_empty() {
            return PathBuf::from(path.trim());
        }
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
        use std::io::{Read, Write};
        // A privileged tool that hangs (systemctl waiting on a stuck
        // unit, nft on a wedged netlink) must not wedge the helper
        // forever: bounded wait, then kill. Stdout/stderr are drained
        // on their own threads so a chatty tool cannot deadlock
        // against a full pipe while we feed it stdin, and each stream
        // is capped so output cannot exhaust the root daemon's memory.
        const TIMEOUT: std::time::Duration = std::time::Duration::from_secs(60);
        const CAP: u64 = 4 * 1024 * 1024;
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
        let drain = |pipe: Option<std::process::ChildStdout>| {
            std::thread::spawn(move || {
                let mut buf = Vec::new();
                if let Some(mut pipe) = pipe {
                    let _ = pipe.by_ref().take(CAP).read_to_end(&mut buf);
                }
                buf
            })
        };
        let stdout_thread = drain(child.stdout.take());
        let stderr_pipe = child.stderr.take();
        let stderr_thread = std::thread::spawn(move || {
            let mut buf = Vec::new();
            if let Some(mut pipe) = stderr_pipe {
                let _ = pipe.by_ref().take(CAP).read_to_end(&mut buf);
            }
            buf
        });
        if let Some(document) = stdin {
            let mut input = child
                .stdin
                .take()
                .ok_or_else(|| anyhow::anyhow!("{program} stdin unavailable"))?;
            // A tool that refuses early closes stdin; that is its
            // error to report on stderr, not a write failure here.
            let _ = input.write_all(document.as_bytes());
            drop(input);
        }
        let deadline = std::time::Instant::now() + TIMEOUT;
        let status = loop {
            match child.try_wait().with_context(|| format!("wait for {program}"))? {
                Some(status) => break status,
                None if std::time::Instant::now() >= deadline => {
                    let _ = child.kill();
                    let _ = child.wait();
                    bail!("{program} did not finish within {}s and was killed", TIMEOUT.as_secs());
                }
                None => std::thread::sleep(std::time::Duration::from_millis(20)),
            }
        };
        let stdout = stdout_thread.join().unwrap_or_default();
        let stderr = stderr_thread.join().unwrap_or_default();
        Ok(ToolOutput {
            success: status.success(),
            stdout: String::from_utf8_lossy(&stdout).to_string(),
            stderr: String::from_utf8_lossy(&stderr).to_string(),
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
    // Effective uid is the one access checks use; the real uid in
    // /proc/self/status would misjudge a setuid/sudo invocation.
    #[cfg(unix)]
    {
        let _ = runner;
        // SAFETY: geteuid takes no arguments and cannot fail.
        return unsafe { libc::geteuid() == 0 };
    }
    #[allow(unreachable_code)]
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
    use std::io::{BufRead, BufReader, Read, Write};
    use std::os::unix::fs::PermissionsExt;
    use std::os::unix::io::AsRawFd;
    use std::os::unix::net::{UnixListener, UnixStream};
    use std::time::Duration;

    /// Largest request line accepted. The biggest legitimate op is a
    /// hosts document (4 MB cap, JSON-escaped); anything past this is
    /// a client trying to exhaust the root daemon's memory.
    const MAX_REQUEST_BYTES: u64 = 8 * 1024 * 1024;

    /// Ops are serialized: firewall/hosts/hardening are
    /// read-modify-write against machine state, and two concurrent
    /// clients must not interleave them into a lost update.
    static OP_LOCK: std::sync::Mutex<()> = std::sync::Mutex::new(());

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
            .take(MAX_REQUEST_BYTES)
            .read_line(&mut line)
            .context("read helper response")?;
        if line.trim().is_empty() {
            bail!("the privileged helper closed the connection without answering");
        }
        parse_response(&line)
    }

    /// The gid of the `mics` group, from /etc/group. The socket and
    /// its directory are group-owned by it; without the chown they
    /// would be root:root and the engine user could never connect,
    /// group membership notwithstanding.
    fn helper_gid() -> Option<u32> {
        let group = std::fs::read_to_string("/etc/group").ok()?;
        group.lines().find_map(|line| {
            let mut fields = line.split(':');
            if fields.next()? == HELPER_GROUP {
                fields.next()?;
                fields.next()?.parse().ok()
            } else {
                None
            }
        })
    }

    fn chown_group(path: &std::path::Path, gid: u32) {
        // SAFETY: path is NUL-free (it is our socket path); chown with
        // uid -1 changes only the group.
        if let Ok(cpath) = std::ffi::CString::new(path.as_os_str().as_encoded_bytes()) {
            unsafe { libc::chown(cpath.as_ptr(), u32::MAX, gid) };
        }
    }

    /// Whether `pid` carries the mics group (primary or
    /// supplementary), from /proc. Unreadable is "no".
    fn peer_in_helper_group(pid: u32) -> bool {
        let Some(gid) = helper_gid() else { return false };
        let Ok(status) = std::fs::read_to_string(format!("/proc/{pid}/status")) else {
            return false;
        };
        status.lines().any(|line| {
            (line.starts_with("Groups:") || line.starts_with("Gid:"))
                && line
                    .split_whitespace()
                    .skip(1)
                    .any(|field| field.parse::<u32>() == Ok(gid))
        })
    }

    /// Who may drive the helper: root, or this product's own engine
    /// image running for the recorded installer account. The socket
    /// permissions already kept other users out; this keeps a group
    /// member's *other* binaries out. When the helper itself runs
    /// unelevated (helper-console diagnostics), a same-uid engine
    /// image is accepted and mutations are still refused per-op.
    fn authorize_peer(stream: &UnixStream) -> Result<crate::platform::caller::Caller> {
        let caller = crate::platform::caller::identify_socket(stream.as_raw_fd());
        if caller.is_administrator {
            return Ok(caller);
        }
        // The installed engine beside the helper, or an engine image
        // run by a member of the mics group (the AppImage/tar engine
        // driving the packaged helper): group membership is the
        // admin-granted record, the image name keeps other binaries
        // of that user out.
        let identity_ok = crate::platform::caller::engine_identity_ok(&caller.image)
            || (crate::platform::caller::is_engine_image(&caller.image)
                && peer_in_helper_group(caller.pid));
        let installer = crate::platform::caller::installer_account();
        match crate::platform::caller::judge(&caller, identity_ok, installer.as_deref()) {
            crate::platform::caller::Verdict::Allowed => Ok(caller),
            verdict => bail!(
                "refused helper connection from pid {} image {} uid {:?}: {verdict:?}",
                caller.pid,
                caller.image.display(),
                caller.sid
            ),
        }
    }

    /// Runs the helper daemon: bind the socket `0660 root:mics` inside
    /// a `0750 root:mics` directory, then serve one JSON line per
    /// connection, forever.
    ///
    /// Every op is audit-logged (summary only, never payloads) with
    /// the peer's pid/uid, after validation. On Linux as root the
    /// persisted firewall state is re-applied first, so a reboot does
    /// not silently drop enforcement.
    pub fn serve_forever() -> Result<()> {
        let path = socket_path();
        let dir = path
            .parent()
            .ok_or_else(|| anyhow::anyhow!("helper socket path has no directory"))?
            .to_path_buf();
        // Never chmod/chown a directory we do not own the meaning of:
        // a custom MICS_HELPER_SOCKET=/tmp/x.sock must not turn /tmp
        // into 0750. Only our own runtime directory (or one we just
        // created) gets the group treatment, and a symlinked socket
        // directory is refused outright.
        let created = !dir.exists();
        std::fs::create_dir_all(&dir).with_context(|| format!("create {}", dir.display()))?;
        let meta = std::fs::symlink_metadata(&dir)?;
        if meta.file_type().is_symlink() {
            bail!("helper socket directory {} is a symlink; refusing", dir.display());
        }
        let ours = created
            || dir == std::path::Path::new("/run/mics")
            || dir == std::path::Path::new("/var/run/mics");
        if ours {
            // Linux: 0750 root:mics (group grant from the package).
            // macOS: no mics group exists, so 0755 and the peer check
            // is the gate; traversal is not authorization.
            #[cfg(target_os = "linux")]
            {
                std::fs::set_permissions(&dir, std::fs::Permissions::from_mode(0o750))?;
                if let Some(gid) = helper_gid() {
                    chown_group(&dir, gid);
                }
            }
            #[cfg(not(target_os = "linux"))]
            std::fs::set_permissions(&dir, std::fs::Permissions::from_mode(0o755))?;
        }
        // A stale socket from a crashed helper must not block startup;
        // a live one must not be stolen. Connecting is the only honest
        // liveness test. A non-socket file at the path is not ours to
        // delete.
        if path.exists() {
            use std::os::unix::fs::FileTypeExt;
            let is_socket = std::fs::symlink_metadata(&path)
                .map(|m| m.file_type().is_socket())
                .unwrap_or(false);
            if !is_socket {
                bail!(
                    "{} exists and is not a socket; refusing to remove it",
                    path.display()
                );
            }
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
        #[cfg(target_os = "linux")]
        {
            std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o660))?;
            if let Some(gid) = helper_gid() {
                chown_group(&path, gid);
            }
        }
        #[cfg(not(target_os = "linux"))]
        std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o666))?;
        tracing::info!("privileged helper listening on {}", path.display());
        if is_root(&SystemRunner) {
            match crate::platform::unix::firewall::restore_persisted(std::env::consts::OS, &SystemRunner) {
                Ok(true) => tracing::info!("re-applied persisted firewall state after restart"),
                Ok(false) => {}
                Err(e) => tracing::warn!("persisted firewall state not re-applied: {e:#}"),
            }
        }
        for connection in listener.incoming() {
            match connection {
                Ok(stream) => {
                    // Bounded concurrency: a local process must not be
                    // able to exhaust the root daemon with idle sockets.
                    if ACTIVE.load(std::sync::atomic::Ordering::SeqCst) >= 32 {
                        tracing::warn!("helper connection refused: 32 already active");
                        continue;
                    }
                    ACTIVE.fetch_add(1, std::sync::atomic::Ordering::SeqCst);
                    std::thread::spawn(move || {
                        handle_connection(stream);
                        ACTIVE.fetch_sub(1, std::sync::atomic::Ordering::SeqCst);
                    });
                }
                Err(e) => tracing::warn!("helper accept failed: {e}"),
            }
        }
        Ok(())
    }

    static ACTIVE: std::sync::atomic::AtomicUsize = std::sync::atomic::AtomicUsize::new(0);
    /// The uid the installer authorized, when it recorded one
    /// (`helper-authorized-uid` beside the machine state). Absent on
    /// the DMG path; the image check then stands alone (module docs).
    fn authorized_uid() -> Option<u32> {
        let record = crate::settings::machine_dir().join("helper-authorized-uid");
        std::fs::read_to_string(record)
            .ok()?
            .trim()
            .parse()
            .ok()
    }

    /// Whether this peer may run mutations: root, or the authorized
    /// uid (when recorded) running this very engine binary. An
    /// unidentifiable peer is refused, never waved through.
    fn peer_authorized(fd: std::os::unix::io::RawFd) -> std::result::Result<(u32, u32), String> {
        let (pid, uid) = crate::platform::caller::peer_credentials(fd);
        let uid = uid.ok_or("the helper could not read the caller's uid")?;
        let pid = pid.unwrap_or(0);
        if uid == 0 {
            return Ok((pid, uid));
        }
        if let Some(expected) = authorized_uid() {
            if uid != expected {
                return Err(format!(
                    "uid {uid} is not the account MICS was installed for (uid {expected})"
                ));
            }
        }
        let image = crate::platform::caller::describe(pid)
            .map(|caller| caller.image)
            .map_err(|e| format!("the helper could not identify the caller process: {e:#}"))?;
        if !crate::platform::caller::engine_identity_ok(&image) {
            return Err(format!(
                "the caller image {} is not the MICS engine",
                image.display()
            ));
        }
        Ok((pid, uid))
    }

    fn handle_connection(stream: UnixStream) {
        use std::os::unix::io::AsRawFd;
        let fd = stream.as_raw_fd();
        // A silent or slow peer holds its thread for seconds, not
        // forever.
        let _ = stream.set_read_timeout(Some(Duration::from_secs(30)));
        let _ = stream.set_write_timeout(Some(Duration::from_secs(30)));
        let mut reader = BufReader::new(match stream.try_clone() {
            Ok(clone) => clone,
            Err(e) => {
                tracing::warn!("helper connection clone failed: {e}");
                return;
            }
        });
        let mut line = String::new();
        // One request line, capped: the largest legitimate op is a
        // hosts document.
        let response = match reader.by_ref().take(MAX_REQUEST_BYTES).read_line(&mut line) {
            Ok(0) | Err(_) => return,
            Ok(_) if line.len() as u64 >= MAX_REQUEST_BYTES && !line.ends_with('\n') => {
                serde_json::json!({"ok": false, "error": "request line over the size limit"})
            }
            Ok(_) => match serde_json::from_str::<UnixOp>(line.trim()) {
                Ok(op) => {
                    // ping/version diagnose a mis-install for anyone;
                    // everything else needs the peer check. Either
                    // gate passing is enough: the recorded-uid/image
                    // check, or the group/installer-account check
                    // (the AppImage/tar engine driving the packaged
                    // helper). Validate before the audit line, so a
                    // malformed payload cannot inject log text.
                    let diagnosis = matches!(op, UnixOp::Ping | UnixOp::Version);
                    let peer: std::result::Result<(u32, String), String> = if diagnosis {
                        let (pid, uid) = crate::platform::caller::peer_credentials(fd);
                        Ok((pid.unwrap_or(0), format!("uid:{}", uid.unwrap_or(u32::MAX))))
                    } else if let Ok((pid, uid)) = peer_authorized(fd) {
                        Ok((pid, format!("uid:{uid}")))
                    } else {
                        authorize_peer(&stream)
                            .map(|caller| {
                                (
                                    caller.pid,
                                    caller.sid.clone().unwrap_or_else(|| "uid:?".to_string()),
                                )
                            })
                            .map_err(|e| format!("{e:#}"))
                    };
                    match peer {
                        Ok((pid, who)) => {
                            if let Err(e) = op.validate() {
                                serde_json::json!({"ok": false, "error": format!("{e:#}")})
                            } else {
                                tracing::info!(
                                    "helper op from pid {pid} {who}: {}",
                                    op.audit_summary()
                                );
                                let _guard = OP_LOCK
                                    .lock()
                                    .unwrap_or_else(|poisoned| poisoned.into_inner());
                                match execute(&op, std::env::consts::OS, &SystemRunner) {
                                    Ok(data) => {
                                        serde_json::json!({ "ok": true, "data": data })
                                    }
                                    Err(e) => {
                                        tracing::warn!(
                                            "helper op {} failed: {e:#}",
                                            op.audit_summary()
                                        );
                                        serde_json::json!({
                                            "ok": false,
                                            "error": format!("{e:#}"),
                                        })
                                    }
                                }
                            }
                        }
                        Err(reason) => {
                            tracing::warn!("helper op {} refused: {reason}", op.audit_summary());
                            serde_json::json!({
                                "ok": false,
                                "error": "the privileged helper refused the caller",
                            })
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
