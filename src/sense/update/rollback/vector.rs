// Sense Remote (Sürüm 13, karar #181): the panel and the client must reach the same result on
// the same bytes. `rollback-v1.json` is made by the panel (`packages/shared`, PN-GD-1) with the
// test keys of `release-v1.json`, whose ids are refused everywhere (`keys::TEST_VECTOR_KEY_IDS`);
// it holds public data only. Copied byte for byte: update both repositories in the same change.
//
// Two kinds of cases: `rollback` (the order against a candidate `{version, platform, sha256}`,
// the installed version and the seen ids) and `candidate` (a signed notice: steps 0–11, then
// `candidate` when older than the installed version, else `not_candidate`).

use super::*;
use crate::sense::{
    envelope_keys::parse_keys,
    update::{
        manifest::{
            self, BuildStatement, BUILD_SIGNING_PREFIX, MAX_UNIX_SECONDS, RELEASE_SIGNING_PREFIX,
        },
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

/// A candidate as the vector gives it (`{version, platform, sha256}` or `null`), valid until the
/// end of time so that only `rollback::verify`'s own rules decide.
fn candidate(value: &Value) -> Option<Release> {
    if value.is_null() {
        return None;
    }
    Some(Release {
        k: String::new(),
        version: value["version"].as_u64().unwrap() as u32,
        platform: str_of(value, "platform").to_owned(),
        file: String::new(),
        url: String::new(),
        sha256: str_of(value, "sha256").to_owned(),
        size: 1,
        notes_url: None,
        notes_summary: None,
        published_at: 0,
        iat: 0,
        exp: MAX_UNIX_SECONDS,
        build: BuildStatement {
            k: String::new(),
            version: 0,
            platform: String::new(),
            file: String::new(),
            sha256: String::new(),
            size: 1,
            commit: String::new(),
            run_id: 1,
            iat: 0,
        },
    })
}

fn name_of<T>(result: &Result<T, Reason>) -> &'static str {
    match result {
        Ok(_) => "ok",
        Err(reason) => reason.as_str(),
    }
}

/// What this client answers for one case.
fn run_case(v: &Value, input: &Value) -> &'static str {
    let panel = keys_of(&v["panel_keys"]);
    let now_s = input["now_s"].as_i64().unwrap();
    let installed = input["installed_version"].as_u64().unwrap() as u32;
    match str_of(input, "kind") {
        "rollback" => {
            let held = candidate(&input["candidate"]);
            let mut seen = SeenList::empty();
            for oid in input["seen_oids"].as_array().unwrap() {
                seen.record(oid.as_str().unwrap(), now_s + ROLLBACK_TTL_S, now_s)
                    .unwrap();
            }
            let expect = Expect {
                iss: str_of(input, "iss"),
                did: str_of(input, "did"),
                duuid: str_of(input, "duuid"),
                now_s,
                release: held.as_ref(),
                installed,
                seen: &seen,
                held_oid: None,
            };
            let order = verify(&input["order"], &panel, &expect);
            if let Ok(order) = &order {
                assert_eq!(order.kind, JobKind::Rollback);
                assert!(is_rollback_id(&order.oid));
                assert!(install_allowed(order.kind, order.version, installed));
                // The engine's own held job is never a replay of itself.
                let again = Expect {
                    held_oid: Some(order.oid.as_str()),
                    ..expect
                };
                let mut seen_it = SeenList::empty();
                seen_it.record(&order.oid, now_s + ROLLBACK_TTL_S, now_s).unwrap();
                let again = Expect { seen: &seen_it, ..again };
                assert!(verify(&input["order"], &panel, &again).is_ok());
            }
            name_of(&order)
        }
        "candidate" => {
            let build = keys_of(&v["build_keys"]);
            let expect = manifest::Expect {
                iss: str_of(input, "iss"),
                api_server: str_of(input, "api_server"),
                platform: str_of(input, "platform"),
                now_s,
            };
            match manifest::verify(&input["release"], &panel, &build, &expect) {
                Ok(release) if release.version < installed => "candidate",
                Ok(_) => "not_candidate",
                Err(reason) => reason.as_str(),
            }
        }
        kind => panic!("unknown case kind {kind}"),
    }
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
    assert_eq!(v["max_signed_p_chars"].as_u64(), Some(MAX_SIGNED_P_CHARS as u64));
    assert_eq!(v["rollback_ttl_s"].as_i64(), Some(ROLLBACK_TTL_S));
    assert_eq!(v["rollback_floor"].as_u64(), Some(u64::from(ROLLBACK_FLOOR)));
    assert_eq!(
        v["seen_max"].as_u64(),
        Some(crate::sense::update::rollback_seen::MAX_SEEN as u64)
    );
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
    assert!(cases.len() >= 70);
    for case in cases {
        let name = str_of(case, "name");
        assert_eq!(run_case(&v, &case["input"]), str_of(case, "expect"), "{name}");
    }
}

// Every step of the rollback order and the threats of the contract (§7) have a case.
#[test]
fn vector_covers_every_step_and_threat() {
    let v = vector();
    let cases = v["cases"].as_array().unwrap();
    let expected: Vec<&str> = cases.iter().map(|case| str_of(case, "expect")).collect();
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
        "candidate",
        "not_candidate",
    ] {
        assert!(expected.contains(&reason), "no case for {reason}");
    }
    let names: Vec<&str> = cases.iter().map(|case| str_of(case, "name")).collect();
    for threat in [
        "rollback_replayed",                     // (1) the same order twice
        "rollback_from_mismatch_after_rollback", // (2) old order after the return
        "rollback_wrong_device_did",             // (3) another computer's order
        "rollback_domain_update_order_prefix",   // (4) signed with the update order prefix
        "rollback_below_floor",                  // (5) below the floor
        "candidate_build_signed_by_panel_key",   // (7) no build key signature
        "rollback_domain_update_order_payload",  // an update order is no rollback order
    ] {
        assert!(names.contains(&threat), "no case {threat}");
    }
}

// The other way round: a valid rollback order is no update order (own prefix and `typ`).
#[test]
fn a_rollback_order_never_passes_as_an_update_order() {
    let v = vector();
    let case = v["cases"]
        .as_array()
        .unwrap()
        .iter()
        .find(|case| case["name"] == "rollback_ok")
        .unwrap();
    let input = &case["input"];
    assert!(is_rollback_order(&input["order"]));
    let held = candidate(&input["candidate"]);
    let panel = keys_of(&v["panel_keys"]);
    let expect = crate::sense::update::order::Expect {
        iss: str_of(input, "iss"),
        did: str_of(input, "did"),
        duuid: str_of(input, "duuid"),
        now_s: input["now_s"].as_i64().unwrap(),
        release: held.as_ref(),
        installed: input["installed_version"].as_u64().unwrap() as u32,
    };
    assert_eq!(
        crate::sense::update::order::verify(&input["order"], &panel, &expect),
        Err(Reason::BadSignature)
    );
}
