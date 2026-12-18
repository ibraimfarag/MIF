//! Engine-side alert cue.
//!
//! The service engine runs with the UI closed, so a critical event must still
//! be audible. Windows' `PlaySound` can play straight from memory, so the WAV
//! bytes are embedded in the binary — no asset path to resolve, nothing to
//! install, and the sound survives a moved/renamed installation.
//!
//! Volume note: `PlaySound` has no per-application volume; the engine cue uses
//! the system volume. The UI (when it is open) plays the same pack through the
//! audio plugin, where the Settings volume slider applies.

use windows::core::PCWSTR;
use windows::Win32::Media::Audio::{PlaySoundW, SND_ASYNC, SND_MEMORY, SND_NODEFAULT};

static BELL: &[u8] = include_bytes!("../../../assets/sounds/alert-bell.wav");
static GLASS: &[u8] = include_bytes!("../../../assets/sounds/alert-glass.wav");
static SOFT: &[u8] = include_bytes!("../../../assets/sounds/alert-soft.wav");
static ALERT: &[u8] = include_bytes!("../../../assets/sounds/alert-alert.wav");

/// The file for a stored choice. An unknown value (a hand-edited file the
/// patch validator never saw) falls back to the bell, never to silence.
fn chosen(choice: &str) -> &'static [u8] {
    match choice {
        "glass" => GLASS,
        "soft" => SOFT,
        "alert" => ALERT,
        _ => BELL,
    }
}

/// The cue for a severity, or `None` when the engine should stay silent
/// (unknown severity, sounds off, or do-not-disturb).
pub fn cue(severity: &str) -> Option<&'static [u8]> {
    let settings = crate::settings::current();
    if !settings.sound_enabled || settings.quiet() {
        return None;
    }
    match severity {
        // One chosen sound for every alert worth hearing, so the user
        // learns a single sound and knows what it means.
        "critical" | "high" => Some(chosen(&settings.alert_sound)),
        _ => None,
    }
}

/// Plays the cue for a severity, if one applies. Never fails loudly: a machine
/// with no audio device must not log an error on every event.
pub fn play_for_severity(severity: &str) {
    let Some(wav) = cue(severity) else { return };
    unsafe {
        let _ = PlaySoundW(
            PCWSTR(wav.as_ptr() as *const u16),
            None,
            SND_MEMORY | SND_ASYNC | SND_NODEFAULT,
        );
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn cues_exist_for_high_severities_only() {
        // Settings default to sounds on and DND off, so these resolve.
        assert!(cue("critical").is_some());
        assert!(cue("high").is_some());
        assert!(cue("medium").is_none());
        assert!(cue("low").is_none());
        assert!(cue("").is_none());
    }

    #[test]
    fn every_choice_resolves_to_its_own_file() {
        assert_eq!(chosen("bell"), BELL);
        assert_eq!(chosen("glass"), GLASS);
        assert_eq!(chosen("soft"), SOFT);
        assert_eq!(chosen("alert"), ALERT);
        assert_eq!(chosen("nonsense"), BELL, "unknown falls back, never silent");
        // The four files are four different sounds, not one file renamed.
        let all = [BELL, GLASS, SOFT, ALERT];
        for (i, a) in all.iter().enumerate() {
            for b in &all[i + 1..] {
                assert_ne!(a, b);
            }
        }
    }

    #[test]
    fn embedded_wavs_are_valid_riff() {
        for wav in [BELL, GLASS, SOFT, ALERT] {
            assert!(wav.len() > 44, "wav too small");
            assert_eq!(&wav[0..4], b"RIFF");
            assert_eq!(&wav[8..12], b"WAVE");
        }
    }
}
