// Sense Remote (Sürüm 14, GÖR-B): the call link's rules without a camera (YH S5 O11 G8, O22).

use super::*;
use std::time::{Duration, Instant};

fn peer_msgs(out: &[HostOut]) -> Vec<&Message> {
    out.iter()
        .filter_map(|o| match o {
            HostOut::Peer(m) => Some(m),
            _ => None,
        })
        .collect()
}

fn cm_msgs(out: &[HostOut]) -> Vec<&SenseCamIpc> {
    out.iter()
        .filter_map(|o| match o {
            HostOut::Cm(m) => Some(m),
            _ => None,
        })
        .collect()
}

fn audits(out: &[HostOut]) -> Vec<&Value> {
    out.iter()
        .filter_map(|o| match o {
            HostOut::Audit(v) => Some(v),
            _ => None,
        })
        .collect()
}

fn plugin(m: &Message) -> (String, Vec<u8>) {
    match &m.union {
        Some(message::Union::Misc(misc)) => match &misc.union {
            Some(misc::Union::PluginRequest(p)) => (p.id.clone(), p.content.to_vec()),
            _ => panic!("not a plugin request"),
        },
        _ => panic!("not a misc message"),
    }
}

fn state_of(m: &Message) -> (CamState, bool) {
    let (id, body) = plugin(m);
    assert_eq!(id, wire::ID_CTL);
    match wire::decode_ctl(&body) {
        Some(Ctl::State { cam, .. }) => (cam, state_mic(&body)),
        other => panic!("not a state: {other:?}"),
    }
}

fn frame_b64() -> String {
    crate::encode64([1u8, 2, 3, 4])
}

fn v14_host() -> HostLink {
    let mut link = HostLink::default();
    let out = link.on_peer_ctl(&hello_body(false), Instant::now());
    assert_eq!(cm_msgs(&out).len(), 1, "the hello goes to the Host card");
    assert!(link.peer_supported());
    link
}

#[test]
fn state_body_carries_the_microphone() {
    let body = encode_state(CamState::On, false, 640, 360);
    assert!(body.len() <= wire::MAX_CTL_BYTES);
    // An older reader still understands it as a state.
    assert_eq!(
        wire::decode_ctl(&body),
        Some(Ctl::State {
            cam: CamState::On,
            w: 640,
            h: 360
        })
    );
    assert!(!state_mic(&body));
    assert!(state_mic(&encode_state(CamState::Off, true, 0, 0)));
    // A state without the field (GÖR-K's wire) reads as "on".
    assert!(state_mic(&wire::encode_ctl(&Ctl::State {
        cam: CamState::Off,
        w: 0,
        h: 0
    })));
}

#[test]
fn hello_tells_the_path() {
    let body = hello_body(true);
    assert!(matches!(wire::decode_ctl(&body), Some(Ctl::Hello { video: true, .. })));
    assert!(hello_relay(&body));
    assert!(!hello_relay(&hello_body(false)));
    assert!(!hello_relay(&wire::encode_ctl(&Ctl::hello())));
}

#[test]
fn camera_frames_are_recognised_in_the_queue() {
    assert!(is_cam_frame(&plugin_message(wire::ID_CAM, vec![1])));
    assert!(!is_cam_frame(&plugin_message(wire::ID_CTL, vec![1])));
    assert!(!is_cam_frame(&Message::new()));
    assert!(is_call_id("sense.cam") && is_call_id("sense.cam-ctl"));
    assert!(!is_call_id("sense.file-offer"));
}

#[test]
fn profile_numbers_and_start() {
    for p in [Profile::P1, Profile::P2, Profile::P3] {
        assert_eq!(profile_of_num(profile_num(p)), p);
    }
    assert_eq!(profile_num(Profile::P1), 1);
    assert_eq!(start_profile(true), Profile::P2);
    assert_eq!(start_profile(false), Profile::P1);
}

#[test]
fn key_requests_are_rate_limited() {
    let t0 = Instant::now();
    assert!(key_ask_due(None, t0));
    assert!(!key_ask_due(Some(t0), t0 + Duration::from_millis(500)));
    assert!(key_ask_due(Some(t0), t0 + Duration::from_secs(1)));
}

#[test]
fn state_answer_has_sizes_only_when_known() {
    let mut view = StateView {
        me: "on",
        me_paused: false,
        peer: "paused",
        peer_mic: false,
        peer_supported: true,
        peer_ghost: true,
        me_size: (320, 180),
        peer_size: (0, 0),
    };
    let v: Value = serde_json::from_str(&view.to_json()).unwrap();
    assert_eq!(v["me"], "on");
    assert!(v.get("me_paused").is_none(), "only when held");
    assert_eq!(v["peer"], "paused");
    assert_eq!(v["peer_mic"], "off");
    assert_eq!(v["peer_supported"], true);
    assert_eq!(v["peer_ghost"], true);
    assert_eq!(v["me_w"], 320);
    assert_eq!(v["me_h"], 180);
    assert!(v.get("peer_w").is_none());
    view.peer_size = (640, 360);
    let v: Value = serde_json::from_str(&view.to_json()).unwrap();
    assert_eq!(v["peer_w"], 640);
}

// ---- Host gate (G8) --------------------------------------------------------------------------

#[test]
fn outside_a_call_no_frame_passes_either_way() {
    let now = Instant::now();
    let mut link = v14_host();
    assert!(link.on_peer_frame(&[1, 2, 3], now).is_none());
    let out = link.on_cm(SenseCamIpc::Frame { b64: frame_b64() }, true, now);
    assert!(peer_msgs(&out).is_empty());
    assert_eq!(link.drops().count("no_call"), 2);
    // A state outside a call goes nowhere either.
    let out = link.on_peer_ctl(&encode_state(CamState::On, true, 640, 360), now);
    assert!(out.is_empty());
}

#[test]
fn during_a_call_both_directions_pass() {
    let now = Instant::now();
    let mut link = v14_host();
    link.on_call(true, true, false, now);
    match link.on_peer_frame(&[9, 9], now) {
        Some(HostOut::Cm(SenseCamIpc::Frame { b64 })) => {
            assert_eq!(crate::decode64(b64.as_bytes()).unwrap(), vec![9, 9])
        }
        other => panic!("{other:?}"),
    }
    let out = link.on_cm(SenseCamIpc::Frame { b64: frame_b64() }, true, now);
    let peer = peer_msgs(&out);
    assert_eq!(peer.len(), 1);
    assert_eq!(plugin(peer[0]), (wire::ID_CAM.to_owned(), vec![1, 2, 3, 4]));
    assert_eq!(link.own(), CamState::On);
}

#[test]
fn panel_camera_permission_off_keeps_the_host_camera_in() {
    // G-E1: with the permission off the Host camera never reaches the Controller, while the
    // Controller's camera still reaches the Host card.
    let now = Instant::now();
    let mut link = v14_host();
    let out = link.on_call(true, false, false, now);
    let perm = cm_msgs(&out)
        .into_iter()
        .any(|m| matches!(m, SenseCamIpc::Ctl { json } if json == &cm_perm_json(false)));
    assert!(perm, "the card is told: no permission");
    let told = peer_msgs(&out);
    assert_eq!(told.len(), 1);
    assert_eq!(state_of(told[0]).0, CamState::Blocked);

    let out = link.on_cm(SenseCamIpc::Frame { b64: frame_b64() }, false, now);
    assert!(peer_msgs(&out).is_empty());
    assert_eq!(link.drops().count("blocked"), 1);
    // The card says "on" anyway: it is stopped, the Controller hears "blocked".
    let out = link.on_cm(
        SenseCamIpc::State {
            cam: "on".into(),
            mic: "on".into(),
            w: 640,
            h: 360,
        },
        false,
        now,
    );
    assert!(cm_msgs(&out).iter().any(|m| matches!(m, SenseCamIpc::Stop)));
    assert_eq!(link.own(), CamState::Blocked);
    assert_eq!(state_of(peer_msgs(&out)[0]).0, CamState::Blocked);
    // The Controller's camera still comes in.
    assert!(link.on_peer_frame(&[5], now).is_some());
}

#[test]
fn permission_taken_away_during_a_call_stops_the_host_camera() {
    let now = Instant::now();
    let mut link = v14_host();
    link.on_call(true, true, false, now);
    link.on_cm(SenseCamIpc::Frame { b64: frame_b64() }, true, now);
    assert_eq!(link.own(), CamState::On);
    let out = link.on_permission(false, now);
    assert!(cm_msgs(&out).iter().any(|m| matches!(m, SenseCamIpc::Stop)));
    assert_eq!(state_of(peer_msgs(&out)[0]).0, CamState::Blocked);
    // Given back: the camera stays off until the person at the Host turns it on.
    let out = link.on_permission(true, now);
    assert!(!cm_msgs(&out).iter().any(|m| matches!(m, SenseCamIpc::Start { .. })));
    assert_eq!(link.own(), CamState::Off);
}

#[test]
fn no_message_of_the_controller_turns_the_host_camera_on() {
    // G8 / fizibilite §2.3-2: whatever the Controller sends, the card never gets a Start.
    let now = Instant::now();
    let mut link = v14_host();
    link.on_call(true, true, false, now);
    let bodies: Vec<Vec<u8>> = vec![
        br#"{"v":1,"t":"start"}"#.to_vec(),
        br#"{"v":1,"t":"cam","on":true}"#.to_vec(),
        encode_state(CamState::On, true, 640, 360),
        wire::encode_ctl(&Ctl::Key),
        wire::encode_ctl(&Ctl::Resume),
        hello_body(true),
        b"not json".to_vec(),
    ];
    for body in bodies {
        for out in link.on_peer_ctl(&body, now) {
            assert!(
                !matches!(out, HostOut::Cm(SenseCamIpc::Start { .. })),
                "{}",
                String::from_utf8_lossy(&body)
            );
        }
    }
    // A key request reaches the card only while the Host camera is on.
    assert!(link.on_peer_ctl(&wire::encode_ctl(&Ctl::Key), now).is_empty());
}

#[test]
fn ghost_mode_hides_the_controller_from_the_host_screen() {
    // G-C3: the visitors in front of the Host do not see the Controller; the sound goes on.
    let now = Instant::now();
    let mut link = v14_host();
    let out = link.on_call(true, true, true, now);
    assert!(cm_msgs(&out)
        .iter()
        .any(|m| matches!(m, SenseCamIpc::Ctl { json } if json == &cm_ghost_json(true))));
    assert!(link.on_peer_frame(&[1], now).is_none());
    assert_eq!(link.drops().count("ghost"), 1);
    let out = link.on_ghost(false);
    assert_eq!(cm_msgs(&out).len(), 1);
    assert!(link.on_peer_frame(&[1], now).is_some());
}

#[test]
fn audit_records_start_and_end_without_device_names() {
    let t0 = Instant::now();
    let mut link = v14_host();
    let out = link.on_call(true, true, false, t0);
    let a = audits(&out);
    assert_eq!(a.len(), 1);
    // D-2 / panel #127: `video` is always false; `video_secs` tells "görüntülü".
    assert_eq!(*a[0], json!({ "ev": "call/start", "video": false, "call": 1 }));
    // The Host camera on from second 10 to 40 of a 100-second call.
    link.on_cm(SenseCamIpc::Frame { b64: frame_b64() }, true, t0 + Duration::from_secs(10));
    link.on_cm(
        SenseCamIpc::State {
            cam: "off".into(),
            mic: "on".into(),
            w: 0,
            h: 0,
        },
        true,
        t0 + Duration::from_secs(40),
    );
    let out = link.on_call(false, true, false, t0 + Duration::from_secs(100));
    assert!(cm_msgs(&out).iter().any(|m| matches!(m, SenseCamIpc::Stop)), "#193: camera off");
    let a = audits(&out);
    assert_eq!(
        *a[0],
        json!({ "ev": "call/end", "call": 1, "secs": 100, "video_secs": 30 })
    );
    // Exactly the panel's AuditConnEvent fields (strictObject): no name, no picture.
    for key in a[0].as_object().unwrap().keys() {
        assert!(["ev", "call", "secs", "video_secs"].contains(&key.as_str()), "{key}");
    }
    // Ending twice records once.
    assert!(link.on_call(false, true, false, t0 + Duration::from_secs(101)).is_empty());
    // Panel #127: the second call on the same connection is its own entry, number 2 on both.
    let out = link.on_call(true, true, false, t0 + Duration::from_secs(200));
    assert_eq!(*audits(&out)[0], json!({ "ev": "call/start", "video": false, "call": 2 }));
    let out = link.on_call(false, true, false, t0 + Duration::from_secs(205));
    assert_eq!(
        *audits(&out)[0],
        json!({ "ev": "call/end", "call": 2, "secs": 5, "video_secs": 0 })
    );
    for key in audits(&out)[0].as_object().unwrap().keys() {
        assert!(["ev", "call", "secs", "video_secs"].contains(&key.as_str()), "{key}");
    }
}

// PR #182 Y-1: a frame the camera thread sent after "Kamerayı kapat" does not reach the
// Controller, does not turn the gate back on and does not count video seconds.
#[test]
fn no_host_frame_after_the_camera_was_turned_off() {
    let t0 = Instant::now();
    let mut link = v14_host();
    link.on_call(true, true, false, t0);
    let out = link.on_cm(SenseCamIpc::Frame { b64: frame_b64() }, true, t0);
    assert_eq!(peer_msgs(&out).len(), 1);
    let off = || SenseCamIpc::State {
        cam: "off".into(),
        mic: "on".into(),
        w: 0,
        h: 0,
    };
    link.on_cm(off(), true, t0 + Duration::from_secs(10));
    let late = link.on_cm(
        SenseCamIpc::Frame { b64: frame_b64() },
        true,
        t0 + Duration::from_secs(11),
    );
    assert!(peer_msgs(&late).is_empty(), "no frame after off");
    assert_eq!(link.own(), CamState::Off);
    assert_eq!(link.drops().count("stopped"), 1);
    // Turned on again: frames pass again.
    link.on_cm(
        SenseCamIpc::State {
            cam: "on".into(),
            mic: "on".into(),
            w: 640,
            h: 360,
        },
        true,
        t0 + Duration::from_secs(50),
    );
    let out = link.on_cm(
        SenseCamIpc::Frame { b64: frame_b64() },
        true,
        t0 + Duration::from_secs(50),
    );
    assert_eq!(peer_msgs(&out).len(), 1);
    let out = link.on_call(false, true, false, t0 + Duration::from_secs(60));
    // 0-10 and 50-60: the late frame at 11 added nothing.
    assert_eq!(
        *audits(&out)[0],
        json!({ "ev": "call/end", "call": 1, "secs": 60, "video_secs": 20 })
    );
}

// PR #182 Y-1 / O-1: every stop closes the sink before the sender is handed off, and cancels a
// camera that is still opening.
#[test]
fn a_stop_quiets_the_sink_and_cancels_an_opening_camera() {
    let mut own = OwnCam::default();
    let (gen, live, shared, old) = own.begin();
    assert!(old.is_none());
    assert!(own.starting);
    assert!(own.wanted(gen));
    let lost = Arc::new(Mutex::new(0u32));
    let seen = lost.clone();
    let mut sink = make_sink(
        shared,
        live.clone(),
        Box::new(|_e: EncodedCam| {}),
        Box::new(move |_e: &CamError| *lock(&seen) += 1),
    );
    sink(SenderEvent::Lost(CamError::Busy));
    assert_eq!(*lock(&lost), 1, "a live sink passes");
    // "Kamerayı kapat" while the camera opens.
    assert!(own.off(CamState::Off).is_none());
    assert!(!live.load(Ordering::SeqCst), "closed before the sender is handed off");
    assert!(!own.wanted(gen), "the opening camera is cancelled");
    sink(SenderEvent::Lost(CamError::Busy));
    assert_eq!(*lock(&lost), 1, "nothing passes after the stop");
    // A new start closes the previous one too.
    let (g1, l1, _, _) = own.begin();
    let (g2, _, _, _) = own.begin();
    assert!(!own.wanted(g1) && own.wanted(g2));
    assert!(!l1.load(Ordering::SeqCst));
}

// PR #182 O-2: only an explicit "Y" opens the call's Host camera.
#[test]
fn camera_permission_needs_an_explicit_yes() {
    assert!(camera_option_allows("Y"));
    for v in ["", "N", "y", "1", "true"] {
        assert!(!camera_option_allows(v), "{v:?}");
    }
}

#[test]
fn older_controller_keeps_a_voice_call() {
    // G-E5: a v13 Controller never says hello; the call is voice only, nothing is sent to it.
    let now = Instant::now();
    let mut link = HostLink::default();
    let out = link.on_call(true, false, false, now);
    assert!(peer_msgs(&out).is_empty());
    assert_eq!(*audits(&out)[0], json!({ "ev": "call/start", "video": false, "call": 1 }));
    let out = link.on_mute(true);
    assert!(out.is_empty());
    let out = link.on_cm(
        SenseCamIpc::State {
            cam: "off".into(),
            mic: "on".into(),
            w: 0,
            h: 0,
        },
        true,
        now,
    );
    assert!(peer_msgs(&out).is_empty());
}

#[test]
fn host_microphone_goes_to_the_controller() {
    let now = Instant::now();
    let mut link = v14_host();
    link.on_call(true, true, false, now);
    let out = link.on_mute(true);
    assert_eq!(state_of(peer_msgs(&out)[0]), (CamState::Off, false));
    let out = link.on_mute(false);
    assert_eq!(state_of(peer_msgs(&out)[0]), (CamState::Off, true));
}

#[test]
fn bad_link_pauses_the_host_camera_and_resumes_after_ten_seconds() {
    let t0 = Instant::now();
    let mut link = v14_host();
    link.on_call(true, true, false, t0);
    link.on_cm(SenseCamIpc::Frame { b64: frame_b64() }, true, t0);
    let out = link.tick(Some(400), t0 + Duration::from_secs(1));
    assert!(cm_msgs(&out).iter().any(|m| matches!(m, SenseCamIpc::Profile(3))));
    let (id, body) = plugin(peer_msgs(&out)[0]);
    assert_eq!(id, wire::ID_CTL);
    assert!(matches!(wire::decode_ctl(&body), Some(Ctl::Pause { .. })));
    // Good again: up only after 10 s of good link.
    assert!(link.tick(Some(40), t0 + Duration::from_secs(2)).is_empty());
    assert!(link.tick(Some(40), t0 + Duration::from_secs(5)).is_empty());
    let out = link.tick(Some(40), t0 + Duration::from_secs(12));
    assert!(cm_msgs(&out).iter().any(|m| matches!(m, SenseCamIpc::Profile(_))));
    let resumed = peer_msgs(&out)
        .iter()
        .any(|m| matches!(wire::decode_ctl(&plugin(m).1), Some(Ctl::Resume)));
    assert!(resumed);
}

#[test]
fn relay_starts_the_host_camera_at_p2() {
    let now = Instant::now();
    let mut link = HostLink::default();
    link.on_peer_ctl(&hello_body(true), now);
    let out = link.on_call(true, true, false, now);
    assert!(cm_msgs(&out).iter().any(|m| matches!(m, SenseCamIpc::Profile(2))));
}

// ---- Controller registry ---------------------------------------------------------------------

fn ui_channel() -> (
    UiSender,
    hbb_common::tokio::sync::mpsc::UnboundedReceiver<crate::client::Data>,
) {
    hbb_common::tokio::sync::mpsc::unbounded_channel()
}

#[test]
fn controller_outside_a_call_drops_and_shows_nothing() {
    let sid = Sid::MAX - 101;
    let (tx, _rx) = ui_channel();
    ctrl_open(sid, tx, false, r#"{"sense_video_call":true}"#);
    assert!(ctrl_on_frame(sid, &[1, 2, 3]).is_empty());
    let v: Value = serde_json::from_str(&ctrl_state_json(sid)).unwrap();
    assert_eq!(v["error"], "no_call");
    assert!(ctrl_take(sid, "peer").is_empty());
    assert_eq!(ctrl_cam_start(sid, ""), "no_call");
    // The hello goes once, on the first tick, with the path.
    let first = ctrl_tick(sid, false, 30);
    assert_eq!(first.len(), 1);
    assert!(hello_relay(&plugin(&first[0]).1));
    assert!(ctrl_tick(sid, false, 30).is_empty());
    ctrl_close(sid);
}

#[test]
fn controller_with_an_older_host_has_no_camera() {
    let sid = Sid::MAX - 102;
    let (tx, _rx) = ui_channel();
    ctrl_open(sid, tx, false, "{}");
    ctrl_call(sid, true);
    let v: Value = serde_json::from_str(&ctrl_state_json(sid)).unwrap();
    assert_eq!(v["peer_supported"], false);
    assert_eq!(v["me"], "off");
    assert_eq!(ctrl_cam_start(sid, ""), "peer_old");
    ctrl_close(sid);
}

#[test]
fn controller_reads_the_host_state_during_a_call() {
    let sid = Sid::MAX - 103;
    let (tx, mut rx) = ui_channel();
    ctrl_open(sid, tx, false, r#"{"sense_video_call":true}"#);
    // A state before the call is not taken.
    ctrl_on_ctl(sid, &encode_state(CamState::Busy, true, 0, 0));
    ctrl_call(sid, true);
    let v: Value = serde_json::from_str(&ctrl_state_json(sid)).unwrap();
    assert_eq!(v["peer"], "off");
    ctrl_on_ctl(sid, &encode_state(CamState::Blocked, false, 0, 0));
    let v: Value = serde_json::from_str(&ctrl_state_json(sid)).unwrap();
    assert_eq!(v["peer"], "blocked");
    assert_eq!(v["peer_mic"], "off");
    assert_eq!(v["peer_supported"], true);
    // A frame that is no camera frame asks for nothing and shows nothing.
    assert!(ctrl_on_frame(sid, &[0xff; 8]).is_empty());
    // Mute is told to the Host.
    ctrl_on_mute(true);
    let mut told = false;
    while let Ok(d) = rx.try_recv() {
        if let crate::client::Data::Message(m) = d {
            told |= state_of(&m) == (CamState::Off, false);
        }
    }
    assert!(told);
    ctrl_call(sid, false);
    let v: Value = serde_json::from_str(&ctrl_state_json(sid)).unwrap();
    assert_eq!(v["error"], "no_call");
    ctrl_close(sid);
}

#[test]
fn view_camera_session_reports_state_and_fps() {
    // O22 (KG): the Host's camera error and the camera fps reach the "Kamerayı görüntüle" page.
    let sid = Sid::MAX - 104;
    let (tx, _rx) = ui_channel();
    ctrl_open(sid, tx, true, "{}");
    assert!(ctrl_tick(sid, true, 14).is_empty(), "no hello on a camera connection");
    let v: Value = serde_json::from_str(&ctrl_state_json(sid)).unwrap();
    assert_eq!(v, json!({ "view": true, "cam": "on", "fps": 14 }));
    ctrl_on_ctl(sid, &encode_state(CamState::Denied, true, 0, 0));
    let v: Value = serde_json::from_str(&ctrl_state_json(sid)).unwrap();
    assert_eq!(v["cam"], "denied");
    ctrl_on_ctl(sid, &encode_state(CamState::Busy, true, 0, 0));
    let v: Value = serde_json::from_str(&ctrl_state_json(sid)).unwrap();
    assert_eq!(v["cam"], "busy");
    // No call on a camera connection.
    ctrl_call(sid, true);
    assert_eq!(ctrl_cam_start(sid, ""), "no_call");
    ctrl_close(sid);
}

#[test]
fn view_camera_errors_are_told_once_and_cleared() {
    let t0 = Instant::now();
    let denied = (CamError::Denied, t0);
    assert_eq!(view_state_at(Some(&denied), t0 + Duration::from_secs(1)), CamState::Denied);
    assert_eq!(view_state_at(Some(&denied), t0 + Duration::from_secs(5)), CamState::On);
    let busy = (super::super::capture::classify_error("0xC00D3704"), t0);
    assert_eq!(view_state_at(Some(&busy), t0), CamState::Busy);
    assert_eq!(view_state_at(None, t0), CamState::On);

    let mut sent = None;
    assert!(view_update_from(&mut sent, CamState::On).is_none(), "nothing while it works");
    let m = view_update_from(&mut sent, CamState::Busy).unwrap();
    assert_eq!(state_of(&m).0, CamState::Busy);
    assert!(view_update_from(&mut sent, CamState::Busy).is_none());
    let m = view_update_from(&mut sent, CamState::On).unwrap();
    assert_eq!(state_of(&m).0, CamState::On);
}

// ---- Host card (CM) registry -----------------------------------------------------------------

#[test]
fn host_card_follows_the_connection() {
    let conn = 900_001;
    assert_eq!(cm_cam_start(conn, ""), "no_call");
    let v: Value = serde_json::from_str(&cm_state_json(conn)).unwrap();
    assert_eq!(v["error"], "no_call");
    cm_call(conn, true);
    // Closed until the connection tells the permission (G-E1).
    let v: Value = serde_json::from_str(&cm_state_json(conn)).unwrap();
    assert_eq!(v["me"], "blocked");
    assert_eq!(cm_cam_start(conn, ""), "blocked");
    cm_from_conn(conn, SenseCamIpc::Ctl { json: cm_perm_json(true) });
    cm_from_conn(
        conn,
        SenseCamIpc::Ctl {
            json: String::from_utf8(hello_body(false)).unwrap(),
        },
    );
    cm_from_conn(
        conn,
        SenseCamIpc::State {
            cam: "on".into(),
            mic: "off".into(),
            w: 640,
            h: 360,
        },
    );
    let v: Value = serde_json::from_str(&cm_state_json(conn)).unwrap();
    assert_eq!(v["me"], "off");
    assert_eq!(v["peer"], "on");
    assert_eq!(v["peer_mic"], "off");
    assert_eq!(v["peer_supported"], true);
    assert_eq!(v["peer_ghost"], false);
    assert_eq!(v["peer_w"], 640);
    // Ghost mode: the Controller's picture is not shown.
    cm_from_conn(conn, SenseCamIpc::Ctl { json: cm_ghost_json(true) });
    let v: Value = serde_json::from_str(&cm_state_json(conn)).unwrap();
    assert_eq!(v["peer_ghost"], true);
    assert!(v.get("peer_w").is_none());
    assert!(cm_take(conn, "peer").is_empty());
    // The call ends: back to the voice look.
    cm_call(conn, false);
    let v: Value = serde_json::from_str(&cm_state_json(conn)).unwrap();
    assert_eq!(v["error"], "no_call");
    cm_forget(conn);
}

#[test]
fn dropped_frames_are_counted_not_kept() {
    let t0 = Instant::now();
    let mut d = Drops::default();
    d.add("no_call");
    d.add("no_call");
    d.add("late");
    assert_eq!(d.count("no_call"), 2);
    d.flush(t0, false);
    assert_eq!(d.count("no_call"), 0, "first flush writes");
    d.add("late");
    d.flush(t0 + Duration::from_secs(1), false);
    assert_eq!(d.count("late"), 1, "not again within 10 s");
    d.flush(t0 + Duration::from_secs(1), true);
    assert_eq!(d.count("late"), 0);
}

#[test]
fn video_clock_counts_camera_time() {
    let t0 = Instant::now();
    let mut c = VideoClock::default();
    c.update(true, t0);
    c.update(true, t0 + Duration::from_secs(3));
    c.update(false, t0 + Duration::from_secs(5));
    c.update(true, t0 + Duration::from_secs(10));
    assert_eq!(c.finish(t0 + Duration::from_secs(12)), 7);
    assert_eq!(c.finish(t0 + Duration::from_secs(20)), 0);
}

// Panel #127 CallSeq: 1..=1_000_000.
#[test]
fn call_number_stays_in_the_panels_range() {
    assert_eq!(call_start_event(0)["call"], 1);
    assert_eq!(call_end_event(u32::MAX, 1, 0)["call"], 1_000_000);
    assert_eq!(call_start_event(3)["video"], false);
}

// ---- S15, Mac kamera: closing cameras and the paused own camera ------------------------------

#[test]
fn stop_gate_waits_for_closing_cameras() {
    static GATE: StopGate = StopGate::new();
    assert!(GATE.wait(Duration::from_millis(10)), "nothing closing");
    let guard = GATE.enter();
    assert!(!GATE.wait(Duration::from_millis(50)), "a camera is closing");
    let t = Instant::now();
    let closer = std::thread::spawn(move || {
        std::thread::sleep(Duration::from_millis(150));
        drop(guard);
    });
    assert!(GATE.wait(Duration::from_secs(2)), "opens once it closed");
    assert!(t.elapsed() >= Duration::from_millis(100), "waited for the close");
    closer.join().unwrap();
    // Two closing at once: waits for both.
    let a = GATE.enter();
    let b = GATE.enter();
    drop(a);
    assert!(!GATE.wait(Duration::from_millis(30)));
    drop(b);
    assert!(GATE.wait(Duration::from_millis(30)));
}

#[test]
fn own_camera_held_by_the_link_stays_on_with_me_paused() {
    let mut own = OwnCam::default();
    assert_eq!((own.word(), own.paused()), ("off", false));
    own.state = CamState::On;
    own.profile = Profile::P2;
    assert_eq!((own.word(), own.paused()), ("on", false));
    own.profile = Profile::P3;
    // The preview goes on (the tile keeps the picture); `me_paused` tells nothing is sent.
    assert_eq!((own.word(), own.paused()), ("on", true));
    let view = StateView {
        me: own.word(),
        me_paused: own.paused(),
        peer: "on",
        peer_mic: true,
        peer_supported: true,
        peer_ghost: false,
        me_size: (0, 0),
        peer_size: (0, 0),
    };
    let v: Value = serde_json::from_str(&view.to_json()).unwrap();
    assert_eq!(v["me"], "on");
    assert_eq!(v["me_paused"], true);
    own.state = CamState::Denied;
    assert_eq!((own.word(), own.paused()), ("denied", false));
}

#[test]
fn p3_is_not_sticky() {
    let mut own = OwnCam::default();
    own.profile = Profile::P3;
    own.reset_profile();
    assert_eq!(own.profile, Profile::P2, "reopened / new call: P2 at worst");
    own.profile = Profile::P1;
    own.reset_profile();
    assert_eq!(own.profile, Profile::P1, "a good profile is kept");

    // Host card: a new call starts at P2 at worst.
    cm_call(9_001, false);
    lock(cm_calls()).get_mut(&9_001).unwrap().own.profile = Profile::P3;
    cm_call(9_001, true);
    assert_eq!(lock(cm_calls()).get(&9_001).unwrap().own.profile, Profile::P2);
    cm_forget(9_001);

    // Host connection: the camera opening again after a P3 call is not held.
    let t0 = Instant::now();
    let mut link = v14_host();
    link.on_call(true, true, false, t0);
    link.on_cm(SenseCamIpc::Frame { b64: frame_b64() }, true, t0);
    link.tick(Some(400), t0 + Duration::from_secs(1));
    let off = SenseCamIpc::State { cam: "off".into(), mic: "on".into(), w: 0, h: 0 };
    link.on_cm(off, true, t0 + Duration::from_secs(2));
    let on = SenseCamIpc::State { cam: "on".into(), mic: "on".into(), w: 320, h: 180 };
    link.on_cm(on, true, t0 + Duration::from_secs(3));
    // Good link now: no new pause, and the pacer is no longer at P3.
    let out = link.tick(Some(40), t0 + Duration::from_secs(4));
    assert!(!cm_msgs(&out).iter().any(|m| matches!(m, SenseCamIpc::Profile(3))));
    assert_ne!(link.pacer.current(), Profile::P3);
}

/// S15 (Mac kamera, panel kaydı 2026-12-10): probes waiting behind a 4K screen (132–719 ms on a
/// direct link) must not stop the camera; only a link slow for the whole window does.
#[test]
fn screen_queued_probes_do_not_pause_the_host_camera() {
    let t0 = Instant::now();
    let mut link = v14_host();
    link.on_call(true, true, false, t0);
    link.on_cm(SenseCamIpc::Frame { b64: frame_b64() }, true, t0);
    let samples = [132, 450, 719, 380, 510, 290, 640, 330, 700, 410];
    for (i, ms) in samples.iter().enumerate() {
        let out = link.tick(Some(*ms), t0 + Duration::from_secs(1 + i as u64));
        assert!(
            !cm_msgs(&out).iter().any(|m| matches!(m, SenseCamIpc::Profile(3))),
            "sample {i} ({ms} ms) paused the camera"
        );
    }
    // Slow for longer than the window: paused.
    let mut paused = false;
    for s in 11..30u64 {
        let out = link.tick(Some(420), t0 + Duration::from_secs(s));
        paused |= cm_msgs(&out).iter().any(|m| matches!(m, SenseCamIpc::Profile(3)));
    }
    assert!(paused, "a link slow for the whole window pauses");
}

// ---- S15: cam/on, cam/off, cam/profile lines ---------------------------------------------------

fn cam_lines() -> Vec<String> {
    crate::sense::diag::sink::take()
        .into_iter()
        .filter(|(c, k)| c == "cam" && matches!(k.as_str(), "on" | "off" | "profile"))
        .map(|(_, k)| k)
        .collect()
}

#[test]
fn host_camera_changes_are_logged_once() {
    cam_lines();
    let t0 = Instant::now();
    let mut link = v14_host();
    link.on_call(true, true, false, t0);
    link.on_cm(SenseCamIpc::Frame { b64: frame_b64() }, true, t0);
    link.on_cm(SenseCamIpc::Frame { b64: frame_b64() }, true, t0);
    link.tick(Some(400), t0 + Duration::from_secs(1));
    link.on_call(false, true, false, t0 + Duration::from_secs(2));
    assert_eq!(cam_lines(), ["on", "profile", "off"]);
    // Permission taken while on: one "off" (why = blocked).
    link.on_call(true, true, false, t0 + Duration::from_secs(3));
    link.on_cm(SenseCamIpc::Frame { b64: frame_b64() }, true, t0 + Duration::from_secs(3));
    link.on_permission(false, t0 + Duration::from_secs(4));
    assert_eq!(cam_lines(), ["on", "off"]);
}

#[test]
fn controller_camera_off_is_logged_host_card_is_not() {
    cam_lines();
    let mut own = OwnCam::default();
    own.log_side = Some("controller");
    own.state = CamState::On;
    let _ = own.off(CamState::Off);
    let _ = own.off(CamState::Off);
    assert_eq!(cam_lines(), ["off"], "once, and only when it was on");
    // The Host card's camera (no log side): the `--server` logs it instead.
    let mut card = OwnCam::default();
    card.state = CamState::On;
    let _ = card.off(CamState::Off);
    assert!(cam_lines().is_empty());
}
