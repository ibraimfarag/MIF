//! Signature verification on unix: an honest refusal, not a stub that
//! says yes.
//!
//! Windows answers this with Authenticode (`WinVerifyTrust`) and pins
//! the release certificate. macOS has `codesign`/notarization and Linux
//! has distro package signing; neither is wired yet
//! (`docs/PLATFORM-PARITY.md` §3 blockers 4 and 7), so every question
//! here answers "cannot prove it" in the shape its caller already
//! handles: `trust` is `NotOurs`, embedded-signer reads are `None`,
//! and the update path's verify steps fail with the reason named.
//! Nothing on unix may claim a file is signed by us until a real
//! verifier lands behind this same API.
//!
//! The [`Pin`] logic itself is portable and identical to Windows, so
//! the day a verifier exists the pinning rules do not change.

use anyhow::{bail, Context, Result};

/// Same fallback name as Windows (see the Windows module, D-016/D-051).
pub const EXPECTED_SIGNER_CN: &str = "MI CS Code Signing";

/// The test hook that pins an update manifest to a thumbprint (D-047).
pub const ENV_UPDATE_SIGNER_THUMBPRINT: &str = "MICS_UPDATE_SIGNER_THUMBPRINT";

/// A signature that verified, and who made it. Never constructed on
/// unix yet — the type exists so callers compile unchanged.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct VerifiedSigner {
    pub name: Option<String>,
    pub thumbprint: String,
}

const UNSUPPORTED: &str = "signature verification is not implemented on this platform yet \
    (macOS needs codesign/notarization verification, Linux needs distro package signing); \
    refusing to treat the file as signed";

/// Refused: no detached-signature verifier on unix yet.
pub fn verify_detached(_content: &[u8], _signature: &[u8]) -> Result<VerifiedSigner> {
    bail!("{UNSUPPORTED}")
}

/// Same transition certificates as Windows: the published feed signer
/// and the staged release signer, trusted by thumbprint only.
pub const TRANSITION_THUMBPRINTS: [&str; 2] = [
    "c44bbe30aebca17c50bde031276164b1f4937461",
    "906fc8a0cec2916715d8e578eb8e31b13a577db7",
];

/// The certificate an update path will accept (D-016, D-051).
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Pin {
    Thumbprint(String),
    Thumbprints(Vec<String>),
    Name(&'static str),
}

impl Pin {
    pub fn accepts(&self, name: Option<&str>, thumbprint: Option<&str>) -> bool {
        match self {
            Pin::Thumbprint(pinned) => {
                thumbprint.is_some_and(|got| got.eq_ignore_ascii_case(pinned))
            }
            Pin::Thumbprints(pinned) => thumbprint.is_some_and(|got| {
                pinned.iter().any(|p| got.eq_ignore_ascii_case(p))
            }),
            Pin::Name(cn) => name.is_some_and(|got| got.eq_ignore_ascii_case(cn)),
        }
    }

    pub fn describe(&self) -> String {
        match self {
            Pin::Thumbprint(pinned) => format!("the certificate with thumbprint {pinned}"),
            Pin::Thumbprints(pinned) => {
                format!("one of the certificates with thumbprints {}", pinned.join(", "))
            }
            Pin::Name(cn) => format!("\"{cn}\""),
        }
    }
}

/// The pin every update decision uses. On unix only the environment
/// hook can name one; this engine carries no verifiable signature of
/// its own, so the fallback is the release name — which no unix file
/// can currently prove, and that is the point.
pub fn update_pin() -> Result<Pin> {
    Ok(match pinned_update_thumbprint()? {
        Some(thumbprint) => Pin::Thumbprint(thumbprint),
        // Compiled-in transition thumbprints always exist, so there is
        // no name-only fallback to weaken to.
        None => Pin::Thumbprints(
            TRANSITION_THUMBPRINTS.iter().map(|t| t.to_string()).collect(),
        ),
    })
}

/// The thumbprint from [`ENV_UPDATE_SIGNER_THUMBPRINT`], if set.
pub fn pinned_update_thumbprint() -> Result<Option<String>> {
    match std::env::var_os(ENV_UPDATE_SIGNER_THUMBPRINT) {
        Some(value) => normalise_thumbprint(&value.to_string_lossy()).map(Some),
        None => Ok(None),
    }
}

/// A SHA-1 thumbprint in the one spelling this module compares.
pub fn normalise_thumbprint(value: &str) -> Result<String> {
    let hex = value.trim().replace([' ', ':', '-'], "").to_lowercase();
    if hex.len() != 40 || !hex.bytes().all(|b| b.is_ascii_hexdigit()) {
        bail!(
            "{} is not a SHA-1 thumbprint (40 hex digits): {value:?}",
            ENV_UPDATE_SIGNER_THUMBPRINT
        );
    }
    Ok(hex)
}

/// `None`: no unix signature can be accepted yet. A missing file is
/// still an error, matching Windows — "gone" is not "unsigned".
pub fn signer_name(path: &std::path::Path) -> Result<Option<String>> {
    std::fs::metadata(path)
        .with_context(|| format!("stat {}", path.display()))?;
    Ok(None)
}

/// Refused for every file, with the reason — never a silent pass.
pub fn require_signed_by_pin(path: &std::path::Path, _pin: &Pin) -> Result<()> {
    bail!("{}: {UNSUPPORTED}", path.display())
}

/// What the package self-check needs to know (D-025), same three
/// answers as Windows.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Trust {
    Ours,
    UntrustedRoot,
    NotOurs,
}

/// Always `NotOurs` on unix until a verifier exists.
pub fn trust(_path: &std::path::Path) -> Result<Trust> {
    Ok(Trust::NotOurs)
}

/// No readable embedded signature on unix yet.
pub fn embedded_signer_name(_path: &std::path::Path) -> Option<String> {
    None
}

pub fn embedded_signer_identity(_path: &std::path::Path) -> Option<VerifiedSigner> {
    None
}

pub fn embedded_signer_thumbprint(_path: &std::path::Path) -> Option<String> {
    None
}

/// True when two thumbprints name the same certificate; an absent
/// signer is never a match.
pub fn same_signer(ours: Option<&str>, theirs: Option<&str>) -> bool {
    matches!((ours, theirs), (Some(a), Some(b)) if a.eq_ignore_ascii_case(b))
}

/// This engine has no verifiable signature of its own on unix.
pub fn own_thumbprint() -> Option<&'static str> {
    None
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn nothing_is_trusted_by_default() {
        assert_eq!(trust(std::path::Path::new("/bin/true")).unwrap(), Trust::NotOurs);
        assert!(verify_detached(b"x", b"y").is_err());
        assert!(!same_signer(None, None));
        assert!(own_thumbprint().is_none());
    }

    #[test]
    fn the_pin_rules_match_windows() {
        let pin = Pin::Thumbprint("ab".repeat(20));
        assert!(pin.accepts(None, Some(&"AB".repeat(20))));
        assert!(!pin.accepts(Some(EXPECTED_SIGNER_CN), None));
        assert_eq!(
            normalise_thumbprint("AB AB").unwrap_err().to_string().contains("40 hex"),
            true
        );
    }
}
