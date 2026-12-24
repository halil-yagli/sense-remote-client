//! Sense Remote (Sürüm 14, YŞ; #58, #64, #190): the computer's life cycle messages to the panel.
//!
//! 1. **Uninstall** (`POST /api/device/uninstalled`, contract `client-api/device-lifecycle.ts`):
//!    the uninstaller asks "Bu bilgisayar yönetim panelinden de kaldırılsın mı?" and sends the
//!    answer signed with the **device key** (RustDesk's Ed25519 key pair, the one registered at
//!    enrolment): signed bytes = `"sense-remote/device-uninstalled/v1\n"` ‖ JCS of
//!    `{id, uuid, ts, remove_from_panel}`. No user token is involved, so it also works when the
//!    sign-in is gone. `ts` shares the replay counter of `device-info` (`identity_set::next_ts`:
//!    the panel keeps one `info_ts` per computer).
//!    Windows: only SYSTEM holds the key, so the uninstaller (a user process) asks the service's
//!    `--server` through the main IPC (`SenseIdentityIpc::Uninstalled`). macOS: the user
//!    `--server` holds it; when it can not be reached the uninstaller signs itself (same user
//!    config, same key).
//! 2. **Tray sign-out** (`POST /api/device/signout`, bearer = the app token): the panel drops
//!    this computer's sessions and grants; then the local sign-in is removed (token, user, the
//!    stored grants), whatever the panel answered, so "Çıkış yap" never leaves the person signed
//!    in locally. Runs in the tray / app process (the token is the user's).
//!
//! A failed notification never blocks an uninstall (the computer may be offline); the log says
//! so and the panel keeps the record as it was ("Listeden kaldır" in the panel does the same).
//! Nothing here logs an id, a key, a token or a signature.

use super::SenseRole;
use hbb_common::{
    base64::{engine::general_purpose::URL_SAFE_NO_PAD, Engine as _},
    config::{self, LocalConfig},
    log,
    sodiumoxide::{self, crypto::sign},
    tokio,
};
use serde_json::{json, Map, Value};

/// Domain separation, same bytes as the panel (`DEVICE_UNINSTALLED_SIGNING_PREFIX`).
pub const PREFIX_UNINSTALLED: &[u8] = b"sense-remote/device-uninstalled/v1\n";
const PATH_UNINSTALLED: &str = "/api/device/uninstalled";
const PATH_SIGNOUT: &str = "/api/device/signout";
/// The panel took an uninstall notice in this process.
static NOTICE_TAKEN: std::sync::atomic::AtomicBool = std::sync::atomic::AtomicBool::new(false);
/// UI / uninstaller wait for `--server`: the POST plus the answer.
const NOTIFY_TIMEOUT_MS: u64 = 15_000;
/// Longest the tray waits for the panel before the local sign-out goes on.
const SIGNOUT_WAIT_S: u64 = 5;

/// Texts of the uninstaller's question (Turkish only, #59).
pub const ASK_TITLE: &str = "Sense Remote'u kaldır";
pub const ASK_TEXT: &str = "Bu bilgisayar yönetim panelinden de kaldırılsın mı?\n\n\
Evet: bilgisayar panel listesinden de silinir.\n\
Hayır: kayıt panelde durur (bilgisayar çevrimdışı görünür).\n\
İptal: kaldırma yapılmaz.";

/// What the person answered.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Choice {
    /// "Evet": `remove_from_panel = true`.
    RemoveFromPanel,
    /// "Hayır": `remove_from_panel = false`.
    KeepInPanel,
    /// "İptal" (or the dialog closed): nothing is uninstalled, nothing is sent.
    Cancel,
}

impl Choice {
    /// `Some(remove_from_panel)` unless cancelled.
    pub fn remove_from_panel(self) -> Option<bool> {
        match self {
            Choice::RemoveFromPanel => Some(true),
            Choice::KeepInPanel => Some(false),
            Choice::Cancel => None,
        }
    }
}

/// Pure: the button a dialog answered with (`yes`, `no`, anything else = cancel).
pub fn choice_from_button(button: &str) -> Choice {
    match button.trim().to_lowercase().as_str() {
        "yes" | "evet" => Choice::RemoveFromPanel,
        "no" | "hayır" | "hayir" => Choice::KeepInPanel,
        _ => Choice::Cancel,
    }
}

// ---------------------------------------------------------------------------------------------
// Pure part: the signed body and the panel's answers
// ---------------------------------------------------------------------------------------------

/// The bytes the device signs: prefix ‖ JCS({id, uuid, ts, remove_from_panel}).
pub fn signed_bytes(id: &str, uuid: &str, ts: i64, remove_from_panel: bool) -> Vec<u8> {
    let mut object = Map::new();
    object.insert("id".to_owned(), json!(id));
    object.insert("uuid".to_owned(), json!(uuid));
    object.insert("ts".to_owned(), json!(ts));
    object.insert("remove_from_panel".to_owned(), json!(remove_from_panel));
    let mut bytes = PREFIX_UNINSTALLED.to_vec();
    bytes.extend_from_slice(super::report::canonical_json(&Value::Object(object)).as_bytes());
    bytes
}

/// The request body (`DeviceUninstalledBody`) with its signature; `None` without a usable
/// 64-byte Ed25519 secret key. The key never leaves this call.
pub fn signed_body(
    id: &str,
    uuid: &str,
    ts: i64,
    remove_from_panel: bool,
    secret_key: &[u8],
) -> Option<Value> {
    let secret_key = sign::SecretKey::from_slice(secret_key)?;
    sodiumoxide::init().ok()?;
    let signature = sign::sign_detached(&signed_bytes(id, uuid, ts, remove_from_panel), &secret_key);
    Some(json!({
        "id": id,
        "uuid": uuid,
        "ts": ts,
        "remove_from_panel": remove_from_panel,
        "sig": URL_SAFE_NO_PAD.encode(signature.to_bytes()),
    }))
}

/// The panel's answer to the uninstall notice: `Ok(removed)` or the error code (the panel's
/// `DeviceUninstalledError` names, `network` for no answer / 5xx, `other` for the rest).
pub fn map_uninstalled_answer(answer: Result<(u16, String), ()>) -> Result<bool, &'static str> {
    let (status, body) = answer.map_err(|_| "network")?;
    let body: Value = serde_json::from_str(&body).unwrap_or(Value::Null);
    match status {
        200 => Ok(body.get("removed").and_then(Value::as_bool).unwrap_or(false)),
        status if status >= 500 => Err("network"),
        400 => match body.get("error").and_then(Value::as_str) {
            Some("stale") => Err("stale"),
            _ => Err("validation"),
        },
        401 => Err("bad_signature"),
        404 => Err("not_found"),
        409 => Err("replayed"),
        429 => Err("rate_limited"),
        _ => Err("other"),
    }
}

/// `{"ok":true,"removed":bool}` or `{"error":code}` (what the IPC carries).
pub fn answer_json(result: Result<bool, &'static str>) -> String {
    match result {
        Ok(removed) => json!({ "ok": true, "removed": removed }).to_string(),
        Err(code) => json!({ "error": code }).to_string(),
    }
}

/// Answer of the main IPC to an uninstall notice from a peer that is not SYSTEM / elevated.
pub fn refused_json() -> String {
    answer_json(Err("not_elevated"))
}

/// The word the uninstall script gives the elevated cleanup step (`--sense-uninstall-cleanup
/// <word>`): the person's answer to "Panelden de kaldırılsın mı?". `None` = nothing to report.
pub fn notice_arg(remove_from_panel: Option<bool>) -> Option<&'static str> {
    remove_from_panel.map(|remove| if remove { "remove" } else { "keep" })
}

/// Reads that word back; anything else (also a missing word) sends no notice.
pub fn parse_notice_arg(word: Option<&str>) -> Option<bool> {
    match word {
        Some("remove") => Some(true),
        Some("keep") => Some(false),
        _ => None,
    }
}

/// `""` when the answer says the panel took the notice, otherwise the error code.
pub fn code_of_answer(answer: Option<&str>) -> String {
    let Some(answer) = answer else {
        return "unavailable".to_owned();
    };
    let value: Value = serde_json::from_str(answer).unwrap_or(Value::Null);
    if value.get("ok").and_then(Value::as_bool) == Some(true) {
        return String::new();
    }
    value
        .get("error")
        .and_then(Value::as_str)
        .map_or_else(|| "other".to_owned(), str::to_owned)
}

/// Header of the sign-out call (JSON map, as `http_request_sync` takes it).
pub fn signout_header(token: &str) -> String {
    json!({
        "Authorization": format!("Bearer {token}"),
        "Content-Type": "application/json",
    })
    .to_string()
}

/// Status of `POST /api/device/signout` (the `http_request_sync` answer text) → whether the
/// panel took it. 200 = yes; a 401 means the token was dead already, so the panel has nothing
/// left to drop either (treated as done).
pub fn signout_taken(response: &str) -> bool {
    serde_json::from_str::<Value>(response)
        .ok()
        .and_then(|v| v.get("status_code")?.as_u64())
        .is_some_and(|status| status == 200 || status == 401)
}

/// Whether the uninstaller has anything to tell the panel: only an installed Sense computer
/// is known there (a copy without a role never enrolled, B6).
pub fn has_something_to_report(role: Option<SenseRole>) -> bool {
    role.is_some()
}

// ---------------------------------------------------------------------------------------------
// `--server` side (Windows: SYSTEM, macOS: user): sign and send
// ---------------------------------------------------------------------------------------------

/// Signs and sends the uninstall notice with this process's device key. The answer is
/// `answer_json`.
pub async fn uninstalled_here(remove_from_panel: bool) -> String {
    // A service takes this once: any local process can reach the main pipe, and one accepted
    // notice is all an uninstall needs (a refused one may be tried again).
    if NOTICE_TAKEN.load(std::sync::atomic::Ordering::SeqCst) {
        return answer_json(Err("already_sent"));
    }
    let id = config::Config::get_id();
    let uuid = crate::encode64(hbb_common::get_uuid());
    let (secret_key, _) = config::Config::get_key_pair();
    let ts = super::identity_set::next_ts();
    let Some(body) = signed_body(&id, &uuid, ts, remove_from_panel, &secret_key) else {
        log::warn!("Sense Remote: uninstall notice not sent, no device key");
        return answer_json(Err("no_key"));
    };
    let url = format!("{}{PATH_UNINSTALLED}", super::api_server());
    let answer = crate::common::post_request_with_status(url, body.to_string(), "")
        .await
        .map_err(|_| ());
    let status = answer.as_ref().map(|(status, _)| *status).ok();
    let result = map_uninstalled_answer(answer);
    if result.is_ok() {
        NOTICE_TAKEN.store(true, std::sync::atomic::Ordering::SeqCst);
    }
    match result {
        Ok(removed) => log::info!("Sense Remote: uninstall notice taken by the panel (removed: {removed})"),
        Err(code) => log::warn!("Sense Remote: uninstall notice not taken ({code}, status {status:?})"),
    }
    answer_json(result)
}

#[tokio::main(flavor = "current_thread")]
async fn uninstalled_local(remove_from_panel: bool) -> String {
    uninstalled_here(remove_from_panel).await
}

/// UI / uninstaller side: sends the notice through this computer's `--server` (which holds the
/// device key). `""` = the panel took it, otherwise a code.
pub fn notify_uninstalled(remove_from_panel: bool) -> String {
    let message = super::identity_set::SenseIdentityIpc::Uninstalled { remove_from_panel };
    let answer = super::identity_set::ipc_call(message, NOTIFY_TIMEOUT_MS);
    // macOS: the user `--server` was not reachable, but the key is the user's own: sign here.
    #[cfg(target_os = "macos")]
    let answer = answer.or_else(|| Some(uninstalled_local(remove_from_panel)));
    #[cfg(not(target_os = "macos"))]
    let _ = uninstalled_local;
    let code = code_of_answer(answer.as_deref());
    if !code.is_empty() {
        log::warn!("Sense Remote: the panel was not told about the uninstall ({code})");
    }
    code
}

/// What the question decided.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Asked {
    /// The person cancelled: nothing is uninstalled.
    Cancel,
    /// No installed role: nothing to ask, nothing to send.
    NothingToReport,
    /// Go on; the panel is told `remove_from_panel` (by the elevated step on Windows).
    Notify { remove_from_panel: bool },
}

/// Only the question (S14 güvenlik, Y-1: on Windows the notice itself is sent later, from the
/// elevated cleanup step, never from this unprivileged process).
pub fn ask_before_uninstall() -> Asked {
    if !has_something_to_report(super::installed_role()) {
        return Asked::NothingToReport;
    }
    match ask().remove_from_panel() {
        Some(remove_from_panel) => Asked::Notify { remove_from_panel },
        None => {
            log::info!("Sense Remote: uninstall cancelled at the panel question");
            Asked::Cancel
        }
    }
}

/// Pure (Sürüm 22, macOS): what the panel is told after the uninstall script; nothing unless the
/// program was `removed`.
#[cfg_attr(not(target_os = "macos"), allow(dead_code))]
pub fn notice_after(asked: Asked, removed: bool) -> Option<bool> {
    match asked {
        Asked::Notify { remove_from_panel } if removed => Some(remove_from_panel),
        _ => None,
    }
}

/// The dialog (Windows: a message box; macOS: an AppleScript dialog). A dialog that can not be
/// shown (no desktop, session 0) answers "Hayır": the uninstall goes on and the record stays.
#[cfg(windows)]
fn ask() -> Choice {
    crate::platform::windows::sense_ask_remove_from_panel(ASK_TITLE, ASK_TEXT)
}

#[cfg(target_os = "macos")]
fn ask() -> Choice {
    // AppleScript reads `\n` inside a string as a line break.
    let script = format!(
        "display dialog \"{}\" with title \"{}\" buttons {{\"İptal\", \"Hayır\", \"Evet\"}} \
         default button \"Hayır\" cancel button \"İptal\"",
        ASK_TEXT.replace('\n', "\\n"),
        ASK_TITLE
    );
    let output = std::process::Command::new("/usr/bin/osascript")
        .arg("-e")
        .arg(script)
        .output();
    match output {
        Ok(output) if output.status.success() => {
            // "button returned:Evet"
            let text = String::from_utf8_lossy(&output.stdout);
            choice_from_button(text.trim().rsplit(':').next().unwrap_or(""))
        }
        // The cancel button makes osascript fail with -128.
        Ok(_) => Choice::Cancel,
        Err(_) => Choice::KeepInPanel,
    }
}

#[cfg(not(any(windows, target_os = "macos")))]
fn ask() -> Choice {
    Choice::KeepInPanel
}

// ---------------------------------------------------------------------------------------------
// Tray sign-out (#64)
// ---------------------------------------------------------------------------------------------

/// `main_sense_tray_signout`: `""` = signed out here and the panel dropped the sessions;
/// `"panel_unreachable"` = signed out here only (the panel keeps them until they expire);
/// `"not_signed_in"` = nobody was signed in. The local sign-in goes in every case.
pub fn tray_signout() -> String {
    let token = LocalConfig::get_option("access_token");
    if token.is_empty() {
        return "not_signed_in".to_owned();
    }
    let taken = panel_signout(&token);
    LocalConfig::set_option("access_token".to_owned(), String::new());
    LocalConfig::set_option("user_info".to_owned(), String::new());
    // The token is gone: the core deletes this person's stored grants.
    super::grants::ffi_grants_refresh();
    if taken {
        log::info!("Sense Remote: tray sign-out, panel sessions dropped");
        String::new()
    } else {
        log::warn!("Sense Remote: tray sign-out, panel not reached; signed out here only");
        "panel_unreachable".to_owned()
    }
}

fn panel_signout(token: &str) -> bool {
    let url = format!("{}{PATH_SIGNOUT}", super::api_server());
    let header = signout_header(token);
    let (tx, rx) = std::sync::mpsc::channel();
    let spawned = std::thread::Builder::new()
        .name("sense-signout".to_owned())
        .spawn(move || {
            let response = crate::http_request_sync(url, "POST".to_owned(), Some("{}".to_owned()), header);
            let _ = tx.send(response.map(|text| signout_taken(&text)).unwrap_or(false));
        });
    if spawned.is_err() {
        return false;
    }
    rx.recv_timeout(std::time::Duration::from_secs(SIGNOUT_WAIT_S))
        .unwrap_or(false)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_answer_travels_to_the_elevated_step_as_one_word() {
        // S14 güvenlik, Y-1: the unprivileged side only passes the answer; the elevated step
        // sends the notice.
        assert_eq!(notice_arg(Some(true)), Some("remove"));
        assert_eq!(notice_arg(Some(false)), Some("keep"));
        assert_eq!(notice_arg(None), None);
        assert_eq!(parse_notice_arg(Some("remove")), Some(true));
        assert_eq!(parse_notice_arg(Some("keep")), Some(false));
        // No word, or any other word: no notice (never a default).
        assert_eq!(parse_notice_arg(None), None);
        assert_eq!(parse_notice_arg(Some("")), None);
        assert_eq!(parse_notice_arg(Some("Remove")), None);
        assert_eq!(parse_notice_arg(Some("remove & calc")), None);
        for answer in [Some(true), Some(false)] {
            assert_eq!(parse_notice_arg(notice_arg(answer)), answer);
        }
    }

    #[test]
    fn the_panel_hears_of_an_uninstall_only_after_it_happened() {
        for remove_from_panel in [true, false] {
            let asked = Asked::Notify { remove_from_panel };
            // The administrator prompt was cancelled, or a step failed: the program is still here.
            assert_eq!(notice_after(asked, false), None);
            assert_eq!(notice_after(asked, true), Some(remove_from_panel));
        }
        assert_eq!(notice_after(Asked::NothingToReport, true), None);
        assert_eq!(notice_after(Asked::Cancel, true), None);
    }

    #[test]
    fn a_refused_notice_reads_as_not_elevated() {
        assert_eq!(code_of_answer(Some(&refused_json())), "not_elevated");
        // It is not an "ok" that would count as taken.
        assert!(!refused_json().contains("\"ok\""));
    }

    #[test]
    fn dialog_buttons_map_to_choices() {
        assert_eq!(choice_from_button("Evet"), Choice::RemoveFromPanel);
        assert_eq!(choice_from_button(" yes "), Choice::RemoveFromPanel);
        assert_eq!(choice_from_button("Hayır"), Choice::KeepInPanel);
        assert_eq!(choice_from_button("no"), Choice::KeepInPanel);
        assert_eq!(choice_from_button("İptal"), Choice::Cancel);
        assert_eq!(choice_from_button(""), Choice::Cancel);
        assert_eq!(Choice::RemoveFromPanel.remove_from_panel(), Some(true));
        assert_eq!(Choice::KeepInPanel.remove_from_panel(), Some(false));
        assert_eq!(Choice::Cancel.remove_from_panel(), None);
    }

    #[test]
    fn signed_bytes_are_prefix_and_sorted_jcs() {
        let bytes = signed_bytes("123456789", "dXVpZA==", 1_795_000_000, true);
        let text = String::from_utf8(bytes).unwrap();
        assert_eq!(
            text,
            "sense-remote/device-uninstalled/v1\n\
             {\"id\":\"123456789\",\"remove_from_panel\":true,\"ts\":1795000000,\"uuid\":\"dXVpZA==\"}"
        );
    }

    #[test]
    fn body_verifies_with_the_public_key_and_is_exact() {
        sodiumoxide::init().unwrap();
        let (public_key, secret_key) = sign::gen_keypair();
        let body = signed_body("123456789", "dXVpZA==", 1_795_000_000, false, &secret_key.0).unwrap();
        let object = body.as_object().unwrap();
        // Exactly the contract's fields (the panel's body is a strict object).
        let mut keys: Vec<&str> = object.keys().map(String::as_str).collect();
        keys.sort_unstable();
        assert_eq!(keys, ["id", "remove_from_panel", "sig", "ts", "uuid"]);
        let sig = URL_SAFE_NO_PAD.decode(object["sig"].as_str().unwrap()).unwrap();
        // 64 bytes unpadded base64url = 86 characters (the panel's regex).
        assert_eq!(object["sig"].as_str().unwrap().len(), 86);
        let signature = sign::Signature::from_bytes(&sig).unwrap();
        assert!(sign::verify_detached(
            &signature,
            &signed_bytes("123456789", "dXVpZA==", 1_795_000_000, false),
            &public_key
        ));
        // The other answer is another signature: a notice can not be flipped.
        assert!(!sign::verify_detached(
            &signature,
            &signed_bytes("123456789", "dXVpZA==", 1_795_000_000, true),
            &public_key
        ));
    }

    #[test]
    fn no_key_no_body() {
        assert!(signed_body("1", "u", 1, true, &[0u8; 5]).is_none());
    }

    #[test]
    fn panel_answers_map_to_codes() {
        let answer = |status: u16, body: &str| Ok((status, body.to_owned()));
        assert_eq!(map_uninstalled_answer(answer(200, r#"{"ok":true,"removed":true}"#)), Ok(true));
        assert_eq!(map_uninstalled_answer(answer(200, r#"{"ok":true,"removed":false}"#)), Ok(false));
        assert_eq!(map_uninstalled_answer(answer(200, "not json")), Ok(false));
        assert_eq!(map_uninstalled_answer(answer(400, r#"{"error":"stale"}"#)), Err("stale"));
        assert_eq!(map_uninstalled_answer(answer(400, r#"{"error":"validation"}"#)), Err("validation"));
        assert_eq!(map_uninstalled_answer(answer(401, "{}")), Err("bad_signature"));
        assert_eq!(map_uninstalled_answer(answer(404, "{}")), Err("not_found"));
        assert_eq!(map_uninstalled_answer(answer(409, "{}")), Err("replayed"));
        assert_eq!(map_uninstalled_answer(answer(429, "{}")), Err("rate_limited"));
        assert_eq!(map_uninstalled_answer(answer(503, "")), Err("network"));
        assert_eq!(map_uninstalled_answer(answer(418, "")), Err("other"));
        assert_eq!(map_uninstalled_answer(Err(())), Err("network"));
    }

    #[test]
    fn ipc_answer_round_trips_to_a_code() {
        assert_eq!(code_of_answer(Some(&answer_json(Ok(true)))), "");
        assert_eq!(code_of_answer(Some(&answer_json(Ok(false)))), "");
        assert_eq!(code_of_answer(Some(&answer_json(Err("stale")))), "stale");
        assert_eq!(code_of_answer(Some("garbage")), "other");
        assert_eq!(code_of_answer(None), "unavailable");
    }

    #[test]
    fn signout_call_is_a_bearer_json_post() {
        let header: Value = serde_json::from_str(&signout_header("tok")).unwrap();
        assert_eq!(header["Authorization"], "Bearer tok");
        assert_eq!(header["Content-Type"], "application/json");
    }

    #[test]
    fn signout_is_taken_on_200_and_on_a_dead_token() {
        assert!(signout_taken(r#"{"status_code":200,"body":"{}"}"#));
        assert!(signout_taken(r#"{"status_code":401,"body":""}"#));
        assert!(!signout_taken(r#"{"status_code":429,"body":""}"#));
        assert!(!signout_taken(r#"{"status_code":503,"body":""}"#));
        assert!(!signout_taken("garbage"));
    }

    #[test]
    fn only_an_installed_computer_is_asked() {
        assert!(!has_something_to_report(None));
        assert!(has_something_to_report(Some(SenseRole::Host)));
    }
}
