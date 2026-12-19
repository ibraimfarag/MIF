//! Hardening Center on unix: the same dispatcher-facing API as the
//! Windows module, backed by the closed action table in
//! `platform::unix::hardening` and executed by the privileged helper.
//!
//! The snapshot the helper returns is stored in the same database
//! table Windows uses, as JSON — the structured snapshot, never a
//! script. `applied` is reported `false` until a state read exists
//! for each action: claiming a fix is in place without measuring it
//! is exactly what the Windows module refuses to do, and the audit
//! findings carry the measured state in the meantime.

use anyhow::{Context, Result};
use serde::{Deserialize, Serialize};

use crate::platform::unix::hardening as unix_hardening;
use crate::storage::sqlite::Storage;

#[derive(Debug, Serialize, Deserialize, Clone)]
pub struct HardeningAction {
    pub id: String,
    pub name: String,
    pub name_ar: String,
    pub explanation: String,
    pub applied: bool,
}

/// This OS's fixes, from the closed table.
pub fn list_actions() -> Vec<HardeningAction> {
    unix_hardening::actions_for(std::env::consts::OS)
        .into_iter()
        .map(|action| HardeningAction {
            id: action.id.to_string(),
            name: action.name.to_string(),
            name_ar: action.name_ar.to_string(),
            explanation: action.explanation.to_string(),
            // Not measured here; see the module note.
            applied: false,
        })
        .collect()
}

/// Rejects an action id not in the table.
pub fn validate_action(action_id: &str) -> Result<()> {
    unix_hardening::validate_action(action_id)
}

/// Applies one fix through the helper and stores its snapshot.
pub async fn apply(action_id: &str) -> Result<String> {
    validate_action(action_id)?;
    let snapshot = unix_hardening::apply_via_helper(action_id)?;
    let stored = serde_json::to_string(&snapshot).context("serialize hardening snapshot")?;
    let storage = Storage::open()?;
    storage.save_hardening_snapshot(action_id, &stored)?;
    storage.mark_hardening_applied(action_id, true)?;
    Ok(stored)
}

/// Rolls one fix back from its stored structured snapshot.
pub async fn rollback(action_id: &str) -> Result<()> {
    validate_action(action_id)?;
    let storage = Storage::open()?;
    let stored = storage
        .latest_hardening_snapshot(action_id)?
        .ok_or_else(|| anyhow::anyhow!("no snapshot recorded for {action_id}"))?;
    let snapshot: unix_hardening::HardeningSnapshot =
        serde_json::from_str(&stored).context("stored hardening snapshot is not readable")?;
    unix_hardening::rollback_via_helper(action_id, snapshot)?;
    storage.mark_hardening_applied(action_id, false)?;
    Ok(())
}
