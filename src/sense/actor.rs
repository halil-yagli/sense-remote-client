//! Sense Remote (Sürüm 14, GUV-Ç; YH v3 G3 G4 S8, K-1 "Tamamen kaldır", #69-4 #74 #132 E2): who
//! the Controller is, proven to the Host with the panel session, and what that person may do.
//!
//! The proof is the Controller's own grants envelope (`grants`, `{k, p, s}`): the panel signs it
//! for a signed-in Sense employee and binds it to that Controller computer (`did`, `duuid`), the
//! e-mail and at most 12 hours. The Controller puts it in its login request
//! (`LoginRequest.sense_actor`, see `client.rs`); there is no extra panel call and no new panel
//! endpoint (no connection ticket, decision K-1).
//!
//! The Host checks it before the password: signature with the panel keys built into this client,
//! grants prefix, schema, issuer = our panel, `did` = the id the Controller logs in with,
//! validity window, and the `connect` permission. A Controller without a proof (signed out,
//! "Hesap olmadan kimlikle bağlan", `--connect`, a stock RustDesk client, an older Sense build) is
//! refused (`conn_policy::host_admits`).
//!
//! Then the Host itself enforces the person's permissions for the whole connection (G3): what
//! the envelope does not grant is switched off in the connection's control permissions, which
//! every RustDesk permission check on the Host already reads (`Connection::permission`). Hiding
//! a button on the Controller is no longer the only protection.
//!
//! Limits (for the security review): the envelope is public signed data kept in the Controller
//! user's config folder; whoever copies it from that computer could present it for up to its
//! `exp` while claiming that computer's id. It still needs the Host's password. The envelope
//! does not list which Hosts the person may reach; the Host's own envelope names the people who
//! may not reach it (`person_floor`, Sürüm 22), which the Host has from its last heartbeat.

use super::{
    envelope_keys::TrustedKey,
    grants::{self, Reason},
    person_floor::{self, Person},
};
use hbb_common::{
    base64::{engine::general_purpose::URL_SAFE_NO_PAD, Engine as _},
    config::Config,
    log,
};
use serde_json::Value;

/// Longest proof taken (the envelope's payload is at most 65 536 characters).
pub const MAX_PROOF_CHARS: usize = 70_000;

/// A Controller the Host verified.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Actor {
    pub email: String,
    /// Catalogue order, as signed (`grants::APP_PERMISSIONS`).
    pub perms: Vec<String>,
    pub exp: i64,
    /// Sürüm 22: the panel's id of the person, and when this proof was issued.
    pub uid: String,
    pub iat: i64,
}

impl Actor {
    pub fn has(&self, perm: &str) -> bool {
        self.perms.iter().any(|p| p == perm)
    }

    pub fn person(&self) -> Person {
        Person {
            uid: self.uid.clone(),
            iat: self.iat,
        }
    }
}

/// Why a proof was not accepted; the code goes to `sec/conn_refused_policy`.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Refusal {
    Missing,
    Invalid(Reason),
    /// Sürüm 22: valid, but issued before the panel changed what this person may do.
    Outdated,
    NoConnect,
}

impl From<person_floor::Ended> for Refusal {
    fn from(ended: person_floor::Ended) -> Self {
        match ended {
            person_floor::Ended::Outdated => Refusal::Outdated,
            person_floor::Ended::Blocked => Refusal::NoConnect,
        }
    }
}

impl Refusal {
    pub fn code(self) -> &'static str {
        match self {
            Refusal::Missing => "actor_missing",
            Refusal::Invalid(_) | Refusal::Outdated => "actor_invalid",
            Refusal::NoConnect => "actor_no_connect",
        }
    }
}

/// Reads `duuid` and `email` of an envelope's payload before it is verified, so `grants::verify`
/// can be asked with them: the signature then covers exactly these bytes, so a value read here
/// that was changed would fail the signature.
fn claimed(envelope: &Value) -> Option<(String, String)> {
    let p = envelope.get("p")?.as_str()?;
    let bytes = URL_SAFE_NO_PAD.decode(p).ok()?;
    let payload: Value = serde_json::from_slice(&bytes).ok()?;
    let duuid = payload.get("duuid")?.as_str()?.to_owned();
    let email = payload.get("email")?.as_str()?.to_owned();
    Some((duuid, email))
}

/// Host side (pure): the proof text from the login request, the id the Controller logs in with,
/// the panel keys and issuer, and the local clock.
pub fn verify_proof(
    proof: &str,
    peer_id: &str,
    keys: &[TrustedKey],
    iss: &str,
    now_s: i64,
) -> Result<Actor, Refusal> {
    let proof = proof.trim();
    if proof.is_empty() {
        return Err(Refusal::Missing);
    }
    if proof.len() > MAX_PROOF_CHARS || peer_id.trim().is_empty() {
        return Err(Refusal::Invalid(Reason::Malformed));
    }
    let envelope: Value =
        serde_json::from_str(proof).map_err(|_| Refusal::Invalid(Reason::Malformed))?;
    // A payload that can not be read is still given to `verify`, so a forged one is reported as
    // a bad signature (checked first) rather than malformed.
    let (duuid, email) = claimed(&envelope).unwrap_or_default();
    let checked = grants::verify(
        &envelope,
        keys,
        &grants::Expect {
            iss,
            did: peer_id,
            duuid: &duuid,
            email: &email,
            now_s,
            // The Host keeps no grants history: `exp` (≤ 12 h) bounds a replay.
            last_rev: 0,
        },
    )
    .map_err(Refusal::Invalid)?;
    let actor = Actor {
        email: checked.email,
        perms: checked.perms,
        exp: checked.exp,
        uid: checked.uid,
        iat: checked.iat,
    };
    if !actor.has("connect") {
        return Err(Refusal::NoConnect);
    }
    Ok(actor)
}

/// `verify_proof` with this client's panel keys, issuer and clock (`clock`: the panel's time
/// when this process has it, else the computer's).
pub fn verify_proof_now(proof: &str, peer_id: &str) -> Result<Actor, Refusal> {
    let iss = super::envelope::expected_issuer();
    let checked = verify_proof(
        proof,
        peer_id,
        super::envelope_keys::trusted_keys(),
        &iss,
        clock::now_s(),
    );
    if let Err(Refusal::Invalid(reason)) = &checked {
        // The panel's code stays `actor_invalid`; the local log tells a time problem apart.
        log::warn!(
            "Sense Remote: controller proof not valid: {reason:?} (panel time known: {})",
            clock::is_known()
        );
    }
    let actor = checked?;
    // Sense Remote (Sürüm 22): not when the panel changed this person's access since.
    match person_floor::ended_now(&actor.person()) {
        None => Ok(actor),
        Some(ended) => {
            log::warn!("Sense Remote: controller proof does not count here: {ended:?}");
            Err(ended.into())
        }
    }
}

/// Sense Remote (Sürüm 21): the time a proof is checked against. A Host whose own clock is wrong
/// refused every Controller, although the panel tells the time in each heartbeat answer (TLS).
///
/// The panel's time is kept with a reading of a counter that nobody can set and that also runs
/// while the computer sleeps, so a later change of the computer's clock, in either direction,
/// does not move it. It lives only in this process: nothing is stored that could be edited or
/// restored. Before the first answer the computer's clock is used, as before. The validity
/// window and its tolerance (`grants::verify`) are unchanged.
///
/// The panel's device envelopes do not use this (decision R8): they have their own sequence.
pub mod clock {
    use std::{sync::Mutex, time::Duration};

    /// An answer slower than this says too little about "now"; the last known time stays.
    pub const MAX_ROUND_TRIP: Duration = Duration::from_secs(60);
    /// A panel time further than this from the time known so far is not taken.
    pub const MAX_STEP_S: i64 = 48 * 3600;

    /// The panel's time at one reading of the counter.
    #[derive(Debug, Default)]
    pub struct Clock {
        anchor: Option<(i64, Duration)>,
    }

    impl Clock {
        pub const fn new() -> Self {
            Self { anchor: None }
        }

        /// The time now: `counter` = the counter now, `local_s` = the computer's clock.
        pub fn now(&self, counter: Option<Duration>, local_s: i64) -> i64 {
            match (self.anchor, counter) {
                (Some((server_s, at)), Some(counter)) => {
                    server_s.saturating_add(counter.saturating_sub(at).as_secs() as i64)
                }
                _ => local_s,
            }
        }

        /// One panel answer: its time and the counter when the request left and the answer
        /// came. Kept against the moment the request left, so the result is never behind the
        /// panel's real time (a proof can end up to one round trip early, never late).
        pub fn learn(
            &mut self,
            server_s: i64,
            sent: Option<Duration>,
            received: Option<Duration>,
            local_s: i64,
        ) -> bool {
            let (Some(sent), Some(received)) = (sent, received) else {
                return false;
            };
            let slow = received
                .checked_sub(sent)
                .map_or(true, |trip| trip > MAX_ROUND_TRIP);
            let step = server_s.saturating_sub(self.now(Some(received), local_s));
            if slow || step.saturating_abs() > MAX_STEP_S {
                return false;
            }
            self.anchor = Some((server_s, sent));
            true
        }
    }

    static CLOCK: Mutex<Clock> = Mutex::new(Clock::new());

    fn local_s() -> i64 {
        std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .map_or(0, |d| d.as_secs() as i64)
    }

    /// A counter that only runs forward, sleep included. `None` = not readable.
    #[cfg(unix)]
    pub fn counter() -> Option<Duration> {
        use hbb_common::libc;
        // Linux: MONOTONIC stops during sleep, BOOTTIME does not. macOS: MONOTONIC runs on.
        #[cfg(any(target_os = "linux", target_os = "android"))]
        const ID: libc::clockid_t = libc::CLOCK_BOOTTIME;
        #[cfg(not(any(target_os = "linux", target_os = "android")))]
        const ID: libc::clockid_t = libc::CLOCK_MONOTONIC;
        let mut ts: libc::timespec = unsafe { std::mem::zeroed() };
        if unsafe { libc::clock_gettime(ID, &mut ts) } != 0 {
            return None;
        }
        Some(Duration::new(ts.tv_sec as u64, ts.tv_nsec as u32))
    }

    /// Windows: `Instant` is the performance counter, which runs through sleep and hibernation.
    #[cfg(not(unix))]
    pub fn counter() -> Option<Duration> {
        static START: std::sync::OnceLock<std::time::Instant> = std::sync::OnceLock::new();
        Some(START.get_or_init(std::time::Instant::now).elapsed())
    }

    /// The panel's heartbeat answer (`sense_server_time`); `sent` = `counter()` before the request.
    pub fn learn(server_s: Option<i64>, sent: Option<Duration>) {
        if let Some(server_s) = server_s {
            CLOCK.lock().unwrap_or_else(|e| e.into_inner()).learn(
                server_s,
                sent,
                counter(),
                local_s(),
            );
        }
    }

    pub fn now_s() -> i64 {
        CLOCK
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .now(counter(), local_s())
    }

    pub fn is_known() -> bool {
        CLOCK.lock().unwrap_or_else(|e| e.into_inner()).anchor.is_some()
    }
}

// ------------------------------------------------------------------ Controller side

/// `grants.json` as `grants` stores it (only the envelope is read here).
#[derive(serde_derive::Deserialize)]
struct Stored {
    v: u8,
    envelope: Value,
}

/// The proof this Controller sends with every login: its stored grants envelope as compact JSON,
/// "" when there is none (signed out). Nothing secret: the envelope is signed public data, the
/// access token never leaves the computer.
pub fn login_proof() -> String {
    let Ok(text) = std::fs::read_to_string(Config::path("grants.json")) else {
        return String::new();
    };
    proof_from_store(&text)
}

/// Pure part of `login_proof`.
fn proof_from_store(text: &str) -> String {
    serde_json::from_str::<Stored>(text)
        .ok()
        .filter(|stored| stored.v == 1 && stored.envelope.is_object())
        .map(|stored| stored.envelope.to_string())
        .filter(|proof| proof.len() <= MAX_PROOF_CHARS)
        .unwrap_or_default()
}

// ------------------------------------------------------------------ permissions on the Host (G3)

/// RustDesk control permission indices (`rendezvous.proto` `ControlPermissions.Permission`).
mod index {
    pub const KEYBOARD: u32 = 0;
    pub const CLIPBOARD: u32 = 2;
    pub const FILE: u32 = 3;
    pub const TERMINAL: u32 = 6;
    pub const TUNNEL: u32 = 7;
    pub const RESTART: u32 = 8;
    pub const RECORDING: u32 = 9;
    pub const BLOCK_INPUT: u32 = 10;
    pub const PRIVACY_MODE: u32 = 12;
}

/// Person permission → the Host permissions it opens. Without `control` the Controller only
/// watches: no keyboard / mouse, no clipboard, no local input blocking (K190: switching "Yalnız
/// izle" off on the Controller does not help).
const MAP: [(&str, &[u32]); 6] = [
    (
        "control",
        &[index::KEYBOARD, index::CLIPBOARD, index::BLOCK_INPUT],
    ),
    ("file_transfer", &[index::FILE]),
    ("record_session", &[index::RECORDING]),
    ("privacy_mode", &[index::PRIVACY_MODE]),
    ("restart_remote", &[index::RESTART]),
    ("terminal_tunnel", &[index::TERMINAL, index::TUNNEL]),
];

/// The 2-bit "disable" value (`common::get_control_permission`: 1 = off, 2 = on, 0 = not set).
const DISABLE: u64 = 0b01;

/// `ControlPermissions.permissions` for this person: every Host permission the person's grants
/// do not open is set to "off"; the others stay as `existing` had them (the device settings from
/// the panel envelope still apply on top). An "on" from `existing` never survives a person "off".
pub fn control_bits(existing: Option<u64>, actor: &Actor) -> u64 {
    let mut bits = existing.unwrap_or(0);
    for (perm, indices) in MAP {
        if actor.has(perm) {
            continue;
        }
        for i in indices {
            let shift = i * 2;
            bits = (bits & !(0b11u64 << shift)) | (DISABLE << shift);
        }
    }
    bits
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::sense::envelope_keys::parse_keys;

    const VECTOR: &str = include_str!("testdata/grants-v1.json");

    fn vector() -> Value {
        serde_json::from_str(VECTOR).unwrap()
    }

    fn keys(v: &Value) -> Vec<TrustedKey> {
        let entries: Vec<String> = v["keys"]
            .as_array()
            .unwrap()
            .iter()
            .map(|k| {
                format!(
                    "{}={}",
                    k["k"].as_str().unwrap(),
                    k["public_key"].as_str().unwrap()
                )
            })
            .collect();
        parse_keys(&entries.join(",")).unwrap()
    }

    fn case<'a>(v: &'a Value, name: &str) -> &'a Value {
        v["cases"]
            .as_array()
            .unwrap()
            .iter()
            .find(|c| c["name"] == name)
            .unwrap()
    }

    /// The case's envelope verified as a Host would: proof text, the case's `did` as the login
    /// id, the case's issuer and clock.
    fn host_check(name: &str) -> Result<Actor, Refusal> {
        let v = vector();
        let c = case(&v, name);
        let e = &c["expect"];
        verify_proof(
            &c["envelope"].to_string(),
            e["did"].as_str().unwrap(),
            &keys(&v),
            e["iss"].as_str().unwrap(),
            e["now_s"].as_i64().unwrap(),
        )
    }

    #[test]
    fn a_signed_in_controller_is_verified() {
        let actor = host_check("ok_technical").unwrap();
        assert_eq!(actor.email, "calisan@example.test");
        assert_eq!(
            actor.perms,
            ["connect", "control", "file_transfer", "restart_remote"]
        );
        assert!(host_check("ok_all_app_permissions").is_ok());
        // The person and the issue time are the signed ones.
        let v = vector();
        let p = case(&v, "ok_technical")["envelope"]["p"].as_str().unwrap();
        let signed: Value = serde_json::from_slice(&URL_SAFE_NO_PAD.decode(p).unwrap()).unwrap();
        assert_eq!(actor.uid, signed["uid"].as_str().unwrap());
        assert_eq!(actor.iat, signed["iat"].as_i64().unwrap());
    }

    #[test]
    fn no_proof_is_refused() {
        // K-1: girişsiz Controller (no grants stored) sends "".
        let v = vector();
        for proof in ["", "   "] {
            assert_eq!(
                verify_proof(proof, "123456789", &keys(&v), "remote.example.test", 1),
                Err(Refusal::Missing)
            );
        }
    }

    #[test]
    fn a_proof_for_another_computer_is_refused() {
        // G4: an envelope of computer A presented by computer B (another login id).
        let v = vector();
        let c = case(&v, "ok_technical");
        let e = &c["expect"];
        assert_eq!(
            verify_proof(
                &c["envelope"].to_string(),
                "987654321",
                &keys(&v),
                e["iss"].as_str().unwrap(),
                e["now_s"].as_i64().unwrap(),
            ),
            Err(Refusal::Invalid(Reason::WrongDevice))
        );
        assert_eq!(
            host_check("wrong_device_did"),
            Err(Refusal::Invalid(Reason::WrongDevice))
        );
    }

    #[test]
    fn expired_forged_and_foreign_proofs_are_refused() {
        assert_eq!(host_check("expired"), Err(Refusal::Invalid(Reason::Expired)));
        assert_eq!(
            host_check("bad_signature_payload_bit"),
            Err(Refusal::Invalid(Reason::BadSignature))
        );
        assert_eq!(
            host_check("bad_signature_envelope_prefix"),
            Err(Refusal::Invalid(Reason::BadSignature))
        );
        assert_eq!(
            host_check("wrong_issuer"),
            Err(Refusal::Invalid(Reason::WrongIssuer))
        );
        assert_eq!(
            host_check("unknown_key"),
            Err(Refusal::Invalid(Reason::UnknownKey))
        );
    }

    /// `ok_technical` judged at the time `now_s`.
    fn technical_at(now_s: i64) -> Result<Actor, Refusal> {
        let v = vector();
        let c = case(&v, "ok_technical");
        let e = &c["expect"];
        verify_proof(
            &c["envelope"].to_string(),
            e["did"].as_str().unwrap(),
            &keys(&v),
            e["iss"].as_str().unwrap(),
            now_s,
        )
    }

    #[test]
    fn a_wrong_host_clock_is_corrected_with_the_panel_time() {
        use std::time::Duration;
        let v = vector();
        let now = case(&v, "ok_technical")["expect"]["now_s"].as_i64().unwrap();
        let at = |s: u64| Some(Duration::from_secs(s));
        for wrong_by in [13 * 3600, -2 * 3600] {
            let mut clock = clock::Clock::new();
            // The panel was not seen yet: the computer's clock, as before.
            assert_eq!(clock.now(at(1000), now + wrong_by), now + wrong_by);
            assert!(technical_at(clock.now(at(1000), now + wrong_by)).is_err());
            assert!(clock.learn(now, at(1000), at(1001), now + wrong_by));
            assert!(technical_at(clock.now(at(1010), now + wrong_by + 10)).is_ok());
        }
    }

    #[test]
    fn an_expired_proof_stays_expired_whatever_the_computer_clock_says() {
        use std::time::Duration;
        let v = vector();
        let now = case(&v, "ok_technical")["expect"]["now_s"].as_i64().unwrap();
        let exp = technical_at(now).unwrap().exp;
        let at = |s: i64| Some(Duration::from_secs(s as u64));
        let mut clock = clock::Clock::new();
        assert!(clock.learn(now, at(1000), at(1001), now));
        // The proof ran out (tolerance included) while the computer's clock was set back.
        let later = 1000 + (exp - now) + 301;
        assert_eq!(
            technical_at(clock.now(at(later), now)),
            Err(Refusal::Invalid(Reason::Expired))
        );
        // An answer of the panel after that does not bring the old time back either.
        assert!(clock.learn(exp + 302, at(later), at(later + 1), now));
        assert_eq!(
            technical_at(clock.now(at(later + 1), now)),
            Err(Refusal::Invalid(Reason::Expired))
        );
    }

    #[test]
    fn slow_and_far_off_panel_times_are_not_taken() {
        use std::time::Duration;
        let at = |s: u64| Some(Duration::from_secs(s));
        let mut clock = clock::Clock::new();
        let now = 1_800_000_000;
        assert!(!clock.learn(now, at(10), at(71), now));
        assert!(!clock.learn(now, at(10), at(9), now));
        assert!(!clock.learn(now, None, at(11), now));
        assert!(!clock.learn(now - clock::MAX_STEP_S - 1, at(10), at(10), now));
        assert!(!clock.learn(i64::MIN, at(10), at(10), now));
        assert_eq!(clock.now(at(11), now), now);
        // Once known, a step is measured from the panel's time, not from the computer's clock.
        assert!(clock.learn(now, at(10), at(11), now));
        assert!(!clock.learn(now - clock::MAX_STEP_S - 60, at(20), at(20), 0));
        assert_eq!(clock.now(at(30), 0), now + 20);
        // Never behind the panel: counted from when the request left.
        assert!(clock.learn(now + 100, at(100), at(140), 0));
        assert_eq!(clock.now(at(140), 0), now + 140);
    }

    #[test]
    fn the_counter_runs_forward() {
        let a = clock::counter().unwrap();
        assert!(clock::counter().unwrap() >= a);
    }

    #[test]
    fn the_heartbeat_teaches_the_panel_time() {
        let sync = include_str!("../hbbs_http/sync.rs").replace("\r\n", "\n");
        let sent = sync
            .find("let clock_sent = crate::sense::actor::clock::counter();")
            .unwrap();
        let post = sync[sent..].find("post_request_with_status(").unwrap();
        let learn = sync[sent..]
            .find("crate::sense::actor::clock::learn(answer.server_time, clock_sent);")
            .unwrap();
        assert!(post < learn);
        let own = include_str!("actor.rs").replace("\r\n", "\n");
        let now = own.find("pub fn verify_proof_now(").unwrap();
        assert!(own[now..now + 400].contains("clock::now_s()"));
    }

    #[test]
    fn a_proof_without_connect_is_refused() {
        assert_eq!(host_check("ok_no_permissions"), Err(Refusal::NoConnect));
    }

    #[test]
    fn junk_proofs_are_malformed() {
        let v = vector();
        for proof in ["x", "{}", "[]", r#"{"k":"a","p":"!!","s":"b"}"#] {
            assert_eq!(
                verify_proof(proof, "123456789", &keys(&v), "remote.example.test", 1),
                Err(Refusal::Invalid(Reason::Malformed)),
                "{proof}"
            );
        }
        let long = "a".repeat(MAX_PROOF_CHARS + 1);
        assert_eq!(
            verify_proof(&long, "123456789", &keys(&v), "remote.example.test", 1),
            Err(Refusal::Invalid(Reason::Malformed))
        );
    }

    #[test]
    fn refusal_codes() {
        assert_eq!(Refusal::Missing.code(), "actor_missing");
        assert_eq!(Refusal::Invalid(Reason::Expired).code(), "actor_invalid");
        assert_eq!(Refusal::Outdated.code(), "actor_invalid");
        assert_eq!(Refusal::NoConnect.code(), "actor_no_connect");
    }

    #[test]
    fn controller_sends_its_stored_envelope() {
        let v = vector();
        let envelope = case(&v, "ok_technical")["envelope"].clone();
        let store = serde_json::json!({
            "v": 1, "email": "calisan@example.test", "rev": 7, "envelope": envelope
        });
        let proof = proof_from_store(&store.to_string());
        assert_eq!(serde_json::from_str::<Value>(&proof).unwrap(), envelope);
        // Nothing stored, another version, junk: no proof.
        assert_eq!(proof_from_store(""), "");
        assert_eq!(proof_from_store("not json"), "");
        let other = serde_json::json!({"v": 2, "envelope": {}});
        assert_eq!(proof_from_store(&other.to_string()), "");
        let not_object = serde_json::json!({"v": 1, "envelope": "x"});
        assert_eq!(proof_from_store(&not_object.to_string()), "");
    }

    fn get(bits: u64, index: u32) -> Option<bool> {
        match (bits >> (index * 2)) & 0b11 {
            1 => Some(false),
            2 => Some(true),
            _ => None,
        }
    }

    fn actor(perms: &[&str]) -> Actor {
        Actor {
            email: "calisan@example.test".to_owned(),
            perms: perms.iter().map(|p| (*p).to_owned()).collect(),
            exp: 0,
            uid: "usr_01".to_owned(),
            iat: 0,
        }
    }

    #[test]
    fn host_switches_off_what_the_person_may_not_do() {
        // G3: "connect" only = watch only.
        let bits = control_bits(None, &actor(&["connect"]));
        for i in [
            index::KEYBOARD,
            index::CLIPBOARD,
            index::BLOCK_INPUT,
            index::FILE,
            index::RECORDING,
            index::PRIVACY_MODE,
            index::RESTART,
            index::TERMINAL,
            index::TUNNEL,
        ] {
            assert_eq!(get(bits, i), Some(false), "index {i}");
        }
        // Audio, camera, printer stay with the device settings.
        for i in [1, 4, 5, 11, 13] {
            assert_eq!(get(bits, i), None, "index {i}");
        }
    }

    #[test]
    fn granted_permissions_stay_with_the_device_settings() {
        let bits = control_bits(None, &actor(&grants::APP_PERMISSIONS));
        assert_eq!(bits, 0);
        let bits = control_bits(None, &actor(&["connect", "control", "file_transfer"]));
        assert_eq!(get(bits, index::KEYBOARD), None);
        assert_eq!(get(bits, index::FILE), None);
        assert_eq!(get(bits, index::RECORDING), Some(false));
        assert_eq!(get(bits, index::TERMINAL), Some(false));
    }

    #[test]
    fn a_person_off_beats_an_existing_on() {
        let on_everywhere: u64 = (0..14).fold(0, |b, i| b | (0b10u64 << (i * 2)));
        let bits = control_bits(Some(on_everywhere), &actor(&["connect", "control"]));
        assert_eq!(get(bits, index::KEYBOARD), Some(true));
        assert_eq!(get(bits, index::FILE), Some(false));
        assert_eq!(get(bits, index::RESTART), Some(false));
        // Untouched entries keep the existing value.
        assert_eq!(get(bits, 4), Some(true));
    }

    #[test]
    fn host_permission_indices_match_rustdesk() {
        use hbb_common::protobuf::Enum;
        use hbb_common::rendezvous_proto::control_permissions::Permission;
        assert_eq!(Permission::keyboard.value() as u32, index::KEYBOARD);
        assert_eq!(Permission::clipboard.value() as u32, index::CLIPBOARD);
        assert_eq!(Permission::file.value() as u32, index::FILE);
        assert_eq!(Permission::terminal.value() as u32, index::TERMINAL);
        assert_eq!(Permission::tunnel.value() as u32, index::TUNNEL);
        assert_eq!(Permission::restart.value() as u32, index::RESTART);
        assert_eq!(Permission::recording.value() as u32, index::RECORDING);
        assert_eq!(Permission::block_input.value() as u32, index::BLOCK_INPUT);
        assert_eq!(Permission::privacy_mode.value() as u32, index::PRIVACY_MODE);
        // And the decoder the Host uses reads our "off".
        let bits = control_bits(None, &actor(&["connect"]));
        assert_eq!(
            crate::get_control_permission(bits, Permission::keyboard),
            Some(false)
        );
        assert_eq!(
            crate::get_control_permission(bits, Permission::audio),
            None
        );
    }

    #[test]
    fn every_person_permission_but_connect_and_install_is_mapped() {
        for perm in grants::APP_PERMISSIONS {
            let mapped = MAP.iter().any(|(p, _)| *p == perm);
            assert_eq!(mapped, !matches!(perm, "connect" | "install_device"), "{perm}");
        }
    }
}
