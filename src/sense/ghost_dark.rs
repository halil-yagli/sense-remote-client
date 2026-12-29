//! Sense Remote (#199, Sürüm 15): diagnosis of "ghost mode, the Controller sees plain black".
//!
//! On one Host (Windows 11 Insider, AMD + NVIDIA hybrid, 4 screens) the Controller got frames
//! (~56 fps, decoded) that were plain black while ghost mode was on: no curtain logo, no desktop.
//! That looks like the curtain being masked out as protected content (the `WDA_MONITOR`
//! behaviour) instead of left out of the capture (`WDA_EXCLUDEFROMCAPTURE`). The cause is not
//! proven yet; this module only *measures and tells*:
//!
//! - the first few captured frames after ghost mode came on are sampled (a 16×16 grid, read only,
//!   at most [`MAX_FRAMES`] frames per capture run): when they are all plain black, one
//!   `ghost/black_frames` record is written and the ghost mode owner gets the
//!   [`NOTE_BLACK_FRAMES`] note (`sense.ghost-note`, shown with the other ghost mode notes);
//! - ghost mode is **never** turned off here: the operator decides (privacy).
//!
//! Cost: nothing while ghost mode is off (`Probe::new(false)` is never asked for a frame); while
//! it is on, a bool check per frame and at most [`MAX_FRAMES`] samples of [`GRID`]² pixels.
//! Only Windows calls it (the curtain and its capture exclusion are Windows only).

use std::time::{Duration, Instant};

/// Frames sampled per capture run, at most.
pub const MAX_FRAMES: u8 = 3;
/// With fewer frames (a still screen sends few), the verdict comes this long after the first.
pub const DECIDE_AFTER: Duration = Duration::from_secs(2);
/// Sample points per side.
pub const GRID: usize = 16;
/// A channel at or below this counts as black (masked content is exactly 0).
pub const BLACK_MAX: u8 = 8;
/// Note code the Controller shows (Dart `SenseSessionStrings.ghostNote`).
pub const NOTE_BLACK_FRAMES: &str = "black_frames";

/// Whether a 32-bit frame (BGRA or RGBA, `stride` bytes per row) is plain black on a
/// [`GRID`]×[`GRID`] sample; `None` when the buffer cannot be sampled. The capture reads
/// [`grid_stats_32bpp`] now (same answer, [`GridStats::plain_black`]); kept as the reference.
#[cfg_attr(not(test), allow(dead_code))]
pub fn is_black_32bpp(data: &[u8], width: usize, height: usize, stride: usize) -> Option<bool> {
    if width == 0 || height == 0 || stride < width * 4 {
        return None;
    }
    let last = (height - 1) * stride + width * 4;
    if data.len() < last {
        return None;
    }
    for gy in 0..GRID {
        let y = (gy * 2 + 1) * height / (GRID * 2);
        for gx in 0..GRID {
            let x = (gx * 2 + 1) * width / (GRID * 2);
            let i = y * stride + x * 4;
            // Colour channels only; the 4th byte (alpha / padding) is not looked at.
            if data[i] > BLACK_MAX || data[i + 1] > BLACK_MAX || data[i + 2] > BLACK_MAX {
                return Some(false);
            }
        }
    }
    Some(true)
}

/// Sense Remote (2026-12-14): the [`GRID`]×[`GRID`] sample of a 32-bit frame in numbers, so the
/// Host's capture and the Controller's drawn picture (`ghost_view`) can be compared: how many
/// points are dark (every colour channel ≤ [`BLACK_MAX`]), the mean of the colour channels and
/// the 4th byte (alpha) range. Channel order (BGRA / RGBA) does not matter.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct GridStats {
    pub points: u16,
    pub dark: u16,
    /// Mean of R, G and B over the points (0–255).
    pub mean: u8,
    pub alpha_min: u8,
    pub alpha_max: u8,
}

impl GridStats {
    /// Same answer as [`is_black_32bpp`]: every point dark.
    #[inline]
    pub fn plain_black(&self) -> bool {
        self.points > 0 && self.dark == self.points
    }
}

/// [`GridStats`] of a 32-bit frame (`stride` bytes per row); `None` when it cannot be sampled.
pub fn grid_stats_32bpp(data: &[u8], width: usize, height: usize, stride: usize) -> Option<GridStats> {
    if width == 0 || height == 0 || stride < width * 4 {
        return None;
    }
    let last = (height - 1) * stride + width * 4;
    if data.len() < last {
        return None;
    }
    let (mut dark, mut sum) = (0u16, 0u32);
    let (mut amin, mut amax) = (u8::MAX, u8::MIN);
    for gy in 0..GRID {
        let y = (gy * 2 + 1) * height / (GRID * 2);
        for gx in 0..GRID {
            let x = (gx * 2 + 1) * width / (GRID * 2);
            let i = y * stride + x * 4;
            let (a, b, c) = (data[i], data[i + 1], data[i + 2]);
            if a <= BLACK_MAX && b <= BLACK_MAX && c <= BLACK_MAX {
                dark += 1;
            }
            sum += a as u32 + b as u32 + c as u32;
            amin = amin.min(data[i + 3]);
            amax = amax.max(data[i + 3]);
        }
    }
    let points = (GRID * GRID) as u16;
    Some(GridStats {
        points,
        dark,
        mean: (sum / (points as u32 * 3)) as u8,
        alpha_min: amin,
        alpha_max: amax,
    })
}

/// What the first frames of a ghost mode capture run looked like.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Verdict {
    /// Every sampled frame was plain black.
    Black { frames: u8 },
    /// At least one sampled frame had content.
    Fine { frames: u8 },
    /// The frames could not be sampled (a texture that is not BGRA, or no read back).
    NotSampled,
}

/// The sampling of one capture run (`video_service::run`).
#[derive(Debug)]
pub struct Probe {
    armed: bool,
    frames: u8,
    black: u8,
    first_at: Option<Instant>,
}

impl Probe {
    /// `armed`: ghost mode was on when this capture run started.
    pub fn new(armed: bool) -> Self {
        Self {
            armed,
            frames: 0,
            black: 0,
            first_at: None,
        }
    }

    /// Whether the next frame should be sampled (false at once when not armed or decided).
    #[inline]
    pub fn wants_frame(&self) -> bool {
        self.armed
    }

    /// One sampled frame (`None` = could not be sampled); the verdict once it is known.
    pub fn on_sample(&mut self, black: Option<bool>, now: Instant) -> Option<Verdict> {
        if !self.armed {
            return None;
        }
        let Some(black) = black else {
            self.armed = false;
            return Some(Verdict::NotSampled);
        };
        self.first_at.get_or_insert(now);
        self.frames += 1;
        if black {
            self.black += 1;
        } else {
            self.armed = false;
            return Some(Verdict::Fine { frames: self.frames });
        }
        if self.frames >= MAX_FRAMES {
            self.armed = false;
            return Some(Verdict::Black { frames: self.frames });
        }
        None
    }

    /// Called once per loop: decides when frames stopped coming after the first one(s).
    pub fn tick(&mut self, now: Instant) -> Option<Verdict> {
        if !self.armed {
            return None;
        }
        let first = self.first_at?;
        if now.saturating_duration_since(first) < DECIDE_AFTER {
            return None;
        }
        self.armed = false;
        Some(if self.black == self.frames {
            Verdict::Black { frames: self.frames }
        } else {
            Verdict::Fine { frames: self.frames }
        })
    }
}

/// Whether a black verdict is told (record + note to the Controller). Only a DXGI capture can be
/// masked by the curtain; on GDI plain black is the real screen (a dark exhibit, a screen saver),
/// so nothing is told there. The `capture_summary` record is written either way.
pub fn black_notice_due(gdi: bool) -> bool {
    !gdi
}

/// Whether a black verdict for the ghost mode of `conn_id` is still to be reported: once per
/// ghost mode owner, however many capture runs (screen switch, refresh) and screens follow.
pub fn first_report(last_reported: &mut Option<i32>, conn_id: i32) -> bool {
    if *last_reported == Some(conn_id) {
        return false;
    }
    *last_reported = Some(conn_id);
    true
}

// ---------------------------------------------------------------------------------------------
// Capture summary (#199, second step): what the first seconds of a ghost mode capture run did.
// The first evidence said "fps 0, 1 kbps" after the curtain came on; the second, ~56 fps of
// black. One record per run tells which: frames got / waited / failed, first frame, first
// encoded and first sent packet, and the DXGI counters (`scrap::dxgi::sense_dup_stats`).
// ---------------------------------------------------------------------------------------------

/// How long a ghost mode capture run is summed up.
pub const SUMMARY_WINDOW: Duration = Duration::from_secs(5);

/// Counts of one capture run's first [`SUMMARY_WINDOW`]; times are ms from the run start.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct CaptureCounts {
    pub frames: u32,
    pub would_block: u32,
    pub errors: u32,
    pub encoded: u32,
    pub sent: u32,
    pub first_frame_ms: Option<u64>,
    pub first_encoded_ms: Option<u64>,
    pub first_sent_ms: Option<u64>,
    /// Sürüm 16: frames that came as GPU textures (the VRAM path).
    pub texture_frames: u32,
    /// Sürüm 16: frames looked at for black, and how many of them were plain black.
    pub sampled: u32,
    pub black: u32,
    /// Sürüm 16: encoded video message sizes (bytes): smallest, largest, sum, count.
    pub bytes_min: Option<u64>,
    pub bytes_max: Option<u64>,
    pub bytes_total: u64,
    pub bytes_count: u32,
    /// Sense Remote (2026-12-14): of the frames looked at, the most dark grid points and the
    /// lowest mean ([`GridStats`]); compared with the Controller's `ghost/view_sample`.
    pub dark_max: Option<u16>,
    pub mean_min: Option<u8>,
}

/// The counting of one run; does nothing unless armed (ghost mode on at the run start).
#[derive(Debug)]
pub struct CaptureSummary {
    armed: bool,
    start: Instant,
    counts: CaptureCounts,
}

impl CaptureSummary {
    pub fn new(armed: bool, now: Instant) -> Self {
        Self {
            armed,
            start: now,
            counts: CaptureCounts::default(),
        }
    }

    fn ms(&self, now: Instant) -> u64 {
        now.saturating_duration_since(self.start).as_millis() as u64
    }

    /// One captured frame; `texture` = it came as a GPU texture (VRAM path).
    #[inline]
    pub fn on_frame(&mut self, now: Instant, texture: bool) {
        if self.armed {
            self.counts.frames += 1;
            if texture {
                self.counts.texture_frames += 1;
            }
            let ms = self.ms(now);
            self.counts.first_frame_ms.get_or_insert(ms);
        }
    }

    /// Sense Remote (S23): still summing up. A run that may change its method has all frames of
    /// the window looked at, so the summary after the change says whether they were black too.
    #[inline]
    pub fn wants_sample(&self) -> bool {
        self.armed
    }

    /// One frame looked at for black (`None` = could not be).
    #[inline]
    pub fn on_sample(&mut self, black: Option<bool>) {
        if self.armed {
            if let Some(black) = black {
                self.counts.sampled += 1;
                if black {
                    self.counts.black += 1;
                }
            }
        }
    }

    /// The numbers of one frame looked at (`None` = could not be); [`Self::on_sample`] counts it.
    #[inline]
    pub fn on_stats(&mut self, stats: Option<GridStats>) {
        if !self.armed {
            return;
        }
        if let Some(st) = stats {
            let c = &mut self.counts;
            c.dark_max = Some(c.dark_max.map_or(st.dark, |d| d.max(st.dark)));
            c.mean_min = Some(c.mean_min.map_or(st.mean, |m| m.min(st.mean)));
        }
        self.on_sample(stats.map(|st| st.plain_black()));
    }

    /// The size of one encoded video message, when known. A plain black HEVC frame is a few
    /// hundred bytes; a desktop is tens of kilobytes.
    #[inline]
    pub fn on_bytes(&mut self, bytes: Option<u64>) {
        if !self.armed {
            return;
        }
        if let Some(b) = bytes {
            let c = &mut self.counts;
            c.bytes_min = Some(c.bytes_min.map_or(b, |m| m.min(b)));
            c.bytes_max = Some(c.bytes_max.map_or(b, |m| m.max(b)));
            c.bytes_total += b;
            c.bytes_count += 1;
        }
    }

    #[inline]
    pub fn on_would_block(&mut self) {
        if self.armed {
            self.counts.would_block += 1;
        }
    }

    #[inline]
    pub fn on_error(&mut self) {
        if self.armed {
            self.counts.errors += 1;
        }
    }

    /// One encoder call: `encoded` = it gave a packet, `sent` = the packet went to a connection.
    #[inline]
    pub fn on_encode(&mut self, encoded: bool, sent: bool, now: Instant) {
        if !self.armed {
            return;
        }
        let ms = self.ms(now);
        if encoded {
            self.counts.encoded += 1;
            self.counts.first_encoded_ms.get_or_insert(ms);
        }
        if sent {
            self.counts.sent += 1;
            self.counts.first_sent_ms.get_or_insert(ms);
        }
    }

    /// The counts once [`SUMMARY_WINDOW`] passed (or `end`: the run ends); once per run.
    pub fn take(&mut self, now: Instant, end: bool) -> Option<(CaptureCounts, u64)> {
        if !self.armed || (!end && now.saturating_duration_since(self.start) < SUMMARY_WINDOW) {
            return None;
        }
        self.armed = false;
        Some((std::mem::take(&mut self.counts), self.ms(now)))
    }
}

/// How a capture run got its frames, as the record names it (Sürüm 16): `gdi`, `doku` (GPU
/// texture, VRAM encoder), `bellek` (DXGI copied to memory) or `yok` (no frame yet).
pub fn capture_path(gdi: bool, texture_frames: u32, frames: u32) -> &'static str {
    if gdi {
        "gdi"
    } else if frames == 0 {
        "yok"
    } else if texture_frames > 0 {
        "doku"
    } else {
        "bellek"
    }
}

/// `DXGI_FORMAT` as the record names it (FP16 = the HDR duplication path).
pub fn format_name(format: u32) -> &'static str {
    match format {
        0 => "yok",
        10 => "fp16", // DXGI_FORMAT_R16G16B16A16_FLOAT
        87 => "bgra", // DXGI_FORMAT_B8G8R8A8_UNORM
        _ => "diger",
    }
}

#[cfg(windows)]
pub use win::{frame_stats, report, SummaryRun};

#[cfg(windows)]
mod win {
    use super::*;
    use hbb_common::log;
    use serde_json::json;
    use std::sync::Mutex;

    static REPORTED: Mutex<Option<i32>> = Mutex::new(None);

    /// The [`GridStats`] of a captured frame: memory frames on the [`GRID`] sample, GPU textures
    /// (VRAM path, Sürüm 16) on a [`GRID`]×[`GRID`] read back. `None` = not readable. Plain black
    /// ([`GridStats::plain_black`]) is the old `is_black_frame` answer.
    pub fn frame_stats(frame: &scrap::Frame) -> Option<GridStats> {
        use scrap::TraitPixelBuffer;
        match frame {
            scrap::Frame::PixelBuffer(f)
                if matches!(f.pixfmt(), scrap::Pixfmt::BGRA | scrap::Pixfmt::RGBA) =>
            {
                grid_stats_32bpp(
                    f.data(),
                    f.width(),
                    f.height(),
                    f.stride().first().copied().unwrap_or(0),
                )
            }
            scrap::Frame::Texture((texture, _)) => {
                // SAFETY: the texture of the frame just captured on this thread.
                let v = unsafe { scrap::dxgi::sense_texture_sample(*texture, GRID as u32) }?;
                grid_stats_32bpp(&v, GRID, GRID, GRID * 4)
            }
            _ => None,
        }
    }

    /// [`CaptureSummary`] of one `video_service::run`, with the DXGI counters at its start; one
    /// `ghost/capture_summary` record after [`SUMMARY_WINDOW`], or when the run ends earlier.
    pub struct SummaryRun {
        sum: CaptureSummary,
        display_idx: usize,
        gdi: bool,
        /// Sürüm 16: GDI at the end of the window (a fall back during the run shows here).
        gdi_now: bool,
        size: (usize, usize),
        dup: scrap::dxgi::SenseDupStats,
    }

    impl SummaryRun {
        pub fn new(armed: bool, display_idx: usize, gdi: bool, size: (usize, usize)) -> Self {
            Self {
                sum: CaptureSummary::new(armed, Instant::now()),
                display_idx,
                gdi,
                gdi_now: gdi,
                size,
                dup: if armed { scrap::dxgi::sense_dup_stats() } else { Default::default() },
            }
        }

        #[inline]
        pub fn on_frame(&mut self, now: Instant, texture: bool) {
            self.sum.on_frame(now, texture);
        }
        /// See [`CaptureSummary::wants_sample`].
        #[inline]
        pub fn wants_sample(&self) -> bool {
            self.sum.wants_sample()
        }
        /// One frame looked at: counted, and its grid numbers kept (2026-12-14).
        #[inline]
        pub fn on_stats(&mut self, stats: Option<GridStats>) {
            self.sum.on_stats(stats);
        }
        /// Whether the run captures with GDI now (asked once per loop).
        #[inline]
        pub fn note_gdi(&mut self, gdi: bool) {
            self.gdi_now = gdi;
        }
        /// Sense Remote (S23): the run went between GDI and DXGI (`ghost_dxgi`). The summary so
        /// far ends (`neden` = `yontem`) and a new one starts, so that `yol` and the frame counts
        /// of a record always belong to one method.
        pub fn follow_method(&mut self, gdi: bool) {
            if gdi == self.gdi_now {
                return;
            }
            if let Some((c, ms)) = self.sum.take(Instant::now(), true) {
                self.emit(c, ms, "yontem");
            }
            *self = Self::new(true, self.display_idx, gdi, self.size);
        }
        #[inline]
        pub fn on_bytes(&mut self, bytes: Option<u64>) {
            self.sum.on_bytes(bytes);
        }
        #[inline]
        pub fn on_would_block(&mut self) {
            self.sum.on_would_block();
        }
        #[inline]
        pub fn on_error(&mut self) {
            self.sum.on_error();
        }
        #[inline]
        pub fn on_encode(&mut self, encoded: bool, sent: bool, now: Instant) {
            self.sum.on_encode(encoded, sent, now);
        }
        #[inline]
        pub fn tick(&mut self, now: Instant) {
            if let Some((c, ms)) = self.sum.take(now, false) {
                self.emit(c, ms, "sure");
            }
        }

        fn emit(&self, c: CaptureCounts, ms: u64, why: &str) {
            let now = scrap::dxgi::sense_dup_stats();
            let acquired = now.acquired.wrapping_sub(self.dup.acquired);
            let no_present = now.no_present.wrapping_sub(self.dup.no_present);
            let masked = now.masked.wrapping_sub(self.dup.masked);
            let format = format_name(now.last_format);
            let path = capture_path(self.gdi_now, c.texture_frames, c.frames);
            log::info!(
                "Sense ghost capture: display {} {}ms ({why}) gdi {} -> {} path {path} {}x{} frames {} wait {} err {} encoded {} sent {} first frame/encoded/sent {:?}/{:?}/{:?} ms; black {}/{} bytes min/max/total {:?}/{:?}/{} ({}); dxgi acquired {acquired} no_present {no_present} masked {masked} accumulated {} format {format}",
                self.display_idx, ms, self.gdi, self.gdi_now, self.size.0, self.size.1, c.frames, c.would_block, c.errors, c.encoded, c.sent,
                c.first_frame_ms, c.first_encoded_ms, c.first_sent_ms, c.black, c.sampled,
                c.bytes_min, c.bytes_max, c.bytes_total, c.bytes_count, now.last_accumulated
            );
            crate::sense::diag::event(
                "ghost",
                "capture_summary",
                json!({
                    "ekran": self.display_idx,
                    "sure_ms": ms,
                    "neden": why,
                    "gdi": self.gdi,
                    "gdi_son": self.gdi_now,
                    "kare": c.frames,
                    "bekle": c.would_block,
                    "hata": c.errors,
                    "kodlanan": c.encoded,
                    "gonderilen": c.sent,
                    "ilk_kare_ms": c.first_frame_ms,
                    "ilk_kodlanan_ms": c.first_encoded_ms,
                    "ilk_gonderilen_ms": c.first_sent_ms,
                    "dxgi_alinan": acquired,
                    "dxgi_sunumsuz": no_present,
                    "dxgi_maskeli": masked,
                    "dxgi_birikim_son": now.last_accumulated,
                    "bicim": format,
                    "yol": path,
                    "olcu": format!("{}x{}", self.size.0, self.size.1),
                    "doku_kare": c.texture_frames,
                    "ornek": c.sampled,
                    "siyah_ornek": c.black,
                    "bayt_en_az": c.bytes_min,
                    "bayt_en_cok": c.bytes_max,
                    "bayt_toplam": c.bytes_total,
                    "bayt_adet": c.bytes_count,
                    // 2026-12-14: same grid as the Controller's `ghost/view_sample`.
                    "koyu_nokta_en_cok": c.dark_max,
                    "nokta": GRID * GRID,
                    "parlaklik_en_az": c.mean_min,
                }),
            );
        }
    }

    impl Drop for SummaryRun {
        fn drop(&mut self) {
            if let Some((c, ms)) = self.sum.take(Instant::now(), true) {
                self.emit(c, ms, "tur_bitti");
            }
        }
    }

    /// Logs the verdict; a black one is also recorded and told to the ghost mode owner, once.
    /// Returns the note to send to `conn_id`, if any (the caller holds the service).
    pub fn report(
        verdict: Verdict,
        conn_id: i32,
        display_idx: usize,
        gdi: bool,
    ) -> Option<base::message_proto::Message> {
        let masked = scrap::dxgi::protected_content_masked_seen();
        match verdict {
            Verdict::Fine { frames } => {
                log::info!("Sense ghost probe: display {display_idx}, {frames} frame(s), content seen");
                None
            }
            Verdict::NotSampled => {
                log::info!("Sense ghost probe: display {display_idx}, texture frames, not sampled (masked {masked})");
                None
            }
            Verdict::Black { frames } if !black_notice_due(gdi) => {
                // Sense Remote (Sürüm 16): GDI shows the real screen; no record, no note.
                log::info!("Sense ghost probe: display {display_idx}, {frames} plain black frame(s) on gdi, not told");
                None
            }
            Verdict::Black { frames } => {
                let first = first_report(&mut REPORTED.lock().unwrap_or_else(|e| e.into_inner()), conn_id);
                log::warn!(
                    "Sense ghost probe: display {display_idx}, {frames} plain black frame(s) with the curtain on (dxgi protected content masked {masked}, first {first})"
                );
                if !first {
                    return None;
                }
                crate::sense::diag::event(
                    "ghost",
                    "black_frames",
                    json!({
                        "ekran": display_idx,
                        "kare": frames,
                        "dxgi_maskeledi": masked,
                        "perde": crate::sense::curtain::is_shown(),
                    }),
                );
                Some(
                    crate::sense::peer_msg::PeerMsg::GhostNote {
                        code: NOTE_BLACK_FRAMES.to_owned(),
                    }
                    .to_message(),
                )
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn frame(w: usize, h: usize, stride: usize, px: [u8; 4]) -> Vec<u8> {
        let mut v = vec![0u8; stride * h];
        for y in 0..h {
            for x in 0..w {
                v[y * stride + x * 4..y * stride + x * 4 + 4].copy_from_slice(&px);
            }
        }
        v
    }

    #[test]
    fn black_is_told_on_dxgi_only() {
        assert!(black_notice_due(false));
        assert!(!black_notice_due(true));
    }

    #[test]
    fn plain_black_is_black_and_alpha_is_ignored() {
        let f = frame(64, 48, 64 * 4, [0, 0, 0, 255]);
        assert_eq!(is_black_32bpp(&f, 64, 48, 64 * 4), Some(true));
        let f = frame(64, 48, 64 * 4 + 16, [3, 2, 8, 0]);
        assert_eq!(is_black_32bpp(&f, 64, 48, 64 * 4 + 16), Some(true));
    }

    #[test]
    fn the_curtain_navy_or_a_desktop_is_not_black() {
        // The curtain glow is navy in the middle, not 0: a captured curtain is "content".
        let f = frame(64, 48, 256, [40, 12, 10, 255]);
        assert_eq!(is_black_32bpp(&f, 64, 48, 256), Some(false));
        // One lit sample point is enough.
        let mut f = frame(64, 48, 256, [0, 0, 0, 255]);
        let (x, y) = (64 / 32, 48 / 32); // first grid point
        f[y * 256 + x * 4 + 1] = 200;
        assert_eq!(is_black_32bpp(&f, 64, 48, 256), Some(false));
    }

    #[test]
    fn grid_stats_agree_with_the_black_check_and_count_the_dark_points() {
        let f = frame(64, 48, 256, [0, 0, 0, 0]);
        let s = grid_stats_32bpp(&f, 64, 48, 256).unwrap();
        assert_eq!((s.points, s.dark, s.mean, s.alpha_min, s.alpha_max), (256, 256, 0, 0, 0));
        assert!(s.plain_black());
        assert_eq!(is_black_32bpp(&f, 64, 48, 256), Some(s.plain_black()));
        // One lit point: not plain black, but 255 of 256 points are dark.
        let mut f = frame(64, 48, 256, [0, 0, 0, 255]);
        let (x, y) = (64 / 32, 48 / 32);
        f[y * 256 + x * 4 + 1] = 200;
        let s = grid_stats_32bpp(&f, 64, 48, 256).unwrap();
        assert_eq!((s.dark, s.alpha_min, s.alpha_max), (255, 255, 255));
        assert!(!s.plain_black());
        assert_eq!(is_black_32bpp(&f, 64, 48, 256), Some(false));
        // A grey desktop: no dark point, mean 128.
        let f = frame(64, 48, 256, [120, 128, 136, 255]);
        let s = grid_stats_32bpp(&f, 64, 48, 256).unwrap();
        assert_eq!((s.dark, s.mean), (0, 128));
        assert_eq!(grid_stats_32bpp(&[], 0, 0, 0), None);
        assert_eq!(grid_stats_32bpp(&f[..100], 64, 48, 256), None);
    }

    #[test]
    fn bad_buffers_are_not_sampled() {
        assert_eq!(is_black_32bpp(&[], 0, 0, 0), None);
        assert_eq!(is_black_32bpp(&[0; 16], 4, 4, 8), None); // stride < width * 4
        assert_eq!(is_black_32bpp(&[0; 16], 4, 4, 16), None); // too short
        assert_eq!(is_black_32bpp(&[0; 64], 4, 4, 16), Some(true));
    }

    #[test]
    fn ghost_off_never_samples() {
        let mut p = Probe::new(false);
        let t = Instant::now();
        assert!(!p.wants_frame());
        assert_eq!(p.on_sample(Some(true), t), None);
        assert_eq!(p.tick(t + Duration::from_secs(60)), None);
    }

    #[test]
    fn three_black_frames_give_one_black_verdict() {
        let t = Instant::now();
        let mut p = Probe::new(true);
        assert_eq!(p.on_sample(Some(true), t), None);
        assert_eq!(p.on_sample(Some(true), t), None);
        assert_eq!(p.on_sample(Some(true), t), Some(Verdict::Black { frames: 3 }));
        assert!(!p.wants_frame());
        assert_eq!(p.on_sample(Some(true), t), None);
        assert_eq!(p.tick(t + Duration::from_secs(9)), None);
    }

    #[test]
    fn any_content_ends_the_probe_as_fine() {
        let t = Instant::now();
        let mut p = Probe::new(true);
        assert_eq!(p.on_sample(Some(true), t), None);
        assert_eq!(p.on_sample(Some(false), t), Some(Verdict::Fine { frames: 2 }));
        assert!(!p.wants_frame());
    }

    #[test]
    fn a_still_screen_is_decided_after_the_wait() {
        let t = Instant::now();
        let mut p = Probe::new(true);
        // No frame yet: nothing to decide, however long.
        assert_eq!(p.tick(t + Duration::from_secs(30)), None);
        assert_eq!(p.on_sample(Some(true), t), None);
        assert_eq!(p.tick(t + Duration::from_millis(1999)), None);
        assert_eq!(p.tick(t + DECIDE_AFTER), Some(Verdict::Black { frames: 1 }));
        assert_eq!(p.tick(t + DECIDE_AFTER), None);
    }

    #[test]
    fn texture_frames_are_not_sampled() {
        let mut p = Probe::new(true);
        assert_eq!(p.on_sample(None, Instant::now()), Some(Verdict::NotSampled));
        assert!(!p.wants_frame());
    }

    #[test]
    fn black_is_reported_once_per_ghost_owner() {
        let mut last = None;
        assert!(first_report(&mut last, 7));
        assert!(!first_report(&mut last, 7)); // another screen / capture run, same ghost mode
        assert!(first_report(&mut last, 9)); // ghost mode of another connection
    }

    #[test]
    fn capture_summary_counts_only_when_armed() {
        let t = Instant::now();
        let mut s = CaptureSummary::new(false, t);
        s.on_frame(t, false);
        s.on_would_block();
        s.on_encode(true, true, t);
        assert_eq!(s.take(t + Duration::from_secs(60), true), None);
    }

    #[test]
    fn capture_summary_after_five_seconds_once() {
        let t = Instant::now();
        let mut s = CaptureSummary::new(true, t);
        s.on_would_block();
        s.on_would_block();
        s.on_frame(t + Duration::from_millis(120), false);
        s.on_encode(false, false, t + Duration::from_millis(130)); // hardware latency
        s.on_encode(true, true, t + Duration::from_millis(180));
        s.on_frame(t + Duration::from_millis(200), false);
        s.on_error();
        assert_eq!(s.take(t + Duration::from_millis(4999), false), None);
        let (c, ms) = s.take(t + SUMMARY_WINDOW, false).unwrap();
        assert_eq!(ms, 5000);
        assert_eq!(
            c,
            CaptureCounts {
                frames: 2,
                would_block: 2,
                errors: 1,
                encoded: 1,
                sent: 1,
                first_frame_ms: Some(120),
                first_encoded_ms: Some(180),
                first_sent_ms: Some(180),
                ..Default::default()
            }
        );
        // Once per run: later calls and the run end give nothing.
        s.on_frame(t + Duration::from_secs(6), false);
        assert_eq!(s.take(t + Duration::from_secs(9), true), None);
    }

    #[test]
    fn capture_summary_of_a_run_that_ends_early_and_sent_nothing() {
        let t = Instant::now();
        let mut s = CaptureSummary::new(true, t);
        for _ in 0..4 {
            s.on_would_block();
        }
        let (c, ms) = s.take(t + Duration::from_millis(900), true).unwrap();
        assert_eq!(ms, 900);
        assert_eq!((c.frames, c.would_block, c.sent, c.first_sent_ms), (0, 4, 0, None));
    }

    #[test]
    fn texture_frames_samples_and_sizes_are_counted() {
        let t = Instant::now();
        let mut s = CaptureSummary::new(true, t);
        s.on_frame(t, true);
        s.on_frame(t, true);
        let st = |dark, mean| Some(GridStats { points: 256, dark, mean, alpha_min: 0, alpha_max: 0 });
        s.on_stats(st(256, 0));
        s.on_stats(st(250, 3));
        s.on_sample(Some(true));
        s.on_stats(None); // not readable: not counted
        s.on_bytes(Some(420));
        s.on_bytes(None);
        s.on_bytes(Some(180));
        s.on_bytes(Some(300));
        let (c, _) = s.take(t + SUMMARY_WINDOW, false).unwrap();
        assert_eq!((c.frames, c.texture_frames), (2, 2));
        assert_eq!((c.sampled, c.black), (3, 2));
        assert_eq!((c.dark_max, c.mean_min), (Some(256), Some(0)));
        assert_eq!((c.bytes_min, c.bytes_max, c.bytes_total, c.bytes_count), (Some(180), Some(420), 900, 3));
    }

    #[test]
    fn unarmed_summary_counts_no_samples_or_bytes() {
        let t = Instant::now();
        let mut s = CaptureSummary::new(false, t);
        s.on_sample(Some(true));
        s.on_bytes(Some(10));
        assert_eq!(s.take(t + SUMMARY_WINDOW, true), None);
    }

    #[test]
    fn capture_paths_are_named() {
        assert_eq!(capture_path(true, 5, 5), "gdi");
        assert_eq!(capture_path(false, 0, 0), "yok");
        assert_eq!(capture_path(false, 3, 3), "doku");
        assert_eq!(capture_path(false, 0, 3), "bellek");
    }

    #[test]
    fn a_texture_sample_grid_is_read_whole() {
        // The GPU read back gives GRID×GRID pixels packed; every one of them is looked at.
        let mut v = vec![0u8; GRID * GRID * 4];
        assert_eq!(is_black_32bpp(&v, GRID, GRID, GRID * 4), Some(true));
        let last = (GRID * GRID - 1) * 4;
        v[last + 2] = 90;
        assert_eq!(is_black_32bpp(&v, GRID, GRID, GRID * 4), Some(false));
    }

    #[test]
    fn dxgi_formats_are_named() {
        assert_eq!(format_name(10), "fp16");
        assert_eq!(format_name(87), "bgra");
        assert_eq!(format_name(0), "yok");
        assert_eq!(format_name(28), "diger");
    }

    #[test]
    fn the_note_code_passes_the_peer_message_check() {
        let m = crate::sense::peer_msg::PeerMsg::GhostNote {
            code: NOTE_BLACK_FRAMES.to_owned(),
        };
        let msg = m.to_message();
        let p = msg.misc().plugin_request();
        assert_eq!(
            crate::sense::peer_msg::parse(&p.id, &p.content),
            crate::sense::peer_msg::Parsed::Msg(m)
        );
    }
}
