//! Process Guard poll wiring for macOS/Linux (L3).
//!
//! Windows feeds the guard from ETW when elevated and a sysinfo poll
//! otherwise. Unix has no ETW; the portable half — diff the process
//! table, match new processes against Sigma-like JSON rules, emit
//! events, optionally kill the tree — is what lives here, wired to
//! [`super::process_snapshot`]. The rule shape and validation mirror
//! `crate::guard` exactly, so one rules folder serves every OS; the
//! starter pack below is the unix spelling of the same ideas (shells
//! spawned by document readers, download-and-execute one-liners,
//! miners, reverse shells).
//!
//! Honest limits of polling, stated rather than implied:
//!
//! * A process that starts and exits inside one poll interval (2 s by
//!   default, same as Windows) is never seen. ETW-grade visibility on
//!   Linux needs eBPF/audit and on macOS an EndpointSecurity system
//!   extension — both are separate, signed/entitled components, not a
//!   flag in this module.
//! * Identity is `(pid, start_time)`: pid reuse inside one interval
//!   with the same start second can alias, which is why `start_time`
//!   is part of [`super::ProcessInfo`] at all.
//! * Unelevated, other users' command lines may be unreadable
//!   (macOS especially); those rows match on name/path only, and the
//!   event detail says the command line was empty rather than
//!   inventing one.
//! * Kill is `SIGTERM` to the tree (children first) via the `kill`
//!   tool with fixed argv; a process that ignores TERM is reported,
//!   not silently SIGKILLed — escalation is a policy decision for the
//!   caller, and [`terminate_tree`] takes the signal as a parameter so
//!   that decision is explicit.

use anyhow::{Result, bail};
use serde::{Deserialize, Serialize};
use std::collections::{HashMap, HashSet};
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::Duration;

use super::ProcessInfo;
use super::helper::CommandRunner;

/// One guard rule — same JSON shape as the Windows starter pack.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct GuardRule {
    pub id: String,
    pub name: String,
    pub severity: String, // high | critical
    #[serde(default)]
    pub parent_image: Option<String>,
    /// Parents this rule must NOT fire for (Windows parity: a build
    /// tool spawning a helper from a temp dir is a build, not staging).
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

/// A rule that can match everything is a kill switch, not a rule (the
/// Windows guard learned this the hard way): id/name present, action
/// and severity known, at least one real matcher, every matcher
/// specific, and a kill rule needs two independent matchers.
pub fn validate_rule(rule: GuardRule) -> Option<GuardRule> {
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
        tracing::warn!("guard: refusing invalid unix rule {:?}", rule.id);
        return None;
    }
    Some(rule)
}

/// Parses a rules document (JSON array), dropping invalid rules.
pub fn parse_rules(text: &str) -> Result<Vec<GuardRule>> {
    let parsed: Vec<GuardRule> = serde_json::from_str(text)?;
    Ok(parsed.into_iter().filter_map(validate_rule).collect())
}

/// The unix starter pack, compiled in so the guard is never left with
/// zero rules when the packaged `rules/` folder is missing. Alert-only:
/// killing on a heuristic the user never reviewed is how a guard
/// becomes the incident.
pub fn starter_rules() -> Vec<GuardRule> {
    parse_rules(STARTER_RULES_JSON).unwrap_or_default()
}

const STARTER_RULES_JSON: &str = r#"[
  {"id":"UX-001","name":"Shell spawned by a document reader or browser","severity":"critical",
   "parent_image":"evince|okular|preview|acrobat|firefox|chrome|chromium|safari",
   "child_image":"sh|bash|zsh|dash","action":"alert"},
  {"id":"UX-002","name":"Shell running a download one-liner","severity":"critical",
   "child_image":"sh|bash|zsh|dash","child_cmd_contains":"curl|wget","action":"alert"},
  {"id":"UX-003","name":"Interpreter running from a temp directory","severity":"high",
   "child_image":"python|python3|perl|ruby|node","child_path_contains":"/tmp/|/var/tmp/|/dev/shm/","action":"alert"},
  {"id":"UX-004","name":"Known miner binary name","severity":"high",
   "child_image":"xmrig|minerd|cpuminer|ethminer","action":"alert"},
  {"id":"UX-005","name":"Netcat listener or reverse shell","severity":"critical",
   "child_image":"nc|ncat|netcat|socat","child_cmd_contains":"-l|-e|/bin/sh|/bin/bash","action":"alert"},
  {"id":"UX-006","name":"Base64 decode piped to execution","severity":"high",
   "child_cmd_contains":"base64 -d|base64 --decode|openssl enc -d","action":"alert"}
]"#;

/// One guard hit, shaped like the Windows `GuardEvent` so the
/// correlator/UI consume both without a translation layer.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct GuardPollEvent {
    pub r#type: String, // always "process_suspicious" here
    pub severity: String,
    pub rule_id: String,
    pub rule_name: String,
    pub pid: u32,
    pub process: String,
    pub parent: String,
    pub detail: String,
    /// True when the rule action is `kill`; the caller decides whether
    /// to call [`terminate_tree`] (the poller itself never kills, so
    /// tests and dry-runs share the exact matching path).
    pub kill_requested: bool,
    pub at: i64,
}

/// Field values may be pipe-separated alternates: `"sh|bash"`. Matching
/// is case-insensitive substring, same as Windows.
fn field_matches(want: &str, got: &str) -> bool {
    want.to_lowercase()
        .split('|')
        .map(|w| w.trim())
        .filter(|w| !w.is_empty())
        .any(|w| got.contains(w))
}

fn rule_matches(rule: &GuardRule, child: &str, parent: &str, cmd: &str, exe_path: &str) -> bool {
    if let Some(want) = &rule.child_image {
        if !field_matches(want, child) {
            return false;
        }
    }
    if let Some(want) = &rule.parent_image {
        if !field_matches(want, parent) {
            return false;
        }
    }
    if let Some(exempt) = &rule.parent_not_image {
        if field_matches(exempt, parent) {
            return false;
        }
    }
    if let Some(want) = &rule.child_cmd_contains {
        if !field_matches(want, &cmd.to_lowercase()) {
            return false;
        }
    }
    if let Some(want) = &rule.child_path_contains {
        if !field_matches(want, exe_path) {
            return false;
        }
    }
    true
}

/// The diffing poller. Feed it snapshots; it returns events for
/// processes that were not in the previous snapshot.
///
/// The first snapshot is evaluated in full (Windows parity): a
/// suspicious process already running when the guard starts is exactly
/// what the user turned the guard on to learn about.
#[derive(Default)]
pub struct GuardPoller {
    known: HashSet<(u32, u64)>,
    started: bool,
}

impl GuardPoller {
    pub fn new() -> Self {
        Self::default()
    }

    pub fn poll(
        &mut self,
        snapshot: &[ProcessInfo],
        rules: &[GuardRule],
        now: i64,
    ) -> Vec<GuardPollEvent> {
        let by_pid: HashMap<u32, &ProcessInfo> = snapshot.iter().map(|p| (p.pid, p)).collect();
        let mut events = Vec::new();
        let mut current = HashSet::with_capacity(snapshot.len());
        for proc in snapshot {
            let identity = (proc.pid, proc.start_time);
            current.insert(identity);
            if self.started && self.known.contains(&identity) {
                continue;
            }
            let name = proc.name.to_lowercase();
            let cmd = proc.cmd.join(" ");
            let parent = proc
                .parent_pid
                .and_then(|pid| by_pid.get(&pid))
                .map(|p| p.name.to_lowercase())
                .unwrap_or_default();
            let exe_path = proc.exe.to_lowercase();
            for rule in rules {
                if rule_matches(rule, &name, &parent, &cmd, &exe_path) {
                    events.push(GuardPollEvent {
                        r#type: "process_suspicious".into(),
                        severity: rule.severity.clone(),
                        rule_id: rule.id.clone(),
                        rule_name: rule.name.clone(),
                        pid: proc.pid,
                        process: name.clone(),
                        parent: parent.clone(),
                        detail: if cmd.is_empty() {
                            "cmd: (unreadable unelevated)".into()
                        } else {
                            format!("cmd: {cmd}")
                        },
                        kill_requested: rule.action == "kill",
                        at: now,
                    });
                }
            }
        }
        self.known = current;
        self.started = true;
        events
    }
}

/// The pids of a process tree, children before parents, from one
/// snapshot. Pure, so the kill set is testable without killing
/// anything. Refuses pid 0/1 and the caller's own pid: a guard that
/// can be talked into killing init or itself is a vulnerability.
pub fn tree_pids(snapshot: &[ProcessInfo], root: u32) -> Result<Vec<u32>> {
    if root <= 1 {
        bail!("refusing to terminate pid {root}");
    }
    if root == std::process::id() {
        bail!("refusing to terminate the engine itself (pid {root})");
    }
    let mut children: HashMap<u32, Vec<u32>> = HashMap::new();
    for proc in snapshot {
        if let Some(parent) = proc.parent_pid {
            children.entry(parent).or_default().push(proc.pid);
        }
    }
    let mut order = Vec::new();
    let mut stack = vec![root];
    let mut seen = HashSet::new();
    while let Some(pid) = stack.pop() {
        if !seen.insert(pid) {
            continue;
        }
        order.push(pid);
        if let Some(kids) = children.get(&pid) {
            stack.extend(kids.iter().copied());
        }
    }
    // The tree must not contain init or the engine itself (killing
    // an ancestor of the engine would otherwise take the guard down
    // with the target).
    if order.iter().any(|pid| *pid <= 1 || *pid == std::process::id()) {
        bail!("refusing to terminate a tree containing init or the engine itself");
    }
    order.reverse(); // children first
    Ok(order)
}

/// Signals a whole tree (`TERM` by default; `KILL` only when the
/// caller explicitly escalates). One `kill` invocation per pid with
/// fixed argv — never a shell, never a process-group guess.
pub fn terminate_tree(
    runner: &dyn CommandRunner,
    snapshot: &[ProcessInfo],
    root: u32,
    signal: &str,
) -> Result<Vec<u32>> {
    if !matches!(signal, "TERM" | "KILL" | "INT" | "HUP") {
        bail!("unsupported signal {signal:?} (TERM, KILL, INT or HUP)");
    }
    let pids = tree_pids(snapshot, root)?;
    let flag = format!("-{signal}");
    for pid in &pids {
        let out = runner.run("kill", &[&flag, &pid.to_string()], None)?;
        if !out.success {
            // Already-exited is the common case in a tree; permission
            // is the one the user must hear about.
            let stderr = out.stderr.to_lowercase();
            if stderr.contains("not permitted") || stderr.contains("permission") {
                bail!(
                    "kill -{signal} {pid} was refused ({}); the process belongs \
                     to another user and the guard runs unelevated",
                    out.stderr.trim()
                );
            }
            tracing::warn!("kill -{signal} {pid}: {}", out.stderr.trim());
        }
    }
    Ok(pids)
}

/// The poll loop, generic over its inputs so the wiring is testable
/// without a live process table. Production wiring passes
/// [`super::process_snapshot`], the loaded rules, and an emit closure
/// that forwards to the guard event bus / correlator.
pub fn run_poll_loop(
    mut snapshot_fn: impl FnMut() -> Vec<ProcessInfo>,
    mut rules_fn: impl FnMut() -> Vec<GuardRule>,
    mut emit_fn: impl FnMut(GuardPollEvent),
    interval: Duration,
    stop: Arc<AtomicBool>,
) {
    let mut poller = GuardPoller::new();
    while !stop.load(Ordering::SeqCst) {
        let snapshot = snapshot_fn();
        let rules = rules_fn();
        let now = chrono::Utc::now().timestamp();
        for event in poller.poll(&snapshot, &rules, now) {
            emit_fn(event);
        }
        // Sleep in slices so stop is honoured promptly.
        let mut slept = Duration::ZERO;
        while slept < interval && !stop.load(Ordering::SeqCst) {
            let slice = Duration::from_millis(100).min(interval - slept);
            std::thread::sleep(slice);
            slept += slice;
        }
    }
}

/// Production entry: poll the real process table with the starter pack
/// (plus any rules the caller loaded) until `stop` is set. Spawning
/// the thread and forwarding events to the dispatcher/correlator is
/// the caller's wiring; this function is the loop body.
pub fn run_guard_poll(
    extra_rules: Vec<GuardRule>,
    mut emit_fn: impl FnMut(GuardPollEvent),
    stop: Arc<AtomicBool>,
) {
    let mut rules = starter_rules();
    rules.extend(extra_rules);
    run_poll_loop(
        super::process_snapshot,
        move || rules.clone(),
        move |event| emit_fn(event),
        Duration::from_secs(2),
        stop,
    );
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::platform::unix::helper::ToolOutput;
    use std::sync::Mutex;

    fn proc(pid: u32, parent: Option<u32>, name: &str, exe: &str, cmd: &[&str]) -> ProcessInfo {
        ProcessInfo {
            pid,
            parent_pid: parent,
            name: name.into(),
            exe: exe.into(),
            cmd: cmd.iter().map(|c| c.to_string()).collect(),
            memory_bytes: 0,
            cpu_percent: 0.0,
            start_time: 1_700_000_000 + pid as u64,
        }
    }

    #[test]
    fn starter_pack_is_valid_and_alert_only() {
        let rules = starter_rules();
        assert_eq!(rules.len(), 6);
        assert!(rules.iter().all(|r| r.action == "alert"));
    }

    #[test]
    fn match_everything_and_single_matcher_kill_are_refused() {
        let base = GuardRule {
            id: "T-1".into(),
            name: "test".into(),
            severity: "high".into(),
            parent_image: None,
            parent_not_image: None,
            child_image: None,
            child_cmd_contains: None,
            child_path_contains: None,
            action: "kill".into(),
        };
        assert!(validate_rule(base.clone()).is_none());
        let mut one = base.clone();
        one.child_image = Some("sh".into());
        assert!(validate_rule(one).is_none(), "kill needs two matchers");
        let mut two = base;
        two.child_image = Some("sh".into());
        two.child_path_contains = Some("/tmp/".into());
        assert!(validate_rule(two).is_some());
    }

    #[test]
    fn poll_diffs_and_matches_parent_child() {
        let rules = starter_rules();
        let mut poller = GuardPoller::new();
        let snapshot = vec![
            proc(100, None, "firefox", "/usr/bin/firefox", &["firefox"]),
            proc(101, Some(100), "bash", "/bin/bash", &["bash", "-c", "id"]),
        ];
        let events = poller.poll(&snapshot, &rules, 42);
        assert_eq!(events.len(), 1, "{events:?}");
        assert_eq!(events[0].rule_id, "UX-001");
        assert_eq!(events[0].parent, "firefox");
        assert!(!events[0].kill_requested);
        // Second poll over the same table: nothing new, no re-alert.
        assert!(poller.poll(&snapshot, &rules, 44).is_empty());
        // A new miner appears: alerted once.
        let mut snapshot2 = snapshot.clone();
        snapshot2.push(proc(102, Some(1), "xmrig", "/tmp/xmrig", &["xmrig"]));
        let events = poller.poll(&snapshot2, &rules, 46);
        assert_eq!(events.len(), 1);
        assert_eq!(events[0].rule_id, "UX-004");
    }

    #[test]
    fn pid_reuse_with_new_start_time_is_a_new_process() {
        let rules = starter_rules();
        let mut poller = GuardPoller::new();
        let first = vec![proc(200, None, "xmrig", "/tmp/xmrig", &["xmrig"])];
        assert_eq!(poller.poll(&first, &rules, 1).len(), 1);
        let mut reused = first.clone();
        reused[0].start_time += 3600;
        assert_eq!(poller.poll(&reused, &rules, 2).len(), 1);
    }

    #[test]
    fn tree_order_and_refusals() {
        let snapshot = vec![
            proc(10, None, "parent", "/bin/parent", &[]),
            proc(11, Some(10), "child", "/bin/child", &[]),
            proc(12, Some(11), "grandchild", "/bin/grandchild", &[]),
            proc(99, None, "unrelated", "/bin/unrelated", &[]),
        ];
        assert_eq!(tree_pids(&snapshot, 10).unwrap(), vec![12, 11, 10]);
        assert!(tree_pids(&snapshot, 1).is_err());
        assert!(tree_pids(&snapshot, std::process::id()).is_err());
    }

    struct RecordingRunner(Mutex<Vec<Vec<String>>>);
    impl CommandRunner for RecordingRunner {
        fn run(&self, program: &str, args: &[&str], _stdin: Option<&str>) -> Result<ToolOutput> {
            self.0.lock().unwrap().push(
                std::iter::once(program.to_string())
                    .chain(args.iter().map(|a| a.to_string()))
                    .collect(),
            );
            Ok(ToolOutput {
                success: true,
                stdout: String::new(),
                stderr: String::new(),
            })
        }
    }

    #[test]
    fn terminate_signals_children_first_with_fixed_argv() {
        let snapshot = vec![
            proc(10, None, "parent", "/bin/parent", &[]),
            proc(11, Some(10), "child", "/bin/child", &[]),
        ];
        let runner = RecordingRunner(Mutex::new(Vec::new()));
        let pids = terminate_tree(&runner, &snapshot, 10, "TERM").unwrap();
        assert_eq!(pids, vec![11, 10]);
        let calls = runner.0.lock().unwrap();
        assert_eq!(calls[0], vec!["kill", "-TERM", "11"]);
        assert_eq!(calls[1], vec!["kill", "-TERM", "10"]);
        assert!(terminate_tree(&runner, &snapshot, 10, "USR1").is_err());
    }
}
