//! Sense Remote (S23): moves a ghost mode run between its GDI and DXGI sources as [`Machine`]
//! says. The sources are behind [`Sources`], so the moves are tested with fakes.
//!
//! What must hold: no candidate frame goes out unproven; the newest picture always goes out, also
//! when the screen stops changing right at a move; a failure or a hole gives a GDI frame.

use super::*;
use hbb_common::log;
use scrap::{Frame, PixelBuffer, Pixfmt, TraitPixelBuffer};
use serde_json::json;
use std::{
    io::{self, ErrorKind::WouldBlock},
    sync::mpsc::{Receiver, TryRecvError},
};

/// How long a candidate may wait for an image: a new one, then before and after the GDI copy.
const WAIT_NEW: Duration = Duration::from_millis(100);
const WAIT_BEFORE: Duration = Duration::from_millis(5);
const WAIT_AFTER: Duration = Duration::from_millis(16);
/// An audit whose GDI copy takes longer is given up.
const AUDIT_TIMEOUT: Duration = Duration::from_secs(10);
/// After a picture that went dark was checked and right (a video cut to black), the next ones go
/// out at once and are audited instead of held back. Doubles each time, so a video cut often
/// does not stutter.
const DARK_QUIET: Duration = Duration::from_secs(5);
const DARK_QUIET_MAX: Duration = Duration::from_secs(60);

/// The steps compared, as the records name them.
const CANDIDATE: &str = "aday";
const AUDIT: &str = "denetim";
const DARK: &str = "kararma";

#[cfg(not(test))]
fn with_locks<R>(f: impl FnOnce(&mut LockMemory) -> R) -> R {
    static LOCKS: std::sync::Mutex<LockMemory> = std::sync::Mutex::new(LockMemory::new());
    f(&mut LOCKS.lock().unwrap_or_else(|e| e.into_inner()))
}

/// Tests run side by side: each thread has its own.
#[cfg(test)]
fn with_locks<R>(f: impl FnOnce(&mut LockMemory) -> R) -> R {
    thread_local! {
        static LOCKS: std::cell::RefCell<LockMemory> =
            const { std::cell::RefCell::new(LockMemory::new()) };
    }
    LOCKS.with(|l| f(&mut l.borrow_mut()))
}

/// Whether DXGI was found with holes on this screen since the curtain came up.
pub(super) fn locked_before(screen: &Screen) -> bool {
    with_locks(|l| l.holds(screen.ghost_id, &screen.key()))
}

/// `ghost/capture_lock`: this run stays on GDI, and why.
pub(super) fn record_lock(idx: usize, why: &str) {
    log::info!("Sense ghost mode: display {idx} stays on gdi ({why})");
    crate::sense::diag::event("ghost", "capture_lock", json!({ "ekran": idx, "neden": why }));
}

/// The screen a run captures.
#[derive(Debug, Clone)]
pub(super) struct Screen {
    pub idx: usize,
    pub name: String,
    pub width: usize,
    pub height: usize,
    /// Which ghost mode this is (`curtain::shown_count`).
    pub ghost_id: u32,
}

impl Screen {
    /// With the size: a device name can move to another screen when one is unplugged.
    fn key(&self) -> String {
        format!("{} {}x{}", self.name, self.width, self.height)
    }
}

pub(super) trait Sources {
    /// One GDI frame (BGRA, tightly packed).
    fn gdi(&mut self, out: &mut Vec<u8>) -> Result<(), String>;
    /// Sets a duplication up; there is none before.
    fn open(&mut self) -> Result<(), String>;
    fn close(&mut self);
    /// The next image of the duplication; `WouldBlock` = nothing new.
    fn dxgi<'a>(&'a mut self, wait: Duration) -> io::Result<Frame<'a>>;
    /// The DXGI capturer went to GDI by itself.
    fn fell_to_gdi(&self) -> bool;
    /// True once after the duplication was set up again inside the capturer.
    fn take_rebuilt(&mut self) -> bool;
    /// Starts a GDI sample on another thread (`None` in the channel = failed).
    fn start_audit(&mut self) -> Option<Receiver<Option<Vec<u8>>>>;
    /// Asks every window to paint again.
    fn repaint(&mut self);
}

/// A GDI sample under way, and what DXGI showed since it began.
struct Audit {
    rx: Receiver<Option<Vec<u8>>>,
    started: Instant,
    /// The sample once it came (inner `None` = failed) and how long it took.
    got: Option<(Option<Vec<u8>>, u64)>,
    seen: Vec<u8>,
    /// The picture went dark meanwhile: one more audit after this one.
    again: Darkened,
}

pub(super) struct Mover<S: Sources> {
    screen: Screen,
    sources: S,
    machine: Machine,
    gate: RecordGate,
    /// The method told outside: DXGI from its first frame on.
    on_dxgi: bool,
    /// A duplication is set up (candidate or in use).
    open: bool,
    /// DXGI is to give the frames but its newest image was consumed by a comparison: GDI frames go
    /// on until it gives one, or a screen that stopped changing would stay on an old picture.
    handover: bool,
    /// A picture that went dark was held back: compare before anything else goes out.
    check: bool,
    quiet_until: Instant,
    quiet: Duration,
    /// Where the last comparisons found holes.
    holes: HoleTrack,
    /// The last GDI copy failed while DXGI gives the frames: one is let pass.
    gdi_failed: bool,
    gdi_buffer: Vec<u8>,
    /// The last GDI frame given out (an equal one is not sent again).
    saved: Vec<u8>,
    /// The copy of the first DXGI frame of a handover.
    first: Vec<u8>,
    /// Grid sample of the newest DXGI image, and the buffer for the next.
    last: Vec<u8>,
    next: Vec<u8>,
    dxgi_error: Option<String>,
    audit: Option<Audit>,
}

fn sample_frame(frame: &Frame, out: &mut Vec<u8>) -> bool {
    match frame {
        Frame::PixelBuffer(f) => sample_32bpp(
            f.data(),
            f.width(),
            f.height(),
            f.stride().first().copied().unwrap_or(0),
            out,
        ),
        _ => {
            out.clear();
            false
        }
    }
}

impl<S: Sources> Mover<S> {
    pub fn new(screen: Screen, sources: S, now: Instant) -> Self {
        Self {
            screen,
            sources,
            machine: Machine::new(now),
            gate: RecordGate::default(),
            on_dxgi: false,
            open: false,
            handover: false,
            check: false,
            quiet_until: now,
            quiet: DARK_QUIET,
            holes: HoleTrack::default(),
            gdi_failed: false,
            gdi_buffer: Vec::new(),
            saved: Vec::new(),
            first: Vec::new(),
            last: Vec::new(),
            next: Vec::new(),
            dxgi_error: None,
            audit: None,
        }
    }

    pub fn is_dxgi(&self) -> bool {
        self.on_dxgi
    }

    /// GDI for the rest of the run (asked from outside).
    pub fn set_gdi(&mut self) {
        self.machine.lock();
        self.close();
        self.to_gdi("istek");
        record_lock(self.screen.idx, "istek");
    }

    pub fn frame<'a>(&'a mut self, now: Instant, wait: Duration) -> io::Result<Frame<'a>> {
        if self.machine.is_dxgi() {
            self.supervise(now);
        }
        if !self.machine.is_dxgi() {
            return self.gdi_frame(now);
        }
        if self.check {
            return self.checked_frame(now);
        }
        if self.handover {
            return self.handover_frame(now);
        }
        self.dxgi_frame(now, wait)
    }

    // --- GDI, with a candidate next to it -----------------------------------------------------

    fn gdi_frame<'a>(&'a mut self, now: Instant) -> io::Result<Frame<'a>> {
        if !self.machine.probe_due(now) {
            self.copy_gdi()?;
            return self.give_gdi();
        }
        let begin = Instant::now();
        let before = self.look(WAIT_BEFORE);
        let seen = self.last.clone();
        let spent = begin.elapsed();
        self.copy_gdi()?;
        self.finish_probe(now, before, seen, spent);
        self.give_gdi()
    }

    /// On DXGI (a check, a handover) one failed copy is tried again on the next call: an error
    /// makes the loop ask for GDI for good. On GDI an error ends the run, as before.
    fn copy_gdi(&mut self) -> io::Result<()> {
        let copied = self.sources.gdi(&mut self.gdi_buffer);
        let failed_before = std::mem::replace(&mut self.gdi_failed, copied.is_err());
        copied.map_err(|e| {
            if self.on_dxgi && !failed_before {
                WouldBlock.into()
            } else {
                io::Error::new(io::ErrorKind::Other, e)
            }
        })
    }

    fn give_gdi<'a>(&'a mut self) -> io::Result<Frame<'a>> {
        scrap::would_block_if_equal(&mut self.saved, &self.gdi_buffer)?;
        Ok(self.bgra(&self.gdi_buffer))
    }

    fn bgra<'a>(&self, data: &'a [u8]) -> Frame<'a> {
        Frame::PixelBuffer(PixelBuffer::new(
            data,
            Pixfmt::BGRA,
            self.screen.width,
            self.screen.height,
        ))
    }

    /// Brings `last` up to the duplication's newest image, setting one up when there is none. No
    /// new image means nothing changed: `last` still holds. True: the duplication was set up again
    /// on the way, what was seen before does not count.
    fn look(&mut self, mut wait: Duration) -> Result<bool, String> {
        if !self.open {
            self.last.clear();
            self.sources.open()?;
            self.open = true;
            wait = WAIT_NEW;
        }
        let looked = match self.sources.dxgi(wait) {
            Ok(frame) if sample_frame(&frame, &mut self.last) => Ok(()),
            Ok(_) => Err("kare okunamadi".to_owned()),
            Err(e) if e.kind() == WouldBlock => Ok(()),
            Err(e) => Err(e.to_string()),
        };
        // `scrap` goes to GDI by itself when the HDR conversion fails: that is no DXGI picture.
        if self.sources.fell_to_gdi() {
            return Err("cogaltma gdi oldu".into());
        }
        looked?;
        let rebuilt = self.sources.take_rebuilt();
        if rebuilt {
            self.last.clear();
            self.holes.reset();
        }
        Ok(rebuilt)
    }

    /// The GDI frame in the buffer against `seen` and a DXGI look after it.
    fn compare(&mut self, before: Result<bool, String>, mut seen: Vec<u8>) -> Compared {
        let after = match before {
            Ok(false) => self.look(WAIT_AFTER),
            other => other,
        };
        match after {
            Err(e) => return Compared::Failed(e),
            Ok(true) => return Compared::Rebuilt,
            Ok(false) => {}
        }
        merge_max(&mut seen, &self.last);
        let (w, h) = (self.screen.width, self.screen.height);
        let mut gdi = Vec::new();
        if !sample_32bpp(&self.gdi_buffer, w, h, w * 4, &mut gdi) {
            return Compared::Failed("gdi karesi okunamadi".into());
        }
        let judged = judge(&gdi, &seen);
        let same_place = self.holes.note(judged.outcome, &gdi, &seen);
        Compared::Judged(judged, same_place)
    }

    fn finish_probe(&mut self, now: Instant, before: Result<bool, String>, seen: Vec<u8>, spent: Duration) {
        let begin = Instant::now();
        let (judged, same_place, error) = match self.compare(before, seen) {
            Compared::Rebuilt => {
                self.machine.reprobe(now);
                return;
            }
            Compared::Judged(j, same_place) => (j, same_place, None),
            Compared::Failed(e) => (Judged::without_picture(Outcome::Error), 0, Some(e)),
        };
        let ms = (spent + begin.elapsed()).as_millis() as u64;
        let action = self.machine.on_probe(judged.outcome, same_place, now);
        self.record(CANDIDATE, judged, ms, error, action);
        if judged.outcome == Outcome::Error {
            self.close();
        }
        match action {
            Action::Kick => self.sources.repaint(),
            Action::ToDxgi => self.handover = true,
            Action::Lock => self.locked(judged.outcome),
            Action::Stay | Action::ToGdi | Action::Suspect => {}
        }
    }

    // --- DXGI ---------------------------------------------------------------------------------

    /// Once per call on DXGI: a failure or a hole found goes back to GDI, a due audit starts.
    fn supervise(&mut self, now: Instant) {
        if self.sources.fell_to_gdi() {
            self.dxgi_error
                .get_or_insert_with(|| "cogaltma gdi oldu".into());
        }
        if let Some(error) = self.dxgi_error.take() {
            log::warn!("Sense ghost mode: display {} dxgi failed: {error}", self.screen.idx);
            let action = self.machine.on_dxgi_error(now);
            self.close();
            self.to_gdi("hata");
            if action == Action::Lock {
                self.locked(Outcome::Error);
            }
            return;
        }
        if self.sources.take_rebuilt() {
            // Its images are not proven: GDI until they are.
            self.last.clear();
            self.holes.reset();
            self.machine.reprobe(now);
            self.to_gdi("yeniden_kuruldu");
            return;
        }
        if self.check || self.handover {
            return; // GDI frames go out for now
        }
        let Some(audit) = self.audit.as_mut() else {
            if self.machine.audit_due(now) {
                self.start_audit(now);
            }
            return;
        };
        if audit.got.is_none() {
            let got = match audit.rx.try_recv() {
                Ok(sample) => Some(sample),
                Err(TryRecvError::Disconnected) => Some(None),
                Err(TryRecvError::Empty) => {
                    (now.saturating_duration_since(audit.started) > AUDIT_TIMEOUT).then_some(None)
                }
            };
            // Judged on the next call: the DXGI image of the same moment may still be on its way.
            let ms = now.saturating_duration_since(audit.started).as_millis() as u64;
            audit.got = got.map(|g| (g, ms));
            return;
        }
        let Some(audit) = self.audit.take() else {
            return;
        };
        let (gdi, ms) = audit.got.unwrap_or_default();
        let judged = match gdi {
            Some(gdi) => {
                let judged = judge(&gdi, &audit.seen);
                self.holes.note(judged.outcome, &gdi, &audit.seen);
                judged
            }
            None => Judged::without_picture(Outcome::Error),
        };
        self.on_audited(now, AUDIT, judged, ms);
        self.machine.audit_ended(now);
        self.machine.audit_for(audit.again, now);
    }

    fn start_audit(&mut self, now: Instant) {
        match self.sources.start_audit() {
            Some(rx) => {
                self.audit = Some(Audit {
                    rx,
                    started: now,
                    got: None,
                    seen: self.last.clone(),
                    again: Darkened::No,
                })
            }
            None => {
                self.machine.on_audit(Outcome::Error, now);
                self.machine.audit_ended(now);
                self.machine.audit_for(Darkened::Some, now);
            }
        }
    }

    fn on_audited(&mut self, now: Instant, stage: &'static str, judged: Judged, ms: u64) {
        let action = self.machine.on_audit(judged.outcome, now);
        self.record(stage, judged, ms, None, action);
        if action == Action::Suspect {
            // The duplication stays: it is compared with later GDI frames.
            self.to_gdi("delik");
        }
    }

    fn dxgi_frame<'a>(&'a mut self, now: Instant, wait: Duration) -> io::Result<Frame<'a>> {
        if !self.first.is_empty() {
            self.first = Vec::new();
        }
        match self.sources.dxgi(wait) {
            Ok(frame) => {
                if sample_frame(&frame, &mut self.next) {
                    let dark = darkened(&self.last, &self.next);
                    std::mem::swap(&mut self.last, &mut self.next);
                    if dark == Darkened::Most && now >= self.quiet_until {
                        // The check compares by itself; an audit under way would miss the images
                        // used up by it.
                        self.check = true;
                        self.audit = None;
                        return Err(WouldBlock.into());
                    }
                    if let Some(audit) = self.audit.as_mut() {
                        merge_max(&mut audit.seen, &self.last);
                        audit.again = audit.again.max(dark);
                    } else {
                        self.machine.audit_for(dark, now);
                    }
                }
                Ok(frame)
            }
            Err(e) => {
                // `supervise` acts on the next call, which gives a GDI frame: the loop would
                // rebuild the run (and the encoder) on an error.
                if e.kind() != WouldBlock {
                    self.dxgi_error = Some(e.to_string());
                }
                Err(WouldBlock.into())
            }
        }
    }

    /// The held back dark picture against GDI, whose frame goes out in its place.
    fn checked_frame<'a>(&'a mut self, now: Instant) -> io::Result<Frame<'a>> {
        let begin = Instant::now();
        let seen = self.last.clone();
        self.copy_gdi()?;
        self.check = false;
        // GDI frames start over: the Controller has seen DXGI ones since the last.
        self.saved.clear();
        match self.compare(Ok(false), seen) {
            Compared::Rebuilt => {
                self.machine.reprobe(now);
                self.to_gdi("yeniden_kuruldu");
            }
            Compared::Failed(e) => {
                self.dxgi_error = Some(e);
                self.handover = true;
            }
            Compared::Judged(j, _) => {
                self.on_audited(now, DARK, j, begin.elapsed().as_millis() as u64);
                if self.machine.is_dxgi() {
                    self.quiet_until = now + self.quiet;
                    self.quiet = (self.quiet * 2).min(DARK_QUIET_MAX);
                    self.machine.audit_for(Darkened::Some, now);
                    self.handover = true;
                }
            }
        }
        self.give_gdi()
    }

    fn handover_frame<'a>(&'a mut self, now: Instant) -> io::Result<Frame<'a>> {
        let mut got = None;
        match self.sources.dxgi(Duration::ZERO) {
            Ok(frame) => {
                if sample_frame(&frame, &mut self.next) {
                    let dark = darkened(&self.last, &self.next);
                    std::mem::swap(&mut self.last, &mut self.next);
                    if dark == Darkened::Most && now >= self.quiet_until {
                        self.check = true;
                    } else if let Frame::PixelBuffer(f) = &frame {
                        self.first.clear();
                        self.first.extend_from_slice(f.data());
                        got = Some(dark);
                    }
                }
            }
            Err(e) if e.kind() == WouldBlock => {}
            Err(e) => self.dxgi_error = Some(e.to_string()),
        }
        if let Some(dark) = got {
            self.handover = false;
            if !self.on_dxgi {
                self.on_dxgi = true;
                self.machine.begin_dxgi(now);
                self.record_method("gdi", "dxgi", "temiz");
            }
            // This frame goes out unchecked too when it went dark.
            self.machine.audit_for(dark, now);
            return Ok(self.bgra(&self.first));
        }
        self.copy_gdi()?;
        self.give_gdi()
    }

    // --- moves and records --------------------------------------------------------------------

    fn close(&mut self) {
        self.sources.close();
        self.open = false;
        self.last.clear();
        self.holes.reset();
    }

    /// The frames come from GDI from this call on. The next one must go out even if the screen
    /// looks as it did before DXGI: the Controller may be showing a bad picture.
    fn to_gdi(&mut self, why: &str) {
        self.audit = None;
        self.check = false;
        self.handover = false;
        self.saved.clear();
        if self.on_dxgi {
            self.on_dxgi = false;
            self.record_method("dxgi", "gdi", why);
        }
    }

    /// GDI for the rest of the run; after a hole (seen in the same place again and again) also for
    /// the next runs of this ghost mode.
    fn locked(&mut self, outcome: Outcome) {
        self.close();
        if outcome == Outcome::Hole {
            with_locks(|l| l.remember(self.screen.ghost_id, &self.screen.key()));
        }
        record_lock(self.screen.idx, outcome.name());
    }

    fn record(&mut self, stage: &'static str, j: Judged, ms: u64, error: Option<String>, action: Action) {
        let must = matches!(action, Action::Lock | Action::Suspect);
        if !self.gate.wants(stage, j.outcome, must) {
            return;
        }
        log::info!(
            "Sense ghost probe: display {} {stage} {} (holes {} % of {} points, largest {}, not judged {} %) {ms} ms {}",
            self.screen.idx,
            j.outcome.name(),
            j.hole_percent(),
            j.seen,
            j.cluster,
            j.unseen_percent(),
            error.as_deref().unwrap_or_default()
        );
        crate::sense::diag::event(
            "ghost",
            "capture_probe",
            json!({
                "ekran": self.screen.idx,
                "asama": stage,
                "sonuc": j.outcome.name(),
                "goruntu_yok": j.outcome == Outcome::NoImage,
                "delik_yuzde": j.hole_percent(),
                "delik_nokta": j.holes,
                "delik_kume": j.cluster,
                "gorulen_nokta": j.seen,
                "gorulmeyen_yuzde": j.unseen_percent(),
                "nokta": POINTS,
                "yeniden_cizim": self.machine.kicks(),
                "sure_ms": ms,
                "hata": error,
            }),
        );
    }

    fn record_method(&self, from: &str, to: &str, why: &str) {
        log::info!("Sense ghost mode: display {} capture {from} -> {to} ({why})", self.screen.idx);
        crate::sense::diag::event(
            "ghost",
            "capture_method",
            json!({ "ekran": self.screen.idx, "eski": from, "yeni": to, "neden": why }),
        );
        crate::sense::diag::kinds::video_capture(
            to,
            self.screen.idx,
            self.screen.width,
            self.screen.height,
        );
    }
}

enum Compared {
    /// The verdict, and how often in a row a hole was in the same place.
    Judged(Judged, u8),
    /// The duplication was set up again meanwhile: nothing to compare.
    Rebuilt,
    Failed(String),
}

#[cfg(test)]
#[path = "capturer_tests.rs"]
mod tests;
