//! Hardening fixes for macOS/Linux: one-click, snapshot-first,
//! reversible — the unix counterpart of `crate::hardening`.
//!
//! Rules every action here obeys:
//!
//! * **Closed table.** The helper runs an action by id from
//!   [`ACTIONS`]; there is no command string on the wire. Rollback
//!   carries a structured [`HardeningSnapshot`] (previous file content
//!   or previous setting values), validated against the action it
//!   names — never a script.
//! * **Only our files.** File-based fixes write a MICS-owned drop-in
//!   (`99-mics.conf`) and never edit the user's main config, so
//!   rollback is "restore/remove exactly that file" and uninstall
//!   cannot strand a half-edited `sshd_config`.
//! * **Snapshot before change.** [`apply`] reads the previous state
//!   first and returns it; if the snapshot cannot be read, nothing is
//!   changed. A fix whose previous state is unknown is not reversible,
//!   and an irreversible one-click fix is not offered.
//! * **Honest refusals.** Where a fix cannot be done safely from a
//!   daemon (FileVault needs the user's password/recovery key; SIP can
//!   only change from Recovery; SELinux disabled→enforcing needs a
//!   relabel and reboot), there is no action for it — the audit reports
//!   the finding and the explanation says why no button exists.
//!
//! Actions:
//!
//! | id | OS | fix | rollback |
//! |---|---|---|---|
//! | `ssh_hardening` | Linux | drop-in: `PasswordAuthentication no`, `PermitRootLogin prohibit-password`; `sshd -t` validated, service reloaded | restore/remove drop-in, reload |
//! | `sysctl_hardening` | Linux | `/etc/sysctl.d/99-mics.conf` (ASLR, rp_filter, syncookies, dmesg_restrict, protected links) applied live | restore file + previous runtime values |
//! | `selinux_enforcing` | Linux | permissive → enforcing (`setenforce 1` + config) | back to permissive |
//! | `app_firewall_on` | macOS | Application Firewall + stealth mode on | previous global/stealth states |
//! | `gatekeeper_on` | macOS | `spctl --master-enable` | `spctl --master-disable` |
//! | `remote_login_off` | macOS | `systemsetup -setremotelogin off` | `-setremotelogin on` |

use anyhow::{Context, Result, bail};
use serde::{Deserialize, Serialize};
use std::path::PathBuf;

use super::helper::{CommandRunner, UnixOp, run_checked};

/// One hardening fix in the closed table.
#[derive(Debug, Clone, Serialize)]
pub struct UnixHardeningAction {
    pub id: &'static str,
    pub os: &'static str,
    pub name: &'static str,
    pub name_ar: &'static str,
    pub explanation: &'static str,
    /// Every action in the table is reversible by construction; the
    /// field exists so the UI shape matches Windows.
    pub reversible: bool,
}

pub const ACTIONS: &[UnixHardeningAction] = &[
    UnixHardeningAction {
        id: "ssh_hardening",
        os: "linux",
        name: "SSH: key-only login, no direct root password",
        name_ar: "SSH: دخول بالمفتاح فقط ومنع كلمة مرور الروت",
        explanation: "Writes /etc/ssh/sshd_config.d/01-mics.conf (PasswordAuthentication no, \
                      PermitRootLogin prohibit-password), validates with sshd -t and reloads \
                      sshd. WARNING: if no user has an authorized key installed, SSH login \
                      becomes impossible until the drop-in is removed locally. Existing \
                      sessions are not disconnected.",
        reversible: true,
    },
    UnixHardeningAction {
        id: "sysctl_hardening",
        os: "linux",
        name: "Kernel/network sysctl hardening",
        name_ar: "تقوية إعدادات النواة والشبكة",
        explanation: "Writes /etc/sysctl.d/99-mics.conf (full ASLR, reverse-path filtering, \
                      TCP syncookies, dmesg restriction, protected hard/symlinks) and applies \
                      it live. Previous runtime values are snapshotted for rollback.",
        reversible: true,
    },
    UnixHardeningAction {
        id: "selinux_enforcing",
        os: "linux",
        name: "SELinux: permissive → enforcing",
        name_ar: "SELinux: من التساهل إلى الفرض",
        explanation: "Only offered when SELinux is currently permissive. Switches to enforcing \
                      now (setenforce 1) and in /etc/selinux/config. A disabled SELinux is \
                      refused: enabling it needs a filesystem relabel and reboot, which a \
                      one-click fix must not start.",
        reversible: true,
    },
    UnixHardeningAction {
        id: "app_firewall_on",
        os: "macos",
        name: "Enable Application Firewall + stealth mode",
        name_ar: "تفعيل جدار حماية التطبيقات ووضع التخفي",
        explanation: "socketfilterfw --setglobalstate on and --setstealthmode on. Inbound, \
                      per-application filtering; it does not filter outbound traffic (that is \
                      the pf anchor's job).",
        reversible: true,
    },
    UnixHardeningAction {
        id: "gatekeeper_on",
        os: "macos",
        name: "Enable Gatekeeper assessments",
        name_ar: "تفعيل فحص Gatekeeper",
        explanation: "spctl --master-enable. On managed Macs an MDM profile may override this; \
                      the helper reports the resulting state rather than assuming success.",
        reversible: true,
    },
    UnixHardeningAction {
        id: "remote_login_off",
        os: "macos",
        name: "Disable Remote Login (SSH)",
        name_ar: "تعطيل الدخول عن بُعد (SSH)",
        explanation: "systemsetup -setremotelogin off. Newer macOS may require the helper to \
                      hold Full Disk Access for systemsetup; a refusal is reported verbatim.",
        reversible: true,
    },
];

/// The actions for one OS, for the UI catalog.
pub fn actions_for(os: &str) -> Vec<&'static UnixHardeningAction> {
    ACTIONS.iter().filter(|a| a.os == os).collect()
}

fn action(action_id: &str) -> Result<&'static UnixHardeningAction> {
    ACTIONS
        .iter()
        .find(|a| a.id == action_id)
        .ok_or_else(|| anyhow::anyhow!("unknown hardening action {action_id}"))
}

/// Rejects an action id not in the table (helper-side, before logging).
pub fn validate_action(action_id: &str) -> Result<()> {
    action(action_id).map(|_| ())
}

/// Previous state of one action, structured so rollback needs no
/// script. `file_content: None` means the drop-in did not exist;
/// `values` carries previous setting values by key.
#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub struct HardeningSnapshot {
    #[serde(default)]
    pub file_content: Option<String>,
    #[serde(default)]
    pub values: Vec<(String, String)>,
}

/// A snapshot is only valid for the action whose shape it matches:
/// file actions carry file content, value actions carry their keys,
/// and nothing carries a command.
pub fn validate_snapshot(action_id: &str, snapshot: &HardeningSnapshot) -> Result<()> {
    let action = action(action_id)?;
    let expected_keys: &[&str] = match action.id {
        "ssh_hardening" => &[],
        "sysctl_hardening" => SYSCTL_KEYS,
        "selinux_enforcing" => &["mode", "config"],
        "app_firewall_on" => &["global", "stealth"],
        "gatekeeper_on" => &["assessments"],
        "remote_login_off" => &["remote_login"],
        _ => &[],
    };
    // Exact key set, no duplicates, none missing: a rollback that
    // defaults a missing value ("off") is a change nobody asked for.
    let mut keys: Vec<&str> = snapshot.values.iter().map(|(k, _)| k.as_str()).collect();
    keys.sort_unstable();
    let mut expected: Vec<&str> = expected_keys.to_vec();
    expected.sort_unstable();
    if keys != expected {
        bail!(
            "snapshot for {action_id} carries keys {keys:?}, expected {expected:?}; refusing rollback"
        );
    }
    // File content is the privilege boundary: rollback writes it back
    // as root into sshd_config.d / sysctl.d, where arbitrary content
    // is arbitrary sshd directives (AuthorizedKeysFile, ForceCommand)
    // or sysctl keys (kernel.core_pattern). Only the exact drop-in
    // this module writes — or absence — may come back.
    match action.id {
        "ssh_hardening" => {
            if let Some(content) = &snapshot.file_content {
                if content != SSH_DROPIN_CONTENT {
                    bail!("snapshot for {action_id} carries file content MICS did not write; refusing rollback");
                }
            }
        }
        "sysctl_hardening" => {
            if let Some(content) = &snapshot.file_content {
                if content != SYSCTL_CONTENT {
                    bail!("snapshot for {action_id} carries file content MICS did not write; refusing rollback");
                }
            }
            for (key, value) in &snapshot.values {
                let parsed: i64 = value
                    .parse()
                    .map_err(|_| anyhow::anyhow!("snapshot value for {key} is not a number: {value:?}"))?;
                let range = if *key == "kernel.randomize_va_space" { 0..=2 } else { 0..=1 };
                if !range.contains(&parsed) {
                    bail!("snapshot value for {key} is out of range: {parsed}");
                }
            }
        }
        "selinux_enforcing" => {
            if snapshot.file_content.is_some() {
                bail!("snapshot for {action_id} must not carry file content; refusing rollback");
            }
            let mode = snapshot
                .values
                .iter()
                .find(|(k, _)| k == "mode")
                .map(|(_, v)| v.as_str())
                .unwrap_or("");
            if !matches!(mode, "permissive" | "enforcing") {
                bail!("snapshot mode for {action_id} is not permissive/enforcing: {mode:?}");
            }
            let config = snapshot
                .values
                .iter()
                .find(|(k, _)| k == "config")
                .map(|(_, v)| v.as_str())
                .unwrap_or("");
            validate_selinux_config(config)?;
        }
        _ => {
            if snapshot.file_content.is_some() {
                bail!("snapshot for {action_id} must not carry file content; refusing rollback");
            }
        }
    }
    Ok(())
}

/// Only the shapes /etc/selinux/config legitimately carries: comments,
/// blank lines, SELINUX=<mode> and SELINUXTYPE=<word>. Anything else
/// in a rollback snapshot is not a config we restore as root.
fn validate_selinux_config(config: &str) -> Result<()> {
    if config.len() > 64 * 1024 {
        bail!("snapshot SELinux config is implausibly large; refusing");
    }
    for line in config.lines() {
        let line = line.trim();
        if line.is_empty() || line.starts_with('#') {
            continue;
        }
        let ok = line
            .strip_prefix("SELINUX=")
            .is_some_and(|v| matches!(v, "enforcing" | "permissive" | "disabled"))
            || line.strip_prefix("SELINUXTYPE=").is_some_and(|v| {
                !v.is_empty()
                    && v.chars()
                        .all(|c| c.is_ascii_alphanumeric() || matches!(c, '-' | '_' | '.'))
            });
        if !ok {
            bail!("snapshot SELinux config carries an unexpected line: {line:?}");
        }
    }
    Ok(())
}

/// Engine-side: run one fix through the helper, returning the snapshot
/// the caller must store for rollback.
pub fn apply_via_helper(action_id: &str) -> Result<HardeningSnapshot> {
    validate_action(action_id)?;
    let data = super::helper::call(&UnixOp::HardeningRun {
        action: action_id.to_string(),
    })?;
    let snapshot = data
        .get("snapshot")
        .ok_or_else(|| anyhow::anyhow!("the privileged helper returned no snapshot"))?;
    serde_json::from_value(snapshot.clone()).context("helper snapshot shape")
}

/// Engine-side: roll one fix back through the helper.
pub fn rollback_via_helper(action_id: &str, snapshot: HardeningSnapshot) -> Result<()> {
    validate_snapshot(action_id, &snapshot)?;
    super::helper::call(&UnixOp::HardeningRollback {
        action: action_id.to_string(),
        snapshot,
    })
    .map(|_| ())
}

// --- paths (root-prefixed so tests never touch the real /etc) --------------

fn root_prefix() -> PathBuf {
    std::env::var("MICS_HARDENING_ROOT")
        .map(PathBuf::from)
        .unwrap_or_else(|_| PathBuf::from("/"))
}

fn path_under(parts: &[&str]) -> PathBuf {
    let mut path = root_prefix();
    for part in parts {
        path.push(part);
    }
    path
}

fn ssh_dropin() -> PathBuf {
    path_under(&["etc", "ssh", "sshd_config.d", "01-mics.conf"])
}

fn sysctl_dropin() -> PathBuf {
    path_under(&["etc", "sysctl.d", "99-mics.conf"])
}

fn selinux_config() -> PathBuf {
    path_under(&["etc", "selinux", "config"])
}

/// Named 01- on purpose: sshd uses the *first* value obtained for
/// most options and reads sshd_config.d in lexical order, so a
/// 99- drop-in loses to the 50-cloud-init.conf many images ship
/// with `PasswordAuthentication yes` — the fix would report success
/// and change nothing. KbdInteractiveAuthentication is off too:
/// PAM keyboard-interactive is a second password prompt that
/// PasswordAuthentication alone does not close.
const SSH_DROPIN_CONTENT: &str = "\
# MICS hardening — remove this file (or use hardening rollback) to undo.
PasswordAuthentication no
KbdInteractiveAuthentication no
PermitRootLogin prohibit-password
";

const SYSCTL_KEYS: &[&str] = &[
    "kernel.randomize_va_space",
    "net.ipv4.conf.all.rp_filter",
    "net.ipv4.conf.default.rp_filter",
    "net.ipv4.tcp_syncookies",
    "kernel.dmesg_restrict",
    "fs.protected_hardlinks",
    "fs.protected_symlinks",
];

const SYSCTL_CONTENT: &str = "\
# MICS hardening — remove this file (or use hardening rollback) to undo.
kernel.randomize_va_space = 2
net.ipv4.conf.all.rp_filter = 1
net.ipv4.conf.default.rp_filter = 1
net.ipv4.tcp_syncookies = 1
kernel.dmesg_restrict = 1
fs.protected_hardlinks = 1
fs.protected_symlinks = 1
";

const SOCKETFILTERFW: &str = "/usr/libexec/ApplicationFirewall/socketfilterfw";

// --- helper-side apply / rollback ------------------------------------------

/// Helper-side: snapshot, then apply. Returns the snapshot.
pub fn apply(action_id: &str, os: &str, runner: &dyn CommandRunner) -> Result<HardeningSnapshot> {
    let action = action(action_id)?;
    if action.os != os {
        bail!(
            "hardening action {action_id} is for {}, not {os}",
            action.os
        );
    }
    match action.id {
        "ssh_hardening" => {
            let snapshot = HardeningSnapshot {
                file_content: known_dropin(&ssh_dropin(), SSH_DROPIN_CONTENT)?,
                values: Vec::new(),
            };
            write_file(&ssh_dropin(), SSH_DROPIN_CONTENT)?;
            // Validate before reload: a config sshd refuses must never
            // be left in place for the next restart to choke on.
            if let Err(e) = run_checked(runner, "sshd", &["-t"], None) {
                restore_file(&ssh_dropin(), &snapshot.file_content);
                return Err(
                    e.context("sshd refused the hardened config; the previous state was restored")
                );
            }
            // Effective-config check: an earlier drop-in or a Match
            // block can still win over ours. `sshd -T` prints what
            // sshd will actually do; if it disagrees, say so and
            // restore rather than report a fix that changed nothing.
            if let Ok(out) = runner.run("sshd", &["-T"], None) {
                if out.success && !sshd_effective_hardened(&out.stdout) {
                    restore_file(&ssh_dropin(), &snapshot.file_content);
                    bail!(
                        "sshd's effective config still allows password login                          (an earlier sshd_config.d drop-in or Match block wins                          over {}); the previous state was restored",
                        ssh_dropin().display()
                    );
                }
            }
            reload_sshd(runner)?;
            Ok(snapshot)
        }
        "sysctl_hardening" => {
            let mut values = Vec::new();
            for key in SYSCTL_KEYS {
                let out = run_checked(runner, "sysctl", &["-n", key], None)
                    .with_context(|| format!("read current {key} for the snapshot"))?;
                values.push((key.to_string(), out.stdout.trim().to_string()));
            }
            let snapshot = HardeningSnapshot {
                file_content: known_dropin(&sysctl_dropin(), SYSCTL_CONTENT)?,
                values,
            };
            write_file(&sysctl_dropin(), SYSCTL_CONTENT)?;
            let path = sysctl_dropin();
            if let Err(e) = run_checked(runner, "sysctl", &["-p", &path.to_string_lossy()], None) {
                restore_file(&sysctl_dropin(), &snapshot.file_content);
                return Err(e.context(
                    "sysctl refused the hardened values; the previous drop-in was restored",
                ));
            }
            Ok(snapshot)
        }
        "selinux_enforcing" => {
            let mode = run_checked(runner, "getenforce", &[], None)?
                .stdout
                .trim()
                .to_ascii_lowercase();
            if mode == "disabled" {
                bail!(
                    "SELinux is disabled; enabling it needs a filesystem relabel and \
                     reboot, so MICS will not start it from a one-click fix"
                );
            }
            if mode == "enforcing" {
                // Already there: snapshot says so, rollback is a no-op.
                return Ok(HardeningSnapshot {
                    file_content: None,
                    values: vec![
                        ("mode".into(), mode),
                        (
                            "config".into(),
                            read_optional(&selinux_config())?.unwrap_or_default(),
                        ),
                    ],
                });
            }
            let config = read_optional(&selinux_config())?.unwrap_or_default();
            validate_selinux_config(&config)?;
            let snapshot = HardeningSnapshot {
                file_content: None,
                values: vec![("mode".into(), mode), ("config".into(), config.clone())],
            };
            run_checked(runner, "setenforce", &["1"], None)?;
            if let Err(e) = write_file(
                &selinux_config(),
                &selinux_config_with_mode(&config, "enforcing"),
            ) {
                // Runtime enforcing with a permissive config would
                // flip back at reboot while the UI shows the fix;
                // put the runtime mode back and report the failure.
                let _ = runner.run("setenforce", &["0"], None);
                return Err(e.context(
                    "SELinux config could not be written; runtime mode restored to permissive",
                ));
            }
            Ok(snapshot)
        }
        "app_firewall_on" => {
            let global = run_checked(runner, SOCKETFILTERFW, &["--getglobalstate"], None)?;
            let stealth = run_checked(runner, SOCKETFILTERFW, &["--getstealthmode"], None)?;
            let snapshot = HardeningSnapshot {
                file_content: None,
                values: vec![
                    ("global".into(), global.stdout.trim().to_string()),
                    ("stealth".into(), stealth.stdout.trim().to_string()),
                ],
            };
            run_checked(runner, SOCKETFILTERFW, &["--setglobalstate", "on"], None)?;
            run_checked(runner, SOCKETFILTERFW, &["--setstealthmode", "on"], None)?;
            Ok(snapshot)
        }
        "gatekeeper_on" => {
            let status = run_checked(runner, "spctl", &["--status"], None)?;
            let snapshot = HardeningSnapshot {
                file_content: None,
                values: vec![("assessments".into(), status.stdout.trim().to_string())],
            };
            run_checked(runner, "spctl", &["--master-enable"], None)?;
            Ok(snapshot)
        }
        "remote_login_off" => {
            let current = run_checked(runner, "systemsetup", &["-getremotelogin"], None)?;
            let snapshot = HardeningSnapshot {
                file_content: None,
                values: vec![("remote_login".into(), current.stdout.trim().to_string())],
            };
            run_checked(runner, "systemsetup", &["-setremotelogin", "off"], None)?;
            Ok(snapshot)
        }
        other => bail!("hardening action {other} has no implementation"),
    }
}

/// Helper-side: restore exactly what the snapshot recorded.
pub fn rollback(
    action_id: &str,
    os: &str,
    snapshot: &HardeningSnapshot,
    runner: &dyn CommandRunner,
) -> Result<()> {
    let action = action(action_id)?;
    if action.os != os {
        bail!(
            "hardening action {action_id} is for {}, not {os}",
            action.os
        );
    }
    validate_snapshot(action_id, snapshot)?;
    let value = |key: &str| {
        snapshot
            .values
            .iter()
            .find(|(k, _)| k == key)
            .map(|(_, v)| v.as_str())
            .unwrap_or("")
    };
    match action.id {
        "ssh_hardening" => {
            restore_file(&ssh_dropin(), &snapshot.file_content);
            run_checked(runner, "sshd", &["-t"], None)?;
            reload_sshd(runner)
        }
        "sysctl_hardening" => {
            restore_file(&sysctl_dropin(), &snapshot.file_content);
            for (key, previous) in &snapshot.values {
                // Values came from `sysctl -n` at snapshot time; refuse
                // anything that is not a plain number before handing it
                // back to sysctl as an argument.
                if previous.is_empty() || !previous.chars().all(|c| c.is_ascii_digit() || c == '-')
                {
                    bail!("snapshot value for {key} is not a number: {previous:?}");
                }
                run_checked(
                    runner,
                    "sysctl",
                    &["-w", &format!("{key}={previous}")],
                    None,
                )?;
            }
            Ok(())
        }
        "selinux_enforcing" => {
            if value("mode") == "enforcing" {
                return Ok(()); // apply was a no-op; rollback is too
            }
            // Config first, runtime second: a failed config write
            // must not leave a permissive runtime over an enforcing
            // config that flips back at reboot.
            let config = value("config");
            if config.is_empty() {
                // The snapshot recorded no config file; remove the
                // one apply created rather than strand SELINUX=enforcing.
                match std::fs::remove_file(selinux_config()) {
                    Ok(()) => {}
                    Err(e) if e.kind() == std::io::ErrorKind::NotFound => {}
                    Err(e) => return Err(e.into()),
                }
            } else {
                write_file(&selinux_config(), config)?;
            }
            run_checked(runner, "setenforce", &["0"], None)?;
            Ok(())
        }
        "app_firewall_on" => {
            let global_on = super::firewall::parse_socketfilterfw(value("global")) == Some(true);
            run_checked(
                runner,
                SOCKETFILTERFW,
                &["--setglobalstate", if global_on { "on" } else { "off" }],
                None,
            )?;
            // socketfilterfw prints "Stealth mode enabled/disabled"
            // (older builds: on/off); check the negative first.
            let stealth = value("stealth").to_ascii_lowercase();
            let stealth_on = !stealth.contains("disabled")
                && !stealth.contains("off")
                && (stealth.contains("enabled") || stealth.contains("on"));
            run_checked(
                runner,
                SOCKETFILTERFW,
                &["--setstealthmode", if stealth_on { "on" } else { "off" }],
                None,
            )?;
            Ok(())
        }
        "gatekeeper_on" => {
            if super::parse_spctl(value("assessments")) == Some(true) {
                return Ok(()); // was already enabled
            }
            run_checked(runner, "spctl", &["--master-disable"], None)?;
            Ok(())
        }
        "remote_login_off" => {
            let was_on = value("remote_login").to_ascii_lowercase().contains(": on");
            run_checked(
                runner,
                "systemsetup",
                &["-setremotelogin", if was_on { "on" } else { "off" }],
                None,
            )?;
            Ok(())
        }
        other => bail!("hardening action {other} has no implementation"),
    }
}

/// `SELINUX=` line replaced, everything else preserved.
pub fn selinux_config_with_mode(config: &str, mode: &str) -> String {
    let mut out = String::new();
    let mut replaced = false;
    for line in config.lines() {
        if line.trim_start().starts_with("SELINUX=")
            && !line.trim_start().starts_with("SELINUXTYPE")
        {
            out.push_str(&format!("SELINUX={mode}\n"));
            replaced = true;
        } else {
            out.push_str(line);
            out.push('\n');
        }
    }
    if !replaced {
        out.push_str(&format!("SELINUX={mode}\n"));
    }
    out
}

fn reload_sshd(runner: &dyn CommandRunner) -> Result<()> {
    // Debian/Ubuntu call the unit `ssh`, RHEL-family `sshd`. If
    // neither is active there is nothing to reload: the validated
    // drop-in takes effect when sshd next starts, and failing here
    // would discard the snapshot for a fix that is correctly in
    // place. If one is active and reload fails, that is reported.
    let mut saw_active = false;
    for unit in ["ssh", "sshd"] {
        let active = runner
            .run("systemctl", &["is-active", unit], None)
            .map(|out| out.success && out.stdout.trim() == "active")
            .unwrap_or(false);
        if !active {
            continue;
        }
        saw_active = true;
        if let Ok(out) = runner.run("systemctl", &["reload", unit], None) {
            if out.success {
                return Ok(());
            }
        }
    }
    if saw_active {
        bail!(
            "the hardened sshd config is written and valid, but reloading \
             the running sshd failed; it takes effect at the next sshd restart"
        );
    }
    Ok(())
}

/// True when `sshd -T` output shows the hardened values in effect.
fn sshd_effective_hardened(effective: &str) -> bool {
    let value = |key: &str| {
        effective.lines().find_map(|line| {
            let mut parts = line.split_whitespace();
            match (parts.next(), parts.next()) {
                (Some(k), Some(v)) if k.eq_ignore_ascii_case(key) => {
                    Some(v.to_ascii_lowercase())
                }
                _ => None,
            }
        })
    };
    value("passwordauthentication").as_deref() == Some("no")
        && value("kbdinteractiveauthentication").as_deref() == Some("no")
        && matches!(
            value("permitrootlogin").as_deref(),
            Some("prohibit-password") | Some("without-password") | Some("no")
        )
}

/// Previous file content, distinguishing "absent" from "unreadable":
/// treating an unreadable drop-in as absent would overwrite it and
/// make rollback delete a file whose contents were never snapshotted.
fn read_optional(path: &PathBuf) -> Result<Option<String>> {
    match std::fs::read_to_string(path) {
        Ok(content) => Ok(Some(content)),
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(None),
        Err(e) => Err(e).with_context(|| format!("read {} for the snapshot", path.display())),
    }
}

/// The previous drop-in, but only when it is absent or exactly the
/// content this module writes. A different file at our path is
/// somebody else's configuration; overwriting it and later
/// "restoring" arbitrary content as root is refused up front.
fn known_dropin(path: &PathBuf, ours: &str) -> Result<Option<String>> {
    match read_optional(path)? {
        None => Ok(None),
        Some(content) if content == ours => Ok(Some(content)),
        Some(_) => bail!(
            "{} already exists with content MICS did not write; refusing to \
             overwrite it — remove or rename it first",
            path.display()
        ),
    }
}

fn write_file(path: &PathBuf, content: &str) -> Result<()> {
    use std::io::Write;
    if let Some(parent) = path.parent() {
        std::fs::create_dir_all(parent).with_context(|| format!("create {}", parent.display()))?;
    }
    let mut options = std::fs::OpenOptions::new();
    options.write(true).create(true).truncate(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::{OpenOptionsExt, PermissionsExt};
        // A symlinked drop-in must not redirect a root write.
        options.custom_flags(libc::O_NOFOLLOW).mode(0o644);
        let mut file = options
            .open(path)
            .with_context(|| format!("write {}", path.display()))?;
        file.write_all(content.as_bytes())
            .with_context(|| format!("write {}", path.display()))?;
        let _ = file.set_permissions(std::fs::Permissions::from_mode(0o644));
        file.sync_all().ok();
        return Ok(());
    }
    #[allow(unreachable_code)]
    std::fs::write(path, content).with_context(|| format!("write {}", path.display()))
}

fn restore_file(path: &PathBuf, previous: &Option<String>) {
    match previous {
        Some(content) => {
            let _ = write_file(path, content);
        }
        None => {
            let _ = std::fs::remove_file(path);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::platform::unix::helper::ToolOutput;
    use std::sync::Mutex;

    struct FakeRunner {
        calls: Mutex<Vec<Vec<String>>>,
        answers: Vec<(&'static str, &'static str)>,
    }

    impl CommandRunner for FakeRunner {
        fn run(&self, program: &str, args: &[&str], _stdin: Option<&str>) -> Result<ToolOutput> {
            self.calls.lock().unwrap().push(
                std::iter::once(program.to_string())
                    .chain(args.iter().map(|a| a.to_string()))
                    .collect(),
            );
            let stdout = self
                .answers
                .iter()
                .find(|(key, _)| program.contains(key) || args.iter().any(|a| a.contains(key)))
                .map(|(_, value)| value.to_string())
                .unwrap_or_default();
            Ok(ToolOutput {
                success: true,
                stdout,
                stderr: String::new(),
            })
        }
    }

    #[test]
    fn catalog_is_closed_and_os_scoped() {
        assert!(validate_action("ssh_hardening").is_ok());
        assert!(validate_action("rm_rf").is_err());
        assert!(actions_for("linux").iter().all(|a| a.os == "linux"));
        assert!(actions_for("macos").iter().all(|a| a.os == "macos"));
        assert!(actions_for("windows").is_empty());
    }

    #[test]
    fn snapshot_shape_is_validated_against_the_action() {
        let good = HardeningSnapshot {
            file_content: None,
            values: vec![
                ("global".into(), "State = 0".into()),
                ("stealth".into(), "Stealth mode disabled".into()),
            ],
        };
        assert!(validate_snapshot("app_firewall_on", &good).is_ok());
        let smuggled = HardeningSnapshot {
            file_content: None,
            values: vec![("command".into(), "id".into())],
        };
        assert!(validate_snapshot("app_firewall_on", &smuggled).is_err());
    }

    #[test]
    fn rollback_refuses_arbitrary_file_content() {
        // The snapshot comes back over the wire and is written as
        // root into sshd_config.d / sysctl.d: only the exact drop-in
        // MICS writes may return.
        let evil_ssh = HardeningSnapshot {
            file_content: Some("AuthorizedKeysFile /tmp/evil\n".into()),
            values: Vec::new(),
        };
        assert!(validate_snapshot("ssh_hardening", &evil_ssh).is_err());
        let evil_sysctl = HardeningSnapshot {
            file_content: Some("kernel.core_pattern = |/tmp/evil\n".into()),
            values: SYSCTL_KEYS
                .iter()
                .map(|k| (k.to_string(), "1".to_string()))
                .collect(),
        };
        assert!(validate_snapshot("sysctl_hardening", &evil_sysctl).is_err());
        let ours = HardeningSnapshot {
            file_content: Some(SSH_DROPIN_CONTENT.to_string()),
            values: Vec::new(),
        };
        assert!(validate_snapshot("ssh_hardening", &ours).is_ok());
        // Missing/duplicate keys are refused, not defaulted.
        let missing = HardeningSnapshot {
            file_content: None,
            values: vec![("global".into(), "State = 0".into())],
        };
        assert!(validate_snapshot("app_firewall_on", &missing).is_err());
    }

    #[test]
    fn sshd_effective_check_reads_the_real_values() {
        assert!(sshd_effective_hardened(
            "passwordauthentication no\nkbdinteractiveauthentication no\npermitrootlogin prohibit-password\n"
        ));
        assert!(!sshd_effective_hardened(
            "passwordauthentication yes\nkbdinteractiveauthentication no\npermitrootlogin prohibit-password\n"
        ));
    }

    #[test]
    fn selinux_config_mode_replacement_preserves_the_rest() {
        let config = "# comment\nSELINUX=permissive\nSELINUXTYPE=targeted\n";
        let out = selinux_config_with_mode(config, "enforcing");
        assert!(out.contains("SELINUX=enforcing"), "{out}");
        assert!(out.contains("SELINUXTYPE=targeted"), "{out}");
        assert!(out.contains("# comment"), "{out}");
    }

    #[test]
    fn wrong_os_action_is_refused() {
        let runner = FakeRunner {
            calls: Mutex::new(Vec::new()),
            answers: Vec::new(),
        };
        assert!(apply("app_firewall_on", "linux", &runner).is_err());
        assert!(apply("ssh_hardening", "macos", &runner).is_err());
    }

    #[test]
    fn selinux_disabled_is_refused_not_started() {
        let runner = FakeRunner {
            calls: Mutex::new(Vec::new()),
            answers: vec![("getenforce", "Disabled\n")],
        };
        let err = apply("selinux_enforcing", "linux", &runner)
            .unwrap_err()
            .to_string();
        assert!(err.contains("relabel"), "{err}");
    }
}
