//! Sense Remote (Sürüm 14, GUV-Ç; YH v3 G1 G2 G4 G5 K8 H8, #190 #193, K-1): the gates that keep
//! this app closed unless a Sense employee set it up and the panel approved it.
//!
//! One source for the role: `sense::installed_role_state()`. Its three answers mean:
//! - `Ok(Some(role))`: installed by the Sense wizard with this role;
//! - `Ok(None)`: not installed (no registry key / no state file). The app is closed: no Host, no
//!   Controller, no server in this process; the window shows the setup wizard (Windows) or the
//!   "kurulmamış" screen;
//! - `Err(_)`: a role is there but can not be read or is not valid. Closed too (fail-closed),
//!   never "stock RustDesk".
//!
//! Host (incoming): a connection is taken only when the role takes incoming connections, a
//! signed panel envelope was applied on this computer (envelope seq > 0: the panel sends
//! envelopes only to computers it approved, so "envelope applied" = "approved"), and the
//! Controller proved who it is with its panel-signed grants (`actor`, K-1 "Tamamen kaldır": no
//! Controller without a Sense sign-in). A refusal goes out before the password check and before
//! the connection manager starts, so nothing shows on the Host screen (#193).
//!
//! Controller (outgoing): a session starts only with a Controller role and a valid grants
//! envelope that carries `connect` (signed-in Sense employee).
//!
//! Everything that decides is pure and tested here; the RustDesk files only call it.

use super::SenseRole;
#[cfg(not(target_os = "ios"))]
use crate::server::AuthConnType;
use base::config::keys;
use serde_json::{json, Value};
use std::{sync::Mutex, time::Duration};

/// `sense::installed_role_state()`.
pub type RoleState = Result<Option<SenseRole>, String>;

/// Login error the Host sends when a policy refuses: `sense_refused {"neden":"<code>"}`. Sent
/// before the password check, so it carries only the code (no name, id or address).
pub const REFUSED: &str = "sense_refused";

/// Why the Host refused an incoming connection.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Refusal {
    /// The install itself is not usable (`sec/unconfigured`): `no_role` | `role_unreadable`.
    Unconfigured(&'static str),
    /// A rule said no (`sec/conn_refused_policy`): `not_host` | `no_envelope` |
    /// `envelope_unreadable` | `actor_missing` | `actor_invalid` | `actor_no_connect`.
    Policy(&'static str),
}

impl Refusal {
    pub fn neden(self) -> &'static str {
        match self {
            Refusal::Unconfigured(code) | Refusal::Policy(code) => code,
        }
    }

    /// The login error text (`REFUSED` + the code as JSON).
    pub fn login_error(self) -> String {
        format!("{REFUSED} {}", json!({ "neden": self.neden() }))
    }

    /// The panel's `AuditConnEvent` for this refusal (`packages/shared` `audit-conn.ts`).
    pub fn audit_event(self) -> Value {
        match self {
            Refusal::Unconfigured(_) => json!({ "ev": "sec/unconfigured" }),
            Refusal::Policy(code) => json!({ "ev": "sec/conn_refused_policy", "reason": code }),
        }
    }
}

/// Sense Remote (K-1): the Host takes only Controllers that proved who they are. One switch so
/// the rollout can be held without touching the checks: every computer of Sürüm 14 sends the
/// proof, a Sürüm 13 Controller does not and is refused by a Sürüm 14 Host.
pub const ACTOR_REQUIRED: bool = true;

/// The role of a usable install; `None` for "not installed" and "can not be read" alike.
pub fn configured_role(role: &RoleState) -> Option<SenseRole> {
    match role {
        Ok(Some(role)) => Some(*role),
        _ => None,
    }
}

fn role_refusal(role: &RoleState) -> Option<Refusal> {
    match role {
        Err(_) => Some(Refusal::Unconfigured("role_unreadable")),
        Ok(None) => Some(Refusal::Unconfigured("no_role")),
        Ok(Some(SenseRole::Controller)) => Some(Refusal::Policy("not_host")),
        Ok(Some(_)) => None,
    }
}

/// Host gate for one incoming login (pure). `last_seq` = `envelope_seq::read_last_seq()`;
/// `actor` = the Controller's proof as `actor::verify_proof` judged it (`Err` = its code).
pub fn host_admits(
    role: &RoleState,
    last_seq: &Result<u64, String>,
    actor: Result<(), &'static str>,
) -> Result<(), Refusal> {
    if let Some(refusal) = role_refusal(role) {
        return Err(refusal);
    }
    match last_seq {
        Err(_) => return Err(Refusal::Policy("envelope_unreadable")),
        Ok(0) => return Err(Refusal::Policy("no_envelope")),
        Ok(_) => {}
    }
    if ACTOR_REQUIRED {
        actor.map_err(Refusal::Policy)?;
    }
    Ok(())
}

/// A server inside a UI process (no `--server` / service answering) runs only on an installed
/// computer (#190 B3, B5: portable copy, renamed file, Mac app opened from the disk image).
pub fn in_process_server_allowed(role: &RoleState) -> bool {
    configured_role(role).is_some()
}

/// Windows: an app window opened without arguments shows the setup wizard when nothing is
/// installed, whatever the file is called (`setup.exe`, the `%LOCALAPPDATA%` copy, a pinned
/// icon; K8, K208). A role that can not be read opens the locked screen instead.
pub fn opens_setup_wizard(role: &RoleState) -> bool {
    matches!(role, Ok(None))
}

/// `--silent-install` keeps the installed role and has no sign-in: only an installed computer
/// may run it (a reinstall in place), never a fresh one (#190 B1, K199).
pub fn silent_install_allowed(role: &RoleState) -> bool {
    configured_role(role).is_some()
}

/// Controller gate (pure). `grants_state` / `perms` = `main_sense_grants` (`grants::answer`).
pub fn controller_admits(
    role: &RoleState,
    grants_state: &str,
    perms: &[String],
) -> Result<(), &'static str> {
    match role {
        Err(_) => return Err("role_unreadable"),
        Ok(None) => return Err("no_role"),
        Ok(Some(SenseRole::Host)) => return Err("not_controller"),
        Ok(Some(_)) => {}
    }
    match grants_state {
        "ok" => {}
        "missing" => return Err("signed_out"),
        "expired" => return Err("grants_expired"),
        _ => return Err("grants_invalid"),
    }
    if !perms.iter().any(|p| p == "connect") {
        return Err("no_permission");
    }
    Ok(())
}

/// `controller_admits` for this computer now (role read, grants checked again).
pub fn controller_admits_now() -> Result<(), &'static str> {
    let role = super::installed_role_state();
    // A Host never needs the grants (and reading them starts the poller): answer first.
    controller_admits(&role, "", &[]).or_else(|code| match code {
        "signed_out" | "grants_invalid" => {
            let grants: Value =
                serde_json::from_str(&super::grants::ffi_grants()).unwrap_or(Value::Null);
            let state = grants.get("state").and_then(Value::as_str).unwrap_or("");
            let perms: Vec<String> = grants
                .get("perms")
                .and_then(Value::as_array)
                .map(|a| a.iter().filter_map(|p| p.as_str().map(str::to_owned)).collect())
                .unwrap_or_default();
            controller_admits(&role, state, &perms)
        }
        other => Err(other),
    })
}

/// #193: the connection manager (Host card, tray icon) starts before authorization only when a
/// person at the Host may have to click "Kabul et" (approve mode `click` or `both`). With
/// password-only approval it starts after the password was accepted, so a wrong-password try
/// from someone who knows the ID shows nothing on the Host screen.
pub fn cm_before_auth(password_only: bool) -> bool {
    !password_only
}

/// #193: the first-start GPU encoder probe (`--check-hwcodec-config`, up to 30 s) runs at start
/// on a computer someone works at, and on a Host only with its first accepted connection (the
/// result is kept, so it runs once per computer).
pub fn hwcodec_check_at_start(role: Option<SenseRole>) -> bool {
    role != Some(SenseRole::Host)
}

/// #193: operating system notifications (toast + sound) after an update or a silent install.
/// Never: a Host is often a museum screen (decision V2).
pub const OS_NOTIFICATIONS: bool = false;

// ------------------------------------------------------------------ curtain watchdog (#193)

/// How often the watchdog looks.
pub const ORPHAN_TICK: Duration = Duration::from_secs(5);
/// Looks in a row without the owning connection before the curtain is lifted (15 s).
pub const ORPHAN_TICKS: u32 = 3;

/// Lifts a privacy mode (maintenance curtain) whose connection is gone, e.g. after a crash of the
/// connection task. Normally the connection lifts it itself when it closes.
#[derive(Debug, Default)]
pub struct OrphanWatch {
    owner: Option<i32>,
    misses: u32,
}

impl OrphanWatch {
    /// One look: `owner` = connection id that holds privacy mode (`None` / 0 = off), `alive` =
    /// ids of the authorized connections. True when the curtain must be lifted now.
    pub fn tick(&mut self, owner: Option<i32>, alive: &[i32]) -> bool {
        let owner = owner.filter(|id| *id != 0);
        if owner != self.owner {
            self.owner = owner;
            self.misses = 0;
        }
        match owner {
            Some(id) if !alive.contains(&id) => {
                self.misses += 1;
                if self.misses >= ORPHAN_TICKS {
                    self.misses = 0;
                    return true;
                }
                false
            }
            _ => {
                self.misses = 0;
                false
            }
        }
    }
}

// ------------------------------------------------------------------ permissions during a session

/// Sense Remote (Sürüm 21): the Host settings (from the panel's envelope) that a running remote
/// session follows, with the name the Host card uses for each.
pub const LIVE_PERMISSIONS: [(&str, &str); 8] = [
    ("keyboard", keys::OPTION_ENABLE_KEYBOARD),
    ("clipboard", keys::OPTION_ENABLE_CLIPBOARD),
    ("audio", keys::OPTION_ENABLE_AUDIO),
    ("file", keys::OPTION_ENABLE_FILE_TRANSFER),
    ("restart", keys::OPTION_ENABLE_REMOTE_RESTART),
    ("recording", keys::OPTION_ENABLE_RECORD_SESSION),
    ("block_input", keys::OPTION_ENABLE_BLOCK_INPUT),
    ("privacy_mode", keys::OPTION_ENABLE_PRIVACY_MODE),
];

/// Which permissions were taken away while the connection is open. Only taking away is live: a
/// permission given (back) starts with the next connection, or with the Host card's switch.
#[derive(Debug, Default)]
pub struct LivePermissions {
    allowed: [bool; LIVE_PERMISSIONS.len()],
    revoked: [bool; LIVE_PERMISSIONS.len()],
}

impl LivePermissions {
    /// At the login; `allowed` = the connection's permission for a setting key.
    pub fn at_login(allowed: impl Fn(&str) -> bool) -> Self {
        Self {
            allowed: LIVE_PERMISSIONS.map(|(_, key)| allowed(key)),
            revoked: Default::default(),
        }
    }

    /// One look: the names of the permissions taken away since the last look.
    pub fn tick(&mut self, allowed: impl Fn(&str) -> bool) -> Vec<&'static str> {
        let mut gone = Vec::new();
        for (i, (name, key)) in LIVE_PERMISSIONS.iter().enumerate() {
            let now = allowed(key);
            if now {
                self.revoked[i] = false;
            } else if self.allowed[i] {
                self.revoked[i] = true;
                gone.push(*name);
            }
            self.allowed[i] = now;
        }
        gone
    }

    /// Taken away during this connection and not given back: the Host card can not switch it on.
    pub fn is_revoked(&self, name: &str) -> bool {
        LIVE_PERMISSIONS
            .iter()
            .position(|(n, _)| *n == name)
            .map_or(false, |i| self.revoked[i])
    }
}

/// Sense Remote (Sürüm 22): why an open connection ends when the panel changed the person's access:
/// the same text a new login with that proof gets (`Refusal::Policy("actor_invalid")`), or
/// (`"actor_no_connect"`) one by a person who may no longer reach this computer.
pub fn person_revoked(ended: super::person_floor::Ended) -> &'static str {
    match ended {
        super::person_floor::Ended::Outdated => r#"sense_refused {"neden":"actor_invalid"}"#,
        super::person_floor::Ended::Blocked => r#"sense_refused {"neden":"actor_no_connect"}"#,
    }
}

/// The first RustDesk version whose Controller shows `REFUSED` as a card in an open session
/// (Sürüm 22; Sürüm 21 is 1.5.3).
const REFUSED_IN_SESSION: &str = "1.5.5";

/// Sense Remote (Sürüm 22): the close reason as this Controller can show it. An older one would
/// put the raw `REFUSED` text in a box and connect again by itself; "Connection not allowed" it
/// translates and does not retry. Only the text differs, the connection ends either way.
pub fn close_text<'a>(reason: &'a str, controller_version: &str) -> &'a str {
    use hbb_common::get_version_number;
    if reason.starts_with(REFUSED)
        && get_version_number(controller_version) < get_version_number(REFUSED_IN_SESSION)
    {
        "Connection not allowed"
    } else {
        reason
    }
}

/// Controller: the Host refused this person's proof as outdated (login error or close reason).
pub fn proof_outdated(text: &str) -> bool {
    text.strip_prefix(REFUSED)
        .and_then(|tail| serde_json::from_str::<Value>(tail.trim()).ok())
        .is_some_and(|v| v["neden"] == "actor_invalid")
}

/// A connection that is nothing but one permission (files, terminal, tunnel) ends when that is
/// taken away; the reason is the text a new login would get. The camera has its own check
/// (`video_call::view_cam::view_camera_must_end`).
#[cfg(not(target_os = "ios"))]
pub fn scope_revoked(
    conn_type: Option<AuthConnType>,
    allowed: impl Fn(&str) -> bool,
) -> Option<&'static str> {
    let (key, reason) = match conn_type? {
        AuthConnType::FileTransfer => (
            keys::OPTION_ENABLE_FILE_TRANSFER,
            "No permission of file transfer",
        ),
        AuthConnType::Terminal => (keys::OPTION_ENABLE_TERMINAL, "No permission of terminal"),
        AuthConnType::PortForward => (keys::OPTION_ENABLE_TUNNEL, "No permission of IP tunneling"),
        AuthConnType::Remote | AuthConnType::ViewCamera => return None,
    };
    (!allowed(key)).then_some(reason)
}

/// What to do with the Controller's "lock the local mouse and keyboard" switch.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum BlockInput {
    On,
    Off,
    Refuse,
}

/// Sense Remote (Sürüm 21): locking needs the permission; undoing a lock this connection set
/// never does, so nobody at the Host stays locked out after a permission is switched off.
pub fn block_input_change(on: bool, permitted: bool, locked_by_this: bool) -> BlockInput {
    match (on, permitted) {
        (true, true) => BlockInput::On,
        (false, true) => BlockInput::Off,
        (false, false) if locked_by_this => BlockInput::Off,
        _ => BlockInput::Refuse,
    }
}

/// Sense Remote (Sürüm 21): while the maintenance curtain is on, nobody else gets in. The one
/// exception is the connection that put it up, coming back after its link was lost: the same
/// session (`same_session`: Controller id, name and session id; `session_id` 0 is not one) and
/// the same person as the panel signed it. The password / recent session check still follows.
pub fn returns_behind_curtain(
    same_session: bool,
    session_id: u64,
    owner_email: &str,
    email: &str,
) -> bool {
    same_session && session_id != 0 && !email.is_empty() && owner_email == email
}

// ------------------------------------------------------------------ refusal records

/// At most this many refusals a minute go to the panel's audit log (the local event record has
/// its own limit). Someone who knows the ID can not fill the panel's log.
pub const REFUSAL_AUDITS_PER_MIN: u32 = 6;

/// One more record in the minute `now_s / 60` of `window` (`(minute, count)`); false over `max`.
pub fn throttle(window: &mut (i64, u32), now_s: i64, max: u32) -> bool {
    let minute = now_s.div_euclid(60);
    if window.0 != minute {
        *window = (minute, 0);
    }
    window.1 += 1;
    window.1 <= max
}

/// `throttle` for the refusal audit records of this process.
pub fn refusal_audit_allowed() -> bool {
    static WINDOW: Mutex<(i64, u32)> = Mutex::new((i64::MIN, 0));
    let now_s = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map_or(0, |d| d.as_secs() as i64);
    throttle(
        &mut WINDOW.lock().unwrap_or_else(|e| e.into_inner()),
        now_s,
        REFUSAL_AUDITS_PER_MIN,
    )
}

/// Records a refusal in the local event record (`sec/*`, the panel sees it with the logs).
pub fn record(refusal: Refusal) {
    match refusal {
        Refusal::Unconfigured(code) => super::diag::kinds::sec_unconfigured(code),
        Refusal::Policy(code) => super::diag::kinds::sec_conn_refused_policy(code),
    }
}

// ------------------------------------------------------------------ "kurulmamış" screen (K8)

/// `main_sense_unconfigured_state` (pure): `{"unconfigured": bool, "reason": code, "role": ""
/// | "host" | "controller" | "both"}`.
/// - `unconfigured: true` → the locked screen (only "Kurulumu başlat"): `reason` = `no_role` |
///   `role_unreadable`.
/// - `unconfigured: false` with a `reason` → the app runs but waits: `no_envelope` (Host not
///   approved by the panel yet: "Panel onayı bekleniyor"), `envelope_unreadable`, or the
///   Controller code of `controller_admits` (`signed_out`, `grants_expired`, `no_permission` …).
/// - `reason: ""` → everything is in place.
pub fn unconfigured_state(
    role: &RoleState,
    last_seq: &Result<u64, String>,
    controller: Result<(), &str>,
) -> Value {
    let role_name = configured_role(role).map_or("", |r| r.as_str());
    let (unconfigured, reason) = match role {
        Err(_) => (true, "role_unreadable"),
        Ok(None) => (true, "no_role"),
        Ok(Some(r)) => {
            let host_wait = match (r, last_seq) {
                (SenseRole::Controller, _) => None,
                (_, Err(_)) => Some("envelope_unreadable"),
                (_, Ok(0)) => Some("no_envelope"),
                (_, Ok(_)) => None,
            };
            let controller_wait = match r {
                SenseRole::Host => None,
                _ => controller.err(),
            };
            (false, host_wait.or(controller_wait).unwrap_or(""))
        }
    };
    json!({ "unconfigured": unconfigured, "reason": reason, "role": role_name })
}

/// `unconfigured_state` for this computer now.
pub fn unconfigured_state_now() -> String {
    let role = super::installed_role_state();
    let last_seq = match configured_role(&role) {
        Some(SenseRole::Host) | Some(SenseRole::Both) => super::envelope_seq::read_last_seq(),
        _ => Ok(0),
    };
    let controller = match configured_role(&role) {
        Some(SenseRole::Controller) | Some(SenseRole::Both) => controller_admits_now(),
        _ => Ok(()),
    };
    if configured_role(&role).is_none() {
        super::diag::kinds::sec_unconfigured(if role.is_err() {
            "role_unreadable"
        } else {
            "no_role"
        });
    }
    unconfigured_state(&role, &last_seq, controller).to_string()
}

#[cfg(test)]
mod tests {
    use super::*;

    const HOST: RoleState = Ok(Some(SenseRole::Host));
    const CTRL: RoleState = Ok(Some(SenseRole::Controller));
    const BOTH: RoleState = Ok(Some(SenseRole::Both));
    const NONE: RoleState = Ok(None);

    fn broken() -> RoleState {
        Err("unknown installed role".to_owned())
    }

    fn perms(list: &[&str]) -> Vec<String> {
        list.iter().map(|p| (*p).to_owned()).collect()
    }

    #[test]
    fn host_without_a_role_refuses_every_connection() {
        // #190 G1: not installed and unreadable are both closed (fail-closed).
        assert_eq!(
            host_admits(&NONE, &Ok(7), Ok(())),
            Err(Refusal::Unconfigured("no_role"))
        );
        assert_eq!(
            host_admits(&broken(), &Ok(7), Ok(())),
            Err(Refusal::Unconfigured("role_unreadable"))
        );
        assert_eq!(
            host_admits(&CTRL, &Ok(7), Ok(())),
            Err(Refusal::Policy("not_host"))
        );
    }

    #[test]
    fn host_without_an_envelope_refuses() {
        // G2: no envelope applied = not approved by the panel (B7).
        for role in [HOST, BOTH] {
            assert_eq!(
                host_admits(&role, &Ok(0), Ok(())),
                Err(Refusal::Policy("no_envelope"))
            );
            assert_eq!(
                host_admits(&role, &Err("denied".to_owned()), Ok(())),
                Err(Refusal::Policy("envelope_unreadable"))
            );
        }
    }

    #[test]
    fn host_refuses_a_controller_without_proof() {
        // K-1 / G4: no Controller without a Sense sign-in.
        assert!(ACTOR_REQUIRED);
        for code in ["actor_missing", "actor_invalid", "actor_no_connect"] {
            assert_eq!(
                host_admits(&HOST, &Ok(3), Err(code)),
                Err(Refusal::Policy(code))
            );
        }
        assert_eq!(host_admits(&HOST, &Ok(3), Ok(())), Ok(()));
        assert_eq!(host_admits(&BOTH, &Ok(1), Ok(())), Ok(()));
    }

    #[test]
    fn the_role_is_checked_before_the_envelope_and_the_actor() {
        assert_eq!(
            host_admits(&NONE, &Ok(0), Err("actor_missing")),
            Err(Refusal::Unconfigured("no_role"))
        );
        assert_eq!(
            host_admits(&HOST, &Ok(0), Err("actor_missing")),
            Err(Refusal::Policy("no_envelope"))
        );
    }

    #[test]
    fn refusal_texts_and_audit_events_match_the_contract() {
        let r = Refusal::Policy("no_envelope");
        assert_eq!(r.login_error(), r#"sense_refused {"neden":"no_envelope"}"#);
        assert_eq!(
            r.audit_event(),
            json!({"ev": "sec/conn_refused_policy", "reason": "no_envelope"})
        );
        assert_eq!(
            Refusal::Unconfigured("no_role").audit_event(),
            json!({"ev": "sec/unconfigured"})
        );
        // The panel's reason pattern: ^[a-z][a-z0-9_]{0,31}$.
        for code in [
            "not_host",
            "no_envelope",
            "envelope_unreadable",
            "actor_missing",
            "actor_invalid",
            "actor_no_connect",
        ] {
            assert!(code.len() <= 32 && code.bytes().all(|b| b.is_ascii_lowercase() || b == b'_'));
        }
    }

    #[test]
    fn no_server_and_no_silent_install_without_a_role() {
        // B1, B3, B5 (Mac wizard), K198, K199.
        for role in [NONE, broken()] {
            assert!(!in_process_server_allowed(&role));
            assert!(!silent_install_allowed(&role));
        }
        for role in [HOST, CTRL, BOTH] {
            assert!(in_process_server_allowed(&role));
            assert!(silent_install_allowed(&role));
        }
    }

    #[test]
    fn only_a_missing_role_opens_the_wizard() {
        assert!(opens_setup_wizard(&NONE));
        assert!(!opens_setup_wizard(&broken()));
        for role in [HOST, CTRL, BOTH] {
            assert!(!opens_setup_wizard(&role));
        }
    }

    #[test]
    fn controller_needs_a_role_and_a_signed_in_person_with_connect() {
        // K-1: "Hesap olmadan kimlikle bağlan", --connect, senseremote:// without a sign-in.
        let ok = perms(&["connect", "control"]);
        assert_eq!(controller_admits(&CTRL, "ok", &ok), Ok(()));
        assert_eq!(controller_admits(&BOTH, "ok", &ok), Ok(()));
        assert_eq!(controller_admits(&HOST, "ok", &ok), Err("not_controller"));
        assert_eq!(controller_admits(&NONE, "ok", &ok), Err("no_role"));
        assert_eq!(controller_admits(&broken(), "ok", &ok), Err("role_unreadable"));
        assert_eq!(controller_admits(&CTRL, "missing", &[]), Err("signed_out"));
        assert_eq!(controller_admits(&CTRL, "expired", &[]), Err("grants_expired"));
        assert_eq!(controller_admits(&CTRL, "invalid", &[]), Err("grants_invalid"));
        assert_eq!(controller_admits(&CTRL, "", &[]), Err("grants_invalid"));
        assert_eq!(
            controller_admits(&CTRL, "ok", &perms(&["control"])),
            Err("no_permission")
        );
    }

    #[test]
    fn cm_waits_for_the_password_when_nobody_has_to_click() {
        assert!(!cm_before_auth(true));
        assert!(cm_before_auth(false));
    }

    #[test]
    fn hwcodec_probe_waits_on_a_host() {
        assert!(!hwcodec_check_at_start(Some(SenseRole::Host)));
        assert!(hwcodec_check_at_start(Some(SenseRole::Controller)));
        assert!(hwcodec_check_at_start(Some(SenseRole::Both)));
        assert!(hwcodec_check_at_start(None));
    }

    #[test]
    fn no_os_notifications() {
        assert!(!OS_NOTIFICATIONS);
    }

    #[test]
    fn orphan_curtain_is_lifted_after_three_looks() {
        let mut watch = OrphanWatch::default();
        // Owner alive: nothing.
        for _ in 0..10 {
            assert!(!watch.tick(Some(4), &[4, 5]));
        }
        // Owner gone: third look lifts it (15 s with a 5 s tick).
        assert!(!watch.tick(Some(4), &[5]));
        assert!(!watch.tick(Some(4), &[5]));
        assert!(watch.tick(Some(4), &[5]));
        // Off (None or 0): nothing.
        assert!(!watch.tick(None, &[]));
        assert!(!watch.tick(Some(0), &[]));
    }

    #[test]
    fn orphan_watch_restarts_when_the_owner_changes_or_comes_back() {
        let mut watch = OrphanWatch::default();
        assert!(!watch.tick(Some(4), &[]));
        assert!(!watch.tick(Some(4), &[]));
        assert!(!watch.tick(Some(4), &[4]));
        assert!(!watch.tick(Some(4), &[]));
        assert!(!watch.tick(Some(4), &[]));
        assert!(!watch.tick(Some(9), &[]));
        assert!(!watch.tick(Some(9), &[]));
        assert!(watch.tick(Some(9), &[]));
        assert_eq!(ORPHAN_TICK.as_secs() * ORPHAN_TICKS as u64, 15);
    }

    #[test]
    fn a_permission_taken_away_is_seen_once() {
        let off = |gone: &'static [&'static str]| move |key: &str| !gone.contains(&key);
        const TWO: &[&str] = &[
            keys::OPTION_ENABLE_AUDIO,
            keys::OPTION_ENABLE_KEYBOARD,
            keys::OPTION_ENABLE_FILE_TRANSFER,
        ];
        let mut live = LivePermissions::at_login(off(&[keys::OPTION_ENABLE_AUDIO]));
        // Off since the login: nothing to take away.
        assert!(live.tick(off(&[keys::OPTION_ENABLE_AUDIO])).is_empty());
        assert!(!live.is_revoked("audio"));
        assert_eq!(live.tick(off(TWO)), ["keyboard", "file"]);
        assert!(live.tick(off(TWO)).is_empty());
        assert!(live.is_revoked("keyboard") && live.is_revoked("file"));
        assert!(!live.is_revoked("clipboard") && !live.is_revoked("no_such"));
        // Given back: the Host card may switch it on again; taken away again: seen again.
        assert!(live.tick(off(&[])).is_empty());
        assert!(!live.is_revoked("keyboard"));
        assert_eq!(live.tick(off(&[keys::OPTION_ENABLE_KEYBOARD])), ["keyboard"]);
    }

    #[test]
    fn a_change_between_login_and_the_first_look_counts() {
        let mut live = LivePermissions::at_login(|_| true);
        assert_eq!(live.tick(|_| false).len(), LIVE_PERMISSIONS.len());
        // Before a login nothing is known and nothing is taken away.
        assert!(LivePermissions::default().tick(|_| false).is_empty());
    }

    #[test]
    fn a_changed_access_ends_with_the_login_text() {
        use crate::sense::{actor, person_floor::Ended};
        for (ended, code) in [
            (Ended::Outdated, "actor_invalid"),
            (Ended::Blocked, "actor_no_connect"),
        ] {
            let refusal = actor::Refusal::from(ended);
            assert_eq!(refusal.code(), code);
            assert_eq!(Refusal::Policy(code).login_error(), person_revoked(ended));
        }
    }

    #[test]
    fn an_older_controller_gets_a_close_reason_it_can_show() {
        use crate::sense::person_floor::Ended;
        for ended in [Ended::Outdated, Ended::Blocked] {
            let reason = person_revoked(ended);
            for old in ["1.5.3", "1.4.2", ""] {
                assert_eq!(close_text(reason, old), "Connection not allowed", "{old:?}");
            }
            for new in ["1.5.5", "1.5.6", "1.6.0"] {
                assert_eq!(close_text(reason, new), reason, "{new}");
            }
        }
        // This build is one that knows the text; other reasons stay as they are.
        assert_eq!(close_text("sense_refused {}", crate::VERSION), "sense_refused {}");
        let files = "No permission of file transfer";
        assert_eq!(close_text(files, "1.5.3"), files);
        // Neither text is retried by the Controller's own count.
        for text in [person_revoked(Ended::Outdated), "Connection not allowed"] {
            assert!(!crate::client::check_if_retry("error", "Connection Error", text, false));
        }
    }

    #[test]
    fn only_an_outdated_proof_is_renewed() {
        use crate::sense::person_floor::Ended;
        assert!(proof_outdated(person_revoked(Ended::Outdated)));
        assert!(proof_outdated(&Refusal::Policy("actor_invalid").login_error()));
        assert!(!proof_outdated(person_revoked(Ended::Blocked)));
        for text in ["", "sense_refused", "sense_refused {", "actor_invalid", "Wrong Password"] {
            assert!(!proof_outdated(text), "{text:?}");
        }
    }

    #[test]
    fn a_one_purpose_connection_ends_with_its_permission() {
        use AuthConnType::*;
        for (kind, key) in [
            (FileTransfer, keys::OPTION_ENABLE_FILE_TRANSFER),
            (Terminal, keys::OPTION_ENABLE_TERMINAL),
            (PortForward, keys::OPTION_ENABLE_TUNNEL),
        ] {
            assert!(scope_revoked(Some(kind), |k| k != key).is_some());
            assert_eq!(scope_revoked(Some(kind), |k| k == key), None);
        }
        assert_eq!(scope_revoked(Some(Remote), |_| false), None);
        assert_eq!(scope_revoked(Some(ViewCamera), |_| false), None);
        assert_eq!(scope_revoked(None, |_| false), None);
    }

    #[test]
    fn a_local_input_lock_can_always_be_undone_by_who_set_it() {
        assert_eq!(block_input_change(true, true, false), BlockInput::On);
        assert_eq!(block_input_change(false, true, true), BlockInput::Off);
        assert_eq!(block_input_change(false, false, true), BlockInput::Off);
        // Without the permission no new lock, and no say in what it did not lock.
        assert_eq!(block_input_change(true, false, true), BlockInput::Refuse);
        assert_eq!(block_input_change(true, false, false), BlockInput::Refuse);
        assert_eq!(block_input_change(false, false, false), BlockInput::Refuse);
    }

    #[test]
    fn only_the_same_person_in_the_same_session_returns_behind_the_curtain() {
        let me = "calisan@example.test";
        assert!(returns_behind_curtain(true, 7, me, me));
        assert!(!returns_behind_curtain(false, 7, me, me));
        assert!(!returns_behind_curtain(true, 7, me, "baska@example.test"));
        assert!(!returns_behind_curtain(true, 0, me, me));
        assert!(!returns_behind_curtain(true, 7, "", ""));
        assert!(!returns_behind_curtain(true, 7, "", me));
    }

    #[test]
    fn session_rules_stay_wired() {
        let conn = include_str!("../server/connection.rs").replace("\r\n", "\n");
        // Every second for the connection loop, and in the raw tunnel loop.
        assert_eq!(conn.matches("conn_policy::scope_revoked(").count(), 1);
        assert_eq!(conn.matches(".sense_scope_revoked() {").count(), 2);
        assert!(conn.contains("conn.sense_live.tick("));
        assert!(conn.contains("conn_policy::close_text(reason, &conn.lr.version)"));
        // Sürüm 22: the Host card is told every one of them; printing stops too.
        assert!(conn.contains(
            "tx_from_cm_holder.send(off()).ok();
                            // The Host card shows it too.
                            conn.send_to_cm(off());"
        ));
        assert_eq!(conn.matches("conn.sense_stop_printing().await;").count(), 1);
        assert!(conn.contains("|| self.sense_live.is_revoked(name)"));
        // The curtain is checked before the password and again at the authorization, after the
        // single connection rule.
        assert_eq!(conn.matches("self.check_privacy_mode_on().await").count(), 2);
        let start = conn.find("let sense_admission =").unwrap();
        let end = start + conn[start..].find("self.authorized = true;").unwrap();
        let admission = &conn[start..end];
        assert!(
            admission.find("sense_single_conn_admits()").unwrap()
                < admission.find("check_privacy_mode_on()").unwrap()
        );
        // A curtain that could not be taken over is told to the Controller.
        let start = conn.find("async fn sense_take_over_curtain(").unwrap();
        let take = &conn[start..start + conn[start..].find("None => {}").unwrap()];
        assert!(take.contains("Self::turn_off_privacy_result_to_msg(turned_off, impl_key)"));
        // S22: it changes hands at the login, before the lost connection may end.
        let start = conn.find("self.authed_conn_id = Some(self::raii::AuthedConnID::new(").unwrap();
        let end = start + conn[start..].find("drop(sense_admission);").unwrap();
        assert!(conn[start..end].contains("&& privacy_mode::hand_over(old, id)"));
        // S22: a restart sets the resolution back first.
        let start = conn.find("Some(misc::Union::RestartRemoteDevice(_)) => {").unwrap();
        let restart = &conn[start..start + conn[start..].find("ElevationRequest").unwrap()];
        assert!(
            restart.find("display_service::sense_restart(|| {").unwrap()
                < restart.find("system_shutdown::").unwrap()
        );
        // S22: the video of a lost connection stops before the new one starts.
        let start = conn.find("fn try_sub_monitor_services(").unwrap();
        let sub = &conn[start..];
        assert!(
            sub.find("sense_stop_video(old)").unwrap() < sub.find("add_monitor_connection(").unwrap()
        );
        // A permission switched off undoes the lock; every way a lock is set is remembered.
        assert_eq!(conn.matches("conn.sense_release_input_lock();").count(), 2);
        assert_eq!(conn.matches("send(MessageInput::BlockOn)").count(), 1);
        // The record of a remote connection comes from its guard only.
        assert_eq!(conn.matches("log_upload::host_closed").count(), 1);
    }

    #[test]
    fn refusal_audits_are_limited_per_minute() {
        let mut window = (i64::MIN, 0);
        for _ in 0..REFUSAL_AUDITS_PER_MIN {
            assert!(throttle(&mut window, 120, REFUSAL_AUDITS_PER_MIN));
        }
        assert!(!throttle(&mut window, 179, REFUSAL_AUDITS_PER_MIN));
        assert!(throttle(&mut window, 180, REFUSAL_AUDITS_PER_MIN));
    }

    #[test]
    fn unconfigured_state_answers() {
        let v = unconfigured_state(&NONE, &Ok(0), Ok(()));
        assert_eq!(v, json!({"unconfigured": true, "reason": "no_role", "role": ""}));
        let v = unconfigured_state(&broken(), &Ok(0), Ok(()));
        assert_eq!(
            v,
            json!({"unconfigured": true, "reason": "role_unreadable", "role": ""})
        );
        let v = unconfigured_state(&HOST, &Ok(0), Ok(()));
        assert_eq!(
            v,
            json!({"unconfigured": false, "reason": "no_envelope", "role": "host"})
        );
        let v = unconfigured_state(&HOST, &Ok(5), Err("signed_out"));
        assert_eq!(v, json!({"unconfigured": false, "reason": "", "role": "host"}));
        let v = unconfigured_state(&CTRL, &Ok(0), Err("signed_out"));
        assert_eq!(
            v,
            json!({"unconfigured": false, "reason": "signed_out", "role": "controller"})
        );
        let v = unconfigured_state(&BOTH, &Ok(2), Ok(()));
        assert_eq!(v, json!({"unconfigured": false, "reason": "", "role": "both"}));
        let v = unconfigured_state(&BOTH, &Ok(0), Err("signed_out"));
        assert_eq!(
            v,
            json!({"unconfigured": false, "reason": "no_envelope", "role": "both"})
        );
    }

    #[test]
    fn call_sites_stay_wired() {
        // #189: the gates of this module only help where they are called; these lines keep a
        // later upstream merge from dropping one silently.
        let conn = include_str!("../server/connection.rs").replace("
", "
");
        // Login and switch sides.
        assert_eq!(conn.matches("if !self.sense_policy_admits(&lr).await {").count(), 2);
        assert!(conn.contains("self.sense_after_authorized();"));
        assert!(conn.contains("crate::sense::conn_policy::cm_before_auth("));
        assert!(conn.contains("conn.sense_permission_capped(&name)"));
        let server = include_str!("../server.rs");
        assert!(!server.contains("/usr/bin/caffeinate"), "Mac wake-up before the login");
        assert!(server.contains("crate::sense::conn_policy::in_process_server_allowed("));
        assert!(server.contains("crate::sense::conn_policy::hwcodec_check_at_start("));
        assert!(server.contains("connection::sense_start_privacy_watchdog();"));
        let core = include_str!("../core_main.rs");
        assert_eq!(
            core.matches("Toast::new(").count(),
            core.matches("if crate::sense::conn_policy::OS_NOTIFICATIONS {").count()
        );
        assert!(core.contains("crate::sense::conn_policy::silent_install_allowed("));
        assert!(core.contains("crate::sense::conn_policy::opens_setup_wizard("));
        assert!(core.contains("_is_quick_support = false;"));
        let client = include_str!("../client.rs");
        assert!(client.contains("lr.sense_actor = crate::sense::actor::login_proof();"));
        let renew = "crate::sense::grants::note_refusal(";
        assert_eq!(client.matches(renew).count(), 1);
        assert_eq!(include_str!("../client/io_loop.rs").matches(renew).count(), 1);
        let ffi = include_str!("../flutter_ffi.rs");
        assert!(ffi.contains(".then(crate::sense::conn_policy::controller_admits_now)"));
        assert!(ffi.contains("crate::sense::conn_policy::unconfigured_state_now()"));
        assert!(ffi.contains("crate::sense::enroll::precheck(&role)"));
    }
}
