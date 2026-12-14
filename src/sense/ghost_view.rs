//! Sense Remote (#199, 2026-12-14): what the Controller really draws while ghost mode is on.
//!
//! Mac Controller → Windows Host: with ghost mode on the Host captured content (Sürüm 16
//! `ghost/capture_summary`: `siyah_ornek` 0, 31–58 KB packets, 300–2000 kbps), the Mac decoded
//! and drew 16–25 frames a second, and the user still saw plain black. The Controller wrote
//! nothing about the picture itself; this module closes that gap and acts once:
//!
//! - **Measure.** On the video thread of each display, at most once a second, the decoded frame
//!   (the very buffer handed to the texture) is sampled on the same grid as the Host
//!   (`ghost_dark::grid_stats_32bpp`) and a `ghost/view_sample` record is written: at the start,
//!   on every ghost mode change, the first [`PHASE_SAMPLES`] checks after it, then every
//!   [`SAMPLE_EVERY`] while ghost mode is on; [`MAX_RECORDS`] per display thread at most.
//! - **Act once.** When ghost mode is on and [`RECOVER_AFTER`] checks in a row saw plain black,
//!   the decoder is rebuilt and a key frame asked for (`ghost/view_recover`), once per ghost
//!   mode phase. The Host rebuilds its encoder on every ghost mode change (`video_service`
//!   `check_privacy_mode_changed` → `SWITCH`) without telling the Controller (same size, no
//!   `SwitchDisplay`), so the decoder goes on with a new stream; a stale decoder is the one
//!   Controller-side cause left. A Host screen that is really black costs one key frame.
//!
//! Cost: one `Instant` compare per decoded frame; a sample of 256 pixels once a second.
//! Ghost mode is never turned off here.

use super::ghost_dark::{grid_stats_32bpp, GridStats, GRID};
use std::time::{Duration, Instant};

/// How often a decoded frame is looked at, at most.
pub const CHECK_EVERY: Duration = Duration::from_secs(1);
/// Checks recorded one by one after a ghost mode change (and after a recovery).
pub const PHASE_SAMPLES: u8 = 5;
/// Afterwards, while ghost mode is on, one record this often.
pub const SAMPLE_EVERY: Duration = Duration::from_secs(10);
/// Plain black checks in a row (ghost mode on) that rebuild the decoder, once per phase.
pub const RECOVER_AFTER: u8 = 3;
/// Records per display thread, at most.
pub const MAX_RECORDS: u16 = 60;

/// Why a sample is recorded.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Why {
    /// The first check of the display thread.
    Start,
    /// Ghost mode changed since the last check.
    Changed,
    /// One of the first checks after a change.
    Phase,
    /// The periodic one while ghost mode is on.
    Interval,
    /// One of the first checks after the decoder was rebuilt.
    AfterRecover,
}

impl Why {
    pub fn word(self) -> &'static str {
        match self {
            Why::Start => "baslangic",
            Why::Changed => "degisti",
            Why::Phase => "ilk_saniyeler",
            Why::Interval => "aralik",
            Why::AfterRecover => "yenileme_sonrasi",
        }
    }
}

/// What one check decided.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub struct Step {
    /// Write a `ghost/view_sample` record.
    pub record: Option<Why>,
    /// Rebuild the decoder and ask for a key frame (write `ghost/view_recover`).
    pub recover: bool,
}

/// The watch of one display's video thread.
#[derive(Debug)]
pub struct ViewWatch {
    next: Option<Instant>,
    ghost: Option<bool>,
    since: Option<Instant>,
    phase_left: u8,
    after_recover: bool,
    black_run: u8,
    recovered: bool,
    last_record: Option<Instant>,
    records: u16,
}

impl Default for ViewWatch {
    fn default() -> Self {
        Self::new()
    }
}

impl ViewWatch {
    pub fn new() -> Self {
        Self {
            next: None,
            ghost: None,
            since: None,
            phase_left: 0,
            after_recover: false,
            black_run: 0,
            recovered: false,
            last_record: None,
            records: 0,
        }
    }

    /// Whether this decoded frame is to be looked at (cheap; called per frame).
    #[inline]
    pub fn due(&self, now: Instant) -> bool {
        self.next.map_or(true, |n| now >= n)
    }

    /// Milliseconds since ghost mode came on (`None` while it is off).
    pub fn ghost_ms(&self, now: Instant) -> Option<u64> {
        self.since
            .map(|s| now.saturating_duration_since(s).as_millis() as u64)
    }

    /// One check: `ghost` = the session's ghost mode now, `black` = the frame was plain black
    /// (`None` = not sampled, e.g. a GPU texture).
    pub fn check(&mut self, now: Instant, ghost: bool, black: Option<bool>) -> Step {
        self.next = Some(now + CHECK_EVERY);
        let first = self.ghost.is_none();
        let changed = !first && self.ghost != Some(ghost);
        self.ghost = Some(ghost);
        if first || changed {
            self.since = ghost.then_some(now);
            self.phase_left = PHASE_SAMPLES;
            self.after_recover = false;
            self.black_run = 0;
            self.recovered = false;
        }
        let mut step = Step::default();
        if ghost {
            if black == Some(true) {
                self.black_run = self.black_run.saturating_add(1);
            } else {
                self.black_run = 0;
            }
            if !self.recovered && self.black_run >= RECOVER_AFTER {
                self.recovered = true;
                self.black_run = 0;
                step.recover = true;
            }
        }
        let why = if first {
            Some(Why::Start)
        } else if changed {
            Some(Why::Changed)
        } else if ghost && self.phase_left > 0 {
            Some(if self.after_recover { Why::AfterRecover } else { Why::Phase })
        } else if ghost
            && self
                .last_record
                .map_or(true, |t| now.saturating_duration_since(t) >= SAMPLE_EVERY)
        {
            Some(Why::Interval)
        } else {
            None
        };
        if first || changed {
            // The change itself is the first of its phase.
            self.phase_left = if ghost { PHASE_SAMPLES - 1 } else { 0 };
        } else if why.is_some() && self.phase_left > 0 {
            self.phase_left -= 1;
        }
        if step.recover {
            self.phase_left = PHASE_SAMPLES;
            self.after_recover = true;
        }
        if why.is_some() && self.records < MAX_RECORDS {
            self.records += 1;
            self.last_record = Some(now);
            step.record = why;
        }
        step
    }
}

/// [`GridStats`] of a decoded picture (`ImageRgb`, 32-bit, rows `raw.len() / h` bytes).
pub fn image_stats(raw: &[u8], w: usize, h: usize) -> Option<GridStats> {
    if h == 0 {
        return None;
    }
    grid_stats_32bpp(raw, w, h, raw.len() / h)
}

/// The `ghost/view_sample` fields.
pub fn sample_fields(
    display: usize,
    ghost: bool,
    ghost_ms: Option<u64>,
    why: Why,
    stats: Option<GridStats>,
    size: (usize, usize),
    codec: &str,
    pixel: bool,
) -> serde_json::Value {
    serde_json::json!({
        "ekran": display,
        "hayalet": ghost,
        "hayalet_ms": ghost_ms,
        "neden": why.word(),
        "yol": if pixel { "piksel" } else { "gpu" },
        "siyah": stats.map(|s| s.plain_black()),
        "koyu_nokta": stats.map(|s| s.dark),
        "nokta": GRID * GRID,
        "parlaklik": stats.map(|s| s.mean),
        "alfa_en_az": stats.map(|s| s.alpha_min),
        "alfa_en_cok": stats.map(|s| s.alpha_max),
        "olcu": format!("{}x{}", size.0, size.1),
        "kodek": codec,
    })
}

/// Writes one `ghost/view_sample` record.
pub fn record_sample(fields: serde_json::Value) {
    crate::sense::diag::event("ghost", "view_sample", fields);
}

/// Writes `ghost/view_recover` (the decoder is rebuilt now).
pub fn record_recover(display: usize, ghost_ms: Option<u64>, codec: &str) {
    hbb_common::log::warn!(
        "Sense ghost view: display {display} drew {RECOVER_AFTER} plain black checks with ghost mode on, decoder rebuilt and key frame asked"
    );
    crate::sense::diag::event(
        "ghost",
        "view_recover",
        serde_json::json!({
            "ekran": display,
            "hayalet_ms": ghost_ms,
            "siyah_kontrol": RECOVER_AFTER,
            "kodek": codec,
        }),
    );
}

#[cfg(test)]
mod tests {
    use super::*;

    fn s(n: u64) -> Duration {
        Duration::from_secs(n)
    }

    #[test]
    fn first_check_is_recorded_then_nothing_while_ghost_mode_is_off() {
        let t = Instant::now();
        let mut w = ViewWatch::new();
        assert!(w.due(t));
        assert_eq!(w.check(t, false, Some(false)).record, Some(Why::Start));
        assert!(!w.due(t + Duration::from_millis(999)));
        assert!(w.due(t + s(1)));
        for i in 1..30 {
            assert_eq!(w.check(t + s(i), false, Some(true)), Step::default());
        }
    }

    #[test]
    fn a_change_is_recorded_then_the_first_seconds_then_every_ten() {
        let t = Instant::now();
        let mut w = ViewWatch::new();
        w.check(t, false, Some(false));
        assert_eq!(w.check(t + s(1), true, Some(false)).record, Some(Why::Changed));
        assert_eq!(w.ghost_ms(t + s(3)), Some(2000));
        for i in 2..=5 {
            assert_eq!(w.check(t + s(i), true, Some(false)).record, Some(Why::Phase), "{i}");
        }
        // Phase over: the next one 10 s after the last record (t+5).
        for i in 6..15 {
            assert_eq!(w.check(t + s(i), true, Some(false)).record, None, "{i}");
        }
        assert_eq!(w.check(t + s(15), true, Some(false)).record, Some(Why::Interval));
        // Off again: recorded once, then quiet.
        assert_eq!(w.check(t + s(16), false, Some(false)).record, Some(Why::Changed));
        assert_eq!(w.ghost_ms(t + s(17)), None);
        assert_eq!(w.check(t + s(17), false, Some(false)).record, None);
    }

    #[test]
    fn three_black_checks_with_ghost_on_rebuild_the_decoder_once() {
        let t = Instant::now();
        let mut w = ViewWatch::new();
        w.check(t, true, Some(true));
        assert!(!w.check(t + s(1), true, Some(true)).recover);
        let st = w.check(t + s(2), true, Some(true));
        assert!(st.recover);
        assert_eq!(st.record, Some(Why::Phase));
        // The next checks show what the new decoder draws.
        assert_eq!(w.check(t + s(3), true, Some(true)).record, Some(Why::AfterRecover));
        for i in 4..30 {
            assert!(!w.check(t + s(i), true, Some(true)).recover, "{i}");
        }
    }

    #[test]
    fn content_or_no_sample_breaks_the_black_run() {
        let t = Instant::now();
        let mut w = ViewWatch::new();
        w.check(t, true, Some(true));
        w.check(t + s(1), true, Some(true));
        assert!(!w.check(t + s(2), true, Some(false)).recover);
        w.check(t + s(3), true, Some(true));
        w.check(t + s(4), true, Some(true));
        assert!(!w.check(t + s(5), true, None).recover); // GPU texture: never acts
        assert!(!w.check(t + s(6), true, Some(true)).recover);
    }

    #[test]
    fn black_with_ghost_mode_off_never_acts() {
        let t = Instant::now();
        let mut w = ViewWatch::new();
        for i in 0..10 {
            assert!(!w.check(t + s(i), false, Some(true)).recover);
        }
    }

    #[test]
    fn a_new_ghost_phase_may_recover_again() {
        let t = Instant::now();
        let mut w = ViewWatch::new();
        for i in 0..3 {
            w.check(t + s(i), true, Some(true));
        }
        w.check(t + s(3), false, Some(false));
        w.check(t + s(4), true, Some(true));
        w.check(t + s(5), true, Some(true));
        assert!(w.check(t + s(6), true, Some(true)).recover);
    }

    #[test]
    fn records_are_capped() {
        let t = Instant::now();
        let mut w = ViewWatch::new();
        let mut n = 0;
        for i in 0..400u64 {
            // Toggle every check: each one is a change.
            if w.check(t + s(i), i % 2 == 0, Some(false)).record.is_some() {
                n += 1;
            }
        }
        assert_eq!(n, MAX_RECORDS as usize);
    }

    #[test]
    fn image_stats_reads_aligned_rows() {
        // 10 px wide, rows padded to 64 bytes (Mac texture alignment).
        let (w, h, stride) = (10usize, 4usize, 64usize);
        let mut raw = vec![0u8; stride * h];
        for y in 0..h {
            for x in 0..w {
                raw[y * stride + x * 4..y * stride + x * 4 + 4].copy_from_slice(&[90, 100, 110, 255]);
            }
        }
        let st = image_stats(&raw, w, h).unwrap();
        assert_eq!((st.dark, st.mean, st.alpha_min), (0, 100, 255));
        assert!(!st.plain_black());
        assert_eq!(image_stats(&raw, w, 0), None);
        let black = vec![0u8; stride * h];
        assert!(image_stats(&black, w, h).unwrap().plain_black());
    }

    #[test]
    fn sample_fields_name_the_numbers() {
        let st = GridStats { points: 256, dark: 256, mean: 0, alpha_min: 255, alpha_max: 255 };
        let v = sample_fields(1, true, Some(1200), Why::Phase, Some(st), (3840, 2160), "H265", true);
        assert_eq!(v["siyah"], true);
        assert_eq!(v["koyu_nokta"], 256);
        assert_eq!(v["neden"], "ilk_saniyeler");
        assert_eq!(v["olcu"], "3840x2160");
        assert_eq!(v["yol"], "piksel");
        let v = sample_fields(0, false, None, Why::Start, None, (0, 0), "VP9", false);
        assert!(v["siyah"].is_null());
        assert_eq!(v["yol"], "gpu");
    }
}
