//! Sense Remote (S15, fix/mac-kayit-izni-dongu): which audio source a macOS process may open.
//!
//! RustDesk's macOS build (`screencapturekit` feature) takes the system sound through
//! ScreenCaptureKit (cpal host `ScreenCaptureKit`, devices named `Display <id>`). Listing those
//! devices calls `SCShareableContent`, which is guarded by macOS's "Ekran ve Sistem Sesi Kaydı"
//! permission: in a process without it macOS shows "… bu bilgisayarın sesini ve ekranını kayda
//! almak istiyor".
//!
//! The stock code listed them for every named input, so a Controller's voice / video call (its
//! microphone, `start_voice_call` in `client/io_loop.rs`) asked for screen recording in the UI
//! process on every call, and with no microphone it would even have sent the Controller's system
//! sound. Rule now:
//! - only the `--server` process (the Host, which captures the screen anyway) uses
//!   ScreenCaptureKit;
//! - there only for an empty input (the system sound, RustDesk's default) or a `Display <id>`
//!   name; a microphone name never lists ScreenCaptureKit devices.
//!
//! Pure, tested on every platform; the call points are in `server/audio_service.rs`.

/// cpal's ScreenCaptureKit device names: `Display <CGDirectDisplayID>`.
pub const SCK_DEVICE_PREFIX: &str = "Display ";

/// Where the audio of this process comes from.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum MacAudioSource {
    /// System sound of the first display (ScreenCaptureKit, needs screen recording).
    SystemDefault,
    /// System sound of the named display (ScreenCaptureKit, needs screen recording).
    SystemNamed,
    /// A microphone through Core Audio: the named one, or the default one for an empty name.
    /// Needs only the microphone permission.
    Microphone,
}

/// Whether `name` is a ScreenCaptureKit device name (`Display 1`, `Display 69734208`).
pub fn is_sck_device_name(name: &str) -> bool {
    name.strip_prefix(SCK_DEVICE_PREFIX)
        .is_some_and(|id| !id.is_empty() && id.bytes().all(|b| b.is_ascii_digit()))
}

/// The source for `audio_input` (the voice call's device, else the `audio-input` option; empty =
/// system sound). `is_server` = this is the `--server` process; `sck_available` = macOS offers
/// ScreenCaptureKit audio.
pub fn source(audio_input: &str, is_server: bool, sck_available: bool) -> MacAudioSource {
    if !is_server || !sck_available {
        return MacAudioSource::Microphone;
    }
    if audio_input.is_empty() {
        MacAudioSource::SystemDefault
    } else if is_sck_device_name(audio_input) {
        MacAudioSource::SystemNamed
    } else {
        MacAudioSource::Microphone
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const MIC: &str = "MacBook Air Microphone";

    #[test]
    fn sck_names() {
        assert!(is_sck_device_name("Display 1"));
        assert!(is_sck_device_name("Display 69734208"));
        assert!(!is_sck_device_name("Display "));
        assert!(!is_sck_device_name("Display"));
        assert!(!is_sck_device_name("Display 1a"));
        assert!(!is_sck_device_name("display 1"));
        assert!(!is_sck_device_name(MIC));
        assert!(!is_sck_device_name("Studio Display Microphone"));
        assert!(!is_sck_device_name(""));
    }

    /// The bug: the Controller's call (UI process, microphone name) must never reach
    /// ScreenCaptureKit, so macOS never asks it for screen recording.
    #[test]
    fn controller_call_never_uses_screen_capture_kit() {
        for input in [MIC, "", "Display 1", "Studio Display Microphone"] {
            assert_eq!(source(input, false, true), MacAudioSource::Microphone, "{input:?}");
        }
    }

    #[test]
    fn host_microphone_call_skips_screen_capture_kit() {
        assert_eq!(source(MIC, true, true), MacAudioSource::Microphone);
        assert_eq!(
            source("Studio Display Microphone", true, true),
            MacAudioSource::Microphone
        );
    }

    #[test]
    fn host_system_sound_unchanged() {
        assert_eq!(source("", true, true), MacAudioSource::SystemDefault);
        assert_eq!(source("Display 2", true, true), MacAudioSource::SystemNamed);
    }

    #[test]
    fn without_screen_capture_kit_always_microphone() {
        for input in ["", "Display 2", MIC] {
            assert_eq!(source(input, true, false), MacAudioSource::Microphone);
        }
    }
}
