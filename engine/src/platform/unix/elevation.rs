//! Elevation on unix: root is the only elevated identity.
//!
//! There is no UAC-style consent prompt the engine can raise itself:
//! `run_elevated` refuses and names the missing privileged helper
//! (SMAppService daemon on macOS, polkit/systemd service on Linux —
//! `docs/PLATFORM-PARITY.md` §3 blocker 3) instead of shelling out to
//! `sudo`/`osascript`, which would prompt for a password in a context
//! the user cannot audit and cache credentials behind our back.

use anyhow::{bail, Result};

/// Kept for call-site parity with Windows (`CREATE_NO_WINDOW`); unix
/// children have no console window to hide.
pub const CREATE_NO_WINDOW: u32 = 0;

/// True when this process runs as root (effective uid 0).
pub fn is_elevated() -> bool {
    // SAFETY: geteuid takes no arguments and cannot fail.
    unsafe { libc::geteuid() == 0 }
}

/// The effective uid of this process.
pub fn effective_uid() -> u32 {
    // SAFETY: as above.
    unsafe { libc::geteuid() }
}

/// No-op on unix: there is no console window to suppress.
pub fn hide_console(command: &mut std::process::Command) -> &mut std::process::Command {
    command
}

/// Refused: see the module note. The caller surfaces this sentence, so
/// it says what is missing and what the user can do instead.
pub fn run_elevated(
    _exe: &std::path::Path,
    _args: &[&str],
    _timeout: std::time::Duration,
) -> Result<()> {
    bail!(
        "this step needs administrator rights and MI CS has no privileged \
         helper on this platform yet (macOS: SMAppService daemon, Linux: \
         polkit/systemd service) — run the engine as root for this step, \
         or wait for the helper"
    )
}
