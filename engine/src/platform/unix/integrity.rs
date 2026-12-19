//! Integrity levels on unix, in the Windows module's vocabulary.
//!
//! Unix has no mandatory integrity label for a user process. The one
//! distinction the callers actually use — "may this caller drive the
//! engine, or only read?" — is decided by uid equality at the socket
//! (see `super::caller`), so this process itself always reports
//! [`MEDIUM`] (root reports [`HIGH`]) and is never below it. The
//! constants keep the dispatcher's comparison compiling unchanged;
//! they are not a claim that unix labels processes this way.

/// Mirrors the Windows RIDs so shared comparisons keep their meaning.
pub const LOW: u32 = 0x1000;
pub const MEDIUM: u32 = 0x2000;
pub const HIGH: u32 = 0x3000;
pub const SYSTEM: u32 = 0x4000;

/// This process's level: root is `HIGH`, everyone else `MEDIUM`.
pub fn current() -> Option<u32> {
    Some(if super::elevation::is_elevated() {
        HIGH
    } else {
        MEDIUM
    })
}

/// Never true on unix: there is no Low label to be stuck under.
pub fn below_medium() -> bool {
    false
}

/// Human name for a level, same words as the Windows module.
pub fn name(level: u32) -> &'static str {
    if level < LOW {
        "Untrusted"
    } else if level < MEDIUM {
        "Low"
    } else if level < HIGH {
        "Medium"
    } else if level < SYSTEM {
        "High"
    } else if level < 0x5000 {
        "System"
    } else {
        "Protected"
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn this_process_is_never_below_medium() {
        assert!(!below_medium());
        assert!(current().is_some_and(|level| level >= MEDIUM));
        assert_eq!(name(MEDIUM), "Medium");
    }
}
