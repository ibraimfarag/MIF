//! Package integrity on unix: honestly `unverified`.
//!
//! The Windows check reads a signed manifest resource injected into
//! the executable and classifies its Authenticode signature. No unix
//! package carries that yet (macOS needs a signed/notarized bundle,
//! Linux a signed package — `docs/PLATFORM-PARITY.md` §3 blockers 6
//! and 7), so `status.integrity` answers `unverified` with the reason
//! named, and no card is raised: a developer build is not a tampered
//! release, and a signal that always fires says nothing (D-025).

use std::path::Path;
use std::sync::OnceLock;

/// The three answers `status.integrity` reports (D-025), same words
/// as Windows.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Integrity {
    Ok,
    UntrustedCertificate,
    Unverified,
}

impl Integrity {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Ok => "ok",
            Self::UntrustedCertificate => "untrusted-certificate",
            Self::Unverified => "unverified",
        }
    }
}

/// The verdict, plus what a support case needs to read.
#[derive(Debug, Clone)]
pub struct Report {
    pub state: Integrity,
    pub manifest: bool,
    pub files: usize,
    pub version: Option<String>,
    pub detail: Option<String>,
}

/// The verdict for this process, computed once.
pub fn state() -> &'static Report {
    static REPORT: OnceLock<Report> = OnceLock::new();
    REPORT.get_or_init(|| check(&std::env::current_exe().unwrap_or_default()))
}

/// Logs the verdict once. No desktop card on unix: there is no signed
/// manifest to be violated yet.
pub fn start(_announce: bool) {
    let report = state();
    if let Some(detail) = &report.detail {
        tracing::info!("package integrity: unverified - {detail}");
    }
}

/// The whole check for one executable: on unix, the honest answer.
pub fn check(_exe: &Path) -> Report {
    Report {
        state: Integrity::Unverified,
        manifest: false,
        files: 0,
        version: None,
        detail: Some(
            "no signed package manifest exists for this platform yet \
             (macOS: signed/notarized bundle, Linux: signed package)"
                .into(),
        ),
    }
}
