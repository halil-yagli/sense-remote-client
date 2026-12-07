// Sense Remote (Sürüm 14, TS14, audit B6): two cross-repo vectors, so the client and the panel
// cannot drift by hand. Copied verbatim from the panel repo's `packages/shared/test-vectors/`
// (same SHA-256; update both repositories in the same change).
//   audit-conn-v1.json         `/api/audit/conn` `event`: call/start, call/end (call number, panel
//                              #127), sec/*.
//   device-uninstalled-v1.json `/api/device/uninstalled`: the signed bytes and body of the notice.
// The vector keys are test keys made in memory; the file holds public data only.

use super::conn_policy::Refusal;
use super::lifecycle::{signed_body, signed_bytes, PREFIX_UNINSTALLED};
use super::video_call::link::{call_end_event, call_start_event};
use hbb_common::{
    base64::{engine::general_purpose::URL_SAFE_NO_PAD, Engine as _},
    sodiumoxide::{self, crypto::{hash::sha256, sign}},
};
use serde_json::Value;

const AUDIT: &str = include_str!("testdata/audit-conn-v1.json");
const UNINSTALLED: &str = include_str!("testdata/device-uninstalled-v1.json");

fn static_str(s: &str) -> &'static str {
    Box::leak(s.to_owned().into_boxed_str())
}

/// What the client builds for a vector row's `client` entry.
fn built_by_client(client: &Value) -> Value {
    let args = client["args"].as_array().expect("args");
    match client["fn"].as_str().unwrap() {
        "call_start" => call_start_event(args[0].as_u64().unwrap() as u32),
        "call_end" => call_end_event(
            args[0].as_u64().unwrap() as u32,
            args[1].as_u64().unwrap(),
            args[2].as_u64().unwrap(),
        ),
        "refusal_policy" => Refusal::Policy(static_str(args[0].as_str().unwrap())).audit_event(),
        "refusal_unconfigured" => {
            Refusal::Unconfigured(static_str(args[0].as_str().unwrap())).audit_event()
        }
        other => panic!("unknown client fn in the vector: {other}"),
    }
}

#[test]
fn every_event_the_client_builds_equals_its_vector_row() {
    let v: Value = serde_json::from_str(AUDIT).unwrap();
    let mut checked = 0;
    for case in v["cases"].as_array().unwrap() {
        let Some(client) = case.get("client") else { continue };
        assert_eq!(built_by_client(client), case["event"], "{}", case["name"]);
        // Anything the client builds, the panel takes (a client that drifts would be dropped
        // silently: the connection record does not retry a 4xx).
        assert_eq!(case["panel_accepts"], true, "{}", case["name"]);
        checked += 1;
    }
    assert!(checked >= 10, "the vector lost its client rows: {checked}");
}

#[test]
fn call_number_bounds_equal_the_panels() {
    let v: Value = serde_json::from_str(AUDIT).unwrap();
    let max = v["call_seq_max"].as_u64().unwrap();
    assert_eq!(call_start_event(u32::MAX)["call"], max);
    assert_eq!(call_start_event(0)["call"], 1);
    assert_eq!(call_end_event(0, 0, 0)["call"], 1);
}

#[test]
fn rows_the_panel_refuses_are_never_built_by_the_client() {
    let v: Value = serde_json::from_str(AUDIT).unwrap();
    let built = [
        call_start_event(1),
        call_start_event(0),
        call_start_event(u32::MAX),
        call_end_event(1, 5, 0),
        Refusal::Policy("no_envelope").audit_event(),
        Refusal::Unconfigured("no_role").audit_event(),
    ];
    for case in v["cases"].as_array().unwrap() {
        if case["panel_accepts"] == false {
            assert!(!built.contains(&case["event"]), "{}", case["name"]);
        }
    }
}

// ---------------------------------------------------------------------------------------------

fn verify(pk: &[u8], bytes: &[u8], sig: &str) -> bool {
    let Some(pk) = sign::PublicKey::from_slice(pk) else {
        return false;
    };
    let Ok(sig) = URL_SAFE_NO_PAD.decode(sig) else {
        return false;
    };
    let Ok(sig) = sign::Signature::from_bytes(&sig) else {
        return false;
    };
    sign::verify_detached(&sig, bytes, &pk)
}

#[test]
fn the_uninstall_notice_bytes_and_signature_match_the_panel_vector() {
    sodiumoxide::init().unwrap();
    let v: Value = serde_json::from_str(UNINSTALLED).unwrap();
    assert_eq!(v["prefix"].as_str().unwrap().as_bytes(), PREFIX_UNINSTALLED);
    let pk = URL_SAFE_NO_PAD.decode(v["device_pk"].as_str().unwrap()).unwrap();
    let cases = v["cases"].as_array().unwrap();
    assert_eq!(cases.len(), 4);
    for case in cases {
        let b = &case["body"];
        let bytes = signed_bytes(
            b["id"].as_str().unwrap(),
            b["uuid"].as_str().unwrap(),
            b["ts"].as_i64().unwrap(),
            b["remove_from_panel"].as_bool().unwrap(),
        );
        let ok = verify(&pk, &bytes, b["sig"].as_str().unwrap());
        assert_eq!(ok, case["signature_valid"].as_bool().unwrap(), "{}", case["name"]);
        if let Some(text) = case["signed_text"].as_str() {
            assert_eq!(String::from_utf8(bytes).unwrap(), text, "{}", case["name"]);
        }
    }
}

#[test]
fn the_clients_own_body_has_exactly_the_panels_keys_and_verifies() {
    sodiumoxide::init().unwrap();
    let (pk, sk) = sign::gen_keypair();
    for remove in [true, false] {
        let body = signed_body("123456789", "dGVzdC11dWlk", 1_800_000_000, remove, &sk.0).unwrap();
        let mut keys: Vec<&str> = body.as_object().unwrap().keys().map(String::as_str).collect();
        keys.sort_unstable();
        assert_eq!(keys, ["id", "remove_from_panel", "sig", "ts", "uuid"]);
        let bytes = signed_bytes("123456789", "dGVzdC11dWlk", 1_800_000_000, remove);
        assert!(verify(&pk.0, &bytes, body["sig"].as_str().unwrap()));
        assert_eq!(body["sig"].as_str().unwrap().len(), 86); // the panel's /^[A-Za-z0-9_-]{86}$/
    }
}

fn hex(bytes: &[u8]) -> String {
    bytes.iter().map(|b| format!("{b:02x}")).collect()
}

/// Blob equality between the repositories: the panel test pins the same digests. Changing a
/// vector means changing both pins in the same change.
#[test]
fn the_vector_files_are_byte_identical_to_the_panels() {
    sodiumoxide::init().unwrap();
    assert_eq!(
        hex(&sha256::hash(AUDIT.as_bytes()).0),
        "42ed48a0630fa0387a646cf687211fedb4cc8fa5a3b2c44889c93faeda69902c"
    );
    assert_eq!(
        hex(&sha256::hash(UNINSTALLED.as_bytes()).0),
        "202fc8db71d12a7fc13dd4d53a40f28d3045a83ddc796ff9ddb1bf2c22038b4d"
    );
}
