//! Platform layer: one trait (`traits::PlatformCollectors`), one
//! backend per OS family, and one name for every OS service the rest
//! of the engine uses.
//!
//! Callers ask `collectors()` for the backend and name the services
//! `platform::caller`, `platform::pipe`, `platform::signature`, … —
//! never an OS module. Each of those names resolves to the Windows
//! implementation under `windows/` or the unix one under `unix/`, with
//! the same API and honest refusals where a capability does not exist
//! yet on unix (`docs/PLATFORM-PARITY.md` §3). That is what lets the
//! engine compile on Linux/macOS without `cfg` sprinkled through the
//! dispatcher, scanner and guard.

pub mod traits;

#[cfg(windows)]
pub mod windows;

#[cfg(unix)]
#[allow(dead_code)] // parity surfaces; not every item is wired yet
pub mod unix;

// The OS services, under one name each. On Windows they are the
// `windows/` modules re-exported; on unix the `unix/` counterparts
// (declared here by path so `unix/mod.rs` stays the collectors
// backend and nothing else).
#[cfg(windows)]
pub use windows::{
    caller, elevation, integrity, parent, pids, pipe, process, signature, single_instance,
    timing,
};

#[cfg(unix)]
#[path = "unix/caller.rs"]
#[allow(dead_code)] // parity surface
pub mod caller;
#[cfg(unix)]
#[path = "unix/elevation.rs"]
#[allow(dead_code)] // parity surface
pub mod elevation;
#[cfg(unix)]
#[path = "unix/integrity.rs"]
#[allow(dead_code)] // parity surface
pub mod integrity;
#[cfg(unix)]
#[path = "unix/keystore.rs"]
#[allow(dead_code)] // parity surface
pub mod keystore;
#[cfg(unix)]
#[path = "unix/parent.rs"]
#[allow(dead_code)] // parity surface
pub mod parent;
#[cfg(unix)]
#[path = "unix/pids.rs"]
#[allow(dead_code)] // parity surface
pub mod pids;
#[cfg(unix)]
#[path = "unix/pipe.rs"]
#[allow(dead_code)] // parity surface
pub mod pipe;
#[cfg(unix)]
#[path = "unix/process.rs"]
#[allow(dead_code)] // parity surface
pub mod process;
#[cfg(unix)]
#[path = "unix/signature.rs"]
#[allow(dead_code)] // parity surface
pub mod signature;
#[cfg(unix)]
#[path = "unix/single_instance.rs"]
#[allow(dead_code)] // parity surface
pub mod single_instance;
#[cfg(unix)]
#[path = "unix/timing.rs"]
#[allow(dead_code)] // parity surface
pub mod timing;

/// The collectors backend for the OS this engine was built for.
#[cfg(windows)]
pub type BackendCollectors = windows::collectors::WindowsCollectors;
#[cfg(unix)]
pub type BackendCollectors = unix::UnixCollectors;

/// The backend instance the dispatcher/CLI should use on this OS.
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
