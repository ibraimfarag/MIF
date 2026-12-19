//! Intel sync (section 6): fetch intel feeds when online, remember per-source
//! state, and report freshness. Sources are a fixed registry (D-012): each one
//! is consumed by a real feature, carries its own last-success/last-error and
//! its own next-due time, so one dead feed cannot hide the others behind a
//! single "last synced" number.
//!
//! Feed URLs are overridable (`MICS_IOC_FEED_URL`, `MICS_IOC_DOMAIN_FEED_URL`,
//! `MICS_KEV_FEED_URL`) so an air-gapped or licensed mirror can be pointed at
//! without a rebuild.

pub mod feeds;

use anyhow::{bail, Context, Result};
use reqwest::Client;
use serde::Serialize;
use std::time::Duration;

use crate::storage::sqlite::{Storage, SyncStateRow};

/// Marks a source that has nothing to do until it is configured. Distinct from
/// a failure: it never counts against the backoff and never claims freshness.
/// The storage layer writes this value, hence `pub(crate)`.
pub const NOT_CONFIGURED: &str = "not-configured";

/// How often the background thread wakes up to run whatever is due.
const TICK: Duration = Duration::from_secs(300);

/// The intel sources. Adding one means adding a `run_source` arm, a row on the
/// Intel screen and an i18n label — nothing picks them up by magic.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Source {
    IocHashes,
    IocDomains,
    Kev,
    /// Country CIDR lists (GeoIP + country block), downloaded from
    /// ipdeny's free country zones and written as `<CC>.cidr` files.
    LocalBlocklists,
}

impl Source {
    pub const ALL: [Source; 4] = [
        Source::IocHashes,
        Source::IocDomains,
        Source::Kev,
        Source::LocalBlocklists,
    ];

    pub fn id(self) -> &'static str {
        match self {
            Source::IocHashes => "ioc_hashes",
            Source::IocDomains => "ioc_domains",
            Source::Kev => "kev",
            Source::LocalBlocklists => "geoip_blocklists",
        }
    }

    /// Sources that need the network. The local one must keep reporting while
    /// the machine is offline.
    pub fn network(self) -> bool {
        true
    }

    fn env_override(self) -> &'static str {
        match self {
            Source::IocHashes => "MICS_IOC_FEED_URL",
            Source::IocDomains => "MICS_IOC_DOMAIN_FEED_URL",
            Source::Kev => "MICS_KEV_FEED_URL",
            Source::LocalBlocklists => "MICS_GEOIP_FEED_URL",
        }
    }

    /// Live-checked defaults. The abuse.ch exports are deliberately absent:
    /// they answer `410 Gone` without an Auth-Key, so pointing at them would
    /// produce a permanent, misleading failure.
    fn default_url(self) -> &'static str {
        match self {
            // botvrij.eu's OSINT sha256 list: free, no key, no account
            // (live-checked 2026-12-19, HTTP 200). It is small — tens of
            // hashes from public threat reports, not a bulk malware
            // database — so a user with their own MISP / enterprise mirror
            // / abuse.ch Auth-Key feed overrides it in Settings, and
            // setting the URL to `off` disables the source entirely.
            Source::IocHashes => "https://www.botvrij.eu/data/ioclist.sha256",
            Source::IocDomains => "https://raw.githubusercontent.com/StevenBlack/hosts/master/hosts",
            Source::Kev => {
                "https://www.cisa.gov/sites/default/files/feeds/known_exploited_vulnerabilities.json"
            }
            // ipdeny's country zones: free, no key, commercial use
            // allowed by its TOS (live-checked 2026-12-19: 242 entries,
            // ~868 KB). One archive for every country instead of 240
            // per-country requests.
            Source::LocalBlocklists => {
                "https://www.ipdeny.com/ipblocks/data/countries/all-zones.tar.gz"
            }
        }
    }

    pub fn feed_url(self) -> String {
        // The hash feed defaults to the key-free botvrij list; a
        // user-configured URL (Settings → Intelligence) replaces it, and
        // `off` disables it. The env hook lives in
        // `Settings::ioc_feed_url` so both paths agree.
        if self == Source::IocHashes {
            let configured = crate::settings::current().ioc_feed_url();
            let configured = configured.trim();
            if configured.eq_ignore_ascii_case("off")
                || configured.eq_ignore_ascii_case("none")
            {
                return String::new();
            }
            if !configured.is_empty() {
                return configured.to_string();
            }
            return self.default_url().to_string();
        }
        let env = self.env_override();
        if !env.is_empty()
            && let Ok(url) = std::env::var(env)
            && !url.trim().is_empty()
        {
            return url.trim().to_string();
        }
        self.default_url().to_string()
    }
}

/// What one source run produced. `ok` + `not_configured` are separate on
/// purpose: "nothing to do" must never look like success or like breakage.
struct Outcome {
    ok: bool,
    not_configured: bool,
    version: String,
    detail: String,
    items: i64,
    added: usize,
}

impl Outcome {
    fn ok(version: &str, detail: String, items: i64, added: usize) -> Self {
        Self { ok: true, not_configured: false, version: version.into(), detail, items, added }
    }
    fn not_configured(detail: &str) -> Self {
        Self {
            ok: false,
            not_configured: true,
            version: NOT_CONFIGURED.into(),
            detail: detail.into(),
            items: 0,
            added: 0,
        }
    }
    fn failed(detail: String) -> Self {
        Self { ok: false, not_configured: false, version: String::new(), detail, items: 0, added: 0 }
    }
}

#[derive(Debug, Serialize)]
pub struct SyncReport {
    pub online: bool,
    pub ioc_hashes_added: usize,
    pub ioc_hash_total: u64,
    pub ioc_domain_total: u64,
    pub kev_total: u64,
    pub sources: Vec<SourceResult>,
}

#[derive(Debug, Serialize)]
pub struct SourceResult {
    pub source: String,
    /// ok | failed | not_configured | skipped (not due this pass).
    pub state: String,
    pub ok: bool,
    pub detail: String,
    pub added: usize,
    pub items: i64,
    pub next_due: Option<i64>,
}

/// Retry ladder for a source that just failed: 15 minutes, doubling per
/// consecutive failure, never beyond the normal cadence — a flaky feed must not
/// end up polled more often than the schedule it replaces.
pub fn backoff_secs(failures: u32, cadence: i64) -> i64 {
    let base: i64 = 15 * 60;
    let factor = 1i64 << failures.saturating_sub(1).min(6);
    base.saturating_mul(factor).min(cadence.max(base))
}

/// State of a source as the UI reads it.
pub fn state_of(row: Option<&SyncStateRow>) -> &'static str {
    match row {
        None => "never",
        // The newest attempt decides the state: a source can be configured today
        // after months of "not configured", so a failure must win over that
        // stale marker — otherwise the UI would report the one thing that is
        // definitely no longer true about it.
        Some(r) if r.failures > 0 && r.last_error.is_some() => "failed",
        Some(r) if r.version.as_deref() == Some(NOT_CONFIGURED) => "not_configured",
        Some(r) if r.last_success.is_none() => "never",
        Some(_) => "ok",
    }
}

pub struct SyncManager {
    client: Client,
    storage: Storage,
}

impl SyncManager {
    pub fn new() -> Result<Self> {
        let client = Client::builder()
            .timeout(Duration::from_secs(30))
            .user_agent("MI-CS-Engine/0.1")
            .build()?;
        Ok(Self { client, storage: Storage::open()? })
    }

    pub async fn online(&self) -> bool {
        // The UI polls the status once a minute: cache a positive probe for
        // 30 s and give each probe a short deadline, otherwise an offline
        // machine would tie up a request for the 30 s client timeout.
        static LAST: std::sync::OnceLock<std::sync::Mutex<Option<(bool, std::time::Instant)>>> =
            std::sync::OnceLock::new();
        let cache = LAST.get_or_init(|| std::sync::Mutex::new(None));
        if let Ok(guard) = cache.lock()
            && let Some((value, at)) = *guard
            && at.elapsed() < Duration::from_secs(30)
        {
            return value;
        }

        let mut online = false;
        for url in ["https://dns.google/resolve?name=example.com", "https://1.1.1.1/"] {
            if self
                .client
                .get(url)
                .timeout(Duration::from_secs(3))
                .send()
                .await
                .is_ok()
            {
                online = true;
                break;
            }
        }
        if let Ok(mut guard) = cache.lock() {
            *guard = Some((online, std::time::Instant::now()));
        }
        online
    }

    /// Manual sync (the chip and the Settings button): everything runs now,
    /// including sources that are not due.
    pub async fn sync_now(&self) -> Result<SyncReport> {
        self.run(false).await
    }

    /// Scheduled pass: only the sources whose next-due time has passed.
    pub async fn run_due(&self) -> Result<SyncReport> {
        self.run(true).await
    }

    async fn run(&self, due_only: bool) -> Result<SyncReport> {
        let online = self.online().await;
        let cadence = self.cadence_secs();
        let now = chrono::Utc::now().timestamp();
        let mut report = SyncReport {
            online,
            ioc_hashes_added: 0,
            ioc_hash_total: self.storage.ioc_hash_count()?,
            ioc_domain_total: self.storage.ioc_domain_count()?,
            kev_total: self.storage.kev_count()?,
            sources: Vec::new(),
        };
        if !online {
            // Offline is not a source failure: nothing was attempted, so
            // nothing is recorded and no backoff is spent.
            return Ok(report);
        }

        let states = self.storage.sync_states()?;
        for source in Source::ALL {
            let row = states.iter().find(|r| r.source == source.id());
            let due = row
                .and_then(|r| r.next_due)
                .map(|d| d <= now)
                .unwrap_or(true);
            if due_only && !due {
                report.sources.push(SourceResult {
                    source: source.id().into(),
                    state: "skipped".into(),
                    ok: true,
                    detail: "not due".into(),
                    added: 0,
                    items: row.map(|r| r.items).unwrap_or(0),
                    next_due: row.and_then(|r| r.next_due),
                });
                continue;
            }

            let outcome = self.run_source(source).await;
            let failures = row.map(|r| r.failures).unwrap_or(0);
            let next_due = now
                + if outcome.ok || outcome.not_configured {
                    cadence
                } else {
                    backoff_secs(failures + 1, cadence)
                };
            if outcome.ok {
                self.storage.record_sync_success(
                    source.id(),
                    &outcome.version,
                    &outcome.detail,
                    outcome.items,
                    Some(next_due),
                )?;
            } else if outcome.not_configured {
                self.storage.record_sync_skipped(source.id(), &outcome.detail, Some(next_due))?;
            } else {
                tracing::warn!("intel source {} failed: {}", source.id(), outcome.detail);
                self.storage
                    .record_sync_failure(source.id(), &outcome.detail, Some(next_due))?;
            }

            report.ioc_hashes_added += outcome.added;
            report.sources.push(SourceResult {
                source: source.id().into(),
                state: if outcome.ok {
                    "ok".into()
                } else if outcome.not_configured {
                    "not_configured".into()
                } else {
                    "failed".into()
                },
                ok: outcome.ok,
                detail: outcome.detail,
                added: outcome.added,
                items: outcome.items,
                next_due: Some(next_due),
            });
        }

        report.ioc_hash_total = self.storage.ioc_hash_count()?;
        report.ioc_domain_total = self.storage.ioc_domain_count()?;
        report.kev_total = self.storage.kev_count()?;
        Ok(report)
    }

    fn cadence_secs(&self) -> i64 {
        crate::settings::current().sync_hours().clamp(1, 168) as i64 * 3600
    }

    async fn run_source(&self, source: Source) -> Outcome {
        match source {
            Source::IocHashes => self.run_ioc_hashes().await,
            Source::IocDomains => self.run_ioc_domains().await,
            Source::Kev => self.run_kev().await,
            Source::LocalBlocklists => self.run_local_blocklists().await,
        }
    }

    async fn fetch_text(&self, url: &str) -> Result<String> {
        self.fetch_text_auth(url, "").await
    }

    /// Some feeds (abuse.ch) authenticate with an `Auth-Key` header rather than
    /// a query parameter, so the key never lands in a URL that gets logged.
    async fn fetch_text_auth(&self, url: &str, auth_key: &str) -> Result<String> {
        crate::settings::check_url("feed url", url)?;
        // A request carrying the user's Auth-Key never follows a redirect:
        // reqwest strips its own sensitive headers cross-host, but a custom
        // header would ride along to wherever the feed points.
        let client;
        let base = if auth_key.trim().is_empty() {
            &self.client
        } else {
            client = Client::builder()
                .timeout(Duration::from_secs(30))
                .user_agent("MI-CS-Engine/0.1")
                .redirect(reqwest::redirect::Policy::none())
                .build()?;
            &client
        };
        let mut req = base.get(url);
        if !auth_key.trim().is_empty() {
            req = req.header("Auth-Key", auth_key.trim());
        }
        let resp = req.send().await.context("request")?;
        if !resp.status().is_success() {
            anyhow::bail!("HTTP {}", resp.status());
        }
        let bytes = read_capped(resp, MAX_FEED_BYTES, "feed").await?;
        Ok(String::from_utf8_lossy(&bytes).into_owned())
    }

    async fn run_ioc_hashes(&self) -> Outcome {
        let url = Source::IocHashes.feed_url();
        if url.is_empty() {
            return Outcome::not_configured(
                "hash feed switched off in Settings → Intelligence",
            );
        }
        // The user's Auth-Key belongs to *their* feed: it is only sent
        // when they configured the URL, never to the compiled-in default.
        let configured = crate::settings::current().ioc_feed_url();
        let auth_key = if configured.trim().is_empty() {
            String::new()
        } else {
            crate::settings::current().ioc_feed_key()
        };
        let text = match self.fetch_text_auth(&url, &auth_key).await {
            Ok(t) => t,
            Err(e) => return Outcome::failed(format!("{e:#}")),
        };
        let hashes: Vec<(String, String)> = feeds::parse_hash_feed(&text)
            .into_iter()
            .map(|h| (h, "feed".to_string()))
            .collect();
        if hashes.is_empty() {
            return Outcome::failed(format!("no sha256 hash found in {url}"));
        }
        match self.storage.add_ioc_hashes(&hashes) {
            Ok(n) => {
                let total = self.storage.ioc_hash_count().unwrap_or(0) as i64;
                Outcome::ok(
                    &feed_host(&url),
                    format!("{n} new of {} rows", hashes.len()),
                    total,
                    n,
                )
            }
            Err(e) => Outcome::failed(format!("db: {e:#}")),
        }
    }

    async fn run_ioc_domains(&self) -> Outcome {
        let url = Source::IocDomains.feed_url();
        let text = match self.fetch_text(&url).await {
            Ok(t) => t,
            Err(e) => return Outcome::failed(format!("{e:#}")),
        };
        let domains: Vec<(String, String)> = feeds::parse_hosts_blocklist(&text)
            .into_iter()
            .map(|d| (d, "stevenblack".to_string()))
            .collect();
        if domains.is_empty() {
            return Outcome::failed(format!("no hostname found in {url}"));
        }
        match self.storage.add_ioc_domains(&domains, "dns-blocklist") {
            Ok(added) => {
                let total = self.storage.ioc_domain_count().unwrap_or(0) as i64;
                Outcome::ok(
                    "stevenblack",
                    format!("{added} new of {} blocked names", domains.len()),
                    total,
                    added,
                )
            }
            Err(e) => Outcome::failed(format!("db: {e:#}")),
        }
    }

    async fn run_kev(&self) -> Outcome {
        let url = Source::Kev.feed_url();
        let resp = match self.client.get(&url).send().await {
            Ok(r) => r,
            Err(e) => return Outcome::failed(format!("{e:#}")),
        };
        if !resp.status().is_success() {
            return Outcome::failed(format!("HTTP {}", resp.status()));
        }
        let raw = match read_capped(resp, MAX_FEED_BYTES, "KEV catalog").await {
            Ok(b) => b,
            Err(e) => return Outcome::failed(format!("{e:#}")),
        };
        let body: serde_json::Value = match serde_json::from_slice(&raw) {
            Ok(v) => v,
            Err(e) => return Outcome::failed(format!("json: {e:#}")),
        };
        let (version, rows) = feeds::parse_kev_catalog(&body);
        if rows.is_empty() {
            return Outcome::failed("catalog contained no CVE".to_string());
        }
        match self.storage.set_kev_catalog(&rows) {
            Ok(n) => Outcome::ok(
                &version,
                format!("{n} actively exploited CVEs (catalog {version})"),
                n as i64,
                0,
            ),
            Err(e) => Outcome::failed(format!("db: {e:#}")),
        }
    }

    /// Country CIDR lists: download ipdeny's free country zones, write
    /// them as `<CC>.cidr` in the data directory (the directory GeoIP
    /// and the firewall country-block both read), keep ipdeny's
    /// copyright notice beside them as its TOS asks, and reload the
    /// GeoIP table. A failed or implausible archive keeps the lists
    /// already on disk — GeoIP must never go empty because a feed did.
    async fn run_local_blocklists(&self) -> Outcome {
        let url = Source::LocalBlocklists.feed_url();
        let bytes = match self.fetch_bytes_capped(&url, "GeoIP country lists", MAX_FEED_BYTES).await {
            Ok(b) => b,
            Err(e) => return Outcome::failed(format!("{e:#}")),
        };
        let zones = match feeds::parse_country_zones_tar_gz(&bytes) {
            Ok(z) => z,
            Err(e) => return Outcome::failed(format!("{e:#}")),
        };
        let total_ranges: usize = zones.iter().map(|(_, cidrs)| cidrs.len()).sum();
        // Plausibility gate: the real archive carries ~240 countries and
        // well over 100k ranges. A stub or error page that happened to
        // parse must not replace a good install.
        if zones.len() < 100 || total_ranges < 10_000 {
            return Outcome::failed(format!(
                "country-zone archive looks wrong ({} countries, {total_ranges} ranges) — keeping the lists on disk",
                zones.len()
            ));
        }
        let dir = crate::ids::geoip::blocklist_write_dir();
        if let Err(e) = std::fs::create_dir_all(&dir) {
            return Outcome::failed(format!("create {}: {e}", dir.display()));
        }
        for (cc, cidrs) in &zones {
            let path = dir.join(format!("{cc}.cidr"));
            let temp = dir.join(format!("{cc}.cidr.new"));
            let body = cidrs.join("\n") + "\n";
            if let Err(e) = std::fs::write(&temp, body)
                .and_then(|()| std::fs::rename(&temp, &path))
            {
                return Outcome::failed(format!("write {}: {e}", path.display()));
            }
        }
        // Attribution ipdeny's TOS asks to keep with the zone files.
        let _ = std::fs::write(
            dir.join("IPDENY-Copyrights.txt"),
            "Country IP zone files from IPdeny.com (https://www.ipdeny.com),\n\
             downloaded by MICS intel sync. Copyright (C) IPdeny.com project.\n\
             Full notice: https://www.ipdeny.com/ipblocks/data/countries/Copyrights.txt\n",
        );
        let ranges = crate::ids::geoip::refresh();
        Outcome::ok(
            "ipdeny",
            format!("{} country lists, {ranges} ranges", zones.len()),
            ranges as i64,
            0,
        )
    }

    /// Background loop: waits for connectivity, then runs whatever is due.
    /// A source sets its own next-due time, so a dead feed backs off without
    /// delaying the healthy ones.
    pub fn start_auto_sync(rt: tokio::runtime::Handle) {
        std::thread::spawn(move || {
            // First tick after 2 min, then a short tick that only does work
            // when a source is actually due.
            std::thread::sleep(Duration::from_secs(120));
            loop {
                let sm = match SyncManager::new() {
                    Ok(sm) => sm,
                    Err(_) => continue,
                };
                match rt.block_on(sm.run_due()) {
                    Ok(report) if !report.sources.is_empty() => {
                        for s in &report.sources {
                            if s.state != "skipped" {
                                tracing::info!("auto-sync: {} -> {} ({})", s.source, s.state, s.detail);
                            }
                        }
                    }
                    Ok(_) => {}
                    Err(e) => tracing::warn!("auto-sync failed: {e:#}"),
                }
                std::thread::sleep(TICK);
            }
        });
    }

    /// The bytes of `url`, refused unless the response is a success, with the
    /// caller's word for what it was fetching in every error.
    ///
    /// The update feed needs the bytes rather than the parsed document (D-047):
    /// what the detached signature covers is what arrived on the wire, and
    /// re-encoding the fields a parser produced would verify a document nobody
    /// published.
    pub async fn fetch_bytes(&self, url: &str, what: &str) -> Result<Vec<u8>> {
        // A manifest is kilobytes and its signature smaller; the archive is
        // the only large thing this path fetches, and even it is bounded.
        let cap = if what == "download" {
            MAX_DOWNLOAD_BYTES
        } else {
            MAX_MANIFEST_BYTES
        };
        self.fetch_bytes_capped(url, what, cap).await
    }

    async fn fetch_bytes_capped(&self, url: &str, what: &str, cap: usize) -> Result<Vec<u8>> {
        crate::settings::check_url(what, url)?;
        let resp = self
            .client
            .get(url)
            .send()
            .await
            .with_context(|| format!("fetch {what}"))?;
        if !resp.status().is_success() {
            bail!("{what} returned {}", resp.status());
        }
        read_capped(resp, cap, what).await
    }

    pub async fn download(&self, url: &str) -> Result<Vec<u8>> {
        self.fetch_bytes(url, "download").await
    }

    /// Everything the UI needs for the Intel screen and the freshness badge.
    pub async fn get_status(&self) -> Result<serde_json::Value> {
        let online = self.online().await;
        let states = self.storage.sync_states()?;
        let now = chrono::Utc::now().timestamp();
        let mut sources: Vec<serde_json::Value> = Source::ALL
            .iter()
            .map(|s| {
                let row = states.iter().find(|r| r.source == s.id());
                source_json(s.id(), s.network(), false, row, now)
            })
            .collect();

        // `nvd` has no feed to poll — it is recorded by the vulnerability scan
        // itself — so it gets a row marked on-demand instead of a schedule that
        // would never run.
        let nvd = states.iter().find(|r| r.source == "nvd");
        sources.push(source_json("nvd", true, true, nvd, now));

        // "Intel freshness" means the newest successful *network* sync: a local
        // list refresh must not make an offline machine look up to date.
        let last_success = states
            .iter()
            .filter(|r| {
                Source::ALL
                    .iter()
                    .any(|s| s.network() && s.id() == r.source)
            })
            .filter_map(|r| r.last_success)
            .max();

        Ok(serde_json::json!({
            "online": online,
            "ioc_hash_total": self.storage.ioc_hash_count()?,
            "ioc_domain_total": self.storage.ioc_domain_count()?,
            "kev_total": self.storage.kev_count()?,
            "cve_cache_total": self.storage.cached_cve_count()?,
            "geoip_countries": crate::ids::geoip::installed_countries().len(),
            "last_success": last_success,
            // Seconds since the last successful intel sync; null when the
            // machine has never synced (fresh, fully-offline install).
            "age_seconds": last_success.map(|t| (now - t).max(0)),
            "sync_interval_hours": crate::settings::current().sync_hours(),
            "sources": sources,
        }))
    }
}

/// One source row, shaped once so the UI can render every source with the same
/// widget (and so a missing row reads as "never" instead of crashing a screen).
fn source_json(
    id: &str,
    network: bool,
    on_demand: bool,
    row: Option<&SyncStateRow>,
    now: i64,
) -> serde_json::Value {
    serde_json::json!({
        "source": id,
        "network": network,
        "on_demand": on_demand,
        "state": state_of(row),
        "last_success": row.and_then(|r| r.last_success),
        "last_attempt": row.and_then(|r| r.last_attempt),
        "age_seconds": row.and_then(|r| r.last_success).map(|t| (now - t).max(0)),
        "next_due": row.and_then(|r| r.next_due),
        "seconds_to_due": row.and_then(|r| r.next_due).map(|d| (d - now).max(0)),
        "failures": row.map(|r| r.failures).unwrap_or(0),
        "last_error": row.and_then(|r| r.last_error.clone()),
        "detail": row.and_then(|r| r.detail.clone()),
        "version": row.and_then(|r| r.version.clone()),
        "items": row.map(|r| r.items).unwrap_or(0),
    })
}

/// Feed name for the `version` column: the host is enough to tell one mirror
/// from another without storing a full URL in the UI.
fn feed_host(url: &str) -> String {
    url.split("//")
        .nth(1)
        .and_then(|rest| rest.split('/').next())
        .unwrap_or("feed")
        .to_string()
}

/// Bounds on everything fetched: a hostile or broken feed must not be able
/// to grow the engine's memory without limit.
const MAX_FEED_BYTES: usize = 64 * 1024 * 1024;
const MAX_MANIFEST_BYTES: usize = 1024 * 1024;
const MAX_DOWNLOAD_BYTES: usize = 256 * 1024 * 1024;

/// Reads a response body up to `cap` bytes, refusing anything larger
/// instead of buffering it whole.
async fn read_capped(mut resp: reqwest::Response, cap: usize, what: &str) -> Result<Vec<u8>> {
    if let Some(len) = resp.content_length()
        && len > cap as u64
    {
        bail!("{what} is {len} bytes, over the {cap}-byte limit - refusing it");
    }
    let mut buf = Vec::new();
    while let Some(chunk) = resp.chunk().await.context("body")? {
        if buf.len() + chunk.len() > cap {
            bail!("{what} grew past the {cap}-byte limit - refusing it");
        }
        buf.extend_from_slice(&chunk);
    }
    Ok(buf)
}
