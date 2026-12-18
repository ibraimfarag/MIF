//! The engine's side of D-007: talk to the privileged helper instead of asking
//! Windows for a second UAC prompt.
//!
//! `MICSHelper` is installed once (`install-helper`, one UAC prompt, launched
//! from the UI or automatically the first time an admin operation is needed) and
//! from then on the unelevated engine and UI can firewall, rewrite hosts and
//! harden the machine with no prompt at all.

pub mod ops;
pub mod server;
pub mod service;

use anyhow::{bail, Context, Result};
use serde::Serialize;
use serde_json::Value;
use std::time::{Duration, Instant};

pub use ops::{Op, SERVICE_NAME};

/// The elevated step, as the CLI spells it: the **name of a subcommand**, not a
/// flag. Calling it `--install-helper` (the obvious guess from the constant's
/// own documentation) made clap refuse the argument and exit 2 before the child
/// logged anything, so the UI could only say "the elevated step failed (exit
/// code 2)" — and every privileged operation went through that same call.
///
/// `the_elevated_step_is_a_subcommand_the_cli_accepts` in `src/tests.rs` parses
/// these strings with the real CLI, so the spelling cannot drift again.
pub const INSTALL_COMMAND: &str = "install-helper";
pub const UNINSTALL_COMMAND: &str = "uninstall-helper";

/// What `MICSHelper`'s `binPath` runs: the service body, and a subcommand too.
///
/// The same mistake lived a third time here, and a hidden child hides it twice
/// over: the SCM starts the process, clap refuses `--helper-service`, the process
/// exits 2, and the only symptom the engine sees is
/// `sc start failed: [SC] StartService FAILED 1053` — a service that does not
/// answer in time. `bin_path()` is the only place allowed to build this string,
/// and `tests.rs` asserts the built `binPath` carries no `--` spelling.
pub const SERVICE_COMMAND: &str = "helper-service";

// Only the tests call the validators through this module path; production code
// validates inside `ops` itself.
#[cfg(test)]
pub use ops::{validate_hosts, validate_rollback};

/// One privileged op can run PowerShell for up to two minutes.
const REQUEST_TIMEOUT: Duration = Duration::from_secs(300);
/// The helper re-creates its pipe instance between clients, so a connect can
/// catch that gap; retry briefly instead of reporting a dead helper.
const CONNECT_ATTEMPTS: u32 = 20;
const CONNECT_PAUSE: Duration = Duration::from_millis(100);
/// How long an install may take before we call it failed (the user has to read
/// and answer one prompt inside this window).
const INSTALL_TIMEOUT: Duration = Duration::from_secs(180);

/// What the UI shows. `reachable` is the field that proves the chain works.
#[derive(Debug, Clone, Serialize)]
pub struct HelperStatus {
    pub service: String,
    pub installed: bool,
    pub running: bool,
    pub state: String,
    /// The program the service is registered to run (`sc qc`), when Windows says.
    pub bin_path: Option<String>,
    /// True when that program is gone, so the registration cannot work.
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
    let state = service::query();
    let probe_result = server::probe_result();
    let probe_error = probe_result.as_ref().err().map(|e| format!("{e:#}"));
    let probe = probe_result.ok();
    HelperStatus {
        service: SERVICE_NAME.to_string(),
        installed: state.installed,
        running: state.running,
        state: state.state,
        bin_path: state.binary,
        stale: state.binary_missing,
        reachable: probe.is_some(),
        probe_error,
        version: probe.as_ref().map(|p| p.version.clone()),
        elevated: probe.as_ref().map(|p| p.elevated).unwrap_or(false),
        pipe: ops::pipe_name(),
        boot_engine: state.start_type == "auto",
        start_type: state.start_type,
    }
}

/// Sends one op and returns its `data` payload.
pub fn call(op: &Op) -> Result<Value> {
    let request = ops::encode(op)?;
    let (sender, receiver) = std::sync::mpsc::channel();
    // A thread owns the blocking pipe I/O, so a helper that stops answering
    // cannot wedge the caller forever.
    std::thread::spawn(move || {
        let _ = sender.send(exchange(&request));
    });
    match receiver.recv_timeout(REQUEST_TIMEOUT) {
        Ok(result) => result,
        Err(_) => bail!(
            "the privileged helper did not answer within {}s",
            REQUEST_TIMEOUT.as_secs()
        ),
    }
}

fn exchange(request: &str) -> Result<Value> {
    use std::io::{BufRead, BufReader, Read, Write};
    let path = format!(r"\\.\pipe\{}", ops::pipe_name());
    let mut last = None;
    for attempt in 0..CONNECT_ATTEMPTS {
        match std::fs::OpenOptions::new().read(true).write(true).open(&path) {
            Ok(mut pipe) => {
                // Refuse a squatter on the helper pipe name: the server
                // must be this same engine binary (the helper is the
                // engine running elevated), by exact path or by the
                // certificate identity the helper itself checks.
                {
                    use std::os::windows::io::AsRawHandle;
                    let handle = windows::Win32::Foundation::HANDLE(pipe.as_raw_handle());
                    let own = std::env::current_exe().unwrap_or_default();
                    let server = match crate::platform::windows::caller::identify_server(handle) {
                        Ok(server) => server,
                        Err(e) => {
                            // A Medium client cannot open the LocalSystem
                            // helper process. The pipe server pid matching
                            // the SCM-registered service pid is the proof.
                            let pid = crate::platform::windows::caller::server_pid(handle)
                                .context("identify the privileged helper")?;
                            if service::pid() == Some(pid) {
                                crate::platform::windows::caller::Caller {
                                    pid, image: own.clone(), sid: None,
                                    is_administrator: false, integrity: None,
                                }
                            } else {
                                return Err(e).context("identify the privileged helper");
                            }
                        }
                    };
                    if server.image != own
                        && !crate::platform::windows::caller::engine_identity_ok(&server.image)
                    {
                        bail!(
                            "refusing the process on the helper pipe: {} is not this engine",
                            server.image.display()
                        );
                    }
                }
                pipe.write_all(request.as_bytes())
                    .context("send to the privileged helper")?;
                pipe.flush().ok();
                let mut reader = BufReader::new(pipe);
                let mut line = String::new();
                // Bounded: a helper answer is one JSON line, never megabytes.
                std::io::Read::by_ref(&mut reader)
                    .take(1024 * 1024)
                    .read_line(&mut line)
                    .context("read the privileged helper's answer")?;
                if line.len() >= 1024 * 1024 && !line.ends_with('\n') {
                    bail!("the privileged helper's answer exceeded the 1 MB limit");
                }
                if line.trim().is_empty() {
                    bail!("the privileged helper closed the connection without answering");
                }
                return ops::parse_response(line.trim());
            }
            Err(e) => {
                last = Some(e);
                if attempt + 1 < CONNECT_ATTEMPTS {
                    std::thread::sleep(CONNECT_PAUSE);
                }
            }
        }
    }
    Err(anyhow::Error::new(last.unwrap_or_else(|| {
        std::io::Error::other("no pipe")
    })))
    .with_context(|| {
        format!(
            "the privileged helper is not reachable on {path} — install it in Settings → Engine \
             (one Windows prompt), then retry"
        )
    })
}

/// Installs (or repairs) the helper with a single UAC prompt. Returns the live
/// status, so the caller can report exactly what happened.
pub fn install() -> Result<HelperStatus> {
    if let Some(probe) = server::probe()
        && probe.elevated
    {
        return Ok(status());
    }
    run_elevated_once(INSTALL_COMMAND)?;
    wait_until_reachable()
}

/// Removes the service (one UAC prompt; the helper is the only thing that is
/// ever asked to run elevated, so this is rare).
pub fn uninstall() -> Result<HelperStatus> {
    run_elevated_once(UNINSTALL_COMMAND)?;
    let deadline = Instant::now() + Duration::from_secs(20);
    while Instant::now() < deadline {
        if server::probe().is_none() {
            break;
        }
        std::thread::sleep(Duration::from_millis(200));
    }
    Ok(status())
}

fn run_elevated_once(flag: &str) -> Result<()> {
    let exe = service::current_exe()?;
    crate::platform::windows::elevation::run_elevated(&exe, &[flag], INSTALL_TIMEOUT)
}

fn wait_until_reachable() -> Result<HelperStatus> {
    let deadline = Instant::now() + Duration::from_secs(30);
    while Instant::now() < deadline {
        let probe = server::probe();
        if probe.as_ref().map(|p| p.elevated).unwrap_or(false) {
            return Ok(status());
        }
        std::thread::sleep(Duration::from_millis(300));
    }
    let state = status();
    // A service whose program is gone cannot answer, and integrity is not the
    // reason. Saying "start MI CS from its installed folder" would be wrong
    // advice here; the fix is to register the helper again, which rewrites
    // `binPath` from the folder this copy runs in. Two ways to arrive here: the
    // user moved or replaced the MI CS folder, or a package update replaced the
    // versioned folder inside `WindowsApps` (`docs/SIGNING.md` §3, D-038).
    if state.stale {
        bail!(
            "the privileged helper is installed but its service points at a program that is gone \
             ({}). MI CS has moved since the helper was installed, or the folder it ran from was \
             replaced — a package update does exactly that. Install the helper again (Settings → \
             Engine → Install helper) and it is registered from the folder this copy runs in",
            state.bin_path.as_deref().unwrap_or("a path Windows would not name")
        );
    }
    // The pipe is owned by LocalSystem, so a client below Medium integrity is
    // refused at the access check and this probe fails for a helper that is
    // running perfectly. Naming the level turns "not answering" into something a
    // user can act on (`docs/TODO.md` trap 21).
    bail!(
        "the helper service is {} but the engine could not reach it: {}. \
         Press Repair once more; if it keeps happening, send this message with a bug report",
        state.state,
        state.probe_error.as_deref().unwrap_or("no answer on the helper pipe")
    )
}

/// Answers whether the helper can serve an operation right now, and refuses with
/// the reason when it cannot - without ever raising a prompt of its own.
///
/// Installing the helper is the one step that needs a UAC prompt, and it belongs
/// to the explicit `helper.install` entry point. An operation that raised one
/// instead did it *per call*: on a machine where the helper is installed and
/// stopped nothing answers that prompt, so every call sat until its timeout and
/// the windows piled up (measured: `consent.exe` went from 5 to 20 in two
/// minutes). The register promises the refusal for an unelevated call
/// (D-007/D-042, `qa/methods.json`), and `wfp::status_blocking` already turns
/// this error into the honest `needs_elevation: true` answer.
pub fn ensure() -> Result<()> {
    let state = service::query();
    if let Some(probe) = server::probe() {
        if probe.elevated {
            return Ok(());
        }
        bail!(
            "the privileged helper is running without an elevated token (service {}: {}) - \
             start the MI CS Helper service as an administrator",
            SERVICE_NAME,
            state.state
        );
    }
    if state.installed {
        bail!(
            "the privileged helper is installed but not answering (service {}: {}, binary {}) - \
             start the service, or run MI CS as an administrator",
            SERVICE_NAME,
            state.state,
            state.binary.as_deref().unwrap_or("unknown")
        );
    }
    bail!(
        "this call needs the privileged helper and it is not installed - MI CS installs it once \
         from its own settings, behind a single UAC prompt"
    )
}

/// `ensure()` + `call()`: the path every privileged operation takes.
pub fn run_op(op: &Op) -> Result<Value> {
    ensure()?;
    call(op)
}