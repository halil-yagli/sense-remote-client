//! Sense Remote (S23): from GDI back to DXGI under the ghost mode curtain, only when proven.
//!
//! Since Sürüm 16 a ghost mode run captures with GDI (`ghost_capture::use_gdi`): on one Host a
//! duplication set up after the curtain gave black. GDI is right but slow (a Host with a 4K HDR
//! screen: ~15 fps at most, ~140 ms per 4K `BitBlt`). The run still starts on GDI; meanwhile a
//! DXGI candidate is compared with the GDI picture and takes over after [`CLEAN_TO_SWITCH`] clean
//! probes in a row. On DXGI, GDI audits go on, and a picture going dark at once is held back until
//! checked. A hole sends the run back to GDI at once; when it stays in the same
//! place, for good. (Fast content over black can look like holes, but never twice alike.)
//!
//! What is looked for is a **hole**: a point GDI shows and DXGI has black. The likely cause of
//! the black picture is a duplication image that only fills where something changed, so "all
//! black?" is not enough, and colours are not compared (the HDR conversion differs). Dark windows
//! count too: an unfilled point is 0, a dark grey one is not. What GDI itself shows (almost)
//! black proves nothing; with too much of that the run stays as it is.
//!
//! VRAM stays off on purpose in this first step: the candidate copies to memory, so its picture
//! can be checked. (The encoder is chosen while the run is on GDI, see `get_encoder_config`.)
//!
//! This file is the decision (pure); `capturer.rs` moves the frames between the two sources (tested
//! with fakes, on Linux too); `win.rs` is the real sources.

use std::time::{Duration, Instant};

#[cfg(any(windows, all(test, target_os = "linux")))]
mod capturer;
#[cfg(windows)]
mod win;
#[cfg(windows)]
pub use win::attach;

/// Sample grid: a point every 40 pixels on a 4K screen.
pub const COLS: usize = 96;
pub const ROWS: usize = 54;
pub const POINTS: usize = COLS * ROWS;
/// Blocks (12×9 points each) say how much of the screen could be judged.
const BLOCKS_X: usize = 8;
const BLOCKS_Y: usize = 6;
const BLOCKS: usize = BLOCKS_X * BLOCKS_Y;
const BLOCK_POINTS: usize = POINTS / BLOCKS;

/// GDI: the largest colour channel at or above this is "clearly bright"; DXGI at or below
/// [`BLACK_MAX`] there is a hole.
pub const BRIGHT_MIN: u8 = 48;
pub const BLACK_MAX: u8 = super::ghost_dark::BLACK_MAX;
/// GDI: at or above this a point is judged at all (dark themes are 25-45); between this and
/// [`BRIGHT_MIN`] only DXGI at or below [`ZERO_MAX`] is a hole. The HDR conversion
/// (`scrap::dxgi::hdr`) cannot do that to a dark grey: it divides by the SDR white level (at most
/// ~6 times) and encodes as sRGB, linear near black, so 10 gives 2 at the least.
pub const SEEN_MIN: u8 = 10;
pub const ZERO_MAX: u8 = 1;

/// Holes: this many touching each other (~200×200 pixels on a 4K screen), wherever they are ...
const HOLE_CLUSTER: usize = 24;
/// ... or this share of the judged points, scattered.
const HOLE_PERCENT: usize = 2;
/// A block is judged when a quarter of its points are; half of the blocks make a clean verdict.
const BLOCK_SEEN: usize = BLOCK_POINTS / 4;
const MIN_SEEN_BLOCKS: usize = BLOCKS / 2;

/// A DXGI picture went dark: this many points black that were not. It is "most" when it is also
/// half of what was seen, or a tenth of the screen by itself.
const DARK_POINTS: usize = POINTS / 20;
const DARK_MOST: usize = POINTS / 10;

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
    /// Points GDI shows (not black), and those of them DXGI has black.
    pub seen: usize,
    pub holes: usize,
    /// The largest group of holes touching each other.
    pub cluster: usize,
    /// Blocks too dark in GDI to be judged.
    pub unseen_blocks: usize,
}

impl Judged {
    pub fn without_picture(outcome: Outcome) -> Self {
        Self {
            outcome,
            seen: 0,
            holes: 0,
            cluster: 0,
            unseen_blocks: BLOCKS,
        }
    }

    /// Share of the judged points that are holes, in percent (one decimal).
    pub fn hole_percent(&self) -> f64 {
        percent(self.holes, self.seen)
    }

    /// Share of the screen that could not be judged, in percent (one decimal).
    pub fn unseen_percent(&self) -> f64 {
        percent(self.unseen_blocks, BLOCKS)
    }
}

fn percent(part: usize, whole: usize) -> f64 {
    if whole == 0 {
        return 0.0;
    }
    (part as f64 * 1000.0 / whole as f64).round() / 10.0
}

#[inline]
fn is_hole(gdi: u8, dxgi: u8) -> bool {
    (gdi >= BRIGHT_MIN && dxgi <= BLACK_MAX) || (gdi >= SEEN_MIN && dxgi <= ZERO_MAX)
}

/// Compares two samples of [`sample_32bpp`] taken around the same moment.
pub fn judge(gdi: &[u8], dxgi: &[u8]) -> Judged {
    if gdi.len() != POINTS || dxgi.len() != POINTS {
        return Judged::without_picture(Outcome::NoImage);
    }
    let mut seen_in = [0usize; BLOCKS];
    let mut hole_at = vec![false; POINTS];
    let mut holes = 0;
    for (i, (g, d)) in gdi.iter().zip(dxgi).enumerate() {
        if *g >= SEEN_MIN {
            seen_in[(i / COLS) * BLOCKS_Y / ROWS * BLOCKS_X + (i % COLS) * BLOCKS_X / COLS] += 1;
        }
        if is_hole(*g, *d) {
            hole_at[i] = true;
            holes += 1;
        }
    }
    let seen: usize = seen_in.iter().sum();
    let unseen_blocks = seen_in.iter().filter(|n| **n < BLOCK_SEEN).count();
    let cluster = largest_cluster(hole_at);
    let scattered = holes >= HOLE_CLUSTER && holes * 100 >= seen * HOLE_PERCENT;
    let outcome = if cluster >= HOLE_CLUSTER || scattered {
        Outcome::Hole
    } else if BLOCKS - unseen_blocks >= MIN_SEEN_BLOCKS {
        Outcome::Clean
    } else {
        Outcome::Unknown
    };
    Judged {
        outcome,
        seen,
        holes,
        cluster,
        unseen_blocks,
    }
}

/// Size of the largest group of marked points touching each other (corners too).
fn largest_cluster(mut marked: Vec<bool>) -> usize {
    let mut largest = 0;
    let mut todo = Vec::new();
    for start in 0..marked.len() {
        if !std::mem::take(&mut marked[start]) {
            continue;
        }
        todo.push(start);
        let mut size = 0;
        while let Some(i) = todo.pop() {
            size += 1;
            let (x, y) = (i % COLS, i / COLS);
            for ny in y.saturating_sub(1)..=(y + 1).min(ROWS - 1) {
                for nx in x.saturating_sub(1)..=(x + 1).min(COLS - 1) {
                    if std::mem::take(&mut marked[ny * COLS + nx]) {
                        todo.push(ny * COLS + nx);
                    }
                }
            }
        }
        largest = largest.max(size);
    }
    largest
}

/// How much of a DXGI picture turned black from one image to the next.
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub enum Darkened {
    No,
    /// A part of it (a closed window, or a hole): worth an audit soon.
    Some,
    /// Worth holding the picture back until it is compared.
    Most,
}

pub fn darkened(before: &[u8], after: &[u8]) -> Darkened {
    if before.len() != POINTS || after.len() != POINTS {
        return Darkened::No;
    }
    let seen = before.iter().filter(|v| **v >= SEEN_MIN).count();
    let black = before
        .iter()
        .zip(after)
        .filter(|(b, a)| **b >= SEEN_MIN && **a <= ZERO_MAX)
        .count();
    if black >= DARK_MOST || (black >= DARK_POINTS && black * 2 >= seen) {
        Darkened::Most
    } else if black >= HOLE_CLUSTER {
        Darkened::Some
    } else {
        Darkened::No
    }
}

/// Follows holes over comparisons in a row. A real one stays where it is; what fast content over
/// black leaves (GDI and DXGI caught it at different moments) is elsewhere each time.
#[derive(Debug, Default)]
pub struct HoleTrack {
    /// Points that were holes in every comparison of the row.
    place: Vec<bool>,
    times: u8,
}

impl HoleTrack {
    /// Notes one comparison; how many times in a row a hole was in the same place (0 = no hole).
    pub fn note(&mut self, outcome: Outcome, gdi: &[u8], dxgi: &[u8]) -> u8 {
        match outcome {
            Outcome::Hole => {}
            Outcome::Clean => {
                self.reset();
                return 0;
            }
            _ => return 0,
        }
        let now: Vec<bool> = gdi.iter().zip(dxgi).map(|(g, d)| is_hole(*g, *d)).collect();
        if self.times > 0 {
            let both: Vec<bool> = self.place.iter().zip(&now).map(|(a, b)| *a && *b).collect();
            if largest_cluster(both.clone()) >= HOLE_CLUSTER {
                self.place = both;
                self.times = self.times.saturating_add(1);
                return self.times;
            }
        }
        self.place = now;
        self.times = 1;
        1
    }

    pub fn reset(&mut self) {
        self.place.clear();
        self.times = 0;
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
/// From the end of one audit to the next at the least, however often the picture goes dark: each
/// is a whole GDI copy, and content flashing over black would ask for them back to back.
const AUDIT_REST: Duration = Duration::from_secs(1);
/// A hole is compared again after this, with newer images. Only one found in the same place this
/// many times in a row counts as real; others just keep GDI (asked again like a dark screen).
const RECHECK: Duration = Duration::from_millis(500);
pub const SAME_PLACE: u8 = 3;
/// More suspicions on DXGI than this without a good stretch between them: the next comparison
/// waits [`AFTER_SUSPECTS`], so moving content does not send the run back and forth.
const MAX_SUSPECTS: u8 = 3;
const AFTER_SUSPECTS: Duration = Duration::from_secs(60);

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
    /// GDI now, the same duplication is compared again: a hole that stays in its place locks.
    Suspect,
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
    /// No audit before this ([`AUDIT_REST`]).
    rest_until: Instant,
    clean: u8,
    kicks: u8,
    errors: u8,
    suspects: u8,
    /// The candidate had a hole while it gave the frames.
    suspect: bool,
    /// The next comparison is the quick second look at a hole.
    rechecking: bool,
    unknown_wait: Duration,
}

impl Machine {
    pub fn new(now: Instant) -> Self {
        Self {
            phase: Phase::Gdi,
            next_at: now + PROBE_EVERY,
            since: now,
            rest_until: now,
            clean: 0,
            kicks: 0,
            errors: 0,
            suspects: 0,
            suspect: false,
            rechecking: false,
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

    /// The result of a candidate probe; nothing happens outside the GDI phase. `same_place`: how
    /// often in a row a hole was there ([`HoleTrack::note`]).
    pub fn on_probe(&mut self, outcome: Outcome, same_place: u8, now: Instant) -> Action {
        if self.phase != Phase::Gdi {
            return Action::Stay;
        }
        if outcome == Outcome::Clean {
            self.unknown_wait = UNKNOWN_FIRST;
            self.rechecking = false;
            self.next_at = now + PROBE_EVERY;
            self.clean += 1;
            if self.clean < CLEAN_TO_SWITCH {
                return Action::Stay;
            }
            self.phase = Phase::Dxgi;
            self.suspect = false;
            self.begin_dxgi(now);
            return Action::ToDxgi;
        }
        self.clean = 0;
        match outcome {
            Outcome::Hole if same_place >= SAME_PLACE && (self.suspect || self.kicks >= MAX_KICKS) => {
                self.lock()
            }
            Outcome::Hole if same_place >= 2 && !self.suspect && self.kicks < MAX_KICKS => {
                self.kick(now)
            }
            Outcome::NoImage if self.kicks < MAX_KICKS => self.kick(now),
            Outcome::Hole if same_place >= 2 || !self.rechecking => {
                self.rechecking = true;
                self.next_at = now + RECHECK;
                Action::Stay
            }
            Outcome::Error => self.count_error(now),
            _ => {
                self.rechecking = false;
                self.next_at = now + self.unknown_wait;
                self.unknown_wait = (self.unknown_wait * 2).min(UNKNOWN_MAX);
                Action::Stay
            }
        }
    }

    /// The first DXGI frame goes out now (after a still screen, long after the last probe): the
    /// close audits count from here.
    pub fn begin_dxgi(&mut self, now: Instant) {
        self.since = now;
        self.next_at = now + PROBE_EVERY;
    }

    /// The duplication was set up again under the same capturer: proven from the start again.
    pub fn reprobe(&mut self, now: Instant) {
        if self.phase != Phase::Locked {
            self.phase = Phase::Gdi;
            self.clean = 0;
            self.next_at = now + PROBE_EVERY;
        }
    }

    /// An audit ended now, whatever it found (a check of a held back picture is not one).
    pub fn audit_ended(&mut self, now: Instant) {
        self.rest_until = now + AUDIT_REST;
    }

    /// Something went dark on DXGI: the next audit comes at once (`Most`; after another one,
    /// [`AUDIT_REST`] later), or as soon as the early pace allows.
    pub fn audit_for(&mut self, darkened: Darkened, now: Instant) {
        if self.phase == Phase::Dxgi {
            self.next_at = match darkened {
                Darkened::No => self.next_at,
                Darkened::Some => self.next_at.min(now + AUDIT_EARLY),
                Darkened::Most => self.next_at.min(now.max(self.rest_until)),
            };
        }
    }

    /// The result of an audit on DXGI. Only a hole acts: a dark screen or a failed GDI copy says
    /// nothing against the picture that was proven before.
    pub fn on_audit(&mut self, outcome: Outcome, now: Instant) -> Action {
        if self.phase != Phase::Dxgi {
            return Action::Stay;
        }
        if outcome == Outcome::Hole {
            self.forget_old_trouble(now);
            self.suspects += 1;
            self.phase = Phase::Gdi;
            self.suspect = true;
            self.rechecking = true;
            self.clean = 0;
            self.next_at = now
                + if self.suspects > MAX_SUSPECTS { AFTER_SUSPECTS } else { RECHECK };
            return Action::Suspect;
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
        self.forget_old_trouble(now);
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

    fn kick(&mut self, now: Instant) -> Action {
        self.kicks += 1;
        self.next_at = now + AFTER_KICK;
        Action::Kick
    }

    fn forget_old_trouble(&mut self, now: Instant) {
        if now.saturating_duration_since(self.since) >= GOOD_STRETCH {
            self.errors = 0;
            self.kicks = 0;
            self.suspects = 0;
        }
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
/// than [`MAX_RECORDS`] per run; one with a consequence (`must`) always. Method changes and locks
/// have events of their own.
#[derive(Debug, Default)]
pub struct RecordGate {
    last: Option<(&'static str, Outcome)>,
    same: u32,
    written: u32,
}

pub const MAX_RECORDS: u32 = 24;
const FIRST_RECORDS: u32 = 3;

impl RecordGate {
    pub fn wants(&mut self, stage: &'static str, outcome: Outcome, must: bool) -> bool {
        let key = Some((stage, outcome));
        let changed = self.last != key;
        self.last = key;
        self.same = if changed { 0 } else { self.same + 1 };
        let write = must
            || (self.written < MAX_RECORDS
                && (changed || self.written < FIRST_RECORDS || self.same % 10 == 0));
        self.written += write as u32;
        write
    }
}

/// Screens found with holes while the curtain is up (`curtain::shown_count`). A capture run is rebuilt often
/// (refresh, codec, a new viewer); the next one must not start the trial over.
#[derive(Debug, Default)]
pub struct LockMemory {
    ghost_id: u32,
    screens: Vec<String>,
}

impl LockMemory {
    pub const fn new() -> Self {
        Self {
            ghost_id: 0,
            screens: Vec::new(),
        }
    }

    pub fn remember(&mut self, ghost_id: u32, screen: &str) {
        if self.ghost_id != ghost_id {
            self.ghost_id = ghost_id;
            self.screens.clear();
        }
        if !self.holds(ghost_id, screen) {
            self.screens.push(screen.to_owned());
        }
    }

    pub fn holds(&self, ghost_id: u32, screen: &str) -> bool {
        self.ghost_id == ghost_id && self.screens.iter().any(|s| s == screen)
    }
}

#[cfg(test)]
mod tests;
