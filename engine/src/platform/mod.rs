//! Platform layer: one trait (`traits::PlatformCollectors`), one backend
//! per OS family. Callers should ask `collectors()` for the backend
//! instead of naming an OS module; the remaining direct
//! `platform::windows::…` callers are listed as blockers in
//! `docs/PLATFORM-PARITY.md` §3.

pub mod traits;

#[cfg(windows)]
pub mod windows;

#[cfg(unix)]
pub mod unix;

/// The collectors backend for the OS this engine was built for.
/// `allow(dead_code)`: existing callers still name the Windows backend
/// directly (PLATFORM-PARITY.md §3 blocker 1); remove when they switch.
#[allow(dead_code)]
#[cfg(windows)]
pub type BackendCollectors = windows::collectors::WindowsCollectors;
#[cfg(unix)]
pub type BackendCollectors = unix::UnixCollectors;

/// The backend instance the dispatcher/CLI should use on this OS.
#[allow(dead_code)]
#[cfg(any(windows, unix))]
pub fn collectors() -> BackendCollectors {
    #[cfg(windows)]
    {
        windows::collectors::WindowsCollectors
    }
    #[cfg(unix)]
    {
        unix::UnixCollectors
    }
}
