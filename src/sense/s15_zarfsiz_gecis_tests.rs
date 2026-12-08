// Sense Remote (Sürüm 15, S15-3): pins the update migration contract after the 2026-12-08
// incident. A Sürüm 14 Host refuses every connection until one signed panel envelope was
// applied (no `EnvelopeSeq` = `no_envelope`). A computer that came from Sürüm 13 has no
// envelope, so the panel must send one before (or right after) the update; these tests keep the
// client side of that contract from changing silently:
//   1. a Host / Both with no stored seq says `no_envelope` and refuses;
//   2. one valid envelope applied (verify -> apply steps -> stored seq) opens it: the "Panel
//      onayı bekleniyor" state is "" and the Host admits a proven Controller;
//   3. a Controller-only computer is never held by a missing envelope.
// The keys are made at run time; nothing secret is stored in the repository.

use super::{
    conn_policy::{controller_admits, host_admits, unconfigured_state, Refusal, RoleState},
    envelope::{Expect, OptionRule, Reason, ALLOWED_OPTIONS, SIGNING_PREFIX},
    envelope_apply::{apply_steps, check, ApplySteps},
    envelope_keys::{key_id, TrustedKey},
    envelope_seq::{may_store, seq_or_missing, StoreError},
    SenseRole,
};
use hbb_common::{
    base64::{engine::general_purpose::URL_SAFE_NO_PAD, Engine as _},
    sodiumoxide::{self, crypto::sign},
};
use serde_json::{json, Map, Value};

const ISS: &str = "remote.snsdpt.com";
const DID: &str = "123456789";
const DUUID: &str = "dGVzdC11dWlk";
const NOW: i64 = 1_800_000_000;
const HOST: RoleState = Ok(Some(SenseRole::Host));
const CTRL: RoleState = Ok(Some(SenseRole::Controller));
const BOTH: RoleState = Ok(Some(SenseRole::Both));

fn trusted_signer() -> (sign::SecretKey, TrustedKey) {
    sodiumoxide::init().unwrap();
    let (pk, sk) = sign::gen_keypair();
    let trusted = TrustedKey {
        k: key_id(&pk.0),
        public_key: pk.0,
    };
    (sk, trusted)
}

/// The panel's default envelope: the full allowed option set, signed.
fn signed_default_envelope(sk: &sign::SecretKey, k: &str, seq: u64) -> Value {
    let mut set = Map::new();
    for (key, rule) in ALLOWED_OPTIONS {
        let value = match rule {
            OptionRule::YesNo => "Y",
            OptionRule::Empty | OptionRule::Minutes => "",
        };
        set.insert(key.to_owned(), json!(value));
    }
    let payload = json!({
        "v": 1, "typ": "strategy", "iss": ISS, "did": DID, "duuid": DUUID, "seq": seq,
        "nonce": "AAECAwQFBgcICQoLDA0ODw", "iat": NOW, "nbf": NOW, "exp": NOW + 7 * 86_400,
        "body": { "config_options": Value::Object(set), "revision": 1 },
    });
    let payload = serde_json::to_vec(&payload).unwrap();
    let mut data = SIGNING_PREFIX.to_vec();
    data.extend_from_slice(&payload);
    let signature = &sign::sign(&data, sk)[..64];
    json!({
        "k": k,
        "p": URL_SAFE_NO_PAD.encode(&payload),
        "s": URL_SAFE_NO_PAD.encode(signature),
    })
}

fn expect(last_seq: u64) -> Expect<'static> {
    Expect {
        iss: ISS,
        did: DID,
        duuid: DUUID,
        now_s: NOW,
        last_seq,
    }
}

/// An in-memory computer: the stored seq as `read_last_seq` would answer it.
struct Computer {
    stored: Result<u64, String>,
    pending_seq: u64,
}

impl Computer {
    /// A computer updated from Sürüm 13: the registry key / value is not there.
    fn from_v13() -> Self {
        let missing = Err(std::io::Error::from(std::io::ErrorKind::NotFound));
        Self {
            stored: seq_or_missing(missing),
            pending_seq: 0,
        }
    }
}

impl ApplySteps for Computer {
    type Snapshot = ();
    fn check_writable(&mut self) -> Result<(), String> {
        Ok(())
    }
    fn snapshot(&mut self) {}
    fn set_options(&mut self) -> Result<(), String> {
        Ok(())
    }
    fn restore_options(&mut self, _: ()) {}
    fn store_role(&mut self, _: SenseRole) -> Result<(), String> {
        Ok(())
    }
    fn store_seq(&mut self) -> Result<(), String> {
        let stored = self.stored.clone()?;
        may_store(stored, self.pending_seq).map_err(|e| format!("{e:?}"))?;
        self.stored = Ok(self.pending_seq);
        Ok(())
    }
}

#[test]
fn a_computer_updated_from_v13_has_no_envelope_and_a_host_refuses() {
    let computer = Computer::from_v13();
    // No registry value is "fresh", never an error and never "approved".
    assert_eq!(computer.stored, Ok(0));
    for (role, name) in [(HOST, "host"), (BOTH, "both")] {
        assert_eq!(
            host_admits(&role, &computer.stored, Ok(())),
            Err(Refusal::Policy("no_envelope"))
        );
        // Even a Controller without proof does not change the answer: the envelope comes first.
        assert_eq!(
            host_admits(&role, &computer.stored, Err("actor_missing")),
            Err(Refusal::Policy("no_envelope"))
        );
        // The screen says "Panel onayı bekleniyor" (reason), the app is not "locked".
        assert_eq!(
            unconfigured_state(&role, &computer.stored, Ok(())),
            json!({ "unconfigured": false, "reason": "no_envelope", "role": name })
        );
    }
    // The refusal reaches the Controller as the contract text and the panel's audit event.
    let refusal = host_admits(&HOST, &computer.stored, Ok(())).unwrap_err();
    assert_eq!(
        refusal.login_error(),
        r#"sense_refused {"neden":"no_envelope"}"#
    );
    assert_eq!(
        refusal.audit_event(),
        json!({"ev": "sec/conn_refused_policy", "reason": "no_envelope"})
    );
}

#[test]
fn an_unreadable_seq_is_not_the_same_as_no_envelope_and_never_admits() {
    let denied = seq_or_missing(Err(std::io::Error::from(
        std::io::ErrorKind::PermissionDenied,
    )));
    assert!(denied.is_err());
    assert_eq!(
        host_admits(&HOST, &denied, Ok(())),
        Err(Refusal::Policy("envelope_unreadable"))
    );
}

#[test]
fn one_valid_envelope_opens_a_host_and_clears_the_waiting_state() {
    let (sk, trusted) = trusted_signer();
    let keys = vec![trusted.clone()];
    for role in [HOST, BOTH] {
        let mut computer = Computer::from_v13();
        assert_eq!(
            unconfigured_state(&role, &computer.stored, Ok(()))["reason"],
            "no_envelope"
        );

        // The panel's first envelope, seq 1, over the full option set.
        let item = signed_default_envelope(&sk, &trusted.k, 1);
        let verified = check(&item, &keys, &expect(computer.stored.clone().unwrap()), true)
            .expect("a first envelope over the full set verifies against the stored 0");
        assert_eq!(verified.seq, 1);
        computer.pending_seq = verified.seq;
        assert_eq!(
            apply_steps(&mut computer, Some(SenseRole::Host), None),
            Ok(())
        );
        assert_eq!(computer.stored, Ok(1));

        // Now the waiting state is gone and a proven Controller is admitted.
        let state = unconfigured_state(&role, &computer.stored, Ok(()));
        assert_eq!(state["reason"], "");
        assert_eq!(state["unconfigured"], false);
        assert_eq!(host_admits(&role, &computer.stored, Ok(())), Ok(()));
        // Still no Controller without proof (K-1): the envelope opens the door, not the actor gate.
        assert_eq!(
            host_admits(&role, &computer.stored, Err("actor_missing")),
            Err(Refusal::Policy("actor_missing"))
        );
        // The same envelope again is a replay: the counter never goes back.
        assert_eq!(
            check(&item, &keys, &expect(1), true).unwrap_err().reason,
            Reason::Replayed
        );
        assert_eq!(
            may_store(1, 1),
            Err(StoreError::NotIncreasing { stored: 1, seq: 1 })
        );
    }
}

#[test]
fn a_foreign_key_envelope_does_not_open_the_host() {
    let (sk, trusted) = trusted_signer();
    let (_, stranger) = trusted_signer();
    let item = signed_default_envelope(&sk, &trusted.k, 1);
    // Verified against a key that is not the panel's: rejected, seq stays 0, the Host stays closed.
    assert_eq!(
        check(&item, &[stranger], &expect(0), true)
            .unwrap_err()
            .reason,
        Reason::UnknownKey
    );
    assert_eq!(
        host_admits(&HOST, &Computer::from_v13().stored, Ok(())),
        Err(Refusal::Policy("no_envelope"))
    );
}

#[test]
fn a_controller_only_computer_is_never_held_by_a_missing_envelope() {
    let computer = Computer::from_v13();
    // The Controller never reads or needs a seq: the missing envelope does not show as a wait.
    assert_eq!(
        unconfigured_state(&CTRL, &computer.stored, Ok(())),
        json!({"unconfigured": false, "reason": "", "role": "controller"})
    );
    // Even a seq that could not be read does not hold a Controller.
    assert_eq!(
        unconfigured_state(&CTRL, &Err("denied".to_owned()), Ok(()))["reason"],
        ""
    );
    // It starts sessions with a signed-in person's grants alone.
    let connect = vec!["connect".to_owned()];
    assert_eq!(controller_admits(&CTRL, "ok", &connect), Ok(()));
    // Its only waits are its own (signed out), never `no_envelope`.
    assert_eq!(
        unconfigured_state(&CTRL, &computer.stored, Err("signed_out"))["reason"],
        "signed_out"
    );
    // A Controller does not take incoming connections, with or without an envelope.
    assert_eq!(
        host_admits(&CTRL, &computer.stored, Ok(())),
        Err(Refusal::Policy("not_host"))
    );
    assert_eq!(
        host_admits(&CTRL, &Ok(9), Ok(())),
        Err(Refusal::Policy("not_host"))
    );
}
