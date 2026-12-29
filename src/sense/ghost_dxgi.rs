//! Sense Remote (S23): from GDI back to DXGI under the ghost mode curtain, only when proven.
//!
//! Since Sürüm 16 a ghost mode run captures with GDI (`ghost_capture::use_gdi`): on one Host a
//! duplication set up after the curtain gave black. GDI is right but slow (a Host with a 4K HDR
//! screen: ~15 fps at most, ~140 ms per 4K `BitBlt`). The run still starts on GDI; meanwhile a
//! DXGI candidate is compared with the GDI picture and takes over after [`CLEAN_TO_SWITCH`] clean
//! probes in a row. On DXGI, GDI audits go on; a hole sends the run back to GDI for good.
//!
//! What is looked for is a **hole**: a point GDI shows clearly bright and DXGI shows black. The
//! likely cause of the black picture is a duplication image that only fills where something
//! changed, so "all black?" is not enough, and colours are not compared (HDR tone mapping).
//! Too few bright points (a dark screen) proves nothing: the run stays as it is.
//!
//! VRAM stays off on purpose in this first step: the candidate copies to memory, so its picture
//! can be checked. (The encoder is chosen while the run is on GDI, see `get_encoder_config`.)
//!
//! This file is the decision (pure, tested everywhere); `ghost_dxgi/win.rs` is the capturer.

use std::time::{Duration, Instant};

#[cfg(windows)]
mod win;
#[cfg(windows)]
pub use win::attach;

/// Sample grid: a point every 40 pixels on a 4K screen.
pub const COLS: usize = 96;
pub const ROWS: usize = 54;
pub const POINTS: usize = COLS * ROWS;
/// The grid is also judged in blocks (12×9 points each), so one black window is not averaged out.
const BLOCKS_X: usize = 8;
const BLOCKS_Y: usize = 6;
const BLOCKS: usize = BLOCKS_X * BLOCKS_Y;

/// GDI: the largest colour channel at or above this is "clearly bright".
pub const BRIGHT_MIN: u8 = 48;
/// DXGI: every channel at or below this is black. In linear light [`BRIGHT_MIN`] is ~12 times
/// more, far beyond what the HDR conversion's white level can do.
pub const BLACK_MAX: u8 = super::ghost_dark::BLACK_MAX;

/// Bright points (and blocks having some) needed to call a comparison clean.
const MIN_BRIGHT: usize = POINTS / 20;
const MIN_BRIGHT_BLOCKS: usize = BLOCKS / 4;
const BLOCK_BRIGHT: usize = 6;
/// Whole picture: this share of the bright points black, and at least this many.
const HOLE_PERCENT: usize = 2;
const HOLE_POINTS: usize = 24;
/// One block: at least [`HOLE_POINTS`] bright, this share of them black.
const HOLE_BLOCK_PERCENT: usize = 75;

/// Fills `out` with the largest colour channel of each grid point of a 32-bit frame (BGRA or
/// RGBA); false (and `out` empty) when the buffer does not hold such a frame.
pub fn sample_32bpp(data: &[u8], width: usize, height: usize, stride: usize, out: &mut Vec<u8>) -> bool {
    out.clear();
    if width == 0 || height == 0 || stride < width * 4 {
        return false;
    }
    if data.len() < (height - 1) * stride + width * 4 {
        return false;
    }
    out.reserve(POINTS);
    for gy in 0..ROWS {
        let y = (gy * 2 + 1) * height / (ROWS * 2);
        for gx in 0..COLS {
            let x = (gx * 2 + 1) * width / (COLS * 2);
            let i = y * stride + x * 4;
            out.push(data[i].max(data[i + 1]).max(data[i + 2]));
        }
    }
    true
}

/// Keeps the brightest value seen per point. GDI is compared with every DXGI image around it, so
/// something bright moving over black is not taken for a hole.
pub fn merge_max(seen: &mut Vec<u8>, sample: &[u8]) {
    if seen.len() != sample.len() {
        seen.clear();
        seen.extend_from_slice(sample);
        return;
    }
    for (a, b) in seen.iter_mut().zip(sample) {
        *a = (*a).max(*b);
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Outcome {
    Clean,
    Hole,
    /// Not enough bright points to tell.
    Unknown,
    /// The duplication gave no image yet.
    NoImage,
    Error,
}

impl Outcome {
    /// The name in the `ghost/capture_probe` record.
    pub fn name(self) -> &'static str {
        match self {
            Outcome::Clean => "temiz",
            Outcome::Hole => "delik",
            Outcome::Unknown | Outcome::NoImage => "belirsiz",
            Outcome::Error => "hata",
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Judged {
    pub outcome: Outcome,
    /// Points GDI shows bright, and those of them DXGI shows black.
    pub bright: usize,
    pub holes: usize,
    /// Blocks that are (mostly) one hole.
    pub hole_blocks: usize,
}

impl Judged {
    pub fn without_picture(outcome: Outcome) -> Self {
        Self {
            outcome,
            bright: 0,
            holes: 0,
            hole_blocks: 0,
        }
    }

    /// Share of the bright points that are holes, in percent (one decimal).
    pub fn hole_percent(&self) -> f64 {
        if self.bright == 0 {
            return 0.0;
        }
        (self.holes as f64 * 1000.0 / self.bright as f64).round() / 10.0
    }
}

/// Compares two samples of [`sample_32bpp`] taken around the same moment.
pub fn judge(gdi: &[u8], dxgi: &[u8]) -> Judged {
    if gdi.len() != POINTS || dxgi.len() != POINTS {
        return Judged::without_picture(Outcome::NoImage);
    }
    let mut bright_in = [0usize; BLOCKS];
    let mut holes_in = [0usize; BLOCKS];
    for (i, (g, d)) in gdi.iter().zip(dxgi).enumerate() {
        if *g < BRIGHT_MIN {
            continue;
        }
        let block = (i / COLS) * BLOCKS_Y / ROWS * BLOCKS_X + (i % COLS) * BLOCKS_X / COLS;
        bright_in[block] += 1;
        if *d <= BLACK_MAX {
            holes_in[block] += 1;
        }
    }
    let bright: usize = bright_in.iter().sum();
    let holes: usize = holes_in.iter().sum();
    let hole_blocks = bright_in
        .iter()
        .zip(&holes_in)
        .filter(|(b, h)| **b >= HOLE_POINTS && **h * 100 >= **b * HOLE_BLOCK_PERCENT)
        .count();
    let bright_blocks = bright_in.iter().filter(|b| **b >= BLOCK_BRIGHT).count();
    let outcome = if hole_blocks > 0 || (holes >= HOLE_POINTS && holes * 100 >= bright * HOLE_PERCENT) {
        Outcome::Hole
    } else if bright >= MIN_BRIGHT && bright_blocks >= MIN_BRIGHT_BLOCKS {
        Outcome::Clean
    } else {
        Outcome::Unknown
    };
    Judged {
        outcome,
        bright,
        holes,
        hole_blocks,
    }
}

/// Clean probes in a row before the run goes to DXGI.
pub const CLEAN_TO_SWITCH: u8 = 3;
/// The first probe waits this long (the Controller has its first GDI pictures by then), and so
/// long passes between clean ones and before the first audit.
const PROBE_EVERY: Duration = Duration::from_secs(1);
/// Whole-screen repaints asked for per run to fill a duplication with holes, and the time given.
pub const MAX_KICKS: u8 = 2;
const AFTER_KICK: Duration = Duration::from_millis(1500);
/// A dark screen is asked again after this, doubling up to the second value.
const UNKNOWN_FIRST: Duration = Duration::from_secs(5);
const UNKNOWN_MAX: Duration = Duration::from_secs(40);
/// DXGI errors: the next try waits, and the third one ends it for the run. An error after a good
/// stretch (a mode change, a full screen program) starts the count again.
const AFTER_ERROR: Duration = Duration::from_secs(5);
const MAX_ERRORS: u8 = 3;
const GOOD_STRETCH: Duration = Duration::from_secs(60);
/// Audits on DXGI: often at first, then once a minute.
const AUDIT_EARLY: Duration = Duration::from_secs(3);
const AUDIT_EARLY_FOR: Duration = Duration::from_secs(30);
const AUDIT_LATER: Duration = Duration::from_secs(60);

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Action {
    /// Go on as before.
    Stay,
    /// Ask Windows to repaint everything, then probe again.
    Kick,
    /// Proven: DXGI gives the frames from now on.
    ToDxgi,
    /// GDI now, a new candidate may be tried later.
    ToGdi,
    /// GDI for the rest of the run.
    Lock,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Phase {
    Gdi,
    Dxgi,
    Locked,
}

/// Which method gives the frames of one capture run, and when to compare.
#[derive(Debug)]
pub struct Machine {
    phase: Phase,
    next_at: Instant,
    /// When DXGI took over (only read in that phase).
    since: Instant,
    clean: u8,
    kicks: u8,
    errors: u8,
    unknown_wait: Duration,
}

impl Machine {
    pub fn new(now: Instant) -> Self {
        Self {
            phase: Phase::Gdi,
            next_at: now + PROBE_EVERY,
            since: now,
            clean: 0,
            kicks: 0,
            errors: 0,
            unknown_wait: UNKNOWN_FIRST,
        }
    }

    pub fn is_dxgi(&self) -> bool {
        self.phase == Phase::Dxgi
    }

    pub fn kicks(&self) -> u8 {
        self.kicks
    }

    pub fn probe_due(&self, now: Instant) -> bool {
        self.phase == Phase::Gdi && now >= self.next_at
    }

    pub fn audit_due(&self, now: Instant) -> bool {
        self.phase == Phase::Dxgi && now >= self.next_at
    }

    /// The result of a candidate probe; nothing happens outside the GDI phase.
    pub fn on_probe(&mut self, outcome: Outcome, now: Instant) -> Action {
        if self.phase != Phase::Gdi {
            return Action::Stay;
        }
        if outcome == Outcome::Clean {
            self.unknown_wait = UNKNOWN_FIRST;
            self.next_at = now + PROBE_EVERY;
            self.clean += 1;
            if self.clean < CLEAN_TO_SWITCH {
                return Action::Stay;
            }
            self.phase = Phase::Dxgi;
            self.since = now;
            return Action::ToDxgi;
        }
        self.clean = 0;
        match outcome {
            Outcome::Hole | Outcome::NoImage if self.kicks < MAX_KICKS => {
                self.kicks += 1;
                self.next_at = now + AFTER_KICK;
                Action::Kick
            }
            Outcome::Hole => self.lock(),
            Outcome::Error => self.count_error(now),
            _ => {
                self.next_at = now + self.unknown_wait;
                self.unknown_wait = (self.unknown_wait * 2).min(UNKNOWN_MAX);
                Action::Stay
            }
        }
    }

    /// The result of an audit on DXGI. Only a hole acts: a dark screen or a failed GDI copy says
    /// nothing against the picture that was proven before.
    pub fn on_audit(&mut self, outcome: Outcome, now: Instant) -> Action {
        if self.phase != Phase::Dxgi {
            return Action::Stay;
        }
        if outcome == Outcome::Hole {
            return self.lock();
        }
        let early = now.saturating_duration_since(self.since) < AUDIT_EARLY_FOR;
        self.next_at = now + if early { AUDIT_EARLY } else { AUDIT_LATER };
        Action::Stay
    }

    /// DXGI stopped giving frames (access lost, device removed ...).
    pub fn on_dxgi_error(&mut self, now: Instant) -> Action {
        if self.phase != Phase::Dxgi {
            return Action::Stay;
        }
        if now.saturating_duration_since(self.since) >= GOOD_STRETCH {
            self.errors = 0;
            self.kicks = 0;
        }
        self.phase = Phase::Gdi;
        self.clean = 0;
        match self.count_error(now) {
            Action::Stay => Action::ToGdi,
            other => other,
        }
    }

    /// GDI for the rest of the run.
    pub fn lock(&mut self) -> Action {
        self.phase = Phase::Locked;
        Action::Lock
    }

    fn count_error(&mut self, now: Instant) -> Action {
        self.errors += 1;
        if self.errors >= MAX_ERRORS {
            return self.lock();
        }
        self.next_at = now + AFTER_ERROR;
        Action::Stay
    }
}

/// Keeps `ghost/capture_probe` short: the first few, every change, then each tenth, never more
/// than [`MAX_RECORDS`] per run. (Method changes have their own event.)
#[derive(Debug, Default)]
pub struct RecordGate {
    last: Option<(bool, Outcome)>,
    same: u32,
    written: u32,
}

pub const MAX_RECORDS: u32 = 24;
const FIRST_RECORDS: u32 = 3;

impl RecordGate {
    pub fn wants(&mut self, audit: bool, outcome: Outcome) -> bool {
        let key = Some((audit, outcome));
        let changed = self.last != key;
        self.last = key;
        self.same = if changed { 0 } else { self.same + 1 };
        let write = self.written < MAX_RECORDS
            && (changed || self.written < FIRST_RECORDS || self.same % 10 == 0);
        self.written += write as u32;
        write
    }
}

#[cfg(test)]
mod tests;
