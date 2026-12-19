//! Kernel process events on unix: none wired, stated plainly.
//!
//! Windows plugs ETW kernel sessions into the guard when elevated.
//! The unix equivalents (Linux netlink process connector / eBPF,
//! macOS Endpoint Security) each need privileges and entitlements
//! this build does not hold, so the guard's sysinfo poll loop is the
//! transport here — the same fallback an unelevated Windows engine
//! uses. `start` answers `false` and the poll loop runs; nothing
//! claims instant kernel events it does not have.

/// Whether instant kernel events are live. Always false on unix yet.
pub fn is_active() -> bool {
    false
}

/// Tries to start the kernel event source. There is none to start;
/// the caller falls back to polling, exactly as designed.
pub fn start() -> bool {
    false
}
