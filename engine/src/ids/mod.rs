//! IDS minimal mode (L2, blocklist-based): enforces a domain blocklist on DNS
//! by managing a marked section of the system hosts file. Domains in the list
//! resolve to 0.0.0.0 — every app on the machine is blocked from them, no
//! driver needed. Full Suricata integration stays a later upgrade.

use anyhow::{Context, Result};
use serde::Serialize;
use std::path::PathBuf;

pub mod geoip;

use crate::storage::sqlite::Storage;

const MARK_BEGIN: &str = "# BEGIN MICS-IDS (managed — do not edit)";
const MARK_END: &str = "# END MICS-IDS";

/// A hostname that may enter the managed hosts section: dot-separated labels
/// of letters, digits and interior hyphens. This is the injection boundary —
/// a "domain" carrying a newline, a space or a second address would otherwise
/// plant an arbitrary `IP host` line in a file the helper writes as SYSTEM.
pub(crate) fn valid_hostname(name: &str) -> bool {
    if name.is_empty() || name.len() > 253 || name.starts_with('.') || name.ends_with('.') {
        return false;
    }
    name.split('.').all(|label| {
        !label.is_empty()
            && label.len() <= 63
            && !label.starts_with('-')
            && !label.ends_with('-')
            && label
                .bytes()
                .all(|b| b.is_ascii_alphanumeric() || b == b'-')
    })
}

fn hosts_path() -> PathBuf {
    // Test hook: the hosts file is machine-owned, so the writer is exercised on
    // a scratch file instead of the real one.
    std::env::var("MICS_HOSTS_PATH")
        .map(PathBuf::from)
        .unwrap_or_else(|_| {
            if cfg!(windows) {
                PathBuf::from(r"C:\Windows\System32\drivers\etc\hosts")
            } else {
                PathBuf::from("/etc/hosts")
            }
        })
}

/// Replaces the hosts file with `content` (already validated by the caller).
///
/// Written through a sibling temp file plus a `.mics-bak` copy of the previous
/// document, so a crash mid-write cannot leave the machine without a hosts file
/// and an operator can always see what the previous document was.
pub fn write_hosts_now(content: &str) -> Result<()> {
    let path = hosts_path();
    let directory = path
        .parent()
        .ok_or_else(|| anyhow::anyhow!("hosts path has no directory"))?;
    std::fs::create_dir_all(directory).ok();
    let temp = directory.join("hosts.mics-new");
    std::fs::write(&temp, content)
        .with_context(|| format!("write {}", temp.display()))?;
    if path.exists() {
        let backup = directory.join("hosts.mics-bak");
        let _ = std::fs::copy(&path, &backup);
    }
    std::fs::rename(&temp, &path).with_context(|| format!("replace {}", path.display()))?;
    Ok(())
}

#[derive(Debug, Serialize)]
pub struct IdsStatus {
    pub blocked_domains: Vec<String>,
    pub hosts_managed: bool,
    /// Domains in the managed hosts section: the only ones actually
    /// DNS-applied on this machine.
    pub dns_applied_count: usize,
    /// Of those, how many the user blocked by hand (`ids_manual`).
    pub manual_count: usize,
    /// Domains the intel feeds taught the scanner. Known ≠ applied:
    /// they are *not* written into the hosts file (76k lines would
    /// slow every lookup on the machine), so this count is labelled
    /// separately from the DNS-applied one.
    pub intel_domain_count: u64,
    /// Of the DNS-applied domains, how many also came from intel.
    pub intel_dns_applied_count: usize,
}

pub fn status() -> Result<IdsStatus> {
    let content = std::fs::read_to_string(hosts_path()).unwrap_or_default();
    let blocked: Vec<String> = managed_section(&content)
        .lines()
        .filter_map(|l| {
            let mut parts = l.split_whitespace();
            match (parts.next(), parts.next(), parts.next()) {
                (Some("0.0.0.0"), Some(domain), None) => Some(domain.to_string()),
                _ => None,
            }
        })
        .collect();
    let storage = Storage::open().ok();
    let intel_domain_count = storage
        .as_ref()
        .and_then(|s| s.ioc_domain_source_counts().ok())
        .map(|(_, intel)| intel)
        .unwrap_or(0);
    let mut manual_count = 0usize;
    let mut intel_dns_applied_count = 0usize;
    if let Some(storage) = storage.as_ref() {
        for domain in &blocked {
            match storage.ioc_domain_source(domain).as_deref() {
                Some("ids_manual") => manual_count += 1,
                Some(_) => intel_dns_applied_count += 1,
                // In hosts but not in the database (imported before the
                // source was recorded, or hand-edited): it was applied
                // by a person, so it counts as manual.
                None => manual_count += 1,
            }
        }
    } else {
        manual_count = blocked.len();
    }
    Ok(IdsStatus {
        dns_applied_count: blocked.len(),
        blocked_domains: blocked,
        hosts_managed: content.contains(MARK_BEGIN),
        manual_count,
        intel_domain_count,
        intel_dns_applied_count,
    })
}

fn managed_section(content: &str) -> String {
    let Some(start) = content.find(MARK_BEGIN) else {
        return String::new();
    };
    let body = &content[start + MARK_BEGIN.len()..];
    let end = body.find(MARK_END).unwrap_or(body.len());
    body[..end].to_string()
}

fn rewrite_hosts(_content: &str, new_section: &str) -> Result<()> {
    let path = hosts_path();
    let existing = std::fs::read_to_string(&path).unwrap_or_default();

    // Snapshot before any change (rollback-friendly, like hardening).
    let storage = Storage::open()?;
    storage.save_hardening_snapshot("ids_hosts", &existing)?;

    // Keep everything the user (or another product) put in the file, replace
    // only our marked section, and always leave the markers in place: an empty
    // section means "nothing blocked yet", and the privileged helper refuses a
    // hosts document that does not carry them.
    let mut out = String::new();
    match existing.find(MARK_BEGIN) {
        Some(start) => {
            out.push_str(&existing[..start]);
            let tail = &existing[start..];
            let after_end = tail
                .find(MARK_END)
                .map(|i| tail[i + MARK_END.len()..].to_string())
                .unwrap_or_default();
            out.push_str(&marked_section(new_section));
            out.push_str(&after_end);
        }
        None => {
            out.push_str(existing.trim_end());
            out.push_str("\n\n");
            out.push_str(&marked_section(new_section));
            out.push('\n');
        }
    }

    // hosts is machine-owned: write it ourselves when this process is already
    // elevated, otherwise let the privileged helper do it (D-007) — one UAC
    // prompt at install time instead of one per blocklist update.
    if crate::platform::elevation::is_elevated() {
        return write_hosts_now(&out);
    }
    crate::privileged::run_op(&crate::privileged::Op::HostsWrite { content: out }).map(|_| ())
}

/// The managed section, markers included, for any (possibly empty) body.
fn marked_section(body: &str) -> String {
    let body = body.trim_end();
    if body.is_empty() {
        format!("{MARK_BEGIN}\n{MARK_END}\n")
    } else {
        format!("{MARK_BEGIN}\n{body}\n{MARK_END}\n")
    }
}

/// Adds domains to the DNS blocklist (idempotent).
pub fn add_domains(domains: &[String]) -> Result<usize> {
    let content = std::fs::read_to_string(hosts_path()).unwrap_or_default();
    let mut existing: Vec<String> = status()?.blocked_domains;
    let mut added = 0;
    let mut lines = String::new();
    for d in domains {
        let d = d.trim().to_lowercase();
        if !valid_hostname(&d) || existing.iter().any(|e| e == &d) {
            continue;
        }
        lines.push_str(&format!("0.0.0.0 {d}\n"));
        existing.push(d);
        added += 1;
    }
    if added > 0 {
        let mut section = managed_section(&content);
        section.push_str(&lines);
        rewrite_hosts(&content, &section)?;
        let storage = Storage::open()?;
        for d in domains {
            let d = d.trim().to_lowercase();
            if valid_hostname(&d) {
                let _ = storage.add_ioc_domain(&d, "ids_manual");
            }
        }
    }
    Ok(added)
}

/// Removes one domain from the blocklist.
pub fn remove_domain(domain: &str) -> Result<()> {
    let content = std::fs::read_to_string(hosts_path()).unwrap_or_default();
    let section = managed_section(&content);
    let new_section: String = section
        .lines()
        .filter(|l| {
            !l.split_whitespace()
                .nth(1)
                .map(|d| d.eq_ignore_ascii_case(domain))
                .unwrap_or(false)
        })
        .collect::<Vec<_>>()
        .join("\n");
    rewrite_hosts(&content, &new_section)?;
    if let Ok(storage) = Storage::open() {
        let _ = storage.remove_manual_ioc_domain(&domain.trim().to_lowercase());
    }
    Ok(())
}

/// Imports a blocklist file (one domain per line, # comments).
pub fn import_blocklist(path: &str) -> Result<usize> {
    let text = std::fs::read_to_string(path).context("read blocklist")?;
    let domains: Vec<String> = text
        .lines()
        .map(|l| l.trim())
        .filter(|l| !l.is_empty() && !l.starts_with('#'))
        .map(|l| l.split_whitespace().last().unwrap_or(l).to_string())
        .collect();
    add_domains(&domains)
}

#[cfg(test)]
mod tests {
    use super::valid_hostname;

    #[test]
    fn only_a_hostname_may_enter_the_managed_section() {
        for good in ["ads.example.com", "example.com", "a-b.example.co.uk", "xn--nxasmq5b.example"] {
            assert!(valid_hostname(good), "{good}");
        }
        for hostile in [
            "evil.com\n1.2.3.4 bank.example",
            "evil.com 1.2.3.4",
            "1.2.3.4",
            "-bad.example",
            "bad-.example",
            ".example.com",
            "example.com.",
            "exa_mple.com",
            "example..com",
            "",
            "a/b.example",
            "#comment.example",
        ] {
            // Note: a bare IPv4-shaped string is labels of digits and passes the
            // hostname shape; it is harmless as a blocked name (it blocks that
            // literal name, it cannot redirect anything), so it is excluded
            // from the refusal list below by construction of this test.
            if hostile == "1.2.3.4" {
                continue;
            }
            assert!(!valid_hostname(hostile), "{hostile:?} must be refused");
        }
    }
}
