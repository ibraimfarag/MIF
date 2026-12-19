//! Secrets at rest on unix: the file-key fallback, stated plainly.
//!
//! Windows protects the secrets document and the quarantine master key
//! with DPAPI (machine scope). The unix equivalents are the macOS
//! Keychain and the Linux Secret Service; neither is wired yet
//! (`docs/PLATFORM-PARITY.md` §3 blocker 4). Until they are, the key
//! material lives in a sibling file with mode `0600` inside the data
//! directory, and the protected document is AES-256-GCM under a key
//! from that file.
//!
//! What this does and does not buy, honestly:
//! * a copy of `secrets.dat` alone (backup, synced folder, bug report)
//!   is not a credential — the key file is a separate file;
//! * another local user cannot read either file (`0600`, and the data
//!   directory is per-user);
//! * a process running as the same user, or root, can read both. That
//!   is the same limit DPAPI machine scope has against a local admin,
//!   and weaker than a real keychain against same-user malware. The
//!   register must keep saying so until Keychain/Secret Service lands.

use anyhow::{bail, Context, Result};
use std::io::Write;
use std::os::unix::fs::{OpenOptionsExt, PermissionsExt};
use std::path::Path;

/// Loads the 32-byte key in `path`, creating it `0600` on first use.
/// An existing file with the wrong length is refused, never truncated
/// into a new key that would orphan everything encrypted under the old.
pub fn load_or_create_key(path: &Path) -> Result<[u8; 32]> {
    match std::fs::read(path) {
        Ok(bytes) => {
            let key: [u8; 32] = bytes.try_into().map_err(|_| {
                anyhow::anyhow!(
                    "{} is not a 32-byte key file; refusing to replace it",
                    path.display()
                )
            })?;
            // Tighten a key file an older build or a copy left readable.
            let _ = std::fs::set_permissions(path, std::fs::Permissions::from_mode(0o600));
            Ok(key)
        }
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => {
            if let Some(parent) = path.parent() {
                std::fs::create_dir_all(parent)
                    .with_context(|| format!("create {}", parent.display()))?;
            }
            let mut key = [0u8; 32];
            getrandom::fill(&mut key).map_err(|e| anyhow::anyhow!("rng failed: {e}"))?;
            // create_new + 0600 from the first byte: the key is never
            // briefly world-readable, and two engines racing to create
            // it cannot both win — the loser re-reads the winner's key.
            match std::fs::OpenOptions::new()
                .write(true)
                .create_new(true)
                .mode(0o600)
                .open(path)
            {
                Ok(mut file) => {
                    file.write_all(&key)
                        .with_context(|| format!("write {}", path.display()))?;
                    Ok(key)
                }
                Err(e) if e.kind() == std::io::ErrorKind::AlreadyExists => {
                    load_or_create_key(path)
                }
                Err(e) => Err(e).with_context(|| format!("create {}", path.display())),
            }
        }
        Err(e) => Err(e).with_context(|| format!("read {}", path.display())),
    }
}

/// AES-256-GCM encrypt under the key file at `key_path`.
/// Wire shape: `nonce(12) || ciphertext`, the same shape quarantine
/// blobs already use.
#[allow(deprecated)] // aes-gcm 0.11 from_slice, as in quarantine
pub fn protect(key_path: &Path, plain: &[u8]) -> Result<Vec<u8>> {
    use aes_gcm::aead::{Aead, KeyInit};
    let key = load_or_create_key(key_path)?;
    let cipher = aes_gcm::Aes256Gcm::new(aes_gcm::Key::<aes_gcm::Aes256Gcm>::from_slice(&key));
    let mut nonce = [0u8; 12];
    getrandom::fill(&mut nonce).map_err(|e| anyhow::anyhow!("rng failed: {e}"))?;
    let ciphertext = cipher
        .encrypt(aes_gcm::Nonce::from_slice(&nonce), plain)
        .map_err(|e| anyhow::anyhow!("AES-GCM encrypt failed: {e}"))?;
    let mut out = Vec::with_capacity(12 + ciphertext.len());
    out.extend_from_slice(&nonce);
    out.extend_from_slice(&ciphertext);
    Ok(out)
}

/// Reverses [`protect`]. A document encrypted under a different key
/// file fails the GCM tag and is refused, not partially read.
#[allow(deprecated)]
pub fn unprotect(key_path: &Path, blob: &[u8]) -> Result<Vec<u8>> {
    use aes_gcm::aead::{Aead, KeyInit};
    if blob.len() <= 12 {
        bail!("protected document is too short to be ours");
    }
    let key = load_or_create_key(key_path)?;
    let cipher = aes_gcm::Aes256Gcm::new(aes_gcm::Key::<aes_gcm::Aes256Gcm>::from_slice(&key));
    cipher
        .decrypt(aes_gcm::Nonce::from_slice(&blob[..12]), &blob[12..])
        .map_err(|e| anyhow::anyhow!("AES-GCM decrypt failed: {e}"))
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::os::unix::fs::PermissionsExt;

    #[test]
    fn the_key_file_is_0600_and_the_roundtrip_holds() {
        let dir = std::env::temp_dir().join(format!("mics-keystore-test-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        let key_path = dir.join(".secrets.key");
        let blob = protect(&key_path, b"the credential").unwrap();
        assert!(!blob.windows(14).any(|w| w == b"the credential"));
        assert_eq!(unprotect(&key_path, &blob).unwrap(), b"the credential");
        let mode = std::fs::metadata(&key_path).unwrap().permissions().mode() & 0o777;
        assert_eq!(mode, 0o600, "key file must be owner-only");
        // A damaged blob is refused.
        let mut damaged = blob.clone();
        damaged[20] ^= 0xff;
        assert!(unprotect(&key_path, &damaged).is_err());
        let _ = std::fs::remove_dir_all(&dir);
    }
}
