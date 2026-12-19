pub mod alert;
#[cfg(windows)]
pub mod sound;
#[cfg(unix)]
#[path = "notify/sound_unix.rs"]
pub mod sound;
#[cfg(windows)]
pub mod toast;
#[cfg(unix)]
#[path = "notify/toast_unix.rs"]
#[allow(dead_code)] // parity surface
pub mod toast;
