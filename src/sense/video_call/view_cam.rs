//! Sense Remote (Sürüm 14, GÖR-B2; YH O22, K-3, G-F3): "Kamerayı görüntüle" on a Mac Host.
//!
//! RustDesk's "view camera" has no macOS source. This module hands RustDesk's camera code
//! (`scrap::camera::mac`) our AVFoundation module (`cam_mac`, the video call's camera), so a Mac
//! Host offers its cameras like a Windows Host does. Everything else is RustDesk's view-camera
//! path (its own connection, video service, encoder), unchanged.
//!
//! Rules kept from the video call (PR #182, `inceleme/2026-12-07_gorb-incelemesi.md`):
//! - the panel's camera permission must be an explicit "Y" before the connection is accepted
//!   (`Connection::sense_cam_allowed`, also on Windows);
//! - each open camera has its own live flag (`live` of the AVFoundation delegate, set at start,
//!   cleared before the session stops; `SenseCamMacStop` waits for a running callback), and
//!   frames are only pulled by the capture loop, so nothing reaches the viewer after close;
//! - a close while the camera is opening is honoured: the capture loop checks the service right
//!   after opening and drops the camera without sending a frame.
//! It never asks for the macOS camera permission (the `--server` process has nobody to ask; the
//! person grants it at install, K6). Never asked reads as "izin yok" at the viewer.
//!
//! The pure parts (size, error text, frame fitting, stall) are here for every platform so the
//! Linux test job checks them.

use super::capture::{scale_to_rgba, CamError, PixelOrder, Raw, FIRST_FRAME_TIMEOUT};
use std::time::Duration;

/// Frame rate asked of the camera (AVFoundation runs the camera at its own rate; RustDesk's
/// capture loop paces).
#[cfg_attr(not(target_os = "macos"), allow(dead_code))]
const VIEW_FPS: u32 = 30;

/// The size a camera is opened at for "Kamerayı görüntüle": 1280×720 when it can deliver 720p
/// (the AVFoundation preset `cam_mac.mm` picks then), else 640×480 (its fallback preset). The
/// encoder is set up with this size before the camera opens, so frames are fitted to it.
pub fn view_size(max_height: Option<u32>) -> (u32, u32) {
    match max_height {
        Some(h) if h >= 720 => (1280, 720),
        _ => (640, 480),
    }
}

/// The error text RustDesk's view-camera path carries (`anyhow` / `io::Error`), written so
/// `classify_error` (via `link::note_view_camera_error`) reads the same kind back.
pub fn error_text(e: &CamError) -> String {
    match e {
        CamError::Denied => "camera permission denied".to_owned(),
        CamError::Busy => "camera busy: in use by another app".to_owned(),
        CamError::None => "no camera found".to_owned(),
        CamError::Open(m) => format!("camera failed to open ({})", m),
    }
}

/// A camera that delivered nothing for this long is treated as gone (unplugged, taken over):
/// the capture loop restarts and the viewer sees the state instead of a frozen picture.
pub fn stalled(since_last_frame: Duration) -> bool {
    since_last_frame >= FIRST_FRAME_TIMEOUT
}

/// A frame ready for RustDesk's capturer: exactly `w`×`h`.
#[derive(Debug, PartialEq, Eq)]
pub(crate) struct Fitted {
    pub data: Vec<u8>,
    pub stride: usize,
    pub bgra: bool,
}

/// Passes a frame of the right size through as it came (BGRA with the camera's row stride);
/// anything else is cropped to the aspect and scaled to `w`×`h` RGBA. `None` for a short buffer.
pub(crate) fn fit(raw: Raw, w: u32, h: u32) -> Option<Fitted> {
    if raw.width == w && raw.height == h {
        if raw.stride < w as usize * 4 || raw.data.len() < raw.stride * h as usize {
            return None;
        }
        return Some(Fitted {
            data: raw.data,
            stride: raw.stride,
            bgra: raw.order == PixelOrder::Bgra,
        });
    }
    let mut out = Vec::new();
    if !scale_to_rgba(&raw.data, raw.width, raw.height, raw.stride, raw.order, w, h, &mut out) {
        return None;
    }
    Some(Fitted {
        data: out,
        stride: w as usize * 4,
        bgra: false,
    })
}

/// Makes the Mac's cameras available to RustDesk's "view camera" (once per process; later calls
/// do nothing). Other platforms use RustDesk's own cameras.
#[cfg(target_os = "macos")]
pub fn register() {
    use scrap::camera::mac::{set_backend, MacCameraBackend};
    static ONCE: std::sync::Once = std::sync::Once::new();
    ONCE.call_once(|| {
        set_backend(MacCameraBackend {
            list: mac::list,
            open: mac::open,
        })
    });
}

#[cfg(not(target_os = "macos"))]
pub fn register() {}

#[cfg(target_os = "macos")]
mod mac {
    use super::*;
    use crate::sense::video_call::{cam_mac, capture::Source};
    use scrap::camera::mac::{MacCamera, MacCameraStream, MacFrame};
    use std::time::Instant;

    pub fn list() -> Result<Vec<MacCamera>, String> {
        Ok(cam_mac::list_raw()
            .into_iter()
            .map(|c| {
                let (width, height) = view_size(c.max_h);
                MacCamera {
                    id: c.id,
                    name: c.name,
                    width,
                    height,
                }
            })
            .collect())
    }

    pub fn open(id: &str, width: u32, height: u32) -> Result<Box<dyn MacCameraStream>, String> {
        let src = cam_mac::open_with(id, width, height, VIEW_FPS, false)
            .map_err(|e| error_text(&e))?;
        hbb_common::log::info!("sense view camera: opened {}x{}", width, height);
        Ok(Box::new(ViewStream {
            src,
            width,
            height,
            last: Instant::now(),
        }))
    }

    struct ViewStream {
        // Dropping it stops the AVFoundation session (`SenseCamMacStop`).
        src: Box<dyn Source>,
        width: u32,
        height: u32,
        last: Instant,
    }

    impl MacCameraStream for ViewStream {
        fn next(&mut self, timeout: Duration) -> Result<Option<MacFrame>, String> {
            match self.src.next(timeout).map_err(|e| error_text(&e))? {
                Some(raw) => {
                    self.last = Instant::now();
                    Ok(fit(raw, self.width, self.height).map(|f| MacFrame {
                        data: f.data,
                        stride: f.stride,
                        bgra: f.bgra,
                    }))
                }
                None if stalled(self.last.elapsed()) => {
                    Err("camera stopped delivering frames".to_owned())
                }
                None => Ok(None),
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::sense::video_call::capture::classify_error;

    fn raw(w: u32, h: u32, stride: usize, order: PixelOrder) -> Raw {
        Raw {
            data: vec![7u8; stride * h as usize],
            width: w,
            height: h,
            stride,
            order,
        }
    }

    #[test]
    fn size_follows_what_the_camera_can_deliver() {
        assert_eq!(view_size(Some(1080)), (1280, 720));
        assert_eq!(view_size(Some(720)), (1280, 720));
        assert_eq!(view_size(Some(480)), (640, 480));
        assert_eq!(view_size(None), (640, 480));
    }

    #[test]
    fn error_text_reads_back_as_the_same_state() {
        for e in [CamError::Denied, CamError::Busy, CamError::None] {
            assert_eq!(classify_error(&error_text(&e)), e, "{e:?}");
            // RustDesk wraps it ("Camera open error: …") before the viewer's state is read.
            let wrapped = format!("Camera open error: {}", error_text(&e));
            assert_eq!(classify_error(&wrapped).state(), e.state());
        }
        let open = CamError::Open("avfoundation error 4".to_owned());
        assert_eq!(classify_error(&error_text(&open)).state(), open.state());
        // The macOS "Info.plist has no usage text" error must not read as busy or denied.
        let plist = CamError::Open("Info.plist has no NSCameraUsageDescription".to_owned());
        assert_eq!(classify_error(&error_text(&plist)).kind(), "open");
        assert_eq!(classify_error("camera stopped delivering frames").kind(), "open");
    }

    #[test]
    fn a_frame_of_the_right_size_passes_with_its_stride() {
        let f = fit(raw(1280, 720, 1280 * 4 + 64, PixelOrder::Bgra), 1280, 720).unwrap();
        assert_eq!(f.stride, 1280 * 4 + 64);
        assert!(f.bgra);
        assert_eq!(f.data.len(), (1280 * 4 + 64) * 720);
    }

    #[test]
    fn another_size_is_scaled_to_the_announced_one() {
        let f = fit(raw(640, 480, 640 * 4, PixelOrder::Bgra), 1280, 720).unwrap();
        assert_eq!(f.stride, 1280 * 4);
        assert!(!f.bgra);
        assert_eq!(f.data.len(), 1280 * 720 * 4);
        let f = fit(raw(1920, 1080, 1920 * 4, PixelOrder::Bgra), 640, 480).unwrap();
        assert_eq!(f.data.len(), 640 * 480 * 4);
    }

    #[test]
    fn a_short_buffer_is_dropped() {
        let mut r = raw(1280, 720, 1280 * 4, PixelOrder::Bgra);
        r.data.truncate(100);
        assert!(fit(r, 1280, 720).is_none());
        let mut r = raw(640, 480, 640 * 4, PixelOrder::Bgra);
        r.data.truncate(100);
        assert!(fit(r, 1280, 720).is_none());
    }

    #[test]
    fn a_silent_camera_counts_as_gone_after_the_first_frame_timeout() {
        assert!(!stalled(Duration::from_secs(1)));
        assert!(stalled(FIRST_FRAME_TIMEOUT));
    }
}
