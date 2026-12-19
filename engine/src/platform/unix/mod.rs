//! macOS / Linux platform backend (`PlatformCollectors` for `cfg(unix)`).
//!
//! What is real here, and what is honestly not:
//!
//! * **Real, read-only collectors** — processes and interface counters via
//!   `sysinfo` (plus `/sys/class/net` on Linux), connections from
//!   `/proc/net/{tcp,tcp6,udp,udp6}` with socket-inode → pid mapping on
//!   Linux and from `lsof` on macOS, hosts-file audit, admin-group audit,
//!   autostart/LaunchAgent inventory, crontab/LaunchDaemon/systemd
//!   inventory, and software inventory from `dpkg-query` / `rpm` /
//!   `/Applications`.
//! * **Detection only** — firewall state (see [`firewall`]), Gatekeeper/SIP
//!   on macOS, SELinux/AppArmor/ClamAV presence on Linux, SSH remote-access
//!   posture, Samba minimum protocol. A state that needs root to read is
//!   reported `Unknown`, never guessed.
//! * **Enforcement via the privileged helper** — [`helper`] is the closed
//!   op set (mirroring the Windows `MICSHelper` contract) behind a root
//!   daemon: systemd + polkit on Linux, an SMAppService LaunchDaemon on
//!   macOS (units/plists in `packaging/`, mirrored by [`service`]).
//!   [`firewall`] owns the `inet mics` nftables table /
//!   `com.kullworks.mics` pf anchor, [`hosts`] the marked `/etc/hosts`
//!   section, [`hardening`] the reversible one-click fixes, and
//!   [`guard_poll`] the process-guard poll loop. Until the daemon is
//!   installed and wired to a binary subcommand, mutations fail naming
//!   that fact — never a silent no-op dressed as protection.
//! * **Notifications and tray are the UI's job on every platform.** The
//!   engine's toast path (`crate::notify`) is Windows-only; the Flutter app
//!   owns the tray (`tray_manager`) and the alert window, and
//!   `window_manager`/`tray_manager` both support macOS and Linux. The
//!   engine must not grow a second notification path per OS.
//!
//! Portability rule for this module: **no `std::os::unix` and no
//! `cfg(target_os = …)` branches.** OS differences are runtime matches on
//! `std::env::consts::OS` and on which tools/paths exist. That is what lets
//! the parsers and their unit tests compile and run on the Windows build
//! machine — a backend that is only type-checked the first time someone
//! builds on a Mac is a backend that does not compile on a Mac. The module
//! itself is only *linked* under `cfg(unix)` (see `platform::mod`).

pub mod firewall;
pub mod guard_poll;
pub mod hardening;
pub mod helper;
pub mod hosts;
pub mod service;

use std::collections::{HashMap, HashSet};
use std::path::{Path, PathBuf};
use std::process::Command;

use anyhow::{Context, Result, bail};
use async_trait::async_trait;
use serde::{Deserialize, Serialize};

use crate::platform::traits::{
    AuditFinding, FindingStatus, NetworkConnection, NetworkInterface, PlatformCollectors,
    ScheduledTaskEntry, Severity, SoftwareEntry, StartupEntry,
};

/// Who shows notifications and owns the tray icon. Stated as data so the
/// parity doc and any future dispatcher branch read the same answer.
pub const NOTIFICATION_OWNER: &str = "flutter-ui";
pub const TRAY_OWNER: &str = "flutter-ui (tray_manager)";

pub struct UnixCollectors;

/// One process, as `sysinfo` sees it. The trait has no process method (the
/// Windows guard reads processes through its own poller), so this is the
/// unix backend's public snapshot for the guard/dispatcher to adopt; it is
/// also what enriches connection rows with a name and image path.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ProcessInfo {
    pub pid: u32,
    pub parent_pid: Option<u32>,
    pub name: String,
    /// Image path, empty when the OS will not tell an unelevated reader
    /// (another user's process on macOS, a kernel thread on Linux).
    pub exe: String,
    pub cmd: Vec<String>,
    pub memory_bytes: u64,
    pub cpu_percent: f32,
    /// Process start time (unix seconds, 0 when the OS will not say).
    /// Part of process identity for the guard poll: `(pid, start_time)`
    /// survives pid reuse that a bare pid does not.
    #[serde(default)]
    pub start_time: u64,
}

/// Snapshot of every process `sysinfo` can see on this machine.
pub fn process_snapshot() -> Vec<ProcessInfo> {
    let mut sys = sysinfo::System::new();
    sys.refresh_processes(sysinfo::ProcessesToUpdate::All, true);
    let mut out: Vec<ProcessInfo> = sys
        .processes()
        .values()
        .map(|p| ProcessInfo {
            pid: p.pid().as_u32(),
            parent_pid: p.parent().map(|pid| pid.as_u32()),
            name: p.name().to_string_lossy().to_string(),
            exe: p
                .exe()
                .map(|e| e.to_string_lossy().to_string())
                .unwrap_or_default(),
            cmd: p
                .cmd()
                .iter()
                .map(|c| c.to_string_lossy().to_string())
                .collect(),
            memory_bytes: p.memory(),
            cpu_percent: p.cpu_usage(),
            start_time: p.start_time(),
        })
        .collect();
    out.sort_by_key(|p| p.pid);
    out
}

fn finding(
    section: &str,
    item: &str,
    status: FindingStatus,
    severity: Severity,
    description: impl Into<String>,
) -> AuditFinding {
    AuditFinding {
        section: section.to_string(),
        item: item.to_string(),
        status,
        severity,
        description: description.into(),
        fix_available: false,
    }
}

/// A finding whose fix exists in [`hardening::ACTIONS`]. The description
/// names the action id so the dispatcher/UI mapping is auditable; only
/// findings with a real, reversible unix fix may use this.
fn finding_fixable(
    section: &str,
    item: &str,
    status: FindingStatus,
    severity: Severity,
    description: impl Into<String>,
    action_id: &str,
) -> AuditFinding {
    let mut finding = finding(section, item, status, severity, description);
    finding.fix_available = hardening::validate_action(action_id).is_ok();
    finding
}

/// Runs a local read-only tool and returns its stdout when it produced any.
///
/// `None` covers "not installed", "needs root" and "printed nothing" —
/// callers turn that into an `Unknown` finding with the reason, which is
/// the honest outcome for all three. These are short-lived status tools
/// (`spctl --status`, `ufw status`, …); there is deliberately no shell, so
/// no argument here can be reinterpreted by one.
pub(crate) fn run_tool(program: &str, args: &[&str]) -> Option<String> {
    let output = Command::new(program).args(args).output().ok()?;
    let stdout = String::from_utf8_lossy(&output.stdout).to_string();
    if stdout.trim().is_empty() {
        // Some tools report state on stderr when refused (pfctl, nft).
        // That text is evidence for the finding detail, but a refusal must
        // not parse as a state, so only successful runs return output.
        return None;
    }
    if output.status.success() {
        Some(stdout)
    } else {
        None
    }
}

/// Finds `program` on `PATH` plus the sbin dirs status tools hide in when
/// run unelevated (`ufw`/`nft`/`iptables` are often `/usr/sbin`-only).
pub(crate) fn which(program: &str) -> Option<PathBuf> {
    if program.contains('/') {
        let p = PathBuf::from(program);
        return p.exists().then_some(p);
    }
    let mut dirs: Vec<PathBuf> = std::env::var_os("PATH")
        .map(|path| std::env::split_paths(&path).collect())
        .unwrap_or_default();
    for extra in ["/usr/sbin", "/sbin", "/usr/local/sbin", "/opt/homebrew/bin"] {
        dirs.push(PathBuf::from(extra));
    }
    dirs.into_iter()
        .map(|d| d.join(program))
        .find(|candidate| candidate.exists())
}

fn os() -> &'static str {
    std::env::consts::OS
}

fn home_dir() -> Option<PathBuf> {
    std::env::var_os("HOME").map(PathBuf::from)
}

// ---------------------------------------------------------------------------
// Parsers. Pure functions over text, unit-tested below on every platform.
// ---------------------------------------------------------------------------

/// One `/proc/net/*` row before pid enrichment.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RawConnection {
    pub local: String,
    pub remote: String,
    pub remote_port: u16,
    pub state: String,
    pub inode: u64,
}

fn parse_hex_ipv4(hex: &str) -> Option<String> {
    let value = u32::from_str_radix(hex, 16).ok()?;
    // /proc prints IPv4 as a little-endian word: 0100007F is 127.0.0.1.
    let b = value.to_le_bytes();
    Some(format!("{}.{}.{}.{}", b[0], b[1], b[2], b[3]))
}

fn parse_hex_ipv6(hex: &str) -> Option<String> {
    if hex.len() != 32 {
        return None;
    }
    // Four little-endian 32-bit words.
    let mut bytes = [0u8; 16];
    for word in 0..4 {
        let value = u32::from_str_radix(&hex[word * 8..word * 8 + 8], 16).ok()?;
        bytes[word * 4..word * 4 + 4].copy_from_slice(&value.to_le_bytes());
    }
    Some(std::net::Ipv6Addr::from(bytes).to_string())
}

fn parse_proc_socket(field: &str, ipv6: bool) -> Option<(String, u16)> {
    let (addr_hex, port_hex) = field.split_once(':')?;
    let port = u16::from_str_radix(port_hex, 16).ok()?;
    let addr = if ipv6 {
        format!("[{}]", parse_hex_ipv6(addr_hex)?)
    } else {
        parse_hex_ipv4(addr_hex)?
    };
    Some((format!("{addr}:{port}"), port))
}

/// TCP state names for the hex codes in `/proc/net/tcp` (include/net/tcp_states.h).
pub fn tcp_state_name(code: &str) -> &'static str {
    match code.to_ascii_uppercase().as_str() {
        "01" => "ESTABLISHED",
        "02" => "SYN_SENT",
        "03" => "SYN_RECV",
        "04" => "FIN_WAIT1",
        "05" => "FIN_WAIT2",
        "06" => "TIME_WAIT",
        "07" => "CLOSE",
        "08" => "CLOSE_WAIT",
        "09" => "LAST_ACK",
        "0A" => "LISTEN",
        "0B" => "CLOSING",
        "0C" => "NEW_SYN_RECV",
        _ => "UNKNOWN",
    }
}

/// Parses `/proc/net/tcp{,6}` or `udp{,6}` content. Columns:
/// `sl local_address rem_address st tx:rx tr:tm retrnsmt uid timeout inode …`
pub fn parse_proc_net(text: &str, protocol: &str, ipv6: bool) -> Vec<RawConnection> {
    let mut out = Vec::new();
    for line in text.lines().skip(1) {
        let cols: Vec<&str> = line.split_whitespace().collect();
        if cols.len() < 10 {
            continue;
        }
        let Some((local, _)) = parse_proc_socket(cols[1], ipv6) else {
            continue;
        };
        let Some((remote, remote_port)) = parse_proc_socket(cols[2], ipv6) else {
            continue;
        };
        let state = if protocol == "TCP" {
            tcp_state_name(cols[3]).to_string()
        } else if cols[3] == "07" {
            // UDP rows sit in TCP_CLOSE; calling that "CLOSE" would read as
            // a dead socket. A bound UDP socket is listening for datagrams.
            "LISTEN".to_string()
        } else {
            tcp_state_name(cols[3]).to_string()
        };
        let inode = cols[9].parse::<u64>().unwrap_or(0);
        out.push(RawConnection {
            local,
            remote,
            remote_port,
            state,
            inode,
        });
    }
    out
}

/// One `lsof -FpcnPT` connection before enrichment. Field lines: `p<pid>`,
/// `c<command>`, then per fd `f<fd>`, `P<protocol>`, `n<name>`, `T<state>`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct LsofConnection {
    pub pid: u32,
    pub command: String,
    pub protocol: String,
    pub local: String,
    pub remote: String,
    pub remote_port: u16,
    pub state: String,
}

pub fn parse_lsof(text: &str) -> Vec<LsofConnection> {
    let mut out = Vec::new();
    let mut pid = 0u32;
    let mut command = String::new();
    let mut protocol = String::new();
    let mut name = String::new();
    let mut state = String::new();

    // A connection is complete when the next fd/process starts or input ends.
    fn flush(
        out: &mut Vec<LsofConnection>,
        pid: u32,
        command: &str,
        protocol: &str,
        name: &str,
        state: &str,
    ) {
        if pid == 0 || name.is_empty() || protocol.is_empty() {
            return;
        }
        let (local, remote) = match name.split_once("->") {
            Some((l, r)) => (l.to_string(), r.to_string()),
            None => (name.to_string(), "*:*".to_string()),
        };
        let remote_port = remote
            .rsplit(':')
            .next()
            .and_then(|p| p.parse::<u16>().ok())
            .unwrap_or(0);
        out.push(LsofConnection {
            pid,
            command: command.to_string(),
            protocol: protocol.to_string(),
            local,
            remote,
            remote_port,
            state: if state.is_empty() {
                "-".to_string()
            } else {
                state.to_string()
            },
        });
    }

    for line in text.lines() {
        let Some((tag, value)) = line.split_at_checked(1) else {
            continue;
        };
        match tag {
            "p" => {
                flush(&mut out, pid, &command, &protocol, &name, &state);
                pid = value.parse().unwrap_or(0);
                command.clear();
                protocol.clear();
                name.clear();
                state.clear();
            }
            "c" => command = value.to_string(),
            "f" => {
                flush(&mut out, pid, &command, &protocol, &name, &state);
                protocol.clear();
                name.clear();
                state.clear();
            }
            "P" => protocol = value.to_string(),
            "n" => name = value.to_string(),
            "T" => {
                // `TST=ESTABLISHED`, `TQR=0`, `TQS=0` — only ST is the state.
                if let Some(st) = value.strip_prefix("ST=") {
                    state = st.to_string();
                }
            }
            _ => {}
        }
    }
    flush(&mut out, pid, &command, &protocol, &name, &state);
    out
}

/// Hosts-file entries that redirect a name somewhere it should not go:
/// `localhost` names pointing off-loopback, and any name mapped to a
/// non-loopback, non-unspecified address (the IDS sinkhole writes
/// `0.0.0.0`, which is expected and not flagged).
pub fn suspicious_hosts_entries(text: &str) -> Vec<String> {
    let mut out = Vec::new();
    for line in text.lines() {
        let line = line.split('#').next().unwrap_or("").trim();
        if line.is_empty() {
            continue;
        }
        let mut parts = line.split_whitespace();
        let Some(addr) = parts.next() else { continue };
        let Ok(ip) = addr.parse::<std::net::IpAddr>() else {
            continue;
        };
        for name in parts {
            let is_localhost_name = name == "localhost" || name.ends_with(".localhost");
            if is_localhost_name && !ip.is_loopback() {
                out.push(format!("{name} -> {ip} (localhost name off loopback)"));
            } else if !is_localhost_name && !ip.is_loopback() && !ip.is_unspecified() {
                out.push(format!("{name} -> {ip}"));
            }
        }
    }
    out
}

/// Members of a group from `/etc/group` content (`name:passwd:gid:members`).
pub fn group_members(text: &str, group: &str) -> Vec<String> {
    for line in text.lines() {
        let mut fields = line.split(':');
        if fields.next() == Some(group) {
            let members = fields.nth(2).unwrap_or("");
            return members
                .split(',')
                .map(str::trim)
                .filter(|m| !m.is_empty())
                .map(str::to_string)
                .collect();
        }
    }
    Vec::new()
}

/// Accounts with uid 0 from `/etc/passwd` content. More than `root` is a
/// classic persistence trick.
pub fn uid_zero_accounts(text: &str) -> Vec<String> {
    text.lines()
        .filter_map(|line| {
            let mut fields = line.split(':');
            let name = fields.next()?;
            let _passwd = fields.next()?;
            let uid = fields.next()?;
            (uid == "0").then(|| name.to_string())
        })
        .collect()
}

/// `dscl . -read /Groups/admin GroupMembership` prints
/// `GroupMembership: alice bob`.
pub fn parse_dscl_group_membership(text: &str) -> Vec<String> {
    for line in text.lines() {
        if let Some(rest) = line.strip_prefix("GroupMembership:") {
            return rest.split_whitespace().map(str::to_string).collect();
        }
    }
    Vec::new()
}

/// Crontab lines that actually schedule something (not comments, not
/// `NAME=value` environment assignments, not `@reboot` handled separately —
/// `@` lines do schedule, so they count).
pub fn crontab_entries(text: &str) -> Vec<String> {
    text.lines()
        .map(str::trim)
        .filter(|line| !line.is_empty() && !line.starts_with('#'))
        .filter(|line| {
            // Environment assignment: NAME=value with no whitespace before =.
            match line.split_once('=') {
                Some((name, _)) => {
                    !(name.chars().all(|c| c.is_ascii_alphanumeric() || c == '_')
                        && !name.is_empty()
                        && !line.starts_with('@'))
                }
                None => true,
            }
        })
        .map(str::to_string)
        .collect()
}

/// `Exec=` value of a `.desktop` autostart file, field codes (`%U`, …)
/// stripped because they are launcher placeholders, not arguments.
pub fn desktop_exec(text: &str) -> Option<String> {
    for line in text.lines() {
        if let Some(exec) = line.trim().strip_prefix("Exec=") {
            let cleaned: Vec<&str> = exec
                .split_whitespace()
                .filter(|tok| !tok.starts_with('%'))
                .collect();
            if !cleaned.is_empty() {
                return Some(cleaned.join(" "));
            }
        }
    }
    None
}

/// First `<string>` after `<key>{key}</key>` in a plist. Deliberately a
/// reader for the two keys we need (`Label`, `Program`), not a plist
/// parser pretending to be general.
pub fn plist_string_after(text: &str, key: &str) -> Option<String> {
    let key_tag = format!("<key>{key}</key>");
    let after = text.split_once(&key_tag)?.1;
    let start = after.find("<string>")? + "<string>".len();
    let end = after[start..].find("</string>")? + start;
    let value = after[start..end].trim();
    (!value.is_empty()).then(|| value.to_string())
}

/// `dpkg-query -W -f='${Package}\t${Version}\t${Maintainer}\n'` rows.
pub fn parse_dpkg(text: &str) -> Vec<SoftwareEntry> {
    text.lines()
        .filter_map(|line| {
            let mut fields = line.split('\t');
            let name = fields.next()?.trim();
            if name.is_empty() {
                return None;
            }
            Some(SoftwareEntry {
                name: name.to_string(),
                version: fields.next().unwrap_or("").trim().to_string(),
                publisher: fields.next().unwrap_or("").trim().to_string(),
                install_location: None,
            })
        })
        .collect()
}

/// `rpm -qa --queryformat '%{NAME}\t%{VERSION}-%{RELEASE}\t%{VENDOR}\n'` rows.
pub fn parse_rpm(text: &str) -> Vec<SoftwareEntry> {
    // Same tab shape as dpkg by construction of the query format.
    parse_dpkg(text)
}

/// Interface names `ifconfig -a` marks `UP` (macOS has no `/sys`).
pub fn parse_ifconfig_up(text: &str) -> HashSet<String> {
    let mut up = HashSet::new();
    for line in text.lines() {
        // Header lines start at column 0: `en0: flags=8863<UP,BROADCAST,…>`
        if line.starts_with(|c: char| c.is_ascii_alphanumeric()) {
            if let Some((name, rest)) = line.split_once(':') {
                if rest.contains("<UP") || rest.contains(",UP") {
                    up.insert(name.trim().to_string());
                }
            }
        }
    }
    up
}

/// `spctl --status`: "assessments enabled" / "assessments disabled".
pub fn parse_spctl(text: &str) -> Option<bool> {
    let lower = text.to_ascii_lowercase();
    if lower.contains("assessments enabled") {
        Some(true)
    } else if lower.contains("assessments disabled") {
        Some(false)
    } else {
        None
    }
}

/// `csrutil status`: "System Integrity Protection status: enabled."
pub fn parse_csrutil(text: &str) -> Option<bool> {
    let lower = text.to_ascii_lowercase();
    if lower.contains("status: enabled") {
        Some(true)
    } else if lower.contains("status: disabled") {
        Some(false)
    } else {
        None
    }
}

// ---------------------------------------------------------------------------
// Collectors
// ---------------------------------------------------------------------------

fn linux_connections() -> Result<Vec<NetworkConnection>> {
    // socket inode -> owning pid, from /proc/<pid>/fd symlinks. Unelevated
    // this sees only our own user's processes; other rows keep pid 0 and an
    // empty name rather than a guessed owner.
    let mut inode_pid: HashMap<u64, u32> = HashMap::new();
    if let Ok(procs) = std::fs::read_dir("/proc") {
        for entry in procs.flatten() {
            let name = entry.file_name().to_string_lossy().to_string();
            let Ok(pid) = name.parse::<u32>() else {
                continue;
            };
            let Ok(fds) = std::fs::read_dir(entry.path().join("fd")) else {
                continue;
            };
            for fd in fds.flatten() {
                if let Ok(target) = std::fs::read_link(fd.path()) {
                    let target = target.to_string_lossy();
                    if let Some(inode) = target
                        .strip_prefix("socket:[")
                        .and_then(|s| s.strip_suffix(']'))
                        .and_then(|s| s.parse::<u64>().ok())
                    {
                        inode_pid.insert(inode, pid);
                    }
                }
            }
        }
    }

    let processes: HashMap<u32, ProcessInfo> =
        process_snapshot().into_iter().map(|p| (p.pid, p)).collect();

    let mut out = Vec::new();
    let mut read_any = false;
    for (file, protocol, ipv6, number) in [
        ("/proc/net/tcp", "TCP", false, 6u8),
        ("/proc/net/tcp6", "TCP", true, 6),
        ("/proc/net/udp", "UDP", false, 17),
        ("/proc/net/udp6", "UDP", true, 17),
    ] {
        let Ok(text) = std::fs::read_to_string(file) else {
            continue;
        };
        read_any = true;
        for raw in parse_proc_net(&text, protocol, ipv6) {
            let pid = inode_pid.get(&raw.inode).copied().unwrap_or(0);
            let owner = processes.get(&pid);
            out.push(NetworkConnection {
                local_address: raw.local,
                remote_address: raw.remote,
                protocol: protocol.to_string(),
                state: raw.state,
                process_id: pid,
                process_name: owner.map(|p| p.name.clone()).unwrap_or_default(),
                country: String::new(),
                process_path: owner.map(|p| p.exe.clone()).unwrap_or_default(),
                protocol_number: number,
                remote_port: raw.remote_port,
                // Blockable through the helper's nft table: protocol +
                // peer port for all applications (the confirmation
                // says so). A listener row (remote port 0) is not.
                block: (raw.remote_port != 0).then(|| {
                    crate::platform::traits::NetworkBlock {
                        app: owner.map(|p| p.exe.clone()).unwrap_or_default(),
                        port: raw.remote_port,
                        protocol: number,
                        note: owner
                            .map(|p| p.name.clone())
                            .filter(|name| !name.is_empty())
                            .unwrap_or_else(|| "connection".to_string()),
                    }
                }),
            });
        }
    }
    if !read_any {
        bail!("/proc/net is not readable; connection table unavailable on this Linux system");
    }
    Ok(out)
}

fn macos_connections() -> Result<Vec<NetworkConnection>> {
    // -nP: numeric hosts/ports (no DNS lookups, no service names to parse
    // back). -F: machine-readable field output.
    let out = run_tool("lsof", &["-nP", "-iTCP", "-iUDP", "-FpcnPT"])
        .context("lsof produced no connection table (not installed, or refused)")?;
    let processes: HashMap<u32, ProcessInfo> =
        process_snapshot().into_iter().map(|p| (p.pid, p)).collect();
    Ok(parse_lsof(&out)
        .into_iter()
        .map(|c| NetworkConnection {
            local_address: c.local,
            remote_address: c.remote,
            protocol_number: if c.protocol == "UDP" { 17 } else { 6 },
            protocol: c.protocol.clone(),
            state: c.state,
            process_id: c.pid,
            process_name: c.command.clone(),
            country: String::new(),
            process_path: processes
                .get(&c.pid)
                .map(|p| p.exe.clone())
                .unwrap_or_default(),
            remote_port: c.remote_port,
            block: (c.remote_port != 0).then(|| {
                crate::platform::traits::NetworkBlock {
                    app: processes
                        .get(&c.pid)
                        .map(|p| p.exe.clone())
                        .unwrap_or_default(),
                    port: c.remote_port,
                    protocol: if c.protocol == "UDP" { 17 } else { 6 },
                    note: if c.command.is_empty() {
                        "connection".to_string()
                    } else {
                        c.command.clone()
                    },
                }
            }),
        })
        .collect())
}

fn linux_interfaces() -> Result<Vec<NetworkInterface>> {
    let mut out = Vec::new();
    let entries = std::fs::read_dir("/sys/class/net")
        .context("/sys/class/net is not readable; interface counters unavailable")?;
    for entry in entries.flatten() {
        let dir = entry.path();
        let name = entry.file_name().to_string_lossy().to_string();
        let read_u64 = |rel: &str| -> u64 {
            std::fs::read_to_string(dir.join(rel))
                .ok()
                .and_then(|s| s.trim().parse::<u64>().ok())
                .unwrap_or(0)
        };
        let operstate = std::fs::read_to_string(dir.join("operstate"))
            .unwrap_or_default()
            .trim()
            .to_string();
        // `speed` is Mbit/s, -1/unknown on virtual and down interfaces.
        let speed_mbps = std::fs::read_to_string(dir.join("speed"))
            .ok()
            .and_then(|s| s.trim().parse::<i64>().ok())
            .unwrap_or(0);
        out.push(NetworkInterface {
            description: std::fs::read_link(dir.join("device"))
                .map(|p| p.to_string_lossy().to_string())
                .unwrap_or_default(),
            received_bytes: read_u64("statistics/rx_bytes"),
            sent_bytes: read_u64("statistics/tx_bytes"),
            link_speed_bps: if speed_mbps > 0 {
                (speed_mbps as u64) * 1_000_000
            } else {
                0
            },
            operational: operstate == "up",
            loopback: name == "lo",
            name,
        });
    }
    if out.is_empty() {
        bail!("/sys/class/net listed no interfaces");
    }
    out.sort_by(|a, b| a.name.cmp(&b.name));
    Ok(out)
}

fn sysinfo_interfaces() -> Result<Vec<NetworkInterface>> {
    let networks = sysinfo::Networks::new_with_refreshed_list();
    let up: HashSet<String> = if os() == "macos" {
        run_tool("ifconfig", &["-a"])
            .map(|t| parse_ifconfig_up(&t))
            .unwrap_or_default()
    } else {
        HashSet::new()
    };
    let mut out: Vec<NetworkInterface> = networks
        .iter()
        .map(|(name, data)| NetworkInterface {
            name: name.clone(),
            description: String::new(),
            received_bytes: data.total_received(),
            sent_bytes: data.total_transmitted(),
            // sysinfo does not report link speed; 0 is the trait's
            // "OS reports none", not a measured zero.
            link_speed_bps: 0,
            operational: up.contains(name),
            loopback: name == "lo0" || name == "lo",
        })
        .collect();
    if out.is_empty() {
        bail!("sysinfo reported no network interfaces");
    }
    out.sort_by(|a, b| a.name.cmp(&b.name));
    Ok(out)
}

fn read_dir_entries(dir: &Path) -> Vec<PathBuf> {
    std::fs::read_dir(dir)
        .map(|entries| entries.flatten().map(|e| e.path()).collect())
        .unwrap_or_default()
}

fn startup_entries() -> Vec<StartupEntry> {
    let mut out = Vec::new();
    match os() {
        "macos" => {
            let mut dirs = vec![PathBuf::from("/Library/LaunchAgents")];
            if let Some(home) = home_dir() {
                dirs.push(home.join("Library/LaunchAgents"));
            }
            for dir in dirs {
                for path in read_dir_entries(&dir) {
                    if path.extension().is_some_and(|e| e == "plist") {
                        let text = std::fs::read_to_string(&path).unwrap_or_default();
                        out.push(StartupEntry {
                            name: plist_string_after(&text, "Label").unwrap_or_else(|| {
                                path.file_stem()
                                    .unwrap_or_default()
                                    .to_string_lossy()
                                    .to_string()
                            }),
                            command: plist_string_after(&text, "Program")
                                .unwrap_or_else(|| path.to_string_lossy().to_string()),
                            location: dir.to_string_lossy().to_string(),
                        });
                    }
                }
            }
        }
        _ => {
            let mut dirs = vec![PathBuf::from("/etc/xdg/autostart")];
            if let Some(home) = home_dir() {
                dirs.push(home.join(".config/autostart"));
            }
            for dir in dirs {
                for path in read_dir_entries(&dir) {
                    if path.extension().is_some_and(|e| e == "desktop") {
                        let text = std::fs::read_to_string(&path).unwrap_or_default();
                        out.push(StartupEntry {
                            name: path
                                .file_stem()
                                .unwrap_or_default()
                                .to_string_lossy()
                                .to_string(),
                            command: desktop_exec(&text)
                                .unwrap_or_else(|| path.to_string_lossy().to_string()),
                            location: dir.to_string_lossy().to_string(),
                        });
                    }
                }
            }
        }
    }
    out.sort_by(|a, b| a.name.cmp(&b.name));
    out
}

fn scheduled_entries() -> Vec<ScheduledTaskEntry> {
    let mut out = Vec::new();
    // The user's own crontab exists on both OSes.
    if let Some(text) = run_tool("crontab", &["-l"]) {
        for (i, entry) in crontab_entries(&text).into_iter().enumerate() {
            out.push(ScheduledTaskEntry {
                name: format!("crontab[{}]: {entry}", i + 1),
                path: "crontab -l".to_string(),
            });
        }
    }
    match os() {
        "macos" => {
            for path in read_dir_entries(Path::new("/Library/LaunchDaemons")) {
                if path.extension().is_some_and(|e| e == "plist") {
                    let text = std::fs::read_to_string(&path).unwrap_or_default();
                    out.push(ScheduledTaskEntry {
                        name: plist_string_after(&text, "Label").unwrap_or_else(|| {
                            path.file_stem()
                                .unwrap_or_default()
                                .to_string_lossy()
                                .to_string()
                        }),
                        path: path.to_string_lossy().to_string(),
                    });
                }
            }
        }
        _ => {
            if let Ok(text) = std::fs::read_to_string("/etc/crontab") {
                for (i, entry) in crontab_entries(&text).into_iter().enumerate() {
                    out.push(ScheduledTaskEntry {
                        name: format!("/etc/crontab[{}]: {entry}", i + 1),
                        path: "/etc/crontab".to_string(),
                    });
                }
            }
            for dir in ["/etc/systemd/system", "/usr/lib/systemd/system"] {
                for path in read_dir_entries(Path::new(dir)) {
                    if path.extension().is_some_and(|e| e == "timer") {
                        out.push(ScheduledTaskEntry {
                            name: path
                                .file_name()
                                .unwrap_or_default()
                                .to_string_lossy()
                                .to_string(),
                            path: path.to_string_lossy().to_string(),
                        });
                    }
                }
            }
        }
    }
    out.sort_by(|a, b| a.name.cmp(&b.name));
    out
}

fn software_inventory() -> Result<Vec<SoftwareEntry>> {
    match os() {
        "macos" => {
            let mut out = Vec::new();
            for dir in ["/Applications", "/System/Applications"] {
                for path in read_dir_entries(Path::new(dir)) {
                    if path.extension().is_some_and(|e| e == "app") {
                        let plist = path.join("Contents/Info.plist");
                        let text = std::fs::read_to_string(&plist).unwrap_or_default();
                        out.push(SoftwareEntry {
                            name: path
                                .file_stem()
                                .unwrap_or_default()
                                .to_string_lossy()
                                .to_string(),
                            // Binary plists yield nothing here; an empty
                            // version is honest, an invented one is not.
                            version: plist_string_after(&text, "CFBundleShortVersionString")
                                .unwrap_or_default(),
                            publisher: String::new(),
                            install_location: Some(path.to_string_lossy().to_string()),
                        });
                    }
                }
            }
            if out.is_empty() {
                bail!("no applications found in /Applications");
            }
            out.sort_by(|a, b| a.name.cmp(&b.name));
            Ok(out)
        }
        _ => {
            if which("dpkg-query").is_some() {
                let out = run_tool(
                    "dpkg-query",
                    &["-W", "-f=${Package}\t${Version}\t${Maintainer}\n"],
                )
                .context("dpkg-query produced no package list")?;
                return Ok(parse_dpkg(&out));
            }
            if which("rpm").is_some() {
                let out = run_tool(
                    "rpm",
                    &[
                        "-qa",
                        "--queryformat",
                        "%{NAME}\t%{VERSION}-%{RELEASE}\t%{VENDOR}\n",
                    ],
                )
                .context("rpm produced no package list")?;
                return Ok(parse_rpm(&out));
            }
            bail!(
                "no supported package manager found (dpkg-query or rpm); \
                 software inventory is unavailable on this system"
            )
        }
    }
}

#[async_trait]
impl PlatformCollectors for UnixCollectors {
    /// The `defender` section id, mapped to this OS's built-in protection:
    /// Gatekeeper + SIP on macOS; SELinux/AppArmor/ClamAV presence on Linux.
    /// Presence of a tool is not proof it is enforcing, and the finding
    /// text says exactly which of the two was actually read.
    async fn audit_defender(&self) -> Result<Vec<AuditFinding>> {
        let mut findings = Vec::new();
        if os() == "macos" {
            match run_tool("spctl", &["--status"]).and_then(|t| parse_spctl(&t)) {
                Some(true) => findings.push(finding(
                    "Endpoint Protection",
                    "Gatekeeper",
                    FindingStatus::Secure,
                    Severity::High,
                    "Gatekeeper assessments are enabled (spctl --status)",
                )),
                Some(false) => findings.push(finding_fixable(
                    "Endpoint Protection",
                    "Gatekeeper",
                    FindingStatus::Vulnerable,
                    Severity::High,
                    "Gatekeeper assessments are DISABLED (spctl --status); \
                     unsigned apps run without a check. Fix: gatekeeper_on",
                    "gatekeeper_on",
                )),
                None => findings.push(finding(
                    "Endpoint Protection",
                    "Gatekeeper",
                    FindingStatus::Unknown,
                    Severity::High,
                    "Gatekeeper state not readable (spctl --status gave no answer)",
                )),
            }
            match run_tool("csrutil", &["status"]).and_then(|t| parse_csrutil(&t)) {
                Some(true) => findings.push(finding(
                    "Endpoint Protection",
                    "System Integrity Protection",
                    FindingStatus::Secure,
                    Severity::High,
                    "SIP is enabled (csrutil status)",
                )),
                Some(false) => findings.push(finding(
                    "Endpoint Protection",
                    "System Integrity Protection",
                    FindingStatus::Vulnerable,
                    Severity::Critical,
                    "SIP is DISABLED (csrutil status); system files are writable \
                     by root processes",
                )),
                None => findings.push(finding(
                    "Endpoint Protection",
                    "System Integrity Protection",
                    FindingStatus::Unknown,
                    Severity::High,
                    "SIP state not readable (csrutil status gave no answer)",
                )),
            }
        } else {
            let mut any = false;
            if let Some(out) = run_tool("getenforce", &[]) {
                any = true;
                let mode = out.trim().to_ascii_lowercase();
                if mode == "permissive" {
                    findings.push(finding_fixable(
                        "Endpoint Protection",
                        "SELinux",
                        FindingStatus::Warning,
                        Severity::High,
                        "SELinux mode is permissive (getenforce): policy violations \
                         are logged, not blocked. Fix: selinux_enforcing",
                        "selinux_enforcing",
                    ));
                } else {
                    findings.push(finding(
                        "Endpoint Protection",
                        "SELinux",
                        if mode == "enforcing" {
                            FindingStatus::Secure
                        } else {
                            FindingStatus::Vulnerable
                        },
                        Severity::High,
                        format!("SELinux mode is {mode} (getenforce)"),
                    ));
                }
            }
            if which("aa-status").is_some() || Path::new("/sys/kernel/security/apparmor").exists() {
                any = true;
                findings.push(finding(
                    "Endpoint Protection",
                    "AppArmor",
                    FindingStatus::Unknown,
                    Severity::Medium,
                    "AppArmor is present; profile enforcement needs root to read \
                     (aa-status), so it is not claimed either way",
                ));
            }
            if which("clamd").is_some() || which("clamscan").is_some() {
                any = true;
                findings.push(finding(
                    "Endpoint Protection",
                    "ClamAV",
                    FindingStatus::Unknown,
                    Severity::Medium,
                    "ClamAV is installed; whether its daemon/signature updates are \
                     current is not checked yet",
                ));
            }
            if !any {
                findings.push(finding(
                    "Endpoint Protection",
                    "Built-in protection",
                    FindingStatus::Unknown,
                    Severity::High,
                    "No SELinux, AppArmor or ClamAV found; Linux has no single \
                     built-in antivirus to read, so real-time protection is unknown",
                ));
            }
        }
        Ok(findings)
    }

    async fn audit_firewall(&self) -> Result<Vec<AuditFinding>> {
        Ok(firewall::detect()
            .into_iter()
            .map(|state| {
                let (status, description) = match state.enabled {
                    Some(true) => (
                        FindingStatus::Secure,
                        format!("{} is on — {}", state.backend.label(), state.detail),
                    ),
                    Some(false) => (
                        FindingStatus::Vulnerable,
                        format!("{} is OFF — {}", state.backend.label(), state.detail),
                    ),
                    None => (
                        FindingStatus::Unknown,
                        format!("{} state unknown — {}", state.backend.label(), state.detail),
                    ),
                };
                if state.backend == firewall::FirewallBackend::MacAppFirewall
                    && state.enabled == Some(false)
                {
                    finding_fixable(
                        "Firewall",
                        state.backend.label(),
                        status,
                        Severity::High,
                        format!("{description}. Fix: app_firewall_on"),
                        "app_firewall_on",
                    )
                } else {
                    finding(
                        "Firewall",
                        state.backend.label(),
                        status,
                        Severity::High,
                        description,
                    )
                }
            })
            .collect())
    }

    /// The `rdp` section id, mapped to SSH remote access (the unix
    /// equivalent surface). RDP servers (xrdp) are reported by the
    /// remote-tools section when running.
    async fn audit_rdp(&self) -> Result<Vec<AuditFinding>> {
        let mut findings = Vec::new();
        let sshd_running = process_snapshot()
            .iter()
            .any(|p| p.name == "sshd" || p.exe.ends_with("/sshd"));
        findings.push(finding(
            "Remote Access",
            "SSH server (sshd)",
            if sshd_running {
                FindingStatus::Warning
            } else {
                FindingStatus::Secure
            },
            Severity::Medium,
            if sshd_running {
                "sshd is running; this machine accepts SSH logins".to_string()
            } else {
                "no sshd process is running".to_string()
            },
        ));
        if os() == "macos" {
            if let Some(out) = run_tool("systemsetup", &["-getremotelogin"]) {
                findings.push(finding(
                    "Remote Access",
                    "Remote Login",
                    if out.to_ascii_lowercase().contains("on") {
                        FindingStatus::Warning
                    } else {
                        FindingStatus::Secure
                    },
                    Severity::Medium,
                    out.trim().to_string(),
                ));
            }
        } else if let Ok(config) = std::fs::read_to_string("/etc/ssh/sshd_config") {
            for line in config.lines() {
                let line = line.trim();
                if line.starts_with('#') {
                    continue;
                }
                let mut parts = line.split_whitespace();
                let (Some(key), Some(value)) = (parts.next(), parts.next()) else {
                    continue;
                };
                if key.eq_ignore_ascii_case("PermitRootLogin") && value.eq_ignore_ascii_case("yes")
                {
                    findings.push(finding(
                        "Remote Access",
                        "SSH root login",
                        FindingStatus::Vulnerable,
                        Severity::High,
                        "PermitRootLogin yes in /etc/ssh/sshd_config: root can log \
                         in over SSH directly",
                    ));
                }
                if key.eq_ignore_ascii_case("PasswordAuthentication")
                    && value.eq_ignore_ascii_case("yes")
                {
                    findings.push(finding(
                        "Remote Access",
                        "SSH password authentication",
                        FindingStatus::Warning,
                        Severity::Medium,
                        "PasswordAuthentication yes in /etc/ssh/sshd_config: \
                         password guessing against SSH is possible",
                    ));
                }
            }
        }
        Ok(findings)
    }

    async fn audit_smbv1(&self) -> Result<Vec<AuditFinding>> {
        if os() == "macos" {
            return Ok(vec![finding(
                "SMB",
                "SMB protocol version",
                FindingStatus::Unknown,
                Severity::Medium,
                "macOS SMB sharing state/version is not readable unelevated; \
                 not claimed either way",
            )]);
        }
        match std::fs::read_to_string("/etc/samba/smb.conf") {
            Ok(config) => {
                let mut min_protocol: Option<String> = None;
                for line in config.lines() {
                    let line = line.trim();
                    if line.starts_with('#') || line.starts_with(';') {
                        continue;
                    }
                    if let Some((key, value)) = line.split_once('=') {
                        let key = key.trim().to_ascii_lowercase();
                        if key == "server min protocol" || key == "min protocol" {
                            min_protocol = Some(value.trim().to_string());
                        }
                    }
                }
                Ok(vec![match min_protocol {
                    Some(v) if v.eq_ignore_ascii_case("NT1") => finding(
                        "SMB",
                        "SMB1 (NT1)",
                        FindingStatus::Vulnerable,
                        Severity::High,
                        "Samba minimum protocol is NT1: SMB1 is allowed",
                    ),
                    Some(v) => finding(
                        "SMB",
                        "SMB1 (NT1)",
                        FindingStatus::Secure,
                        Severity::High,
                        format!("Samba minimum protocol is {v}: SMB1 is not allowed"),
                    ),
                    None => finding(
                        "SMB",
                        "SMB1 (NT1)",
                        FindingStatus::Unknown,
                        Severity::Medium,
                        "Samba is configured but sets no minimum protocol; the \
                         compiled-in default applies and is not read here",
                    ),
                }])
            }
            Err(_) => Ok(vec![finding(
                "SMB",
                "SMB1 (NT1)",
                FindingStatus::Unknown,
                Severity::Medium,
                "no /etc/samba/smb.conf found; Samba may not be installed",
            )]),
        }
    }

    /// The `uac` section id, mapped to privilege-escalation policy:
    /// passwordless sudo on Linux, admin-group size on macOS.
    async fn audit_uac(&self) -> Result<Vec<AuditFinding>> {
        if os() == "macos" {
            let admins = admin_accounts();
            return Ok(vec![finding(
                "Privilege Elevation",
                "Administrator accounts",
                if admins.len() > 2 {
                    FindingStatus::Warning
                } else {
                    FindingStatus::Secure
                },
                Severity::Medium,
                format!(
                    "{} account(s) in the admin group: {}",
                    admins.len(),
                    admins.join(", ")
                ),
            )]);
        }
        let mut nopasswd: Vec<String> = Vec::new();
        let mut readable = false;
        let mut files = vec![PathBuf::from("/etc/sudoers")];
        files.extend(read_dir_entries(Path::new("/etc/sudoers.d")));
        for file in files {
            if let Ok(text) = std::fs::read_to_string(&file) {
                readable = true;
                for line in text.lines() {
                    let line = line.trim();
                    if !line.starts_with('#') && line.contains("NOPASSWD") {
                        nopasswd.push(format!("{}: {line}", file.display()));
                    }
                }
            }
        }
        Ok(vec![if !nopasswd.is_empty() {
            finding(
                "Privilege Elevation",
                "Passwordless sudo",
                FindingStatus::Warning,
                Severity::High,
                format!("NOPASSWD sudo rules found — {}", nopasswd.join("; ")),
            )
        } else if readable {
            finding(
                "Privilege Elevation",
                "Passwordless sudo",
                FindingStatus::Secure,
                Severity::High,
                "sudoers files are readable and contain no NOPASSWD rules",
            )
        } else {
            finding(
                "Privilege Elevation",
                "Passwordless sudo",
                FindingStatus::Unknown,
                Severity::Medium,
                "sudoers files are not readable unelevated; passwordless sudo \
                 is unknown, not absent",
            )
        }])
    }

    async fn audit_admins(&self) -> Result<Vec<AuditFinding>> {
        let admins = admin_accounts();
        let mut findings = vec![finding(
            "Administrators",
            "Admin group members",
            FindingStatus::Secure,
            Severity::Medium,
            if admins.is_empty() {
                "no admin-group members could be read".to_string()
            } else {
                format!("{}: {}", admins.len(), admins.join(", "))
            },
        )];
        if os() != "macos" {
            if let Ok(passwd) = std::fs::read_to_string("/etc/passwd") {
                let uid0 = uid_zero_accounts(&passwd);
                if uid0.len() > 1 {
                    findings.push(finding(
                        "Administrators",
                        "uid 0 accounts",
                        FindingStatus::Vulnerable,
                        Severity::Critical,
                        format!(
                            "more than one uid-0 account: {} (only root is expected)",
                            uid0.join(", ")
                        ),
                    ));
                }
            }
        }
        Ok(findings)
    }

    async fn audit_startup(&self) -> Result<Vec<StartupEntry>> {
        Ok(startup_entries())
    }

    async fn audit_scheduled_tasks(&self) -> Result<Vec<ScheduledTaskEntry>> {
        Ok(scheduled_entries())
    }

    async fn audit_hosts_file(&self) -> Result<Vec<AuditFinding>> {
        let text = std::fs::read_to_string("/etc/hosts").context("/etc/hosts is not readable")?;
        let suspicious = suspicious_hosts_entries(&text);
        Ok(vec![if suspicious.is_empty() {
            finding(
                "Hosts File",
                "/etc/hosts redirects",
                FindingStatus::Secure,
                Severity::Medium,
                "no non-loopback redirects in /etc/hosts (sinkhole 0.0.0.0 entries \
                 are expected and not flagged)",
            )
        } else {
            finding(
                "Hosts File",
                "/etc/hosts redirects",
                FindingStatus::Warning,
                Severity::High,
                format!(
                    "{} redirect(s) in /etc/hosts: {}",
                    suspicious.len(),
                    suspicious.join("; ")
                ),
            )
        }])
    }

    async fn audit_remote_tools(&self) -> Result<Vec<AuditFinding>> {
        const TOOLS: [&str; 10] = [
            "teamviewer",
            "anydesk",
            "rustdesk",
            "vncserver",
            "x11vnc",
            "xrdp",
            "splashtop",
            "logmein",
            "screenconnect",
            "remotepc",
        ];
        let running: Vec<String> = process_snapshot()
            .into_iter()
            .filter(|p| {
                let name = p.name.to_ascii_lowercase();
                TOOLS.iter().any(|t| name.contains(t))
            })
            .map(|p| format!("{} (pid {})", p.name, p.pid))
            .collect();
        Ok(vec![if running.is_empty() {
            finding(
                "Remote Access",
                "Remote-access tools",
                FindingStatus::Secure,
                Severity::Medium,
                "no known remote-access tool is running",
            )
        } else {
            finding(
                "Remote Access",
                "Remote-access tools",
                FindingStatus::Warning,
                Severity::High,
                format!("running now: {}", running.join(", ")),
            )
        }])
    }

    async fn get_network_connections(&self) -> Result<Vec<NetworkConnection>> {
        match os() {
            "linux" => linux_connections(),
            "macos" => macos_connections(),
            other => bail!("connection table is not implemented for {other}"),
        }
    }

    async fn get_network_interfaces(&self) -> Result<Vec<NetworkInterface>> {
        match os() {
            "linux" => linux_interfaces().or_else(|_| sysinfo_interfaces()),
            _ => sysinfo_interfaces(),
        }
    }

    async fn get_software_inventory(&self) -> Result<Vec<SoftwareEntry>> {
        software_inventory()
    }
}

fn admin_accounts() -> Vec<String> {
    if os() == "macos" {
        if let Some(out) = run_tool("dscl", &[".", "-read", "/Groups/admin", "GroupMembership"]) {
            let members = parse_dscl_group_membership(&out);
            if !members.is_empty() {
                return members;
            }
        }
    }
    if let Ok(group) = std::fs::read_to_string("/etc/group") {
        for name in ["sudo", "wheel", "admin"] {
            let members = group_members(&group, name);
            if !members.is_empty() {
                return members;
            }
        }
    }
    Vec::new()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn proc_net_tcp_ipv4() {
        let text = "  sl  local_address rem_address   st tx_queue rx_queue tr tm->when retrnsmt   uid  timeout inode\n\
                    0: 0100007F:1F90 0200007F:01BB 01 00000000:00000000 00:00000000 00000000  1000        0 12345 1 0000 100 0 0 10 0\n\
                    1: 00000000:0016 00000000:0000 0A 00000000:00000000 00:00000000 00000000     0        0 999 1 0000 100 0 0 10 0\n";
        let rows = parse_proc_net(text, "TCP", false);
        assert_eq!(rows.len(), 2);
        assert_eq!(rows[0].local, "127.0.0.1:8080");
        assert_eq!(rows[0].remote, "127.0.0.2:443");
        assert_eq!(rows[0].remote_port, 443);
        assert_eq!(rows[0].state, "ESTABLISHED");
        assert_eq!(rows[0].inode, 12345);
        assert_eq!(rows[1].state, "LISTEN");
    }

    #[test]
    fn proc_net_udp_and_ipv6() {
        let udp = "  sl  local_address rem_address   st tx_queue rx_queue tr tm->when retrnsmt   uid  timeout inode\n\
                   0: 00000000:0035 00000000:0000 07 00000000:00000000 00:00000000 00000000     0        0 555 1 0000 100 0 0 10 0\n";
        let rows = parse_proc_net(udp, "UDP", false);
        assert_eq!(rows[0].local, "0.0.0.0:53");
        assert_eq!(rows[0].state, "LISTEN");

        // ::1 in /proc form: last word 01000000 (little-endian 1).
        let tcp6 = "  sl  local_address                         remote_address                        st tx_queue rx_queue tr tm->when retrnsmt   uid  timeout inode\n\
                    0: 00000000000000000000000001000000:1F90 00000000000000000000000001000000:01BB 01 00000000:00000000 00:00000000 00000000  1000        0 777 1 0000 100 0 0 10 0\n";
        let rows = parse_proc_net(tcp6, "TCP", true);
        assert_eq!(rows[0].local, "[::1]:8080");
        assert_eq!(rows[0].remote, "[::1]:443");
    }

    #[test]
    fn lsof_field_output() {
        let text = "p1234\nccurl\nf5\nPTCP\nn192.168.1.5:54321->93.184.216.34:443\nTST=ESTABLISHED\nTQR=0\nf6\nPUDP\nn*:5353\np99\ncmDNSResponder\nf7\nPUDP\nn*:5353\n";
        let rows = parse_lsof(text);
        assert_eq!(rows.len(), 3);
        assert_eq!(rows[0].pid, 1234);
        assert_eq!(rows[0].command, "curl");
        assert_eq!(rows[0].remote, "93.184.216.34:443");
        assert_eq!(rows[0].remote_port, 443);
        assert_eq!(rows[0].state, "ESTABLISHED");
        assert_eq!(rows[1].remote, "*:*");
        assert_eq!(rows[2].command, "mDNSResponder");
    }

    #[test]
    fn hosts_redirects_flagged_sinkhole_not() {
        let text = "127.0.0.1 localhost\n::1 localhost ip6-localhost\n\
                    0.0.0.0 ads.example.com\n1.2.3.4 bank.example.com\n\
                    5.6.7.8 localhost\n# 9.9.9.9 commented.example.com\n";
        let bad = suspicious_hosts_entries(text);
        assert_eq!(bad.len(), 2, "{bad:?}");
        assert!(bad.iter().any(|b| b.contains("bank.example.com")));
        assert!(bad.iter().any(|b| b.contains("off loopback")));
    }

    #[test]
    fn group_passwd_and_dscl_parsing() {
        assert_eq!(
            group_members("sudo:x:27:alice,bob\nwheel:x:10:\n", "sudo"),
            vec!["alice", "bob"]
        );
        assert_eq!(
            uid_zero_accounts(
                "root:x:0:0:root:/root:/bin/bash\nbackdoor:x:0:0::/:/bin/sh\nalice:x:1000:1000::/home/alice:/bin/bash\n"
            ),
            vec!["root", "backdoor"]
        );
        assert_eq!(
            parse_dscl_group_membership("GroupMembership: alice bob\n"),
            vec!["alice", "bob"]
        );
    }

    #[test]
    fn crontab_desktop_and_plist_parsing() {
        let cron =
            "# comment\nPATH=/usr/bin\n*/5 * * * * /usr/bin/backup\n@reboot /usr/bin/agent\n\n";
        assert_eq!(crontab_entries(cron).len(), 2);
        assert_eq!(
            desktop_exec("[Desktop Entry]\nExec=/usr/bin/app --flag %U\n").as_deref(),
            Some("/usr/bin/app --flag")
        );
        let plist = "<dict><key>Label</key><string>com.example.agent</string>\
                     <key>Program</key><string>/usr/local/bin/agent</string></dict>";
        assert_eq!(
            plist_string_after(plist, "Label").as_deref(),
            Some("com.example.agent")
        );
        assert_eq!(
            plist_string_after(plist, "Program").as_deref(),
            Some("/usr/local/bin/agent")
        );
        assert_eq!(plist_string_after(plist, "Missing"), None);
    }

    #[test]
    fn package_and_interface_parsing() {
        let dpkg = "curl\t8.5.0-2\tUbuntu Developers\n\t\t\nopenssl\t3.0.13\tUbuntu\n";
        let rows = parse_dpkg(dpkg);
        assert_eq!(rows.len(), 2);
        assert_eq!(rows[0].name, "curl");
        assert_eq!(rows[0].version, "8.5.0-2");

        let ifconfig = "lo0: flags=8049<UP,LOOPBACK,RUNNING,MULTICAST> mtu 16384\n\
                        \tinet 127.0.0.1 netmask 0xff000000\n\
                        en0: flags=8863<UP,BROADCAST,SMART,RUNNING,SIMPLEX,MULTICAST> mtu 1500\n\
                        en1: flags=8822<BROADCAST,SMART,SIMPLEX,MULTICAST> mtu 1500\n";
        let up = parse_ifconfig_up(ifconfig);
        assert!(up.contains("lo0") && up.contains("en0") && !up.contains("en1"));
    }

    #[test]
    fn gatekeeper_and_sip_parsing() {
        assert_eq!(parse_spctl("assessments enabled\n"), Some(true));
        assert_eq!(parse_spctl("assessments disabled\n"), Some(false));
        assert_eq!(parse_spctl(""), None);
        assert_eq!(
            parse_csrutil("System Integrity Protection status: enabled.\n"),
            Some(true)
        );
        assert_eq!(
            parse_csrutil("System Integrity Protection status: disabled.\n"),
            Some(false)
        );
    }
}
