//! Firewall detection and enforcement for macOS and Linux.
//!
//! Windows enforcement lives in `crate::firewall` (Windows Firewall COM) and
//! `crate::firewall::wfp` (persistent WFP filters applied by the privileged
//! helper). The unix equivalent is this module plus [`super::helper`]:
//!
//! * **Linux** — MICS owns exactly one nftables table, `inet mics`, loaded
//!   atomically by the root helper (`nft -f -`). Block/allow/default-deny
//!   state is read back from that table's rule comments, so the table
//!   itself is the only state store and `firewall.reset` (delete the
//!   table) removes every rule we ever made. ufw/firewalld are detected
//!   and respected: drop-only block rules compose with them, but
//!   default-deny is refused while either is active because they own the
//!   policy and our drop would silently override their allows.
//! * **macOS** — MICS owns exactly one pf anchor, `com.kullworks.mics`,
//!   loaded by the root helper (`pfctl -a com.kullworks.mics -f -`) and
//!   flushed by `firewall.reset`. The anchor only takes effect when the
//!   main `/etc/pf.conf` references it; that two-line install step (with
//!   backup) is documented in `packaging/macos/` and checked here before
//!   any rule is loaded, so a loaded-but-unreferenced anchor is never
//!   reported as protection. The Application Firewall is **detection
//!   only**: it is per-application and inbound-only, so it cannot express
//!   a port/address block or outbound default-deny, and pretending
//!   otherwise would be a lie in the UI. (Enabling it is a hardening
//!   fix, see [`super::hardening`].)
//!
//! What this module still does, unchanged:
//!
//! 1. **Detect** which firewall the machine actually runs and, where the
//!    state is readable without root, whether it is on:
//!    * macOS — the Application Firewall (`socketfilterfw`, readable
//!      unelevated) and `pf` (`pfctl -s info`, root-only in practice);
//!    * Linux — `ufw`, `firewalld`, `nftables`, `iptables`, in that order of
//!      preference for *reporting* (the first one that answers wins; the
//!      others are still listed when present, because a machine can run
//!      ufw on top of nftables and hiding that would be a lie by omission).
//! 2. **Enforce** through the privileged helper's closed op set
//!    ([`super::helper::UnixOp`]). When the helper is not installed the
//!    mutation is refused with that fact named — a `block` that silently
//!    does nothing is worse than no block button.
//!
//! Honest scope of a block: nftables and pf match protocol + port +
//! address, not applications. A one-click block therefore covers *every*
//! application talking to that peer port/address, unlike the Windows
//! WFP filter which names the image. [`BlockSpec::describe`] says so in
//! the string the UI shows.
//!
//! Nothing here shells out to a tool whose output we then *trust* for a
//! security decision beyond the finding text: an unreadable state is
//! reported as `enabled: None` ("unknown"), never as "disabled" and never
//! as "enabled". That mirrors the Windows collectors' rule that a refused
//! query is not a disabled Defender.

use anyhow::{Result, bail};
use serde::{Deserialize, Serialize};
use std::net::IpAddr;

use super::helper::{CommandRunner, UnixOp, run_checked};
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
    /// How enforcement works (or honestly does not) for this backend,
    /// for the audit finding / UI explanation.
    pub fn enforcement_note(self) -> &'static str {
        match self {
            FirewallBackend::Pf => {
                "pf rules live in the MICS-owned com.kullworks.mics anchor, loaded \
                 by the privileged helper (SMAppService daemon on macOS)"
            }
            FirewallBackend::MacAppFirewall => {
                "the Application Firewall is per-application and inbound-only; it \
                 cannot express a port/address block or outbound default-deny"
            }
            FirewallBackend::Ufw | FirewallBackend::Firewalld => {
                "ufw/firewalld own the default policy on this machine; MICS block \
                 rules compose with them, default-deny does not"
            }
            FirewallBackend::Nftables | FirewallBackend::Iptables => {
                "nftables rules live in the MICS-owned inet mics table, applied by \
                 the root helper so uninstall removes exactly our rules"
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

/// Blocks one live connection through the privileged helper.
///
/// The Windows path (`fw.wfp.block`) creates a persistent WFP filter
/// naming the application image. nftables/pf cannot name an application,
/// so the unix block matches the connection's protocol + peer port for
/// **all** applications — [`BlockSpec::describe`] carries that scope so
/// the confirmation UI cannot imply a per-app rule. When the helper is
/// not installed this fails naming that fact; it never reports a block
/// that does not exist.
pub fn block_connection(block: &NetworkBlock) -> Result<()> {
    let spec = BlockSpec::from_network_block(block)?;
    super::helper::call(&UnixOp::FirewallBlock { spec }).map(|_| ())
}

/// Removes the block [`block_connection`] created for the same row.
pub fn unblock_connection(block: &NetworkBlock) -> Result<()> {
    let spec = BlockSpec::from_network_block(block)?;
    super::helper::call(&UnixOp::FirewallUnblock { spec }).map(|_| ())
}

/// Toggles outbound default-deny through the privileged helper — the
/// same half Windows moves (`DefaultOutboundAction`); inbound policy is
/// the OS firewall's own business and is not touched.
pub fn set_default_deny(enable: bool) -> Result<()> {
    super::helper::call(&UnixOp::FirewallDefaultDeny { enabled: enable }).map(|_| ())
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
    fn network_block_becomes_an_honest_all_apps_spec() {
        let block = NetworkBlock {
            app: "/usr/bin/curl".to_string(),
            port: 443,
            protocol: 6,
            note: "curl".to_string(),
        };
        let spec = BlockSpec::from_network_block(&block).unwrap();
        assert_eq!(spec.port, 443);
        assert!(
            spec.describe().contains("all applications"),
            "{}",
            spec.describe()
        );
        // A listener row (port 0) and a non-TCP/UDP row carry no block.
        let listener = NetworkBlock {
            port: 0,
            ..block.clone()
        };
        assert!(BlockSpec::from_network_block(&listener).is_err());
        let icmp = NetworkBlock {
            protocol: 1,
            ..block
        };
        assert!(BlockSpec::from_network_block(&icmp).is_err());
    }
}

// ---------------------------------------------------------------------------
// Enforcement. Everything below is pure rule generation + parsing plus the
// helper-side apply functions; the only process execution goes through a
// `CommandRunner` with fixed argv (no shell), so wire data can only ever
// be a validated field, never syntax.
// ---------------------------------------------------------------------------

/// The one nftables table MICS owns on Linux. Uninstall/reset deletes
/// exactly this table; no other table is ever read for state or written.
pub const NFT_TABLE: &str = "mics";
/// The one pf anchor MICS owns on macOS.
pub const PF_ANCHOR: &str = "com.kullworks.mics";
/// Where the anchor's rules persist across reboots (referenced from
/// `/etc/pf.conf` by the install step in `packaging/macos/`).
pub const PF_ANCHOR_FILE: &str = "/etc/pf.anchors/com.kullworks.mics";

/// Which way a block/allow matches. `Out` is the one-click connection
/// block and the default-deny half; `In` exists for symmetry with the
/// Windows rule direction and is never implied by a connection row.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Direction {
    In,
    Out,
}

impl Direction {
    fn word(self) -> &'static str {
        match self {
            Direction::In => "in",
            Direction::Out => "out",
        }
    }
}

/// One block/allow rule: protocol + peer port, optionally narrowed to
/// one peer address.
///
/// There is deliberately **no application field**: nftables and pf
/// cannot match an image path, and carrying the field would invite the
/// UI to promise a per-app rule that does not exist. `note` is a label
/// for logs/UI only and never reaches a rule.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct BlockSpec {
    /// 6 (TCP) or 17 (UDP); nothing else has ports.
    pub protocol: u8,
    /// The peer port. 0 is refused: it would mean "all ports", and the
    /// closed op set must not be able to express "block everything"
    /// (that is what default-deny, with its own confirmation, is for).
    pub port: u16,
    /// Peer address, when the connection row knew it. Narrows the rule
    /// from "this port, everywhere" to "this port at this address".
    #[serde(default)]
    pub remote: Option<IpAddr>,
    #[serde(default = "default_direction")]
    pub direction: Direction,
    /// Short label (the process name the user clicked), log/UI only.
    #[serde(default)]
    pub note: String,
}

fn default_direction() -> Direction {
    Direction::Out
}

impl BlockSpec {
    pub fn validate(&self) -> Result<()> {
        if !matches!(self.protocol, 6 | 17) {
            bail!(
                "a firewall block needs protocol 6 (tcp) or 17 (udp), not {}",
                self.protocol
            );
        }
        if self.port == 0 {
            bail!("a firewall block needs a peer port; port 0 would block every port");
        }
        // The note ends up in logs and the confirmation dialog: keep it
        // a word, not a place to smuggle a sentence or a newline.
        if self.note.len() > 40
            || !self
                .note
                .chars()
                .all(|c| c.is_ascii_alphanumeric() || matches!(c, '-' | ' ' | '_' | '.'))
        {
            bail!(
                "a block note is at most 40 letters, digits, spaces, dashes, \
                 underscores or dots, not {:?}",
                self.note
            );
        }
        Ok(())
    }

    /// The spec a one-click block on a connection row sends. The row's
    /// image path becomes the note (its file name), never a match field.
    pub fn from_network_block(block: &NetworkBlock) -> Result<BlockSpec> {
        let note: String = block
            .app
            .rsplit(['/', '\\'])
            .next()
            .unwrap_or("")
            .chars()
            .filter(|c| c.is_ascii_alphanumeric() || matches!(c, '-' | ' ' | '_' | '.'))
            .take(40)
            .collect();
        let spec = BlockSpec {
            protocol: block.protocol,
            port: block.port,
            remote: None,
            direction: Direction::Out,
            note,
        };
        spec.validate()?;
        Ok(spec)
    }

    fn protocol_word(&self) -> &'static str {
        if self.protocol == 6 { "tcp" } else { "udp" }
    }

    /// Human scope, for the confirmation dialog and audit log. States
    /// the all-applications reach every time, because that is the part
    /// a user coming from the Windows build would not expect.
    pub fn describe(&self) -> String {
        let peer = match &self.remote {
            Some(ip) => format!("{ip}:{}", self.port),
            None => format!("port {}", self.port),
        };
        format!(
            "{} {} {} (all applications)",
            self.direction.word(),
            self.protocol_word(),
            peer
        )
    }

    /// The state comment stored on the rule itself. The table/anchor is
    /// the only state store, so identity must round-trip through the
    /// rule text: `mics:block:out:tcp:443:203.0.113.7` (`-` = no peer).
    fn comment(&self, kind: &str) -> String {
        format!(
            "mics:{kind}:{}:{}:{}:{}",
            self.direction.word(),
            self.protocol_word(),
            self.port,
            self.remote
                .map(|ip| ip.to_string())
                .unwrap_or_else(|| "-".into())
        )
    }

    fn from_comment(comment: &str) -> Option<(String, BlockSpec)> {
        let mut parts = comment.split(':');
        if parts.next()? != "mics" {
            return None;
        }
        let kind = parts.next()?.to_string();
        if kind != "block" && kind != "allow" {
            return None;
        }
        let direction = match parts.next()? {
            "in" => Direction::In,
            "out" => Direction::Out,
            _ => return None,
        };
        let protocol = match parts.next()? {
            "tcp" => 6,
            "udp" => 17,
            _ => return None,
        };
        let port: u16 = parts.next()?.parse().ok()?;
        // The peer may itself contain ':' (IPv6): rejoin the remainder.
        let peer = parts.collect::<Vec<_>>().join(":");
        let remote = if peer == "-" || peer.is_empty() {
            None
        } else {
            Some(peer.parse().ok()?)
        };
        let spec = BlockSpec {
            protocol,
            port,
            remote,
            direction,
            note: String::new(),
        };
        spec.validate().ok()?;
        Some((kind, spec))
    }
}

/// What MICS currently enforces, read back from its own table/anchor.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct OwnedFirewallState {
    pub blocks: Vec<BlockSpec>,
    pub allows: Vec<BlockSpec>,
    pub default_deny_out: bool,
    /// Whether the table/anchor exists at all (false = never applied
    /// or already reset; both mean "we enforce nothing").
    pub present: bool,
}

impl OwnedFirewallState {
    fn upsert(list: &mut Vec<BlockSpec>, spec: &BlockSpec, present: bool) {
        list.retain(|existing| !same_rule(existing, spec));
        if present {
            list.push(spec.clone());
        }
        list.sort_by_key(|s| (s.direction.word(), s.protocol, s.port));
    }
}

/// Rule identity ignores the note: blocking the same peer twice under
/// two labels is one rule, and unblocking by either label removes it.
fn same_rule(a: &BlockSpec, b: &BlockSpec) -> bool {
    a.protocol == b.protocol
        && a.port == b.port
        && a.remote == b.remote
        && a.direction == b.direction
}

// --- Linux: nftables -------------------------------------------------------

/// Renders the complete `inet mics` table for a desired state.
///
/// The whole table is rewritten on every change and loaded as one
/// `nft -f -` transaction (`flush table` + chains + rules), so a
/// half-applied state cannot exist: nft either takes the document or
/// keeps the previous table. Chain priority 10 puts our chains after
/// the conventional filter priority 0 (ufw/firewalld): a `drop` here is
/// final even when they accepted, which is what makes a block compose
/// with them — and why default-deny, whose drop would override their
/// allows wholesale, is refused while they are active instead.
///
/// Default-deny-out keeps loopback, established/related, and DHCP
/// client traffic (losing the lease would take the LAN down with the
/// internet); DNS is **not** exempted — name resolution is outbound
/// traffic like any other, and exempting it would be a silent hole.
/// Allow rules are consulted before the drop; block rules before
/// allows, so an explicit block always wins.
pub fn render_nft_table(state: &OwnedFirewallState) -> String {
    let mut out = String::new();
    out.push_str(&format!("table inet {NFT_TABLE} {{\n"));
    for direction in [Direction::Out, Direction::In] {
        let hook = direction.word() == "out";
        let chain = if hook { "output" } else { "input" };
        let blocks: Vec<&BlockSpec> = state
            .blocks
            .iter()
            .filter(|s| s.direction == direction)
            .collect();
        let allows: Vec<&BlockSpec> = state
            .allows
            .iter()
            .filter(|s| s.direction == direction)
            .collect();
        let deny_here = hook && state.default_deny_out;
        if blocks.is_empty() && allows.is_empty() && !deny_here {
            continue;
        }
        out.push_str(&format!(
            " chain {chain} {{\n  type filter hook {chain} priority 10; policy accept;\n"
        ));
        // Explicit blocks first: the base exemptions below (loopback,
        // established, DHCP) must never resurrect a connection the user
        // explicitly blocked — an established flow to a blocked peer is
        // exactly the one-click block case.
        for spec in &blocks {
            out.push_str(&format!(
                "  {} drop comment \"{}\"\n",
                nft_match(spec),
                spec.comment("block")
            ));
        }
        if deny_here {
            out.push_str("  oifname \"lo\" accept comment \"mics:base\"\n");
            out.push_str("  ct state established,related accept comment \"mics:base\"\n");
            out.push_str("  udp sport 68 dport 67 accept comment \"mics:base-dhcp\"\n");
            out.push_str("  udp sport 546 dport 547 accept comment \"mics:base-dhcp6\"\n");
        }
        for spec in &allows {
            out.push_str(&format!(
                "  {} accept comment \"{}\"\n",
                nft_match(spec),
                spec.comment("allow")
            ));
        }
        if deny_here {
            out.push_str("  drop comment \"mics:default-deny-out\"\n");
        }
        out.push_str(" }\n");
    }
    out.push_str("}\n");
    out
}

fn nft_match(spec: &BlockSpec) -> String {
    let proto = spec.protocol_word();
    let port_field = match spec.direction {
        Direction::Out => "dport",
        Direction::In => "sport",
    };
    match &spec.remote {
        Some(IpAddr::V4(ip)) => {
            let addr_field = match spec.direction {
                Direction::Out => "ip daddr",
                Direction::In => "ip saddr",
            };
            format!("{addr_field} {ip} {proto} {port_field} {}", spec.port)
        }
        Some(IpAddr::V6(ip)) => {
            let addr_field = match spec.direction {
                Direction::Out => "ip6 daddr",
                Direction::In => "ip6 saddr",
            };
            format!("{addr_field} {ip} {proto} {port_field} {}", spec.port)
        }
        None => format!("{proto} {port_field} {}", spec.port),
    }
}

/// The atomic load document: flush our table, then redefine it. When
/// the desired state is empty the table is deleted outright instead —
/// "we enforce nothing" should leave no trace.
pub fn nft_load_document(state: &OwnedFirewallState) -> String {
    if state.blocks.is_empty() && state.allows.is_empty() && !state.default_deny_out {
        format!("delete table inet {NFT_TABLE}\n")
    } else {
        format!("flush table inet {NFT_TABLE}\n{}", render_nft_table(state))
    }
}

/// Parses `nft list table inet mics` output back into state, from the
/// rule comments alone. Foreign rules someone added to our table by
/// hand carry no `mics:` comment and are ignored here — and removed by
/// the next load, which is the documented cost of writing into a table
/// MICS owns.
pub fn parse_nft_table(text: &str) -> OwnedFirewallState {
    let mut state = OwnedFirewallState {
        present: text.contains(&format!("table inet {NFT_TABLE}")),
        ..Default::default()
    };
    for line in text.lines() {
        let Some(comment) = extract_quoted(line, "comment \"") else {
            continue;
        };
        if comment == "mics:default-deny-out" {
            state.default_deny_out = true;
        } else if let Some((kind, spec)) = BlockSpec::from_comment(&comment) {
            match kind.as_str() {
                "block" => OwnedFirewallState::upsert(&mut state.blocks, &spec, true),
                "allow" => OwnedFirewallState::upsert(&mut state.allows, &spec, true),
                _ => {}
            }
        }
    }
    state
}

fn extract_quoted<'a>(line: &'a str, marker: &str) -> Option<String> {
    let start = line.find(marker)? + marker.len();
    let rest = &line[start..];
    let end = rest.find('"')?;
    Some(rest[..end].to_string())
}

// --- macOS: pf anchor ------------------------------------------------------

/// Renders the pf anchor rules for a desired state.
///
/// pf is stateful by default for `pass` rules, so established traffic
/// needs no explicit rule; loopback is passed explicitly before the
/// default-deny drop, and DHCP client ports with it, mirroring the
/// nftables exemptions. `quick` makes the first match final, so order
/// is the policy: blocks, then allows, then default-deny. Each rule
/// carries its state comment as a pf `label`, which `pfctl -a <anchor>
/// -sr` prints back for [`parse_pf_anchor`].
pub fn render_pf_anchor(state: &OwnedFirewallState) -> String {
    let mut out = String::new();
    out.push_str("# MICS-owned pf anchor — regenerated by the privileged helper.\n");
    out.push_str("# Manual edits are overwritten; remove via firewall.reset.\n");
    // Blocks before the base passes, as in the nft table: `quick`
    // makes the first match final, so a loopback/DHCP pass first would
    // silently exempt an explicitly blocked peer.
    for spec in &state.blocks {
        out.push_str(&format!(
            "block drop {} quick {} label \"{}\"\n",
            spec.direction.word(),
            pf_match(spec),
            spec.comment("block")
        ));
    }
    if state.default_deny_out {
        out.push_str("pass out quick on lo0 all label \"mics:base\"\n");
        out.push_str("pass out quick proto udp from port 68 to port 67 label \"mics:base-dhcp\"\n");
        out.push_str(
            "pass out quick proto udp from port 546 to port 547 label \"mics:base-dhcp6\"\n",
        );
    }
    for spec in &state.allows {
        out.push_str(&format!(
            "pass {} quick {} label \"{}\"\n",
            spec.direction.word(),
            pf_match(spec),
            spec.comment("allow")
        ));
    }
    if state.default_deny_out {
        out.push_str("block drop out quick all label \"mics:default-deny-out\"\n");
    }
    out
}

fn pf_match(spec: &BlockSpec) -> String {
    let proto = spec.protocol_word();
    match (&spec.remote, spec.direction) {
        (Some(ip), Direction::Out) => format!("proto {proto} to {ip} port {}", spec.port),
        (Some(ip), Direction::In) => format!("proto {proto} from {ip} port {}", spec.port),
        (None, Direction::Out) => format!("proto {proto} to port {}", spec.port),
        (None, Direction::In) => format!("proto {proto} from port {}", spec.port),
    }
}

/// Parses `pfctl -a com.kullworks.mics -sr` output (labels included)
/// back into state.
pub fn parse_pf_anchor(text: &str) -> OwnedFirewallState {
    let mut state = OwnedFirewallState {
        present: !text.trim().is_empty(),
        ..Default::default()
    };
    for line in text.lines() {
        let Some(label) = extract_quoted(line, "label \"") else {
            continue;
        };
        if label == "mics:default-deny-out" {
            state.default_deny_out = true;
        } else if let Some((kind, spec)) = BlockSpec::from_comment(&label) {
            match kind.as_str() {
                "block" => OwnedFirewallState::upsert(&mut state.blocks, &spec, true),
                "allow" => OwnedFirewallState::upsert(&mut state.allows, &spec, true),
                _ => {}
            }
        }
    }
    state
}

/// Whether `/etc/pf.conf` actually evaluates our anchor. A loaded
/// anchor that the main ruleset never references filters nothing, so
/// the helper refuses to load rules until the install step has added
/// the reference (see `packaging/macos/`).
pub fn pf_conf_references_anchor(pf_conf: &str) -> bool {
    pf_conf.lines().any(|line| {
        let line = line.trim();
        !line.starts_with('#')
            && line.starts_with("anchor")
            && line.contains(&format!("\"{PF_ANCHOR}\""))
    })
}

// --- Helper-side apply -----------------------------------------------------


/// Where the desired firewall state persists across reboots (Linux).
/// The nft table itself is runtime-only: without this file a reboot
/// silently drops every block and default-deny while the UI still
/// shows them configured. `MICS_FIREWALL_STATE` is the test hook.
/// The packaged unit creates the directory (`StateDirectory=mics`);
/// persistence is skipped (not faked) when the directory does not
/// exist, e.g. a dev helper-console run or a unit test.
pub fn state_path() -> std::path::PathBuf {
    if let Ok(path) = std::env::var("MICS_FIREWALL_STATE") {
        if !path.trim().is_empty() {
            return std::path::PathBuf::from(path);
        }
    }
    std::path::PathBuf::from("/var/lib/mics/firewall-state.json")
}

fn persist_state(state: &OwnedFirewallState) -> Result<()> {
    let path = state_path();
    let Some(dir) = path.parent() else { return Ok(()) };
    if !dir.is_dir() {
        return Ok(());
    }
    if state.blocks.is_empty() && state.allows.is_empty() && !state.default_deny_out {
        match std::fs::remove_file(&path) {
            Ok(()) => return Ok(()),
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => return Ok(()),
            Err(e) => return Err(e).map_err(|e| anyhow::anyhow!("remove {}: {e}", path.display())),
        }
    }
    let mut stored = state.clone();
    stored.present = true;
    let text = serde_json::to_string(&stored)?;
    let temp = dir.join(format!(".firewall-state.{}.tmp", std::process::id()));
    {
        use std::io::Write;
        let mut file = std::fs::File::create(&temp)
            .map_err(|e| anyhow::anyhow!("write {}: {e}", temp.display()))?;
        file.write_all(text.as_bytes())?;
        file.sync_all()?;
    }
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        let _ = std::fs::set_permissions(&temp, std::fs::Permissions::from_mode(0o600));
    }
    std::fs::rename(&temp, &path)
        .map_err(|e| anyhow::anyhow!("replace {}: {e}", path.display()))?;
    Ok(())
}

fn persisted_state() -> Option<OwnedFirewallState> {
    let text = std::fs::read_to_string(state_path()).ok()?;
    let state: OwnedFirewallState = serde_json::from_str(&text).ok()?;
    // A state file is root-written, but validate anyway: a corrupt or
    // hand-edited file must not become rules nobody asked for.
    for spec in state.blocks.iter().chain(state.allows.iter()) {
        spec.validate().ok()?;
    }
    Some(state)
}

/// Helper startup (Linux, root): re-apply the persisted state when the
/// runtime table is gone (the reboot case). When the table is present
/// it is the truth and the file is re-synced from it. Returns true
/// when rules were (re)loaded.
pub fn restore_persisted(os: &str, runner: &dyn CommandRunner) -> Result<bool> {
    if os != "linux" {
        return Ok(false);
    }
    let Some(saved) = persisted_state() else {
        return Ok(false);
    };
    if saved.blocks.is_empty() && saved.allows.is_empty() && !saved.default_deny_out {
        return Ok(false);
    }
    let live = read_state(os, runner)?;
    if live.present {
        persist_state(&live)?;
        return Ok(false);
    }
    write_state(os, &saved, runner)?;
    Ok(true)
}

/// Which policy-owning managers are active, asked in ways that work
/// inside the helper's sandbox (where `ufw status` cannot take its
/// lock and would report "unknown", silently allowing default-deny
/// to fight ufw). ufw records its switch in /etc/ufw/ufw.conf;
/// firewalld is a systemd unit. `systemctl is-active` goes through
/// the runner so this is unit-testable.
pub fn active_policy_managers(runner: &dyn CommandRunner) -> Vec<&'static str> {
    let mut active = Vec::new();
    let ufw_conf = std::fs::read_to_string("/etc/ufw/ufw.conf").unwrap_or_default();
    let ufw_enabled = ufw_conf.lines().any(|line| {
        let line = line.trim();
        line.eq_ignore_ascii_case("ENABLED=yes")
    });
    let unit_active = |unit: &str| {
        runner
            .run("systemctl", &["is-active", unit], None)
            .map(|out| out.success && out.stdout.trim() == "active")
            .unwrap_or(false)
    };
    if ufw_enabled || unit_active("ufw") {
        active.push("ufw");
    }
    if unit_active("firewalld") {
        active.push("firewalld");
    }
    active
}

fn read_state(os: &str, runner: &dyn CommandRunner) -> Result<OwnedFirewallState> {
    match os {
        "linux" => {
            let out = runner.run("nft", &["list", "table", "inet", NFT_TABLE], None)?;
            if !out.success {
                // No table yet is a state, not an error — but only when
                // nft itself answered. A missing nft binary is an error
                // the user must see (spawn failure already returned Err).
                if out.stderr.contains("No such file or directory")
                    || out.stderr.contains("does not exist")
                {
                    return Ok(OwnedFirewallState::default());
                }
                bail!(
                    "nft list table inet {NFT_TABLE} failed: {}",
                    out.stderr.trim()
                );
            }
            Ok(parse_nft_table(&out.stdout))
        }
        "macos" => {
            let out = runner.run("pfctl", &["-a", PF_ANCHOR, "-sr"], None)?;
            if out.success {
                return Ok(parse_pf_anchor(&out.stdout));
            }
            // pf disabled (or the anchor never loaded) makes pfctl
            // refuse; the persisted anchor file is then the state the
            // next pf.conf load will enforce, and reporting it beats
            // reporting an error that hides existing blocks.
            let persisted = std::fs::read_to_string(PF_ANCHOR_FILE).unwrap_or_default();
            if persisted.trim().is_empty() {
                return Ok(OwnedFirewallState::default());
            }
            Ok(parse_pf_anchor(&persisted))
        }
        other => bail!("firewall enforcement is not implemented for {other}"),
    }
}

fn write_state(os: &str, state: &OwnedFirewallState, runner: &dyn CommandRunner) -> Result<()> {
    match os {
        "linux" => {
            // `add table` first so the flush in the load document has a
            // table to flush on first use; both steps are idempotent.
            run_checked(runner, "nft", &["add", "table", "inet", NFT_TABLE], None)?;
            let document = nft_load_document(state);
            run_checked(runner, "nft", &["-f", "-"], Some(&document))?;
            // The table is runtime-only; persist the desired state so
            // the helper can re-apply it after a reboot instead of
            // silently enforcing nothing.
            persist_state(state)?;
            Ok(())
        }
        "macos" => {
            let pf_conf = std::fs::read_to_string("/etc/pf.conf").unwrap_or_default();
            if !pf_conf_references_anchor(&pf_conf) {
                bail!(
                    "/etc/pf.conf does not reference the {PF_ANCHOR} anchor, so \
                     loaded rules would filter nothing. Run the install step in \
                     packaging/macos (adds the anchor reference with a backup) \
                     and retry"
                );
            }
            // pf disabled means loaded rules filter nothing. Refuse
            // BEFORE persisting/loading: the previous order changed
            // the machine and then reported failure, so the UI showed
            // "not applied" for rules that would bite at next enable.
            // Enabling pf is the user's switch; the helper does not
            // flip it unasked.
            let info = runner.run("pfctl", &["-s", "info"], None)?;
            let pf_enabled = parse_pf_info(&info.stdout) == Some(true);
            let enforcing =
                !state.blocks.is_empty() || !state.allows.is_empty() || state.default_deny_out;
            // Removing the last rule must work with pf disabled too:
            // only a state that claims to enforce something is refused.
            if enforcing && !pf_enabled {
                bail!(
                    "pf is disabled, so {PF_ANCHOR} rules would filter \
                     nothing and none were loaded. Enable it with \
                     `sudo pfctl -e` (the helper does not flip the system \
                     switch unasked), then retry"
                );
            }
            let rules = render_pf_anchor(state);
            // Persist first, then load: a reboot must not silently drop
            // enforcement the UI still shows, and a failed load leaves
            // the file for the next pf.conf load to pick up.
            if let Some(dir) = std::path::Path::new(PF_ANCHOR_FILE).parent() {
                let _ = std::fs::create_dir_all(dir);
            }
            std::fs::write(PF_ANCHOR_FILE, &rules)
                .map_err(|e| anyhow::anyhow!("write {PF_ANCHOR_FILE}: {e}"))?;
            #[cfg(unix)]
            {
                use std::os::unix::fs::PermissionsExt;
                let _ = std::fs::set_permissions(
                    PF_ANCHOR_FILE,
                    std::fs::Permissions::from_mode(0o644),
                );
            }
            if pf_enabled {
                run_checked(runner, "pfctl", &["-a", PF_ANCHOR, "-f", "-"], Some(&rules))?;
            }
            Ok(())
        }
        other => bail!("firewall enforcement is not implemented for {other}"),
    }
}

/// Helper-side: current MICS-owned state.
pub fn owned_status(os: &str, runner: &dyn CommandRunner) -> Result<OwnedFirewallState> {
    read_state(os, runner)
}

/// Helper-side: add/remove one block, preserving the rest of the state.
pub fn apply_block(
    os: &str,
    spec: &BlockSpec,
    present: bool,
    runner: &dyn CommandRunner,
) -> Result<()> {
    spec.validate()?;
    let mut state = read_state(os, runner)?;
    OwnedFirewallState::upsert(&mut state.blocks, spec, present);
    write_state(os, &state, runner)
}

/// Helper-side: add/remove one allow exception.
pub fn apply_allow(
    os: &str,
    spec: &BlockSpec,
    present: bool,
    runner: &dyn CommandRunner,
) -> Result<()> {
    spec.validate()?;
    let mut state = read_state(os, runner)?;
    OwnedFirewallState::upsert(&mut state.allows, spec, present);
    write_state(os, &state, runner)
}

/// Helper-side: outbound default-deny on/off.
///
/// On Linux, refused while ufw or firewalld is active: they own the
/// default policy, and our drop chain (priority 10, after their filter
/// chains) would override every allow they granted — SSH included —
/// without their UI showing why. The honest options are theirs
/// (`ufw default deny outgoing`) or disabling them; MICS will not fight
/// another manager for the policy. Block rules still compose.
pub fn apply_default_deny(os: &str, enabled: bool, runner: &dyn CommandRunner) -> Result<()> {
    if os == "linux" && enabled {
        if let Some(manager) = active_policy_managers(runner).first() {
            bail!(
                "{manager} is active and owns the default policy on this machine; \
                 MICS default-deny would silently override its allow rules. \
                 Set the outgoing default in {manager} instead, or disable it and \
                 retry. Individual MICS block rules still work alongside it"
            );
        }
    }
    let mut state = read_state(os, runner)?;
    state.default_deny_out = enabled;
    write_state(os, &state, runner)
}

/// Helper-side: remove every MICS firewall object, nothing else.
pub fn apply_reset(os: &str, runner: &dyn CommandRunner) -> Result<()> {
    match os {
        "linux" => {
            let out = runner.run("nft", &["delete", "table", "inet", NFT_TABLE], None)?;
            if !out.success
                && !out.stderr.contains("No such file or directory")
                && !out.stderr.contains("does not exist")
            {
                bail!(
                    "nft delete table inet {NFT_TABLE} failed: {}",
                    out.stderr.trim()
                );
            }
            persist_state(&OwnedFirewallState::default())?;
            Ok(())
        }
        "macos" => {
            // Flush the live anchor; pf being disabled is not a
            // reason to keep the persisted rules.
            let out = runner.run("pfctl", &["-a", PF_ANCHOR, "-F", "rules"], None)?;
            if !out.success && !out.stderr.to_lowercase().contains("not enabled") {
                bail!(
                    "pfctl -a {PF_ANCHOR} -F rules failed: {}",
                    out.stderr.trim()
                );
            }
            // Truncate, never delete: /etc/pf.conf carries
            // `load anchor ... from "<PF_ANCHOR_FILE>"`, and a missing
            // file makes every later pf.conf load (boot included)
            // fail. An empty anchor is the removed state.
            if let Some(dir) = std::path::Path::new(PF_ANCHOR_FILE).parent() {
                let _ = std::fs::create_dir_all(dir);
            }
            std::fs::write(
                PF_ANCHOR_FILE,
                "# MICS-owned pf anchor — empty (firewall.reset).\n",
            )
            .map_err(|e| anyhow::anyhow!("write {PF_ANCHOR_FILE}: {e}"))?;
            Ok(())
        }
        other => bail!("firewall enforcement is not implemented for {other}"),
    }
}

#[cfg(test)]
mod enforcement_tests {
    use super::*;
    use crate::platform::unix::helper::ToolOutput;
    use std::sync::Mutex;

    fn spec(port: u16, remote: Option<&str>) -> BlockSpec {
        BlockSpec {
            protocol: 6,
            port,
            remote: remote.map(|ip| ip.parse().unwrap()),
            direction: Direction::Out,
            note: String::new(),
        }
    }

    #[test]
    fn spec_validation_bounds_the_closed_set() {
        assert!(spec(443, None).validate().is_ok());
        assert!(
            spec(0, None).validate().is_err(),
            "port 0 = block everything"
        );
        let mut icmp = spec(443, None);
        icmp.protocol = 1;
        assert!(icmp.validate().is_err());
        let mut smuggled = spec(443, None);
        smuggled.note = "x\"\ndrop".into();
        assert!(smuggled.validate().is_err());
    }

    #[test]
    fn nft_table_round_trips_through_comments() {
        let state = OwnedFirewallState {
            blocks: vec![spec(443, Some("203.0.113.7")), spec(53, None)],
            allows: vec![spec(8443, None)],
            default_deny_out: true,
            present: true,
        };
        let rendered = render_nft_table(&state);
        assert!(rendered.contains("table inet mics"), "{rendered}");
        assert!(
            rendered.contains("ip daddr 203.0.113.7 tcp dport 443 drop"),
            "{rendered}"
        );
        assert!(
            rendered.contains("ct state established,related accept"),
            "{rendered}"
        );
        // Simulate `nft list table` echoing our document back.
        let parsed = parse_nft_table(&rendered);
        assert_eq!(parsed.blocks.len(), 2);
        assert_eq!(parsed.allows.len(), 1);
        assert!(parsed.default_deny_out);
        assert!(parsed.present);
        assert!(
            parsed
                .blocks
                .iter()
                .any(|b| b.port == 443 && b.remote == Some("203.0.113.7".parse().unwrap()))
        );
    }

    #[test]
    fn nft_ipv6_peer_round_trips() {
        let state = OwnedFirewallState {
            blocks: vec![spec(443, Some("2001:db8::1"))],
            ..Default::default()
        };
        let rendered = render_nft_table(&state);
        assert!(
            rendered.contains("ip6 daddr 2001:db8::1 tcp dport 443"),
            "{rendered}"
        );
        let parsed = parse_nft_table(&rendered);
        assert_eq!(
            parsed.blocks[0].remote,
            Some("2001:db8::1".parse().unwrap())
        );
    }

    #[test]
    fn explicit_blocks_come_before_base_exemptions() {
        // An established flow to a blocked peer must still drop:
        // the ct-established accept must not precede block rules.
        let state = OwnedFirewallState {
            blocks: vec![spec(443, None)],
            default_deny_out: true,
            present: true,
            ..Default::default()
        };
        let rendered = render_nft_table(&state);
        assert!(
            rendered.find("tcp dport 443 drop").unwrap()
                < rendered.find("ct state established").unwrap(),
            "{rendered}"
        );
        let pf = render_pf_anchor(&state);
        assert!(
            pf.find("block drop out").unwrap() < pf.find("pass out quick on lo0").unwrap(),
            "{pf}"
        );
    }

    #[test]
    fn empty_state_deletes_the_table() {
        assert_eq!(
            nft_load_document(&OwnedFirewallState::default()),
            "delete table inet mics\n"
        );
        let doc = nft_load_document(&OwnedFirewallState {
            blocks: vec![spec(443, None)],
            ..Default::default()
        });
        assert!(doc.starts_with("flush table inet mics\n"), "{doc}");
    }

    #[test]
    fn pf_anchor_round_trips_and_orders_blocks_first() {
        let state = OwnedFirewallState {
            blocks: vec![spec(443, Some("203.0.113.7"))],
            allows: vec![spec(8443, None)],
            default_deny_out: true,
            present: true,
        };
        let rendered = render_pf_anchor(&state);
        assert!(
            rendered.contains("block drop out quick proto tcp to 203.0.113.7 port 443"),
            "{rendered}"
        );
        assert!(
            rendered.find("mics:block").unwrap() < rendered.find("mics:allow").unwrap()
                && rendered.find("mics:allow").unwrap()
                    < rendered.find("mics:default-deny-out").unwrap(),
            "{rendered}"
        );
        let parsed = parse_pf_anchor(&rendered);
        assert_eq!(parsed.blocks.len(), 1);
        assert_eq!(parsed.allows.len(), 1);
        assert!(parsed.default_deny_out);
    }

    #[test]
    fn pf_conf_anchor_reference_is_checked() {
        assert!(pf_conf_references_anchor(
            "anchor \"com.kullworks.mics\"\nload anchor \"com.kullworks.mics\" from \"/etc/pf.anchors/com.kullworks.mics\"\n"
        ));
        assert!(!pf_conf_references_anchor(
            "# anchor \"com.kullworks.mics\"\n"
        ));
        assert!(!pf_conf_references_anchor("anchor \"com.apple/*\"\n"));
    }

    /// Records argv + stdin and answers `nft list table` from a canned
    /// state, so apply_* is exercised without root or nft.
    struct FakeRunner {
        calls: Mutex<Vec<(String, Vec<String>, Option<String>)>>,
        list_output: String,
    }

    impl CommandRunner for FakeRunner {
        fn run(&self, program: &str, args: &[&str], stdin: Option<&str>) -> Result<ToolOutput> {
            self.calls.lock().unwrap().push((
                program.to_string(),
                args.iter().map(|a| a.to_string()).collect(),
                stdin.map(|s| s.to_string()),
            ));
            let stdout = if args.first() == Some(&"list") {
                self.list_output.clone()
            } else {
                String::new()
            };
            Ok(ToolOutput {
                success: true,
                stdout,
                stderr: String::new(),
            })
        }
    }

    #[test]
    fn apply_block_loads_one_atomic_document() {
        let runner = FakeRunner {
            calls: Mutex::new(Vec::new()),
            list_output: String::new(),
        };
        apply_block("linux", &spec(443, None), true, &runner).unwrap();
        let calls = runner.calls.lock().unwrap();
        // list (state) -> add table -> nft -f - with the document.
        assert_eq!(calls.len(), 3, "{calls:?}");
        assert_eq!(calls[2].0, "nft");
        assert_eq!(calls[2].1, vec!["-f".to_string(), "-".to_string()]);
        let document = calls[2].2.as_deref().unwrap();
        assert!(document.contains("tcp dport 443 drop"), "{document}");
        // No shell anywhere: program is nft itself, args are fixed.
        assert!(calls.iter().all(|(program, _, _)| program == "nft"));
    }

    #[test]
    fn unblock_of_absent_rule_still_succeeds() {
        let runner = FakeRunner {
            calls: Mutex::new(Vec::new()),
            list_output: String::new(),
        };
        apply_block("linux", &spec(443, None), false, &runner).unwrap();
    }
}
