//! Sense Remote (#199, Sürüm 16): the ghost mode capture fix.
//!
//! On one Host (Windows 11 Insider, AMD + NVIDIA, 4K screens) the Controller got frames that
//! were plain black while ghost mode was on: the DXGI duplication set up again *after* the
//! Sense curtain (excluded from capture) came up gave black images, and the VRAM path kept
//! sending them (`Calisma/inceleme/2026-12-11_hayalet-A-host-yakalama.md`, H1). GDI in the same
//! process was seen to leave the curtain out and capture the desktop (2026-12-10).
//!
//! - [`use_gdi`] (D3): while the Sense curtain is up, a screen is captured with GDI; the encoder
//!   then leaves VRAM by itself (`get_encoder_config`). When the curtain goes, the privacy mode
//!   change rebuilds the capturer (`SWITCH`) and DXGI / VRAM come back. With the curtain down
//!   nothing changes.
//! - [`BlackFallback`] (safety net): if a ghost mode run still captures with DXGI and its first
//!   [`FALLBACK_FRAMES`] frames are plain black, it falls back to GDI once and writes
//!   `ghost/capture_fallback`. Ghost mode is never turned off here.
//! - [`restore_saved_ghost`]: a new session never turns ghost mode on from the peer's saved
//!   options (RustDesk's `send_toggle_privacy_mode_msg`); the Controller's "Hayalet modla başla"
//!   setting (Dart `SenseAutoGhost`, karar #95) is the only start.

use std::time::{Duration, Instant};

/// Whether this capture run should use GDI instead of DXGI (D3).
///
/// - `ghost_on`: a screen (not a camera), privacy mode on, the Sense curtain shown;
/// - `curtain_impl`: the privacy mode is Sense's curtain (`exclude_from_capture`); RustDesk's
///   magnifier mode has its own capturer and is left alone;
/// - `already_gdi`: nothing to do.
#[inline]
pub fn use_gdi(ghost_on: bool, curtain_impl: bool, already_gdi: bool) -> bool {
    ghost_on && curtain_impl && !already_gdi
}

/// Plain black frames in a row that make a ghost mode DXGI run fall back to GDI.
pub const FALLBACK_FRAMES: u8 = 3;
/// With fewer frames (a still screen), the black ones seen decide this long after the first.
pub const FALLBACK_AFTER: Duration = Duration::from_secs(2);

/// The safety net of one capture run: armed only when ghost mode was on and the run did not
/// start on GDI. Fires at most once; any frame with content (or one that cannot be looked at)
/// disarms it.
#[derive(Debug)]
pub struct BlackFallback {
    armed: bool,
    black: u8,
    first_at: Option<Instant>,
}

impl BlackFallback {
    pub fn new(armed: bool) -> Self {
        Self {
            armed,
            black: 0,
            first_at: None,
        }
    }

    /// Whether the next frame should be looked at.
    #[inline]
    pub fn wants_frame(&self) -> bool {
        self.armed
    }

    /// One frame looked at (`None` = could not be): true once, when the run should fall back.
    pub fn on_sample(&mut self, black: Option<bool>, now: Instant) -> bool {
        if !self.armed {
            return false;
        }
        if black != Some(true) {
            self.armed = false;
            return false;
        }
        self.first_at.get_or_insert(now);
        self.black += 1;
        if self.black >= FALLBACK_FRAMES {
            self.armed = false;
            return true;
        }
        false
    }

    /// Called once per loop: true once when only black frames came for [`FALLBACK_AFTER`].
    pub fn tick(&mut self, now: Instant) -> bool {
        if !self.armed {
            return false;
        }
        let Some(first) = self.first_at else {
            return false;
        };
        if now.saturating_duration_since(first) < FALLBACK_AFTER {
            return false;
        }
        self.armed = false;
        true
    }

    /// Black frames counted so far (for the record).
    pub fn black_frames(&self) -> u8 {
        self.black
    }
}

/// Whether a new session turns ghost mode on because the peer's saved options say it was on
/// (RustDesk `send_toggle_privacy_mode_msg`, after the first frame). Never in Sense: it skipped
/// the "Hayalet modla başla" setting, the permission and the screen check of the Controller,
/// and a session that ended in ghost mode started the next one in ghost mode.
#[inline]
pub fn restore_saved_ghost(_saved_on: bool) -> bool {
    false
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn curtain_up_means_gdi() {
        assert!(use_gdi(true, true, false));
    }

    #[test]
    fn curtain_down_changes_nothing() {
        // Ghost mode off: the capturer is left exactly as it was (DXGI or GDI).
        for curtain_impl in [true, false] {
            for gdi in [true, false] {
                assert!(!use_gdi(false, curtain_impl, gdi));
            }
        }
    }

    #[test]
    fn magnifier_mode_and_gdi_runs_are_left_alone() {
        assert!(!use_gdi(true, false, false)); // RustDesk's magnifier mode
        assert!(!use_gdi(true, true, true)); // already GDI
    }

    #[test]
    fn three_black_frames_fall_back_once() {
        let t = Instant::now();
        let mut f = BlackFallback::new(true);
        assert!(!f.on_sample(Some(true), t));
        assert!(!f.on_sample(Some(true), t));
        assert!(f.on_sample(Some(true), t));
        assert_eq!(f.black_frames(), 3);
        assert!(!f.wants_frame());
        assert!(!f.on_sample(Some(true), t));
        assert!(!f.tick(t + Duration::from_secs(9)));
    }

    #[test]
    fn content_or_an_unreadable_frame_disarms() {
        let t = Instant::now();
        let mut f = BlackFallback::new(true);
        assert!(!f.on_sample(Some(true), t));
        assert!(!f.on_sample(Some(false), t));
        assert!(!f.wants_frame());
        assert!(!f.on_sample(Some(true), t));
        assert!(!f.on_sample(Some(true), t));
        assert!(!f.tick(t + Duration::from_secs(9)));

        let mut f = BlackFallback::new(true);
        assert!(!f.on_sample(None, t));
        assert!(!f.wants_frame());
    }

    #[test]
    fn unarmed_never_falls_back() {
        let t = Instant::now();
        let mut f = BlackFallback::new(false);
        assert!(!f.wants_frame());
        for _ in 0..10 {
            assert!(!f.on_sample(Some(true), t));
        }
        assert!(!f.tick(t + Duration::from_secs(60)));
    }

    #[test]
    fn a_still_black_screen_falls_back_after_the_wait() {
        let t = Instant::now();
        let mut f = BlackFallback::new(true);
        assert!(!f.tick(t + Duration::from_secs(30))); // no frame yet: nothing to decide
        assert!(!f.on_sample(Some(true), t));
        assert!(!f.tick(t + Duration::from_millis(1999)));
        assert!(f.tick(t + FALLBACK_AFTER));
        assert!(!f.tick(t + FALLBACK_AFTER));
    }

    #[test]
    fn saved_ghost_mode_never_starts_a_session() {
        assert!(!restore_saved_ghost(true));
        assert!(!restore_saved_ghost(false));
    }
}
