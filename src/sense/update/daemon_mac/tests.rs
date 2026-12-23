//! Sense Remote (update plan 2026-11-21, package U4): tests of `daemon_mac`.

use super::*;
use crate::sense::{update::SignKind, SenseRole};
use serde_json::json;

fn ctx() -> DaemonCtx<'static> {
    DaemonCtx {
        panel_keys: &[],
        build_keys: &[],
        iss: "panel.example",
        api_server: "https://panel.example",
        platform: Some(manifest::PLATFORM_MACOS),
        did: "123456789",
        duuid: "dXVpZA",
        now_s: 1_795_000_000,
        installed: 3,
        seen: &NO_SEEN,
        held_rollback: None,
    }
}

static NO_SEEN: crate::sense::update::rollback_seen::SeenList =
    crate::sense::update::rollback_seen::SeenList::empty();

const OID: &str = "upd_0123456789abcdef";

fn offer(release: &str, order: Option<&str>) -> SenseUpdateIpc {
    SenseUpdateIpc::Offer {
        release: release.to_owned(),
        order: order.map(str::to_owned),
        hint_release: Some(4),
        hint_oid: Some(OID.to_owned()),
    }
}

fn offer_events_of(call: Option<Call>) -> Vec<Event> {
    match call {
        Some(Call::Offer(events)) => events,
        other => panic!("not an offer: {other:?}"),
    }
}

// Plan §11.1 U4: a broken release or order from the agent gives the engine nothing but the
// rejection; no verified release or order comes out of it.
#[test]
fn broken_offer_changes_nothing() {
    let forged = json!({ "k": "0000000000000000", "p": "e30", "s": "AAAA" }).to_string();
    for (release, order) in [
        ("not json", None),
        ("{}", Some("{")),
        (forged.as_str(), Some(forged.as_str())),
        ("", Some(forged.as_str())),
    ] {
        let events = offer_events_of(classify(&offer(release, order), true, &ctx(), None));
        for event in &events {
            match event {
                Event::Release(result) => assert!(result.is_err(), "{release}"),
                Event::Order(result) => assert!(result.is_err(), "{order:?}"),
                Event::Hint(hint) => assert_eq!(hint.release, Some(4)),
                other => panic!("unexpected {other:?}"),
            }
        }
        let expected = usize::from(!release.is_empty()) + usize::from(order.is_some()) + 1;
        assert_eq!(events.len(), expected);
    }
    let events = offer_events_of(classify(&offer("not json", None), true, &ctx(), None));
    assert_eq!(events[0], Event::Release(Err(Reason::Malformed)));
}

#[test]
fn offer_limits() {
    let big = "x".repeat(MAX_OFFER_BYTES + 1);
    assert_eq!(classify(&offer(&big, None), true, &ctx(), None), Some(Call::Offer(vec![])));
    let half = "x".repeat(MAX_OFFER_BYTES / 2 + 1);
    assert_eq!(
        classify(&offer(&half, Some(&half)), true, &ctx(), None),
        Some(Call::Offer(vec![]))
    );
    // A build the panel does not know takes nothing.
    let mut unknown = ctx();
    unknown.platform = None;
    assert_eq!(classify(&offer("{}", None), true, &unknown, None), Some(Call::Offer(vec![])));
    // A call above the limit: no answer, nothing.
    assert_eq!(classify(&offer("{}", None), false, &ctx(), None), None);
    assert_eq!(classify(&SenseUpdateIpc::StatusQuery, false, &ctx(), None), None);
    assert_eq!(classify(&SenseUpdateIpc::Install { version: 4 }, false, &ctx(), None), None);
}

#[test]
fn bad_hints_are_dropped() {
    for (release, oid) in [(Some(0), None), (Some(1_000_000), None), (None, Some("upd_x"))] {
        let message = SenseUpdateIpc::Offer {
            release: String::new(),
            order: None,
            hint_release: release,
            hint_oid: oid.map(str::to_owned),
        };
        assert_eq!(classify(&message, true, &ctx(), None), Some(Call::Offer(vec![])));
    }
    let message = SenseUpdateIpc::Offer {
        release: String::new(),
        order: None,
        hint_release: None,
        hint_oid: None,
    };
    assert_eq!(
        classify(&message, true, &ctx(), None),
        Some(Call::Offer(vec![Event::Hint(Hint { release: None, oid: None })]))
    );
}

#[test]
fn only_the_four_service_messages_are_taken() {
    assert_eq!(classify(&SenseUpdateIpc::StatusQuery, true, &ctx(), None), Some(Call::Status));
    // Sense Remote (#68): "Vazgeç" on macOS.
    assert_eq!(classify(&SenseUpdateIpc::CancelRequest, true, &ctx(), None), Some(Call::Cancel));
    assert_eq!(classify(&SenseUpdateIpc::CancelRequest, false, &ctx(), None), None);
    assert_eq!(
        classify(&SenseUpdateIpc::Install { version: 4 }, true, &ctx(), None),
        Some(Call::Install(4))
    );
    // Sense Remote (#134): "Kapat ve kur".
    assert_eq!(
        classify(&SenseUpdateIpc::InstallNow { version: 4 }, true, &ctx(), None),
        Some(Call::InstallNow(4))
    );
    for other in [
        SenseUpdateIpc::Status("{}".to_owned()),
        SenseUpdateIpc::InstallRequest { version: 4 },
        // The UI's own requests never reach the daemon as such.
        SenseUpdateIpc::InstallNowRequest { version: 4 },
        SenseUpdateIpc::CheckNow,
        SenseUpdateIpc::InstallAnswer(String::new()),
        SenseUpdateIpc::DaemonStatus("{}".to_owned()),
        SenseUpdateIpc::CancelAnswer(String::new()),
    ] {
        assert_eq!(classify(&other, true, &ctx(), None), None, "{other:?}");
    }
}

#[test]
fn limiter_per_process_and_per_user() {
    let mut limiter = PeerLimiter::default();
    // One call per process per interval; a new connection of the same process does not help.
    assert!(limiter.allow(Some(10), Some(501), 0));
    assert!(!limiter.allow(Some(10), Some(501), 10));
    // New processes of the same user: together at most MAX_CALLS_PER_UID.
    assert!(limiter.allow(Some(11), Some(501), 20));
    assert!(limiter.allow(Some(12), Some(501), 30));
    assert!(!limiter.allow(Some(13), Some(501), 40));
    // Another user is not starved by that.
    assert!(limiter.allow(Some(20), Some(502), 50));
    // Next interval: everything again.
    assert!(limiter.allow(Some(13), Some(501), MIN_CALL_INTERVAL_MS));
    assert!(limiter.allow(Some(10), Some(501), MIN_CALL_INTERVAL_MS + 1));
    // No readable pid / uid: one shared slot.
    let mut limiter = PeerLimiter::default();
    assert!(limiter.allow(None, None, 0));
    assert!(!limiter.allow(None, None, 1));
}

#[test]
fn limiter_tracks_a_bounded_number_of_peers() {
    let mut limiter = PeerLimiter::default();
    for pid in 0..MAX_LIMITED_PEERS as u32 {
        assert!(limiter.allow(Some(pid), Some(1000 + pid), 0));
    }
    assert!(!limiter.allow(Some(9999), Some(9999), 1));
    assert!(limiter.allow(Some(9999), Some(9999), MIN_CALL_INTERVAL_MS));
}

// Sense Remote (#134, D5, K-U5): "Güncelle" in the same second as the strip's status question
// of the same agent is answered; before, it fell under the one-call-per-second limit and got
// no answer at all.
#[test]
fn install_after_status_in_same_second_is_answered() {
    let mut limits = CallLimits::default();
    let pid = Some(4242);
    let uid = Some(501);
    assert!(limits.allow(&SenseUpdateIpc::StatusQuery, pid, uid, 0));
    assert!(limits.allow(&SenseUpdateIpc::Install { version: 4 }, pid, uid, 100));
    assert_eq!(
        classify(&SenseUpdateIpc::Install { version: 4 }, true, &ctx(), None),
        Some(Call::Install(4))
    );
    // The periodic calls keep their limit...
    assert!(!limits.allow(&SenseUpdateIpc::StatusQuery, pid, uid, 200));
    assert!(!limits.allow(&offer("", None), pid, uid, 300));
    // ...and so do the actions among themselves (a process cannot press for ever).
    assert!(!limits.allow(&SenseUpdateIpc::InstallNow { version: 4 }, pid, uid, 400));
    assert!(!limits.allow(&SenseUpdateIpc::CancelRequest, pid, uid, 500));
    assert!(limits.allow(&SenseUpdateIpc::InstallNow { version: 4 }, pid, uid, MIN_CALL_INTERVAL_MS + 100));
    for action in [
        SenseUpdateIpc::Install { version: 4 },
        SenseUpdateIpc::InstallNow { version: 4 },
        SenseUpdateIpc::CancelRequest,
    ] {
        assert!(is_user_action(&action), "{action:?}");
    }
    assert!(!is_user_action(&SenseUpdateIpc::StatusQuery));
    assert!(!is_user_action(&offer("", None)));
}

// Sense Remote (#134, D5): a call above the limit is answered at once (nothing is done), so
// the agent does not wait its whole timeout.
#[test]
fn a_limited_call_is_answered_quickly() {
    assert_eq!(
        limited_answer(&SenseUpdateIpc::StatusQuery, Some("{\"state\":\"idle\"}")),
        Some(SenseUpdateIpc::DaemonStatus("{\"state\":\"idle\"}".to_owned()))
    );
    assert_eq!(limited_answer(&SenseUpdateIpc::StatusQuery, None), None);
    assert_eq!(
        limited_answer(&SenseUpdateIpc::Install { version: 4 }, None),
        Some(SenseUpdateIpc::InstallAnswer("retry_soon".to_owned()))
    );
    assert_eq!(
        limited_answer(&SenseUpdateIpc::InstallNow { version: 4 }, None),
        Some(SenseUpdateIpc::InstallAnswer("retry_soon".to_owned()))
    );
    assert_eq!(
        limited_answer(&SenseUpdateIpc::CancelRequest, None),
        Some(SenseUpdateIpc::CancelAnswer("retry_soon".to_owned()))
    );
    assert_eq!(limited_answer(&offer("", None), Some("{}")), None);
    assert!(crate::sense::update::is_install_code("retry_soon"));
    assert!(crate::sense::update::is_cancel_code("retry_soon"));
    assert_eq!(call_kind(&SenseUpdateIpc::InstallNow { version: 4 }), "install_now");
    assert_eq!(call_kind(&offer("", None)), "offer");
}

// Sense Remote (#134, K-U4): connect + answer of the daemon fit inside the UI's wait.
#[test]
fn daemon_timeout_shorter_than_ui_timeout() {
    assert!(DAEMON_CONNECT_MS + DAEMON_TIMEOUT_MS < crate::sense::update::IPC_TIMEOUT_MS);
    assert!(DAEMON_TIMEOUT_MS < crate::sense::update::IPC_TIMEOUT_MS);
}

#[cfg(not(target_os = "macos"))]
#[test]
fn other_platforms_answer_nothing() {
    assert_eq!(on_service_ipc(offer("{}", None), Some(1), Some(501)), None);
    assert_eq!(on_service_ipc(SenseUpdateIpc::Install { version: 4 }, None, None), None);
    assert_eq!(on_service_ipc(SenseUpdateIpc::StatusQuery, None, None), None);
}

#[test]
fn permission_warning_for_mac_hosts_without_the_certificate() {
    assert!(permission_warning(Some(SenseRole::Host), SignKind::Adhoc, Some(14)));
    assert!(permission_warning(Some(SenseRole::Both), SignKind::Unknown, Some(14)));
    assert!(!permission_warning(Some(SenseRole::Host), SignKind::Cert, Some(14)));
    assert!(!permission_warning(Some(SenseRole::Controller), SignKind::Adhoc, Some(14)));
    assert!(!permission_warning(None, SignKind::Adhoc, Some(14)));
    let status = with_warning(GuiStatus::idle(3), true);
    assert!(status.mac_permission_warning);
}

// Sense Remote (Sürüm 15, A2): the move to the Developer ID asks once, then never again. The same
// table as the panel's `notEligibleReason` with SR_MAC_DEVID_FROM_VERSION=15
// (`mac_sign_change_ack_required` / `mac_permissions_ack_required` / nothing).
#[test]
fn developer_id_move_asks_once() {
    use crate::sense::update::sign_mac::{classify_codesign, MAC_DEVID_FROM_VERSION};
    assert_eq!(MAC_DEVID_FROM_VERSION, 15);
    let host = Some(SenseRole::Host);
    // v14 (cert) → v15 (devid): permissions are given once more.
    assert!(permission_warning(host, SignKind::Cert, Some(15)));
    assert!(permission_warning(Some(SenseRole::Both), SignKind::Cert, Some(15)));
    // v15 (devid) → v16, v17: nothing to ask.
    assert!(!permission_warning(host, SignKind::DevId, Some(16)));
    assert!(!permission_warning(host, SignKind::DevId, Some(17)));
    // v13 (cert) → v14 (cert): as before.
    assert!(!permission_warning(host, SignKind::Cert, Some(14)));
    // ad-hoc or unknown → devid: still asks.
    assert!(permission_warning(host, SignKind::Adhoc, Some(15)));
    assert!(permission_warning(host, SignKind::Unknown, Some(16)));
    // No offer yet: the next package is devid.
    assert!(permission_warning(host, SignKind::Cert, None));
    assert!(!permission_warning(host, SignKind::DevId, None));
    // Controller-only Macs never ask.
    assert!(!permission_warning(Some(SenseRole::Controller), SignKind::Cert, Some(15)));
    // What a v15 build reads from itself is what keeps v16 quiet.
    let v15 = "Executable=/Applications/SenseRemote.app/Contents/MacOS/SenseRemote\n\
        CodeDirectory v=20500 size=1 flags=0x10000(runtime) hashes=1+1 location=embedded\n\
        Authority=Developer ID Application: Example Team (AB12CD34EF)\n\
        Authority=Developer ID Certification Authority\nAuthority=Apple Root CA\n\
        TeamIdentifier=AB12CD34EF\n";
    let sign = classify_codesign(true, v15);
    assert_eq!(serde_json::to_value(sign).unwrap(), serde_json::json!("devid"));
    assert!(!permission_warning(host, sign, Some(16)));
}

// The agent reads back what the daemon sends for the heartbeat.
#[test]
fn heartbeat_status_survives_the_channel() {
    let status = UpdateStatus {
        state: crate::sense::update::UpdateState::Available,
        target: Some(4),
        from: None,
        source: None,
        oid: None,
        progress_pct: None,
        error: None,
        error_detail: None,
        attempts: None,
        have: Some(crate::sense::update::Have {
            release: Some(4),
            release_exp: Some(1_795_600_000),
            oid: None,
        }),
        sign: Some(SignKind::Adhoc),
        at: 1_795_000_000,
        retry_at: Some(1_795_000_900),
    };
    let text = serde_json::to_string(&status).unwrap();
    assert_eq!(serde_json::from_str::<UpdateStatus>(&text).unwrap(), status);
    // A daemon older than Sürüm 22 does not say it.
    let older = text.replace(",\"retry_at\":1795000900", "");
    assert!(older != text);
    assert_eq!(serde_json::from_str::<UpdateStatus>(&older).unwrap().retry_at, None);
}

// Sense Remote (Sürüm 13, karar #181): an offer with a rollback order (the shared vector's macOS
// order and candidate notice): the older notice alone gives no event, the order comes out as `Event::Rollback` with
// it; a seen id is a replay unless the engine works on it; the hint may name the rollback.
#[test]
fn rollback_offer_from_the_shared_vector() {
    let v: Value = serde_json::from_str(include_str!("../../testdata/rollback-v1.json")).unwrap();
    let input_of = |name: &str| {
        v["cases"]
            .as_array()
            .unwrap()
            .iter()
            .find(|case| case["name"] == name)
            .unwrap()["input"]
            .clone()
    };
    let input = input_of("rollback_ok_mac");
    let notice = input_of("candidate_ok_mac");
    let keys = |list: &Value| {
        let entries: Vec<String> = list
            .as_array()
            .unwrap()
            .iter()
            .map(|key| format!("{}={}", key["k"].as_str().unwrap(), key["public_key"].as_str().unwrap()))
            .collect();
        crate::sense::envelope_keys::parse_keys(&entries.join(",")).unwrap()
    };
    let (panel, build) = (keys(&v["panel_keys"]), keys(&v["build_keys"]));
    let oid = "rbk_UmJrT3JkZXIwMDAwMDAwMQ";
    let now_s = input["now_s"].as_i64().unwrap();
    let mut seen = crate::sense::update::rollback_seen::SeenList::empty();
    seen.record(oid, now_s + 86_400, now_s).unwrap();
    let empty = crate::sense::update::rollback_seen::SeenList::empty();
    let ctx_with = |use_seen: bool, held: Option<&'static str>| DaemonCtx {
        panel_keys: &panel,
        build_keys: &build,
        iss: input["iss"].as_str().unwrap(),
        api_server: notice["api_server"].as_str().unwrap(),
        platform: Some(manifest::PLATFORM_MACOS),
        did: input["did"].as_str().unwrap(),
        duuid: input["duuid"].as_str().unwrap(),
        now_s,
        installed: input["installed_version"].as_u64().unwrap() as u32,
        seen: if use_seen { &seen } else { &empty },
        held_rollback: held,
    };
    let message = SenseUpdateIpc::Offer {
        release: notice["release"].to_string(),
        order: Some(input["order"].to_string()),
        hint_release: Some(14),
        hint_oid: Some(oid.to_owned()),
    };
    let events = offer_events_of(classify(&message, true, &ctx_with(false, None), None));
    assert_eq!(events.len(), 2, "{events:?}");
    match &events[0] {
        Event::Rollback(Ok((release, order))) => {
            assert_eq!((release.version, order.version), (14, 14));
            assert_eq!(order.kind, crate::sense::update::JobKind::Rollback);
            assert_eq!(order.oid, oid);
        }
        other => panic!("unexpected {other:?}"),
    }
    assert_eq!(
        events[1],
        Event::Hint(Hint { release: Some(14), oid: Some(oid.to_owned()) })
    );
    // Seen before: a replay; unless it is the rollback the engine works on.
    let events = offer_events_of(classify(&message, true, &ctx_with(true, None), None));
    assert_eq!(events[0], Event::Rollback(Err(Reason::Replayed)));
    let events = offer_events_of(classify(&message, true, &ctx_with(true, Some(oid)), None));
    assert!(matches!(events[0], Event::Rollback(Ok(_))));
    // Without the notice the order has nothing to stand on.
    let alone = SenseUpdateIpc::Offer {
        release: String::new(),
        order: Some(input["order"].to_string()),
        hint_release: None,
        hint_oid: None,
    };
    let events = offer_events_of(classify(&alone, true, &ctx_with(false, None), None));
    assert_eq!(events[0], Event::Rollback(Err(Reason::VersionMismatch)));
}
