use anyhow::{Context, Result};
use rusqlite::Connection;
use std::sync::Mutex;

/// Local intelligence cache (section 6 of the brief). One small wrapper used
/// by every module that persists state — nothing is user-machine specific.
pub struct Storage {
    conn: Mutex<Connection>,
}

/// The sentence appended to every "readonly database" failure.
///
/// SQLite reports `attempt to write a readonly database` when the *operating
/// system* refused the write, not when the database is damaged: the data
/// directory (or the database, its `-wal` or `-shm` file) is not writable by
/// this process. That happens when MI CS ran elevated once and left files only
/// administrators can write, when the engine runs as another account, and when
/// the process is below Medium integrity. The raw text sent a user looking for a
/// broken database (`docs/TODO.md` trap 21); this names the directory and the
/// repair.
pub fn readonly_hint() -> String {
    let dir = crate::settings::Settings::base_dir();
    let integrity = crate::platform::integrity::current()
        .map(crate::platform::integrity::name)
        .unwrap_or("unknown");
    #[cfg(windows)]
    let repair = "run MI CS once as administrator to repair the folder's permissions, and \
                  start the installed copy rather than a build launched from a \
                  Low-integrity or elevated session";
    #[cfg(unix)]
    let repair = "repair the folder's ownership (chown) or set MICS_DATA_DIR to a \
                  writable directory";
    format!(
        "the files in {} are readable but not writable by this process (integrity {integrity}); \
         {repair}",
        dir.display()
    )
}

#[allow(dead_code)]
impl Storage {
    pub fn open() -> Result<Self> {
        let base = crate::settings::Settings::base_dir();
        std::fs::create_dir_all(&base).context("create MICS data dir")?;
        Self::open_at(&base.join("mics.db"))
    }

    /// One database file. `open()` is this plus the resolved data directory;
    /// the split lets tests use a throwaway file instead of the process-wide
    /// data directory (and the `OnceLock` behind it).
    pub fn open_at(path: &std::path::Path) -> Result<Self> {
        if let Some(parent) = path.parent() {
            std::fs::create_dir_all(parent).context("create MICS data dir")?;
        }
        let conn = Connection::open(path)
            .context("open mics.db")?;
        conn.execute_batch(
            "PRAGMA journal_mode=WAL;
             -- Requests are handled concurrently, so two writers can meet here;
             -- without this the loser fails with 'database is locked' instead
             -- of waiting a few milliseconds.
             PRAGMA busy_timeout=5000;
             CREATE TABLE IF NOT EXISTS cve_cache (
                cve_id TEXT PRIMARY KEY,
                cvss REAL,
                description TEXT,
                matched_software TEXT,
                published TEXT,
                fetched_at INTEGER
             );
             CREATE TABLE IF NOT EXISTS sync_state (
                source TEXT PRIMARY KEY,
                last_success INTEGER,
                version TEXT,
                last_attempt INTEGER,
                last_error TEXT,
                failures INTEGER DEFAULT 0,
                next_due INTEGER,
                detail TEXT,
                items INTEGER DEFAULT 0
             );
             -- CISA Known Exploited Vulnerabilities catalog: the difference
             -- between a CVE that merely exists and one being exploited now.
             CREATE TABLE IF NOT EXISTS kev_cves (
                cve_id TEXT PRIMARY KEY,
                vendor TEXT,
                product TEXT,
                date_added TEXT,
                due_date TEXT,
                ransomware INTEGER DEFAULT 0,
                synced_at INTEGER
             );
             CREATE TABLE IF NOT EXISTS ioc_hashes (
                sha256 TEXT PRIMARY KEY,
                source TEXT,
                added_at INTEGER
             );
             CREATE TABLE IF NOT EXISTS ioc_domains (
                domain TEXT PRIMARY KEY,
                source TEXT,
                category TEXT,
                added_at INTEGER
             );
             CREATE TABLE IF NOT EXISTS quarantine (
                blob_id TEXT PRIMARY KEY,
                original_path TEXT,
                reason TEXT,
                quarantined_at INTEGER,
                size INTEGER,
                restored INTEGER DEFAULT 0,
                deleted INTEGER DEFAULT 0
             );
             CREATE TABLE IF NOT EXISTS incidents (
                incident_id INTEGER PRIMARY KEY AUTOINCREMENT,
                title TEXT,
                severity TEXT,
                opened_at INTEGER,
                updated_at INTEGER,
                closed INTEGER DEFAULT 0
             );
             CREATE TABLE IF NOT EXISTS incident_events (
                incident_id INTEGER,
                seq INTEGER,
                payload TEXT
             );
             CREATE TABLE IF NOT EXISTS hardening_snapshots (
                action_id TEXT,
                snapshot TEXT,
                taken_at INTEGER
             );
             CREATE TABLE IF NOT EXISTS hardening_state (
                action_id TEXT PRIMARY KEY,
                applied INTEGER,
                last_applied_at INTEGER,
                last_result TEXT
             );
             CREATE TABLE IF NOT EXISTS noise (
                category TEXT PRIMARY KEY,
                dismissals INTEGER DEFAULT 0,
                muted INTEGER DEFAULT 0
             );
             -- Durable scan jobs: the queue is persisted so a scan survives an
             -- engine restart and resumes at the exact file it stopped on.
             CREATE TABLE IF NOT EXISTS jobs (
                job_id TEXT PRIMARY KEY,
                kind TEXT,
                root TEXT,
                state TEXT,              -- queued | running | done | cancelled | failed | interrupted
                total INTEGER DEFAULT 0,
                processed INTEGER DEFAULT 0,
                scanned INTEGER DEFAULT 0,
                skipped INTEGER DEFAULT 0,
                findings_count INTEGER DEFAULT 0,
                error TEXT,
                quarantine INTEGER DEFAULT 0,
                created_at INTEGER,
                updated_at INTEGER
             );
             CREATE TABLE IF NOT EXISTS job_files (
                job_id TEXT,
                seq INTEGER,
                path TEXT,
                score INTEGER,
                PRIMARY KEY (job_id, seq)
             );
             CREATE TABLE IF NOT EXISTS job_findings (
                job_id TEXT,
                seq INTEGER,
                payload TEXT,
                PRIMARY KEY (job_id, seq)
             );
             CREATE TABLE IF NOT EXISTS meta (
                key TEXT PRIMARY KEY,
                value TEXT
             );",
        )
        .context("init schema")?;
        // `CREATE TABLE IF NOT EXISTS` never upgrades a table that already
        // exists, so an installed database needs the new intel columns added
        // explicitly. Idempotent: a fresh database already has them.
        for (column, decl) in [
            ("last_attempt", "INTEGER"),
            ("last_error", "TEXT"),
            ("failures", "INTEGER DEFAULT 0"),
            ("next_due", "INTEGER"),
            ("detail", "TEXT"),
            ("items", "INTEGER DEFAULT 0"),
        ] {
            ensure_column(&conn, "sync_state", column, decl)?;
        }
        // Hardening actions that are runs, not settings (the Defender
        // quick scan), need their last run remembered, not just a flag.
        ensure_column(&conn, "hardening_state", "last_applied_at", "INTEGER")?;
        ensure_column(&conn, "hardening_state", "last_result", "TEXT")?;
        Ok(Self { conn: Mutex::new(conn) })
    }

    pub fn cache_cve(
        &self,
        cve_id: &str,
        cvss: f64,
        description: &str,
        matched_software: &str,
        published: &str,
    ) -> Result<()> {
        let conn = self.conn.lock().unwrap();
        conn.execute(
            "INSERT OR REPLACE INTO cve_cache VALUES (?1,?2,?3,?4,?5,strftime('%s','now'))",
            rusqlite::params![cve_id, cvss, description, matched_software, published],
        )?;
        Ok(())
    }

    /// Cached CVEs matched to a software name. Fresh means fetched in
    /// the last 7 days; `include_stale` also returns older rows, for
    /// serving *something* when a live NVD lookup just failed. Without
    /// the age bound the cache never refreshed and "NVD status" froze
    /// at whatever the first scan happened to fetch.
    pub fn cached_cves_for(&self, software: &str, include_stale: bool) -> Result<Vec<CachedCve>> {
        let conn = self.conn.lock().unwrap();
        let mut stmt = conn.prepare(
            "SELECT cve_id, cvss, description, published FROM cve_cache
             WHERE matched_software = ?1
               AND (?2 OR fetched_at >= strftime('%s','now') - 7 * 86400)
             ORDER BY cvss DESC",
        )?;
        let rows = stmt.query_map(rusqlite::params![software, include_stale as i64], |r| {
            Ok(CachedCve {
                cve_id: r.get(0)?,
                cvss: r.get(1)?,
                description: r.get(2)?,
                published: r.get(3)?,
            })
        })?;
        Ok(rows.flatten().collect())
    }

    /// How many CVEs the local cache holds (the NVD source reports this).
    pub fn cached_cve_count(&self) -> Result<u64> {
        let conn = self.conn.lock().unwrap();
        Ok(conn.query_row("SELECT COUNT(*) FROM cve_cache", [], |r| r.get(0))?)
    }

    pub fn all_cached_cves(&self) -> Result<Vec<(String, String, f64)>> {
        let conn = self.conn.lock().unwrap();
        let mut stmt = conn.prepare(
            "SELECT cve_id, matched_software, cvss FROM cve_cache ORDER BY cvss DESC",
        )?;
        let rows = stmt
            .query_map([], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)))?
            .flatten()
            .collect();
        Ok(rows)
    }

    /// Records a successful source run: freshness, what it produced, and when
    /// it is due again. Failures are cleared, so the backoff ladder restarts
    /// from the bottom on the next problem.
    pub fn record_sync_success(
        &self,
        source: &str,
        version: &str,
        detail: &str,
        items: i64,
        next_due: Option<i64>,
    ) -> Result<()> {
        let conn = self.conn.lock().unwrap();
        conn.execute(
            "INSERT INTO sync_state
               (source, last_success, version, last_attempt, last_error,
                failures, next_due, detail, items)
             VALUES (?1, strftime('%s','now'), ?2, strftime('%s','now'), NULL, 0, ?3, ?4, ?5)
             ON CONFLICT(source) DO UPDATE SET
               last_success = strftime('%s','now'),
               version      = excluded.version,
               last_attempt = strftime('%s','now'),
               last_error   = NULL,
               failures     = 0,
               next_due     = excluded.next_due,
               detail       = excluded.detail,
               items        = excluded.items",
            rusqlite::params![source, version, next_due, detail, items],
        )?;
        Ok(())
    }

    /// Records a failed attempt. The previous success is deliberately kept: the
    /// UI has to be able to say "last good intel was 3 h ago" while the retry
    /// ladder climbs. A stale "not configured" marker is cleared instead, so the
    /// row cannot claim a source has no feed while it is failing to fetch one.
    pub fn record_sync_failure(
        &self,
        source: &str,
        error: &str,
        next_due: Option<i64>,
    ) -> Result<()> {
        let conn = self.conn.lock().unwrap();
        conn.execute(
            "INSERT INTO sync_state (source, version, last_attempt, last_error, failures, next_due)
             VALUES (?1, NULL, strftime('%s','now'), ?2, 1, ?3)
             ON CONFLICT(source) DO UPDATE SET
               version      = NULL,
               last_attempt = strftime('%s','now'),
               last_error   = excluded.last_error,
               failures     = sync_state.failures + 1,
               next_due     = excluded.next_due",
            rusqlite::params![source, error, next_due],
        )?;
        Ok(())
    }

    /// Records a source that has nothing to do until it is configured. The
    /// previous success (if any) is kept, no failure is counted, and the UI can
    /// tell this apart from both "ok" and "failed".
    pub fn record_sync_skipped(
        &self,
        source: &str,
        detail: &str,
        next_due: Option<i64>,
    ) -> Result<()> {
        let conn = self.conn.lock().unwrap();
        conn.execute(
            "INSERT INTO sync_state (source, version, last_attempt, last_error, failures, next_due, detail)
             VALUES (?1, ?2, strftime('%s','now'), NULL, 0, ?3, ?4)
             ON CONFLICT(source) DO UPDATE SET
               version      = excluded.version,
               last_attempt = strftime('%s','now'),
               last_error   = NULL,
               failures     = 0,
               next_due     = excluded.next_due,
               detail       = excluded.detail",
            rusqlite::params![source, crate::sync::NOT_CONFIGURED, next_due, detail],
        )?;
        Ok(())
    }

    /// One row per source that has ever run (the Intel screen reads these).
    pub fn sync_states(&self) -> Result<Vec<SyncStateRow>> {
        let conn = self.conn.lock().unwrap();
        let mut stmt = conn.prepare(
            "SELECT source, last_success, last_attempt, version, detail,
                    failures, last_error, next_due, items
             FROM sync_state ORDER BY source ASC",
        )?;
        let rows = stmt
            .query_map([], |r| {
                Ok(SyncStateRow {
                    source: r.get(0)?,
                    last_success: r.get(1)?,
                    last_attempt: r.get(2)?,
                    version: r.get(3)?,
                    detail: r.get(4)?,
                    failures: r.get::<_, i64>(5)?.max(0) as u32,
                    last_error: r.get(6)?,
                    next_due: r.get(7)?,
                    items: r.get(8)?,
                })
            })?
            .flatten()
            .collect();
        Ok(rows)
    }

    pub fn get_sync_state(&self, source: &str) -> Result<Option<(i64, String)>> {
        let conn = self.conn.lock().unwrap();
        let mut stmt = conn
            .prepare("SELECT last_success, version FROM sync_state WHERE source = ?1")?;
        let mut rows = stmt.query([source])?;
        if let Some(r) = rows.next()? {
            return Ok(Some((r.get(0)?, r.get(1)?)));
        }
        Ok(None)
    }

    /// Timestamp of the last successful sync for a source (None = never).
    pub fn sync_last_success(&self, source: &str) -> Result<Option<i64>> {
        let conn = self.conn.lock().unwrap();
        let value: Option<i64> = conn
            .query_row(
                "SELECT last_success FROM sync_state WHERE source = ?1",
                [source],
                |r| r.get(0),
            )
            .ok();
        Ok(value)
    }

    // ---- engine state (not settings) ----

    /// Reads a scheduler value the engine has to remember between runs.
    ///
    /// This is deliberately *not* where user settings live (those are
    /// `settings.json`, which the user may edit by hand): it is the engine's own
    /// memory of what it already did - first use is the last scheduled scan, so
    /// an engine restart does not start one, and a machine that never ran one
    /// does not wait a whole interval first.
    pub fn meta_get(&self, key: &str) -> Result<Option<String>> {
        let conn = self.conn.lock().unwrap();
        let mut stmt = conn.prepare("SELECT value FROM meta WHERE key = ?1")?;
        let mut rows = stmt.query([key])?;
        if let Some(r) = rows.next()? {
            return Ok(Some(r.get(0)?));
        }
        Ok(None)
    }

    /// Writes one of those values (insert or replace).
    pub fn meta_set(&self, key: &str, value: &str) -> Result<()> {
        let conn = self.conn.lock().unwrap();
        conn.execute(
            "INSERT INTO meta (key, value) VALUES (?1, ?2)
             ON CONFLICT(key) DO UPDATE SET value = excluded.value",
            [key, value],
        )?;
        Ok(())
    }

    // ---- IOC hashes ----

    pub fn ioc_hash_lookup(&self, sha256: &str) -> Result<Option<String>> {
        let conn = self.conn.lock().unwrap();
        let mut stmt =
            conn.prepare("SELECT source FROM ioc_hashes WHERE sha256 = ?1")?;
        let mut rows = stmt.query([sha256])?;
        Ok(rows.next()?.map(|r| r.get(0)).transpose()?)
    }

    pub fn add_ioc_hashes(&self, hashes: &[(String, String)]) -> Result<usize> {
        let conn = self.conn.lock().unwrap();
        let mut inserted = 0usize;
        for (hash, source) in hashes {
            let n = conn.execute(
                "INSERT OR IGNORE INTO ioc_hashes VALUES (?1, ?2, strftime('%s','now'))",
                rusqlite::params![hash, source],
            )?;
            inserted += n;
        }
        Ok(inserted)
    }

    /// Full IOC hash map for the scan loop (SQLite only on open/close, not per file).
    pub fn dump_ioc_hashes(&self) -> Result<std::collections::HashMap<String, String>> {
        let conn = self.conn.lock().unwrap();
        let mut stmt = conn.prepare("SELECT sha256, source FROM ioc_hashes")?;
        let rows = stmt
            .query_map([], |r| Ok((r.get::<_, String>(0)?, r.get::<_, String>(1)?)))?
            .flatten()
            .collect();
        Ok(rows)
    }

    pub fn add_ioc_domain(&self, domain: &str, source: &str) -> Result<()> {
        let conn = self.conn.lock().unwrap();
        conn.execute(
            "INSERT OR IGNORE INTO ioc_domains VALUES (?1, ?2, 'block', strftime('%s','now'))",
            rusqlite::params![domain, source],
        )?;
        Ok(())
    }

    pub fn ioc_hash_count(&self) -> Result<u64> {
        let conn = self.conn.lock().unwrap();
        Ok(conn.query_row("SELECT COUNT(*) FROM ioc_hashes", [], |r| r.get(0))?)
    }

    /// Bulk domain insert for a feed; returns how many were new. `INSERT OR
    /// IGNORE` keeps a re-sync from rewriting 76k rows every time.
    pub fn add_ioc_domains(&self, domains: &[(String, String)], category: &str) -> Result<usize> {
        let mut conn = self.conn.lock().unwrap();
        let tx = conn.transaction()?;
        let mut inserted = 0usize;
        {
            let mut stmt = tx.prepare(
                "INSERT OR IGNORE INTO ioc_domains
                   (domain, source, category, added_at)
                 VALUES (?1, ?2, ?3, strftime('%s','now'))",
            )?;
            for (domain, source) in domains {
                inserted += stmt.execute(rusqlite::params![domain, source, category])?;
            }
        }
        tx.commit()?;
        Ok(inserted)
    }

    pub fn ioc_domain_count(&self) -> Result<u64> {
        let conn = self.conn.lock().unwrap();
        Ok(conn.query_row("SELECT COUNT(*) FROM ioc_domains", [], |r| r.get(0))?)
    }

    /// `(manual, intel)` domain counts: what the user blocked by hand
    /// (`ids_manual`, written into the hosts file) versus what the intel
    /// feeds taught the scanner (known, but not DNS-applied unless the
    /// user also blocks them). The IDS screen shows both, labelled.
    pub fn ioc_domain_source_counts(&self) -> Result<(u64, u64)> {
        let conn = self.conn.lock().unwrap();
        let manual: u64 = conn.query_row(
            "SELECT COUNT(*) FROM ioc_domains WHERE source = 'ids_manual'",
            [],
            |r| r.get(0),
        )?;
        let intel: u64 = conn.query_row(
            "SELECT COUNT(*) FROM ioc_domains WHERE source != 'ids_manual'",
            [],
            |r| r.get(0),
        )?;
        Ok((manual, intel))
    }

    /// Which source taught us this domain, if any.
    pub fn ioc_domain_source(&self, domain: &str) -> Option<String> {
        let conn = self.conn.lock().unwrap();
        conn.query_row(
            "SELECT source FROM ioc_domains WHERE domain = ?1",
            [domain],
            |r| r.get(0),
        )
        .ok()
    }

    /// Forgets a manually blocked domain (the hosts entry is removed by
    /// the caller); intel rows for the same name are left alone.
    pub fn remove_manual_ioc_domain(&self, domain: &str) -> Result<()> {
        let conn = self.conn.lock().unwrap();
        conn.execute(
            "DELETE FROM ioc_domains WHERE domain = ?1 AND source = 'ids_manual'",
            [domain],
        )?;
        Ok(())
    }

    // ---- CISA KEV catalog ----

    /// Replaces the catalog. The feed is authoritative and small (a few
    /// thousand rows), so a swap is simpler and safer than diffing: a CVE
    /// removed upstream must stop being reported as actively exploited.
    pub fn set_kev_catalog(&self, rows: &[KevRow]) -> Result<usize> {
        let mut conn = self.conn.lock().unwrap();
        let tx = conn.transaction()?;
        tx.execute("DELETE FROM kev_cves", [])?;
        {
            let mut stmt = tx.prepare(
                "INSERT OR REPLACE INTO kev_cves
                   (cve_id, vendor, product, date_added, due_date, ransomware, synced_at)
                 VALUES (?1,?2,?3,?4,?5,?6,strftime('%s','now'))",
            )?;
            for r in rows {
                stmt.execute(rusqlite::params![
                    r.cve_id,
                    r.vendor,
                    r.product,
                    r.date_added,
                    r.due_date,
                    r.ransomware as i64
                ])?;
            }
        }
        tx.commit()?;
        Ok(rows.len())
    }

    pub fn kev_count(&self) -> Result<u64> {
        let conn = self.conn.lock().unwrap();
        Ok(conn.query_row("SELECT COUNT(*) FROM kev_cves", [], |r| r.get(0))?)
    }

    /// The whole catalog, for annotation passes (the vulnerability scan marks
    /// every CVE it finds that is being exploited in the wild).
    pub fn kev_catalog(&self) -> Result<Vec<KevRow>> {
        let conn = self.conn.lock().unwrap();
        let mut stmt = conn.prepare(
            "SELECT cve_id, vendor, product, date_added, due_date, ransomware
             FROM kev_cves",
        )?;
        let rows = stmt
            .query_map([], |r| {
                Ok(KevRow {
                    cve_id: r.get(0)?,
                    vendor: r.get(1)?,
                    product: r.get(2)?,
                    date_added: r.get(3)?,
                    due_date: r.get(4)?,
                    ransomware: r.get::<_, i64>(5)? != 0,
                })
            })?
            .flatten()
            .collect();
        Ok(rows)
    }

    // ---- quarantine ----

    pub fn record_quarantine(
        &self,
        blob_id: &str,
        original_path: &str,
        reason: &str,
        size: u64,
    ) -> Result<()> {
        let conn = self.conn.lock().unwrap();
        conn.execute(
            "INSERT OR REPLACE INTO quarantine VALUES (?1,?2,?3,strftime('%s','now'),?4,0,0)",
            rusqlite::params![blob_id, original_path, reason, size],
        )?;
        Ok(())
    }

    pub fn mark_restored(&self, blob_id: &str) -> Result<()> {
        let conn = self.conn.lock().unwrap();
        conn.execute(
            "UPDATE quarantine SET restored = 1 WHERE blob_id = ?1",
            [blob_id],
        )?;
        Ok(())
    }

    pub fn mark_deleted(&self, blob_id: &str) -> Result<()> {
        let conn = self.conn.lock().unwrap();
        conn.execute(
            "UPDATE quarantine SET deleted = 1 WHERE blob_id = ?1",
            [blob_id],
        )?;
        Ok(())
    }

    pub fn get_quarantine_entry(&self, blob_id: &str) -> Result<Option<(String, String)>> {
        let conn = self.conn.lock().unwrap();
        let mut stmt = conn
            .prepare("SELECT original_path, reason FROM quarantine WHERE blob_id = ?1")?;
        let mut rows = stmt.query([blob_id])?;
        Ok(rows
            .next()?
            .map(|r| -> rusqlite::Result<(String, String)> { Ok((r.get::<_, String>(0)?, r.get::<_, String>(1)?)) })
            .transpose()?)
    }

    pub fn list_quarantine(
        &self,
    ) -> Result<Vec<crate::scanner::quarantine::QuarantineEntry>> {
        use crate::scanner::quarantine::QuarantineEntry;
        let conn = self.conn.lock().unwrap();
        let mut stmt = conn.prepare(
            "SELECT blob_id, original_path, reason, quarantined_at, size, restored
             FROM quarantine WHERE deleted = 0 ORDER BY quarantined_at DESC",
        )?;
        let rows = stmt.query_map([], |r| {
            Ok(QuarantineEntry {
                blob_id: r.get(0)?,
                original_path: r.get(1)?,
                reason: r.get(2)?,
                quarantined_at: r.get(3)?,
                size: r.get(4)?,
                restored: r.get::<_, i64>(5)? != 0,
            })
        })?;
        Ok(rows.flatten().collect())
    }

    // ---- incidents ----

    pub fn create_incident(&self, title: &str, severity: &str, at: i64) -> Result<i64> {
        let conn = self.conn.lock().unwrap();
        conn.execute(
            "INSERT INTO incidents (title, severity, opened_at, updated_at) VALUES (?1,?2,?3,?3)",
            rusqlite::params![title, severity, at],
        )?;
        Ok(conn.last_insert_rowid())
    }

    pub fn append_incident_event(&self, id: i64, ev: &crate::guard::GuardEvent) -> Result<()> {
        let conn = self.conn.lock().unwrap();
        let seq: i64 = conn.query_row(
            "SELECT COALESCE(MAX(seq),0)+1 FROM incident_events WHERE incident_id = ?1",
            [id],
            |r| r.get(0),
        )?;
        conn.execute(
            "INSERT INTO incident_events (incident_id, seq, payload) VALUES (?1,?2,?3)",
            rusqlite::params![id, seq, serde_json::to_string(ev)?],
        )?;
        Ok(())
    }

    pub fn get_incident(&self, id: i64) -> Result<Option<crate::smart::correlator::Incident>> {
        let conn = self.conn.lock().unwrap();
        let mut stmt = conn.prepare(
            "SELECT incident_id, title, severity, opened_at, updated_at, closed
             FROM incidents WHERE incident_id = ?1",
        )?;
        let mut rows = stmt.query([id])?;
        let Some(row) = rows.next()? else { return Ok(None) };
        let mut inc = crate::smart::correlator::Incident {
            incident_id: row.get(0)?,
            title: row.get(1)?,
            severity: row.get(2)?,
            opened_at: row.get(3)?,
            updated_at: row.get(4)?,
            closed: row.get::<_, i64>(5)? != 0,
            timeline: vec![],
        };
        drop(rows);
        drop(stmt);
        let mut stmt = conn.prepare(
            "SELECT payload FROM incident_events WHERE incident_id = ?1 ORDER BY seq",
        )?;
        let payload_rows = stmt.query_map([id], |r| r.get::<_, String>(0))?;
        for p in payload_rows.flatten() {
            if let Ok(ev) = serde_json::from_str(&p) {
                inc.timeline.push(ev);
            }
        }
        Ok(Some(inc))
    }

    pub fn update_incident(&self, inc: &crate::smart::correlator::Incident) -> Result<()> {
        let conn = self.conn.lock().unwrap();
        let seq: i64 = conn.query_row(
            "SELECT COALESCE(MAX(seq),0) FROM incident_events WHERE incident_id = ?1",
            [inc.incident_id],
            |r| r.get(0),
        )?;
        if let Some(ev) = inc.timeline.last() {
            conn.execute(
                "INSERT OR REPLACE INTO incident_events VALUES (?1,?2,?3)",
                rusqlite::params![inc.incident_id, seq, serde_json::to_string(ev)?],
            )?;
        }
        conn.execute(
            "UPDATE incidents SET severity=?2, updated_at=?3 WHERE incident_id=?1",
            rusqlite::params![inc.incident_id, inc.severity, inc.updated_at],
        )?;
        Ok(())
    }

    pub fn list_incidents(&self, limit: u32) -> Result<Vec<crate::smart::correlator::Incident>> {
        // Open one storage per id — get_incident takes its own lock.
        let ids: Vec<i64> = {
            let conn = self.conn.lock().unwrap();
            let mut stmt = conn.prepare(
                "SELECT incident_id FROM incidents ORDER BY updated_at DESC LIMIT ?1",
            )?;
            stmt.query_map([limit], |r| r.get(0))?
                .flatten()
                .collect()
        };
        let storage = Storage::open()?;
        Ok(ids
            .iter()
            .filter_map(|id| storage.get_incident(*id).ok().flatten())
            .collect())
    }

    pub fn close_incident(&self, id: i64) -> Result<()> {
        let conn = self.conn.lock().unwrap();
        conn.execute("UPDATE incidents SET closed=1 WHERE incident_id=?1", [id])?;
        Ok(())
    }

    // ---- hardening ----

    pub fn save_hardening_snapshot(&self, action_id: &str, snapshot: &str) -> Result<()> {
        let conn = self.conn.lock().unwrap();
        conn.execute(
            "INSERT INTO hardening_snapshots (action_id, snapshot, taken_at) VALUES (?1,?2,strftime('%s','now'))",
            rusqlite::params![action_id, snapshot],
        )?;
        Ok(())
    }

    /// Records an apply/run outcome. `last_applied_at` moves only on a
    /// successful apply/run — a failed attempt or a rollback must not
    /// rewrite when the action last actually took effect — while
    /// `last_result` always says how the latest attempt ended.
    pub fn mark_hardening_applied(
        &self,
        action_id: &str,
        applied: bool,
        result: Option<&str>,
    ) -> Result<()> {
        let conn = self.conn.lock().unwrap();
        conn.execute(
            "INSERT INTO hardening_state (action_id, applied, last_applied_at, last_result)
             VALUES (?1, ?2, CASE WHEN ?2 THEN strftime('%s','now') END, ?3)
             ON CONFLICT(action_id) DO UPDATE SET
               applied = ?2,
               last_applied_at = CASE WHEN ?2 THEN strftime('%s','now')
                                      ELSE hardening_state.last_applied_at END,
               last_result = ?3",
            rusqlite::params![action_id, applied as i64, result],
        )?;
        Ok(())
    }

    pub fn hardening_applied(&self, action_id: &str) -> bool {
        self.hardening_state(action_id)
            .map(|(applied, _, _)| applied)
            .unwrap_or(false)
    }

    /// `(applied, last_applied_at, last_result)` for one action, if it
    /// has ever been applied or run. This is the read half the Windows
    /// list was missing: state was written on every apply and never
    /// read back, so a run-once action looked forever unapplied.
    pub fn hardening_state(
        &self,
        action_id: &str,
    ) -> Option<(bool, Option<i64>, Option<String>)> {
        let conn = self.conn.lock().unwrap();
        conn.query_row(
            "SELECT applied, last_applied_at, last_result
             FROM hardening_state WHERE action_id=?1",
            [action_id],
            |r| {
                Ok((
                    r.get::<_, i64>(0)? != 0,
                    r.get::<_, Option<i64>>(1)?,
                    r.get::<_, Option<String>>(2)?,
                ))
            },
        )
        .ok()
    }

    pub fn latest_hardening_snapshot(&self, action_id: &str) -> Result<Option<String>> {
        let conn = self.conn.lock().unwrap();
        let v: Option<String> = conn
            .query_row(
                "SELECT snapshot FROM hardening_snapshots WHERE action_id=?1
                 ORDER BY taken_at DESC LIMIT 1",
                [action_id],
                |r| r.get(0),
            )
            .ok();
        Ok(v)
    }

    pub fn list_hardening_snapshots(&self) -> Result<Vec<(String, String, i64)>> {
        let conn = self.conn.lock().unwrap();
        let mut stmt = conn.prepare(
            "SELECT action_id, snapshot, taken_at FROM hardening_snapshots
             ORDER BY taken_at DESC LIMIT 50",
        )?;
        let rows = stmt
            .query_map([], |r| {
                Ok((r.get::<_, String>(0)?, r.get::<_, String>(1)?, r.get::<_, i64>(2)?))
            })?
            .flatten()
            .collect();
        Ok(rows)
    }

    // ---- noise learner ----

    pub fn bump_dismissal(&self, category: &str) -> Result<()> {
        let conn = self.conn.lock().unwrap();
        conn.execute(
            "INSERT INTO noise (category, dismissals, muted) VALUES (?1,1,0)
             ON CONFLICT(category) DO UPDATE SET dismissals = dismissals + 1",
            [category],
        )?;
        Ok(())
    }

    pub fn get_dismissal(&self, category: &str) -> Result<i64> {
        let conn = self.conn.lock().unwrap();
        let n: Option<i64> = conn
            .query_row(
                "SELECT dismissals FROM noise WHERE category=?1",
                [category],
                |r| r.get(0),
            )
            .ok();
        Ok(n.unwrap_or(0))
    }

    pub fn set_muted(&self, category: &str, muted: bool) -> Result<()> {
        let conn = self.conn.lock().unwrap();
        conn.execute(
            "INSERT INTO noise (category, dismissals, muted) VALUES (?1,0,?2)
             ON CONFLICT(category) DO UPDATE SET muted = ?2",
            rusqlite::params![category, muted as i64],
        )?;
        Ok(())
    }

    pub fn is_muted(&self, category: &str) -> Result<bool> {
        let conn = self.conn.lock().unwrap();
        let m: Option<i64> = conn
            .query_row("SELECT muted FROM noise WHERE category=?1", [category], |r| r.get(0))
            .ok();
        Ok(m.unwrap_or(0) != 0)
    }

    pub fn all_dismissals(&self) -> Result<Vec<(String, i64)>> {
        let conn = self.conn.lock().unwrap();
        let mut stmt = conn.prepare(
            "SELECT category, dismissals FROM noise WHERE dismissals > 0 ORDER BY dismissals DESC",
        )?;
        let rows = stmt
            .query_map([], |r| Ok((r.get::<_, String>(0)?, r.get::<_, i64>(1)?)))?
            .flatten()
            .collect();
        Ok(rows)
    }

    // ---- scan jobs (resumable) ----

    pub fn create_job(&self, job_id: &str, kind: &str, root: &str, quarantine: bool) -> Result<()> {
        let conn = self.conn.lock().unwrap();
        conn.execute(
            "INSERT INTO jobs
             (job_id, kind, root, state, total, processed, scanned, skipped,
              findings_count, error, quarantine, created_at, updated_at)
             VALUES (?1,?2,?3,'queued',0,0,0,0,0,NULL,?4,
                     strftime('%s','now'),strftime('%s','now'))",
            rusqlite::params![job_id, kind, root, quarantine as i64],
        )?;
        Ok(())
    }

    pub fn set_job_state(&self, job_id: &str, state: &str, error: Option<&str>) -> Result<()> {
        let conn = self.conn.lock().unwrap();
        conn.execute(
            "UPDATE jobs SET state=?2, error=?3, updated_at=strftime('%s','now')
             WHERE job_id=?1",
            rusqlite::params![job_id, state, error],
        )?;
        Ok(())
    }

    /// Stores one chunk of the enumerated, triage-ordered queue.
    pub fn set_job_files(&self, job_id: &str, files: &[(i64, String, i64)]) -> Result<()> {
        let mut conn = self.conn.lock().unwrap();
        let tx = conn.transaction()?;
        {
            let mut stmt = tx.prepare(
                "INSERT OR REPLACE INTO job_files (job_id, seq, path, score)
                 VALUES (?1,?2,?3,?4)",
            )?;
            for (seq, path, score) in files {
                stmt.execute(rusqlite::params![job_id, seq, path, score])?;
            }
        }
        tx.commit()?;
        Ok(())
    }

    pub fn set_job_total(&self, job_id: &str, total: i64) -> Result<()> {
        let conn = self.conn.lock().unwrap();
        conn.execute(
            "UPDATE jobs SET total=?2, updated_at=strftime('%s','now') WHERE job_id=?1",
            rusqlite::params![job_id, total],
        )?;
        Ok(())
    }

    pub fn job_files_after(
        &self,
        job_id: &str,
        after_seq: i64,
        limit: usize,
    ) -> Result<Vec<(i64, String, i64)>> {
        let conn = self.conn.lock().unwrap();
        let mut stmt = conn.prepare(
            "SELECT seq, path, score FROM job_files
             WHERE job_id=?1 AND seq>?2 ORDER BY seq ASC LIMIT ?3",
        )?;
        let rows = stmt
            .query_map(rusqlite::params![job_id, after_seq, limit as i64], |r| {
                Ok((r.get::<_, i64>(0)?, r.get::<_, String>(1)?, r.get::<_, i64>(2)?))
            })?
            .flatten()
            .collect();
        Ok(rows)
    }

    pub fn set_job_progress(
        &self,
        job_id: &str,
        processed: i64,
        scanned: i64,
        skipped: i64,
        findings_count: i64,
    ) -> Result<()> {
        let conn = self.conn.lock().unwrap();
        conn.execute(
            "UPDATE jobs
             SET processed=?2, scanned=?3, skipped=?4, findings_count=?5,
                 updated_at=strftime('%s','now')
             WHERE job_id=?1",
            rusqlite::params![job_id, processed, scanned, skipped, findings_count],
        )?;
        Ok(())
    }

    pub fn add_job_finding(&self, job_id: &str, seq: i64, payload: &str) -> Result<()> {
        let conn = self.conn.lock().unwrap();
        conn.execute(
            "INSERT OR REPLACE INTO job_findings (job_id, seq, payload)
             VALUES (?1,?2,?3)",
            rusqlite::params![job_id, seq, payload],
        )?;
        Ok(())
    }

    pub fn job_findings(&self, job_id: &str) -> Result<Vec<String>> {
        let conn = self.conn.lock().unwrap();
        let mut stmt = conn.prepare(
            "SELECT payload FROM job_findings WHERE job_id=?1 ORDER BY seq ASC",
        )?;
        let rows = stmt
            .query_map([job_id], |r| r.get::<_, String>(0))?
            .flatten()
            .collect();
        Ok(rows)
    }

    pub fn get_job(&self, job_id: &str) -> Result<Option<JobRow>> {
        let conn = self.conn.lock().unwrap();
        let mut stmt = conn.prepare(
            "SELECT job_id, kind, root, state, total, processed, scanned, skipped,
                    findings_count, error, quarantine, created_at, updated_at
             FROM jobs WHERE job_id=?1",
        )?;
        let row = stmt
            .query_row([job_id], map_job)
            .ok();
        Ok(row)
    }

    pub fn list_jobs(&self, limit: u32) -> Result<Vec<JobRow>> {
        let conn = self.conn.lock().unwrap();
        let mut stmt = conn.prepare(
            "SELECT job_id, kind, root, state, total, processed, scanned, skipped,
                    findings_count, error, quarantine, created_at, updated_at
             FROM jobs ORDER BY created_at DESC LIMIT ?1",
        )?;
        let rows = stmt.query_map([limit as i64], map_job)?.flatten().collect();
        Ok(rows)
    }

    /// Jobs that were in flight when the engine stopped (or that never started).
    pub fn resumable_jobs(&self) -> Result<Vec<JobRow>> {
        let conn = self.conn.lock().unwrap();
        let mut stmt = conn.prepare(
            "SELECT job_id, kind, root, state, total, processed, scanned, skipped,
                    findings_count, error, quarantine, created_at, updated_at
             FROM jobs WHERE state IN ('queued','running','interrupted')
             ORDER BY created_at ASC",
        )?;
        let rows = stmt.query_map([], map_job)?.flatten().collect();
        Ok(rows)
    }

    /// Marks every unfinished job as interrupted (called at engine startup).
    pub fn mark_jobs_interrupted(&self) -> Result<usize> {
        let conn = self.conn.lock().unwrap();
        let n = conn.execute(
            "UPDATE jobs SET state='interrupted', updated_at=strftime('%s','now')
             WHERE state IN ('queued','running')",
            [],
        )?;
        Ok(n)
    }
}

/// Adds a column to an existing table when an older database lacks it.
/// `CREATE TABLE IF NOT EXISTS` never upgrades a table that already exists, so
/// this is what keeps a shipped install in step with the schema. Names are
/// compile-time constants at every call site (never feed data).
fn ensure_column(conn: &Connection, table: &str, column: &str, decl: &str) -> Result<()> {
    let mut stmt = conn.prepare(&format!("PRAGMA table_info({table})"))?;
    let present = stmt
        .query_map([], |r| r.get::<_, String>(1))?
        .flatten()
        .any(|name| name == column);
    drop(stmt);
    if !present {
        conn.execute_batch(&format!(
            "ALTER TABLE {table} ADD COLUMN {column} {decl};"
        ))?;
    }
    Ok(())
}

fn map_job(r: &rusqlite::Row<'_>) -> rusqlite::Result<JobRow> {
    Ok(JobRow {
        job_id: r.get(0)?,
        kind: r.get(1)?,
        root: r.get(2)?,
        state: r.get(3)?,
        total: r.get(4)?,
        processed: r.get(5)?,
        scanned: r.get(6)?,
        skipped: r.get(7)?,
        findings_count: r.get(8)?,
        error: r.get(9)?,
        quarantine: r.get::<_, i64>(10)? != 0,
        created_at: r.get(11)?,
        updated_at: r.get(12)?,
    })
}

#[derive(Debug, Clone, serde::Serialize)]
pub struct JobRow {
    pub job_id: String,
    pub kind: String,
    pub root: String,
    pub state: String,
    pub total: i64,
    pub processed: i64,
    pub scanned: i64,
    pub skipped: i64,
    pub findings_count: i64,
    pub error: Option<String>,
    #[serde(skip)]
    pub quarantine: bool,
    pub created_at: i64,
    pub updated_at: i64,
}

#[derive(Debug, serde::Serialize)]
pub struct CachedCve {
    pub cve_id: String,
    pub cvss: f64,
    pub description: String,
    pub published: String,
}

/// Per-source intel state. `next_due` is what the scheduler reads and the Intel
/// screen shows; `last_success` survives failures on purpose.
#[derive(Debug, Clone, serde::Serialize)]
pub struct SyncStateRow {
    pub source: String,
    pub last_success: Option<i64>,
    pub last_attempt: Option<i64>,
    pub version: Option<String>,
    pub detail: Option<String>,
    pub failures: u32,
    pub last_error: Option<String>,
    pub next_due: Option<i64>,
    pub items: i64,
}

/// One CISA KEV catalog entry (actively exploited in the wild).
#[derive(Debug, Clone, serde::Serialize)]
pub struct KevRow {
    pub cve_id: String,
    pub vendor: String,
    pub product: String,
    pub date_added: String,
    pub due_date: String,
    pub ransomware: bool,
}
