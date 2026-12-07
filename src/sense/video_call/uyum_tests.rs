// Sense Remote (Sürüm 14, TS14): the call's compatibility matrix v13 <-> v14, network throttling,
// "no camera in the recording" and the rollback floor, as tests that need no camera and no
// network. Plan: İnşa planı v2 §5 (layer 3), yol haritası v3 Q7 / O11 / S5.
//
// Shared sources (panel repo `packages/shared/test-vectors/uyum-matrisi-v1.json`, copy in
// `src/sense/testdata/`, same SHA-256; `tools/e2e/kisma-profilleri.json`, also read by the throttle
// scripts) keep the two sides from drifting.

use super::{
    link::{
        call_end_event, call_start_event, host_offers_video, hello_body, state_mic, HostLink,
        HostOut, LATE_MS, PEER_INFO_KEY,
    },
    pace::{self, LinkGrade, Pacer, Profile, LATENCY_BAD_MS, LATENCY_WAVY_MS, RAISE_AFTER},
    wire::{self, CamState, Ctl},
};
use crate::ipc::SenseCamIpc;
use serde_json::{json, Value};
use std::time::{Duration, Instant};

const MATRIX: &str = include_str!("../testdata/uyum-matrisi-v1.json");
const THROTTLE: &str = include_str!("../../../tools/e2e/kisma-profilleri.json");

fn matrix() -> Value {
    serde_json::from_str(MATRIX).unwrap()
}

fn audits(out: &[HostOut]) -> Vec<&Value> {
    out.iter()
        .filter_map(|o| match o {
            HostOut::Audit(v) => Some(v),
            _ => None,
        })
        .collect()
}

fn peers(out: &[HostOut]) -> usize {
    out.iter().filter(|o| matches!(o, HostOut::Peer(_))).count()
}

fn cm_ctl_has(out: &[HostOut], needle: &str) -> bool {
    out.iter()
        .any(|o| matches!(o, HostOut::Cm(SenseCamIpc::Ctl { json }) if json.contains(needle)))
}

fn cm_profile(out: &[HostOut]) -> Option<u8> {
    out.iter().find_map(|o| match o {
        HostOut::Cm(SenseCamIpc::Profile(p)) => Some(*p),
        _ => None,
    })
}

// ---- 1. audit events: what a v14 client sends is what the panel (after PR #127) takes ----------

#[test]
fn v14_audit_events_are_exactly_the_vector_shapes() {
    let m = matrix();
    let events: Vec<&Value> = m["audit_events"]
        .as_array()
        .unwrap()
        .iter()
        .filter(|r| r["client"] == "v14" && r["panel_accepts"] == true)
        .map(|r| &r["event"])
        .collect();
    assert!(!events.is_empty());
    for built in [call_start_event(1), call_end_event(1, 100, 30), call_start_event(2)] {
        assert!(events.iter().any(|e| **e == built), "not in the vector: {built}");
    }
}

#[test]
fn v14_call_events_carry_a_call_number_and_only_panel_keys() {
    // The panel's strictObject takes exactly these keys; one more and an older panel drops the
    // event (rule: panel first, then client).
    for (ev, keys) in [
        (call_start_event(7), &["ev", "video", "call"][..]),
        (call_end_event(7, 5, 0), &["ev", "call", "secs", "video_secs"][..]),
    ] {
        let mut got: Vec<&str> = ev.as_object().unwrap().keys().map(String::as_str).collect();
        got.sort_unstable();
        let mut want = keys.to_vec();
        want.sort_unstable();
        assert_eq!(got, want);
        assert!(ev["call"].as_u64().unwrap() >= 1);
    }
    // `video` is always false (the panel marks "görüntülü" by `video_secs > 0`, D-2).
    assert_eq!(call_start_event(1)["video"], false);
    // Out of range numbers are clamped into the panel's 1..=1_000_000.
    assert_eq!(call_start_event(0)["call"], 1);
    assert_eq!(call_start_event(u32::MAX)["call"], 1_000_000);
}

// ---- 2. the call, v13 <-> v14 ------------------------------------------------------------------

#[test]
fn v14_controller_sees_a_v13_host_as_no_video() {
    // A v13 Host never put `sense_video_call` into `PeerInfo.platform_additions`.
    assert!(!host_offers_video(""));
    assert!(!host_offers_video("{}"));
    assert!(!host_offers_video(r#"{"some_other_key":true}"#));
    assert!(!host_offers_video("not json"));
    assert!(!host_offers_video(&json!({ PEER_INFO_KEY: "yes" }).to_string()));
    assert!(host_offers_video(&json!({ PEER_INFO_KEY: true }).to_string()));
}

#[test]
fn v13_controller_gets_a_voice_call_only_from_a_v14_host() {
    // A v13 Controller never says `hello`: the v14 Host keeps the call a voice call (G-E5).
    let now = Instant::now();
    for allowed in [true, false] {
        let mut link = HostLink::default();
        assert!(!link.peer_supported());
        let out = link.on_call(true, allowed, false, now);
        assert_eq!(peers(&out), 0, "nothing to a Controller that did not say hello");
        assert!(!cm_ctl_has(&out, "\"hello\""), "no hello for the card");
        assert_eq!(cm_profile(&out), None, "no camera profile either");
        // The call itself is still audited, with its number.
        let a = audits(&out);
        assert_eq!(a.len(), 1);
        assert_eq!(*a[0], call_start_event(1));
        let end = link.on_call(false, allowed, false, now + Duration::from_secs(3));
        assert!(end.iter().any(|o| matches!(o, HostOut::Cm(SenseCamIpc::Stop))));
        assert_eq!(*audits(&end)[0], call_end_event(1, 3, 0));
    }
}

#[test]
fn v14_to_v14_call_numbers_hello_and_profile() {
    let now = Instant::now();
    let mut link = HostLink::default();
    let out = link.on_peer_ctl(&hello_body(false), now);
    assert!(link.peer_supported());
    assert!(cm_ctl_has(&out, "\"hello\""));

    let out = link.on_call(true, true, false, now);
    assert!(cm_ctl_has(&out, "\"hello\""), "the card learns the Controller can do video");
    assert_eq!(cm_profile(&out), Some(1), "direct path starts at P1");
    assert_eq!(*audits(&out)[0], call_start_event(1));
    let out = link.on_call(false, true, false, now + Duration::from_secs(10));
    assert_eq!(*audits(&out)[0], call_end_event(1, 10, 0));

    // Second call of the same connection: its own number, the same on start and end.
    let out = link.on_call(true, true, false, now + Duration::from_secs(20));
    assert_eq!(*audits(&out)[0], call_start_event(2));
    let out = link.on_call(false, true, false, now + Duration::from_secs(25));
    assert_eq!(*audits(&out)[0], call_end_event(2, 5, 0));
}

#[test]
fn v14_relay_hello_starts_the_host_camera_at_p2() {
    let now = Instant::now();
    let mut link = HostLink::default();
    link.on_peer_ctl(&hello_body(true), now);
    let out = link.on_call(true, true, false, now);
    assert_eq!(cm_profile(&out), Some(2), "through the relay the camera starts small (tr1 quota)");
}

#[test]
fn control_messages_of_any_version_never_crash_and_unknown_ones_are_ignored() {
    // A future or broken body is dropped silently (older/newer peer).
    assert_eq!(wire::decode_ctl(br#"{"v":1,"t":"zoom"}"#), None);
    assert_eq!(wire::decode_ctl(br#"{"v":1,"t":"state","cam":"hologram"}"#), None);
    assert_eq!(wire::decode_ctl(br#"{"t":"key"}"#), None, "no version");
    assert_eq!(wire::decode_ctl(br#"{"v":0,"t":"key"}"#), None);
    assert_eq!(wire::decode_ctl(b"nope"), None);
    assert_eq!(wire::decode_ctl(&vec![b' '; wire::MAX_CTL_BYTES + 1]), None);
    // A newer version with known `t` and extra fields still reads (forward compatible).
    let v15 = br#"{"v":2,"t":"state","cam":"on","w":640,"h":360,"mic":"off","extra":{"a":1}}"#;
    assert_eq!(
        wire::decode_ctl(v15),
        Some(Ctl::State { cam: CamState::On, w: 640, h: 360 })
    );
    assert!(!state_mic(v15));
    // The wire GÖR-K shipped (state without `mic`) reads as "microphone on".
    assert!(state_mic(br#"{"v":1,"t":"state","cam":"on","w":640,"h":360}"#));
}

#[test]
fn an_old_peers_unknown_message_leaves_the_view_unchanged() {
    use super::link::PeerView;
    let mut view = PeerView::default();
    assert!(view.on_ctl(br#"{"v":1,"t":"zoom"}"#).is_none());
    assert_eq!(view.cam, CamState::Off);
    assert!(view.on_ctl(br#"{"v":1,"t":"state","cam":"on","w":640,"h":360}"#).is_some());
    assert_eq!(view.cam, CamState::On);
    assert!(view.mic);
    assert!(view.on_ctl(br#"{"v":1,"t":"zoom"}"#).is_none());
    assert_eq!(view.cam, CamState::On, "an unknown message does not reset the state");
}

// ---- 3. network throttling (profiles shared with tools/e2e/ag-kisma.*) -------------------------

#[test]
fn latency_limits_are_the_single_150_300() {
    assert_eq!((LATENCY_WAVY_MS, LATENCY_BAD_MS), (150, 300));
    assert_eq!(LATE_MS, 300);
    let g = LinkGrade::from_latency_ms;
    assert_eq!(g(Some(0)), LinkGrade::Good);
    assert_eq!(g(Some(149)), LinkGrade::Good);
    assert_eq!(g(Some(150)), LinkGrade::Wavy);
    assert_eq!(g(Some(299)), LinkGrade::Wavy);
    assert_eq!(g(Some(300)), LinkGrade::Bad);
    assert_eq!(g(None), LinkGrade::Wavy, "not measured yet starts small");
}

#[test]
fn throttle_profiles_ask_for_the_expected_camera_profile() {
    let v: Value = serde_json::from_str(THROTTLE).unwrap();
    let list = v["profiller"].as_array().unwrap();
    assert!(list.len() >= 6);
    for p in list {
        let rtt = p["rtt_ms"].as_u64().unwrap() as u32;
        let relay = p["aktarma"].as_bool().unwrap();
        let grade = LinkGrade::from_latency_ms(Some(rtt));
        let got = match pace::target(grade, relay, None) {
            Profile::P1 => "P1",
            Profile::P2 => "P2",
            Profile::P3 => "P3",
        };
        assert_eq!(got, p["beklenen"].as_str().unwrap(), "profile {}", p["ad"]);
    }
}

#[test]
fn a_throttled_call_goes_down_at_once_and_up_after_ten_seconds() {
    let t0 = Instant::now();
    let at = |s: f64| t0 + Duration::from_secs_f64(s);
    let mut pacer = Pacer::new(Profile::P1);
    let step = |p: &mut Pacer, s: f64, ms: u32| {
        p.update(LinkGrade::from_latency_ms(Some(ms)), false, None, at(s))
    };
    assert_eq!(step(&mut pacer, 0.0, 40), Profile::P1);
    assert_eq!(step(&mut pacer, 1.0, 180), Profile::P2, "wavy: down at once");
    assert_eq!(step(&mut pacer, 2.0, 400), Profile::P3, "bad: camera stops, screen first");
    // The link is good again: nothing changes for 10 s, then back to P1.
    assert_eq!(step(&mut pacer, 3.0, 40), Profile::P3);
    assert_eq!(step(&mut pacer, 12.9, 40), Profile::P3, "9.9 s is not enough");
    assert_eq!(RAISE_AFTER, Duration::from_secs(10));
    assert_eq!(step(&mut pacer, 13.0, 40), Profile::P1, "10 s held");
}

#[test]
fn relay_never_rises_above_p2_and_a_busy_screen_takes_the_whole_link() {
    let t0 = Instant::now();
    let mut pacer = Pacer::new(super::link::start_profile(true));
    assert_eq!(pacer.current(), Profile::P2);
    for s in [0u64, 15, 60, 600] {
        let p = pacer.update(LinkGrade::Good, true, None, t0 + Duration::from_secs(s));
        assert_eq!(p, Profile::P2, "relay stays at P2 however good the link");
    }
    // Host sender: screen fps below half its target → camera stops.
    assert_eq!(pace::target(LinkGrade::Good, false, Some(0.49)), Profile::P3);
    assert_eq!(pace::target(LinkGrade::Good, false, Some(0.5)), Profile::P1);
    assert_eq!(pace::target(LinkGrade::Good, false, Some(f32::NAN)), Profile::P1);
}

// ---- 4. no camera in the session recording -----------------------------------------------------

/// The camera's frames are `Misc.plugin_request` messages (`sense.cam`), not the session's
/// `VideoFrame`s, and nothing in the call's code can reach the recorder, a file or the log.
/// These source guards keep a later change from wiring them together (G8; fizibilite §2.3-4).
#[test]
fn no_call_code_can_reach_the_recorder_or_a_file() {
    let files: [(&str, &str); 7] = [
        ("link.rs", include_str!("link.rs")),
        ("capture.rs", include_str!("capture.rs")),
        ("decode.rs", include_str!("decode.rs")),
        ("encode.rs", include_str!("encode.rs")),
        ("pace.rs", include_str!("pace.rs")),
        ("wire.rs", include_str!("wire.rs")),
        ("view_cam.rs", include_str!("view_cam.rs")),
    ];
    let forbidden = [
        "record_sense",
        "scrap::record",
        "Recorder",
        "RecorderContext",
        "std::fs::File",
        "File::create",
        "fs::write",
        "OpenOptions",
    ];
    for (name, src) in files {
        for word in forbidden {
            // Comments may talk about the recording (they state the rule); code may not.
            let hit = src
                .lines()
                .filter(|l| !l.trim_start().starts_with("//"))
                .any(|l| l.contains(word));
            assert!(!hit, "{name} mentions `{word}` in code");
        }
    }
}

#[test]
fn camera_frames_are_consumed_by_the_call_and_never_forwarded_to_the_video_handler() {
    let io = include_str!("../../client/io_loop.rs");
    let start = io
        .find("crate::sense::video_call::link::is_call_id(&p.id)")
        .expect("the call's plugin_request arm is gone from io_loop");
    let rest = &io[start..];
    // The arm ends where the next `plugin_request` arm starts.
    let end = rest
        .find("Some(misc::Union::PluginRequest(p))")
        .unwrap_or(rest.len().min(1500));
    let arm = &rest[..end];
    assert!(arm.contains("ctrl_on_frame"), "the arm must hand the frame to the call");
    for word in ["record", "handle_video", "video_sender", "VideoHandler", "decoder"] {
        assert!(!arm.contains(word), "io_loop arm for sense.cam mentions `{word}`");
    }
    // The recorder module knows nothing of the call, and the recorder's file code knows nothing of `sense.cam`.
    let rec = include_str!("../recording.rs");
    assert!(!rec.contains("video_call") && !rec.contains("sense.cam"));
    let scrap = include_str!("../../../libs/scrap/src/common/record_sense.rs");
    assert!(!scrap.contains("sense.cam") && !scrap.contains("video_call"));
}

#[test]
fn the_call_sizes_cannot_be_a_recording_stream() {
    // A recording is the Host screen's own size; the camera tile is 640x360 or 320x180 at most.
    for p in [Profile::P1, Profile::P2] {
        let (w, h) = p.size().unwrap();
        assert!(w <= 640 && h <= 360);
    }
    assert!(Profile::P3.size().is_none());
    assert!(wire::MAX_FRAME_BYTES <= 256 * 1024);
}

// ---- 5. rollback floor (Q7) --------------------------------------------------------------------

#[test]
fn rollback_floor_matches_the_panel_and_the_v14_gate() {
    use crate::sense::update::rollback::{target_ok, ROLLBACK_FLOOR};
    let m = matrix();
    let in_tree = m["rollback"]["floor_in_tree"].as_u64().unwrap() as u32;
    let needed = m["rollback"]["floor_required_for_v14_release"].as_u64().unwrap() as u32;
    // Both repos carry the same floor (the vector's `floor_in_tree` is what the panel has).
    assert_eq!(ROLLBACK_FLOOR, in_tree);
    assert_eq!(needed, 14);
    assert!(ROLLBACK_FLOOR <= needed);
    // The dry-run path (D13-1): installed v14, target v13 is allowed only while the floor is 13;
    // once the floor is 14 a v14 computer can not go back to v13 (v13 has the #190 hole).
    assert_eq!(target_ok(13, 14), ROLLBACK_FLOOR <= 13);
    assert!(!target_ok(ROLLBACK_FLOOR - 1, 14));
    assert!(!target_ok(14, 14), "not older");
}
