//! Sense Remote (Sürüm 13, karar #181): the signed rollback order, the panel's "go back to this
//! older version on this computer". Pure: keys, clock, the held release, the seen list and the
//! held order id come from the caller.
//!
//! It is a separate order kind next to the update order (`order.rs`), never a relaxed update
//! order: own domain prefix (`ROLLBACK_ORDER_SIGNING_PREFIX`; an update order's signature is no
//! rollback signature and the other way round), own schema (`typ: "rollback_order"`, `from`,
//! `rbk_` ids), shorter life (`ROLLBACK_TTL_S`), a floor nothing goes below (`ROLLBACK_FLOOR`)
//! and a single use (`oid` in the persistent seen list, `rollback_seen.rs`). The update order,
//! `upgrade_local`, `manual.rs` and the engine's step 12 keep refusing every downgrade.
//!
//! Transport: the heartbeat answer's `sense_update_order` (`{k,p,s}`) carries it, and
//! `sense_release` carries the target's freshly signed notice (it passes `manifest::verify`,
//! steps 0–11, including the build statement signed with the build key: the panel key alone
//! can not make a computer install anything). The receiver peeks at `typ` without trusting it
//! (`is_rollback_order`) and then verifies fully with the prefix of that kind.
//!
//! Order of the checks (contract `2026-11-28_s13-geri-donus.md` §2; reason names as
//! `error_detail`): steps 1–5 of `manifest` with this prefix and the panel keys (`malformed`,
//! `unknown_key`, `bad_signature`, `bad_payload`: JCS + schema, `iat ≤ exp ≤ iat +
//! ROLLBACK_TTL_S`) → `iss` (`wrong_issuer`) → `did` / `duuid` (`wrong_device`) → time
//! (`not_yet_valid` / `expired`) → a valid notice for exactly `version` is held
//! (`version_mismatch`) → its `platform` and `sha256` (`release_mismatch`) → `from` is the
//! installed version (`from_mismatch`) → `version < installed` (`not_older`) → `version ≥
//! ROLLBACK_FLOOR` (`below_floor`) → `oid` not seen before, unless it is the order this
//! computer is already working on (`replayed`).

use super::{
    manifest::{
        check_time, is_platform, is_sha256_hex, is_unix_seconds, is_version, open_signed,
        within_ttl, Reason, Release, CLOCK_SKEW_S, MAX_SIGNED_P_CHARS,
    },
    order::{Order, Window},
    rollback_seen::SeenList,
    JobKind,
};
use crate::sense::envelope_keys::TrustedKey;
use hbb_common::base64::{engine::general_purpose::URL_SAFE_NO_PAD, Engine as _};
use serde_derive::Deserialize;
use serde_json::Value;

/// Domain separation: signed data = prefix (ASCII) ‖ payload bytes.
pub const ROLLBACK_ORDER_SIGNING_PREFIX: &[u8] = b"sense-remote/rollback-order/v1\n";
/// `exp = iat + 24 hours` at most ("Bağlantı yokken" fits; shorter than an update order).
pub const ROLLBACK_TTL_S: i64 = 86_400;
/// No order goes below this version (karar #182). The panel has the same constant.
/// Güvenlik düzeltmesi içeren her sürümde yükselt (YAYIN_ADIMLARI); panelde de aynı anda.
/// Sürüm 14: 14 (Sürüm 13 taşıyor #190 açığını; bir v14 makine v13'e imzalı geri dönüş emri
/// bile olsa inmez; İnşa planı §7.3, inceleme Y-1).
pub const ROLLBACK_FLOOR: u32 = 14;
/// `typ` of the payload.
pub const TYP: &str = "rollback_order";

/// Whether `job_version` may be installed over `mine` for this kind of job: an update only
/// upwards (as before), a rollback only downwards and never below the floor. Used by the
/// platform side right before anything changes (`apply_win`, `apply_mac`).
pub fn install_allowed(kind: JobKind, job_version: u32, mine: u32) -> bool {
    match kind {
        JobKind::Update => job_version > mine,
        JobKind::Rollback => target_ok(job_version, mine),
    }
}

/// A rollback target for this installed version: older, and not below the floor.
pub fn target_ok(version: u32, installed: u32) -> bool {
    version < installed && version >= ROLLBACK_FLOOR
}

/// Routing only, nothing is trusted: does this `{k,p,s}` claim to be a rollback order? Its
/// payload is decoded without checking the signature, just to pick the prefix that is then
/// checked in full. Anything odd is "no" (the update order path then refuses it).
pub fn is_rollback_order(order: &Value) -> bool {
    let Some(p) = order.get("p").and_then(Value::as_str) else {
        return false;
    };
    if p.is_empty() || p.len() > MAX_SIGNED_P_CHARS {
        return false;
    }
    let Ok(bytes) = URL_SAFE_NO_PAD.decode(p) else {
        return false;
    };
    serde_json::from_slice::<Value>(&bytes)
        .ok()
        .and_then(|value| value.get("typ").and_then(Value::as_str).map(|t| t == TYP))
        .unwrap_or(false)
}

/// `RollbackOrderId`: `rbk_` + 22 base64url characters (128 random bits).
pub fn is_rollback_id(value: &str) -> bool {
    match value.strip_prefix("rbk_") {
        Some(rest) => {
            rest.len() == 22
                && rest
                    .bytes()
                    .all(|b| b.is_ascii_alphanumeric() || b == b'_' || b == b'-')
        }
        None => false,
    }
}

/// What this computer expects; all supplied by the caller.
#[derive(Debug, Clone, Copy)]
pub struct Expect<'a> {
    /// Panel host, `envelope::expected_issuer()`.
    pub iss: &'a str,
    /// Own RustDesk ID.
    pub did: &'a str,
    /// Own uuid, in the form the heartbeat sends.
    pub duuid: &'a str,
    /// Local clock, Unix seconds.
    pub now_s: i64,
    /// The notice of the same answer that passed `manifest::verify` (steps 0–11), whatever its
    /// version; `None` when there was none or it was refused.
    pub release: Option<&'a Release>,
    /// Installed Sense version.
    pub installed: u32,
    /// Rollback order ids already accepted on this computer.
    pub seen: &'a SeenList,
    /// The rollback order the engine is working on right now (the panel sends it again with
    /// every answer until the job ends); it is not a replay.
    pub held_oid: Option<&'a str>,
}

/// A verified rollback order, in the engine's `Order` form (`kind == Rollback`).
pub fn verify(order: &Value, panel_keys: &[TrustedKey], expect: &Expect) -> Result<Order, Reason> {
    let (k, value) = open_signed(order, panel_keys, ROLLBACK_ORDER_SIGNING_PREFIX)?;
    let w: RollbackWire = serde_json::from_value(value)
        .ok()
        .filter(RollbackWire::is_valid)
        .ok_or(Reason::BadPayload)?;
    if w.iss != expect.iss {
        return Err(Reason::WrongIssuer);
    }
    if w.did != expect.did || w.duuid != expect.duuid {
        return Err(Reason::WrongDevice);
    }
    check_time(w.iat, w.exp, expect.now_s)?;
    let version = w.version as u32; // 1..=MAX_VERSION, checked by the schema
    let from = w.from as u32;
    let held = expect
        .release
        .filter(|release| expect.now_s <= release.exp + CLOCK_SKEW_S);
    let Some(held) = held.filter(|release| release.version == version) else {
        return Err(Reason::VersionMismatch);
    };
    if w.platform != held.platform || w.sha256 != held.sha256 {
        return Err(Reason::ReleaseMismatch);
    }
    if from != expect.installed {
        return Err(Reason::FromMismatch);
    }
    if version >= expect.installed {
        return Err(Reason::NotOlder);
    }
    if version < ROLLBACK_FLOOR {
        return Err(Reason::BelowFloor);
    }
    if expect.held_oid != Some(w.oid.as_str()) && expect.seen.contains(&w.oid, expect.now_s) {
        return Err(Reason::Replayed);
    }
    let window = match w.window.as_str() {
        "now" => Window::Now,
        "idle" => Window::Idle,
        _ => return Err(Reason::BadPayload),
    };
    Ok(Order {
        k,
        oid: w.oid,
        version,
        platform: w.platform,
        sha256: w.sha256,
        window,
        iat: w.iat,
        exp: w.exp,
        kind: JobKind::Rollback,
    })
}

/// `RollbackOrderPayload`, every limit written out; no unknown field.
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct RollbackWire {
    v: i64,
    typ: String,
    iss: String,
    did: String,
    duuid: String,
    oid: String,
    from: i64,
    version: i64,
    platform: String,
    sha256: String,
    window: String,
    iat: i64,
    exp: i64,
}

impl RollbackWire {
    fn is_valid(&self) -> bool {
        self.v == 1
            && self.typ == TYP
            && !self.iss.is_empty()
            && !self.did.is_empty()
            && !self.duuid.is_empty()
            && is_rollback_id(&self.oid)
            && is_version(self.from)
            && is_version(self.version)
            && is_platform(&self.platform)
            && is_sha256_hex(&self.sha256)
            && (self.window == "now" || self.window == "idle")
            && is_unix_seconds(self.iat)
            && is_unix_seconds(self.exp)
            && within_ttl(self.iat, self.exp, ROLLBACK_TTL_S)
    }
}

#[cfg(test)]
#[path = "rollback/vector.rs"]
mod vector;

#[cfg(test)]
mod tests {
    use super::*;
    use crate::sense::update::order::UPDATE_ORDER_SIGNING_PREFIX;

    // Same numbers as the panel's `release.ts`.
    #[test]
    fn constants_match_the_contract() {
        assert_eq!(ROLLBACK_ORDER_SIGNING_PREFIX, b"sense-remote/rollback-order/v1\n");
        assert_eq!(ROLLBACK_TTL_S, 86_400);
        assert_eq!(ROLLBACK_FLOOR, 14);
        assert!(ROLLBACK_TTL_S < crate::sense::update::order::ORDER_TTL_S);
    }

    #[test]
    fn prefixes_stay_apart() {
        let all = [
            crate::sense::envelope::SIGNING_PREFIX,
            super::super::manifest::RELEASE_SIGNING_PREFIX,
            super::super::manifest::BUILD_SIGNING_PREFIX,
            UPDATE_ORDER_SIGNING_PREFIX,
            ROLLBACK_ORDER_SIGNING_PREFIX,
        ];
        for (i, a) in all.iter().enumerate() {
            for b in &all[i + 1..] {
                assert!(!a.starts_with(b) && !b.starts_with(a));
            }
        }
    }

    #[test]
    fn rollback_ids() {
        assert!(is_rollback_id("rbk_VGVzdFJvbGxiYWNrMDAwMQ"));
        assert!(is_rollback_id(&format!("rbk_{}", "A-_z".repeat(5) + "ab")));
        for bad in [
            "",
            "rbk_",
            "rbk_VGVzdFJvbGxiYWNrMDAwM",
            "rbk_VGVzdFJvbGxiYWNrMDAwMQx",
            "RBK_VGVzdFJvbGxiYWNrMDAwMQ",
            "upd_VGVzdFJvbGxiYWNrMDAwMQ",
            "rbk_VGVzdFJvbGxiYWNrMDAw!Q",
        ] {
            assert!(!is_rollback_id(bad), "{bad}");
        }
        // An update order id is never a rollback id and the other way round.
        assert!(!crate::sense::update::order::is_order_id("rbk_VGVzdFJvbGxiYWNrMDAwMQ"));
    }

    #[test]
    fn install_rule_per_kind() {
        // Update: only upwards, as before.
        assert!(install_allowed(JobKind::Update, 15, 14));
        assert!(!install_allowed(JobKind::Update, 14, 14));
        assert!(!install_allowed(JobKind::Update, 13, 14));
        // Rollback: only downwards, never below the floor (14: v13 carries #190, Y-1).
        assert!(install_allowed(JobKind::Rollback, 14, 15));
        assert!(install_allowed(JobKind::Rollback, 14, 20));
        assert!(!install_allowed(JobKind::Rollback, 15, 15));
        assert!(!install_allowed(JobKind::Rollback, 16, 15));
        assert!(!install_allowed(JobKind::Rollback, 12, 15));
        assert!(!install_allowed(JobKind::Rollback, ROLLBACK_FLOOR - 1, ROLLBACK_FLOOR));
    }

    // Sürüm 14 (Y-1): a v14 machine never takes a rollback to v13, whoever signed the order.
    #[test]
    fn rollback_to_13_is_refused_from_14_on() {
        assert_eq!(ROLLBACK_FLOOR, 14);
        for installed in [14, 15, 20] {
            assert!(!target_ok(13, installed), "13 over {installed}");
            assert!(!install_allowed(JobKind::Rollback, 13, installed), "13 over {installed}");
        }
        // The floor itself is a valid target for a newer machine, nothing else changed.
        assert!(target_ok(14, 15));
        assert!(!target_ok(14, 14));
    }

    #[test]
    fn typ_peek_trusts_nothing_and_never_panics() {
        let wrap = |payload: &str| {
            serde_json::json!({ "k": "0011223344556677", "p": URL_SAFE_NO_PAD.encode(payload), "s": "x" })
        };
        assert!(is_rollback_order(&wrap(r#"{"typ":"rollback_order"}"#)));
        assert!(!is_rollback_order(&wrap(r#"{"typ":"update_order"}"#)));
        assert!(!is_rollback_order(&wrap(r#"{"typ":1}"#)));
        assert!(!is_rollback_order(&wrap("not json")));
        assert!(!is_rollback_order(&serde_json::json!({ "p": "%%%" })));
        assert!(!is_rollback_order(&serde_json::json!({ "p": "" })));
        assert!(!is_rollback_order(&serde_json::json!("x")));
        assert!(!is_rollback_order(&serde_json::json!({ "p": "A".repeat(MAX_SIGNED_P_CHARS + 1) })));
    }
}
