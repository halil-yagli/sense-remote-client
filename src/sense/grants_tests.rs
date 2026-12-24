// Sense Remote: grants verification against the panel's shared vector (`grants-v1.json`, made by
// `packages/shared/scripts/make-grants-vector.ts` with keys that existed only in memory; public
// data only). Copied verbatim: update both repositories in the same change.

use super::*;
use crate::sense::envelope_keys::{key_id, parse_keys};

const VECTOR: &str = include_str!("testdata/grants-v1.json");

fn vector() -> Value {
    serde_json::from_str(VECTOR).expect("grants-v1.json is valid JSON")
}

#[test]
fn first_fetch_failures_are_retried_three_times_in_about_ten_seconds() {
    // Nothing stored: 3 quick retries after the first failure, then the poll (Sürüm 14, #191:
    // growing while the panel stays away).
    let waits: Vec<Duration> = (0..=5).map(|n| next_wait(n, false)).collect();
    assert_eq!(waits[0], POLL_INTERVAL);
    assert_eq!(&waits[1..=3], &[FIRST_FETCH_RETRY; 3]);
    assert_eq!(&waits[4..], &[POLL_INTERVAL * 2, POLL_INTERVAL * 4]);
    let total = FIRST_FETCH_RETRY * FIRST_FETCH_RETRIES;
    assert!(total >= Duration::from_secs(9) && total <= Duration::from_secs(11));
    // With a checked envelope stored (its own `exp` covers a short outage): no quick retries.
    for n in 0..=3 {
        assert_eq!(next_wait(n, true), POLL_INTERVAL);
    }
}

// Sürüm 14 (#191): a panel that keeps failing is asked 20, 40, 80 … s apart, at most every
// 5 minutes (was every 10 s without end).
#[test]
fn a_failing_panel_is_asked_less_and_less_often() {
    for stored in [true, false] {
        let waits: Vec<u64> = (4..=12).map(|n| next_wait(n, stored).as_secs()).collect();
        assert_eq!(waits, vec![20, 40, 80, 160, 300, 300, 300, 300, 300]);
        assert_eq!(next_wait(u32::MAX, stored), MAX_FAILURE_WAIT);
    }
}

fn str_of<'a>(value: &'a Value, field: &str) -> &'a str {
    value[field]
        .as_str()
        .unwrap_or_else(|| panic!("{field} is a string"))
}

fn vector_keys(v: &Value) -> Vec<TrustedKey> {
    let entries: Vec<String> = v["keys"]
        .as_array()
        .unwrap()
        .iter()
        .map(|key| format!("{}={}", str_of(key, "k"), str_of(key, "public_key")))
        .collect();
    parse_keys(&entries.join(",")).expect("vector keys parse as SENSE_ENVELOPE_KEYS")
}

fn expect_of(case: &Value) -> Expect<'_> {
    let e = &case["expect"];
    Expect {
        iss: str_of(e, "iss"),
        did: str_of(e, "did"),
        duuid: str_of(e, "duuid"),
        email: str_of(e, "email"),
        now_s: e["now_s"].as_i64().unwrap(),
        last_rev: e["last_rev"].as_u64().unwrap(),
    }
}

fn case<'a>(v: &'a Value, name: &str) -> &'a Value {
    v["cases"]
        .as_array()
        .unwrap()
        .iter()
        .find(|c| c["name"] == name)
        .unwrap_or_else(|| panic!("case {name}"))
}

#[test]
fn vector_constants_match() {
    let v = vector();
    assert_eq!(v["v"], 1);
    assert_eq!(str_of(&v, "prefix").as_bytes(), SIGNING_PREFIX);
    assert_ne!(SIGNING_PREFIX, crate::sense::envelope::SIGNING_PREFIX);
    assert_eq!(v["clock_skew_s"].as_i64(), Some(CLOCK_SKEW_S));
    assert_eq!(v["max_lifetime_s"].as_i64(), Some(MAX_LIFETIME_S));
    let catalogue: Vec<&str> = v["app_permissions"]
        .as_array()
        .unwrap()
        .iter()
        .map(|p| p.as_str().unwrap())
        .collect();
    assert_eq!(catalogue, APP_PERMISSIONS);
    let keys = vector_keys(&v);
    assert_eq!(keys.len(), 2);
    for key in &keys {
        assert_eq!(key.k, key_id(&key.public_key));
    }
}

#[test]
fn vector_cases_match() {
    let v = vector();
    let keys = vector_keys(&v);
    let cases = v["cases"].as_array().unwrap();
    assert_eq!(cases.len(), 29);
    let mut failures = Vec::new();
    for case in cases {
        let name = str_of(case, "name");
        let wanted = str_of(case, "result");
        let got = verify(&case["envelope"], &keys, &expect_of(case));
        let got_name = match &got {
            Ok(_) => "ok",
            Err(reason) => reason.as_str(),
        };
        if got_name != wanted {
            failures.push(format!("{name}: expected {wanted}, got {got_name}"));
            continue;
        }
        if let Ok(grants) = got {
            let perms: Vec<String> = serde_json::from_value(case["perms"].clone()).unwrap();
            assert_eq!(grants.perms, perms, "{name}");
            assert_eq!(Some(grants.rev), case["rev"].as_u64(), "{name}");
            assert!(grants.exp > grants.iat, "{name}");
        }
    }
    assert!(failures.is_empty(), "vector mismatch:\n{}", failures.join("\n"));
}

#[test]
fn no_trusted_key_refuses_everything() {
    let v = vector();
    let ok = case(&v, "ok_technical");
    assert_eq!(
        verify(&ok["envelope"], &[], &expect_of(ok)),
        Err(Reason::UnknownKey)
    );
}

#[test]
fn a_strategy_signature_is_not_grants() {
    // The same payload signed with the strategy prefix fails, whatever else is right.
    let v = vector();
    let keys = vector_keys(&v);
    let c = case(&v, "bad_signature_envelope_prefix");
    assert_eq!(verify(&c["envelope"], &keys, &expect_of(c)), Err(Reason::BadSignature));
}

#[test]
fn rev_never_goes_back_but_may_stay() {
    let v = vector();
    let keys = vector_keys(&v);
    let ok = case(&v, "ok_technical");
    let mut expect = expect_of(ok);
    for (last_rev, result) in [(0, true), (7, true), (8, false)] {
        expect.last_rev = last_rev;
        let got = verify(&ok["envelope"], &keys, &expect);
        assert_eq!(got.is_ok(), result, "last_rev {last_rev}");
        if !result {
            assert_eq!(got, Err(Reason::Replayed));
        }
    }
}

#[test]
fn answer_is_closed_unless_ok() {
    let grants = Grants {
        perms: vec!["connect".to_owned(), "control".to_owned()],
        uid: "usr_01".to_owned(),
        email: "calisan@example.test".to_owned(),
        rev: 7,
        iat: 1,
        exp: 2,
    };
    let ok = answer(Some(Ok(&grants)), None);
    assert_eq!(ok["state"], "ok");
    assert_eq!(ok["perms"], json!(["connect", "control"]));
    assert_eq!(ok["email"], "calisan@example.test");
    assert_eq!(ok["rev"], 7);
    // A refused newer envelope does not close a stored valid one.
    assert_eq!(answer(Some(Ok(&grants)), Some(Reason::Replayed))["state"], "ok");
    for (checked, rejected, state) in [
        (None, None, "missing"),
        (None, Some(Reason::Expired), "expired"),
        (None, Some(Reason::BadSignature), "invalid"),
        (Some(Err(Reason::Expired)), None, "expired"),
        (Some(Err(Reason::WrongUser)), None, "invalid"),
        (Some(Err(Reason::UnknownKey)), None, "invalid"),
    ] {
        let value = answer(checked, rejected);
        assert_eq!(value["state"], state);
        assert_eq!(value["perms"], json!([]), "{state}");
        assert_eq!(value["email"], "", "{state}");
        assert_eq!(value["rev"], 0, "{state}");
    }
}

#[test]
fn panel_answers() {
    let envelope = json!({ "k": "a", "p": "b", "s": "c" });
    let body = json!({ "grants": envelope }).to_string();
    assert_eq!(outcome(200, &body), Outcome::Envelope(envelope));
    assert_eq!(outcome(200, "{}"), Outcome::Retry);
    assert_eq!(outcome(200, "not json"), Outcome::Retry);
    assert_eq!(outcome(200, r#"{"grants":{},"x":1}"#), Outcome::Retry);
    assert_eq!(outcome(304, ""), Outcome::NotModified);
    assert_eq!(outcome(401, r#"{"error":"token_invalid"}"#), Outcome::Revoked);
    assert_eq!(outcome(403, r#"{"error":"token_purpose"}"#), Outcome::Revoked);
    for status in [409, 429, 500, 0] {
        assert_eq!(outcome(status, ""), Outcome::Retry, "{status}");
    }
}

#[test]
fn etag_is_the_panels_form() {
    assert_eq!(etag(7, 1800028800), "\"7-1800028800\"");
}

#[test]
fn session_email_reads_email_then_name() {
    assert_eq!(
        session_email(r#"{"name":"a@example.test","email":"b@example.test"}"#).as_deref(),
        Some("b@example.test")
    );
    assert_eq!(
        session_email(r#"{"name":"a@example.test","email":""}"#).as_deref(),
        Some("a@example.test")
    );
    assert_eq!(session_email(r#"{"name":" "}"#), None);
    assert_eq!(session_email(""), None);
}

#[test]
fn email_check_follows_zod() {
    for good in ["calisan@example.test", "a.b+c@sub.example.com", "x@a-b.io", "o'neil@ex.org"] {
        assert!(is_email(good), "{good}");
    }
    for bad in [
        "",
        "plain",
        "@example.test",
        ".a@example.test",
        "a..b@example.test",
        "a.@example.test",
        "a@example",
        "a@-x.test",
        "a@example.t",
        "a@example.t3st",
        "a b@example.test",
    ] {
        assert!(!is_email(bad), "{bad}");
    }
}

// Sürüm 14 (B4): a hidden window stretches the poll to 5 minutes; a shown one keeps its beat.
#[test]
fn a_hidden_window_polls_at_most_every_five_minutes() {
    let s = Duration::from_secs;
    // Shown: the usual wait, less what already passed.
    assert_eq!(due_in(s(0), POLL_INTERVAL, true), s(10));
    assert_eq!(due_in(s(4), POLL_INTERVAL, true), s(6));
    assert_eq!(due_in(s(10), POLL_INTERVAL, true), Duration::ZERO);
    // Hidden: at least HIDDEN_WAIT, also after the quick first-fetch retries.
    assert_eq!(due_in(s(0), POLL_INTERVAL, false), HIDDEN_WAIT);
    assert_eq!(due_in(s(0), FIRST_FETCH_RETRY, false), HIDDEN_WAIT);
    assert_eq!(due_in(s(290), POLL_INTERVAL, false), s(10));
    assert_eq!(due_in(s(300), POLL_INTERVAL, false), Duration::ZERO);
    // A failing panel keeps its longer wait (never shorter than the hidden one).
    assert_eq!(due_in(s(0), MAX_FAILURE_WAIT, false), MAX_FAILURE_WAIT);
    // Hiding the window while a 10 s wait runs: the wait is not over after 10 s any more.
    assert!(due_in(s(10), POLL_INTERVAL, false) > Duration::ZERO);
    // Requests per minute: shown 6, hidden 0.2 (R1 / #191 load line).
    assert_eq!(60 / POLL_INTERVAL.as_secs(), 6);
    assert_eq!(HIDDEN_WAIT.as_secs() / 60, 5);
}

#[test]
fn only_hidden_to_shown_wakes_the_poller() {
    let mut pace = Pace { visible: true, kicks: 0 };
    assert!(!apply_visible(&mut pace, true), "already shown");
    assert!(!apply_visible(&mut pace, false), "hiding wakes nobody");
    assert!(!pace.visible);
    assert!(!apply_visible(&mut pace, false), "still hidden");
    assert_eq!(pace.kicks, 0);
    assert!(apply_visible(&mut pace, true), "shown again: ask at once");
    assert!(pace.visible);
    assert_eq!(pace.kicks, 1);
}

// Fail closed: the pace only moves the next fetch; a stored envelope past its `exp` is still
// refused whether the window is hidden or not (`check` knows nothing about the pace).
#[test]
fn the_pace_does_not_touch_the_envelope_check() {
    assert!(HIDDEN_WAIT < Duration::from_secs(MAX_LIFETIME_S as u64));
    assert!(HIDDEN_WAIT.as_secs() as i64 <= CLOCK_SKEW_S, "a hidden poll stays within the clock allowance");
}

// Sürüm 15 (2026-12-10, Sense Slayer): every second poll failed with
// `hyper::Error(IncompleteMessage)`. The panel's front proxy closes an idle keep-alive connection
// after 5 s; the poller kept one client (and its connection) between polls 10 s apart and wrote
// into the closed connection. The servers below act like that proxy on 127.0.0.1.

#[test]
fn only_a_timeout_is_not_tried_again_at_once() {
    let incomplete = r#"reqwest::Error { kind: Request, url: "https://panel.invalid/api/sense/grants", source: hyper_util::client::legacy::Error(SendRequest, hyper::Error(IncompleteMessage)) }"#;
    let timeout = r#"reqwest::Error { kind: Request, url: "https://panel.invalid/api/sense/grants", source: TimedOut }"#;
    assert!(retry_at_once(incomplete));
    assert!(retry_at_once("error sending request: connection reset by peer"));
    assert!(retry_at_once("error trying to connect: dns error"));
    assert!(!retry_at_once(timeout));
    assert!(!retry_at_once("operation timed out"));
}

/// What the test proxy does with the n-th connection.
#[derive(Clone, Copy)]
enum Conn {
    /// Answers 304 (keep-alive), then closes the connection after 200 ms without a request.
    Answer,
    /// Reads the request and closes without an answer (the client sees `IncompleteMessage`).
    Drop,
}

/// A local server that treats its connections as `plan` says (the last entry repeats). Returns
/// the grants URL and the number of connections it accepted.
fn proxy_like_server(
    plan: Vec<Conn>,
) -> (String, std::sync::Arc<std::sync::atomic::AtomicUsize>) {
    use std::io::{Read, Write};
    use std::sync::atomic::{AtomicUsize, Ordering};
    let listener = std::net::TcpListener::bind("127.0.0.1:0").expect("bind");
    let url = format!("http://{}{GRANTS_PATH}", listener.local_addr().unwrap());
    let accepted = std::sync::Arc::new(AtomicUsize::new(0));
    let count = accepted.clone();
    std::thread::spawn(move || {
        for (n, stream) in listener.incoming().enumerate() {
            let Ok(mut stream) = stream else { continue };
            count.fetch_add(1, Ordering::SeqCst);
            let conn = plan[n.min(plan.len() - 1)];
            std::thread::spawn(move || {
                let read_request = |stream: &mut std::net::TcpStream| -> bool {
                    let mut seen = Vec::new();
                    let mut buf = [0u8; 1024];
                    while !seen.windows(4).any(|w| w == b"\r\n\r\n") {
                        match stream.read(&mut buf) {
                            Ok(0) | Err(_) => return false,
                            Ok(n) => seen.extend_from_slice(&buf[..n]),
                        }
                    }
                    true
                };
                if !read_request(&mut stream) {
                    return;
                }
                if let Conn::Drop = conn {
                    let _ = stream.shutdown(std::net::Shutdown::Both);
                    return;
                }
                loop {
                    let answer = b"HTTP/1.1 304 Not Modified\r\nConnection: keep-alive\r\nETag: \"1-2\"\r\n\r\n";
                    if stream.write_all(answer).is_err() {
                        return;
                    }
                    // The proxy's idle limit (5 s there, 200 ms here).
                    let _ = stream.set_read_timeout(Some(Duration::from_millis(200)));
                    if !read_request(&mut stream) {
                        let _ = stream.shutdown(std::net::Shutdown::Both);
                        return;
                    }
                }
            });
        }
    });
    (url, accepted)
}

fn status_of(response: &str) -> Option<u64> {
    serde_json::from_str::<Value>(response).ok()?.get("status_code")?.as_u64()
}

#[test]
fn every_poll_opens_a_new_connection_so_a_closed_idle_one_is_never_reused() {
    let (url, accepted) = proxy_like_server(vec![Conn::Answer]);
    for _ in 0..3 {
        let response = request(url.clone(), "{}".to_owned()).expect("the panel answers");
        assert_eq!(status_of(&response), Some(304));
        // Longer than the idle limit: the connection of the last poll is closed by now and the
        // next poll does not use it (one accepted connection per poll, counted below).
        std::thread::sleep(Duration::from_millis(600));
    }
    assert_eq!(accepted.load(std::sync::atomic::Ordering::SeqCst), 3);
}

#[test]
fn a_connection_closed_without_an_answer_is_tried_again_once_on_a_new_connection() {
    // 1st: a normal answer (the TLS setting of the URL is then known, so the request code does
    // not try again by itself); 2nd: closed without an answer; 3rd: the retry.
    let (url, accepted) = proxy_like_server(vec![Conn::Answer, Conn::Drop, Conn::Answer]);
    let first = request(url.clone(), "{}".to_owned()).expect("first answer");
    assert_eq!(status_of(&first), Some(304));
    let second = request(url, "{}".to_owned()).expect("answered by the retry");
    assert_eq!(status_of(&second), Some(304));
    assert_eq!(accepted.load(std::sync::atomic::Ordering::SeqCst), 3);
}

// Sürüm 22: a Host refused the stored proof as outdated: the next fetch asks for a new envelope.
#[test]
fn a_refused_proof_is_not_asked_about_again() {
    let grants = Grants {
        perms: vec!["connect".to_owned()],
        uid: "usr_a".to_owned(),
        email: "calisan@example.test".to_owned(),
        rev: 7,
        iat: 1_000,
        exp: 2_000,
    };
    assert_eq!(if_none_match(Some(&grants), false), Some(etag(7, 2_000)));
    assert_eq!(if_none_match(Some(&grants), true), None);
    assert_eq!(if_none_match(None, false), None);

    // Only the "outdated" answer counts.
    REFUSED_BY_HOST.store(false, Ordering::SeqCst);
    note_refusal(r#"sense_refused {"neden":"actor_no_connect"}"#);
    note_refusal("Wrong Password");
    assert!(!REFUSED_BY_HOST.load(Ordering::SeqCst));
    note_refusal(r#"sense_refused {"neden":"actor_invalid"}"#);
    assert!(REFUSED_BY_HOST.swap(false, Ordering::SeqCst));
}
