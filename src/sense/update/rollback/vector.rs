// Sense Remote (Sürüm 13, karar #181): the panel and the client must reach the same result on
// the same bytes. `rollback-v1.json` holds public data only: test keys from the same labels as
// `release-v1.json`, whose ids are refused everywhere (`keys::TEST_VECTOR_KEY_IDS`). Copied byte
// for byte: the panel's copy (`packages/shared/src/testdata/rollback-v1.json`) has the same
// SHA-256; update both repositories in the same change.

use super::*;
use crate::sense::{
    envelope_keys::parse_keys,
    update::{
        manifest::{self, BUILD_SIGNING_PREFIX, RELEASE_SIGNING_PREFIX},
        order::UPDATE_ORDER_SIGNING_PREFIX,
    },
};

const VECTOR: &str = include_str!("../../testdata/rollback-v1.json");

fn vector() -> Value {
    serde_json::from_str(VECTOR).expect("rollback-v1.json is valid JSON")
}

fn str_of<'a>(value: &'a Value, field: &str) -> &'a str {
    value[field]
        .as_str()
        .unwrap_or_else(|| panic!("{field} is a string"))
}

/// Through the `SENSE_ENVELOPE_KEYS` format, which also proves both sides derive `k` alike.
fn keys_of(list: &Value) -> Vec<TrustedKey> {
    let entries: Vec<String> = list
        .as_array()
        .unwrap()
        .iter()
        .map(|key| format!("{}={}", str_of(key, "k"), str_of(key, "public_key")))
        .collect();
    parse_keys(&entries.join(",")).expect("vector keys parse")
}

fn name_of<T>(result: &Result<T, Reason>) -> &'static str {
    match result {
        Ok(_) => "ok",
        Err(reason) => reason.as_str(),
    }
}

/// The notice's verdict (`None` without a notice) and the order's, as this client gives them.
fn run_case(v: &Value, input: &Value) -> (Option<&'static str>, &'static str) {
    assert_eq!(str_of(input, "kind"), "rollback");
    let panel = keys_of(&v["panel_keys"]);
    let build = keys_of(&v["build_keys"]);
    let now_s = input["now_s"].as_i64().unwrap();
    let installed = input["installed_version"].as_u64().unwrap() as u32;
    let release = if input["release"].is_null() {
        None
    } else {
        let expect = manifest::Expect {
            iss: str_of(input, "iss"),
            api_server: str_of(input, "api_server"),
            platform: str_of(input, "platform"),
            now_s,
        };
        Some(manifest::verify(&input["release"], &panel, &build, &expect))
    };
    let mut seen = SeenList::empty();
    for oid in input["seen"].as_array().unwrap() {
        let oid = oid.as_str().unwrap();
        seen.record(oid, now_s + ROLLBACK_TTL_S, now_s).unwrap();
    }
    let candidate = release.as_ref().and_then(|r| r.as_ref().ok());
    let expect = Expect {
        iss: str_of(input, "iss"),
        did: str_of(input, "did"),
        duuid: str_of(input, "duuid"),
        now_s,
        release: candidate,
        installed,
        seen: &seen,
        held_oid: input["held_oid"].as_str(),
    };
    let order = verify(&input["order"], &panel, &expect);
    if let Ok(order) = &order {
        assert_eq!(order.kind, JobKind::Rollback);
        assert!(is_rollback_id(&order.oid));
        assert!(install_allowed(order.kind, order.version, installed));
    }
    (release.as_ref().map(name_of), name_of(&order))
}

#[test]
fn vector_constants_match() {
    let v = vector();
    assert_eq!(v["v"], 1);
    let prefixes = &v["prefixes"];
    assert_eq!(str_of(prefixes, "rollback_order").as_bytes(), ROLLBACK_ORDER_SIGNING_PREFIX);
    assert_eq!(str_of(prefixes, "update_order").as_bytes(), UPDATE_ORDER_SIGNING_PREFIX);
    assert_eq!(str_of(prefixes, "release").as_bytes(), RELEASE_SIGNING_PREFIX);
    assert_eq!(str_of(prefixes, "build").as_bytes(), BUILD_SIGNING_PREFIX);
    assert_eq!(v["clock_skew_s"].as_i64(), Some(CLOCK_SKEW_S));
    assert_eq!(v["rollback_ttl_s"].as_i64(), Some(ROLLBACK_TTL_S));
    assert_eq!(v["rollback_floor"].as_u64(), Some(u64::from(ROLLBACK_FLOOR)));
    assert_eq!(keys_of(&v["panel_keys"]).len(), 2);
    assert_eq!(keys_of(&v["build_keys"]).len(), 1);
}

// The vector's keys are test keys: never accepted by a real build.
#[test]
fn vector_keys_are_refused_test_keys() {
    let v = vector();
    for list in ["panel_keys", "build_keys"] {
        for key in keys_of(&v[list]) {
            assert!(
                crate::sense::update::keys::TEST_VECTOR_KEY_IDS.contains(&key.k.as_str()),
                "{} is not a listed test key",
                key.k
            );
        }
    }
}

#[test]
fn vector_cases_match() {
    let v = vector();
    let cases = v["cases"].as_array().unwrap();
    assert!(cases.len() >= 40);
    for case in cases {
        let name = str_of(case, "name");
        let (release, order) = run_case(&v, &case["input"]);
        assert_eq!(release, case["expect_release"].as_str(), "{name}: notice");
        assert_eq!(order, str_of(case, "expect"), "{name}: order");
    }
}

// Every reason of the rollback order and the threats of the contract (§7) have a case.
#[test]
fn vector_covers_every_step_and_threat() {
    let v = vector();
    let expected: Vec<&str> = v["cases"]
        .as_array()
        .unwrap()
        .iter()
        .map(|case| str_of(case, "expect"))
        .collect();
    for reason in [
        "ok",
        "malformed",
        "unknown_key",
        "bad_signature",
        "bad_payload",
        "wrong_issuer",
        "wrong_device",
        "not_yet_valid",
        "expired",
        "version_mismatch",
        "release_mismatch",
        "from_mismatch",
        "not_older",
        "below_floor",
        "replayed",
    ] {
        assert!(expected.contains(&reason), "no case for {reason}");
    }
    let names: Vec<&str> = v["cases"]
        .as_array()
        .unwrap()
        .iter()
        .map(|case| str_of(case, "name"))
        .collect();
    for threat in [
        "rollback_replayed",                         // (1) the same order twice
        "rollback_from_mismatch_after_return",       // (2) old order after the return
        "rollback_wrong_device_did",                 // (3) another computer's order
        "rollback_bad_signature_update_prefix",      // (4) signed with the update order prefix
        "rollback_below_floor",                      // (5) below the floor
        "rollback_version_mismatch_build_broken",    // (7) no build key signature
        "rollback_bad_payload_update_typ",           // an update order is no rollback order
    ] {
        assert!(names.contains(&threat), "no case {threat}");
    }
}

// The other way round: a valid rollback order is no update order (own prefix and `typ`), and
// the update order's own downgrade rule stays.
#[test]
fn a_rollback_order_never_passes_as_an_update_order() {
    let v = vector();
    let case = v["cases"]
        .as_array()
        .unwrap()
        .iter()
        .find(|case| case["name"] == "rollback_ok_now")
        .unwrap();
    let input = &case["input"];
    assert!(is_rollback_order(&input["order"]));
    let panel = keys_of(&v["panel_keys"]);
    let build = keys_of(&v["build_keys"]);
    let release = manifest::verify(
        &input["release"],
        &panel,
        &build,
        &manifest::Expect {
            iss: str_of(input, "iss"),
            api_server: str_of(input, "api_server"),
            platform: str_of(input, "platform"),
            now_s: input["now_s"].as_i64().unwrap(),
        },
    )
    .unwrap();
    // Step 12: the older notice alone is nothing to install.
    assert!(!release.is_newer_than(input["installed_version"].as_u64().unwrap() as u32));
    let expect = crate::sense::update::order::Expect {
        iss: str_of(input, "iss"),
        did: str_of(input, "did"),
        duuid: str_of(input, "duuid"),
        now_s: input["now_s"].as_i64().unwrap(),
        release: Some(&release),
        installed: input["installed_version"].as_u64().unwrap() as u32,
    };
    assert_eq!(
        crate::sense::update::order::verify(&input["order"], &panel, &expect),
        Err(Reason::BadSignature)
    );
}
