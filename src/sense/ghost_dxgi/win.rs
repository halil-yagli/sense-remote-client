//! Sense Remote (S23): the real sources of a ghost mode run (Windows). DXGI is only touched on
//! the capture thread; an audit's GDI copy (~140 ms on 4K) runs on its own thread.

use super::capturer::{locked_before, record_lock, Mover, Screen, Sources};
use super::*;
use hbb_common::log;
use scrap::{dxgi::CapturerGDI, Capturer, Display, Frame, TraitCapturer};
use std::{
    io,
    sync::{
        atomic::{AtomicBool, Ordering},
        mpsc::{channel, Receiver},
        Arc,
    },
};

fn open_gdi(screen: &Screen) -> Result<CapturerGDI, String> {
    // `CreateDCW` reads up to the terminating zero.
    let name: Vec<u16> = screen.name.encode_utf16().chain(std::iter::once(0)).collect();
    CapturerGDI::new(&name, screen.width as _, screen.height as _).map_err(|e| e.to_string())
}

struct WinSources {
    screen: Screen,
    gdi: CapturerGDI,
    dxgi: Option<Capturer>,
    /// An audit thread is still running (one stuck in GDI is not joined by others).
    audit_busy: Arc<AtomicBool>,
}

impl Sources for WinSources {
    fn gdi(&mut self, out: &mut Vec<u8>) -> Result<(), String> {
        self.gdi.frame(out).map_err(|e| e.to_string())
    }

    /// Windows allows one duplication per process and output: no other may be alive.
    fn open(&mut self) -> Result<(), String> {
        let s = &self.screen;
        let display = Display::all()
            .map_err(|e| e.to_string())?
            .into_iter()
            .find(|d| d.name() == s.name && d.width() == s.width && d.height() == s.height)
            .ok_or("ekran bulunamadi")?;
        let c = Capturer::new(display).map_err(|e| e.to_string())?;
        if c.is_gdi() {
            return Err("cogaltma kurulamadi".into());
        }
        self.dxgi = Some(c);
        Ok(())
    }

    fn close(&mut self) {
        self.dxgi = None;
    }

    fn dxgi<'a>(&'a mut self, wait: Duration) -> io::Result<Frame<'a>> {
        match self.dxgi.as_mut() {
            Some(c) if !c.is_gdi() => c.frame(wait),
            _ => Err(io::Error::new(io::ErrorKind::Other, "cogaltma yok")),
        }
    }

    fn fell_to_gdi(&self) -> bool {
        self.dxgi.as_ref().map_or(false, |c| c.is_gdi())
    }

    fn take_rebuilt(&mut self) -> bool {
        self.dxgi.as_mut().map_or(false, |c| c.sense_take_rebuilt())
    }

    fn start_audit(&mut self) -> Option<Receiver<Option<Vec<u8>>>> {
        if self.audit_busy.swap(true, Ordering::SeqCst) {
            return None;
        }
        let (tx, rx) = channel();
        let busy = self.audit_busy.clone();
        let screen = self.screen.clone();
        let spawned = std::thread::Builder::new()
            .name("sense-ghost-audit".into())
            .spawn(move || {
                let sample = audit_sample(&screen);
                busy.store(false, Ordering::SeqCst);
                tx.send(sample).ok();
            });
        if spawned.is_err() {
            self.audit_busy.store(false, Ordering::SeqCst);
            return None;
        }
        Some(rx)
    }

    /// D2: fills a duplication image that only has the parts changed since it was set up. Opens
    /// nothing.
    fn repaint(&mut self) {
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
}

/// One GDI sample on this (new) thread. A new thread starts on the desktop of the process, not on
/// the one the capture thread moved to (lock screen, UAC), and would copy the wrong picture.
fn audit_sample(screen: &Screen) -> Option<Vec<u8>> {
    use crate::platform::windows::{desktop_changed, try_change_desktop};
    if desktop_changed() && !try_change_desktop() {
        return None;
    }
    let mut data = Vec::new();
    open_gdi(screen).ok()?.frame(&mut data).ok()?;
    if desktop_changed() {
        return None; // switched during the copy
    }
    let mut sample = Vec::new();
    sample_32bpp(&data, screen.width, screen.height, screen.width * 4, &mut sample)
        .then_some(sample)
}

pub struct GhostCapturer(Mover<WinSources>);

/// Puts [`GhostCapturer`] in place of a ghost mode run's capturer, which is on GDI already. True
/// when done; otherwise the run stays as it was (plain GDI) and `ghost/capture_lock` says why.
pub fn attach(
    capturer: &mut Box<dyn TraitCapturer>,
    portable_service: bool,
    ghost_id: i32,
    idx: usize,
    origin: (i32, i32),
    (width, height): (usize, usize),
) -> bool {
    match sources(portable_service, ghost_id, idx, origin, width, height) {
        Ok((screen, sources)) => {
            // The old capturer goes here, and with it its unused duplication of this output.
            *capturer = Box::new(GhostCapturer(Mover::new(screen, sources, Instant::now())));
            true
        }
        Err(why) => {
            record_lock(idx, why);
            false
        }
    }
}

fn sources(
    portable_service: bool,
    ghost_id: i32,
    idx: usize,
    origin: (i32, i32),
    width: usize,
    height: usize,
) -> Result<(Screen, WinSources), &'static str> {
    if portable_service {
        return Err("portable_service");
    }
    let display = Display::all()
        .ok()
        .and_then(|v| v.into_iter().nth(idx))
        .ok_or("ekran_yok")?;
    if display.origin() != origin || display.width() != width || display.height() != height {
        return Err("ekran_degisti");
    }
    let screen = Screen {
        idx,
        name: display.name(),
        width,
        height,
        ghost_id,
    };
    if locked_before(ghost_id, &screen.name) {
        return Err("onceki_delik");
    }
    let gdi = open_gdi(&screen).map_err(|e| {
        log::warn!("Sense ghost mode: gdi set up again failed: {e}");
        "gdi_kurulamadi"
    })?;
    let sources = WinSources {
        screen: screen.clone(),
        gdi,
        dxgi: None,
        audit_busy: Arc::new(AtomicBool::new(false)),
    };
    Ok((screen, sources))
}

impl TraitCapturer for GhostCapturer {
    fn frame<'a>(&'a mut self, timeout: Duration) -> io::Result<Frame<'a>> {
        self.0.frame(Instant::now(), timeout)
    }

    fn is_gdi(&self) -> bool {
        !self.0.is_dxgi()
    }

    fn set_gdi(&mut self) -> bool {
        self.0.set_gdi();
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
