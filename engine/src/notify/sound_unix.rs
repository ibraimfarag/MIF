//! Engine-side alert cue on unix.
//!
//! Same embedded WAV pack and same severity/settings gate as Windows;
//! playback is the OS's own player (`afplay` on macOS, `paplay` then
//! `aplay` on Linux) started fire-and-forget on a temp copy of the
//! cue. A machine with no player or no audio device stays silent —
//! never an error on every event, as on Windows.

static BELL: &[u8] = include_bytes!("../../../assets/sounds/alert-bell.wav");
static GLASS: &[u8] = include_bytes!("../../../assets/sounds/alert-glass.wav");
static SOFT: &[u8] = include_bytes!("../../../assets/sounds/alert-soft.wav");
static ALERT: &[u8] = include_bytes!("../../../assets/sounds/alert-alert.wav");

fn chosen(choice: &str) -> &'static [u8] {
    match choice {
        "glass" => GLASS,
        "soft" => SOFT,
        "alert" => ALERT,
        _ => BELL,
    }
}

/// The cue for a severity, or `None` when the engine should stay
/// silent (unknown severity, sounds off, or do-not-disturb).
pub fn cue(severity: &str) -> Option<&'static [u8]> {
    let settings = crate::settings::current();
    if !settings.sound_enabled || settings.quiet() {
        return None;
    }
    match severity {
        "critical" | "high" => Some(chosen(&settings.alert_sound)),
        _ => None,
    }
}

/// Plays the cue for a severity, if one applies.
pub fn play_for_severity(severity: &str) {
    let Some(wav) = cue(severity) else { return };
    let path = std::env::temp_dir().join(format!("mics-alert-{}.wav", std::process::id()));
    if std::fs::write(&path, wav).is_err() {
        return;
    }
    let players: &[&str] = if cfg!(target_os = "macos") {
        &["afplay"]
    } else {
        &["paplay", "aplay"]
    };
    for player in players {
        // Fire-and-forget: the handle is dropped, nothing waits on a
        // sound. A missing player is silence, not an error.
        if std::process::Command::new(player)
            .arg(&path)
            .stdin(std::process::Stdio::null())
            .stdout(std::process::Stdio::null())
            .stderr(std::process::Stdio::null())
            .spawn()
            .is_ok()
        {
            return;
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn cues_exist_for_high_severities_only() {
        assert!(cue("critical").is_some());
        assert!(cue("high").is_some());
        assert!(cue("medium").is_none());
        assert!(cue("low").is_none());
    }

    #[test]
    fn embedded_wavs_are_valid_riff() {
        for wav in [BELL, GLASS, SOFT, ALERT] {
            assert!(wav.len() > 44);
            assert_eq!(&wav[0..4], b"RIFF");
            assert_eq!(&wav[8..12], b"WAVE");
        }
    }
}
