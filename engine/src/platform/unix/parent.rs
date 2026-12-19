//! The engine's other end: the app that started it (D-039), unix form.
//!
//! There is no waitable handle for a non-child process, so the watcher
//! polls existence with `kill(pid, 0)` once a second and cross-checks
//! that the pid still names the same image it started with — a recycled
//! pid must not keep the engine alive for a stranger. When the app is
//! gone the engine asks itself to stop (`crate::lifecycle`), exactly as
//! on Windows.

use std::path::PathBuf;
use std::time::Duration;

/// A watched app process: its pid and the image it had when attached.
pub struct ParentWatch {
    pid: u32,
    image: Option<PathBuf>,
}

impl ParentWatch {
    /// `Some` when `pid` exists now; `None` when it is already gone —
    /// an app that ended before the engine attached, which is a reason
    /// to stop now, not an error to report.
    pub fn attach(pid: u32) -> Option<ParentWatch> {
        if !exists(pid) {
            return None;
        }
        Some(ParentWatch {
            pid,
            image: super::caller::describe(pid).ok().map(|c| c.image),
        })
    }

    /// Blocks until the app exits or `millis` elapse; `true` = exited.
    pub fn wait(&self, millis: u32) -> bool {
        let deadline = std::time::Instant::now() + Duration::from_millis(u64::from(millis));
        loop {
            if !self.alive() {
                return true;
            }
            if std::time::Instant::now() >= deadline {
                return false;
            }
            std::thread::sleep(Duration::from_millis(200));
        }
    }

    fn alive(&self) -> bool {
        if !exists(self.pid) {
            return false;
        }
        // Pid recycling: if the image we attached to is known and the
        // pid now names a different one, our app is gone.
        match (&self.image, super::caller::describe(self.pid)) {
            (Some(want), Ok(now)) => &now.image == want,
            _ => true,
        }
    }
}

fn exists(pid: u32) -> bool {
    // pid_t is signed: a huge --parent value would cast negative and
    // kill(-1, 0) probes every process instead of one app.
    if pid == 0 || pid > i32::MAX as u32 {
        return false;
    }
    // SAFETY: signal 0 only probes existence/permission.
    let rc = unsafe { libc::kill(pid as libc::pid_t, 0) };
    if rc == 0 {
        return true;
    }
    // EPERM means it exists but belongs to someone else.
    std::io::Error::last_os_error().raw_os_error() == Some(libc::EPERM)
}

/// Watches the app that started this engine and asks for a clean stop
/// when it ends. A plain thread, like the watchdog.
pub fn watch_parent(pid: u32) {
    let spawned = std::thread::Builder::new()
        .name("mics-parent-watch".to_string())
        .spawn(move || match ParentWatch::attach(pid) {
            Some(watch) => {
                // Poll in slices so the thread never parks forever on a
                // pid that was recycled under it.
                while !watch.wait(5_000) {}
                crate::lifecycle::request(&format!(
                    "the app that started this engine (pid {pid}) exited"
                ));
            }
            None => {
                crate::lifecycle::request(&format!(
                    "the app that started this engine (pid {pid}) was already gone"
                ));
            }
        });
    match spawned {
        Ok(_) => tracing::info!("watching the app that started this engine (pid {pid})"),
        Err(e) => tracing::warn!("could not start the parent watch for pid {pid}: {e}"),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_pid_that_does_not_exist_is_already_gone() {
        assert!(ParentWatch::attach(0x7FFF_FFF0).is_none());
    }

    #[test]
    fn the_process_asking_has_not_exited() {
        let watch = ParentWatch::attach(std::process::id()).expect("this process exists");
        assert!(!watch.wait(50));
    }
}
