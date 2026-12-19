//! Real-time Process Guard (L3).
//!
//! v1 transport: a high-frequency process-diff loop over sysinfo (works
//! unelevated, zero kernel footprint) feeding a Sigma-like JSON rules engine.
//! ETW kernel sessions (ferrisetw) plug into the same rules engine when the
//! engine runs elevated — documented upgrade path in docs/DECISIONS.md.

#[cfg(windows)]
use anyhow::Context;
use anyhow::Result;
use serde::{Deserialize, Serialize};
use serde_json::json;
use std::collections::HashSet;
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex, OnceLock};
use std::time::Duration;
use sysinfo::{Pid, ProcessRefreshKind, ProcessesToUpdate, System};
use tokio::sync::broadcast;
use tracing::{error, info, warn};

pub mod canary;
#[cfg(windows)]
pub mod etw;
#[cfg(unix)]
#[path = "etw_unix.rs"]
pub mod etw;


// ---------- rules (Sigma-like JSON) ----------

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct GuardRule {
    pub id: String,
    pub name: String,
    pub severity: String, // high | critical
    #[serde(default)]
    pub parent_image: Option<String>,
    /// Parents this rule must NOT fire for, pipe-separated like the
    /// other image fields. A build tool spawning a helper from %TEMP%
    /// is a build, not staging: cargo runs `build-script-build.exe`
    /// and cmake runs `nuget.exe` exactly there (2026-12-19 incidents
    /// 177-180), and alerting on every build trains the user to
    /// dismiss the card that matters.
    #[serde(default)]
    pub parent_not_image: Option<String>,
    #[serde(default)]
    pub child_image: Option<String>,
    #[serde(default)]
    pub child_cmd_contains: Option<String>,
    #[serde(default)]
    pub child_path_contains: Option<String>,
    #[serde(default = "default_action")]
    pub action: String, // alert | kill
}

fn default_action() -> String {
    "alert".into()
}

pub fn rules_dir() -> PathBuf {
    for base in [
        std::env::current_exe().ok().and_then(|e| e.parent().map(|p| p.to_path_buf())),
        std::env::var("MICS_RULES_DIR").ok().map(PathBuf::from),
        std::env::current_dir().ok(),
    ]
    .into_iter()
    .flatten()
    {
        let p = base.join("rules").join("guard");
        if p.exists() {
            return p;
        }
    }
    PathBuf::from("rules/guard")
}

pub fn load_rules() -> Result<Vec<GuardRule>> {
    let mut rules = Vec::new();
    let dir = rules_dir();
    // The packaged layout ships `rules/` next to the binaries, but a dev or
    // partial copy may not have it. The starter pack is compiled into the
    // binary, so the guard is never left with zero rules.
    if let Ok(entries) = std::fs::read_dir(&dir) {
        for e in entries.flatten() {
            let path = e.path();
            if path.extension().map(|x| x == "json").unwrap_or(false)
                && let Ok(text) = std::fs::read_to_string(&path)
                && let Ok(parsed) = serde_json::from_str::<Vec<GuardRule>>(&text)
            {
                rules.extend(parsed.into_iter().filter_map(validate_rule));
            }
        }
    }
    if rules.is_empty() {
        match serde_json::from_str::<Vec<GuardRule>>(starter_rules_source()) {
            Ok(embedded) => {
                let _ = note_rules_source(
                    &format!("the built-in starter pack ({} not found)", dir.display()),
                    embedded.len(),
                );
                rules = embedded.into_iter().filter_map(validate_rule).collect();
            }
            Err(e) => tracing::warn!("guard: starter rules unreadable: {e}"),
        }
    } else {
        let _ = note_rules_source(&dir.display().to_string(), rules.len());
    }
    Ok(rules)
}

/// Where the last rules load came from, so a 30 s hot-reload does not repeat the
/// same line forever. Which directory (or the built-in pack) is in force is
/// evidence about the install: a shipped package is only complete when this says
/// the `rules\guard` folder next to the executable.
static RULES_SOURCE: std::sync::Mutex<Option<(String, usize)>> = std::sync::Mutex::new(None);

/// Logs the source once per change and reports whether this call was news.
pub(crate) fn note_rules_source(source: &str, count: usize) -> bool {
    let Ok(mut last) = RULES_SOURCE.lock() else {
        return false;
    };
    if last.as_ref().is_some_and(|(s, c)| s == source && *c == count) {
        return false;
    }
    tracing::info!("guard: {count} rule(s) from {source}");
    *last = Some((source.to_string(), count));
    true
}

/// A rule that can match everything is a kill switch, not a rule: a file
/// dropped into the rules folder (or a typo in one) with no matcher fields
/// matched every new process, and with action=kill killed them all. Rules
/// are therefore validated on load: id/name present, action and severity
/// known, at least one real matcher, every matcher specific, and a kill
/// rule needs two independent matchers (the starter pack's shape).
fn validate_rule(rule: GuardRule) -> Option<GuardRule> {
    let matchers: Vec<&str> = [
        rule.parent_image.as_deref(),
        rule.child_image.as_deref(),
        rule.child_cmd_contains.as_deref(),
        rule.child_path_contains.as_deref(),
    ]
    .into_iter()
    .flatten()
    .collect();
    let specific = |m: &str| {
        m.split('|').all(|alt| {
            let alt = alt.trim();
            alt.len() >= 2 && !alt.chars().all(|c| c == '*' || c == '?')
        })
    };
    let ok = !rule.id.trim().is_empty()
        && !rule.name.trim().is_empty()
        && matches!(rule.severity.as_str(), "high" | "critical")
        && matches!(rule.action.as_str(), "alert" | "kill")
        && !matchers.is_empty()
        && matchers.iter().all(|m| specific(m))
        && (rule.action != "kill" || matchers.len() >= 2);
    if !ok {
        warn!("guard: refusing invalid rule {:?}", rule.id);
        return None;
    }
    Some(rule)
}

pub fn starter_rules_source() -> &'static str {
    include_str!("../../rules/guard/starter.json")
}

// ---------- event bus ----------

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct GuardEvent {
    pub r#type: String, // process_suspicious | canary_triggered
    pub severity: String,
    pub rule_id: String,
    pub rule_name: String,
    pub pid: u32,
    pub process: String,
    pub parent: String,
    pub detail: String,
    pub at: i64,
}

static EVENT_TX: OnceLock<broadcast::Sender<GuardEvent>> = OnceLock::new();

fn event_tx() -> &'static broadcast::Sender<GuardEvent> {
    EVENT_TX.get_or_init(|| broadcast::channel(512).0)
}

/// Multiple consumers are supported (CLI prints, pipe forwards, tests).
pub fn subscribe_events() -> broadcast::Receiver<GuardEvent> {
    event_tx().subscribe()
}

/// Public emit for sibling modules (canary).
pub fn emit_public(ev: GuardEvent) {
    emit(ev);
}

fn emit(ev: GuardEvent) {
    // A send error only means nobody is listening (CLI mode / UI closed).
    let _ = event_tx().send(ev.clone());
    // Every guard event also lands in the correlator.
    if let Err(e) = crate::smart::correlator::record_event(&ev) {
        error!("correlator: {e:#}");
    }
}

// ---------- guard engine ----------

pub struct GuardState {
    running: AtomicBool,
}

static GUARD: OnceLock<GuardState> = OnceLock::new();

fn guard() -> &'static GuardState {
    GUARD.get_or_init(|| GuardState {
        running: AtomicBool::new(false),
    })
}

pub fn is_running() -> bool {
    guard().running.load(Ordering::SeqCst)
}

pub fn start_guard() {
    let g = guard();
    if g.running.swap(true, Ordering::SeqCst) {
        return; // already running
    }

    std::thread::spawn(move || {
        info!("Guard loop started");
        let mut sys = System::new();
        let rules = Arc::new(Mutex::new(load_rules().unwrap_or_default()));
        // Rule hot-reload: rescan the rules dir every 30 s.
        let rules_for_reload = rules.clone();
        std::thread::spawn(move || loop {
            std::thread::sleep(Duration::from_secs(30));
            match load_rules() {
                Ok(r) => *rules_for_reload.lock().unwrap() = r,
                Err(e) => warn!("rule reload: {e:#}"),
            }
        });

        // Canary watchers armed alongside the process loop.
        if let Err(e) = crate::guard::canary::arm_watchers() {
            error!("canary arm: {e:#}");
        }

        // Prefer instant ETW kernel events when elevated; the poll loop below
        // stays as the unelevated fallback (and still feeds canary checks).
        let etw_live = crate::guard::etw::start();

        let mut first = true;
        // The pid set of the previous pass. Local on purpose: a fresh start means a
        // fresh set, so nothing outside this thread needs to see it.
        let mut known: HashSet<u32> = HashSet::new();
        let mut ticks: u32 = 0;
        // Its own counter, because the watch has to run in both loops below —
        // including the ETW one, which never touches `ticks`.
        let mut watch_ticks: u32 = 0;
        loop {
            if !guard().running.load(Ordering::SeqCst) {
                info!("Guard loop stopped");
                break;
            }
            // The filtering layer's tamper watch (D-044), at the top so it runs in
            // both loops: our sublayer and filters are *persistent* objects in the
            // BFE, so noticing one deleted behind our back is a poll, and a
            // delete-and-re-add inside two of them is the blind spot D-044 writes
            // down. About every 30 s, and cheap when there is nothing to ask: an
            // unelevated engine with no helper gets "unknown" back at once and
            // never a false alarm.
            watch_ticks = watch_ticks.wrapping_add(1);
            if watch_ticks.is_multiple_of(15)
                && let Err(e) = crate::firewall::watch::poll()
            {
                warn!("WFP watch: {e:#}");
            }
            if etw_live && !first {
                // ETW delivers process events as they happen, so re-reading every
                // process once a second would burn CPU to learn nothing. Only the
                // canary check needs the tick.
                crate::guard::canary::check_touches();
                std::thread::sleep(Duration::from_secs(2));
                continue;
            }

            // Cheap pass: which pids exist, from one `EnumProcesses` call instead of
            // refreshing every process through sysinfo (that cost ~31 ms per tick,
            // measured — docs/TODO.md §0.1). The expensive reads (command line,
            // image path, parent) are then done only for the new pids.
            let pids = match crate::platform::pids::list_pids() {
                Ok(pids) => pids,
                Err(e) => {
                    // Enumeration failing is not a reason to stop watching: fall back
                    // to the sysinfo snapshot for this tick.
                    warn!("guard: process enumeration failed ({e:#}), falling back");
                    sys.refresh_processes_specifics(
                        ProcessesToUpdate::All,
                        true,
                        ProcessRefreshKind::nothing(),
                    );
                    sys.processes().keys().map(|pid| pid.as_u32()).collect()
                }
            };
            let mut current = HashSet::with_capacity(pids.len());
            let mut fresh_pids: Vec<Pid> = Vec::new();
            for pid_u32 in pids {
                current.insert(pid_u32);
                if first || !known.contains(&pid_u32) {
                    fresh_pids.push(Pid::from_u32(pid_u32));
                }
            }
            known = current;
            first = false;

            if !fresh_pids.is_empty() {
                sys.refresh_processes_specifics(
                    ProcessesToUpdate::Some(&fresh_pids),
                    false,
                    ProcessRefreshKind::everything(),
                );
                let snapshot = rules.lock().unwrap().clone();
                for pid in fresh_pids {
                    let Some(proc) = sys.process(pid) else {
                        continue;
                    };
                    let name = proc.name().to_string_lossy().to_lowercase();
                    let cmd = proc
                        .cmd()
                        .iter()
                        .map(|c| c.to_string_lossy())
                        .collect::<Vec<_>>()
                        .join(" ");
                    let parent = proc
                        .parent()
                        .and_then(|p: Pid| sys.process(p))
                        .map(|p| p.name().to_string_lossy().to_lowercase())
                        .unwrap_or_default();
                    let exe_path = proc
                        .exe()
                        .map(|p| p.to_string_lossy().to_lowercase())
                        .unwrap_or_default();
                    for rule in &snapshot {
                        if rule_matches(rule, &name, &parent, &cmd, &exe_path) {
                            let ev = GuardEvent {
                                r#type: "process_suspicious".into(),
                                severity: rule.severity.clone(),
                                rule_id: rule.id.clone(),
                                rule_name: rule.name.clone(),
                                pid: pid.as_u32(),
                                process: name.clone(),
                                parent: parent.clone(),
                                detail: format!("cmd: {cmd}"),
                                at: chrono::Utc::now().timestamp(),
                            };
                            emit(ev);
                            if rule.action == "kill"
                                && let Err(e) = kill_tree(pid.as_u32()) {
                                    warn!("responder kill_tree({}): {e:#}", pid.as_u32());
                                }
                        }
                    }
                }
            }
            crate::guard::canary::check_touches();
            // `ProcessesToUpdate::Some` only ever *adds* to sysinfo's map, so entries
            // for exited processes would pile up. Pruning costs one full snapshot and
            // happens rarely (about every 30 minutes at a 2 s tick).
            ticks = ticks.wrapping_add(1);
            if ticks.is_multiple_of(900) {
                sys.refresh_processes_specifics(
                    ProcessesToUpdate::All,
                    true,
                    ProcessRefreshKind::nothing(),
                );
            }
            std::thread::sleep(Duration::from_millis(2000));
        }
    });
}

pub fn stop_guard() {
    guard().running.store(false, Ordering::SeqCst);
}

/// Field values may be pipe-separated alternates: "a.exe|b.exe".
fn field_matches(want: &str, got: &str) -> bool {
    want.to_lowercase()
        .split('|')
        .map(|w| w.trim())
        .filter(|w| !w.is_empty())
        .any(|w| got.contains(w))
}

fn rule_matches(
    rule: &GuardRule,
    child: &str,
    parent: &str,
    cmd: &str,
    exe_path: &str,
) -> bool {
    if let Some(want) = &rule.child_image
        && !field_matches(want, child) {
            return false;
        }
    if let Some(want) = &rule.parent_image
        && !field_matches(want, parent) {
            return false;
        }
    if let Some(exempt) = &rule.parent_not_image
        && field_matches(exempt, parent) {
            return false;
        }
    if let Some(want) = &rule.child_cmd_contains
        && !cmd.to_lowercase().contains(&want.to_lowercase()) {
            return false;
        }
    if let Some(want) = &rule.child_path_contains
        && !exe_path.contains(&want.to_lowercase()) {
            return false;
        }
    true
}

/// How long `taskkill` may take. It is local and fast; a stalled one must not
/// hold the responder that is trying to stop a suspicious process.
#[cfg(windows)]
const TASKKILL_TIMEOUT: std::time::Duration = std::time::Duration::from_secs(15);

/// Optional tree-kill responder (usermode): taskkill /T /F on Windows,
/// SIGKILL to the process group on unix (see below).
#[cfg(windows)]
pub fn kill_tree(pid: u32) -> Result<()> {
    let out = taskkill_call(pid)
        .run()
        .context("launch taskkill")?;
    if !out.success {
        anyhow::bail!("taskkill failed: {}", out.text.trim());
    }
    Ok(())
}

/// The unix responder: SIGKILL the process group when the target
/// leads one (the usual shape of a spawned tree), else the process
/// itself. Children that escaped the group survive — stated, not
/// hidden: there is no cgroup to kill by without the helper.
#[cfg(unix)]
pub fn kill_tree(pid: u32) -> Result<()> {
    if pid == 0 {
        anyhow::bail!("refusing to kill pid 0");
    }
    // SAFETY: kill with a negative pid targets the process group;
    // ESRCH simply means it does not lead one.
    let group = unsafe { libc::kill(-(pid as libc::pid_t), libc::SIGKILL) };
    if group == 0 {
        return Ok(());
    }
    let single = unsafe { libc::kill(pid as libc::pid_t, libc::SIGKILL) };
    if single == 0 {
        return Ok(());
    }
    anyhow::bail!(
        "kill {pid} failed: {}",
        std::io::Error::last_os_error()
    )
}

/// The `taskkill` call for one process tree, with its deadline.
#[cfg(windows)]
pub(crate) fn taskkill_call(pid: u32) -> crate::platform::process::ToolCall {
    crate::platform::process::ToolCall::new(
        "taskkill (guard: kill process tree)",
        "taskkill",
        TASKKILL_TIMEOUT,
    )
    .arg("/PID")
    .arg(pid.to_string())
    .args(["/T", "/F"])
}

/// What the process-start path does with the IOC hash list, as a fact the
/// surface can report instead of a comment: it does **not** check the image
/// hash at start — hashing every process creation was judged too hot — so the
/// scan job owns that dimension (D-027). Kept as one named fact so
/// `guard.status`, `PROTECTION-MATRIX.md` §4.1 and the code cannot drift apart.
pub(crate) fn ioc_hash_coverage() -> serde_json::Value {
    json!({
        "hash_checked_at_process_start": false,
        "reason": "hashing every process image at start was judged too hot; the scan job checks file hashes (D-027)",
    })
}

/// JSON status for the UI.
pub fn status_json() -> serde_json::Value {
    json!({
        "running": is_running(),
        // True = instant kernel events; false = 2 s poll fallback (unelevated).
        "etw_active": etw::is_active(),
        "rules": load_rules().unwrap_or_default(),
        // What the decoys cover, and whether a read-only open would be seen on
        // this volume at all (measured, never assumed).
        "canaries": canary::status_json(),
        // What the process-start path does with the IOC hash list, so the
        // surface never implies hash coverage it does not have.
        "ioc": ioc_hash_coverage(),
    })
}

#[cfg(test)]
mod rule_validation_tests {
    use super::*;

    fn rule(action: &str) -> GuardRule {
        GuardRule {
            id: "T-1".into(),
            name: "test".into(),
            severity: "high".into(),
            parent_image: None,
            parent_not_image: None,
            child_image: None,
            child_cmd_contains: None,
            child_path_contains: None,
            action: action.into(),
        }
    }

    #[test]
    fn a_match_everything_kill_rule_is_refused() {
        assert!(validate_rule(rule("kill")).is_none());
        assert!(validate_rule(rule("alert")).is_none());
    }

    #[test]
    fn kill_needs_two_matchers_alert_needs_one() {
        let mut one = rule("kill");
        one.child_image = Some("cmd.exe".into());
        assert!(validate_rule(one.clone()).is_none());
        one.child_cmd_contains = Some("\\temp\\".into());
        assert!(validate_rule(one).is_some());
        let mut alert = rule("alert");
        alert.child_path_contains = Some("\\temp\\".into());
        assert!(validate_rule(alert).is_some());
    }

    #[test]
    fn a_build_tool_parent_is_exempt_from_the_temp_rule() {
        // GR-006's shape: any executable from %TEMP%, except the ones a
        // build tool spawns there on purpose.
        let mut r = rule("alert");
        r.child_path_contains = Some("\\temp\\".into());
        r.parent_not_image =
            Some("cargo.exe|rustc.exe|cmake.exe|msbuild.exe|dotnet.exe".into());
        assert!(rule_matches(
            &r,
            "build-script-build.exe",
            "explorer.exe",
            "",
            r"c:\users\x\appdata\local\temp\build-script-build.exe"
        ));
        assert!(!rule_matches(
            &r,
            "build-script-build.exe",
            "cargo.exe",
            "",
            r"c:\users\x\appdata\local\temp\build-script-build.exe"
        ));
        assert!(!rule_matches(
            &r,
            "nuget.exe",
            "cmake.exe",
            "",
            r"c:\users\x\appdata\local\temp\nuget.exe"
        ));
        // Outside %TEMP% the rule never fires, exempt parent or not.
        assert!(!rule_matches(
            &r,
            "build-script-build.exe",
            "explorer.exe",
            "",
            r"c:\tools\build-script-build.exe"
        ));
    }

    #[test]
    fn wildcard_and_unknown_values_are_refused() {
        let mut r = rule("alert");
        r.child_image = Some("*".into());
        assert!(validate_rule(r.clone()).is_none());
        r.child_image = Some("cmd.exe".into());
        r.action = "destroy".into();
        assert!(validate_rule(r).is_none());
    }
}
