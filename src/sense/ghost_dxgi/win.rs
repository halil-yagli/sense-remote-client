//! Sense Remote (S23): the capturer of a ghost mode run (Windows). GDI frames, a DXGI candidate
//! probed next to them, and DXGI frames with GDI audits once [`Machine`] says so. DXGI is only
//! touched on the capture thread; an audit's GDI copy (~140 ms on 4K) runs on its own thread.
//! Only grid samples are compared; a candidate's frame never leaves this file unproven.

use super::*;
use hbb_common::log;
use scrap::{dxgi::CapturerGDI, Capturer, Display, Frame, PixelBuffer, TraitCapturer, TraitPixelBuffer};
use serde_json::json;
use std::{
    io::{self, ErrorKind::WouldBlock},
    sync::{
        atomic::{AtomicBool, Ordering},
        mpsc::{channel, Receiver, TryRecvError},
        Arc,
    },
};

/// How long a candidate may wait for an image: a new one, then before and after the GDI copy.
const WAIT_NEW: Duration = Duration::from_millis(100);
const WAIT_BEFORE: Duration = Duration::from_millis(5);
const WAIT_AFTER: Duration = Duration::from_millis(16);
/// An audit whose GDI copy takes longer is given up.
const AUDIT_TIMEOUT: Duration = Duration::from_secs(10);

/// The screen this run captures.
struct Screen {
    idx: usize,
    name: String,
    width: usize,
    height: usize,
}

impl Screen {
    fn gdi(&self) -> Result<CapturerGDI, String> {
        // `CreateDCW` reads up to the terminating zero.
        let name: Vec<u16> = self.name.encode_utf16().chain(std::iter::once(0)).collect();
        CapturerGDI::new(&name, self.width as _, self.height as _).map_err(|e| e.to_string())
    }

    /// A new duplication. Windows allows one per process and output, so no other may be alive.
    fn duplicate(&self) -> Result<Capturer, String> {
        let display = Display::all()
            .map_err(|e| e.to_string())?
            .into_iter()
            .find(|d| d.name() == self.name && d.width() == self.width && d.height() == self.height)
            .ok_or("ekran bulunamadi")?;
        let c = Capturer::new(display).map_err(|e| e.to_string())?;
        if c.is_gdi() {
            return Err("cogaltma kurulamadi".into());
        }
        Ok(c)
    }
}

/// A GDI copy under way on its own thread, and what DXGI showed since it began.
struct Audit {
    rx: Receiver<Option<Vec<u8>>>,
    started: Instant,
    /// The GDI sample once it came (inner `None` = failed) and how long it took.
    got: Option<(Option<Vec<u8>>, u64)>,
    seen: Vec<u8>,
}

pub struct GhostCapturer {
    screen: Screen,
    machine: Machine,
    gate: RecordGate,
    gdi: CapturerGDI,
    gdi_buffer: Vec<u8>,
    /// The last GDI frame given out (an equal one is not sent again).
    saved: Vec<u8>,
    /// The candidate, then the source of the frames.
    dxgi: Option<Capturer>,
    /// Grid sample of the newest DXGI image.
    last: Vec<u8>,
    dxgi_error: Option<String>,
    audit: Option<Audit>,
    /// An audit thread is still running (one stuck in GDI is not joined by others).
    audit_busy: Arc<AtomicBool>,
}

/// Puts [`GhostCapturer`] in place of a ghost mode run's capturer, which is on GDI already. True
/// when done; otherwise the run stays as it was (plain GDI).
pub fn attach(
    capturer: &mut Box<dyn TraitCapturer>,
    idx: usize,
    origin: (i32, i32),
    width: usize,
    height: usize,
) -> bool {
    let Some(display) = Display::all().ok().and_then(|v| v.into_iter().nth(idx)) else {
        return false;
    };
    if display.origin() != origin || display.width() != width || display.height() != height {
        return false;
    }
    let screen = Screen {
        idx,
        name: display.name(),
        width,
        height,
    };
    let gdi = match screen.gdi() {
        Ok(gdi) => gdi,
        Err(e) => {
            log::warn!("Sense ghost mode: no dxgi probes, gdi set up again failed: {e}");
            return false;
        }
    };
    // The old capturer goes here, and with it its unused duplication of this output.
    *capturer = Box::new(GhostCapturer {
        screen,
        machine: Machine::new(Instant::now()),
        gate: RecordGate::default(),
        gdi,
        gdi_buffer: Vec::new(),
        saved: Vec::new(),
        dxgi: None,
        last: Vec::new(),
        dxgi_error: None,
        audit: None,
        audit_busy: Arc::new(AtomicBool::new(false)),
    });
    true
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

/// D2: every window is asked to paint again, which fills a duplication image that only has the
/// parts changed since it was set up. Opens nothing.
fn repaint_everything() {
    use winapi::um::winuser::{
        RedrawWindow, RDW_ALLCHILDREN, RDW_ERASE, RDW_FRAME, RDW_INVALIDATE,
    };
    // SAFETY: null window, rectangle and region mean the whole desktop.
    unsafe {
        RedrawWindow(
            std::ptr::null_mut(),
            std::ptr::null(),
            std::ptr::null_mut(),
            RDW_INVALIDATE | RDW_ERASE | RDW_FRAME | RDW_ALLCHILDREN,
        );
    }
}

impl GhostCapturer {
    /// Brings `last` up to the candidate's newest image, setting the candidate up when there is
    /// none. No new image means nothing changed: `last` still holds.
    fn look(&mut self, wait: Duration) -> Result<(), String> {
        let mut wait = wait;
        if self.dxgi.is_none() {
            self.last.clear();
            self.dxgi = Some(self.screen.duplicate()?);
            wait = WAIT_NEW;
        }
        let Some(c) = self.dxgi.as_mut() else {
            return Err("cogaltma yok".into());
        };
        // `scrap` goes to GDI by itself when the HDR conversion fails: that is no DXGI picture.
        if c.is_gdi() {
            return Err("cogaltma gdi oldu".into());
        }
        match c.frame(wait) {
            Ok(frame) => {
                if sample_frame(&frame, &mut self.last) {
                    Ok(())
                } else {
                    Err("kare okunamadi".into())
                }
            }
            Err(e) if e.kind() == WouldBlock => Ok(()),
            Err(e) => Err(e.to_string()),
        }
    }

    /// Compares the GDI frame just taken with the candidate's images before and after it.
    fn finish_probe(&mut self, before: Result<(), String>, mut spent: Duration) {
        let mut seen = self.last.clone();
        let begin = Instant::now();
        let looked = before.and_then(|_| self.look(WAIT_AFTER));
        merge_max(&mut seen, &self.last);
        let mut gdi = Vec::new();
        let (w, h) = (self.screen.width, self.screen.height);
        let judged = match &looked {
            Ok(()) if sample_32bpp(&self.gdi_buffer, w, h, w * 4, &mut gdi) => judge(&gdi, &seen),
            _ => Judged::without_picture(Outcome::Error),
        };
        spent += begin.elapsed();
        self.record(false, judged, spent.as_millis() as u64, looked.err());
        if judged.outcome == Outcome::Error {
            self.dxgi = None;
        }
        match self.machine.on_probe(judged.outcome, Instant::now()) {
            Action::Kick => repaint_everything(),
            Action::ToDxgi => self.method_changed("gdi", "dxgi", "temiz"),
            Action::Lock => {
                self.dxgi = None;
                log::info!(
                    "Sense ghost mode: display {} stays on gdi for this run ({})",
                    self.screen.idx,
                    judged.outcome.name()
                );
            }
            Action::Stay | Action::ToGdi => {}
        }
    }

    /// DXGI phase, once per frame: a failure or a hole found goes back to GDI, a due audit starts.
    fn supervise(&mut self, now: Instant) {
        if self.dxgi.as_ref().map_or(true, |c| c.is_gdi()) {
            self.dxgi_error.get_or_insert_with(|| "cogaltma gdi oldu".into());
        }
        if let Some(error) = self.dxgi_error.take() {
            log::warn!("Sense ghost mode: display {} dxgi failed: {error}", self.screen.idx);
            self.machine.on_dxgi_error(now);
            self.leave_dxgi("hata");
            return;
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
            audit.got = got.map(|g| (g, audit.started.elapsed().as_millis() as u64));
            return;
        }
        let Some(audit) = self.audit.take() else {
            return;
        };
        let (gdi, ms) = audit.got.unwrap_or_default();
        let judged = match gdi {
            Some(gdi) => judge(&gdi, &audit.seen),
            None => Judged::without_picture(Outcome::Error),
        };
        self.record(true, judged, ms, None);
        if self.machine.on_audit(judged.outcome, now) == Action::Lock {
            self.leave_dxgi("delik");
        }
    }

    fn start_audit(&mut self, now: Instant) {
        if self.audit_busy.swap(true, Ordering::SeqCst) {
            self.machine.on_audit(Outcome::Error, now);
            return;
        }
        let (tx, rx) = channel();
        let busy = self.audit_busy.clone();
        let screen = Screen {
            idx: self.screen.idx,
            name: self.screen.name.clone(),
            width: self.screen.width,
            height: self.screen.height,
        };
        let spawned = std::thread::Builder::new()
            .name("sense-ghost-audit".into())
            .spawn(move || {
                let mut sample = Vec::new();
                let mut data = Vec::new();
                let ok = screen
                    .gdi()
                    .map(|g| g.frame(&mut data).is_ok())
                    .unwrap_or(false)
                    && sample_32bpp(&data, screen.width, screen.height, screen.width * 4, &mut sample);
                busy.store(false, Ordering::SeqCst);
                tx.send(ok.then_some(sample)).ok();
            });
        if spawned.is_err() {
            self.audit_busy.store(false, Ordering::SeqCst);
            self.machine.on_audit(Outcome::Error, now);
            return;
        }
        self.audit = Some(Audit {
            rx,
            started: now,
            got: None,
            seen: self.last.clone(),
        });
    }

    /// Back to GDI, from this very call on.
    fn leave_dxgi(&mut self, why: &str) {
        self.dxgi = None;
        self.audit = None;
        self.last.clear();
        // The next GDI frame must go out even if the screen looks as it did before DXGI: the
        // Controller may be showing a bad picture.
        self.saved.clear();
        self.method_changed("dxgi", "gdi", why);
    }

    fn dxgi_frame<'a>(&'a mut self, wait: Duration) -> io::Result<Frame<'a>> {
        let Some(c) = self.dxgi.as_mut() else {
            return Err(WouldBlock.into());
        };
        match c.frame(wait) {
            Ok(frame) => {
                if sample_frame(&frame, &mut self.last) {
                    if let Some(audit) = self.audit.as_mut() {
                        merge_max(&mut audit.seen, &self.last);
                    }
                }
                Ok(frame)
            }
            Err(e) => {
                // Handled by `supervise` on the next call: GDI goes on, the run is not rebuilt.
                if e.kind() != WouldBlock {
                    self.dxgi_error = Some(e.to_string());
                }
                Err(WouldBlock.into())
            }
        }
    }

    fn gdi_frame<'a>(&'a mut self, now: Instant) -> io::Result<Frame<'a>> {
        let before = self.machine.probe_due(now).then(|| {
            let looked = self.look(WAIT_BEFORE);
            (looked, now.elapsed())
        });
        self.gdi
            .frame(&mut self.gdi_buffer)
            .map_err(|e| io::Error::new(io::ErrorKind::Other, e.to_string()))?;
        if let Some((looked, spent)) = before {
            self.finish_probe(looked, spent);
        }
        scrap::would_block_if_equal(&mut self.saved, &self.gdi_buffer)?;
        Ok(Frame::PixelBuffer(PixelBuffer::with_BGRA(
            &self.gdi_buffer,
            self.screen.width,
            self.screen.height,
        )))
    }

    fn record(&mut self, audit: bool, j: Judged, ms: u64, error: Option<String>) {
        if !self.gate.wants(audit, j.outcome) {
            return;
        }
        log::info!(
            "Sense ghost probe: display {} {} {} ({} % of {} bright points, {} blocks) {ms} ms {}",
            self.screen.idx,
            if audit { "audit" } else { "candidate" },
            j.outcome.name(),
            j.hole_percent(),
            j.bright,
            j.hole_blocks,
            error.as_deref().unwrap_or_default()
        );
        crate::sense::diag::event(
            "ghost",
            "capture_probe",
            json!({
                "ekran": self.screen.idx,
                // Before the switch, or an audit while DXGI gives the frames.
                "asama": if audit { "denetim" } else { "aday" },
                "sonuc": j.outcome.name(),
                "goruntu_yok": j.outcome == Outcome::NoImage,
                "delik_yuzde": j.hole_percent(),
                "delik_nokta": j.holes,
                "delik_blok": j.hole_blocks,
                "parlak_nokta": j.bright,
                "nokta": POINTS,
                "yeniden_cizim": self.machine.kicks(),
                "sure_ms": ms,
                "hata": error,
            }),
        );
    }

    fn method_changed(&self, from: &str, to: &str, why: &str) {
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

impl TraitCapturer for GhostCapturer {
    fn frame<'a>(&'a mut self, timeout: Duration) -> io::Result<Frame<'a>> {
        let now = Instant::now();
        if self.machine.is_dxgi() {
            self.supervise(now);
        }
        if self.machine.is_dxgi() {
            return self.dxgi_frame(timeout);
        }
        self.gdi_frame(now)
    }

    fn is_gdi(&self) -> bool {
        !self.machine.is_dxgi()
    }

    fn set_gdi(&mut self) -> bool {
        let was_dxgi = self.machine.is_dxgi();
        self.machine.lock();
        if was_dxgi {
            self.leave_dxgi("istek");
        }
        true
    }

    // No GPU device: the encoder cannot pick the VRAM (texture) path, whose frames could not be
    // checked. First step of S23 on purpose; see the module comment.
    #[cfg(feature = "vram")]
    fn device(&self) -> scrap::AdapterDevice {
        scrap::AdapterDevice::default()
    }

    #[cfg(feature = "vram")]
    fn set_output_texture(&mut self, _texture: bool) {}
}
