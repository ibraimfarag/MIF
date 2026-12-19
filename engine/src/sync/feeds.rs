//! Feed parsers for the intel sources.
//!
//! They are pure functions on purpose: the network is the only untestable part
//! of a sync, so everything that can silently produce wrong intel (a renamed
//! column, a hosts file whose loopback names look like domains, a catalog that
//! changed shape) is decided here and covered by tests.
//!
//! Every default feed in [`super`] was fetched by hand against its live
//! endpoint before being wired in: a parser that quietly returns an empty list
//! would otherwise look like a successful sync with zero intelligence.

use crate::storage::sqlite::KevRow;

/// Names that ship in every hosts file and are not indicators.
const LOOPBACK_NAMES: [&str; 9] = [
    "localhost",
    "localhost.localdomain",
    "local",
    "broadcasthost",
    "ip6-localhost",
    "ip6-loopback",
    "ip6-localnet",
    "ip6-allnodes",
    "ip6-allrouters",
];

/// Hosts-file blocklist (the StevenBlack/hosts layout, MIT):
/// `0.0.0.0 domain` / `127.0.0.1 domain`, `#` starts a comment.
///
/// Duplicates are left in: the database counts *new* rows anyway, and hashing
/// 76k names here would cost more than the insert it saves.
pub fn parse_hosts_blocklist(text: &str) -> Vec<String> {
    let mut out = Vec::new();
    for line in text.lines() {
        let line = line.split('#').next().unwrap_or("").trim();
        if line.is_empty() {
            continue;
        }
        let mut parts = line.split_whitespace();
        let _sink = parts.next(); // 0.0.0.0 / 127.0.0.1
        let Some(name) = parts.next() else { continue };
        let name = name.trim().to_lowercase();
        if is_blockable_host(&name) {
            out.push(name);
        }
    }
    out
}

fn is_blockable_host(name: &str) -> bool {
    if LOOPBACK_NAMES.contains(&name) {
        return false;
    }
    // A domain, not an address or a stray token: at least one dot, DNS length,
    // and only the characters a hostname may contain.
    if name.len() < 4 || name.len() > 253 || !name.contains('.') {
        return false;
    }
    name.chars()
        .all(|c| c.is_ascii_alphanumeric() || c == '.' || c == '-' || c == '_')
}

/// sha256 feeds, in the three shapes that are actually in the wild:
/// plain lines of 64 hex characters, `hash;tag;tag` exports, and the URLhaus
/// CSV (`"id","date_time",…,"sha256_hash",…`). CSV column names are matched, so
/// an upstream column reorder does not silently drop every hash.
pub fn parse_hash_feed(text: &str) -> Vec<String> {
    let mut out = Vec::new();
    let mut sha_col: Option<usize> = None;
    for line in text.lines() {
        let line = line.trim();
        if line.is_empty() {
            continue;
        }
        if line.starts_with('#') && !line.contains("sha256") {
            continue;
        }
        if line.starts_with('"') {
            let cols: Vec<&str> = line.split("\",\"").collect();
            match sha_col {
                // The header row is the one that names the sha256 column.
                None => {
                    sha_col = cols
                        .iter()
                        .position(|c| c.to_lowercase().contains("sha256"));
                }
                Some(i) => {
                    if let Some(h) = cols.get(i).and_then(|c| clean_hash(c)) {
                        out.push(h);
                    }
                }
            }
            continue;
        }
        // `hash;tags` and botvrij's `hash # comment` both keep the hash
        // in the first field.
        let head = line
            .split([';', '#'])
            .next()
            .unwrap_or(line)
            .split_whitespace()
            .next()
            .unwrap_or(line);
        if let Some(h) = clean_hash(head) {
            out.push(h);
        }
    }
    out
}

fn clean_hash(raw: &str) -> Option<String> {
    let h = raw.trim().trim_matches('"').trim().to_lowercase();
    if h.len() == 64 && h.chars().all(|c| c.is_ascii_hexdigit()) {
        Some(h)
    } else {
        None
    }
}

/// CISA Known Exploited Vulnerabilities catalog (US Government work, public
/// domain): `{ "catalogVersion": "...", "count": N, "vulnerabilities": [ … ] }`.
/// Returns the catalog version plus the entries, so the caller can store both.
pub fn parse_kev_catalog(json: &serde_json::Value) -> (String, Vec<KevRow>) {
    let version = json["catalogVersion"]
        .as_str()
        .unwrap_or("unknown")
        .to_string();
    let mut rows = Vec::new();
    let Some(items) = json["vulnerabilities"].as_array() else {
        return (version, rows);
    };
    for item in items {
        let Some(cve_id) = item["cveID"].as_str() else {
            continue;
        };
        rows.push(KevRow {
            cve_id: cve_id.to_string(),
            vendor: item["vendorProject"].as_str().unwrap_or("").to_string(),
            product: item["product"].as_str().unwrap_or("").to_string(),
            date_added: item["dateAdded"].as_str().unwrap_or("").to_string(),
            due_date: item["dueDate"].as_str().unwrap_or("").to_string(),
            ransomware: item["knownRansomwareCampaignUse"]
                .as_str()
                .map(|v| v.eq_ignore_ascii_case("known"))
                .unwrap_or(false),
        });
    }
    (version, rows)
}



/// ipdeny country zones (`all-zones.tar.gz`): one `<cc>.zone` file per
/// country, each line an IPv4 CIDR. Returns `(CC, cidrs)` pairs with the
/// country code uppercased, keeping only lines that parse as CIDRs.
///
/// The tar walk is hand-rolled ustar on purpose: the archive shape is
/// fixed, every name is validated against `<cc>.zone` before anything is
/// trusted, and a general tar dependency would be a bigger surface than
/// the 512-byte header walk below. Anything unexpected — a bad gzip, a
/// truncated entry, a path that is not a country zone — is skipped or
/// refused, never written to disk by this parser.
pub fn parse_country_zones_tar_gz(bytes: &[u8]) -> anyhow::Result<Vec<(String, Vec<String>)>> {
    use std::io::Read;
    let mut raw = Vec::new();
    flate2::read::GzDecoder::new(bytes)
        .take(64 * 1024 * 1024)
        .read_to_end(&mut raw)
        .map_err(|e| anyhow::anyhow!("country-zone archive is not valid gzip: {e}"))?;
    let mut out: Vec<(String, Vec<String>)> = Vec::new();
    let mut offset = 0usize;
    while offset + 512 <= raw.len() {
        let header = &raw[offset..offset + 512];
        if header.iter().all(|b| *b == 0) {
            break; // end-of-archive marker
        }
        let name = tar_field(&header[0..100]);
        let prefix = tar_field(&header[345..500]);
        let path = if prefix.is_empty() {
            name
        } else {
            format!("{prefix}/{name}")
        };
        let size = tar_octal(&header[124..136])
            .ok_or_else(|| anyhow::anyhow!("country-zone archive has a bad entry size"))?;
        let typeflag = header[156];
        offset += 512;
        if offset + size > raw.len() {
            anyhow::bail!("country-zone archive is truncated at {path}");
        }
        let body = &raw[offset..offset + size];
        offset += size.div_ceil(512) * 512;
        // Regular files only, named exactly `<cc>.zone` (optionally
        // `./`-prefixed, as ipdeny ships them). No directories, no
        // links, no traversal — the name decides the output file.
        if typeflag != b'0' && typeflag != 0 {
            continue;
        }
        let file = path.rsplit('/').next().unwrap_or_default();
        let Some(cc) = file.strip_suffix(".zone") else {
            continue;
        };
        if cc.len() != 2 || !cc.bytes().all(|b| b.is_ascii_lowercase()) {
            continue;
        }
        let text = String::from_utf8_lossy(body);
        let cidrs: Vec<String> = text
            .lines()
            .filter_map(crate::ids::geoip::parse_cidr_line)
            .map(|(_, _, cidr)| cidr)
            .collect();
        if !cidrs.is_empty() {
            out.push((cc.to_uppercase(), cidrs));
        }
    }
    if out.is_empty() {
        anyhow::bail!("country-zone archive contained no country lists");
    }
    out.sort_by(|a, b| a.0.cmp(&b.0));
    Ok(out)
}

fn tar_field(field: &[u8]) -> String {
    let end = field.iter().position(|b| *b == 0).unwrap_or(field.len());
    String::from_utf8_lossy(&field[..end]).trim().to_string()
}

fn tar_octal(field: &[u8]) -> Option<usize> {
    let text = tar_field(field);
    if text.is_empty() {
        return Some(0);
    }
    usize::from_str_radix(text.trim(), 8).ok()
}
