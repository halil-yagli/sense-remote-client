//! Sense Remote (S16, #112 #120 #121; Sürüm 14 SB-R): the first picture must not stay black.
//!
//! The Host sends a key frame when the session starts and then nothing while its screen does
//! not change. On the Controller that frame is decoded and handed to the texture of its display
//! (`flutter.rs`, `VideoRenderer`). When the texture is not there yet (the Host's current display
//! is not 0, "Tüm ekranlarımı kullan", a page built again) or its size is not set, the frame is
//! dropped, and nothing asked for a new one: the screen stayed black until the user switched
//! displays (kök neden raporu 2026-12-06, KN-1).
//!
//! What this module keeps per display of one UI session, as pure state the renderer drives:
//! - a lost frame is marked (by path: pixel buffer or GPU texture);
//! - when a texture is bound, or the size is set, after a loss, a fresh key frame is asked for
//!   (at most one per [`REFRESH_GAP_MS`]; a refresh held back by that gap goes out on the next
//!   tick);
//! - a texture bound after the app took the display's texture away (pointer 0: page built again,
//!   texture rebuilt) also asks: the new texture starts blank;
//! - safety net: a frame was lost and still nothing was drawn after 1,5 s → new key frame, 3 s →
//!   again. Once, until something is drawn. Binding the texture again (4 s) is the app's own
//!   watch (SB-D, #171); its new texture asks here when it is bound.
//!
//! "Drawn" here is "written into a bound texture" (Rust side) or "the app says it showed the
//! first picture" (`session_sense_first_image`). A frame written into a texture the app no longer
//! shows is the app's own watch (SB-D); this module does not see it.

use std::{sync::OnceLock, time::Instant};

/// At most one key frame request per display in this time (stok RustDesk sends one per display
/// switch; a burst of binds must not turn into a burst of key frames).
pub const REFRESH_GAP_MS: u64 = 1_000;
/// Safety net, measured from the first frame that was lost while nothing was drawn.
pub const WATCH_REFRESH_MS: u64 = 1_500;
pub const WATCH_AGAIN_MS: u64 = 3_000;
/// An old Host (no multi UI session) draws every frame into the one texture there is, whatever
/// display the frame says; its state is kept under this key.
pub const SINGLE_KEY: usize = usize::MAX;
/// `video/render_drop` lines per display and session, at most (a texture that never comes must
/// not fill the record).
const DROP_LOG_MAX: u8 = 8;

/// Milliseconds on a clock that only goes forward (start of the process = 0).
pub fn now_ms() -> u64 {
    static START: OnceLock<Instant> = OnceLock::new();
    START.get_or_init(Instant::now).elapsed().as_millis() as u64
}

/// Which texture a frame goes to.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Path {
    /// RGBA buffer (`FlutterRgbaRendererPluginOnRgba`).
    Pixel,
    /// GPU texture of the hardware decoder (`vram`).
    Gpu,
}

impl Path {
    /// `doku` field of `video/texture_bound`.
    pub fn code(self) -> &'static str {
        match self {
            Path::Pixel => "piksel",
            Path::Gpu => "gpu",
        }
    }
}

/// Why a decoded frame did not reach a texture.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Lost {
    /// Nothing is registered for the display yet.
    NoEntry,
    /// An entry is there, its texture is not (pointer 0).
    NoTexture,
    /// The frame's size is not the size set for the display.
    Size,
}

/// `neden` field of `video/render_drop`.
pub fn lost_code(why: Lost, path: Path) -> &'static str {
    match (why, path) {
        (Lost::NoEntry, Path::Pixel) => "kayit_yok",
        (Lost::NoEntry, Path::Gpu) => "gpu_kayit_yok",
        (Lost::NoTexture, Path::Pixel) => "doku_yok",
        (Lost::NoTexture, Path::Gpu) => "gpu_doku_yok",
        (Lost::Size, _) => "olcu_degisti",
    }
}

/// What a tick asks the caller to do.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Action {
    /// A refresh due after a bind / size, held back by [`REFRESH_GAP_MS`], is due now.
    AfterBind,
    /// Safety net step 1 or 2: ask for a key frame; `ms` since the first undrawn loss.
    Refresh { step: u8, ms: u64 },
}

/// State of one display of one UI session.
#[derive(Debug, Default, Clone)]
pub struct DisplayDraw {
    lost_pixel: bool,
    lost_gpu: bool,
    /// A frame was written into the texture bound now.
    drawn: bool,
    /// The texture bound next starts blank (the one before had shown a picture).
    blank_next: bool,
    /// A refresh is due but [`REFRESH_GAP_MS`] held it back.
    pending: bool,
    /// Time of the first loss while nothing was drawn (safety net start).
    undrawn_since: Option<u64>,
    /// Safety net steps taken (0–2); back to 0 only when something is drawn.
    step: u8,
    last_refresh: Option<u64>,
    /// `video/render_drop` written since the last bind / draw.
    drop_logged: bool,
    drop_logs: u8,
    /// The app reported the first picture since the last bind.
    confirmed: bool,
}

impl DisplayDraw {
    /// A decoded frame did not reach a texture. True = write `video/render_drop` (first loss since
    /// the last bind or draw, and the per-session cap is not reached).
    pub fn lost(&mut self, path: Path, now: u64) -> bool {
        match path {
            Path::Pixel => self.lost_pixel = true,
            Path::Gpu => self.lost_gpu = true,
        }
        if !self.drawn && self.undrawn_since.is_none() {
            self.undrawn_since = Some(now);
        }
        if self.drop_logged || self.drop_logs >= DROP_LOG_MAX {
            return false;
        }
        self.drop_logged = true;
        self.drop_logs += 1;
        true
    }

    /// A frame was written into the bound texture (a held-back refresh is not needed any more).
    pub fn drew(&mut self) {
        self.pending = false;
        if !self.drawn {
            self.drawn = true;
            self.undrawn_since = None;
            self.step = 0;
            self.drop_logged = false;
        }
    }

    /// The display's texture was taken away (pointer 0): "no texture"; the next one starts blank
    /// and asks for a key frame when it is bound.
    pub fn unbound(&mut self) {
        self.blank_next = true;
        self.drawn = false;
        self.confirmed = false;
    }

    /// A texture was bound for `path`. True = ask for a key frame now.
    pub fn bound(&mut self, path: Path, now: u64) -> bool {
        self.drop_logged = false;
        self.confirmed = false;
        let lost = match path {
            Path::Pixel => std::mem::take(&mut self.lost_pixel),
            Path::Gpu => std::mem::take(&mut self.lost_gpu),
        };
        let replaced = std::mem::take(&mut self.blank_next) || self.drawn;
        self.drawn = false;
        if !(lost || replaced) {
            return false;
        }
        self.ask(now)
    }

    /// The display's size was set. `has_texture`: a texture is bound for it (else the bind asks).
    /// True = ask for a key frame now.
    pub fn sized(&mut self, has_texture: bool, now: u64) -> bool {
        if !has_texture || !(self.lost_pixel || self.lost_gpu) {
            return false;
        }
        self.lost_pixel = false;
        self.lost_gpu = false;
        self.drop_logged = false;
        self.ask(now)
    }

    /// The app showed the first picture of the display. True the first time since the last
    /// bind (write `ui/first_image`).
    pub fn confirm(&mut self) -> bool {
        self.drew();
        !std::mem::replace(&mut self.confirmed, true)
    }

    /// Called every video tick (≤ 500 ms) and after every decoded frame.
    pub fn tick(&mut self, now: u64) -> Option<Action> {
        if self.pending && self.gap_open(now) {
            self.pending = false;
            self.last_refresh = Some(now);
            return Some(Action::AfterBind);
        }
        if self.drawn {
            return None;
        }
        let ms = now.saturating_sub(self.undrawn_since?);
        let (due, action) = match self.step {
            0 => (WATCH_REFRESH_MS, Action::Refresh { step: 1, ms }),
            1 => (WATCH_AGAIN_MS, Action::Refresh { step: 2, ms }),
            _ => return None,
        };
        if ms < due {
            return None;
        }
        self.step += 1;
        self.last_refresh = Some(now);
        self.pending = false;
        Some(action)
    }

    fn gap_open(&self, now: u64) -> bool {
        self.last_refresh
            .map_or(true, |t| now.saturating_sub(t) >= REFRESH_GAP_MS)
    }

    fn ask(&mut self, now: u64) -> bool {
        if self.gap_open(now) {
            self.last_refresh = Some(now);
            self.pending = false;
            true
        } else {
            self.pending = true;
            false
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// T1/T3 (kök neden KN-1): the key frame comes before the texture of display 1; binding the
    /// texture asks for a new key frame, once.
    #[test]
    fn frame_lost_before_the_texture_asks_again_on_bind() {
        let mut d = DisplayDraw::default();
        assert!(d.lost(Path::Pixel, 100), "first loss is written");
        assert!(!d.lost(Path::Pixel, 120), "one line per bind");
        assert!(d.bound(Path::Pixel, 400), "bind after a loss asks for a key frame");
        assert!(!d.bound(Path::Pixel, 2_000), "the second bind has nothing lost");
    }

    #[test]
    fn bind_without_a_loss_asks_nothing() {
        let mut d = DisplayDraw::default();
        assert!(!d.bound(Path::Pixel, 0));
        assert!(!d.bound(Path::Gpu, 10));
        d.drew();
        assert_eq!(d.tick(5_000), None);
    }

    /// T3/T5: the hardware decoder's frame is lost while only the pixel texture is bound; the
    /// pixel bind does not use up the GPU mark.
    #[test]
    fn a_loss_belongs_to_its_path() {
        let mut d = DisplayDraw::default();
        d.lost(Path::Gpu, 0);
        assert!(!d.bound(Path::Pixel, 100), "pixel texture: the GPU frame is still due");
        assert!(d.bound(Path::Gpu, 200));
    }

    #[test]
    fn size_set_after_a_size_loss_asks_again_only_with_a_texture() {
        let mut d = DisplayDraw::default();
        d.lost(Path::Pixel, 0);
        assert!(!d.sized(false, 50), "no texture yet: the bind will ask");
        assert!(d.sized(true, 60));
        assert!(!d.sized(true, 2_000), "nothing lost since");
    }

    /// Page built again / zombie texture (KN-2): the app sends 0, then binds a new texture; it
    /// starts blank, so it asks for a picture although no frame was lost (drawn or not).
    #[test]
    fn a_texture_bound_in_place_of_a_shown_one_asks() {
        let mut d = DisplayDraw::default();
        assert!(!d.bound(Path::Pixel, 0));
        d.unbound();
        assert!(d.bound(Path::Pixel, 2_000), "0 before anything was drawn");
        d.drew();
        d.unbound();
        assert!(d.bound(Path::Pixel, 5_000));
        // Bound again while the old one still shows a picture.
        d.drew();
        assert!(d.bound(Path::Pixel, 7_000));
    }

    #[test]
    fn refreshes_keep_a_gap_and_the_held_one_goes_out_on_a_tick() {
        let mut d = DisplayDraw::default();
        d.lost(Path::Pixel, 0);
        assert!(d.bound(Path::Pixel, 100));
        d.lost(Path::Gpu, 150);
        assert!(!d.bound(Path::Gpu, 300), "within the gap: held back");
        assert_eq!(d.tick(900), None);
        assert_eq!(d.tick(1_100), Some(Action::AfterBind));
        assert_eq!(d.tick(1_200), None, "only once");
        // Held back, then a frame reached the texture anyway: nothing more to ask.
        d.lost(Path::Pixel, 1_300);
        assert!(!d.bound(Path::Pixel, 1_400));
        d.drew();
        assert_eq!(d.tick(5_000), None);
    }

    /// Safety net 1,5 / 3 s, once until something is drawn.
    #[test]
    fn safety_net_steps_once() {
        let mut d = DisplayDraw::default();
        d.lost(Path::Pixel, 1_000);
        assert_eq!(d.tick(2_400), None);
        assert_eq!(d.tick(2_500), Some(Action::Refresh { step: 1, ms: 1_500 }));
        assert_eq!(d.tick(3_900), None);
        assert_eq!(d.tick(4_000), Some(Action::Refresh { step: 2, ms: 3_000 }));
        assert_eq!(d.tick(60_000), None, "the chain runs once");
        // The app rebuilds the texture (SB-D, 4 s): 0, then the new one, which asks.
        d.unbound();
        assert!(d.bound(Path::Pixel, 60_100));
        d.lost(Path::Pixel, 60_200);
        assert_eq!(d.tick(70_000), None, "still once");
        // Drawn, then a new texture whose frame is lost: a new chain.
        d.drew();
        d.bound(Path::Pixel, 79_000);
        d.lost(Path::Pixel, 80_000);
        assert_eq!(d.tick(81_500), Some(Action::Refresh { step: 1, ms: 1_500 }));
    }

    #[test]
    fn drawn_stops_the_safety_net() {
        let mut d = DisplayDraw::default();
        d.lost(Path::Pixel, 0);
        assert!(d.bound(Path::Pixel, 300));
        d.drew();
        assert_eq!(d.tick(10_000), None);
        // A loss after a picture was shown does not start the net (the picture is still there).
        d.lost(Path::Pixel, 11_000);
        assert_eq!(d.tick(20_000), None);
    }

    /// `session_sense_first_image`: `ui/first_image` once per bind, and it stops the net.
    #[test]
    fn first_image_is_written_once_per_bind() {
        let mut d = DisplayDraw::default();
        d.lost(Path::Gpu, 0);
        assert!(d.confirm());
        assert!(!d.confirm());
        assert_eq!(d.tick(10_000), None);
        d.bound(Path::Gpu, 20_000);
        assert!(d.confirm());
    }

    #[test]
    fn drop_lines_are_capped() {
        let mut d = DisplayDraw::default();
        let mut lines = 0;
        for i in 0..100u64 {
            if d.lost(Path::Pixel, i * 10) {
                lines += 1;
            }
            d.bound(Path::Pixel, i * 10 + 5);
        }
        assert_eq!(lines, DROP_LOG_MAX as usize);
    }

    #[test]
    fn codes() {
        assert_eq!(lost_code(Lost::NoEntry, Path::Pixel), "kayit_yok");
        assert_eq!(lost_code(Lost::NoTexture, Path::Gpu), "gpu_doku_yok");
        assert_eq!(lost_code(Lost::Size, Path::Pixel), "olcu_degisti");
        assert_eq!(Path::Gpu.code(), "gpu");
        assert!(now_ms() <= now_ms());
    }
}
