//! Hardening Center: one-click security fixes with snapshots for rollback.
//! Each fix: snapshot current state -> apply via PowerShell/registry ->
//! record the snapshot so hardening.rollback can restore it.

use anyhow::{Context, Result};
use serde::{Deserialize, Serialize};
use std::path::PathBuf;

use crate::storage::sqlite::Storage;

#[derive(Debug, Serialize, Deserialize, Clone)]
pub struct HardeningAction {
    pub id: String,
    pub name: String,
    pub name_ar: String,
    pub explanation: String,
    pub applied: bool,
    /// A setting that can be rolled back from its snapshot. A run-once
    /// action (the Defender quick scan) is not reversible: it has a
    /// last run, not a state to restore, and the UI must not offer
    /// rollback — or count it as a setting still "to fix" — for it.
    pub reversible: bool,
    /// When this action last took effect / last ran (unix seconds).
    pub last_applied_at: Option<i64>,
    /// How the latest apply/run ended (`applied`, `started`,
    /// `rolled back`, `failed: …`).
    pub last_result: Option<String>,
}

/// The one action that is a run, not a setting.
pub const RUN_ONCE_ACTION: &str = "defender_scan_quick";

pub fn is_reversible(action_id: &str) -> bool {
    action_id != RUN_ONCE_ACTION
}

/// All supported fixes, with live current-state detection for the
/// settings, and the recorded last run for the run-once scan — whose
/// `applied` was hardcoded `false`, so it counted as "to fix" forever
/// and a completed run was never shown. The recorded state was being
/// written on every apply and never read back; this is the read.
pub fn list_actions() -> Vec<HardeningAction> {
    let storage = Storage::open().ok();
    let recorded = |id: &str| {
        storage
            .as_ref()
            .and_then(|storage| storage.hardening_state(id))
    };
    let actions = vec![
        HardeningAction {
            id: "pua_protection".into(),
            name: "Enable Defender PUA protection".into(),
            name_ar: "تفعيل حماية ديفندر من البرامج غير المرغوبة".into(),
            explanation: "Blocks potentially unwanted applications (adware, bundlers)."
                .into(),
            applied: crate::platform::collectors()
                .pua_enabled(),
            reversible: true,
            last_applied_at: recorded("pua_protection").and_then(|s| s.1),
            last_result: recorded("pua_protection").and_then(|s| s.2),
        },
        HardeningAction {
            id: "smbv1_off".into(),
            name: "Disable SMBv1".into(),
            name_ar: "تعطيل SMBv1".into(),
            explanation: "Removes the EternalBlue-class worm surface (WannaCry/NotPetya)."
                .into(),
            applied: !crate::platform::collectors()
                .smbv1_enabled(),
            reversible: true,
            last_applied_at: recorded("smbv1_off").and_then(|s| s.1),
            last_result: recorded("smbv1_off").and_then(|s| s.2),
        },
        HardeningAction {
            id: "rdp_off".into(),
            name: "Disable Remote Desktop (RDP)".into(),
            name_ar: "تعطيل سطح المكتب البعيد".into(),
            explanation: "Closes the most-brute-forced remote entry point when unused."
                .into(),
            applied: crate::platform::collectors()
                .rdp_disabled(),
            reversible: true,
            last_applied_at: recorded("rdp_off").and_then(|s| s.1),
            last_result: recorded("rdp_off").and_then(|s| s.2),
        },
        HardeningAction {
            id: "uac_on".into(),
            name: "Enable UAC + Secure Desktop".into(),
            name_ar: "تفعيل UAC مع سطح المكتب الآمن".into(),
            explanation: "Every admin action needs explicit consent on a protected desktop."
                .into(),
            applied: crate::platform::collectors()
                .uac_enabled(),
            reversible: true,
            last_applied_at: recorded("uac_on").and_then(|s| s.1),
            last_result: recorded("uac_on").and_then(|s| s.2),
        },
        HardeningAction {
            id: "defender_scan_quick".into(),
            name: "Trigger a Defender quick scan".into(),
            name_ar: "تشغيل فحص سريع بديفندر".into(),
            explanation: "Orchestrates Windows Defender's own engine (MpCmdRun).".into(),
            applied: recorded(RUN_ONCE_ACTION).map(|s| s.0).unwrap_or(false),
            reversible: false,
            last_applied_at: recorded(RUN_ONCE_ACTION).and_then(|s| s.1),
            last_result: recorded(RUN_ONCE_ACTION).and_then(|s| s.2),
        },
    ];
    actions
}

/// Runs PowerShell with a hard deadline.
///
/// An unanswered prompt or a Defender cmdlet that waits used to block this thread
/// (and the UI's busy spinner) forever. The shared runner kills the child at the
/// deadline and says which step hung instead of returning a bare timeout.
fn ps_run_with_timeout(args: &[&str], timeout: std::time::Duration) -> Result<(bool, String)> {
    let out = crate::platform::process::ToolCall::new(
        "the hardening step",
        "powershell",
        timeout,
    )
    .args(args)
    .run()?;
    Ok((out.success, out.text))
}

pub(crate) fn ps_run(command: &str) -> Result<String> {
    let (ok, text) =
        ps_run_with_timeout(&["-NoProfile", "-Command", command], std::time::Duration::from_secs(60))?;
    if !ok && !text.contains("elevation") {
        anyhow::bail!("powershell failed: {}", text.trim());
    }
    Ok(text)
}

/// The command one hardening fix runs, and whether it needs an elevated token.
/// Pure: the helper uses it too, so the command table has exactly one home.
pub fn command_for(action_id: &str) -> Result<(String, bool)> {
    let command = match action_id {
        "pua_protection" => (
            "Set-MpPreference -PUAProtection Enabled".to_string(),
            // Defender's own settings API requires an elevated token.
            true,
        ),
        "smbv1_off" => (
            "Set-SmbServerConfiguration -EnableSMB1Protocol $false -Force; \
             reg add \"HKLM\\SYSTEM\\CurrentControlSet\\Services\\mrxsmb10\" /v Start /t REG_DWORD /d 4 /f"
                .to_string(),
            true,
        ),
        "rdp_off" => (
            "reg add \"HKLM\\SYSTEM\\CurrentControlSet\\Control\\Terminal Server\" /v fDenyTSConnections /t REG_DWORD /d 1 /f"
                .to_string(),
            true,
        ),
        "uac_on" => (
            "reg add \"HKLM\\SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\Policies\\System\" /v EnableLUA /t REG_DWORD /d 1 /f; \
             reg add \"HKLM\\SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\Policies\\System\" /v PromptOnSecureDesktop /t REG_DWORD /d 1 /f"
                .to_string(),
            true,
        ),
        "defender_scan_quick" => (
            "Start-Process -FilePath 'C:\\Program Files\\Windows Defender\\MpCmdRun.exe' -ArgumentList '-Scan','-ScanType','1' -WindowStyle Hidden"
                .to_string(),
            false,
        ),
        _ => anyhow::bail!("unknown hardening action {action_id}"),
    };
    Ok(command)
}

/// Rejects an action id that is not in the table (used by the helper before it
/// logs or runs anything).
pub fn validate_action(action_id: &str) -> Result<()> {
    command_for(action_id).map(|_| ())
}

/// Runs one fix's command in *this* process. The caller is responsible for
/// having an elevated token when the action needs one.
pub fn run_now(action_id: &str) -> Result<()> {
    let (command, _) = command_for(action_id)?;
    ps_run(&command).map(|_| ())
}

/// Re-applies a snapshot's old state in *this* process (helper side).
pub fn run_rollback_now(snapshot: &str) -> Result<()> {
    if snapshot.trim().is_empty() {
        anyhow::bail!("snapshot is empty — nothing to roll back");
    }
    ps_run(snapshot).map(|_| ())
}

#[allow(dead_code)]
fn snapshot_dir() -> PathBuf {
    std::env::var("PROGRAMDATA")
        .map(|p| PathBuf::from(p).join("MICS").join("hardening"))
        .unwrap_or_else(|_| PathBuf::from(r"C:\ProgramData\MICS\hardening"))
}

/// Applies one hardening fix. Snapshots the touched state first; rollback
/// restores exactly what was snapshotted (never guesses).
pub async fn apply(action_id: &str) -> Result<String> {
    // The snapshot runs unelevated on purpose — recording a value must never
    // raise a UAC prompt — but a few of these reads are admin-only, so a
    // permission failure there gets the same actionable wording as the apply
    // path instead of a raw CMDlet dump.
    let snap = snapshot_current(action_id).map_err(|e| {
        anyhow::anyhow!(
            "{e}\nIf the message above mentions permissions, reading this setting needs \
             administrator rights: install the privileged helper in Settings → Engine (one \
             Windows prompt) or start MI CS as administrator, then retry."
        )
    })?;
    let storage = Storage::open()?;
    if is_reversible(action_id) {
        storage.save_hardening_snapshot(action_id, &snap)?;
    }

    let (cmd, needs_admin) = command_for(action_id)?;

    // Admin-required fixes go to the privileged helper (D-007): one UAC prompt
    // when the helper is installed, none afterwards. An already-elevated engine
    // (started from an elevated shell) runs the command directly instead of
    // paying for a pipe round-trip.
    let result = if needs_admin && !crate::platform::elevation::is_elevated() {
        crate::privileged::run_op(&crate::privileged::Op::HardeningRun {
            action: action_id.to_string(),
        })
        .map(|_| ())
        .map_err(|e| anyhow::anyhow!("{e}\n{}", permission_hint(action_id)))
    } else {
        ps_run(&cmd)
            .map(|_| ())
            .map_err(|e| anyhow::anyhow!("{e}\n{}", permission_hint(action_id)))
    };
    match result {
        Ok(()) if action_id == RUN_ONCE_ACTION || applied_state(action_id) => {
            // The scan is *started* (MpCmdRun runs on its own clock);
            // recording "started" with the time is the honest result.
            let result = if action_id == RUN_ONCE_ACTION {
                "started"
            } else {
                "applied"
            };
            storage.mark_hardening_applied(action_id, true, Some(result))?;
            Ok(snap)
        }
        // Exiting 0 is not proof: a policy override, tamper protection or
        // another security product can put the old value straight back. Say so
        // instead of reporting a fix that a re-scan would contradict.
        Ok(()) => {
            storage.mark_hardening_applied(
                action_id,
                false,
                Some("failed: Windows still reports this setting as unchanged"),
            )?;
            let reason = if action_id == "pua_protection" {
                "Defender's tamper protection reverts changes to its own preferences, and a \
                 Group Policy value outranks anything MI CS writes — change it in Windows \
                 Security (Virus & threat protection → Manage settings) or by whoever set \
                 the policy"
            } else {
                "a policy or another security product on this machine is putting the old \
                 value back"
            };
            anyhow::bail!(
                "the command completed but Windows still reports this setting as unchanged: \
                 {reason}."
            )
        }
        Err(e) => {
            let _ = storage.mark_hardening_applied(
                action_id,
                false,
                Some(&format!("failed: {e}")),
            );
            Err(e)
        }
    }
}

/// The "so what do I do?" half of a permission failure. Defender is the one
/// setting where a missing administrator token is not the only possible
/// refusal, so it gets its own wording instead of a guess that is wrong half
/// the time.
fn permission_hint(action_id: &str) -> &'static str {
    if action_id == "pua_protection" {
        "If the message above mentions permissions, MI CS is running without the privileged \
         helper, or Defender's tamper protection refused the change. The same switch lives in \
         Windows Security → Virus & threat protection → Manage settings (\"Potentially unwanted \
         app blocking\"); turn tamper protection off temporarily to let MI CS apply it."
    } else {
        "If the message above mentions permissions, install the privileged helper in \
         Settings → Engine (one Windows prompt) and retry."
    }
}

/// Re-reads the same state the UI shows, so "the command exited 0" can never be
/// mistaken for "the setting changed".
fn applied_state(action_id: &str) -> bool {
    list_actions()
        .into_iter()
        .find(|a| a.id == action_id)
        .map(|a| a.applied)
        .unwrap_or(true)
}

/// Read-only PowerShell that reports Defender's effective PUA state (policy
/// first, then the local preference store — the same precedence the audit
/// check uses) as `pua=<0|1|2|absent>`.
pub(crate) const PUA_STATE_SCRIPT: &str = r"$p=(Get-ItemProperty 'HKLM:\SOFTWARE\Policies\Microsoft\Windows Defender\MpEngine' -ErrorAction SilentlyContinue).PUAProtection; $l=(Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows Defender' -ErrorAction SilentlyContinue).PUAProtection; $v=if($null -ne $p){$p}elseif($null -ne $l){$l}else{'absent'}; Write-Output ('pua=' + $v)";

/// Extracts the value `PUA_STATE_SCRIPT` printed. `None` means Defender had
/// nothing set there, which a rollback has to reproduce exactly (remove the
/// value) rather than guess a default.
pub(crate) fn parse_pua_state(output: &str) -> Result<Option<u32>> {
    for line in output.lines() {
        let Some(value) = line.trim().strip_prefix("pua=") else {
            continue;
        };
        if value.eq_ignore_ascii_case("absent") {
            return Ok(None);
        }
        return value
            .parse::<u32>()
            .map(Some)
            .with_context(|| format!("unexpected PUAProtection value {value:?}"));
    }
    anyhow::bail!(
        "could not read the current PUA protection state: {}",
        output.trim()
    )
}

/// The command that restores exactly the state a snapshot recorded: the same
/// registry value, or its absence when nothing was set.
pub(crate) fn pua_rollback(value: Option<u32>) -> String {
    const KEY: &str = r"HKLM\SOFTWARE\Microsoft\Windows Defender";
    match value {
        Some(v) => format!("reg add \"{KEY}\" /v PUAProtection /t REG_DWORD /d {v} /f"),
        None => format!("reg delete \"{KEY}\" /v PUAProtection /f"),
    }
}

/// The read-only PowerShell that reports one action's touched state **as the
/// rollback script** that would restore it.
///
/// Kept separate from the runner so a test can prove every script parses before
/// a user has to find out. The scripts build their answer with a *single-quoted*
/// format string: `\"` is not an escape inside a PowerShell double-quoted
/// string, and the SMBv1 script shipped with one — PowerShell ended the string
/// early and every apply died as `UnexpectedToken` before it reached the
/// elevation path (reported 2026-11-01).
///
/// A value that is not there prints nothing: an empty snapshot makes
/// `rollback` refuse, which is better than writing `reg add ... /d  /f`.
pub(crate) fn snapshot_script(action_id: &str) -> Option<&'static str> {
    match action_id {
        "smbv1_off" => Some(
            // The switch argument must be a PowerShell *literal*: `-f $s` prints
            // `True`, and `-EnableSMB1Protocol True` binds the string "True", which
            // the CIM cmdlet refuses ("Boolean parameters accept only Boolean
            // values and numbers") — measured 2026-11-01, the rollback died before
            // it ran. `$true`/`$false` are the only shapes that bind.
            r#"$s=(Get-SmbServerConfiguration).EnableSMB1Protocol; $m=(Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Services\mrxsmb10' -ErrorAction SilentlyContinue).Start; $out=''; if($null -ne $s){$out='Set-SmbServerConfiguration -EnableSMB1Protocol ' + $(if($s){'$true'}else{'$false'}) + ' -Force'}; if($null -ne $m){if($out){$out=$out + '; '}; $out=$out + ('reg add "HKLM\SYSTEM\CurrentControlSet\Services\mrxsmb10" /v Start /t REG_DWORD /d {0} /f' -f $m)}; Write-Output $out"#,
        ),
        "rdp_off" => Some(
            r#"$v=(Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Terminal Server' -ErrorAction SilentlyContinue).fDenyTSConnections; if($null -ne $v){Write-Output ('reg add "HKLM\SYSTEM\CurrentControlSet\Control\Terminal Server" /v fDenyTSConnections /t REG_DWORD /d {0} /f' -f $v)}"#,
        ),
        "uac_on" => Some(
            r#"$k='HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System'; $a=(Get-ItemProperty $k -ErrorAction SilentlyContinue).EnableLUA; $p=(Get-ItemProperty $k -ErrorAction SilentlyContinue).PromptOnSecureDesktop; $out=@(); if($null -ne $a){$out+=('reg add "HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System" /v EnableLUA /t REG_DWORD /d {0} /f' -f $a)}; if($null -ne $p){$out+=('reg add "HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System" /v PromptOnSecureDesktop /t REG_DWORD /d {0} /f' -f $p)}; Write-Output ($out -join '; ')"#,
        ),
        _ => None, // scans have nothing to roll back
    }
}

/// Captures the exact values a rollback would restore, as a PowerShell script
/// that re-applies the OLD state.
pub(crate) fn snapshot_current(action_id: &str) -> Result<String> {
    // PUA state is *read* here — never written back. The previous script
    // recorded the old value by calling `Set-MpPreference` itself, which needs
    // an elevated token and therefore made every repair fail with a raw
    // PowerShell permission error before it could even reach the elevation
    // path below.
    if action_id == "pua_protection" {
        let out = ps_run(PUA_STATE_SCRIPT)?;
        return Ok(pua_rollback(parse_pua_state(&out)?));
    }
    let Some(script) = snapshot_script(action_id) else {
        return Ok(String::new());
    };
    let out = ps_run(script)?;
    // Keep only the generated rollback command line(s).
    let rollback: String = out
        .lines()
        .filter(|l| l.contains("reg add") || l.contains("Set-Smb") || l.contains("Set-Mp"))
        .collect::<Vec<_>>()
        .join("\n");
    Ok(rollback)
}

pub async fn rollback(action_id: &str) -> Result<()> {
    if !is_reversible(action_id) {
        anyhow::bail!(
            "{action_id} is a run, not a setting — there is nothing to roll back; run it again instead"
        );
    }
    let storage = Storage::open()?;
    let snap = storage
        .latest_hardening_snapshot(action_id)?
        .ok_or_else(|| anyhow::anyhow!("no snapshot recorded for {action_id}"))?;
    if snap.trim().is_empty() {
        anyhow::bail!("snapshot is empty — nothing to roll back");
    }
    if crate::platform::elevation::is_elevated() {
        run_rollback_now(&snap)?;
    } else {
        crate::privileged::run_op(&crate::privileged::Op::HardeningRollback {
            snapshot: snap.clone(),
        })?;
    }
    storage.mark_hardening_applied(action_id, false, Some("rolled back"))?;
    Ok(())
}

#[allow(dead_code)]
pub fn snapshots_list() -> Result<Vec<(String, String, i64)>> {
    Storage::open()?.list_hardening_snapshots()
}
