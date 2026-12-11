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
//! - [`clear_saved_ghost_at_start`]: a new session starts with the peer's saved ghost mode off,
//!   so the Controller shows it off and only "Hayalet modla başla" (Dart `SenseAutoGhost`,
//!   karar #95) turns it on. Within a session RustDesk keeps its way: turned on by hand, it comes
//!   back after a dropped link is reconnected (`send_toggle_privacy_mode_msg`).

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

    /// The run went to GDI another way (RustDesk's "No image" fall back): nothing left to do.
    pub fn disarm(&mut self) {
        self.armed = false;
    }
}

// ---------------------------------------------------------------------------------------------
// Session start (Controller side)
// ---------------------------------------------------------------------------------------------

/// Whether the peer's saved ghost mode is cleared now: on the first connection of a session
/// (`reconnects == 0`) when it says "on". It says "on" when the last session ended in ghost mode
/// (`io_loop::update_privacy_mode` saves every change), or for a peer never saved, because
/// "Hayalet modla başla" writes the new-peer default (`privacy_mode` = `Y`). Left as is, the
/// Controller showed ghost mode on with no curtain on the Host, `SenseAutoGhost` saw it "already
/// on", and the first press sent "off". On a reconnect the value is this session's own and stays.
#[inline]
pub fn clears_saved_ghost(saved_on: bool, reconnects: usize) -> bool {
    saved_on && reconnects == 0
}

/// [`clears_saved_ghost`] on a peer config; true when it changed it.
pub fn clear_saved_ghost(config: &mut hbb_common::config::PeerConfig, reconnects: usize) -> bool {
    if !clears_saved_ghost(config.privacy_mode.v, reconnects) {
        return false;
    }
    config.privacy_mode.v = false;
    true
}

/// Called with the peer info, before the Controller reads the ghost mode state
/// (`Session::update_privacy_mode`). Saves the peer config only when it changed.
pub fn clear_saved_ghost_at_start(lc: &mut crate::client::LoginConfigHandler, reconnects: usize) {
    let mut config = lc.load_config();
    if clear_saved_ghost(&mut config, reconnects) {
        hbb_common::log::info!("Sense ghost mode: saved state cleared at session start");
        lc.save_config(config);
    }
}

// ---------------------------------------------------------------------------------------------
// Capture side helpers (Host, Windows)
// ---------------------------------------------------------------------------------------------

/// Logs and records that the safety net fired (`ok` = the run is on GDI now).
pub fn record_fallback(display_idx: usize, black_frames: u8, why: &str, ok: bool) {
    hbb_common::log::warn!(
        "Sense ghost mode: {black_frames} plain black dxgi frame(s) with the curtain on ({why}), fall back to gdi: {ok}"
    );
    crate::sense::diag::event(
        "ghost",
        "capture_fallback",
        serde_json::json!({
            "ekran": display_idx,
            "siyah_kare": black_frames,
            "neden": why,
            "gdi": ok,
        }),
    );
}

/// Video services whose safety net made RustDesk mark them "fall back to GDI" (VRAM off for
/// them, `VRamEncoder::set_fallback_gdi`). RustDesk clears the mark only on the first frame of a
/// later DXGI run, so the first run after ghost mode would still start without VRAM; the
/// capture run clears it itself once ghost mode is off ([`take_vram_mark`]).
static VRAM_MARKED: std::sync::Mutex<Vec<String>> = std::sync::Mutex::new(Vec::new());
static VRAM_ANY: std::sync::atomic::AtomicBool = std::sync::atomic::AtomicBool::new(false);

/// Notes that `service`'s safety net fired with a VRAM encoder.
#[allow(dead_code)] // only with the `vram` feature
pub fn mark_vram(service: &str) {
    let mut v = VRAM_MARKED.lock().unwrap_or_else(|e| e.into_inner());
    if !v.iter().any(|s| s == service) {
        v.push(service.to_owned());
    }
    VRAM_ANY.store(true, std::sync::atomic::Ordering::SeqCst);
}

/// True once for a service marked by [`mark_vram`] (a single atomic read when none is).
#[allow(dead_code)] // only with the `vram` feature
pub fn take_vram_mark(service: &str) -> bool {
    if !VRAM_ANY.load(std::sync::atomic::Ordering::SeqCst) {
        return false;
    }
    let mut v = VRAM_MARKED.lock().unwrap_or_else(|e| e.into_inner());
    let before = v.len();
    v.retain(|s| s != service);
    if v.is_empty() {
        VRAM_ANY.store(false, std::sync::atomic::Ordering::SeqCst);
    }
    v.len() != before
}

// Bytes of the last encoded video message on this capture thread, noted only while a ghost
// mode run asks for them (the capture summary).
thread_local! {
    static ENCODED_BYTES: std::cell::Cell<(bool, Option<u64>)> =
        std::cell::Cell::new((false, None));
}

/// Asks [`note_encoded_bytes`] on this thread to keep sizes (each capture run sets it).
pub fn want_encoded_bytes(want: bool) {
    ENCODED_BYTES.with(|c| c.set((want, None)));
}

/// Notes one encoded message size; `size` runs only when asked.
#[inline]
pub fn note_encoded_bytes(size: impl FnOnce() -> u64) {
    ENCODED_BYTES.with(|c| {
        if c.get().0 {
            c.set((true, Some(size())));
        }
    });
}

/// The size noted since the last call, if any.
pub fn take_encoded_bytes() -> Option<u64> {
    ENCODED_BYTES.with(|c| {
        let (want, bytes) = c.get();
        c.set((want, None));
        bytes
    })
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
    fn a_run_that_went_gdi_is_disarmed() {
        let t = Instant::now();
        let mut f = BlackFallback::new(true);
        assert!(!f.on_sample(Some(true), t));
        f.disarm();
        assert!(!f.on_sample(Some(true), t));
        assert!(!f.on_sample(Some(true), t));
        assert!(!f.tick(t + Duration::from_secs(9)));
    }

    fn peer(saved_on: bool) -> hbb_common::config::PeerConfig {
        let mut c = hbb_common::config::PeerConfig::default();
        c.privacy_mode.v = saved_on;
        c
    }

    #[test]
    fn a_session_that_ended_in_ghost_mode_starts_the_next_one_off() {
        // Last session ended with ghost mode on: the saved "on" is cleared at the first
        // connection, so the Controller shows it off and `SenseAutoGhost` decides.
        let mut c = peer(true);
        assert!(clear_saved_ghost(&mut c, 0));
        assert!(!c.privacy_mode.v);
        // Nothing to save when it was already off.
        let mut c = peer(false);
        assert!(!clear_saved_ghost(&mut c, 0));
        assert!(!c.privacy_mode.v);
    }

    #[test]
    fn a_new_peer_with_the_start_setting_default_starts_off() {
        // "Hayalet modla başla" writes the new-peer default `privacy_mode = Y`; a never saved
        // peer loads it as on. The session still starts with it off.
        let mut c = hbb_common::config::PeerConfig::default();
        c.privacy_mode.v = true; // what the `Y` default gives
        assert!(clear_saved_ghost(&mut c, 0));
        assert!(!c.privacy_mode.v);
    }

    #[test]
    fn ghost_mode_turned_on_by_hand_survives_a_reconnect() {
        // Within the session: on by hand (saved by `update_privacy_mode`), link drops,
        // reconnect 1, 2: the saved "on" stays, RustDesk turns it back on.
        for reconnects in [1, 2, 7] {
            let mut c = peer(true);
            assert!(!clear_saved_ghost(&mut c, reconnects));
            assert!(c.privacy_mode.v);
            let mut c = peer(false); // turned off by hand: stays off
            assert!(!clear_saved_ghost(&mut c, reconnects));
            assert!(!c.privacy_mode.v);
        }
    }

    #[test]
    fn the_vram_mark_is_taken_once() {
        let a = "sense-test-ghost-monitor-a";
        let b = "sense-test-ghost-monitor-b";
        assert!(!take_vram_mark(a));
        mark_vram(a);
        mark_vram(a);
        mark_vram(b);
        assert!(take_vram_mark(a));
        assert!(!take_vram_mark(a));
        assert!(take_vram_mark(b));
        assert!(!take_vram_mark(b));
    }

    #[test]
    fn encoded_sizes_are_kept_only_when_asked() {
        want_encoded_bytes(false);
        let mut ran = false;
        note_encoded_bytes(|| {
            ran = true;
            10
        });
        assert!(!ran);
        assert_eq!(take_encoded_bytes(), None);
        want_encoded_bytes(true);
        note_encoded_bytes(|| 420);
        assert_eq!(take_encoded_bytes(), Some(420));
        assert_eq!(take_encoded_bytes(), None);
        want_encoded_bytes(false);
    }
}
