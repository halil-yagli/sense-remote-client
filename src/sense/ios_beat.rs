//! Sense Remote (#198): the iPhone app's own small heartbeat.
//!
//! The Host's sync loop (`hbbs_http/sync.rs`) runs in the `--server` process and is not compiled
//! for iOS. The iPhone is only a Controller, so only this is left of it, and only while the app
//! is in front and someone is signed in:
//! - `POST /api/heartbeat`: version, role and the server list it holds, signed with the device
//!   key. From the answer: the panel's time (`actor::clock`), the signed server list
//!   (`server_list`), whether the panel takes connection records (`log_upload`). Envelopes,
//!   updates, wake orders and names are Host things: neither asked for nor looked at.
//! - `POST /api/sysinfo`, once per run and when the panel asks: that this is an `ios-arm64`.
//!   A panel that does not know the platform drops that part or answers with an error; it is
//!   tried again much later and nothing else depends on it.

use hbb_common::base64::{engine::general_purpose::URL_SAFE_NO_PAD, Engine as _};
use serde_json::{json, Value};
use std::time::Duration;

const EVERY: Duration = Duration::from_secs(15);
/// Waits after failed heartbeats in a row; the last one holds from then on.
const RETRY: [Duration; 4] = [
    Duration::from_secs(5),
    Duration::from_secs(15),
    Duration::from_secs(30),
    Duration::from_secs(60),
];
/// Nobody signed in: only looks again whether someone is (nothing is sent).
const SIGNED_OUT: Duration = Duration::from_secs(3);
/// A sysinfo the panel did not take is sent again no sooner than this.
const SYSINFO_RETRY: Duration = Duration::from_secs(10 * 60);

fn wait_after(failures: u32) -> Duration {
    match failures {
        0 => EVERY,
        n => RETRY[(n as usize - 1).min(RETRY.len() - 1)],
    }
}

/// `sense` of the heartbeat before it is signed. `applied_seq` 0 = no envelope was ever applied
/// (the signed report needs the field).
fn heartbeat_sense(app_version: u32) -> Value {
    json!({
        "v": super::report::EXT_VERSION,
        "role": super::report::role_name(super::SenseRole::Controller),
        "app_version": app_version,
        "platform": super::report::IOS_PLATFORM,
        "applied_seq": 0,
        "caps": [super::log_upload::CAP_LOGS],
    })
}

fn sysinfo_sense(app_version: u32) -> Value {
    json!({
        "v": super::report::EXT_VERSION,
        "role": super::report::role_name(super::SenseRole::Controller),
        "app_version": app_version,
        "platform": super::report::IOS_PLATFORM,
    })
}

fn body(id: &str, uuid: &str, sense: Option<Value>) -> Value {
    let mut body = json!({ "id": id, "uuid": uuid });
    if let Some(sense) = sense {
        body["sense"] = sense;
    }
    body
}

/// This phone's public key as the panel gets it: `uuid` (sign-in, heartbeat, sysinfo; the same
/// text as `ui_interface::get_uuid`) and `sense.device_pk` (sign-in). Contract: the same 32 bytes
/// in both, else the panel refuses the sign-in.
/// - `uuid`: base64, standard alphabet, padded: 44 characters.
/// - `device_pk`: base64url without padding: 43 characters.
#[derive(Debug, PartialEq)]
pub struct KeyNames {
    pub uuid: String,
    pub device_pk: String,
}

/// `None` without the secret half (Keychain not usable): nothing could be signed.
fn key_names(secret: &[u8], public: &[u8]) -> Option<KeyNames> {
    (!secret.is_empty() && public.len() == 32).then(|| KeyNames {
        uuid: crate::encode64(public),
        device_pk: URL_SAFE_NO_PAD.encode(public),
    })
}

/// What the person reads when a sign-in that waited for the approval ends without one. The rest,
/// also the panel's own sentence about a refused signature, as `panel_error::failed_msg`.
pub fn sign_in_refusal(text: &str) -> String {
    match text {
        "timeout" | "Giriş süresi doldu." => "Giriş süresi doldu. Yeniden deneyin.".to_owned(),
        // A panel from before the signature refuses the unknown field.
        "invalid_request" => {
            "Panel bu telefondan girişi kabul etmedi. Ekibinize haber verin.".to_owned()
        }
        text => super::panel_error::failed_msg(text),
    }
}

/// What this app reads from an answer; everything else in it is left alone.
#[derive(Debug, Default, PartialEq)]
struct Answer {
    sysinfo: bool,
    server_time: Option<i64>,
    panel_caps: Option<Vec<String>>,
    log_request: bool,
}

/// `None` when the answer is not a JSON object.
fn parse(text: &str) -> Option<Answer> {
    let value: Value = serde_json::from_str(text).ok()?;
    let object = value.as_object()?;
    Some(Answer {
        sysinfo: object.contains_key("sysinfo"),
        server_time: object.get("sense_server_time").and_then(Value::as_i64),
        panel_caps: object.get("sense_panel_caps").and_then(|v| {
            v.as_array()?
                .iter()
                .map(|cap| cap.as_str().map(str::to_owned))
                .collect()
        }),
        log_request: object.get("sense_log_request") == Some(&Value::Bool(true)),
    })
}

#[cfg(target_os = "ios")]
pub use ios::{in_front, sign_in_key, sign_in_proof, start};

#[cfg(target_os = "ios")]
mod ios {
    use super::*;
    use crate::sense::{actor::clock, log_upload, report, report_sig, server_list};
    use hbb_common::{
        config::{Config, LocalConfig},
        log, tokio,
    };
    use std::{
        sync::{Condvar, Mutex, Once},
        time::Instant,
    };

    /// `kick`: the app came to the front, a heartbeat goes at once.
    struct Front {
        active: bool,
        kick: bool,
    }
    static FRONT: Mutex<Front> = Mutex::new(Front {
        active: false,
        kick: false,
    });
    static CHANGED: Condvar = Condvar::new();

    /// `SceneDelegate.swift`: the app came to the front / went to the background.
    // The name in quotes: `wiring_guard_test.dart` compares it with the generated bridge.
    #[export_name = "sense_ios_front"]
    pub extern "C" fn sense_ios_front(active: bool) {
        let mut front = FRONT.lock().unwrap_or_else(|e| e.into_inner());
        front.kick = active && !front.active;
        front.active = active;
        CHANGED.notify_all();
    }

    pub fn in_front() -> bool {
        FRONT.lock().unwrap_or_else(|e| e.into_inner()).active
    }

    /// Blocks until the app is in front and `wait` is over (or it just came to the front).
    fn wait_turn(wait: Duration) {
        let since = Instant::now();
        let mut front = FRONT.lock().unwrap_or_else(|e| e.into_inner());
        loop {
            let left = wait.saturating_sub(since.elapsed());
            front = if !front.active {
                CHANGED.wait(front).unwrap_or_else(|e| e.into_inner())
            } else if front.kick || left.is_zero() {
                front.kick = false;
                return;
            } else {
                CHANGED
                    .wait_timeout(front, left)
                    .unwrap_or_else(|e| e.into_inner())
                    .0
            };
        }
    }

    /// The device's public key for the sign-in: the panel checks the connection records with it.
    /// `None` without a usable Keychain (no sign-in then).
    pub fn sign_in_key() -> Option<KeyNames> {
        let (secret, public) = Config::get_key_pair();
        key_names(&secret, &public)
    }

    /// The panel's proof that this phone has the secret half of that key (`device_sig`).
    pub fn sign_in_proof(code: &str, id: &str, uuid: &str) -> Option<String> {
        report_sig::login_proof(code, id, uuid, &Config::get_key_pair().0)
    }

    /// Once, when the app's settings are loaded (`flutter_ffi::initialize`).
    pub fn start() {
        static ONCE: Once = Once::new();
        ONCE.call_once(|| {
            crate::sense::diag::init();
            let spawned = std::thread::Builder::new()
                .name("sense-ios-beat".to_owned())
                .spawn(run);
            if let Err(err) = spawned {
                log::error!("Sense Remote: heartbeat not started: {err}");
            }
        });
    }

    fn run() {
        let runtime = match tokio::runtime::Builder::new_current_thread().enable_all().build() {
            Ok(runtime) => runtime,
            Err(err) => {
                log::error!("Sense Remote: heartbeat not started, no runtime: {err}");
                return;
            }
        };
        let mut beat = Beat::default();
        let mut wait = Duration::ZERO;
        loop {
            wait_turn(wait);
            if LocalConfig::get_option("access_token").is_empty() {
                wait = SIGNED_OUT;
                continue;
            }
            runtime.block_on(beat.tick());
            wait = wait_after(beat.failures);
        }
    }

    /// Local option with the reservation of the signed reports' `ts` (as in `sync.rs`).
    const REPORT_TS: &str = "sense-report-ts";

    #[derive(Default)]
    struct Beat {
        failures: u32,
        last_ts: Option<i64>,
        /// The panel's clock minus this phone's.
        offset_s: Option<i64>,
        sysinfo_done: bool,
        sysinfo_tried: Option<Instant>,
    }

    impl Beat {
        fn next_ts(&self) -> i64 {
            let reserved = report_sig::parse_reservation(&LocalConfig::get_option(REPORT_TS));
            let (ts, reservation) =
                report_sig::next_ts_checked(self.last_ts, reserved, now_s(), self.offset_s);
            if let Some(reservation) = reservation {
                LocalConfig::set_option(REPORT_TS.to_owned(), reservation.to_string());
            }
            ts
        }

        async fn tick(&mut self) {
            let (id, uuid) = (Config::get_id(), crate::encode64(hbb_common::get_uuid()));
            let sense = report::app_version().map(|version| {
                let mut sense = heartbeat_sense(version);
                let ts = self.next_ts();
                let (secret, _) = Config::get_key_pair();
                let signed = if report_sig::panel_signed_ingest() {
                    report_sig::sign_into_v2(&mut sense, &id, &uuid, ts, 0, &secret)
                } else {
                    report_sig::sign_into(&mut sense, &id, &uuid, ts, &secret)
                };
                if signed {
                    self.last_ts = Some(ts);
                }
                // Not signed: which server list this phone holds.
                server_list::extend_heartbeat(&mut sense);
                sense
            });
            let mut body = body(&id, &uuid, sense);
            body["ver"] = json!(hbb_common::get_version_number(crate::VERSION));
            let sent = clock::counter();
            let Some(text) = post("heartbeat", &body).await else {
                self.failures = self.failures.saturating_add(1);
                return;
            };
            self.failures = 0;
            let Some(answer) = parse(&text) else {
                return;
            };
            self.offset_s = answer.server_time.map(|t| t - now_s()).or(self.offset_s);
            clock::learn(answer.server_time, sent);
            report_sig::set_panel_caps(answer.panel_caps.as_deref());
            log_upload::on_answer(answer.panel_caps.as_deref(), answer.log_request);
            server_list::on_answer(&text);
            if answer.sysinfo {
                self.sysinfo_done = false;
            }
            self.sysinfo(&id, &uuid).await;
        }

        async fn sysinfo(&mut self, id: &str, uuid: &str) {
            let early = self.sysinfo_tried.is_some_and(|t| t.elapsed() < SYSINFO_RETRY);
            let Some(version) = report::app_version().filter(|_| !self.sysinfo_done && !early)
            else {
                return;
            };
            self.sysinfo_tried = Some(Instant::now());
            let mut sense = sysinfo_sense(version);
            if report_sig::panel_signed_ingest() {
                let ts = self.next_ts();
                let (secret, _) = Config::get_key_pair();
                if report_sig::sign_sysinfo_into(&mut sense, id, uuid, ts, &secret) {
                    self.last_ts = Some(ts);
                }
            }
            let mut body = body(id, uuid, Some(sense));
            body["version"] = json!(crate::VERSION);
            self.sysinfo_done = post("sysinfo", &body)
                .await
                .is_some_and(|text| text == "SYSINFO_UPDATED");
        }
    }

    /// The panel's answer; `None` = not reachable or refused (only the status is logged).
    async fn post(path: &str, body: &Value) -> Option<String> {
        let url = format!("{}/api/{path}", crate::sense::api_server());
        match crate::common::post_request_with_status(url, body.to_string(), "").await {
            Ok((status, text)) if status < 400 => Some(text),
            Ok((status, _)) => {
                log::warn!("Sense Remote: {path} not taken by the panel (status {status})");
                None
            }
            Err(_) => {
                log::warn!("Sense Remote: {path} not sent, the panel is not reachable");
                None
            }
        }
    }

    fn now_s() -> i64 {
        hbb_common::get_time() / 1000
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn keys(value: &Value) -> Vec<&str> {
        let mut keys: Vec<&str> = value.as_object().unwrap().keys().map(String::as_str).collect();
        keys.sort_unstable();
        keys
    }

    #[test]
    fn the_heartbeat_says_controller_and_nothing_of_a_host() {
        let body = body("123456789", "dXVpZA==", Some(heartbeat_sense(23)));
        assert_eq!(keys(&body), ["id", "sense", "uuid"]);
        let sense = &body["sense"];
        assert_eq!(keys(sense), ["app_version", "applied_seq", "caps", "platform", "role", "v"]);
        assert_eq!(sense["role"], "controller");
        assert_eq!(sense["app_version"], 23);
        assert_eq!(sense["platform"], "ios-arm64");
        // No "apply", "update", "password", "wol": the panel sends no order to it.
        assert_eq!(sense["caps"], json!(["logs"]));
    }

    /// The contract with the panel's check of a sign-in from an iPhone.
    #[test]
    fn uuid_and_device_pk_are_the_same_key_in_two_spellings() {
        let mut key = [0xfb, 0xef, 0xff].repeat(10);
        key.extend([1, 2]);
        let names = key_names(&[1; 64], &key).unwrap();
        assert_eq!(names.uuid, "++//++//++//++//++//++//++//++//++//++//AQI=");
        assert_eq!(names.device_pk, "--__--__--__--__--__--__--__--__--__--__AQI");
        assert_eq!((names.uuid.len(), names.device_pk.len()), (44, 43));
        assert_eq!(crate::decode64(&names.uuid).unwrap(), key);
        assert_eq!(URL_SAFE_NO_PAD.decode(&names.device_pk).unwrap(), key);
        // No usable key, no names: the sign-in stops.
        assert_eq!(key_names(&[], &key), None);
        assert_eq!(key_names(&[1; 64], &key[..31]), None);
    }

    #[test]
    fn a_refused_sign_in_is_told_in_plain_words() {
        for text in ["timeout", "Giriş süresi doldu."] {
            assert_eq!(sign_in_refusal(text), "Giriş süresi doldu. Yeniden deneyin.");
        }
        assert!(sign_in_refusal("invalid_request").starts_with("Panel bu telefondan"));
        // The panel's sentence about a refused signature is shown as it is.
        let refused = "iPhone doğrulanamadı. Uygulamayı güncelleyip yeniden giriş yapın.";
        assert_eq!(sign_in_refusal(refused), refused);
        assert_eq!(sign_in_refusal("<html>"), super::super::panel_error::PANEL_UNREACHABLE);
    }

    #[test]
    fn the_heartbeat_can_be_signed() {
        let (_, sk) = hbb_common::sodiumoxide::crypto::sign::gen_keypair();
        let mut sense = heartbeat_sense(23);
        assert!(super::super::report_sig::sign_into_v2(&mut sense, "1", "u", 100, 0, &sk.0));
        assert_eq!(sense["report"]["v"], 2);
        assert_eq!(sense["report"]["ts"], 100);
    }

    #[test]
    fn sysinfo_names_the_platform_and_no_device_details() {
        let sense = sysinfo_sense(23);
        assert_eq!(keys(&sense), ["app_version", "platform", "role", "v"]);
        assert_eq!(sense["platform"], "ios-arm64");
        assert_eq!(sense["role"], "controller");
    }

    #[test]
    fn only_known_parts_of_an_answer_are_read() {
        let answer = parse(
            r#"{"sysinfo":true,"sense_server_time":1700000000,"sense_panel_caps":["logs_v1"],
                "sense_log_request":true,"sense_envelopes":[{}],"strategy":{"x":1},"disconnect":[1]}"#,
        );
        assert_eq!(
            answer,
            Some(Answer {
                sysinfo: true,
                server_time: Some(1_700_000_000),
                panel_caps: Some(vec!["logs_v1".to_owned()]),
                log_request: true,
            })
        );
    }

    #[test]
    fn an_older_panels_answer_changes_nothing() {
        assert_eq!(parse("{}"), Some(Answer::default()));
        for odd in ["", "[]", "null", "SENSE_RETRY", "<html>"] {
            assert_eq!(parse(odd), None, "{odd}");
        }
        let wrong = r#"{"sense_server_time":"x","sense_panel_caps":[1],"sense_log_request":1}"#;
        assert_eq!(parse(wrong), Some(Answer::default()));
    }

    #[test]
    fn a_refusing_panel_is_asked_less_and_less_often() {
        assert_eq!(wait_after(0), EVERY);
        assert_eq!(wait_after(1), Duration::from_secs(5));
        assert_eq!(wait_after(4), Duration::from_secs(60));
        assert_eq!(wait_after(u32::MAX), Duration::from_secs(60));
    }
}
