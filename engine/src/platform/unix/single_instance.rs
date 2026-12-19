//! Single-instance guard (D-006), unix form: an exclusive `flock` on a
//! lockfile in the runtime directory. The lock is held by the open file
//! description, so a crashed engine releases it with the process — no
//! stale-lock cleanup, and a second engine sees the lock taken and
//! exits quietly so the UI connects to the running one instead.
//!
//! The lockfile lives beside the IPC socket (`super::pipe`), so the
//! `MICS_PIPE_NAME` test isolation isolates the singleton too.

use std::fs::{File, OpenOptions};
use std::os::unix::io::AsRawFd;
use std::path::PathBuf;

/// Held for the lifetime of the process; dropping it releases the lock.
/// `None` means "no lock was taken" (test isolation hook).
pub struct InstanceGuard(Option<File>);

fn lock_path() -> PathBuf {
    let socket = super::pipe::resolved_socket_path();
    socket.with_extension("lock")
}

/// Returns `Some` when this process owns the engine slot, `None` when
/// another engine is already running (or the lock cannot be taken —
/// refusing to start a rival is the safe side of that failure).
///
/// `MICS_NO_SINGLETON=1` is the same test hook as on Windows.
pub fn acquire() -> Option<InstanceGuard> {
    if std::env::var("MICS_NO_SINGLETON").is_ok() {
        return Some(InstanceGuard(None));
    }
    let path = lock_path();
    if let Some(parent) = path.parent() {
        let _ = std::fs::create_dir_all(parent);
    }
    use std::os::unix::fs::OpenOptionsExt;
    // O_NOFOLLOW: a symlinked lockfile in a shared runtime dir must
    // not make the engine flock (and hold) somebody else's file.
    let file = OpenOptions::new()
        .create(true)
        .write(true)
        .truncate(false)
        .mode(0o600)
        .custom_flags(libc::O_NOFOLLOW)
        .open(&path)
        .ok()?;
    // SAFETY: `file` is open for the whole call; LOCK_NB makes a held
    // lock an immediate EWOULDBLOCK instead of a wait.
    let rc = unsafe { libc::flock(file.as_raw_fd(), libc::LOCK_EX | libc::LOCK_NB) };
    if rc != 0 {
        return None;
    }
    Some(InstanceGuard(Some(file)))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_lock_is_exclusive_and_released_on_drop() {
        // A private socket name keeps this test off the real slot.
        let dir = std::env::temp_dir().join(format!("mics-singleton-test-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let socket = dir.join("engine.sock");
        // SAFETY: single-threaded test setup; the variable is restored.
        unsafe { std::env::set_var("MICS_PIPE_NAME", &socket) };
        let first = acquire().expect("first acquire takes the slot");
        assert!(acquire().is_none(), "a second engine must be refused");
        drop(first);
        assert!(acquire().is_some(), "dropping releases the slot");
        unsafe { std::env::remove_var("MICS_PIPE_NAME") };
        let _ = std::fs::remove_dir_all(&dir);
    }
}
