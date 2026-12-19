//! Firewall detection for macOS and Linux — and an honest refusal to mutate.
//!
//! Windows enforcement lives in `crate::firewall` (Windows Firewall COM) and
//! `crate::firewall::wfp` (persistent WFP filters applied by the privileged
//! helper). There is no equivalent privileged helper on macOS or Linux yet,
//! so this module does exactly two things:
//!
//! 1. **Detect** which firewall the machine actually runs and, where the
//!    state is readable without root, whether it is on:
//!    * macOS — the Application Firewall (`socketfilterfw`, readable
//!      unelevated) and `pf` (`pfctl -s info`, root-only in practice);
//!    * Linux — `ufw`, `firewalld`, `nftables`, `iptables`, in that order of
//!      preference for *reporting* (the first one that answers wins; the
//!      others are still listed when present, because a machine can run
//!      ufw on top of nftables and hiding that would be a lie by omission).
//! 2. **Refuse** every mutation with an error that names the missing piece.
//!    A `block` that silently does nothing is worse than no block button:
//!    the UI must be able to say "not supported on this platform yet"
//!    instead of showing a rule that does not exist.
//!
//! Nothing here shells out to a tool whose output we then *trust* for a
//! security decision beyond the finding text: an unreadable state is
//! reported as `enabled: None` ("unknown"), never as "disabled" and never
//! as "enabled". That mirrors the Windows collectors' rule that a refused
//! query is not a disabled Defender.

use anyhow::{Result, bail};
use serde::{Deserialize, Serialize};

use super::{run_tool, which};
use crate::platform::traits::NetworkBlock;

/// Which firewall a detection row describes.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum FirewallBackend {
    /// macOS packet filter (`pfctl`).
    Pf,
    /// macOS Application Firewall (`socketfilterfw`).
    MacAppFirewall,
    /// Ubuntu/Debian `ufw`.
    Ufw,
    /// `firewalld` (`firewall-cmd`).
    Firewalld,
    /// `nftables` (`nft list ruleset`).
    Nftables,
    /// Legacy `iptables`.
    Iptables,
}

impl FirewallBackend {
    pub fn label(self) -> &'static str {
        match self {
            FirewallBackend::Pf => "pf (macOS packet filter)",
            FirewallBackend::MacAppFirewall => "macOS Application Firewall",
            FirewallBackend::Ufw => "ufw",
            FirewallBackend::Firewalld => "firewalld",
            FirewallBackend::Nftables => "nftables",
            FirewallBackend::Iptables => "iptables",
        }
    }

    /// What a real implementation would need before it may mutate this
    /// backend. Used verbatim in the unsupported errors so the UI (and the
    /// person reading a log) sees the actual blocker, not "not implemented".
    fn mutation_blocker(self) -> &'static str {
        match self {
            FirewallBackend::Pf => {
                "pf rules must live in a MICS-owned anchor loaded by a privileged \
                 helper (SMAppService daemon on macOS); that helper does not exist yet"
            }
            FirewallBackend::MacAppFirewall => {
                "the Application Firewall is per-application and its changes need \
                 administrator rights via a privileged helper, which does not exist yet"
            }
            FirewallBackend::Ufw | FirewallBackend::Firewalld => {
                "changing ufw/firewalld rules needs root via a privileged helper \
                 (polkit/systemd service); that helper does not exist yet"
            }
            FirewallBackend::Nftables | FirewallBackend::Iptables => {
                "nftables/iptables rules must live in a MICS-owned table/chain applied \
                 by a root helper so uninstall can remove exactly our rules; that \
                 helper does not exist yet"
            }
        }
    }
}

/// One detected firewall and what could be read about it.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct FirewallState {
    pub backend: FirewallBackend,
    /// `Some(true)`/`Some(false)` only when the tool actually said so.
    /// `None` = present (or possibly present) but unreadable without root.
    pub enabled: Option<bool>,
    /// Human-readable evidence: the line the tool printed, or why it could
    /// not be read. Never a guess dressed up as a fact.
    pub detail: String,
}

/// Detects the firewalls of the OS this engine is running on.
///
/// Runtime dispatch on `std::env::consts::OS`, not `cfg`, on purpose: the
/// parsers below then compile (and their unit tests run) on every platform,
/// including the Windows build machine, instead of only being checked the
/// first time someone builds on a Mac.
pub fn detect() -> Vec<FirewallState> {
    match std::env::consts::OS {
        "macos" => detect_macos(),
        "linux" => detect_linux(),
        other => vec![FirewallState {
            backend: FirewallBackend::Nftables,
            enabled: None,
            detail: format!("firewall detection is not implemented for {other}"),
        }],
    }
}

fn detect_macos() -> Vec<FirewallState> {
    let mut states = Vec::new();

    // Application Firewall: readable without root, and it is the switch the
    // user sees in System Settings, so it is the primary macOS row.
    let socketfilterfw = "/usr/libexec/ApplicationFirewall/socketfilterfw";
    match run_tool(socketfilterfw, &["--getglobalstate"]) {
        Some(out) => states.push(FirewallState {
            backend: FirewallBackend::MacAppFirewall,
            enabled: parse_socketfilterfw(&out),
            detail: out.trim().to_string(),
        }),
        None => states.push(FirewallState {
            backend: FirewallBackend::MacAppFirewall,
            enabled: None,
            detail: format!("{socketfilterfw} --getglobalstate produced no output"),
        }),
    }

    // pf: `pfctl -s info` needs root on a stock Mac. A refusal is reported
    // as unknown, because pf being unreadable says nothing about whether
    // the Application Firewall above is doing its job.
    match run_tool("pfctl", &["-s", "info"]) {
        Some(out) => states.push(FirewallState {
            backend: FirewallBackend::Pf,
            enabled: parse_pf_info(&out),
            detail: first_line(&out),
        }),
        None => states.push(FirewallState {
            backend: FirewallBackend::Pf,
            enabled: None,
            detail: "pfctl -s info is not readable without root; pf state unknown".to_string(),
        }),
    }

    states
}

fn detect_linux() -> Vec<FirewallState> {
    let mut states = Vec::new();

    if which("ufw").is_some() {
        match run_tool("ufw", &["status"]) {
            Some(out) => states.push(FirewallState {
                backend: FirewallBackend::Ufw,
                enabled: parse_ufw_status(&out),
                detail: first_line(&out),
            }),
            None => states.push(FirewallState {
                backend: FirewallBackend::Ufw,
                enabled: None,
                detail: "ufw is installed but `ufw status` needs root; state unknown".to_string(),
            }),
        }
    }

    if which("firewall-cmd").is_some() {
        match run_tool("firewall-cmd", &["--state"]) {
            Some(out) => states.push(FirewallState {
                backend: FirewallBackend::Firewalld,
                enabled: parse_firewalld_state(&out),
                detail: out.trim().to_string(),
            }),
            None => states.push(FirewallState {
                backend: FirewallBackend::Firewalld,
                enabled: None,
                detail: "firewall-cmd is installed but did not answer --state; \
                         firewalld may not be running"
                    .to_string(),
            }),
        }
    }

    if which("nft").is_some() {
        match run_tool("nft", &["list", "ruleset"]) {
            Some(out) => states.push(FirewallState {
                backend: FirewallBackend::Nftables,
                enabled: Some(nft_ruleset_has_rules(&out)),
                detail: if nft_ruleset_has_rules(&out) {
                    "nft list ruleset returned at least one table/chain".to_string()
                } else {
                    "nft list ruleset is empty: nftables is installed but no rules \
                     are loaded"
                        .to_string()
                },
            }),
            None => states.push(FirewallState {
                backend: FirewallBackend::Nftables,
                enabled: None,
                detail: "nft is installed but `nft list ruleset` needs root; \
                         state unknown"
                    .to_string(),
            }),
        }
    }

    // iptables only when nothing above answered: on modern distros it is an
    // nftables shim, and reporting both would double-count one ruleset.
    if states.is_empty() && which("iptables").is_some() {
        match run_tool("iptables", &["-S"]) {
            Some(out) => {
                let has_rules = out.lines().any(|l| l.starts_with("-A "));
                states.push(FirewallState {
                    backend: FirewallBackend::Iptables,
                    enabled: Some(has_rules),
                    detail: if has_rules {
                        "iptables -S lists at least one rule".to_string()
                    } else {
                        "iptables -S lists policies only, no rules".to_string()
                    },
                });
            }
            None => states.push(FirewallState {
                backend: FirewallBackend::Iptables,
                enabled: None,
                detail: "iptables is installed but `iptables -S` needs root; \
                         state unknown"
                    .to_string(),
            }),
        }
    }

    if states.is_empty() {
        states.push(FirewallState {
            backend: FirewallBackend::Nftables,
            enabled: Some(false),
            detail: "no ufw, firewalld, nftables or iptables found on PATH".to_string(),
        });
    }

    states
}

/// Refuses a one-click connection block on macOS/Linux.
///
/// The Windows path (`fw.wfp.block`) creates a persistent WFP filter via the
/// privileged helper. Until the equivalent helper exists here, returning
/// `Ok` would let the UI claim a connection is blocked when nothing is.
pub fn block_connection(block: &NetworkBlock) -> Result<()> {
    let backend = detect()
        .first()
        .map(|s| s.backend)
        .unwrap_or(FirewallBackend::Nftables);
    bail!(
        "blocking {}:{} (protocol {}) is not supported on {} yet: {}",
        block.app,
        block.port,
        block.protocol,
        std::env::consts::OS,
        backend.mutation_blocker()
    )
}

/// Refuses a default-deny toggle on macOS/Linux, for the same reason as
/// [`block_connection`]: there is no privileged helper to own the rules,
/// and half-applied default-deny is how a user locks themselves out.
pub fn set_default_deny(_enable: bool) -> Result<()> {
    let backend = detect()
        .first()
        .map(|s| s.backend)
        .unwrap_or(FirewallBackend::Nftables);
    bail!(
        "default-deny is not supported on {} yet: {}",
        std::env::consts::OS,
        backend.mutation_blocker()
    )
}

fn first_line(text: &str) -> String {
    text.lines()
        .map(str::trim)
        .find(|l| !l.is_empty())
        .unwrap_or("")
        .to_string()
}

/// `socketfilterfw --getglobalstate` prints e.g.
/// "Firewall is enabled. (State = 1)" / "Firewall is disabled. (State = 0)".
/// State 2 is "block all incoming connections", which is also enabled.
pub fn parse_socketfilterfw(out: &str) -> Option<bool> {
    let lower = out.to_ascii_lowercase();
    if lower.contains("state = 0") || lower.contains("disabled") {
        Some(false)
    } else if lower.contains("state = 1")
        || lower.contains("state = 2")
        || lower.contains("enabled")
    {
        Some(true)
    } else {
        None
    }
}

/// `pfctl -s info` first line: "Status: Enabled for 1 days 02:03:04" or
/// "Status: Disabled".
pub fn parse_pf_info(out: &str) -> Option<bool> {
    for line in out.lines() {
        let line = line.trim().to_ascii_lowercase();
        if let Some(rest) = line.strip_prefix("status:") {
            let rest = rest.trim();
            if rest.starts_with("enabled") {
                return Some(true);
            }
            if rest.starts_with("disabled") {
                return Some(false);
            }
            return None;
        }
    }
    None
}

/// `ufw status` first line: "Status: active" / "Status: inactive".
pub fn parse_ufw_status(out: &str) -> Option<bool> {
    for line in out.lines() {
        let line = line.trim().to_ascii_lowercase();
        if let Some(rest) = line.strip_prefix("status:") {
            return match rest.trim() {
                "active" => Some(true),
                "inactive" => Some(false),
                _ => None,
            };
        }
    }
    None
}

/// `firewall-cmd --state` prints "running" or "not running".
pub fn parse_firewalld_state(out: &str) -> Option<bool> {
    match out.trim().to_ascii_lowercase().as_str() {
        "running" => Some(true),
        "not running" => Some(false),
        _ => None,
    }
}

/// An empty ruleset means nftables the *tool* exists but no filter is
/// loaded — reporting that as "firewall on" would be the classic lie.
pub fn nft_ruleset_has_rules(out: &str) -> bool {
    out.lines().any(|l| {
        let l = l.trim();
        l.starts_with("table ") || l.starts_with("chain ")
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn socketfilterfw_states() {
        assert_eq!(
            parse_socketfilterfw("Firewall is enabled. (State = 1)"),
            Some(true)
        );
        assert_eq!(
            parse_socketfilterfw("Firewall is disabled. (State = 0)"),
            Some(false)
        );
        assert_eq!(
            parse_socketfilterfw("Firewall is enabled. (State = 2)"),
            Some(true)
        );
        assert_eq!(parse_socketfilterfw("something else"), None);
    }

    #[test]
    fn pf_info_states() {
        assert_eq!(
            parse_pf_info("Status: Enabled for 0 days 01:00:00\nState Table"),
            Some(true)
        );
        assert_eq!(parse_pf_info("Status: Disabled\n"), Some(false));
        assert_eq!(parse_pf_info("no status here"), None);
    }

    #[test]
    fn ufw_and_firewalld_states() {
        assert_eq!(parse_ufw_status("Status: active\n"), Some(true));
        assert_eq!(parse_ufw_status("Status: inactive\n"), Some(false));
        assert_eq!(parse_ufw_status("garbage"), None);
        assert_eq!(parse_firewalld_state("running\n"), Some(true));
        assert_eq!(parse_firewalld_state("not running\n"), Some(false));
    }

    #[test]
    fn empty_nft_ruleset_is_not_a_firewall() {
        assert!(!nft_ruleset_has_rules(""));
        assert!(!nft_ruleset_has_rules("\n\n"));
        assert!(nft_ruleset_has_rules(
            "table inet filter {\n chain input {\n }\n}\n"
        ));
    }

    #[test]
    fn mutation_is_refused_with_the_blocker_named() {
        let block = NetworkBlock {
            app: "/usr/bin/curl".to_string(),
            port: 443,
            protocol: 6,
            note: "curl".to_string(),
        };
        let err = block_connection(&block).unwrap_err().to_string();
        assert!(err.contains("not supported"), "{err}");
        assert!(err.contains("helper"), "{err}");
        assert!(set_default_deny(true).is_err());
    }
}
