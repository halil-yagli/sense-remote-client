//! Sense Remote (Sürüm 14, GÖR-B2; YH O22, K-3): RustDesk's "view camera" on a Mac Host.
//!
//! RustDesk has no macOS camera (`CAMERA_NOT_SUPPORTED`). The AVFoundation module lives in the
//! app crate (`src/sense/video_call/cam_mac.*`, also used by the video call), which this crate
//! cannot call, so the app hands it in once with [`set_backend`]. Without a backend the Mac
//! behaves as before: no cameras.
//!
//! The backend lists cameras without opening them (no camera light while listing) and opens
//! one at the size listed here, so the encoder set up from `get_sync_cameras` always gets frames
//! of that size. It never asks for the macOS permission: the person grants it once at install
//! (K6); without it opening fails with a "denied" text the viewer reads as "izin yok".

use super::{Cameras, SYNC_CAMERA_DISPLAYS};
use crate::{Frame, PixelBuffer, Pixfmt, TraitCapturer};
use base::message_proto::{DisplayInfo, Resolution};
use hbb_common::{bail, ResultType};
use std::{
    io,
    sync::{Mutex, OnceLock},
    time::Duration,
};

/// A camera as the backend lists it, with the size it will be opened at.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct MacCamera {
    pub id: String,
    pub name: String,
    pub width: u32,
    pub height: u32,
}

/// One frame of exactly the size the stream was opened at.
pub struct MacFrame {
    pub data: Vec<u8>,
    pub stride: usize,
    /// Byte order: BGRA (camera as delivered) or RGBA (after scaling).
    pub bgra: bool,
}

/// An open camera; dropping it turns the camera off (no frame is delivered after that).
pub trait MacCameraStream {
    /// The newest frame; `Ok(None)` when none came within `timeout`. `Err` when the camera is
    /// gone (the text is read by the app's error classifier).
    fn next(&mut self, timeout: Duration) -> Result<Option<MacFrame>, String>;
}

pub struct MacCameraBackend {
    pub list: fn() -> Result<Vec<MacCamera>, String>,
    pub open: fn(id: &str, width: u32, height: u32) -> Result<Box<dyn MacCameraStream>, String>,
}

static BACKEND: OnceLock<MacCameraBackend> = OnceLock::new();
/// Ids of the cameras in `SYNC_CAMERA_DISPLAYS`, same order.
static IDS: Mutex<Vec<String>> = Mutex::new(Vec::new());

/// Called once by the app; later calls are ignored.
pub fn set_backend(backend: MacCameraBackend) {
    let _ = BACKEND.set(backend);
}

fn listed() -> Vec<MacCamera> {
    match BACKEND.get() {
        Some(b) => (b.list)().unwrap_or_default(),
        None => Vec::new(),
    }
}

impl Cameras {
    pub fn all_info() -> ResultType<Vec<DisplayInfo>> {
        let Some(backend) = BACKEND.get() else {
            return Ok(Vec::new());
        };
        let cameras = match (backend.list)() {
            Ok(c) => c,
            Err(e) => bail!("Query cameras error: {}", e),
        };
        let mut displays = SYNC_CAMERA_DISPLAYS.lock().unwrap();
        let mut ids = IDS.lock().unwrap();
        displays.clear();
        ids.clear();
        let mut x = 0;
        for cam in cameras {
            let (width, height) = (cam.width as i32, cam.height as i32);
            displays.push(DisplayInfo {
                x,
                y: 0,
                name: cam.name,
                width,
                height,
                online: true,
                cursor_embedded: false,
                scale: 1.0,
                original_resolution: Some(Resolution {
                    width,
                    height,
                    ..Default::default()
                })
                .into(),
                ..Default::default()
            });
            ids.push(cam.id);
            x += width;
        }
        Ok(displays.clone())
    }

    pub fn exists(index: usize) -> bool {
        index < listed().len()
    }

    pub fn get_camera_resolution(index: usize) -> ResultType<Resolution> {
        match listed().get(index) {
            Some(c) => Ok(Resolution {
                width: c.width as i32,
                height: c.height as i32,
                ..Default::default()
            }),
            None => bail!("No camera found"),
        }
    }

    pub fn get_sync_cameras() -> Vec<DisplayInfo> {
        SYNC_CAMERA_DISPLAYS.lock().unwrap().clone()
    }

    pub fn get_capturer(current: usize) -> ResultType<Box<dyn TraitCapturer>> {
        let Some(backend) = BACKEND.get() else {
            bail!("No camera found");
        };
        let (id, width, height) = {
            let displays = SYNC_CAMERA_DISPLAYS.lock().unwrap();
            let ids = IDS.lock().unwrap();
            match (displays.get(current), ids.get(current)) {
                (Some(d), Some(id)) => (id.clone(), d.width.max(0) as u32, d.height.max(0) as u32),
                _ => bail!("No camera found"),
            }
        };
        let stream = match (backend.open)(&id, width, height) {
            Ok(s) => s,
            Err(e) => bail!("Camera open error: {}", e),
        };
        Ok(Box::new(CameraCapturer {
            stream,
            width: width as usize,
            height: height as usize,
            data: Vec::new(),
            stride: 0,
            bgra: true,
            last_data: Vec::new(),
        }))
    }
}

pub struct CameraCapturer {
    stream: Box<dyn MacCameraStream>,
    width: usize,
    height: usize,
    data: Vec<u8>,
    stride: usize,
    bgra: bool,
    last_data: Vec<u8>, // for faster compare and copy
}

/// The capture loop paces itself; a short wait only catches a frame that is about to arrive.
const FRAME_WAIT: Duration = Duration::from_millis(20);

impl TraitCapturer for CameraCapturer {
    fn frame<'a>(&'a mut self, timeout: Duration) -> io::Result<Frame<'a>> {
        match self.stream.next(timeout.min(FRAME_WAIT)) {
            Ok(Some(f)) => {
                if f.stride < self.width * 4 || f.data.len() < f.stride * self.height {
                    return Err(io::ErrorKind::WouldBlock.into());
                }
                self.data = f.data;
                self.stride = f.stride;
                self.bgra = f.bgra;
                crate::would_block_if_equal(&mut self.last_data, &self.data)?;
                let pixfmt = if self.bgra { Pixfmt::BGRA } else { Pixfmt::RGBA };
                Ok(Frame::PixelBuffer(PixelBuffer::with_stride(
                    &self.data,
                    pixfmt,
                    self.width,
                    self.height,
                    self.stride,
                )))
            }
            Ok(None) => Err(io::ErrorKind::WouldBlock.into()),
            Err(e) => Err(io::Error::new(io::ErrorKind::Other, e)),
        }
    }

    #[cfg(feature = "vram")]
    fn device(&self) -> crate::AdapterDevice {
        crate::AdapterDevice::default()
    }

    #[cfg(feature = "vram")]
    fn set_output_texture(&mut self, _texture: bool) {}
}
