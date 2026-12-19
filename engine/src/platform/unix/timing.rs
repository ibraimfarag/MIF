//! How much CPU the engine process has actually burnt, via
//! `getrusage(RUSAGE_SELF)` — the unix counterpart of
//! `GetProcessTimes`. Kernel + user time the kernel maintains for the
//! process itself, so measuring costs no sampling probe.

use anyhow::{bail, Result};

/// Total CPU time (kernel + user) this process has used so far, in seconds.
pub fn own_cpu_seconds() -> Result<f64> {
    // SAFETY: `usage` is a valid out-parameter for the whole call.
    let mut usage: libc::rusage = unsafe { std::mem::zeroed() };
    let rc = unsafe { libc::getrusage(libc::RUSAGE_SELF, &mut usage) };
    if rc != 0 {
        bail!(
            "read this process's CPU times: {}",
            std::io::Error::last_os_error()
        );
    }
    Ok(timeval_seconds(usage.ru_utime) + timeval_seconds(usage.ru_stime))
}

fn timeval_seconds(tv: libc::timeval) -> f64 {
    tv.tv_sec as f64 + tv.tv_usec as f64 / 1_000_000.0
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn cpu_time_is_readable_and_non_negative() {
        assert!(own_cpu_seconds().expect("getrusage") >= 0.0);
    }
}
