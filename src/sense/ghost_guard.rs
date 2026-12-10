//! Sense Remote (#199): ghost mode must never cost the Controller its picture.
//!
//! Ghost mode (privacy mode) covers the Host's physical screens with the maintenance curtain,
//! which is kept out of capture: the Controller keeps seeing the real screen. On 2026-12-10 a
//! Mac Controller watching a four-screen Windows Host got its first frames, then ghost mode came
//! on by itself (#95), the capturer was rebuilt for privacy mode and no frame came any more
//! (fps 0, 1 kbps): a black session. Whatever the capture path does with the curtain on a given
//! machine, the Controller must not be left without a picture.
//!
//! Safety net: a monitor capture that starts in ghost mode must deliver a frame within
//! [`NO_FRAME_LIMIT`]. Otherwise ghost mode is lifted (the curtain goes away, capture restarts
//! without it), the Controller gets the existing "Hayalet mod açılamadı" note, and the event is
//! logged as `ghost/fallback`.

use std::time::{Duration, Instant};

/// How long a capture in ghost mode may stay without a frame.
pub const NO_FRAME_LIMIT: Duration = Duration::from_secs(2);

/// Details of the note sent to the Controller (the note code is `on_failed`).
pub const FALLBACK_DETAILS: &str = "sense_ghost_no_frame";

/// Watches one capture run (one display, one capturer).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct GhostGuard {
    armed_at: Option<Instant>,
    waits: u32,
}

impl GhostGuard {
    /// Armed only for a monitor capture that starts while ghost mode is on.
    pub fn new(is_monitor: bool, in_ghost: bool, now: Instant) -> Self {
        Self {
            armed_at: (is_monitor && in_ghost).then_some(now),
            waits: 0,
        }
    }

    pub fn is_armed(&self) -> bool {
        self.armed_at.is_some()
    }

    /// A frame came from the capturer: the Controller has a picture, nothing to guard.
    pub fn on_frame(&mut self) {
        self.armed_at = None;
    }

    /// The capturer had nothing this round (counted for the log).
    pub fn on_wait(&mut self) {
        if self.armed_at.is_some() {
            self.waits = self.waits.saturating_add(1);
        }
    }

    /// True once when the limit passed without a frame; the guard is then disarmed.
    pub fn should_fall_back(&mut self, now: Instant) -> bool {
        match self.armed_at {
            Some(t) if now.saturating_duration_since(t) >= NO_FRAME_LIMIT => {
                self.armed_at = None;
                true
            }
            _ => false,
        }
    }

    pub fn waits(&self) -> u32 {
        self.waits
    }
}

/// Lifts ghost mode held by `conn_id` after a capture without frames and logs `ghost/fallback`.
/// Returns true when ghost mode was on for that connection and is off now.
#[cfg(not(any(target_os = "android", target_os = "ios")))]
pub fn fall_back(conn_id: i32, display_idx: usize, capture: &str, waits: u32) -> bool {
    use hbb_common::log;
    log::warn!(
        "Sense Remote: no frame {} ms after ghost mode on display {display_idx} ({capture}, {waits} waits), lifting ghost mode",
        NO_FRAME_LIMIT.as_millis()
    );
    let lifted = match crate::privacy_mode::turn_off_privacy(conn_id, None) {
        Some(Ok(())) => true,
        Some(Err(e)) => {
            log::error!("Sense Remote: ghost mode could not be lifted: {e}");
            false
        }
        None => false,
    };
    super::diag::event(
        "ghost",
        "fallback",
        serde_json::json!({
            "ekran": display_idx,
            "yontem": capture,
            "bekleme": waits,
            "sinir_ms": NO_FRAME_LIMIT.as_millis() as u64,
            "kaldirildi": lifted,
        }),
    );
    lifted
}

#[cfg(test)]
mod tests {
    use super::*;

    fn at(base: Instant, ms: u64) -> Instant {
        base + Duration::from_millis(ms)
    }

    #[test]
    fn not_armed_outside_ghost_mode_or_for_cameras() {
        let t = Instant::now();
        let mut g = GhostGuard::new(true, false, t);
        assert!(!g.is_armed());
        assert!(!g.should_fall_back(at(t, 60_000)));
        let mut cam = GhostGuard::new(false, true, t);
        assert!(!cam.is_armed());
        assert!(!cam.should_fall_back(at(t, 60_000)));
    }

    #[test]
    fn a_frame_in_time_keeps_ghost_mode() {
        let t = Instant::now();
        let mut g = GhostGuard::new(true, true, t);
        assert!(!g.should_fall_back(at(t, 500)));
        g.on_frame();
        assert!(!g.is_armed());
        assert!(!g.should_fall_back(at(t, 10_000)));
    }

    #[test]
    fn no_frame_for_two_seconds_falls_back_once() {
        let t = Instant::now();
        let mut g = GhostGuard::new(true, true, t);
        g.on_wait();
        g.on_wait();
        assert!(!g.should_fall_back(at(t, 1_999)));
        assert!(g.should_fall_back(at(t, 2_000)));
        assert_eq!(g.waits(), 2);
        // Once: the restarted capture (without the curtain) is not guarded again.
        assert!(!g.should_fall_back(at(t, 5_000)));
        assert!(!g.is_armed());
    }

    #[test]
    fn the_limit_is_two_seconds() {
        assert_eq!(NO_FRAME_LIMIT, Duration::from_secs(2));
    }

    #[test]
    fn waits_are_counted_only_while_armed() {
        let t = Instant::now();
        let mut g = GhostGuard::new(true, true, t);
        g.on_frame();
        g.on_wait();
        assert_eq!(g.waits(), 0);
    }

    // Regression guard: the video service arms, feeds and checks the guard.
    #[test]
    fn the_video_service_uses_the_guard() {
        let src = include_str!("../server/video_service.rs");
        assert!(src.contains("ghost_guard::GhostGuard::new("));
        assert!(src.contains("sense_ghost.on_frame()"));
        assert!(src.contains("sense_ghost.should_fall_back("));
        assert!(src.contains("ghost_guard::fall_back("));
        assert!(src.contains("PrivacyModeState::PrvOnFailed"));
    }

    #[test]
    fn the_controller_gets_an_existing_note() {
        use base::message_proto::back_notification::PrivacyModeState;
        // The fallback is reported as PrvOnFailed: the app already has its text
        // ("Hayalet mod açılamadı") and turns its ghost button off.
        assert_eq!(super::super::privacy_note::code(PrivacyModeState::PrvOnFailed), Some("on_failed"));
    }
}
