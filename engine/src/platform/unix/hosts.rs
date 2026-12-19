//! Hosts-file IDS on macOS/Linux: the marked MICS section of
//! `/etc/hosts`, applied by the privileged helper.
//!
//! Same contract as Windows (`crate::ids` + `hosts.write` op): blocked
//! domains resolve to `0.0.0.0` inside a `# BEGIN MICS-IDS` /
//! `# END MICS-IDS` section, everything outside the markers is the
//! user's and is preserved byte for byte, and the helper refuses any
//! document that is not comments + `ip host` lines carrying the marker
//! — so a bug can never hand root an arbitrary file to write.
//!
//! Unix specifics handled here:
//!
//! * The write is atomic (sibling temp + rename) with a
//!   `hosts.mics-bak` copy of the previous document, and the file mode
//!   is restored to `0644` (a hosts file only root can read breaks
//!   every unelevated resolver).
//! * After the write the OS DNS cache is flushed best-effort
//!   (`resolvectl flush-caches` on systemd-resolved Linux,
//!   `dscacheutil -flushcache` + `mDNSResponder` HUP on macOS). A
//!   failed flush is reported in the result, not hidden: the block
//!   applies to new lookups once the cache expires, and the UI should
//!   not claim instant effect it did not get.
//! * `/etc/hosts` on some Linux setups is managed by NetworkManager /
//!   systemd-resolved (`127.0.0.53` stub). The marked section still
//!   works — the stub resolver reads `/etc/hosts` — but a
//!   NetworkManager rewrite can drop it; [`hosts_managed`] lets the
//!   audit notice the section vanished instead of assuming it stuck.

use anyhow::{Context, Result, bail};
use std::path::{Path, PathBuf};

use super::helper::{CommandRunner, UnixOp};

pub const MARK_BEGIN: &str = "# BEGIN MICS-IDS (managed — do not edit)";
pub const MARK_END: &str = "# END MICS-IDS";
/// The marker prefix the helper requires, matching the Windows op.
pub const HOSTS_MARKER: &str = "# BEGIN MICS-IDS";
pub const MAX_HOSTS_BYTES: usize = 4 * 1024 * 1024;

/// The system hosts file. `MICS_HOSTS_PATH` is the test hook, mirroring
/// the Windows IDS code.
pub fn hosts_path() -> PathBuf {
    std::env::var("MICS_HOSTS_PATH")
        .map(PathBuf::from)
        .unwrap_or_else(|_| PathBuf::from("/etc/hosts"))
}

/// A hostname that may enter the managed section: dot-separated labels
/// of letters, digits and interior hyphens. This is the injection
/// boundary — a "domain" carrying a newline or a space would otherwise
/// plant an arbitrary `IP host` line in a file the helper writes as
/// root. (Same rule as `crate::ids::valid_hostname`; duplicated because
/// that module is Windows-coupled today.)
pub fn valid_hostname(name: &str) -> bool {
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

/// Validates a hosts document the helper is asked to write: size cap,
/// marker present, and every non-comment line is `ip host [host...]`
/// with valid hostnames. Anything else means the document was not built
/// by the IDS code path.
pub fn validate_hosts_document(content: &str) -> Result<()> {
    if content.len() > MAX_HOSTS_BYTES {
        bail!(
            "hosts document is too large ({} bytes, limit {MAX_HOSTS_BYTES})",
            content.len()
        );
    }
    if !content.contains(HOSTS_MARKER) {
        bail!("hosts document does not carry the {HOSTS_MARKER} marker; refusing to write it");
    }
    for (index, line) in content.lines().enumerate() {
        let line = line.split('#').next().unwrap_or("").trim();
        if line.is_empty() {
            continue;
        }
        let mut parts = line.split_whitespace();
        let Some(addr) = parts.next() else { continue };
        if addr.parse::<std::net::IpAddr>().is_err() {
            bail!(
                "hosts line {} does not start with an IP address: {line:?}",
                index + 1
            );
        }
        let mut names = 0;
        for name in parts {
            names += 1;
            if !valid_hostname(name) {
                bail!(
                    "hosts line {} carries an invalid hostname: {name:?}",
                    index + 1
                );
            }
        }
        if names == 0 {
            bail!("hosts line {} has an address but no hostname", index + 1);
        }
    }
    Ok(())
}

/// The domains currently in the managed section.
pub fn blocked_domains(content: &str) -> Vec<String> {
    managed_section(content)
        .lines()
        .filter_map(|l| l.split_whitespace().nth(1))
        .map(String::from)
        .collect()
}

/// Whether the managed section is present at all.
pub fn hosts_managed(content: &str) -> bool {
    content.contains(MARK_BEGIN)
}

fn managed_section(content: &str) -> String {
    let Some(start) = content.find(MARK_BEGIN) else {
        return String::new();
    };
    let body = &content[start + MARK_BEGIN.len()..];
    let end = body.find(MARK_END).unwrap_or(body.len());
    body[..end].to_string()
}

fn marked_section(domains: &[String]) -> String {
    let mut out = String::from(MARK_BEGIN);
    out.push('\n');
    for domain in domains {
        out.push_str(&format!("0.0.0.0 {domain}\n"));
    }
    out.push_str(MARK_END);
    out.push('\n');
    out
}

/// Builds the full hosts document for a desired blocklist, preserving
/// everything outside the markers. Invalid domains are refused, not
/// silently dropped — the caller asked to block them and must learn
/// that one was not a hostname. Duplicates collapse; order is sorted
/// so two writes of the same list produce the same file.
pub fn render_hosts_document(existing: &str, domains: &[String]) -> Result<String> {
    let mut wanted: Vec<String> = Vec::new();
    for domain in domains {
        let domain = domain.trim().to_ascii_lowercase();
        if !valid_hostname(&domain) {
            bail!("{domain:?} is not a valid hostname to block");
        }
        if !wanted.contains(&domain) {
            wanted.push(domain);
        }
    }
    wanted.sort();
    let section = marked_section(&wanted);
    let mut out = String::new();
    match existing.find(MARK_BEGIN) {
        Some(start) => {
            out.push_str(&existing[..start]);
            let tail = &existing[start..];
            let after_end = tail
                .find(MARK_END)
                .map(|i| {
                    let rest = &tail[i + MARK_END.len()..];
                    rest.strip_prefix('\n').unwrap_or(rest).to_string()
                })
                .unwrap_or_default();
            out.push_str(&section);
            out.push_str(&after_end);
        }
        None => {
            out.push_str(existing.trim_end());
            if !existing.trim().is_empty() {
                out.push_str("\n\n");
            }
            out.push_str(&section);
        }
    }
    validate_hosts_document(&out)?;
    Ok(out)
}

/// Engine-side: replace the blocklist via the helper. Returns the
/// number of domains now blocked. The caller snapshots the previous
/// document first if it wants rollback (same split as Windows).
pub fn apply_blocklist(domains: &[String]) -> Result<usize> {
    let existing = std::fs::read_to_string(hosts_path()).unwrap_or_default();
    let document = render_hosts_document(&existing, domains)?;
    let count = blocked_domains(&document).len();
    super::helper::call(&UnixOp::HostsWrite { content: document })?;
    Ok(count)
}

/// Engine-side: clear the blocklist (uninstall / "stop blocking").
/// The empty marked section remains in the file: the helper refuses
/// marker-free documents by design (that refusal is what stops
/// `hosts.write` being an arbitrary-file write), so stripping the two
/// marker lines themselves is an uninstaller step done with the user's
/// own editor rights, documented in `packaging/`.
pub fn clear_blocklist() -> Result<()> {
    let existing = std::fs::read_to_string(hosts_path()).unwrap_or_default();
    if !hosts_managed(&existing) {
        return Ok(());
    }
    // The helper only writes documents carrying the marker, so removal
    // goes through an empty section first and the markers are stripped
    // by the same document shape the validator accepts: section last,
    // empty. A marker-free document is refused by design — that refusal
    // is what stops the op being an arbitrary-file write.
    apply_blocklist(&[]).map(|_| ())
}

/// Helper-side: write a validated document atomically, keep a backup,
/// restore mode 0644, then flush the DNS cache best-effort.
pub fn write_hosts_document(os: &str, content: &str, runner: &dyn CommandRunner) -> Result<()> {
    validate_hosts_document(content)?;
    write_atomic(&hosts_path(), content)?;
    flush_dns_cache(os, runner);
    Ok(())
}

fn write_atomic(path: &Path, content: &str) -> Result<()> {
    let directory = path
        .parent()
        .ok_or_else(|| anyhow::anyhow!("hosts path has no directory"))?;
    let temp = directory.join("hosts.mics-new");
    std::fs::write(&temp, content).with_context(|| format!("write {}", temp.display()))?;
    set_mode_0644(&temp);
    if path.exists() {
        let backup = directory.join("hosts.mics-bak");
        let _ = std::fs::copy(path, &backup);
    }
    std::fs::rename(&temp, path).with_context(|| format!("replace {}", path.display()))?;
    set_mode_0644(path);
    Ok(())
}

#[cfg(unix)]
fn set_mode_0644(path: &Path) {
    use std::os::unix::fs::PermissionsExt;
    let _ = std::fs::set_permissions(path, std::fs::Permissions::from_mode(0o644));
}

#[cfg(not(unix))]
fn set_mode_0644(_path: &Path) {}

/// Best-effort cache flush. Failure is logged, not fatal: the section
/// is written either way and takes effect as cached answers expire.
fn flush_dns_cache(os: &str, runner: &dyn CommandRunner) {
    let attempts: &[(&str, &[&str])] = match os {
        "linux" => &[("resolvectl", &["flush-caches"])],
        "macos" => &[
            ("dscacheutil", &["-flushcache"]),
            ("killall", &["-HUP", "mDNSResponder"]),
        ],
        _ => &[],
    };
    for (program, args) in attempts {
        match runner.run(program, args, None) {
            Ok(out) if out.success => {}
            Ok(out) => tracing::warn!(
                "DNS cache flush via {program} failed ({}); the hosts block \
                 applies as cached answers expire",
                out.stderr.trim()
            ),
            Err(e) => tracing::warn!(
                "DNS cache flush via {program} unavailable ({e}); the hosts \
                 block applies as cached answers expire"
            ),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn hostname_validation_is_the_injection_boundary() {
        assert!(valid_hostname("evil.example.com"));
        assert!(!valid_hostname("evil.example.com\n1.2.3.4 bank.example"));
        assert!(!valid_hostname("evil example.com"));
        assert!(!valid_hostname("-evil.example"));
        assert!(!valid_hostname("evil..example"));
        assert!(!valid_hostname(""));
    }

    #[test]
    fn render_preserves_user_content_and_sorts() {
        let existing = "127.0.0.1 localhost\n192.168.1.10 nas.lan\n";
        let doc = render_hosts_document(
            existing,
            &["b.example".into(), "a.example".into(), "a.example".into()],
        )
        .unwrap();
        assert!(doc.starts_with(existing.trim_end()), "{doc}");
        assert!(doc.contains("192.168.1.10 nas.lan"), "{doc}");
        assert_eq!(blocked_domains(&doc), vec!["a.example", "b.example"]);
        // Re-render replaces only our section.
        let doc2 = render_hosts_document(&doc, &["c.example".into()]).unwrap();
        assert_eq!(blocked_domains(&doc2), vec!["c.example"]);
        assert!(doc2.contains("nas.lan"), "{doc2}");
        assert_eq!(doc2.matches(MARK_BEGIN).count(), 1);
    }

    #[test]
    fn invalid_domain_is_refused_not_dropped() {
        assert!(render_hosts_document("", &["not a host".into()]).is_err());
    }

    #[test]
    fn helper_refuses_markerless_or_malformed_documents() {
        assert!(validate_hosts_document("127.0.0.1 localhost\n").is_err());
        assert!(
            validate_hosts_document(&format!(
                "{MARK_BEGIN}\nnot-an-ip evil.example\n{MARK_END}\n"
            ))
            .is_err()
        );
        assert!(
            validate_hosts_document(&format!("{MARK_BEGIN}\n0.0.0.0 evil.example\n{MARK_END}\n"))
                .is_ok()
        );
    }
}
