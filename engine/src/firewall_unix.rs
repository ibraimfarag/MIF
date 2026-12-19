//! Firewall on unix: the same dispatcher-facing API as the Windows
//! COM/WFP module, backed by the privileged helper's nftables table /
//! pf anchor (`platform::unix::firewall` + `platform::unix::helper`).
//!
//! Honest differences, stated where the caller can see them:
//! * a block matches protocol + peer port (+ peer address) for **all**
//!   applications — nftables/pf cannot name an image, so a spec that
//!   only names an app is refused, never widened silently;
//! * country blocks are not implemented on unix yet;
//! * when the helper is not installed, every mutation fails naming
//!   that fact (the helper's own error), and status answers `unknown`
//!   with `needs_elevation` — never an empty list dressed as "off".

use anyhow::{bail, Result};
use serde::{Deserialize, Serialize};

use crate::platform::unix::firewall::{BlockSpec, Direction, OwnedFirewallState};
use crate::platform::unix::helper::{self, UnixOp};

pub const RULE_PREFIX: &str = "MICS-";
pub const RULE_GROUP: &str = "MI CS";

/// One rule as the UI lists it (same shape as Windows).
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct FirewallRule {
    pub name: String,
    pub enabled: bool,
    pub direction: String,
    pub action: String,
    pub remote_ip: String,
    pub local_port: String,
    pub remote_port: String,
}

/// A rule the UI asks to add (same shape as Windows).
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct AddRuleRequest {
    pub name: String,
    pub direction: String, // in | out
    pub action: String,    // allow | block
    #[serde(default)]
    pub protocol: Option<String>,
    #[serde(default)]
    pub remote_ip: Option<String>,
    #[serde(default)]
    pub local_port: Option<String>,
    #[serde(default)]
    pub remote_port: Option<String>,
    #[serde(default)]
    pub program: Option<String>,
}

/// The owned state, through the helper. `None` when the helper cannot
/// be asked (not installed / not running).
fn owned_state() -> Result<OwnedFirewallState> {
    let data = helper::call(&UnixOp::FirewallStatus)?;
    serde_json::from_value(data)
        .map_err(|e| anyhow::anyhow!("the privileged helper sent a status we cannot read: {e}"))
}

fn protocol_number(word: Option<&str>) -> Result<u8> {
    match word.map(str::to_ascii_lowercase).as_deref() {
        Some("tcp") | Some("6") => Ok(6),
        Some("udp") | Some("17") => Ok(17),
        _ => bail!(
            "a unix firewall rule needs protocol tcp or udp (nftables/pf port rules \
             cannot express \"any protocol\")"
        ),
    }
}

fn spec_for(req: &AddRuleRequest) -> Result<BlockSpec> {
    if req.program.is_some() {
        bail!(
            "per-application firewall rules are not expressible on this platform \
             (nftables/pf cannot match an image path); block by protocol + port instead"
        );
    }
    if !matches!(req.direction.as_str(), "in" | "out") {
        bail!("a unix firewall rule direction is in or out, not {:?}", req.direction);
    }
    if !matches!(req.action.as_str(), "allow" | "block") {
        bail!("a unix firewall rule action is allow or block, not {:?}", req.action);
    }
    // The spec's port is the peer port. An inbound rule naming only a
    // local port (protect my ssh server) is a different match
    // (dport, not sport) that this spec cannot express; refusing it
    // beats silently blocking the peer port instead.
    if req.direction == "in"
        && req.remote_port.as_deref().is_none_or(|p| p.trim().is_empty())
        && req.local_port.as_deref().is_some_and(|p| !p.trim().is_empty())
    {
        bail!(
            "an inbound unix firewall rule matches the peer port;              local-port (server) rules are not expressible yet"
        );
    }
    let port = req
        .remote_port
        .as_deref()
        .or(req.local_port.as_deref())
        .and_then(|p| p.trim().parse::<u16>().ok())
        .filter(|p| *p != 0)
        .ok_or_else(|| {
            anyhow::anyhow!("a unix firewall rule needs one port (remote_port or local_port)")
        })?;
    let remote = match req.remote_ip.as_deref().map(str::trim) {
        None | Some("") | Some("*") | Some("any") => None,
        Some(ip) => Some(
            ip.parse()
                .map_err(|_| anyhow::anyhow!("remote_ip {ip:?} is not one IP address"))?,
        ),
    };
    let spec = BlockSpec {
        protocol: protocol_number(req.protocol.as_deref())?,
        port,
        remote,
        direction: if req.direction == "in" {
            Direction::In
        } else {
            Direction::Out
        },
        note: req
            .name
            .chars()
            .filter(|c| c.is_ascii_alphanumeric() || matches!(c, '-' | ' ' | '_' | '.'))
            .take(40)
            .collect(),
    };
    spec.validate()?;
    Ok(spec)
}

pub struct FirewallManager;

impl FirewallManager {
    pub async fn set_default_deny_outbound(enabled: bool) -> Result<()> {
        helper::call(&UnixOp::FirewallDefaultDeny { enabled }).map(|_| ())
    }

    /// True only when our table/anchor says default-deny is on. When
    /// the helper cannot be asked this is an error, not `false`:
    /// "unknown" and "off" must not look the same.
    pub async fn is_default_deny_enabled() -> Result<bool> {
        Ok(owned_state()?.default_deny_out)
    }

    /// The rules MI CS owns, read back from its own table/anchor.
    pub async fn list_rules() -> Result<Vec<FirewallRule>> {
        let state = owned_state()?;
        let mut rules = Vec::new();
        for (action, specs) in [("block", &state.blocks), ("allow", &state.allows)] {
            for spec in specs {
                rules.push(FirewallRule {
                    // The name is the removal key, so it must carry
                    // the whole spec identity — including the peer
                    // address, or removing a narrowed block would
                    // unblock a wider spec and leave the rule live.
                    name: format!(
                        "{RULE_PREFIX}{action}-{}-{}-{}{}",
                        if spec.direction == Direction::In { "in" } else { "out" },
                        if spec.protocol == 6 { "tcp" } else { "udp" },
                        spec.port,
                        spec.remote
                            .map(|ip| format!("-{ip}"))
                            .unwrap_or_default()
                    ),
                    enabled: true,
                    direction: if spec.direction == Direction::In {
                        "in".into()
                    } else {
                        "out".into()
                    },
                    action: action.into(),
                    remote_ip: spec
                        .remote
                        .map(|ip| ip.to_string())
                        .unwrap_or_else(|| "any".into()),
                    local_port: "any".into(),
                    remote_port: spec.port.to_string(),
                });
            }
        }
        rules.sort_by(|a, b| a.name.cmp(&b.name));
        Ok(rules)
    }

    pub async fn add_rule(req: &AddRuleRequest) -> Result<String> {
        let spec = spec_for(req)?;
        let op = if req.action == "allow" {
            UnixOp::FirewallAllow { spec }
        } else {
            UnixOp::FirewallBlock { spec }
        };
        helper::call(&op)?;
        Ok(req.name.clone())
    }

    /// Removal is by the name `list_rules` printed
    /// (`MICS-block-out-tcp-443`): the spec is recovered from the name
    /// and unblocked through the helper. A name that does not parse
    /// is refused, not guessed at.
    pub async fn remove_rule(name: &str) -> Result<()> {
        let spec = parse_rule_name(name)?;
        let op = if name.contains("-allow-") {
            UnixOp::FirewallUnallow { spec }
        } else {
            UnixOp::FirewallUnblock { spec }
        };
        helper::call(&op).map(|_| ())
    }

    pub async fn block_country(_cc: &str) -> Result<String> {
        bail!(
            "country blocks are not implemented on this platform yet; \
             block by protocol + port, or use default-deny with allow rules"
        )
    }
}

fn parse_rule_name(name: &str) -> Result<BlockSpec> {
    let rest = name
        .strip_prefix(RULE_PREFIX)
        .ok_or_else(|| anyhow::anyhow!("{name:?} is not a MI CS rule name"))?;
    let mut parts = rest.split('-');
    let _action = parts.next();
    let direction = match parts.next() {
        Some("in") => Direction::In,
        Some("out") => Direction::Out,
        _ => bail!("{name:?} is not a MI CS rule name"),
    };
    let protocol = match parts.next() {
        Some("tcp") => 6,
        Some("udp") => 17,
        _ => bail!("{name:?} is not a MI CS rule name"),
    };
    let port: u16 = parts
        .next()
        .and_then(|p| p.parse().ok())
        .ok_or_else(|| anyhow::anyhow!("{name:?} is not a MI CS rule name"))?;
    let rest: Vec<&str> = parts.collect();
    let remote = if rest.is_empty() {
        None
    } else {
        Some(
            rest.join("-")
                .parse()
                .map_err(|_| anyhow::anyhow!("{name:?} is not a MI CS rule name"))?,
        )
    };
    let spec = BlockSpec {
        protocol,
        port,
        remote,
        direction,
        note: String::new(),
    };
    spec.validate()?;
    Ok(spec)
}

/// The `fw.wfp.*` surface, unix form. The name stays (the UI speaks
/// it); the objects are our nftables table / pf anchor.
pub mod wfp {
    use super::*;

    /// What a one-click block asks about (same shape as Windows).
    #[derive(Debug, Clone, Serialize, Deserialize)]
    pub struct FilterSpec {
        pub app: Option<String>,
        pub port: Option<u16>,
        pub protocol: Option<u8>,
        pub note: Option<String>,
    }

    #[derive(Debug, Clone, Serialize, Deserialize)]
    pub struct WfpStatus {
        pub sublayer: bool,
        pub filters: usize,
        pub names: Vec<String>,
        pub needs_elevation: bool,
        pub detail: String,
    }

    #[derive(Debug, Clone, Serialize, Deserialize)]
    pub struct BlockOutcome {
        pub key: String,
        pub added: bool,
        pub filters: usize,
    }

    #[derive(Debug, Clone, Serialize, Deserialize)]
    pub struct UnblockOutcome {
        pub removed: bool,
        pub filters: usize,
    }

    /// Shape check only, as on Windows: a spec with neither app nor
    /// port can never be written. The app-only refusal happens in
    /// `block`, where the sentence can name the real reason.
    pub fn validate(spec: &FilterSpec) -> Result<()> {
        if spec.app.is_none() && spec.port.is_none() {
            bail!("a block needs an application or a port");
        }
        if let Some(protocol) = spec.protocol
            && !matches!(protocol, 6 | 17)
        {
            bail!("protocol must be 6 (tcp) or 17 (udp), not {protocol}");
        }
        Ok(())
    }

    fn block_spec(spec: &FilterSpec) -> Result<BlockSpec> {
        validate(spec)?;
        let Some(port) = spec.port.filter(|p| *p != 0) else {
            bail!(
                "per-application blocking is not expressible on this platform \
                 (nftables/pf cannot match an image path); the block needs the \
                 connection's peer port, and then matches that port for all applications"
            );
        };
        let note: String = spec
            .note
            .clone()
            .unwrap_or_default()
            .chars()
            .filter(|c| c.is_ascii_alphanumeric() || matches!(c, '-' | ' ' | '_'))
            .take(40)
            .collect();
        let block = BlockSpec {
            protocol: spec.protocol.unwrap_or(6),
            port,
            remote: None,
            direction: Direction::Out,
            note,
        };
        block.validate()?;
        Ok(block)
    }

    pub struct WfpManager;

    impl WfpManager {
        pub async fn status() -> Result<WfpStatus> {
            match owned_state() {
                Ok(state) => Ok(WfpStatus {
                    sublayer: state.present,
                    filters: state.blocks.len() + state.allows.len(),
                    names: state
                        .blocks
                        .iter()
                        .map(|s| format!("block {} {}", s.protocol, s.port))
                        .collect(),
                    needs_elevation: false,
                    detail: if state.present {
                        "the MI CS firewall table/anchor is present".into()
                    } else {
                        "no MI CS firewall table/anchor yet".into()
                    },
                }),
                Err(e) => Ok(WfpStatus {
                    sublayer: false,
                    filters: 0,
                    names: Vec::new(),
                    needs_elevation: true,
                    detail: format!("{e:#}"),
                }),
            }
        }

        pub async fn block(spec: &FilterSpec) -> Result<BlockOutcome> {
            let block = block_spec(spec)?;
            let before = owned_state().map(|s| s.blocks.len()).unwrap_or(0);
            helper::call(&UnixOp::FirewallBlock { spec: block })?;
            let filters = owned_state().map(|s| s.blocks.len()).unwrap_or(0);
            Ok(BlockOutcome {
                key: format!("unix:{}:{}", spec.protocol.unwrap_or(6), spec.port.unwrap_or(0)),
                added: filters > before,
                filters,
            })
        }

        pub async fn unblock(spec: &FilterSpec) -> Result<UnblockOutcome> {
            let block = block_spec(spec)?;
            let before = owned_state().map(|s| s.blocks.len()).unwrap_or(0);
            helper::call(&UnixOp::FirewallUnblock { spec: block })?;
            let filters = owned_state().map(|s| s.blocks.len()).unwrap_or(0);
            Ok(UnblockOutcome {
                removed: filters < before,
                filters,
            })
        }

        pub async fn reset() -> Result<usize> {
            let before = owned_state()
                .map(|s| s.blocks.len() + s.allows.len())
                .unwrap_or(0);
            helper::call(&UnixOp::FirewallReset)?;
            Ok(before)
        }
    }
}

/// The tamper watch, unix form: there is no persistent-object record
/// to compare yet, so the honest answer is whether the helper can be
/// asked at all. `unknown` is never an alarm and never "guarded".
pub mod watch {
    use super::*;
    use serde::{Deserialize, Serialize};

    #[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
    #[serde(rename_all = "lowercase")]
    pub enum WatchState {
        Clear,
        Unrecorded,
        Guarded,
        Tampered,
        Unknown,
    }

    #[derive(Debug, Clone, Serialize, Deserialize)]
    pub struct WatchReport {
        pub state: WatchState,
        pub recorded: usize,
        pub live: usize,
        pub missing: Vec<String>,
        pub extra: Vec<String>,
        pub sublayer: bool,
        pub needs_elevation: bool,
        pub detail: String,
        pub at: i64,
        pub alerted_at: i64,
    }

    pub fn poll() -> Result<WatchReport> {
        let at = chrono::Utc::now().timestamp();
        match owned_state() {
            Ok(state) => Ok(WatchReport {
                state: if state.present {
                    WatchState::Guarded
                } else {
                    WatchState::Clear
                },
                recorded: 0,
                live: state.blocks.len() + state.allows.len(),
                missing: Vec::new(),
                extra: Vec::new(),
                sublayer: state.present,
                needs_elevation: false,
                detail: "read from the MI CS firewall table/anchor through the helper".into(),
                at,
                alerted_at: 0,
            }),
            Err(e) => Ok(WatchReport {
                state: WatchState::Unknown,
                recorded: 0,
                live: 0,
                missing: Vec::new(),
                extra: Vec::new(),
                sublayer: false,
                needs_elevation: true,
                detail: format!("{e:#}"),
                at,
                alerted_at: 0,
            }),
        }
    }
}
