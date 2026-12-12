//! Sense Remote (Sürüm 14, GÖR-B; YH S5 O11 G8, O22 · fizibilite 2026-11-27 §2.3, §3.1–§3.4):
//! the video call on the session connection, at both ends.
//!
//! - **Controller** (session process): its own camera is captured and encoded here and sent as
//!   `sense.cam` on the session; the Host's frames are decoded here for the tiles. Registry
//!   `ctrl_*`, keyed by the session id.
//! - **Host**: the camera is captured in the connection manager (CM, the Host card; fizibilite
//!   option A) and handed to the `--server` connection as `Data::SenseCam`. Registry `cm_*`,
//!   keyed by the CM connection id. The connection holds a [`HostLink`], the gate: it passes
//!   frames only during an accepted call, the Host's own only while the panel's camera
//!   permission (`enable-camera`) is on, and the Controller's not while ghost mode is on.
//!
//! Rules kept here (G8): no message turns the other side's camera on (there is no such message);
//! outside a call every frame is dropped at both ends; frames never reach the log, disk, the
//! panel or the session recording (they are `Misc.plugin_request` messages, not the session's
//! `VideoFrame`s, and only their size or a count is ever logged). The call itself is RustDesk's
//! voice call (`VoiceCallRequest/Response`): accepting it is the consent of both sides (G-A2).
//!
//! Compatibility (G-E5): the Host offers video in `PeerInfo.platform_additions.sense_video_call`,
//! the Controller in its `hello`. A side that never said so gets no frame and shows no camera;
//! the call stays a voice call.
//!
//! Also here: the error of a "Kamerayı görüntüle" connection (O22): the Host tells the Controller
//! when its camera is refused / held by another app, the Controller shows it with the camera fps.

use super::{
    capture::{list_cameras, permission, CamError, Permission},
    decode::{CamDecoder, Decoded, Picture},
    encode::EncodedCam,
    pace::{LatencyFloor, LinkGrade, Pacer, Profile},
    wire::{self, CamState, Ctl},
    CamSender, RgbaFrame, SenderEvent, SenderSink,
};
use crate::ipc::SenseCamIpc;
use base::message_proto::{message, misc, Message, Misc, PluginRequest};
use hbb_common::log;
use serde_json::{json, Value};
use std::{
    collections::HashMap,
    sync::{
        atomic::{AtomicBool, Ordering},
        Arc, Condvar, Mutex, OnceLock,
    },
    time::{Duration, Instant},
};

/// Key of `PeerInfo.platform_additions` with which a Host offers the video call (version 1).
pub const PEER_INFO_KEY: &str = "sense_video_call";
/// A Host camera frame that waited longer than this in the connection's queue is dropped
/// (§3.2; the screen goes first). Same idea as RustDesk's 1 s rule for sound.
pub const LATE_MS: u128 = 300;
/// The receiver asks for a key frame at most this often.
const KEY_ASK_EVERY: Duration = Duration::from_secs(1);
/// Dropped-frame counts go to the record at most this often (`cam/drop`).
const DROP_LOG_EVERY: Duration = Duration::from_secs(10);
/// A "Kamerayı görüntüle" camera error older than this counts as over (the camera works again).
const VIEW_ERROR_FRESH: Duration = Duration::from_secs(3);

// ---- peer messages ---------------------------------------------------------------------------

/// A `Misc.plugin_request` message of the session.
pub fn plugin_message(id: &str, content: Vec<u8>) -> Message {
    let mut misc = Misc::new();
    misc.set_plugin_request(PluginRequest {
        id: id.to_owned(),
        content: content.into(),
        ..Default::default()
    });
    let mut msg = Message::new();
    msg.set_misc(misc);
    msg
}

pub fn ctl_message(ctl: &Ctl) -> Message {
    plugin_message(wire::ID_CTL, wire::encode_ctl(ctl))
}

/// The `state` body with the microphone (`mic`, G-B3; İnşa planı v2 §4.3):
/// `{"v":1,"t":"state","cam":…,"mic":"on|off","w":…,"h":…}`. `wire::decode_ctl` reads it as
/// `Ctl::State` (the extra field is ignored there); [`state_mic`] reads the microphone.
pub fn encode_state(cam: CamState, mic: bool, w: u32, h: u32) -> Vec<u8> {
    json!({
        "v": wire::VERSION,
        "t": "state",
        "cam": cam.as_str(),
        "mic": if mic { "on" } else { "off" },
        "w": w,
        "h": h,
    })
    .to_string()
    .into_bytes()
}

pub fn state_message(cam: CamState, mic: bool, w: u32, h: u32) -> Message {
    plugin_message(wire::ID_CTL, encode_state(cam, mic, w, h))
}

/// The microphone of a `state` body: only `"off"` is off (a v14 body without the field = on).
pub fn state_mic(raw: &[u8]) -> bool {
    serde_json::from_slice::<Value>(raw)
        .ok()
        .and_then(|v| v.get("mic").and_then(Value::as_str).map(|m| m != "off"))
        .unwrap_or(true)
}

/// The Controller's `hello`, with whether the session goes through a relay (the Host then sends
/// its camera at P2 from the start; tr1 quota, G-G3).
pub fn hello_body(relay: bool) -> Vec<u8> {
    json!({
        "v": wire::VERSION,
        "t": "hello",
        "video": true,
        "codecs": [wire::CODEC_VP8],
        "relay": relay,
    })
    .to_string()
    .into_bytes()
}

/// `relay` of a `hello` body (false when missing).
pub fn hello_relay(raw: &[u8]) -> bool {
    serde_json::from_slice::<Value>(raw)
        .ok()
        .and_then(|v| v.get("relay").and_then(Value::as_bool))
        .unwrap_or(false)
}

/// Whether a queued message is a camera frame (the 300 ms rule of the connection queue).
pub fn is_cam_frame(msg: &Message) -> bool {
    match &msg.union {
        Some(message::Union::Misc(m)) => {
            matches!(&m.union, Some(misc::Union::PluginRequest(p)) if p.id == wire::ID_CAM)
        }
        _ => false,
    }
}

/// Whether a `plugin_request` id is one of the call's.
pub fn is_call_id(id: &str) -> bool {
    id == wire::ID_CAM || id == wire::ID_CTL
}

/// Whether the receiver may ask for a key frame now.
pub fn key_ask_due(last: Option<Instant>, now: Instant) -> bool {
    last.map_or(true, |t| now.saturating_duration_since(t) >= KEY_ASK_EVERY)
}

/// Profile number of the IPC (`SenseCamIpc::Profile`): 1 = P1, 2 = P2, 3 = P3.
pub fn profile_num(p: Profile) -> u8 {
    match p {
        Profile::P1 => 1,
        Profile::P2 => 2,
        Profile::P3 => 3,
    }
}

pub fn profile_of_num(n: u8) -> Profile {
    match n {
        1 => Profile::P1,
        2 => Profile::P2,
        _ => Profile::P3,
    }
}

/// Starting profile: P2 through a relay, else P1 (G-G1).
pub fn start_profile(relay: bool) -> Profile {
    if relay {
        Profile::P2
    } else {
        Profile::P1
    }
}

/// The answer of `session_sense_cam_state` / `cm_sense_cam_state` (fizibilite §3.4, GÖR-AR
/// optional fields). Sizes only when known.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct StateView {
    pub me: &'static str,
    /// S15: this side's camera is held by the link (previewed, not sent).
    pub me_paused: bool,
    pub peer: &'static str,
    pub peer_mic: bool,
    pub peer_supported: bool,
    pub peer_ghost: bool,
    pub me_size: (u32, u32),
    pub peer_size: (u32, u32),
}

impl StateView {
    pub fn to_json(&self) -> String {
        let mut v = json!({
            "me": self.me,
            "peer": self.peer,
            "peer_mic": if self.peer_mic { "on" } else { "off" },
            "peer_supported": self.peer_supported,
            "peer_ghost": self.peer_ghost,
        });
        if self.me_paused {
            v["me_paused"] = json!(true);
        }
        if self.me_size.0 > 0 && self.me_size.1 > 0 {
            v["me_w"] = json!(self.me_size.0);
            v["me_h"] = json!(self.me_size.1);
        }
        if self.peer_size.0 > 0 && self.peer_size.1 > 0 {
            v["peer_w"] = json!(self.peer_size.0);
            v["peer_h"] = json!(self.peer_size.1);
        }
        v.to_string()
    }
}

/// `main_sense_cameras`: `{"cameras": [{"id","name","desc"}], "error": "" | "none" | "denied" |
/// "busy" | "open"}`. Windows opens every camera briefly; call it off the UI thread.
pub fn cameras_json() -> String {
    let denied = permission() == Permission::Denied;
    match list_cameras() {
        Ok(list) => {
            let error = if denied {
                "denied"
            } else if list.is_empty() {
                "none"
            } else {
                ""
            };
            let cameras: Vec<Value> = list
                .iter()
                .map(|c| json!({ "id": c.id, "name": c.name, "desc": c.desc }))
                .collect();
            json!({ "cameras": cameras, "error": error }).to_string()
        }
        Err(e) => json!({ "cameras": [], "error": e.kind() }).to_string(),
    }
}

// ---- dropped frames --------------------------------------------------------------------------

/// Dropped camera frames by reason, logged now and then as `cam/drop` (never the frames).
#[derive(Debug, Default)]
pub struct Drops {
    counts: Vec<(&'static str, u32)>,
    logged_at: Option<Instant>,
}

impl Drops {
    pub fn add(&mut self, reason: &'static str) {
        match self.counts.iter_mut().find(|(r, _)| *r == reason) {
            Some((_, n)) => *n = n.saturating_add(1),
            None => self.counts.push((reason, 1)),
        }
    }

    pub fn count(&self, reason: &str) -> u32 {
        self.counts
            .iter()
            .find(|(r, _)| *r == reason)
            .map_or(0, |(_, n)| *n)
    }

    /// Writes and clears the counts when `force` or when the last line is old enough.
    pub fn flush(&mut self, now: Instant, force: bool) {
        if self.counts.is_empty() {
            return;
        }
        let due = force
            || self
                .logged_at
                .map_or(true, |t| now.saturating_duration_since(t) >= DROP_LOG_EVERY);
        if !due {
            return;
        }
        for (reason, n) in self.counts.drain(..) {
            crate::sense::diag::kinds::cam_drop(reason, n);
        }
        self.logged_at = Some(now);
    }
}

// ---- the other side's camera (receiving) -------------------------------------------------------

/// What one side knows of the other side's camera, and its latest picture.
pub struct PeerView {
    pub supported: bool,
    pub cam: CamState,
    pub mic: bool,
    pub paused: bool,
    pub size: (u32, u32),
    decoder: CamDecoder,
    /// Latest picture not yet taken by the app.
    fresh: Option<Picture>,
    last_key_ask: Option<Instant>,
}

impl Default for PeerView {
    fn default() -> Self {
        PeerView {
            supported: false,
            cam: CamState::Off,
            mic: true,
            paused: false,
            size: (0, 0),
            decoder: CamDecoder::new(),
            fresh: None,
            last_key_ask: None,
        }
    }
}

impl PeerView {
    /// The word of `peer` in the state answer.
    pub fn word(&self) -> &'static str {
        if self.paused && self.cam == CamState::On {
            "paused"
        } else {
            self.cam.as_str()
        }
    }

    /// A `state` of the other side.
    pub fn apply_state(&mut self, cam: CamState, mic: bool, w: u32, h: u32) {
        self.cam = cam;
        self.mic = mic;
        if cam == CamState::On {
            if w > 0 && h > 0 && self.size == (0, 0) {
                self.size = (w, h);
            }
        } else {
            self.forget_picture();
        }
    }

    fn forget_picture(&mut self) {
        self.fresh = None;
        self.paused = false;
        self.decoder.reset();
    }

    /// The call ended: no camera, no picture; the microphone reads "on" for the next call.
    pub fn end_call(&mut self) {
        self.cam = CamState::Off;
        self.mic = true;
        self.size = (0, 0);
        self.forget_picture();
        self.last_key_ask = None;
    }

    /// A control body of the other side. Returns the decoded control so the caller acts on
    /// `Key` (its own sender); `state`, `hello`, `pause`, `resume` are applied here.
    pub fn on_ctl(&mut self, raw: &[u8]) -> Option<Ctl> {
        let ctl = wire::decode_ctl(raw)?;
        match &ctl {
            Ctl::Hello { video, .. } => self.supported = *video,
            Ctl::State { cam, w, h } => self.apply_state(*cam, state_mic(raw), *w, *h),
            Ctl::Pause { .. } => self.paused = true,
            Ctl::Resume => self.paused = false,
            Ctl::Key => {}
        }
        Some(ctl)
    }

    /// A `sense.cam` payload. Returns true when the sender should be asked for a key frame now.
    pub fn on_frame(&mut self, payload: &[u8], now: Instant) -> bool {
        match self.decoder.decode(payload) {
            Decoded::Picture(p) => {
                // Frames may come before the `state` that says "on" (it follows the first frame).
                self.cam = CamState::On;
                self.paused = false;
                self.size = (p.width, p.height);
                self.fresh = Some(p);
                false
            }
            Decoded::NeedKey => {
                if key_ask_due(self.last_key_ask, now) {
                    self.last_key_ask = Some(now);
                    true
                } else {
                    false
                }
            }
            Decoded::Nothing => false,
        }
    }

    /// The latest picture once (RGBA); empty when there is no new one.
    pub fn take(&mut self) -> Vec<u8> {
        self.fresh.take().map(|p| p.data).unwrap_or_default()
    }
}

// ---- this side's camera (sending) ------------------------------------------------------------

/// What the camera thread leaves for the owner (never the encoded frames: they go straight on).
#[derive(Default)]
struct Shared {
    preview: Option<Arc<RgbaFrame>>,
    size: (u32, u32),
    lost: Option<CamError>,
}

struct OwnCam {
    state: CamState,
    sender: Option<CamSender>,
    starting: bool,
    shared: Arc<Mutex<Shared>>,
    profile: Profile,
    /// PR #182 Y-1: this start's sink may still send. Closed by every stop *before* the sender
    /// is handed off, so no frame leaves after "Kamerayı kapat".
    live: Arc<AtomicBool>,
    /// PR #182 O-1: counts starts and stops; a start whose number changed while the camera
    /// opened was cancelled ("kapat" pressed meanwhile) and does not turn the camera on.
    gen: u64,
    /// S15: `cam/on` / `cam/off` are written for this side (the Controller). The Host card's
    /// camera is logged by the `--server` connection (`HostLink`), not twice.
    log_side: Option<&'static str>,
}

impl Default for OwnCam {
    fn default() -> Self {
        OwnCam {
            state: CamState::Off,
            sender: None,
            starting: false,
            shared: Arc::new(Mutex::new(Shared::default())),
            profile: Profile::P1,
            live: Arc::new(AtomicBool::new(false)),
            gen: 0,
            log_side: None,
        }
    }
}

/// What a start hands to the camera thread: (start number, live flag, shared slot, old sender).
type Begun = (u64, Arc<AtomicBool>, Arc<Mutex<Shared>>, Option<CamSender>);

impl OwnCam {
    /// A new start: the old camera's sink goes quiet, fresh shared slot and live flag.
    fn begin(&mut self) -> Begun {
        self.live.store(false, Ordering::SeqCst);
        self.gen += 1;
        self.starting = true;
        self.live = Arc::new(AtomicBool::new(true));
        // A fresh shared slot: a late frame of the old camera does not show as the new one.
        self.shared = Arc::new(Mutex::new(Shared::default()));
        (
            self.gen,
            self.live.clone(),
            self.shared.clone(),
            self.sender.take(),
        )
    }

    /// Whether start `gen` is still wanted (no stop and no other start since).
    fn wanted(&self, gen: u64) -> bool {
        self.gen == gen
    }

    /// A lost camera (unplugged, taken over) becomes its error state; the sender is handed back
    /// to be stopped off this thread.
    fn check_lost(&mut self) -> Option<(CamError, Option<CamSender>)> {
        let lost = lock(&self.shared).lost.take()?;
        self.live.store(false, Ordering::SeqCst);
        if let (Some(side), CamState::On) = (self.log_side, self.state) {
            crate::sense::diag::kinds::cam_off(side, lost.state().as_str());
        }
        self.state = lost.state();
        Some((lost, self.sender.take()))
    }

    /// The word of `me` in the state answer. A camera held by the link (P3) stays `on`: its
    /// preview goes on locally (S15, Mac kamera); `me_paused` says nothing is sent.
    fn word(&self) -> &'static str {
        self.state.as_str()
    }

    /// S15: the link holds this camera (P3): previewed here, not sent.
    fn paused(&self) -> bool {
        self.state == CamState::On && self.profile == Profile::P3
    }

    /// S15 (Mac kamera): a camera that opens again, or a new call, never starts held by the
    /// link of before: P3 was sticky (the pacer moves only while the camera is on). P2 is
    /// what an unmeasured link gets; the pacer goes on from there.
    fn reset_profile(&mut self) {
        if self.profile == Profile::P3 {
            self.profile = Profile::P2;
        }
    }

    fn size(&self) -> (u32, u32) {
        if self.state == CamState::On {
            lock(&self.shared).size
        } else {
            (0, 0)
        }
    }

    fn take_preview(&self) -> Vec<u8> {
        if self.state != CamState::On {
            return Vec::new();
        }
        match lock(&self.shared).preview.take() {
            Some(f) => Arc::try_unwrap(f).map(|f| f.data).unwrap_or_else(|f| f.data.clone()),
            None => Vec::new(),
        }
    }

    /// Off: the sender is handed back to be stopped off this thread.
    fn off(&mut self, state: CamState) -> Option<CamSender> {
        // Y-1 / O-1: quiet first, then cancel an opening camera, then hand the sender off.
        self.live.store(false, Ordering::SeqCst);
        self.gen += 1;
        if let (Some(side), CamState::On) = (self.log_side, self.state) {
            crate::sense::diag::kinds::cam_off(side, "off");
        }
        self.state = state;
        let mut s = lock(&self.shared);
        s.preview = None;
        s.size = (0, 0);
        s.lost = None;
        drop(s);
        self.sender.take()
    }
}

fn lock<T>(m: &Mutex<T>) -> std::sync::MutexGuard<'_, T> {
    m.lock().unwrap_or_else(|e| e.into_inner())
}

/// Sense Remote (S15, Mac kamera): cameras of this process still closing. A camera opens only
/// after they closed: "Kamerayı kapat" hands the old camera to a stop thread, and a quick
/// "Kamerayı aç" opened a second capture session on the same device while the first one was
/// still stopping (macOS: light on, no picture). PR #182 D-3 waited only for a switch.
pub(crate) struct StopGate {
    closing: Mutex<u32>,
    cv: Condvar,
}

/// Leaves the gate when dropped (also when the stop thread could not start).
pub(crate) struct StopGuard<'a>(&'a StopGate);

impl Drop for StopGuard<'_> {
    fn drop(&mut self) {
        let mut n = lock(&self.0.closing);
        *n = n.saturating_sub(1);
        self.0.cv.notify_all();
    }
}

impl StopGate {
    pub(crate) const fn new() -> Self {
        StopGate {
            closing: Mutex::new(0),
            cv: Condvar::new(),
        }
    }

    pub(crate) fn enter(&self) -> StopGuard<'_> {
        *lock(&self.closing) += 1;
        StopGuard(self)
    }

    /// Waits until no camera is closing; false when `timeout` passed first.
    pub(crate) fn wait(&self, timeout: Duration) -> bool {
        let n = lock(&self.closing);
        match self.cv.wait_timeout_while(n, timeout, |n| *n > 0) {
            Ok((_, r)) => !r.timed_out(),
            Err(_) => false,
        }
    }
}

static CLOSING: StopGate = StopGate::new();
/// A start waits at most this for closing cameras (their stop gives up after `STOP_TIMEOUT`).
const CLOSING_WAIT: Duration = Duration::from_secs(3);

/// Before a camera opens: the cameras still closing in this process are closed.
fn wait_closing(side: &str) {
    if !CLOSING.wait(CLOSING_WAIT) {
        log::info!("sense camera ({}): old camera still closing, opening anyway", side);
    }
}

/// Stopping waits for the camera thread (at most 2 s): never on the caller's thread.
fn stop_later(sender: Option<CamSender>) {
    if let Some(s) = sender {
        let guard = CLOSING.enter();
        let _ = std::thread::Builder::new()
            .name("sense-camera-stop".to_owned())
            .spawn(move || {
                s.stop();
                drop(guard);
            });
    }
}

/// The sink of a camera: the preview and its size into `shared`, the encoded frame to
/// `on_encoded`, a lost camera to `shared` and `on_lost`.
/// Nothing passes once `live` is closed (PR #182 Y-1).
fn make_sink(
    shared: Arc<Mutex<Shared>>,
    live: Arc<AtomicBool>,
    mut on_encoded: Box<dyn FnMut(EncodedCam) + Send>,
    mut on_lost: Box<dyn FnMut(&CamError) + Send>,
) -> SenderSink {
    Box::new(move |ev| {
        if !live.load(Ordering::SeqCst) {
            return;
        }
        match ev {
            SenderEvent::Preview(frame) => {
                let mut s = lock(&shared);
                s.size = (frame.width, frame.height);
                s.preview = Some(frame);
            }
            SenderEvent::Encoded(e) => on_encoded(e),
            SenderEvent::Lost(e) => {
                crate::sense::diag::kinds::cam_error(e.kind());
                on_lost(&e);
                lock(&shared).lost = Some(e);
            }
        }
    })
}

/// Video seconds of a call: the time either camera was on.
#[derive(Debug, Default, Clone)]
pub struct VideoClock {
    since: Option<Instant>,
    secs: u64,
}

impl VideoClock {
    pub fn update(&mut self, on: bool, now: Instant) {
        match (on, self.since) {
            (true, None) => self.since = Some(now),
            (false, Some(t)) => {
                self.secs += now.saturating_duration_since(t).as_secs();
                self.since = None;
            }
            _ => {}
        }
    }

    /// Seconds so far (the running stretch included) and reset.
    pub fn finish(&mut self, now: Instant) -> u64 {
        self.update(false, now);
        std::mem::take(&mut self.secs)
    }
}

// =============================================================================================
// Host: the connection's gate (`src/server/connection.rs`)
// =============================================================================================

/// What the connection does with an outcome of [`HostLink`].
#[derive(Debug)]
pub enum HostOut {
    /// To the Controller. Camera frames go on the connection's queue (`inner.send`), where the
    /// 300 ms rule drops a late one; control messages too (they are small).
    Peer(Message),
    /// To this connection's CM (Host card).
    Cm(SenseCamIpc),
    /// An event of the connection's audit record (`post_conn_audit({"event": …})`, panel
    /// `AuditConnEvent`): `call/start {video}`, `call/end {secs, video_secs}`.
    Audit(Value),
}

/// Panel `CallSeq` upper bound.
const CALL_SEQ_MAX: u32 = 1_000_000;

/// `call/start` of the connection's audit record (panel `AuditConnEvent`, strictObject): only
/// these keys. Needs panel #127 (`call`); an older panel rejects the event.
pub fn call_start_event(call: u32) -> Value {
    json!({ "ev": "call/start", "video": false, "call": call.clamp(1, CALL_SEQ_MAX) })
}

/// `call/end`, same `call` number as its start.
pub fn call_end_event(call: u32, secs: u64, video_secs: u64) -> Value {
    json!({ "ev": "call/end", "call": call.clamp(1, CALL_SEQ_MAX), "secs": secs, "video_secs": video_secs })
}

/// PR #182 O-2: the call's Host camera is allowed only by an explicit `enable-camera = "Y"`
/// (written by the panel's envelope). Unset, or `access-mode = full`, does not open it.
pub fn camera_option_allows(value: &str) -> bool {
    value == "Y"
}

/// Internal control for the CM (never sent to the other side): the panel's camera permission.
pub fn cm_perm_json(allowed: bool) -> String {
    json!({ "t": "perm", "camera": allowed }).to_string()
}

/// Internal control for the CM: ghost mode on this Host (G-C3).
pub fn cm_ghost_json(on: bool) -> String {
    json!({ "t": "ghost", "on": on }).to_string()
}

/// One Host connection's call, kept by the `--server` connection.
#[derive(Debug)]
pub struct HostLink {
    /// The Controller said `hello` (v14): it can do video.
    peer_hello: bool,
    peer_relay: bool,
    call_since: Option<Instant>,
    /// This connection's call number (1, 2, …), the same on a call's `call/start` and `call/end`
    /// (panel `AuditConnEvent.call`, PR #127: each call is its own audit entry).
    calls: u32,
    video: VideoClock,
    /// The Host's camera as the CM reported it.
    own: CamState,
    /// PR #182 Y-1 (second guard): the CM said its camera is not on (off, error); its frames
    /// are dropped until it says `on` again.
    own_stopped: bool,
    own_size: (u32, u32),
    /// The Host's microphone (Host card mute, `sense-call-muted`).
    mic: bool,
    peer: CamState,
    allowed: bool,
    ghost: bool,
    pacer: Pacer,
    /// S15: the camera's grade follows the lowest round trip of the last 10 s.
    latency: LatencyFloor,
    drops: Drops,
}

impl Default for HostLink {
    fn default() -> Self {
        HostLink {
            peer_hello: false,
            peer_relay: false,
            call_since: None,
            calls: 0,
            video: VideoClock::default(),
            own: CamState::Off,
            own_stopped: false,
            own_size: (0, 0),
            mic: true,
            peer: CamState::Off,
            allowed: false,
            ghost: false,
            pacer: Pacer::new(Profile::P1),
            latency: LatencyFloor::default(),
            drops: Drops::default(),
        }
    }
}

impl HostLink {
    pub fn in_call(&self) -> bool {
        self.call_since.is_some()
    }

    pub fn peer_supported(&self) -> bool {
        self.peer_hello
    }

    pub fn own(&self) -> CamState {
        self.own
    }

    fn update_video(&mut self, now: Instant) {
        let on = self.own == CamState::On || self.peer == CamState::On;
        self.video.update(on, now);
    }

    fn own_state_msg(&self) -> Message {
        let (w, h) = if self.own == CamState::On {
            self.own_size
        } else {
            (0, 0)
        };
        state_message(self.own, self.mic, w, h)
    }

    /// The voice call was accepted (`active`) or ended. `allowed` = the panel's camera
    /// permission now, `ghost` = ghost mode on now.
    pub fn on_call(&mut self, active: bool, allowed: bool, ghost: bool, now: Instant) -> Vec<HostOut> {
        let mut out = Vec::new();
        if active == self.in_call() {
            return out;
        }
        if active {
            self.call_since = Some(now);
            self.video = VideoClock::default();
            self.mic = true;
            self.own = if allowed { CamState::Off } else { CamState::Blocked };
            self.own_stopped = false;
            self.own_size = (0, 0);
            self.peer = CamState::Off;
            self.allowed = allowed;
            self.ghost = ghost;
            self.pacer = Pacer::new(start_profile(self.peer_relay));
            self.calls = self.calls.saturating_add(1);
            // PR #182 D-2 / panel #127: `video` is always false; the panel marks a call
            // "görüntülü" only by `call/end.video_secs > 0` (a camera was really on).
            let video = false;
            crate::sense::diag::kinds::call_start(video);
            out.push(HostOut::Cm(SenseCamIpc::Ctl {
                json: cm_perm_json(allowed),
            }));
            out.push(HostOut::Cm(SenseCamIpc::Ctl {
                json: cm_ghost_json(ghost),
            }));
            if self.peer_hello {
                out.push(HostOut::Cm(SenseCamIpc::Ctl {
                    json: String::from_utf8_lossy(&wire::encode_ctl(&Ctl::hello())).into_owned(),
                }));
                out.push(HostOut::Cm(SenseCamIpc::Profile(profile_num(self.pacer.current()))));
                // The Controller's tile says "yetki yok" at once (G-E1).
                if !allowed {
                    out.push(HostOut::Peer(self.own_state_msg()));
                }
            }
            out.push(HostOut::Audit(call_start_event(self.calls)));
        } else {
            let secs = self
                .call_since
                .take()
                .map_or(0, |t| now.saturating_duration_since(t).as_secs());
            let video_secs = self.video.finish(now).min(secs);
            crate::sense::diag::kinds::call_end(secs, video_secs);
            // #193 / G-A3: the call is over, the Host camera goes off with it.
            out.push(HostOut::Cm(SenseCamIpc::Stop));
            out.push(HostOut::Audit(call_end_event(self.calls, secs, video_secs)));
            let before = self.own;
            self.own = CamState::Off;
            self.log_own(before);
            self.own_size = (0, 0);
            self.peer = CamState::Off;
            self.drops.flush(now, true);
        }
        out
    }

    /// A `sense.cam-ctl` of the Controller.
    pub fn on_peer_ctl(&mut self, raw: &[u8], now: Instant) -> Vec<HostOut> {
        let mut out = Vec::new();
        let Some(ctl) = wire::decode_ctl(raw) else {
            return out;
        };
        let forward = || SenseCamIpc::Ctl {
            json: String::from_utf8_lossy(raw).into_owned(),
        };
        match ctl {
            Ctl::Hello { video, .. } => {
                self.peer_hello = video;
                self.peer_relay = hello_relay(raw);
                if video {
                    out.push(HostOut::Cm(forward()));
                }
            }
            Ctl::State { cam, w, h } => {
                if !self.in_call() {
                    return out;
                }
                self.peer = cam;
                self.update_video(now);
                out.push(HostOut::Cm(SenseCamIpc::State {
                    cam: cam.as_str().to_owned(),
                    mic: if state_mic(raw) { "on" } else { "off" }.to_owned(),
                    w,
                    h,
                }));
            }
            Ctl::Key => {
                if self.in_call() && self.own == CamState::On {
                    out.push(HostOut::Cm(SenseCamIpc::Key));
                }
            }
            Ctl::Pause { .. } | Ctl::Resume => {
                if self.in_call() {
                    out.push(HostOut::Cm(forward()));
                }
            }
        }
        out
    }

    /// A `sense.cam` frame of the Controller: to the Host card only during the call and not in
    /// ghost mode (G-C3: the visitors at the Host's screen do not see the Controller).
    pub fn on_peer_frame(&mut self, payload: &[u8], now: Instant) -> Option<HostOut> {
        if !self.in_call() {
            self.drops.add("no_call");
            return None;
        }
        if self.ghost {
            self.drops.add("ghost");
            return None;
        }
        if payload.is_empty() || payload.len() > wire::MAX_FRAME_BYTES {
            return None;
        }
        if self.peer != CamState::On {
            self.peer = CamState::On;
            self.update_video(now);
        }
        Some(HostOut::Cm(SenseCamIpc::Frame {
            b64: crate::encode64(payload),
        }))
    }

    /// A message of the Host card. `allowed` = the panel's camera permission now.
    pub fn on_cm(&mut self, m: SenseCamIpc, allowed: bool, now: Instant) -> Vec<HostOut> {
        let mut out = self.on_permission(allowed, now);
        let before = self.own;
        match m {
            SenseCamIpc::Frame { b64 } => {
                if !self.in_call() {
                    self.drops.add("no_call");
                } else if !allowed {
                    // G-E1: the Host camera never leaves while the permission is off.
                    self.drops.add("blocked");
                } else if self.own_stopped {
                    // Y-1: a frame after "Kamerayı kapat" never reaches the Controller.
                    self.drops.add("stopped");
                } else if let Ok(bytes) = crate::decode64(b64.as_bytes()) {
                    if !bytes.is_empty() && bytes.len() <= wire::MAX_FRAME_BYTES {
                        if self.own != CamState::On {
                            self.own = CamState::On;
                            self.update_video(now);
                        }
                        out.push(HostOut::Peer(plugin_message(wire::ID_CAM, bytes)));
                    }
                }
            }
            SenseCamIpc::State { cam, w, h, .. } => {
                let cam = CamState::parse(&cam).unwrap_or(CamState::Off);
                self.own_stopped = cam != CamState::On;
                if cam == CamState::On && !allowed {
                    out.push(HostOut::Cm(SenseCamIpc::Stop));
                    self.own = CamState::Blocked;
                    self.own_stopped = true;
                    self.own_size = (0, 0);
                } else {
                    // S15: the Host camera opened again: not held by the link of before (the
                    // card opened it at P2 at worst, `cm_cam_start`).
                    if cam == CamState::On && self.own != CamState::On
                        && self.pacer.current() == Profile::P3
                    {
                        self.pacer = Pacer::new(Profile::P2);
                    }
                    self.own = cam;
                    self.own_size = (w, h);
                }
                self.update_video(now);
                if self.in_call() && self.peer_hello {
                    out.push(HostOut::Peer(self.own_state_msg()));
                }
            }
            // The Host card's decoder needs a key frame from the Controller.
            SenseCamIpc::Key => {
                if self.in_call() && self.peer == CamState::On {
                    out.push(HostOut::Peer(ctl_message(&Ctl::Key)));
                }
            }
            SenseCamIpc::Error(kind) => {
                if matches!(kind.as_str(), "none" | "denied" | "busy" | "open") {
                    crate::sense::diag::kinds::cam_error(&kind);
                }
            }
            // Only the connection sends these; from the CM they mean nothing.
            SenseCamIpc::Start { .. }
            | SenseCamIpc::Stop
            | SenseCamIpc::Profile(_)
            | SenseCamIpc::Ctl { .. } => {}
        }
        self.log_own(before);
        out
    }

    /// S15: `cam/on` / `cam/off` of the Host camera (the `--server` writes them; the Host card
    /// does not, so each change is one line).
    fn log_own(&self, before: CamState) {
        if before != CamState::On && self.own == CamState::On {
            crate::sense::diag::kinds::cam_on("host", profile_num(self.pacer.current()));
        } else if before == CamState::On && self.own != CamState::On {
            let why = if self.own == CamState::Off { "off" } else { self.own.as_str() };
            crate::sense::diag::kinds::cam_off("host", why);
        }
    }

    /// The panel's camera permission now (checked on every CM message and every second).
    pub fn on_permission(&mut self, allowed: bool, now: Instant) -> Vec<HostOut> {
        let mut out = Vec::new();
        if allowed == self.allowed {
            return out;
        }
        self.allowed = allowed;
        if !self.in_call() {
            return out;
        }
        let before = self.own;
        out.push(HostOut::Cm(SenseCamIpc::Ctl {
            json: cm_perm_json(allowed),
        }));
        if !allowed {
            if self.own == CamState::On {
                out.push(HostOut::Cm(SenseCamIpc::Stop));
            }
            self.own = CamState::Blocked;
            self.own_size = (0, 0);
        } else if self.own == CamState::Blocked {
            self.own = CamState::Off;
        }
        self.update_video(now);
        self.log_own(before);
        if self.peer_hello {
            out.push(HostOut::Peer(self.own_state_msg()));
        }
        out
    }

    /// Ghost mode on / off on this Host.
    pub fn on_ghost(&mut self, on: bool) -> Vec<HostOut> {
        if on == self.ghost {
            return Vec::new();
        }
        self.ghost = on;
        if !self.in_call() {
            return Vec::new();
        }
        vec![HostOut::Cm(SenseCamIpc::Ctl {
            json: cm_ghost_json(on),
        })]
    }

    /// The Host card's microphone off (`muted`) / on: the Controller's tile shows "sessiz".
    pub fn on_mute(&mut self, muted: bool) -> Vec<HostOut> {
        self.mic = !muted;
        if self.in_call() && self.peer_hello {
            vec![HostOut::Peer(self.own_state_msg())]
        } else {
            Vec::new()
        }
    }

    /// Every second: the Host camera's profile from the link (`latency_ms` measured by the
    /// connection, relay from the Controller's hello); P3 pauses it and tells the Controller.
    pub fn tick(&mut self, latency_ms: Option<u32>, now: Instant) -> Vec<HostOut> {
        self.drops.flush(now, false);
        if let Some(ms) = latency_ms {
            self.latency.push(ms, now);
        }
        let mut out = Vec::new();
        if !self.in_call() || self.own != CamState::On {
            return out;
        }
        let before = self.pacer.current();
        let floor = self.latency.floor(now);
        let p = self.pacer.update(
            LinkGrade::from_latency_ms(floor),
            self.peer_relay,
            None,
            now,
        );
        if p == before {
            return out;
        }
        crate::sense::diag::kinds::cam_profile("host", profile_num(before), profile_num(p), floor);
        out.push(HostOut::Cm(SenseCamIpc::Profile(profile_num(p))));
        if p == Profile::P3 {
            out.push(HostOut::Peer(ctl_message(&Ctl::Pause {
                why: "link".to_owned(),
            })));
        } else if before == Profile::P3 {
            out.push(HostOut::Peer(ctl_message(&Ctl::Resume)));
        }
        out
    }

    /// A Host camera frame was dropped in the connection queue (late).
    pub fn drop_late(&mut self) {
        self.drops.add("late");
    }

    #[cfg(test)]
    pub fn drops(&self) -> &Drops {
        &self.drops
    }
}

// =============================================================================================
// Host: the CM (Host card) side
// =============================================================================================

struct CmCall {
    call: bool,
    /// Panel camera permission as the connection told it; closed until told (G-E1).
    allowed: bool,
    ghost: bool,
    own: OwnCam,
    peer: PeerView,
}

impl Default for CmCall {
    fn default() -> Self {
        CmCall {
            call: false,
            allowed: false,
            ghost: false,
            own: OwnCam::default(),
            peer: PeerView::default(),
        }
    }
}

impl CmCall {
    fn me_word(&self) -> &'static str {
        if !self.allowed && self.own.state != CamState::On {
            CamState::Blocked.as_str()
        } else {
            self.own.word()
        }
    }
}

fn cm_calls() -> &'static Mutex<HashMap<i32, CmCall>> {
    static CALLS: OnceLock<Mutex<HashMap<i32, CmCall>>> = OnceLock::new();
    CALLS.get_or_init(|| Mutex::new(HashMap::new()))
}

fn to_conn(conn_id: i32, m: SenseCamIpc) {
    #[cfg(not(any(target_os = "android", target_os = "ios")))]
    crate::ui_cm_interface::sense_to_conn(conn_id, crate::ipc::Data::SenseCam(m));
    #[cfg(any(target_os = "android", target_os = "ios"))]
    let _ = (conn_id, m);
}

/// CM: the connection says the call was accepted (`Data::StartVoiceCall`) or ended.
pub fn cm_call(conn_id: i32, active: bool) {
    let stop = {
        let mut calls = lock(cm_calls());
        let c = calls.entry(conn_id).or_default();
        c.call = active;
        if active {
            c.own.reset_profile();
            None
        } else {
            c.peer.end_call();
            c.own.off(CamState::Off)
        }
    };
    stop_later(stop);
}

/// CM: the connection is gone.
pub fn cm_forget(conn_id: i32) {
    let removed = lock(cm_calls()).remove(&conn_id);
    if let Some(mut c) = removed {
        stop_later(c.own.off(CamState::Off));
    }
}

/// CM: a `Data::SenseCam` of the connection.
pub fn cm_from_conn(conn_id: i32, m: SenseCamIpc) {
    let now = Instant::now();
    let mut reply = None;
    let stop = {
        let mut calls = lock(cm_calls());
        let c = calls.entry(conn_id).or_default();
        let mut stop = None;
        match m {
            SenseCamIpc::Ctl { json } => {
                let v: Value = serde_json::from_str(&json).unwrap_or(Value::Null);
                match v.get("t").and_then(Value::as_str) {
                    Some("perm") => {
                        c.allowed = v.get("camera").and_then(Value::as_bool).unwrap_or(false);
                        if !c.allowed && c.own.state == CamState::On {
                            stop = c.own.off(CamState::Off);
                        }
                    }
                    Some("ghost") => {
                        c.ghost = v.get("on").and_then(Value::as_bool).unwrap_or(false);
                        if c.ghost {
                            c.peer.fresh = None;
                        }
                    }
                    _ => {
                        let _ = c.peer.on_ctl(json.as_bytes());
                    }
                }
            }
            SenseCamIpc::State { cam, mic, w, h } => {
                let cam = CamState::parse(&cam).unwrap_or(CamState::Off);
                c.peer.apply_state(cam, mic != "off", w, h);
            }
            SenseCamIpc::Frame { b64 } => {
                if c.call && !c.ghost {
                    if let Ok(bytes) = crate::decode64(b64.as_bytes()) {
                        if c.peer.on_frame(&bytes, now) {
                            reply = Some(SenseCamIpc::Key);
                        }
                    }
                }
            }
            SenseCamIpc::Key => {
                if let Some(s) = &c.own.sender {
                    s.request_key();
                }
            }
            SenseCamIpc::Profile(n) => {
                let p = profile_of_num(n);
                c.own.profile = p;
                if let Some(s) = &c.own.sender {
                    s.set_profile(p);
                }
            }
            SenseCamIpc::Stop => {
                if c.own.state == CamState::On || c.own.sender.is_some() {
                    stop = c.own.off(CamState::Off);
                }
            }
            SenseCamIpc::Start { .. } | SenseCamIpc::Error(_) => {}
        }
        stop
    };
    stop_later(stop);
    if let Some(r) = reply {
        to_conn(conn_id, r);
    }
}

/// `cm_sense_cam_start`: the Host card turns the Host camera on (or switches). `""` when on,
/// otherwise `no_call` | `blocked` | `busy` (already starting) | the camera error word.
pub fn cm_cam_start(conn_id: i32, device_id: &str) -> String {
    let (gen, live, shared, profile, old) = {
        let mut calls = lock(cm_calls());
        let Some(c) = calls.get_mut(&conn_id) else {
            return "no_call".to_owned();
        };
        if !c.call {
            return "no_call".to_owned();
        }
        if !c.allowed {
            return "blocked".to_owned();
        }
        if c.own.starting {
            return "busy".to_owned();
        }
        // S15: the Host camera opens again at P2 at worst (`HostLink` resets its pacer too).
        c.own.reset_profile();
        let (gen, live, shared, old) = c.own.begin();
        (gen, live, shared, c.own.profile, old)
    };
    // PR #182 D-3: the old camera is closed before the new one opens (one device may not be
    // opened twice); this waits on the caller's thread on purpose (FFI, not SyncReturn).
    if let Some(s) = old {
        s.stop();
    }
    wait_closing("host card");
    let sink = make_sink(
        shared,
        live.clone(),
        Box::new(move |e: EncodedCam| {
            to_conn(
                conn_id,
                SenseCamIpc::Frame {
                    b64: crate::encode64(&e.payload),
                },
            )
        }),
        Box::new(move |e: &CamError| {
            to_conn(
                conn_id,
                SenseCamIpc::State {
                    cam: e.state().as_str().to_owned(),
                    mic: "on".to_owned(),
                    w: 0,
                    h: 0,
                },
            )
        }),
    );
    let started = CamSender::start(device_id, profile, sink);
    let (answer, state) = {
        let mut calls = lock(cm_calls());
        match (calls.get_mut(&conn_id), started) {
            // O-1: "kapat" (or the call's end) came while the camera opened.
            (c, Ok(sender)) if !c.as_ref().is_some_and(|c| c.own.wanted(gen)) => {
                live.store(false, Ordering::SeqCst);
                if let Some(c) = c {
                    c.own.starting = false;
                }
                stop_later(Some(sender));
                return "stopped".to_owned();
            }
            (Some(c), Ok(sender)) if c.call && c.allowed => {
                c.own.starting = false;
                c.own.state = CamState::On;
                c.own.sender = Some(sender);
                let (w, h) = lock(&c.own.shared).size;
                (String::new(), SenseCamIpc::State {
                    cam: "on".to_owned(),
                    mic: "on".to_owned(),
                    w,
                    h,
                })
            }
            (c, Ok(sender)) => {
                // The call ended or the permission went while the camera opened.
                live.store(false, Ordering::SeqCst);
                if let Some(c) = c {
                    c.own.starting = false;
                }
                stop_later(Some(sender));
                return "no_call".to_owned();
            }
            (c, Err(e)) => {
                crate::sense::diag::kinds::cam_error(e.kind());
                log::info!("sense camera (host card): {}", e.kind());
                if let Some(c) = c {
                    c.own.starting = false;
                    if c.own.wanted(gen) {
                        c.own.state = e.state();
                    }
                }
                (e.kind().to_owned(), SenseCamIpc::State {
                    cam: e.state().as_str().to_owned(),
                    mic: "on".to_owned(),
                    w: 0,
                    h: 0,
                })
            }
        }
    };
    to_conn(conn_id, state);
    answer
}

/// `cm_sense_cam_stop`.
pub fn cm_cam_stop(conn_id: i32) -> String {
    let stop = {
        let mut calls = lock(cm_calls());
        let Some(c) = calls.get_mut(&conn_id) else {
            return String::new();
        };
        c.own.off(CamState::Off)
    };
    stop_later(stop);
    to_conn(
        conn_id,
        SenseCamIpc::State {
            cam: "off".to_owned(),
            mic: "on".to_owned(),
            w: 0,
            h: 0,
        },
    );
    String::new()
}

/// `cm_sense_cam_state`: `{"error":"no_call"}` outside a call (the card keeps its voice look).
pub fn cm_state_json(conn_id: i32) -> String {
    let (json, stop) = {
        let mut calls = lock(cm_calls());
        let Some(c) = calls.get_mut(&conn_id).filter(|c| c.call) else {
            return json!({ "error": "no_call" }).to_string();
        };
        let stop = c.own.check_lost().and_then(|(_, s)| s);
        let view = StateView {
            me: c.me_word(),
            me_paused: c.own.paused(),
            peer: c.peer.word(),
            peer_mic: c.peer.mic,
            peer_supported: c.peer.supported,
            peer_ghost: c.ghost,
            me_size: c.own.size(),
            peer_size: if c.ghost { (0, 0) } else { c.peer.size },
        };
        (view.to_json(), stop)
    };
    stop_later(stop);
    json
}

/// `cm_sense_cam_take`.
pub fn cm_take(conn_id: i32, who: &str) -> Vec<u8> {
    let mut calls = lock(cm_calls());
    let Some(c) = calls.get_mut(&conn_id).filter(|c| c.call) else {
        return Vec::new();
    };
    match who {
        "me" => c.own.take_preview(),
        "peer" if !c.ghost => c.peer.take(),
        _ => Vec::new(),
    }
}

// =============================================================================================
// Controller (session process, `src/client/io_loop.rs`)
// =============================================================================================

pub type Sid = u64;
type UiSender = hbb_common::tokio::sync::mpsc::UnboundedSender<crate::client::Data>;

struct CtrlCall {
    tx: UiSender,
    /// A "Kamerayı görüntüle" connection: only the Host camera's state and fps (O22).
    view: bool,
    view_fps: i32,
    hello_sent: bool,
    call_since: Option<Instant>,
    video: VideoClock,
    mic: bool,
    own: OwnCam,
    /// At most one encoded frame waits for the session (§3.2: a newer one replaces it).
    pending: Arc<Mutex<Option<EncodedCam>>>,
    peer: PeerView,
    /// S15: the Host's probes of the last 10 s; the camera follows the lowest.
    latency: LatencyFloor,
    pacer: Pacer,
}

impl CtrlCall {
    fn new(tx: UiSender, view: bool, host_supported: bool) -> Self {
        let mut peer = PeerView::default();
        peer.supported = host_supported;
        let mut own = OwnCam::default();
        own.log_side = Some("controller");
        CtrlCall {
            tx,
            view,
            view_fps: 0,
            hello_sent: false,
            call_since: None,
            video: VideoClock::default(),
            mic: true,
            own,
            pending: Arc::new(Mutex::new(None)),
            peer,
            latency: LatencyFloor::default(),
            pacer: Pacer::new(Profile::P1),
        }
    }

    fn update_video(&mut self, now: Instant) {
        let on = self.own.state == CamState::On || self.peer.cam == CamState::On;
        self.video.update(on, now);
    }

    fn own_state_msg(&self) -> Message {
        let (w, h) = self.own.size();
        state_message(self.own.state, self.mic, w, h)
    }
}

fn ctrl_calls() -> &'static Mutex<HashMap<Sid, CtrlCall>> {
    static CALLS: OnceLock<Mutex<HashMap<Sid, CtrlCall>>> = OnceLock::new();
    CALLS.get_or_init(|| Mutex::new(HashMap::new()))
}

/// Whether the Host offers the video call (`PeerInfo.platform_additions`).
pub fn host_offers_video(platform_additions: &str) -> bool {
    serde_json::from_str::<Value>(platform_additions)
        .ok()
        .and_then(|v| v.get(PEER_INFO_KEY).and_then(Value::as_bool))
        .unwrap_or(false)
}

/// The session logged in (`PeerInfo`). `view` = a "Kamerayı görüntüle" connection.
pub fn ctrl_open(sid: Sid, tx: UiSender, view: bool, platform_additions: &str) {
    let host_supported = !view && host_offers_video(platform_additions);
    let old = lock(ctrl_calls()).insert(sid, CtrlCall::new(tx, view, host_supported));
    if let Some(mut c) = old {
        stop_later(c.own.off(CamState::Off));
    }
}

/// The session's loop ended (or reconnects): the camera goes off with it (#193).
pub fn ctrl_close(sid: Sid) {
    let removed = lock(ctrl_calls()).remove(&sid);
    if let Some(mut c) = removed {
        if c.call_since.is_some() {
            let now = Instant::now();
            let secs = c
                .call_since
                .take()
                .map_or(0, |t| now.saturating_duration_since(t).as_secs());
            crate::sense::diag::kinds::call_end(secs, c.video.finish(now).min(secs));
        }
        stop_later(c.own.off(CamState::Off));
    }
}

/// The voice call was accepted (`active`) or ended on this session.
pub fn ctrl_call(sid: Sid, active: bool) {
    let now = Instant::now();
    let stop = {
        let mut calls = lock(ctrl_calls());
        let Some(c) = calls.get_mut(&sid) else {
            return;
        };
        if c.view || active == c.call_since.is_some() {
            return;
        }
        if active {
            c.call_since = Some(now);
            c.video = VideoClock::default();
            c.mic = true;
            // S15: a new call never starts held by the last call's link (P3 was sticky).
            c.own.reset_profile();
            c.pacer = Pacer::new(c.own.profile);
            crate::sense::diag::kinds::call_start(c.peer.supported);
            None
        } else {
            let secs = c
                .call_since
                .take()
                .map_or(0, |t| now.saturating_duration_since(t).as_secs());
            crate::sense::diag::kinds::call_end(secs, c.video.finish(now).min(secs));
            c.peer.end_call();
            *lock(&c.pending) = None;
            c.own.off(CamState::Off)
        }
    };
    stop_later(stop);
}

/// A `sense.cam-ctl` of the Host. Returns messages to send back.
pub fn ctrl_on_ctl(sid: Sid, raw: &[u8]) -> Vec<Message> {
    let mut calls = lock(ctrl_calls());
    let Some(c) = calls.get_mut(&sid) else {
        return Vec::new();
    };
    if c.view {
        // O22: the Host camera's state on a "Kamerayı görüntüle" connection.
        if let Some(Ctl::State { cam, .. }) = wire::decode_ctl(raw) {
            c.peer.cam = cam;
        }
        return Vec::new();
    }
    if c.call_since.is_none() {
        // Outside a call only `hello` counts (G8: nothing of a camera outside a call).
        if let Some(Ctl::Hello { video, .. }) = wire::decode_ctl(raw) {
            c.peer.supported = video;
        }
        return Vec::new();
    }
    let now = Instant::now();
    if let Some(Ctl::Key) = c.peer.on_ctl(raw) {
        if let Some(s) = &c.own.sender {
            s.request_key();
        }
    }
    c.update_video(now);
    Vec::new()
}

/// A `sense.cam` of the Host. Returns messages to send back (a key frame request).
pub fn ctrl_on_frame(sid: Sid, payload: &[u8]) -> Vec<Message> {
    let mut calls = lock(ctrl_calls());
    let Some(c) = calls.get_mut(&sid) else {
        return Vec::new();
    };
    if c.view || c.call_since.is_none() {
        // G8: outside a call a frame is dropped.
        return Vec::new();
    }
    let now = Instant::now();
    let ask = c.peer.on_frame(payload, now);
    c.update_video(now);
    if ask {
        vec![ctl_message(&Ctl::Key)]
    } else {
        Vec::new()
    }
}

/// `Data::SenseCam` reached the session loop: the waiting frame (unless late) and, when the
/// camera was lost, its state.
pub fn ctrl_pump(sid: Sid) -> Vec<Message> {
    let mut out = Vec::new();
    let stop = {
        let mut calls = lock(ctrl_calls());
        let Some(c) = calls.get_mut(&sid) else {
            return out;
        };
        let pending = lock(&c.pending).take();
        if let Some(e) = pending {
            if c.call_since.is_some() && c.own.state == CamState::On {
                if e.age().as_millis() <= LATE_MS {
                    out.push(plugin_message(wire::ID_CAM, e.payload));
                } else {
                    crate::sense::diag::kinds::cam_drop("late", 1);
                }
            }
        }
        match c.own.check_lost() {
            Some((_, stop)) => {
                if c.call_since.is_some() {
                    out.push(c.own_state_msg());
                }
                c.update_video(Instant::now());
                stop
            }
            None => None,
        }
    };
    stop_later(stop);
    out
}

/// The Host's delay probe (`TestDelay.last_delay`, ms).
pub fn ctrl_on_delay(sid: Sid, ms: u32) {
    if let Some(c) = lock(ctrl_calls()).get_mut(&sid) {
        c.latency.push(ms, Instant::now());
    }
}

/// Every second from the session loop: the hello once (with the path), the camera's profile
/// (pause / resume to the Host), the fps of a "Kamerayı görüntüle" connection.
pub fn ctrl_tick(sid: Sid, direct: bool, fps: i32) -> Vec<Message> {
    let mut out = Vec::new();
    let mut calls = lock(ctrl_calls());
    let Some(c) = calls.get_mut(&sid) else {
        return out;
    };
    if c.view {
        c.view_fps = fps.max(0);
        return out;
    }
    if !c.hello_sent {
        c.hello_sent = true;
        out.push(plugin_message(wire::ID_CTL, hello_body(!direct)));
    }
    if c.call_since.is_none() || c.own.state != CamState::On {
        return out;
    }
    let before = c.pacer.current();
    let now = Instant::now();
    let floor = c.latency.floor(now);
    let p = c.pacer.update(LinkGrade::from_latency_ms(floor), !direct, None, now);
    if p != before {
        crate::sense::diag::kinds::cam_profile(
            "controller",
            profile_num(before),
            profile_num(p),
            floor,
        );
        c.own.profile = p;
        if let Some(s) = &c.own.sender {
            s.set_profile(p);
        }
        if p == Profile::P3 {
            out.push(ctl_message(&Ctl::Pause {
                why: "link".to_owned(),
            }));
        } else if before == Profile::P3 {
            out.push(ctl_message(&Ctl::Resume));
        }
    }
    out
}

/// The microphone of this computer went off (`muted`) / on during a call: every session in a
/// call tells its Host (G-B3). The microphone itself is the voice call's (`chat_file`).
pub fn ctrl_on_mute(muted: bool) {
    let mut calls = lock(ctrl_calls());
    for c in calls.values_mut() {
        if c.call_since.is_some() {
            c.mic = !muted;
            if c.peer.supported {
                let _ = c.tx.send(crate::client::Data::Message(c.own_state_msg()));
            }
        }
    }
}

/// `session_sense_cam_start`: the Controller turns its camera on (or switches). `""` when on,
/// otherwise `no_call` | `peer_old` | `busy` (already starting) | the camera error word.
pub fn ctrl_cam_start(sid: Sid, device_id: &str) -> String {
    let (gen, live, shared, profile, old, pending, tx) = {
        let mut calls = lock(ctrl_calls());
        let Some(c) = calls.get_mut(&sid) else {
            return "no_call".to_owned();
        };
        if c.view || c.call_since.is_none() {
            return "no_call".to_owned();
        }
        if !c.peer.supported {
            return "peer_old".to_owned();
        }
        if c.own.starting {
            return "busy".to_owned();
        }
        // S15: a camera that opens again starts at P2 at worst; the pacer goes on from there.
        if c.own.profile == Profile::P3 || c.pacer.current() == Profile::P3 {
            c.own.reset_profile();
            c.pacer = Pacer::new(c.own.profile);
        }
        let (gen, live, shared, old) = c.own.begin();
        (
            gen,
            live,
            shared,
            c.own.profile,
            old,
            c.pending.clone(),
            c.tx.clone(),
        )
    };
    if let Some(s) = old {
        s.stop();
    }
    wait_closing("controller");
    let tx_lost = tx.clone();
    let sink = make_sink(
        shared,
        live.clone(),
        Box::new(move |e: EncodedCam| {
            let was_empty = lock(&pending).replace(e).is_none();
            if was_empty {
                let _ = tx.send(crate::client::Data::SenseCam);
            }
        }),
        Box::new(move |_e: &CamError| {
            let _ = tx_lost.send(crate::client::Data::SenseCam);
        }),
    );
    let started = CamSender::start(device_id, profile, sink);
    let mut calls = lock(ctrl_calls());
    match (calls.get_mut(&sid), started) {
        // O-1: "kapat" (or the call's end) came while the camera opened.
        (c, Ok(sender)) if !c.as_ref().is_some_and(|c| c.own.wanted(gen)) => {
            live.store(false, Ordering::SeqCst);
            if let Some(c) = c {
                c.own.starting = false;
            }
            stop_later(Some(sender));
            "stopped".to_owned()
        }
        (Some(c), Ok(sender)) if c.call_since.is_some() => {
            c.own.starting = false;
            crate::sense::diag::kinds::cam_on("controller", profile_num(c.own.profile));
            c.own.state = CamState::On;
            c.own.sender = Some(sender);
            c.update_video(Instant::now());
            let _ = c.tx.send(crate::client::Data::Message(c.own_state_msg()));
            String::new()
        }
        (c, Ok(sender)) => {
            live.store(false, Ordering::SeqCst);
            if let Some(c) = c {
                c.own.starting = false;
            }
            stop_later(Some(sender));
            "no_call".to_owned()
        }
        (c, Err(e)) => {
            crate::sense::diag::kinds::cam_error(e.kind());
            log::info!("sense camera (controller): {}", e.kind());
            if let Some(c) = c {
                c.own.starting = false;
                if c.own.wanted(gen) {
                    c.own.state = e.state();
                    if c.call_since.is_some() {
                        let _ = c.tx.send(crate::client::Data::Message(c.own_state_msg()));
                    }
                }
            }
            e.kind().to_owned()
        }
    }
}

/// `session_sense_cam_stop`.
pub fn ctrl_cam_stop(sid: Sid) -> String {
    let stop = {
        let mut calls = lock(ctrl_calls());
        let Some(c) = calls.get_mut(&sid) else {
            return String::new();
        };
        let stop = c.own.off(CamState::Off);
        *lock(&c.pending) = None;
        c.update_video(Instant::now());
        if c.call_since.is_some() && c.peer.supported {
            let _ = c.tx.send(crate::client::Data::Message(c.own_state_msg()));
        }
        stop
    };
    stop_later(stop);
    String::new()
}

/// `session_sense_cam_state`. A "Kamerayı görüntüle" connection answers
/// `{"view": true, "cam": "on" | "off" | "none" | "denied" | "busy", "fps": n}` (O22: KG reads the
/// Host camera's state and fps); outside a call `{"error":"no_call"}`.
pub fn ctrl_state_json(sid: Sid) -> String {
    let (json, stop) = {
        let mut calls = lock(ctrl_calls());
        let Some(c) = calls.get_mut(&sid) else {
            return json!({ "error": "no_session" }).to_string();
        };
        if c.view {
            return view_state_json(c.peer.cam, c.view_fps);
        }
        if c.call_since.is_none() {
            return json!({ "error": "no_call" }).to_string();
        }
        let stop = c.own.check_lost().and_then(|(_, s)| s);
        let view = StateView {
            me: c.own.word(),
            me_paused: c.own.paused(),
            peer: c.peer.word(),
            peer_mic: c.peer.mic,
            peer_supported: c.peer.supported,
            peer_ghost: false,
            me_size: c.own.size(),
            peer_size: c.peer.size,
        };
        (view.to_json(), stop)
    };
    stop_later(stop);
    json
}

/// The O22 answer of a "Kamerayı görüntüle" connection. `cam` is what the Host last said (`on`
/// until it says otherwise); `cam_denied` / `cam_busy` are the two KG asks for.
pub fn view_state_json(cam: CamState, fps: i32) -> String {
    let cam = if cam == CamState::Off { CamState::On } else { cam };
    json!({ "view": true, "cam": cam.as_str(), "fps": fps.max(0) }).to_string()
}

/// `session_sense_cam_take`.
pub fn ctrl_take(sid: Sid, who: &str) -> Vec<u8> {
    let mut calls = lock(ctrl_calls());
    let Some(c) = calls.get_mut(&sid).filter(|c| c.call_since.is_some()) else {
        return Vec::new();
    };
    match who {
        "me" => c.own.take_preview(),
        "peer" => c.peer.take(),
        _ => Vec::new(),
    }
}

// =============================================================================================
// "Kamerayı görüntüle" (O22): the Host camera's error for the Controller
// =============================================================================================

fn view_error() -> &'static Mutex<Option<(CamError, Instant)>> {
    static ERR: OnceLock<Mutex<Option<(CamError, Instant)>>> = OnceLock::new();
    ERR.get_or_init(|| Mutex::new(None))
}

/// Host video service: the camera of a "Kamerayı görüntüle" connection failed with `text`.
pub fn note_view_camera_error(text: &str) {
    let e = super::capture::classify_error(text);
    *lock(view_error()) = Some((e, Instant::now()));
}

/// The state a "Kamerayı görüntüle" connection should tell now: the fresh error, else `On`.
pub fn view_camera_state(now: Instant) -> CamState {
    view_state_at(lock(view_error()).as_ref(), now)
}

pub fn view_state_at(err: Option<&(CamError, Instant)>, now: Instant) -> CamState {
    match err {
        Some((e, at)) if now.saturating_duration_since(*at) < VIEW_ERROR_FRESH => e.state(),
        _ => CamState::On,
    }
}

/// Host connection, every second on a "Kamerayı görüntüle" connection: the state message when it
/// changed since `sent` (the first one only when it is an error).
pub fn view_camera_update(sent: &mut Option<CamState>, now: Instant) -> Option<Message> {
    let state = view_camera_state(now);
    view_update_from(sent, state)
}

pub fn view_update_from(sent: &mut Option<CamState>, state: CamState) -> Option<Message> {
    if *sent == Some(state) || (sent.is_none() && state == CamState::On) {
        return None;
    }
    *sent = Some(state);
    Some(state_message(state, true, 0, 0))
}

#[cfg(test)]
#[path = "link_tests.rs"]
mod tests;
