//! Engine toast on unix: refused, by design.
//!
//! Notifications and tray are the UI's job on every platform
//! (`platform::unix::NOTIFICATION_OWNER`): the Flutter app owns the
//! alert window, and the engine must not grow a per-OS notification
//! path. The Windows toast module stays Windows-only; this counterpart
//! exists so the API compiles and every call answers honestly instead
//! of silently dropping a card the caller believes was shown.

use anyhow::{bail, Result};

pub const AUMID: &str = "MICS";

const REFUSAL: &str = "engine desktop toasts are Windows-only; on this platform the \
    UI owns notifications (alert window + tray)";

pub fn show_toast(_title: &str, _body: &str) -> Result<()> {
    bail!("{REFUSAL}")
}

pub fn show_toast_with_actions(_title: &str, _body: &str, _actions: &[&str]) -> Result<()> {
    bail!("{REFUSAL}")
}

pub fn show_toast_for_file(
    _title: &str,
    _body: &str,
    _detail: Option<&str>,
    _actions: &[&str],
    _quarantine_path: Option<String>,
) -> Result<()> {
    bail!("{REFUSAL}")
}
