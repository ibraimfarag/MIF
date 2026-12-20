//! File inspection (hash + reputation + properties) and secure shred,
//! behind the Explorer submenu (D-081). The engine owns OS access, so
//! both live here, not in the UI.
//!
//! Shred is deliberately narrow: regular files only, never a folder
//! tree, never a system location, never this product's own files, and
//! the UI confirms by name first. One overwrite pass with random bytes,
//! fsync, rename to a random name, then delete. On SSDs wear-levelling
//! means no overwrite can promise the old blocks are gone — the UI
//! says exactly that instead of overselling "secure".

use anyhow::{bail, Context, Result};
use serde_json::{json, Value};
use sha2::{Digest, Sha256};
use std::io::{Read, Seek, SeekFrom, Write};
use std::path::{Path, PathBuf};

fn sha256_file(path: &Path) -> Result<String> {
    let mut file = std::fs::File::open(path)
        .with_context(|| format!("opening {}", path.display()))?;
    let mut hasher = Sha256::new();
    let mut buf = [0u8; 64 * 1024];
    loop {
        let n = file.read(&mut buf)?;
        if n == 0 {
            break;
        }
        hasher.update(&buf[..n]);
    }
    Ok(hex::encode(hasher.finalize()))
}

/// Hash, reputation and properties for one path. Reputation is the
/// local IOC hash cache (known-bad source or honestly "unknown") —
/// no cloud lookup is invented for a nicer word.
pub fn inspect(path: &str) -> Result<Value> {
    let target = Path::new(path);
    let meta = std::fs::metadata(target)
        .with_context(|| format!("path does not exist: {path}"))?;
    let modified = meta
        .modified()
        .ok()
        .and_then(|t| t.duration_since(std::time::UNIX_EPOCH).ok())
        .map(|d| d.as_secs() as i64);
    let (sha256, reputation) = if meta.is_file() {
        let hash = sha256_file(target)?;
        let source = crate::storage::sqlite::Storage::open()
            .ok()
            .and_then(|s| s.ioc_hash_lookup(&hash).ok().flatten());
        let reputation = match source {
            Some(source) => json!({"verdict": "known_bad", "source": source}),
            None => json!({"verdict": "unknown", "source": null}),
        };
        (Some(hash), reputation)
    } else {
        (None, json!({"verdict": "not_a_file", "source": null}))
    };
    let signer = if meta.is_file() {
        crate::platform::signature::embedded_signer_thumbprint(target)
    } else {
        None
    };
    Ok(json!({
        "path": path,
        "kind": if meta.is_dir() { "folder" } else { "file" },
        "size_bytes": if meta.is_file() { Some(meta.len()) } else { None },
        "modified_unix": modified,
        "readonly": meta.permissions().readonly(),
        "sha256": sha256,
        "signer_thumbprint": signer,
        "reputation": reputation,
    }))
}

/// Locations shred must never touch, whatever the UI confirmed.
fn shred_refusal(path: &Path) -> Option<&'static str> {
    if !path.is_absolute() {
        return Some("path must be absolute");
    }
    let lower = path.to_string_lossy().to_ascii_lowercase();
    for root in [
        r"c:\windows",
        r"c:\program files",
        r"c:\program files (x86)",
        r"c:\programdata",
        "/usr",
        "/etc",
        "/bin",
        "/sbin",
        "/system",
    ] {
        if lower == root || lower.starts_with(&format!(r"{root}\")) || lower.starts_with(&format!("{root}/")) {
            return Some("system locations cannot be shredded");
        }
    }
    if let Ok(own) = std::env::current_exe() {
        if let Some(dir) = own.parent() {
            if path.starts_with(dir) {
                return Some("MICS's own files cannot be shredded");
            }
        }
    }
    // A drive/filesystem root is never a file, but say so plainly.
    if path.parent().is_none() {
        return Some("a root cannot be shredded");
    }
    None
}

/// Overwrite-then-delete one regular file. Returns bytes overwritten.
pub fn shred(path: &str) -> Result<Value> {
    let target = PathBuf::from(path);
    if let Some(reason) = shred_refusal(&target) {
        bail!("{reason}: {path}");
    }
    let meta = std::fs::symlink_metadata(&target)
        .with_context(|| format!("path does not exist: {path}"))?;
    if meta.file_type().is_symlink() {
        bail!("a link is not shredded; shred its target explicitly: {path}");
    }
    if !meta.is_file() {
        bail!("only regular files can be shredded, not folders: {path}");
    }
    let size = meta.len();
    {
        let mut file = std::fs::OpenOptions::new()
            .write(true)
            .open(&target)
            .with_context(|| format!("opening {path} for overwrite"))?;
        // Random overwrite in bounded chunks; a small xorshift seeded
        // from time+pid is enough — the point is destroying content,
        // not generating keys.
        let mut state = (std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .map(|d| d.as_nanos() as u64)
            .unwrap_or(0x9e3779b97f4a7c15))
            ^ (std::process::id() as u64).rotate_left(32)
            | 1;
        let mut buf = vec![0u8; 64 * 1024];
        let mut remaining = size;
        while remaining > 0 {
            for chunk in buf.chunks_mut(8) {
                state ^= state << 13;
                state ^= state >> 7;
                state ^= state << 17;
                chunk.copy_from_slice(&state.to_le_bytes()[..chunk.len()]);
            }
            let n = remaining.min(buf.len() as u64) as usize;
            file.write_all(&buf[..n])?;
            remaining -= n as u64;
        }
        file.flush()?;
        file.sync_all()?;
        // Truncate too, so even the length does not survive a rename race.
        file.seek(SeekFrom::Start(0))?;
        file.set_len(0)?;
        file.sync_all()?;
    }
    // Rename to a random name so the original name leaves the directory
    // entry, then delete.
    let renamed = target.with_file_name(format!(
        ".mics-shred-{}-{}",
        std::process::id(),
        std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .map(|d| d.as_nanos())
            .unwrap_or(0)
    ));
    let final_path = if std::fs::rename(&target, &renamed).is_ok() {
        renamed
    } else {
        target.clone()
    };
    std::fs::remove_file(&final_path)
        .with_context(|| format!("deleting shredded file {path}"))?;
    Ok(json!({"status": "shredded", "path": path, "bytes_overwritten": size}))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn shred_refuses_system_and_relative_paths() {
        assert!(shred_refusal(Path::new(r"C:\Windows\System32\kernel32.dll")).is_some());
        assert!(shred_refusal(Path::new("relative.txt")).is_some());
        #[cfg(windows)]
        assert!(shred_refusal(Path::new(r"C:\Users\me\Downloads\sample.exe")).is_none());
        #[cfg(not(windows))]
        assert!(shred_refusal(Path::new("/home/me/Downloads/sample.bin")).is_none());
    }

    #[test]
    fn shred_overwrites_and_removes_a_file() {
        let dir = std::env::temp_dir().join(format!("mics-shred-test-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let file = dir.join("secret.txt");
        std::fs::write(&file, vec![b'A'; 100_000]).unwrap();
        let out = shred(&file.to_string_lossy()).unwrap();
        assert_eq!(out["bytes_overwritten"], 100_000);
        assert!(!file.exists());
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn inspect_hashes_and_reports_unknown_reputation() {
        let dir = std::env::temp_dir().join(format!("mics-inspect-test-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let file = dir.join("a.txt");
        std::fs::write(&file, b"abc").unwrap();
        let out = inspect(&file.to_string_lossy()).unwrap();
        assert_eq!(
            out["sha256"],
            "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        );
        assert_eq!(out["kind"], "file");
        let _ = std::fs::remove_dir_all(&dir);
    }
}
