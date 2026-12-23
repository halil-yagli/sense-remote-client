use std::{
    collections::HashMap,
    sync::{Arc, Mutex},
    time::Duration,
};

#[cfg(not(any(target_os = "ios")))]
use crate::{common::API_LOG_INTERVAL, ui_interface::get_builtin_option, Connection};
use hbb_common::{
    config::{self, Config, LocalConfig},
    log,
    tokio::{self, sync::broadcast, time::Instant},
};
use base::config::keys;
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};

const TIME_HEARTBEAT: Duration = Duration::from_secs(15);
const UPLOAD_SYSINFO_TIMEOUT: Duration = Duration::from_secs(120);
const TIME_CONN: Duration = Duration::from_secs(3);
// Sense Remote (wave 3, panel A7): local option holding the signed report's `ts` reservation.
const SENSE_REPORT_TS: &str = "sense-report-ts";
// Sense Remote (Sürüm 14, #188): retry waits after failed heartbeats in a row (3, 6, 12, then 15 s;
// after `HB_SLOW_AFTER` failures, about 2.5 minutes without the panel, every 60 s). A network
// change seen meanwhile sends one at once (`NETWORK_CHECK_INTERVAL_OFFLINE`).
const HB_RETRY: [Duration; 3] = [
    Duration::from_secs(3),
    Duration::from_secs(6),
    Duration::from_secs(12),
];
const HB_SLOW_AFTER: u32 = 12;
const HB_SLOW: Duration = Duration::from_secs(60);
// Sense Remote (Sürüm 14, #188, KN-1): the `sense` part of a heartbeat (role, health taken from
// the background measurement, registry reads) is waited for at most this long; then the heartbeat
// goes without it (the panel still sees the computer online).
const HB_SENSE_TIMEOUT: Duration = Duration::from_secs(2);
// Sense Remote (Sürüm 14, #188): two ticks further apart than `TIME_CONN` plus this = the
// computer slept (or the process was frozen): a heartbeat goes at once.
const WAKE_GAP: Duration = Duration::from_secs(10);
// Sense Remote (Sürüm 14, #191, P4): how often the logged-in user name is compared (it decides
// whether sysinfo goes again). On macOS reading it starts a child process (`ls -l /dev/console`).
const USERNAME_CHECK: Duration = if cfg!(target_os = "macos") {
    Duration::from_secs(10 * 60)
} else {
    Duration::from_secs(60)
};
// Sense Remote (Sürüm 14, #188): watchdog of the heartbeat loop.
const WATCHDOG_CHECK: Duration = Duration::from_secs(15);
const WATCHDOG_LOG_AFTER: Duration = Duration::from_secs(45);
const WATCHDOG_RESTART_AFTER: Duration = Duration::from_secs(120);

#[cfg(not(any(target_os = "ios")))]
lazy_static::lazy_static! {
    static ref SENDER : Mutex<broadcast::Sender<Vec<i32>>> = Mutex::new(start_hbbs_sync());
    static ref PRO: Arc<Mutex<bool>> = Default::default();
}

#[cfg(not(any(target_os = "ios")))]
pub fn start() {
    let _sender = SENDER.lock().unwrap();
}

#[cfg(not(target_os = "ios"))]
pub fn signal_receiver() -> broadcast::Receiver<Vec<i32>> {
    SENDER.lock().unwrap().subscribe()
}

#[cfg(not(any(target_os = "ios")))]
fn start_hbbs_sync() -> broadcast::Sender<Vec<i32>> {
    let (tx, _rx) = broadcast::channel::<Vec<i32>>(16);
    std::thread::spawn(move || start_hbbs_sync_async());
    return tx;
}

#[derive(Debug, Serialize, Deserialize)]
pub struct StrategyOptions {
    #[serde(default, skip_serializing_if = "HashMap::is_empty")]
    pub config_options: HashMap<String, String>,
    #[serde(default, skip_serializing_if = "HashMap::is_empty")]
    pub extra: HashMap<String, String>,
}

struct InfoUploaded {
    uploaded: bool,
    url: String,
    last_uploaded: Option<Instant>,
    id: String,
    username: Option<String>,
}

impl Default for InfoUploaded {
    fn default() -> Self {
        Self {
            uploaded: false,
            url: "".to_owned(),
            last_uploaded: None,
            id: "".to_owned(),
            username: None,
        }
    }
}

impl InfoUploaded {
    fn uploaded(url: String, id: String, username: String) -> Self {
        Self {
            uploaded: true,
            url,
            last_uploaded: None,
            id,
            username: Some(username),
        }
    }
}

/// Sense Remote (Sürüm 14, #188): wait before the next heartbeat after `failures` failed ones in a
/// row; `TIME_HEARTBEAT` after a good one.
fn hb_wait(failures: u32) -> Duration {
    match failures {
        0 => TIME_HEARTBEAT,
        n if n <= HB_RETRY.len() as u32 => HB_RETRY[n as usize - 1],
        n if n < HB_SLOW_AFTER => TIME_HEARTBEAT,
        _ => HB_SLOW,
    }
}

/// Sense Remote (Sürüm 14, #188): whether a heartbeat goes at this tick. `forced` = a trigger
/// (start, network change, wake, connection opened / closed, "Denetle"). With a session open and
/// the last heartbeat good, every tick (upstream: the panel's disconnect order arrives fast).
fn hb_due(
    last_try: Option<Instant>,
    failures: u32,
    with_conns: bool,
    forced: bool,
    now: Instant,
) -> bool {
    if forced {
        return true;
    }
    let Some(last) = last_try else {
        return true;
    };
    let wait = if with_conns && failures == 0 {
        Duration::ZERO
    } else {
        hb_wait(failures)
    };
    now.saturating_duration_since(last) >= wait
}

/// Sense Remote (Sürüm 14, #188): seconds the computer slept between two ticks, when the gap on
/// the wall clock or on the monotonic clock (one of them stops while asleep, depending on the
/// system) is longer than a tick plus `WAKE_GAP`.
fn slept_secs(wall_gap_s: i64, mono_gap: Duration) -> Option<u64> {
    let gap = (wall_gap_s.max(0) as u64).max(mono_gap.as_secs());
    (gap > (TIME_CONN + WAKE_GAP).as_secs()).then_some(gap)
}

/// Sense Remote (Sürüm 14, #188): only the first success of the process, a recovery after
/// failures, and the first failures of a run (then every tenth) go into the event record.
fn hb_fail_recorded(failures: u32) -> bool {
    failures <= 4 || failures % 10 == 0
}

#[derive(Debug, PartialEq, Eq)]
enum WatchdogVerdict {
    Fine,
    /// The watchdog itself was not running for a while (sleep): wait for the loop's next tick.
    Asleep,
    Log,
    Restart,
}

/// Sense Remote (Sürüm 14, #188): what the watchdog does when the loop has made no progress for
/// `silent` and the watchdog's own checks were `own_gap` apart.
fn watchdog_verdict(silent: Duration, own_gap: Duration) -> WatchdogVerdict {
    if own_gap > WATCHDOG_CHECK + WAKE_GAP {
        WatchdogVerdict::Asleep
    } else if silent >= WATCHDOG_RESTART_AFTER {
        WatchdogVerdict::Restart
    } else if silent >= WATCHDOG_LOG_AFTER {
        WatchdogVerdict::Log
    } else {
        WatchdogVerdict::Fine
    }
}

// Sense Remote (Sürüm 14, #188): last progress of the heartbeat loop (start of a tick and the end
// of every slow step), read by the watchdog.
static LOOP_BEAT: Mutex<Option<std::time::Instant>> = Mutex::new(None);

fn loop_beat() {
    *LOOP_BEAT.lock().unwrap_or_else(|e| e.into_inner()) = Some(std::time::Instant::now());
}

/// Sense Remote (Sürüm 14, #188): a thread that watches the heartbeat loop. Silent for 45 s: one
/// log line and `hb/watchdog`; for 120 s without an open session: the `--server` process exits
/// with the code that makes the service (Windows) / launchd (macOS) start it again, as after a
/// role change. With a session open it only logs (the session matters more than the panel).
#[cfg(not(any(target_os = "ios")))]
fn start_watchdog() {
    let spawned = std::thread::Builder::new()
        .name("sense-hb-watchdog".to_owned())
        .spawn(|| {
            let mut last_check = std::time::Instant::now();
            let mut last_wall = now_s();
            let mut logged = false;
            loop {
                std::thread::sleep(WATCHDOG_CHECK);
                let (now, wall) = (std::time::Instant::now(), now_s());
                let own_gap = now
                    .saturating_duration_since(last_check)
                    .max(Duration::from_secs((wall - last_wall).max(0) as u64));
                (last_check, last_wall) = (now, wall);
                let Some(beat) = *LOOP_BEAT.lock().unwrap_or_else(|e| e.into_inner()) else {
                    continue;
                };
                let silent = now.saturating_duration_since(beat);
                match watchdog_verdict(silent, own_gap) {
                    WatchdogVerdict::Fine => logged = false,
                    WatchdogVerdict::Asleep => {}
                    WatchdogVerdict::Log => {
                        if !logged {
                            logged = true;
                            log::warn!(
                                "Sense Remote: heartbeat_dongu_takildi bosluk_sn={}",
                                silent.as_secs()
                            );
                            crate::sense::diag::kinds::hb_watchdog(silent.as_secs());
                        }
                    }
                    WatchdogVerdict::Restart => {
                        if !Connection::alive_conns().is_empty() || !crate::is_server() {
                            continue;
                        }
                        log::error!(
                            "Sense Remote: heartbeat loop silent for {} s, restarting the server",
                            silent.as_secs()
                        );
                        crate::sense::diag::kinds::hb_watchdog(silent.as_secs());
                        // Let the event writer flush its line first.
                        std::thread::sleep(Duration::from_secs(1));
                        std::process::exit(crate::sense::envelope_apply::restart_exit_code(cfg!(
                            target_os = "macos"
                        )));
                    }
                }
            }
        });
    if let Err(err) = spawned {
        log::error!("Sense Remote: heartbeat watchdog could not start: {err}");
    }
}

// Sense Remote (Sürüm 14, #188, KN-1): one `heartbeat_base` at a time; a hanging one is never
// waited for twice.
static SENSE_BASE_RUNNING: std::sync::atomic::AtomicBool =
    std::sync::atomic::AtomicBool::new(false);

struct SenseBaseGuard;

impl Drop for SenseBaseGuard {
    fn drop(&mut self) {
        SENSE_BASE_RUNNING.store(false, std::sync::atomic::Ordering::SeqCst);
    }
}

/// Sense Remote (Sürüm 14, #188, KN-1): `heartbeat["sense"]` and the stored seq, waited for at
/// most `HB_SENSE_TIMEOUT`; `None` (heartbeat without `sense`) on a time-out or while an earlier
/// one still runs.
#[cfg(not(any(target_os = "ios")))]
async fn sense_heartbeat_base() -> Option<(Value, Option<u64>)> {
    use std::sync::atomic::Ordering;
    if SENSE_BASE_RUNNING.swap(true, Ordering::SeqCst) {
        hbb_common::throttled_log!(
            API_LOG_INTERVAL,
            warn,
            "Sense Remote: heartbeat sense part still running, heartbeat goes without it"
        );
        return None;
    }
    let task = tokio::task::spawn_blocking(|| {
        let _guard = SenseBaseGuard;
        crate::sense::report::heartbeat_base().map(|sense| (sense, sense_stored_seq().ok()))
    });
    match tokio::time::timeout(HB_SENSE_TIMEOUT, task).await {
        Ok(Ok(base)) => base,
        Ok(Err(_)) => None,
        Err(_) => {
            log::warn!(
                "Sense Remote: heartbeat sense part took over {} s, heartbeat goes without it",
                HB_SENSE_TIMEOUT.as_secs()
            );
            None
        }
    }
}

#[cfg(not(any(target_os = "ios")))]
#[tokio::main(flavor = "current_thread")]
async fn start_hbbs_sync_async() {
    // Sense Remote (Sürüm 14, #188): the first tick at once (was 3 s after the start).
    let mut interval =
        crate::rustdesk_interval(tokio::time::interval_at(Instant::now(), TIME_CONN));
    // Sense Remote (Sürüm 14, #191, P3): POST requests of this loop keep their connection.
    crate::common::sense_share_http_clients_on_this_thread();
    let process_start = Instant::now();
    // Sense Remote (update plan 2026-11-21, §3.6): the updater starts with the heartbeat loop
    // (U0: nothing starts yet).
    crate::sense::update::on_server_start();
    let mut st = SyncState {
        last_try: None,
        failures: 0,
        first_success: true,
        health_sent_once: false,
        trigger: Some("baslangic"),
        last_conn_count: 0,
        username_checked: None,
        info_uploaded: InfoUploaded::default(),
        sysinfo_ver: "".to_owned(),
        sense_report: crate::sense::envelope_apply::Report::default(),
        sense_report_ts: None,
        sense_report_reserved: crate::sense::report_sig::parse_reservation(
            &LocalConfig::get_option(SENSE_REPORT_TS),
        ),
    };
    let mut last_tick_end: Option<(Instant, i64)> = None;
    loop_beat();
    start_watchdog();
    crate::sense::power::start();
    loop {
        tokio::select! {
            // Sense Remote (Sürüm 22, Y1-b): one last heartbeat that says so.
            _ = crate::sense::power::going_to_sleep() => {
                loop_beat();
                st.trigger = Some("uyuyor");
                sense_tick(&mut st, process_start).await;
                crate::sense::power::told();
                last_tick_end = Some((Instant::now(), now_s()));
            }
            _ = interval.tick() => {
                loop_beat();
                // Sense Remote (Sürüm 14, #188): a long gap since the last tick = woke from sleep.
                let mut slept = false;
                if let Some((end, end_wall)) = last_tick_end {
                    if let Some(secs) = slept_secs(now_s() - end_wall, end.elapsed()) {
                        log::info!("Sense Remote: sistem.uyandi uyku_sn={secs}");
                        st.trigger = st.trigger.or(Some("uyandi"));
                        // Start the retries from the short wait again.
                        st.failures = 0;
                        slept = true;
                    }
                }
                // Sense Remote (Sürüm 22, Y1-b): a Mac's dark wake is still asleep for the panel.
                if slept {
                    crate::sense::power::awake();
                }
                if slept || crate::sense::power::dark() {
                    let look = tokio::task::spawn_blocking(crate::sense::power::refresh_dark);
                    if look.await.unwrap_or(false) {
                        st.trigger = st.trigger.or(Some("uyandi"));
                    }
                }
                sense_tick(&mut st, process_start).await;
                last_tick_end = Some((Instant::now(), now_s()));
            }
        }
    }
}

/// Sense Remote (Sürüm 14, #188): the loop's state between ticks.
#[cfg(not(any(target_os = "ios")))]
struct SyncState {
    last_try: Option<Instant>,
    failures: u32,
    first_success: bool,
    health_sent_once: bool,
    trigger: Option<&'static str>,
    last_conn_count: usize,
    username_checked: Option<Instant>,
    info_uploaded: InfoUploaded,
    sysinfo_ver: String,
    // Sense Remote: envelope state reported in every heartbeat (`sense.envelope_error`, ...).
    sense_report: crate::sense::envelope_apply::Report,
    // Sense Remote (wave 3, K-R2-3): `ts` of the last signed report, kept strictly increasing.
    sense_report_ts: Option<i64>,
    // Panel A7: stored upper bound of every `ts` sent, so `ts` also increases across restarts.
    sense_report_reserved: Option<i64>,
}

/// One tick of the sync loop. Sense Remote (Sürüm 14, #188): the heartbeat first (sysinfo after
/// it, and only while the panel answers), so a slow sysinfo never delays "online".
#[cfg(not(any(target_os = "ios")))]
async fn sense_tick(st: &mut SyncState, process_start: Instant) {
    let url = heartbeat_url();
    let id = Config::get_id();
    if url.is_empty() {
        *PRO.lock().unwrap() = false;
        return;
    }
    if config::option2bool("stop-service", &Config::get_option("stop-service")) {
        return;
    }
    let conns = Connection::alive_conns();
    if st.info_uploaded.uploaded && (url != st.info_uploaded.url || id != st.info_uploaded.id) {
        st.info_uploaded.uploaded = false;
        *PRO.lock().unwrap() = false;
    }
    // Sense Remote (Sürüm 14, #188, P8): a connection opened or closed -> heartbeat at once
    // ("Meşgul" shows without waiting).
    if conns.len() != st.last_conn_count {
        st.last_conn_count = conns.len();
        st.trigger = st.trigger.or(Some("baglanti"));
    }
    // Sense Remote (Sürüm 14, #188): while the panel does not answer, a changed adapter list
    // (cable back, Wi-Fi back) sends a heartbeat at once instead of after the retry wait.
    if st.failures > 0
        && crate::sense::report::network_quick_check_due()
        && tokio::task::spawn_blocking(crate::sense::report::network_moved)
            .await
            .unwrap_or(false)
    {
        st.trigger = st.trigger.or(Some("ag_degisti"));
        st.failures = 0;
    }
    // Sense Remote (#134): "Denetle" in the app asks the panel at once.
    if crate::sense::update::take_check_now() {
        st.trigger = st.trigger.or(Some("denetle"));
    }
    // Sense Remote (Sürüm 14): a finished health measurement goes at the next tick while someone
    // looks in the panel, and the first one of the process (instead of 15 s later).
    let health_push = crate::sense::report::health_waiting()
        && (crate::sense::health_v2::live() || !st.health_sent_once);
    // Never while the panel does not answer (the retry wait holds then).
    let forced = st.trigger.is_some() || (health_push && st.failures == 0);
    if hb_due(st.last_try, st.failures, !conns.is_empty(), forced, Instant::now()) {
        if let Some(reason) = st.trigger.take() {
            log::info!("Sense Remote: panel.heartbeat_tetik neden={reason}");
        }
        sense_heartbeat(st, &url, &id, &conns, process_start).await;
        loop_beat();
    }
    // Sense Remote (Sürüm 14, #188): sysinfo only while the panel answers heartbeats (a sysinfo
    // that waits for its time-out would only hold the next heartbeat back).
    if st.failures == 0 && st.last_try.is_some() {
        sense_sysinfo(st, &url, &id).await;
        loop_beat();
    }
}

/// The heartbeat of one tick, with its answer handled.
#[cfg(not(any(target_os = "ios")))]
async fn sense_heartbeat(
    st: &mut SyncState,
    url: &str,
    id: &str,
    conns: &[i32],
    process_start: Instant,
) {
    st.last_try = Some(Instant::now());
    let mut v = Value::default();
    v["id"] = json!(id);
    v["uuid"] = json!(crate::encode64(hbb_common::get_uuid()));
    v["ver"] = json!(hbb_common::get_version_number(crate::VERSION));
    if !conns.is_empty() {
        v["conns"] = json!(conns);
    }
    let modified_at = LocalConfig::get_option("strategy_timestamp").parse::<i64>().unwrap_or(0);
    v["modified_at"] = json!(modified_at);
    // Sense Remote: `sense` = role, version, displays hash, health (when a background
    // measurement finished), plus the envelope state (applied_seq, envelope_error, clock_skew_s).
    // Not sent without an installed role.
    // G2-5: `applied_seq` is left out when the stored seq cannot be read.
    // Sense Remote (O8; Sürüm 14, #191): the health pace follows the session and the panel.
    crate::sense::health_v2::set_connected(!conns.is_empty());
    if let Some((mut sense, applied_seq)) = sense_heartbeat_base().await {
        if sense.get("health").is_some() {
            st.health_sent_once = true;
        }
        st.sense_report.extend(&mut sense, applied_seq);
        // Sense Remote (wave 3, K-R2-3 / G2-1): signed with the device key, last.
        // Sense Remote (S4-4): report v2 (health and connection count signed too)
        // when the panel asks for it.
        sense_sign_report(
            &mut sense,
            id,
            &mut st.sense_report_ts,
            &mut st.sense_report_reserved,
            st.sense_report.server_offset_s,
            conns.len(),
        );
        // Sense Remote (update plan 2026-11-21, §3.5): `sense.update`, display only
        // and outside the signed report, so it is added after signing.
        crate::sense::update::extend_heartbeat(&mut sense);
        // Sense Remote (W16): wake orders carried out lately (`wol_done`), also
        // outside the signed report.
        crate::sense::wol::extend_heartbeat(&mut sense);
        // Sense Remote (Sürüm 22, Y1-b): `sense.asleep`, likewise unsigned.
        crate::sense::power::extend_heartbeat(&mut sense);
        // Sense Remote (permanent password plan §3.5): `sense.access`, likewise
        // outside the signed report (the ack signs itself); left out while `None`.
        crate::sense::password::status::extend_heartbeat(&mut sense);
        // Sense Remote (D3c, H1): `sense.loc_rev`, likewise unsigned.
        crate::sense::identity_set::extend_heartbeat(&mut sense);
        // Sense Remote (karar #93): `sense.id_rev`, the panel edit applied here; only
        // for a panel that announces `name_push`.
        crate::sense::identity_set::extend_heartbeat_rev(&mut sense);
        // Sense Remote (Sürüm 11, SRV): `sense.srv` (the stored server list) and
        // `sense.relay_rtt` (relay measurements), likewise unsigned.
        crate::sense::server_list::extend_heartbeat(&mut sense);
        crate::sense::server_select::extend_heartbeat(&mut sense);
        crate::sense::server_select::tick();
        v["sense"] = sense;
    }
    let sent = std::time::Instant::now();
    let clock_sent = crate::sense::actor::clock::counter();
    // Sense Remote (Sürüm 14, #188): with the status, so a 5xx counts as a failure (fast retry);
    // a 4xx means the panel answered.
    let response = match crate::common::post_request_with_status(url.to_owned(), v.to_string(), "")
        .await
    {
        Ok((status, _)) if status >= 500 => Err(format!("http {status}")),
        Ok((_, body)) => Ok(body),
        Err(err) => Err(format!("{err:?}")),
    };
    let ms = sent.elapsed().as_millis() as u64;
    match &response {
        Ok(_) => {
            if st.failures > 0 || st.first_success {
                crate::sense::diag::kinds::hb_sent(ms, st.failures + 1);
            }
            if st.first_success {
                log::info!(
                    "Sense Remote: panel.heartbeat sonuc=ok ilk_basari_ms={} ms={ms}",
                    process_start.elapsed().as_millis()
                );
            } else if st.failures > 0 {
                log::info!(
                    "Sense Remote: panel.heartbeat sonuc=ok ardisik_hata={} ms={ms}",
                    st.failures
                );
            }
            st.first_success = false;
            st.failures = 0;
        }
        Err(err) => {
            st.failures = st.failures.saturating_add(1);
            let next = hb_wait(st.failures).as_secs();
            if hb_fail_recorded(st.failures) {
                let kind = if err.contains("imed out") || err.contains("Timeout") {
                    "zaman_asimi"
                } else if err.starts_with("http ") {
                    "sunucu"
                } else {
                    "baglanti"
                };
                crate::sense::diag::kinds::hb_fail(st.failures, kind, next);
            }
            hbb_common::throttled_log!(
                API_LOG_INTERVAL,
                warn,
                "Heartbeat failed ({} in a row, next in {next} s): {err}",
                st.failures
            );
        }
    }
    let response = response.ok();
    // Sense Remote (D3c, H1): panel reachability and the Host's location list
    // (`sense_locations`) for the Host window.
    crate::sense::identity_set::on_heartbeat_answer(response.as_deref());
    // Sense Remote (karar #93): a name / location edited in the panel is applied to
    // this Host (only when the panel announces `name_push`).
    crate::sense::identity_set::apply_pushed(response.as_deref()).await;
    // Sense Remote: only `sysinfo`, signed `sense_envelopes` and `sense_server_time`
    // are acted on. The unsigned upstream `strategy`, `disconnect` and `modified_at`
    // are never applied (anyone answering in the panel's name could set them).
    if let Some(s) = response {
        if let Some(answer) = crate::sense::envelope_apply::parse_answer(&s) {
            if answer.sysinfo {
                st.info_uploaded.uploaded = false;
                config::Status::set("sysinfo_hash", "".to_owned());
                log::info!("sysinfo required to forcely update");
            }
            if !answer.ignored.is_empty() {
                hbb_common::throttled_log!(
                    API_LOG_INTERVAL,
                    warn,
                    "Sense Remote: heartbeat answer keys not applied: {:?}",
                    answer.ignored
                );
            }
            // Sense Remote (S6): detailed health data only for a panel that takes it.
            // Sürüm 14 (#191): also whether someone looks at this computer in the panel.
            crate::sense::health_v2::set_panel_caps(answer.panel_caps.as_deref());
            // Sense Remote (S4-4): signed report v2 and sysinfo only for a panel that
            // checks them.
            crate::sense::report_sig::set_panel_caps(answer.panel_caps.as_deref());
            // Sense Remote (karar #84): logs go to the panel when it takes them, and
            // when it asks for them.
            crate::sense::log_upload::on_answer(answer.panel_caps.as_deref(), answer.log_request);
            st.sense_report.server_time(answer.server_time, now_s());
            // Sense Remote (Sürüm 21): proofs of incoming Controllers are checked with it.
            crate::sense::actor::clock::learn(answer.server_time, clock_sent);
            sense_handle_envelopes(&answer.envelopes, id, &mut st.sense_report).await;
            // Sense Remote (update plan 2026-11-21, §3.4): hint, release notice and
            // order go to the updater, which verifies them itself.
            crate::sense::update::on_answer(answer.update).await;
            // Sense Remote (Sürüm 9, R1): signed wake order for a computer on this LAN.
            crate::sense::wol::on_answer(&s);
            // Sense Remote (Sürüm 11, SRV): the signed server list, verified there.
            crate::sense::server_list::on_answer(&s);
        }
    }
}

/// Sysinfo of one tick, when it has to go (first time, changed addresses / inventory / user,
/// panel asked). Sense Remote (Sürüm 14, #191, P4): `get_sysinfo` (CPU / memory refresh, user
/// name; a child process on macOS) only when an upload may follow, no longer every 3 s.
#[cfg(not(any(target_os = "ios")))]
async fn sense_sysinfo(st: &mut SyncState, url: &str, id: &str) {
    let info_uploaded = &mut st.info_uploaded;
    // For Windows:
    // We can't skip uploading sysinfo when the username is empty, because the username may
    // always be empty before login. We also need to upload the other sysinfo info.
    //
    // https://github.com/rustdesk/rustdesk/discussions/8031
    // We still need to check the username after uploading sysinfo, because
    // 1. The username may be empty when logining in, and it can be fetched after a while.
    //    In this case, we need to upload sysinfo again.
    // 2. The username may be changed after uploading sysinfo, and we need to upload sysinfo again.
    //
    // The Windows session will switch to the last user session before the restart,
    // so it may be able to get the username before login.
    // But strangely, sometimes we can get the username before login,
    // we may not be able to get the username before login after the next restart.
    // Sense Remote: changed adapters / IP addresses → upload sysinfo again, so the
    // panel shows the current addresses (checked at most once a minute).
    if info_uploaded.uploaded
        && crate::sense::report::network_check_due()
        && tokio::task::spawn_blocking(crate::sense::report::network_changed_since_sysinfo)
            .await
            .unwrap_or(false)
    {
        info_uploaded.uploaded = false;
        log::info!("Sense Remote: network addresses changed, uploading sysinfo again");
    }
    let upload_allowed = info_uploaded
        .last_uploaded
        .map(|x| x.elapsed() >= UPLOAD_SYSINFO_TIMEOUT)
        .unwrap_or(true);
    let username_due = st
        .username_checked
        .map_or(true, |t| t.elapsed() >= USERNAME_CHECK);
    if !upload_allowed || (info_uploaded.uploaded && !username_due) {
        return;
    }
    st.username_checked = Some(Instant::now());
    let mut v = crate::get_sysinfo();
    let sys_username = v["username"].as_str().unwrap_or_default().to_string();
    // Though the username comparison is only necessary on Windows,
    // we still keep the comparison on other platforms for consistency.
    let need_upload =
        !info_uploaded.uploaded || info_uploaded.username.as_ref() != Some(&sys_username);
    if !need_upload {
        return;
    }
    v["version"] = json!(crate::VERSION);
    v["id"] = json!(id);
    v["uuid"] = json!(crate::encode64(hbb_common::get_uuid()));
    let ab_name = Config::get_option(keys::OPTION_PRESET_ADDRESS_BOOK_NAME);
    if !ab_name.is_empty() {
        v[keys::OPTION_PRESET_ADDRESS_BOOK_NAME] = json!(ab_name);
    }
    let ab_tag = Config::get_option(keys::OPTION_PRESET_ADDRESS_BOOK_TAG);
    if !ab_tag.is_empty() {
        v[keys::OPTION_PRESET_ADDRESS_BOOK_TAG] = json!(ab_tag);
    }
    let ab_alias = Config::get_option(keys::OPTION_PRESET_ADDRESS_BOOK_ALIAS);
    if !ab_alias.is_empty() {
        v[keys::OPTION_PRESET_ADDRESS_BOOK_ALIAS] = json!(ab_alias);
    }
    let ab_password = Config::get_option(keys::OPTION_PRESET_ADDRESS_BOOK_PASSWORD);
    if !ab_password.is_empty() {
        v[keys::OPTION_PRESET_ADDRESS_BOOK_PASSWORD] = json!(ab_password);
    }
    let ab_note = Config::get_option(keys::OPTION_PRESET_ADDRESS_BOOK_NOTE);
    if !ab_note.is_empty() {
        v[keys::OPTION_PRESET_ADDRESS_BOOK_NOTE] = json!(ab_note);
    }
    let username = get_builtin_option(keys::OPTION_PRESET_USERNAME);
    if !username.is_empty() {
        v[keys::OPTION_PRESET_USERNAME] = json!(username);
    }
    let strategy_name = get_builtin_option(keys::OPTION_PRESET_STRATEGY_NAME);
    if !strategy_name.is_empty() {
        v[keys::OPTION_PRESET_STRATEGY_NAME] = json!(strategy_name);
    }
    let device_group_name = get_builtin_option(keys::OPTION_PRESET_DEVICE_GROUP_NAME);
    if !device_group_name.is_empty() {
        v[keys::OPTION_PRESET_DEVICE_GROUP_NAME] = json!(device_group_name);
    }
    let device_username = Config::get_option(keys::OPTION_PRESET_DEVICE_USERNAME);
    if !device_username.is_empty() {
        v["username"] = json!(device_username);
    }
    let device_name = Config::get_option(keys::OPTION_PRESET_DEVICE_NAME);
    if !device_name.is_empty() {
        v["hostname"] = json!(device_name);
    }
    let note = Config::get_option(keys::OPTION_PRESET_NOTE);
    if !note.is_empty() {
        v[keys::OPTION_PRESET_NOTE] = json!(note);
    }
    // Sense Remote: role, Sense version, platform, displays, network addresses.
    // Measuring blocks (DXGI, adapters), so off the async loop.
    if let Ok(Some(mut sense)) =
        tokio::task::spawn_blocking(crate::sense::report::sysinfo_ext).await
    {
        // Sense Remote (security review S4-4): signed with the device key when
        // the panel asks for it (inventory and addresses only from this computer).
        if crate::sense::report_sig::panel_signed_ingest() {
            sense_sign_sysinfo(
                &mut sense,
                id,
                &mut st.sense_report_ts,
                &mut st.sense_report_reserved,
                st.sense_report.server_offset_s,
            );
        }
        v["sense"] = sense;
    }
    let v = v.to_string();
    let mut hash = "".to_owned();
    if crate::is_public(url) {
        use sha2::{Digest, Sha256};
        let mut hasher = Sha256::new();
        hasher.update(url.as_bytes());
        hasher.update(&v.as_bytes());
        let res = hasher.finalize();
        hash = hbb_common::base64::encode(&res[..]);
        let old_hash = config::Status::get("sysinfo_hash");
        let ver = config::Status::get("sysinfo_ver"); // sysinfo_ver is the version of sysinfo on server's side
        if hash == old_hash {
            // When the api doesn't exist, Ok("") will be returned in test.
            let samever =
                match crate::post_request(url.replace("heartbeat", "sysinfo_ver"), "".to_owned(), "")
                    .await
                {
                    Ok(x) => {
                        st.sysinfo_ver = x.clone();
                        *PRO.lock().unwrap() = true;
                        x == ver
                    }
                    _ => {
                        false // to make sure Pro can be assigned in below post for old
                              // hbbs pro not supporting sysinfo_ver, use false for ensuring
                    }
                };
            if samever {
                *info_uploaded = InfoUploaded::uploaded(url.to_owned(), id.to_owned(), sys_username);
                log::info!("sysinfo not changed, skip upload");
                return;
            }
        }
    }
    match crate::post_request(url.replace("heartbeat", "sysinfo"), v, "").await {
        Ok(x) => {
            if x == "SYSINFO_UPDATED" {
                *info_uploaded = InfoUploaded::uploaded(url.to_owned(), id.to_owned(), sys_username);
                log::info!("sysinfo updated");
                if !hash.is_empty() {
                    config::Status::set("sysinfo_hash", hash);
                    config::Status::set("sysinfo_ver", st.sysinfo_ver.clone());
                }
                *PRO.lock().unwrap() = true;
            } else if x == "ID_NOT_FOUND" {
                info_uploaded.last_uploaded = None; // next heartbeat will upload sysinfo again
            } else {
                info_uploaded.last_uploaded = Some(Instant::now());
            }
        }
        _ => {
            info_uploaded.last_uploaded = Some(Instant::now());
        }
    }
}

// Sense Remote (wave 3, K-R2-3 / G2-1): signs `sense`'s state fields with RustDesk's own device
// key (the panel has its public key from the enrolment). No key or no `applied_seq` -> no report;
// the panel then ignores the state fields. The secret key is never logged.
// `ts` increases strictly, also across restarts: the reservation is stored before a report with
// a higher `ts` is sent (panel A7: replayed / future reports are ignored).
#[cfg(not(any(target_os = "ios")))]
fn sense_sign_report(
    sense: &mut Value,
    id: &str,
    last_ts: &mut Option<i64>,
    reserved: &mut Option<i64>,
    server_offset_s: Option<i64>,
    conn_count: usize,
) {
    let ts = sense_next_report_ts(last_ts, reserved, server_offset_s);
    let uuid = crate::encode64(hbb_common::get_uuid());
    let (secret_key, public_key) = Config::get_key_pair();
    // Sense Remote (K3-2): the public key once per run, to compare with the registration log
    // and the panel's `device_pk` at the first device test (public; the secret key is not).
    static KEY_LOGGED: std::sync::Once = std::sync::Once::new();
    KEY_LOGGED.call_once(|| {
        log::info!(
            "Sense Remote: signing reports for {id} with device key {}",
            crate::sense::identity::public_key_label(&public_key)
        )
    });
    // Sense Remote (S4-4): v2 while the panel asks for signed ingest, else v1 as before.
    let signed = if crate::sense::report_sig::panel_signed_ingest() {
        crate::sense::report_sig::sign_into_v2(sense, id, &uuid, ts, conn_count, &secret_key)
    } else {
        crate::sense::report_sig::sign_into(sense, id, &uuid, ts, &secret_key)
    };
    if signed {
        *last_ts = Some(ts);
    } else {
        hbb_common::throttled_log!(
            API_LOG_INTERVAL,
            warn,
            "Sense Remote: heartbeat report not signed (no device key or no applied_seq)"
        );
    }
}

// Sense Remote: `ts` of the next signed report or sysinfo. One strictly increasing series for
// both (the panel keeps a separate last `ts` for each). The reservation is stored before use.
#[cfg(not(any(target_os = "ios")))]
fn sense_next_report_ts(
    last_ts: &Option<i64>,
    reserved: &mut Option<i64>,
    server_offset_s: Option<i64>,
) -> i64 {
    // Sense Remote (G3-6): a reservation beyond the panel's `future` limit is dropped.
    let (ts, reservation) = crate::sense::report_sig::next_ts_checked(
        *last_ts,
        *reserved,
        now_s(),
        server_offset_s,
    );
    if let Some(reservation) = reservation {
        LocalConfig::set_option(SENSE_REPORT_TS.to_owned(), reservation.to_string());
        *reserved = Some(reservation);
    }
    ts
}

// Sense Remote (security review S4-4): signs the sysinfo extension with the device key
// (`sense.report`). Without a key it goes unsigned; the panel then keeps the last signed
// inventory and addresses of a computer that signs. The secret key is never logged.
#[cfg(not(any(target_os = "ios")))]
fn sense_sign_sysinfo(
    sense: &mut Value,
    id: &str,
    last_ts: &mut Option<i64>,
    reserved: &mut Option<i64>,
    server_offset_s: Option<i64>,
) {
    let ts = sense_next_report_ts(last_ts, reserved, server_offset_s);
    let uuid = crate::encode64(hbb_common::get_uuid());
    let (secret_key, _) = Config::get_key_pair();
    if crate::sense::report_sig::sign_sysinfo_into(sense, id, &uuid, ts, &secret_key) {
        *last_ts = Some(ts);
    } else {
        hbb_common::throttled_log!(
            API_LOG_INTERVAL,
            warn,
            "Sense Remote: sysinfo not signed (no device key)"
        );
    }
}

// Sense Remote: local clock, Unix seconds (envelope validity uses only this, plan R8).
fn now_s() -> i64 {
    hbb_common::get_time() / 1000
}

// Sense Remote: verifies and applies the envelopes of one heartbeat answer, in order (the panel
// sends at most one). Only a verified envelope on a platform that applies them reaches
// `sense_apply`; every rejection goes to the next heartbeat's `envelope_error`. The registry reads
// and writes run off the async loop (K2-7).
#[cfg(not(any(target_os = "ios", target_os = "macos")))]
async fn sense_handle_envelopes(
    envelopes: &[Value],
    id: &str,
    report: &mut crate::sense::envelope_apply::Report,
) {
    for item in envelopes {
        let (item, id) = (item.clone(), id.to_owned());
        let Ok((last_seq, now, result)) =
            tokio::task::spawn_blocking(move || sense_check_and_apply(&item, &id)).await
        else {
            continue;
        };
        match result {
            Ok(seq) => {
                report.applied();
                log::info!("Sense Remote: panel envelope {seq} applied");
            }
            Err(rejection) => sense_note_rejection(report, rejection, last_seq, now),
        }
    }
}

// Sense Remote: the seq this process checks envelopes against and reports as `applied_seq`.
// Windows: the stored seq (this process writes it itself).
#[cfg(not(any(target_os = "ios", target_os = "macos")))]
fn sense_stored_seq() -> Result<u64, String> {
    crate::sense::envelope_seq::read_last_seq()
}

// Sense Remote (security review G4-2): on macOS the daemon stores the seq, possibly before this
// process has carried the envelope out (answer lost). So this process reports the seq it has
// followed, never more than the daemon's: the panel keeps sending the envelope until this
// process caught up too. Starts at the daemon's seq (the config was synced from root at start).
#[cfg(target_os = "macos")]
static SENSE_FOLLOWED: Mutex<Option<crate::sense::mac_apply::Followed>> = Mutex::new(None);

#[cfg(target_os = "macos")]
fn sense_stored_seq() -> Result<u64, String> {
    let root_seq = crate::sense::envelope_seq::read_last_seq()?;
    let mut followed = SENSE_FOLLOWED.lock().unwrap();
    let followed = followed.get_or_insert_with(|| crate::sense::mac_apply::Followed {
        seq: root_seq,
        role: crate::sense::installed_role(),
    });
    Ok(followed.reported(root_seq))
}

// Sense Remote: a rejection for the next heartbeat's `envelope_error`. Only the reason and the
// seq are logged, never the envelope.
#[cfg(not(any(target_os = "ios")))]
fn sense_note_rejection(
    report: &mut crate::sense::envelope_apply::Report,
    rejection: crate::sense::envelope::Rejection,
    last_seq: u64,
    now: i64,
) {
    let (reason, seq) = (rejection.reason, rejection.seq);
    if report.rejected(rejection, last_seq, now) {
        // The panel resends a pending envelope with every heartbeat.
        hbb_common::throttled_log!(
            API_LOG_INTERVAL,
            warn,
            "Sense Remote: panel envelope rejected: {} (seq {seq:?})",
            reason.as_str()
        );
    }
}

// Sense Remote (Mac M5, plan 2026-11-21 §3.3): on macOS this process is the session user and
// can not write the root-owned state; the root daemon applies. Order: own check (so a rejection
// is reported with `k` and `seq`, and garbage never reaches the daemon) -> the envelopes that
// passed go to the daemon in one call, as text -> the daemon verifies each one again with its
// own data and stores settings, role and seq -> only for what it reports as applied this
// process follows (own settings copy, disconnect, in-process role). Daemon not reachable or no
// answer: nothing is applied here, `apply_failed`, and `applied_seq` stays where it was
// (`sense_stored_seq`), so the panel sends the envelope again; the daemon then answers "applied"
// for the one it already stored and this process catches up (G4-2).
#[cfg(target_os = "macos")]
async fn sense_handle_envelopes(
    envelopes: &[Value],
    id: &str,
    report: &mut crate::sense::envelope_apply::Report,
) {
    use crate::sense::mac_apply;
    if envelopes.is_empty() {
        return;
    }
    let (items, own_id) = (envelopes.to_vec(), id.to_owned());
    let Ok((last_seq, now, checks)) = tokio::task::spawn_blocking(move || {
        let mut seen = (0, now_s());
        let checks: Vec<_> = items
            .iter()
            .map(|item| {
                let (last_seq, now, result) = sense_check(item, &own_id);
                seen = (last_seq, now);
                result.map(|verified| (verified, item.to_string()))
            })
            .collect();
        (seen.0, seen.1, checks)
    })
    .await
    else {
        return;
    };
    let mut passed = Vec::new();
    for check in checks {
        match check {
            Ok(pair) => passed.push(pair),
            Err(rejection) => sense_note_rejection(report, rejection, last_seq, now),
        }
    }
    if passed.is_empty() {
        return;
    }
    let forwarded: Vec<(String, u64)> = passed
        .iter()
        .map(|(verified, _)| (verified.k.clone(), verified.seq))
        .collect();
    let raw: Vec<String> = passed.iter().map(|(_, raw)| raw.clone()).collect();
    let answer = mac_apply::request_daemon(raw).await;
    if answer.is_none() {
        hbb_common::throttled_log!(
            API_LOG_INTERVAL,
            warn,
            "Sense Remote: the daemon did not answer, panel envelope not applied"
        );
    }
    let results = mac_apply::settle(&forwarded, answer.as_deref());
    for ((verified, _), result) in passed.into_iter().zip(results) {
        match result {
            Ok(applied) => {
                report.applied();
                log::info!(
                    "Sense Remote: panel envelope {} applied by the daemon",
                    applied.seq
                );
                tokio::task::spawn_blocking(move || sense_follow_daemon(&verified, applied))
                    .await
                    .ok();
            }
            Err(rejection) => sense_note_rejection(report, rejection, last_seq, now),
        }
    }
}

// Sense Remote (Mac M5): what this process does after the daemon applied an envelope. The
// settings are the ones of the envelope this process verified itself (the daemon wrote the same
// into the root config; the existing config sync keeps both equal); disconnect ids and the role
// are the daemon's. Only after the settings are set here the envelope counts as followed
// (`applied_seq`, G4-2).
#[cfg(target_os = "macos")]
fn sense_follow_daemon(
    verified: &crate::sense::envelope::Verified,
    applied: crate::sense::mac_apply::AppliedByDaemon,
) {
    use crate::sense::{envelope_apply, mac_apply};
    let options = mac_apply::applicable_options(&verified.body.config_options, true);
    if let Err(err) = sense_set_envelope_options(options.into_iter().collect()) {
        log::error!(
            "Sense Remote: settings of envelope {} not set here: {err}",
            applied.seq
        );
        return;
    }
    // Sense Remote (Sürüm 12, FAV-Ç): the approved custom shortcuts of this envelope.
    crate::sense::shortcuts::custom::set_from_envelope(verified.body.sense_shortcuts.as_deref());
    if !applied.disconnect.is_empty() {
        SENDER.lock().unwrap().send(applied.disconnect.clone()).ok();
    }
    // The role this process ran with until now (not the state file's: the daemon has already
    // written the new one there).
    let before = SENSE_FOLLOWED
        .lock()
        .unwrap()
        .as_mut()
        .and_then(|followed| followed.follow(&applied));
    if let Some(role) = applied.role {
        crate::sense::apply_role(Some(role));
        log::info!("Sense Remote: role changed to {}", role.as_str());
        if envelope_apply::restart_needed(before, role) && crate::is_server() {
            sense_restart_server();
        }
    }
}

// Sense Remote: one envelope, blocking (registry). Returns (stored seq or 0, local time, result).
#[cfg(not(any(target_os = "ios", target_os = "macos")))]
fn sense_check_and_apply(
    item: &Value,
    id: &str,
) -> (u64, i64, Result<u64, crate::sense::envelope::Rejection>) {
    use crate::sense::envelope;
    let (last_seq, now, checked) = sense_check(item, id);
    let result = checked.and_then(|verified| {
        sense_apply(&verified)
            .map(|()| verified.seq)
            .map_err(|reason| envelope::Rejection {
                reason,
                k: Some(verified.k.clone()),
                seq: Some(verified.seq),
            })
    });
    (last_seq, now, result)
}

// Sense Remote: this process's own check of one envelope, blocking (registry / state file).
// Returns (stored seq or 0, local time, verified envelope or rejection).
#[cfg(not(any(target_os = "ios")))]
fn sense_check(
    item: &Value,
    id: &str,
) -> (
    u64,
    i64,
    Result<crate::sense::envelope::Verified, crate::sense::envelope::Rejection>,
) {
    use crate::sense::{envelope, envelope_apply, envelope_keys};
    // G2-5: an unreadable counter is not 0; the envelope is then refused (`check_stored`).
    let stored = sense_stored_seq();
    if let Err(err) = &stored {
        log::error!("Sense Remote: reading the envelope seq failed: {err}");
    }
    let last_seq = stored.as_ref().map_or(0, |seq| *seq);
    let now = now_s();
    let iss = envelope::expected_issuer();
    let duuid = crate::encode64(hbb_common::get_uuid());
    let expect = envelope::Expect {
        iss: &iss,
        did: id,
        duuid: &duuid,
        now_s: now,
        last_seq,
    };
    let result = envelope_apply::check_stored(
        item,
        envelope_keys::trusted_keys(),
        &expect,
        envelope_apply::APPLIES,
        stored.is_ok(),
    );
    (last_seq, now, result)
}

// Sense Remote: writes the settings of a verified envelope into this process's `Config`. Shared
// by the Windows apply (`SenseApplySteps`) and, on macOS, the root daemon (`mac_apply`) and the
// user process following it.
#[cfg(not(any(target_os = "ios")))]
pub(crate) fn sense_set_envelope_options(options: HashMap<String, String>) -> Result<(), String> {
    // Sense Remote (Sürüm 9, K27): remember which optional Host settings this envelope carries, so
    // one the panel stopped managing is unlocked in the app (it keeps its last value).
    let marker = crate::sense::envelope::managed_ext_marker(&options.clone().into_iter().collect());
    let mut options = options;
    options.insert(crate::sense::envelope::OPTION_MANAGED_EXT.to_owned(), marker);
    // Sense Remote (Sürüm 9, paket A, R8): the panel's audio choice becomes RustDesk options.
    let options: HashMap<String, String> = crate::sense::envelope_apply::host_options(
        &options.into_iter().collect(),
        crate::common::get_default_sound_input,
    )
    .into_iter()
    .collect();
    let options = merge_config_options(options);
    // The allow list has no authentication key, so this never changes 2FA / trusted
    // devices; refuse rather than take upstream's async authentication path.
    if crate::trusted_devices::config::changes_authentication(&options) {
        return Err("envelope would change authentication settings".to_owned());
    }
    // Sense Remote (Sürüm 9, paket A, R8, R10): `ipc` restarts these services when the settings
    // window changes the same options; an envelope writes `Config` directly, so it does the same.
    let audio_before = Config::get_option(crate::sense::envelope::OPTION_AUDIO_INPUT);
    let udp_before = Config::get_option(keys::OPTION_DISABLE_UDP);
    Config::set_options(options);
    if audio_before != Config::get_option(crate::sense::envelope::OPTION_AUDIO_INPUT) {
        crate::audio_service::restart();
    }
    if udp_before != Config::get_option(keys::OPTION_DISABLE_UDP) {
        crate::rendezvous_mediator::RendezvousMediator::restart();
    }
    Ok(())
}

// Sense Remote: the HKLM / `Config` side of `envelope_apply::apply_steps` (K2-2, G2-6).
#[cfg(not(any(target_os = "ios", target_os = "macos")))]
struct SenseApplySteps {
    options: HashMap<String, String>,
    seq: u64,
}

#[cfg(not(any(target_os = "ios", target_os = "macos")))]
impl crate::sense::envelope_apply::ApplySteps for SenseApplySteps {
    type Snapshot = HashMap<String, String>;

    fn check_writable(&mut self) -> Result<(), String> {
        crate::sense::envelope_seq::check_writable().map_err(|err| format!("{err:?}"))
    }

    fn snapshot(&mut self) -> HashMap<String, String> {
        Config::get_options()
    }

    fn set_options(&mut self) -> Result<(), String> {
        sense_set_envelope_options(self.options.clone())
    }

    fn restore_options(&mut self, snapshot: HashMap<String, String>) {
        Config::set_options(snapshot);
    }

    fn store_role(&mut self, role: crate::sense::SenseRole) -> Result<(), String> {
        crate::sense::store_role(role)
    }

    fn store_seq(&mut self) -> Result<(), String> {
        crate::sense::envelope_seq::store_last_seq(self.seq).map_err(|err| format!("{err:?}"))
    }
}

// Sense Remote: applies a verified envelope. Settings -> role (HKLM) -> `EnvelopeSeq`, all or
// nothing (`envelope_apply::apply_steps`); only then disconnect and the in-process role. A failed
// apply leaves the computer as it was and is retried with the panel's next envelope.
// Sense Remote (Mac M5): not on macOS; there the root daemon applies (`sense_handle_envelopes`).
#[cfg(not(any(target_os = "ios", target_os = "macos")))]
fn sense_apply(
    verified: &crate::sense::envelope::Verified,
) -> Result<(), crate::sense::envelope::Reason> {
    use crate::sense::envelope_apply;
    let installed = crate::sense::installed_role();
    let new_role = envelope_apply::role_change(installed, verified.body.sense_role)?;
    // Allow list already checked; the upstream block list stays as defence in depth.
    let mut steps = SenseApplySteps {
        options: verified.body.config_options.clone().into_iter().collect(),
        seq: verified.seq,
    };
    envelope_apply::apply_steps(&mut steps, installed, new_role)?;
    // Sense Remote (Sürüm 12, FAV-Ç): the approved custom shortcuts of this envelope.
    crate::sense::shortcuts::custom::set_from_envelope(verified.body.sense_shortcuts.as_deref());
    if let Some(ids) = &verified.body.disconnect {
        let conns: Vec<i32> = ids.iter().filter_map(|id| i32::try_from(*id).ok()).collect();
        if !conns.is_empty() {
            SENDER.lock().unwrap().send(conns).ok();
        }
    }
    if let Some(role) = new_role {
        // This process now; the tray / UI processes read the stored role at their next start
        // (K2-6, deferred: see the PR).
        crate::sense::apply_role(Some(role));
        log::info!("Sense Remote: role changed to {}", role.as_str());
        // Sense Remote (wave 3, K-ROL-2): into or out of Controller, listening has to start or
        // stop; `--server` decides that only at start, so it exits and the Windows service
        // starts it again with the stored role (role and seq are already in HKLM).
        if envelope_apply::restart_needed(installed, role) && crate::is_server() {
            sense_restart_server();
        }
    }
    Ok(())
}

// Sense Remote (K-ROL-2): ends the `--server` process shortly after a role change, so the
// service (`run_service`: relaunch when the process has exited) starts it with the new role.
// Sense Remote (Mac M5): on macOS launchd starts the agent again, but only after an exit that is
// not 0 (`envelope_apply::restart_exit_code`); role and seq are already in the state file.
#[cfg(not(any(target_os = "ios")))]
fn sense_restart_server() {
    log::info!("Sense Remote: role change needs a server restart");
    std::thread::spawn(|| {
        std::thread::sleep(std::time::Duration::from_secs(2));
        std::process::exit(crate::sense::envelope_apply::restart_exit_code(cfg!(
            target_os = "macos"
        )));
    });
}

fn heartbeat_url() -> String {
    let url = crate::common::get_api_server(
        Config::get_option("api-server"),
        Config::get_option("custom-rendezvous-server"),
    );
    if url.is_empty() || crate::is_public(&url) {
        return "".to_owned();
    }
    format!("{}/api/heartbeat", url)
}

const BLOCKED_CONFIG_OPTIONS: &[&str] = &[
    // Server endpoints and trust.
    keys::OPTION_CUSTOM_RENDEZVOUS_SERVER,
    "rendezvous-servers",
    keys::OPTION_API_SERVER,
    keys::OPTION_RELAY_SERVER,
    keys::OPTION_KEY,
    keys::OPTION_ICE_SERVERS,
    // Transport security.
    keys::OPTION_ALLOW_INSECURE_TLS_FALLBACK,
    keys::OPTION_ALLOW_WEBSOCKET,
    keys::OPTION_WEBSOCKET_PORT,
    // Authentication and credentials.
    "2fa",
    "bot",
    keys::OPTION_PRESET_ADDRESS_BOOK_PASSWORD,
    keys::OPTION_ENABLE_TRUSTED_DEVICES,
    keys::OPTION_TRUSTED_DEVICE_EXPIRATION,
    // Deployment and address book metadata.
    keys::OPTION_PRESET_ADDRESS_BOOK_NAME,
    keys::OPTION_PRESET_ADDRESS_BOOK_TAG,
    keys::OPTION_PRESET_ADDRESS_BOOK_ALIAS,
    keys::OPTION_PRESET_ADDRESS_BOOK_NOTE,
    keys::OPTION_PRESET_DEVICE_NAME,
    keys::OPTION_PRESET_DEVICE_USERNAME,
    keys::OPTION_PRESET_NOTE,
    // Recording location and service state.
    keys::OPTION_WINDOWS_SERVICE_VIDEO_SAVE_DIRECTORY,
    "stop-service",
    "reg_recovery",
];

fn filter_config_options(options: &mut HashMap<String, String>) {
    let rejected: Vec<_> = BLOCKED_CONFIG_OPTIONS
        .iter()
        .copied()
        .filter(|key| options.contains_key(*key))
        .collect();
    if !rejected.is_empty() {
        hbb_common::throttled_log!(
            crate::common::API_LOG_INTERVAL,
            warn,
            "Rejected heartbeat strategy options: {rejected:?}"
        );
    }
    options.retain(|key, _| !BLOCKED_CONFIG_OPTIONS.contains(&key.as_str()));
}

// Sense Remote: the synchronous part of `handle_config_options` (block list + merge into the
// current options), shared with the envelope apply (`SenseApplySteps::set_options`).
fn merge_config_options(mut config_options: HashMap<String, String>) -> HashMap<String, String> {
    filter_config_options(&mut config_options);
    let mut options = Config::get_options();
    let default_settings = config::DEFAULT_SETTINGS.read().unwrap().clone();
    config_options
        .iter()
        .map(|(k, v)| {
            // Priority: user config > default advanced options.
            // Only when default advanced options are also empty, remove user option (fallback to built-in default);
            // otherwise insert an empty value so user config remains present.
            if v.is_empty() && default_settings.get(k).map_or("", |v| v).is_empty() {
                options.remove(k);
            } else {
                options.insert(k.to_string(), v.to_string());
            }
        })
        .count();
    options
}

// Sense Remote: no caller any more (plain heartbeat `strategy` is never applied; envelopes go
// through `SenseApplySteps`). Kept to stay close to upstream.
#[allow(dead_code)]
async fn handle_config_options(
    config_options: HashMap<String, String>,
) -> hbb_common::ResultType<()> {
    let options = merge_config_options(config_options);
    if crate::trusted_devices::config::changes_authentication(&options) {
        let current = Config::get_options();
        let mut non_auth_options = options.clone();
        for key in [
            "2fa",
            keys::OPTION_ENABLE_TRUSTED_DEVICES,
            keys::OPTION_TRUSTED_DEVICE_EXPIRATION,
        ] {
            match current.get(key) {
                Some(value) => {
                    non_auth_options.insert(key.to_owned(), value.clone());
                }
                None => {
                    non_auth_options.remove(key);
                }
            }
        }
        // Authentication update failures must not block unrelated strategy options.
        Config::set_options(non_auth_options);
        return crate::trusted_devices::config::update_options(options).await;
    }
    Config::set_options(options);
    Ok(())
}

#[allow(unused)]
#[cfg(not(any(target_os = "ios")))]
pub fn is_pro() -> bool {
    PRO.lock().unwrap().clone()
}

// Fire-and-forget by design: the switch flow must not block on this POST.
// If the device clock is outside the server's accepted window, the server
// returns its current Unix time and this task re-signs and retries once.
#[cfg(feature = "flutter")]
#[cfg(not(any(target_os = "android", target_os = "ios")))]
pub fn register_switch_grant(switch_uuid: String) {
    tokio::spawn(async move {
        let api_server = crate::ui_interface::get_api_server();
        if api_server.is_empty() || crate::is_public(&api_server) {
            return;
        }
        use hbb_common::sodiumoxide::crypto::{hash::sha256, sign};
        let switch_code = crate::encode64(sha256::hash(switch_uuid.as_bytes()).0);
        let switch_code_verifier = switch_code_verifier(&switch_code);
        let timestamp = (hbb_common::get_time() / 1000).to_string();
        let id = Config::get_id();
        let kp = Config::get_key_pair();
        let Some(sk) = sign::SecretKey::from_slice(&kp.0) else {
            log::error!("Failed to register switch grant: no device key");
            return;
        };
        let url = format!("{}/api/switch-grant", api_server);
        let mut timestamp = timestamp;
        for attempt in 0..2 {
            let signature = sign::sign_detached(
                &switch_grant_signed_msg(&id, &switch_code_verifier, &timestamp),
                &sk,
            );
            let body = json!({
                "id": &id,
                "switch_code_verifier": &switch_code_verifier,
                "timestamp": &timestamp,
                "signature": crate::encode64(signature.to_bytes()),
            })
            .to_string();
            let response = match crate::post_request(url.clone(), body, "").await {
                Ok(response) => response,
                Err(e) => {
                    log::error!("Failed to register switch grant: {}", e);
                    return;
                }
            };
            let response = match serde_json::from_str::<Value>(&response) {
                Ok(response) => response,
                Err(e) => {
                    log::error!("Failed to register switch grant: invalid response: {}", e);
                    return;
                }
            };
            match response.get("accepted").and_then(Value::as_bool) {
                Some(true) => return,
                Some(false) => {}
                None => {
                    log::error!("Failed to register switch grant: missing accepted response");
                    return;
                }
            }
            let Some(server_time) = response["server_time"].as_i64() else {
                log::error!("Failed to register switch grant: rejected by server");
                return;
            };
            if attempt == 0 {
                log::warn!("Switch grant timestamp rejected, retrying with server time");
                timestamp = server_time.to_string();
            } else {
                log::error!("Failed to register switch grant after retrying with server time");
            }
        }
    });
}

#[cfg(feature = "flutter")]
#[cfg(not(any(target_os = "android", target_os = "ios")))]
fn switch_code_verifier(switch_code: &str) -> String {
    use hbb_common::sodiumoxide::crypto::hash::sha256;

    let prefix = b"switch-grant-verifier\0";
    let mut msg = Vec::with_capacity(prefix.len() + switch_code.len());
    msg.extend_from_slice(prefix);
    msg.extend_from_slice(switch_code.as_bytes());
    crate::encode64(sha256::hash(&msg).0)
}

#[cfg(feature = "flutter")]
#[cfg(not(any(target_os = "android", target_os = "ios")))]
fn switch_grant_signed_msg(id: &str, switch_code_verifier: &str, timestamp: &str) -> Vec<u8> {
    let mut msg =
        Vec::with_capacity(13 + id.len() + 1 + switch_code_verifier.len() + 1 + timestamp.len());
    msg.extend_from_slice(b"switch-grant\0");
    msg.extend_from_slice(id.as_bytes());
    msg.push(0);
    msg.extend_from_slice(switch_code_verifier.as_bytes());
    msg.push(0);
    msg.extend_from_slice(timestamp.as_bytes());
    msg
}

#[cfg(all(
    test,
    feature = "flutter",
    not(any(target_os = "android", target_os = "ios"))
))]
mod tests {
    use super::{switch_code_verifier, switch_grant_signed_msg};

    #[test]
    fn test_switch_code_verifier_is_not_raw_switch_code() {
        let switch_code = "code-abc";
        let verifier = switch_code_verifier(switch_code);
        assert_ne!(verifier, switch_code);
        assert_eq!(verifier, switch_code_verifier(switch_code));
        assert_eq!(
            verifier,
            "dMIn3uiPe77XodFB5IKi7PrKJ7l7+zVquNn0ObSaHQc="
        );
    }

    #[test]
    fn test_switch_grant_signed_msg_layout() {
        let expected: Vec<u8> = [
            &b"switch-grant\0"[..],
            b"id1",
            b"\0",
            b"c1",
            b"\0",
            b"1700000000",
        ]
        .concat();
        assert_eq!(switch_grant_signed_msg("id1", "c1", "1700000000"), expected);
    }
}

#[cfg(test)]
mod strategy_tests {
    use super::{filter_config_options, HashMap};

    #[test]
    fn strategy_cannot_replace_or_clear_server_trust_and_credentials() {
        for value in ["attacker", "Y", "N", ""] {
            let mut options = [
                "custom-rendezvous-server",
                "rendezvous-servers",
                "api-server",
                "relay-server",
                "key",
                "ice-servers",
                "allow-insecure-tls-fallback",
                "allow-websocket",
                "websocket-port",
                "2fa",
                "bot",
                "preset-address-book-password",
                "enable-trusted-devices",
                "trusted-device-expiration-days",
                "preset-address-book-name",
                "preset-address-book-tag",
                "preset-address-book-alias",
                "preset-address-book-note",
                "preset-device-name",
                "preset-device-username",
                "preset-note",
                "windows-service-video-save-directory",
                "stop-service",
                "reg_recovery",
            ]
            .into_iter()
            .map(|key| (key.to_owned(), value.to_owned()))
            .collect::<HashMap<_, _>>();
            options.insert("enable-clipboard".to_owned(), "N".to_owned());
            options.insert("allow-auto-disconnect".to_owned(), String::new());
            filter_config_options(&mut options);
            assert_eq!(
                options,
                HashMap::from([
                    ("enable-clipboard".to_owned(), "N".to_owned()),
                    ("allow-auto-disconnect".to_owned(), String::new()),
                ])
            );
        }
    }

    #[test]
    fn existing_and_unknown_policy_options_are_preserved() {
        let policy_keys = [
            // Existing server strategy options.
            "access-mode",
            "enable-keyboard",
            "enable-remote-printer",
            "enable-clipboard",
            "enable-file-transfer",
            "enable-audio",
            "enable-terminal",
            "enable-tunnel",
            "enable-remote-restart",
            "enable-record-session",
            "enable-block-input",
            "enable-privacy-mode",
            "enable-camera",
            "allow-remote-config-modification",
            "approve-mode",
            "verification-method",
            "temporary-password-length",
            "allow-numeric-one-time-password",
            "allow-hide-cm",
            "enable-lan-discovery",
            "direct-server",
            "direct-access-port",
            "whitelist",
            "id-whitelist",
            "allow-auto-disconnect",
            "auto-disconnect-timeout",
            "allow-remove-wallpaper",
            // Security policy controls.
            "allow-only-conn-window-open",
            "allow-scope-violation-close",
            "allow-scope-violation-alarm",
            // Future strategy option.
            "future-strategy-option",
        ];
        for value in ["Y", "N", ""] {
            let mut options: HashMap<_, _> = policy_keys
                .into_iter()
                .map(|key| (key.to_owned(), value.to_owned()))
                .collect();
            let expected = options.clone();
            filter_config_options(&mut options);
            assert_eq!(options, expected);
        }
    }
}

// Sense Remote (Sürüm 14, #188): the heartbeat loop's timing rules.
#[cfg(test)]
mod heartbeat_timing_tests {
    use super::*;

    // After a failure the next try comes after 3, 6, 12, then 15 s (was a flat 15 s); a panel that
    // stays away for long is asked every 60 s, never in a tight loop.
    #[test]
    fn failed_heartbeats_are_retried_soon_then_less_often() {
        let waits: Vec<u64> = (0..=14).map(|n| hb_wait(n).as_secs()).collect();
        assert_eq!(&waits[..5], &[15, 3, 6, 12, 15]);
        assert!(waits[5..HB_SLOW_AFTER as usize].iter().all(|w| *w == 15));
        assert!(waits[HB_SLOW_AFTER as usize..].iter().all(|w| *w == 60));
        assert_eq!(hb_wait(u32::MAX), HB_SLOW);
        // The first retries together stay well inside the 15 s target.
        assert!(hb_wait(1) + hb_wait(2) <= Duration::from_secs(9));
    }

    #[test]
    fn a_heartbeat_is_due_on_a_trigger_at_start_and_after_its_wait() {
        let t0 = Instant::now();
        let at = |s: u64| t0 + Duration::from_secs(s);
        // Process start: the first tick sends at once.
        assert!(hb_due(None, 0, false, false, t0));
        // Idle and good: every 15 s.
        assert!(!hb_due(Some(t0), 0, false, false, at(14)));
        assert!(hb_due(Some(t0), 0, false, false, at(15)));
        // A trigger (wake, network back, connection, "Denetle") sends at once.
        assert!(hb_due(Some(t0), 0, false, true, at(1)));
        assert!(hb_due(Some(t0), 5, false, true, at(1)));
        // Failed: 3 s later, not 15 (KN-2: `last_sent` was written on failure too).
        assert!(!hb_due(Some(t0), 1, false, false, at(2)));
        assert!(hb_due(Some(t0), 1, false, false, at(3)));
        // Session open and good: every tick (upstream); failing: the retry wait holds.
        assert!(hb_due(Some(t0), 0, true, false, t0));
        assert!(!hb_due(Some(t0), 2, true, false, at(5)));
        assert!(hb_due(Some(t0), 2, true, false, at(6)));
    }

    // A gap between two ticks on either clock (one of them stops while asleep) = woke up.
    #[test]
    fn sleep_is_seen_on_either_clock() {
        assert_eq!(slept_secs(3, Duration::from_secs(3)), None);
        assert_eq!(slept_secs(13, Duration::from_secs(3)), None);
        assert_eq!(slept_secs(300, Duration::from_secs(3)), Some(300), "macOS: monotonic stops");
        assert_eq!(slept_secs(3, Duration::from_secs(300)), Some(300), "monotonic keeps going");
        assert_eq!(slept_secs(-3600, Duration::from_secs(3)), None, "clock set back");
    }

    #[test]
    fn the_watchdog_logs_then_restarts_but_not_after_its_own_sleep() {
        let s = Duration::from_secs;
        assert_eq!(watchdog_verdict(s(10), s(15)), WatchdogVerdict::Fine);
        assert_eq!(watchdog_verdict(s(45), s(15)), WatchdogVerdict::Log);
        assert_eq!(watchdog_verdict(s(119), s(15)), WatchdogVerdict::Log);
        assert_eq!(watchdog_verdict(s(120), s(15)), WatchdogVerdict::Restart);
        // The watchdog itself slept (computer asleep): the loop gets its next tick first.
        assert_eq!(watchdog_verdict(s(3600), s(3600)), WatchdogVerdict::Asleep);
        // A legal slow step (post request with its fallbacks, 12 s each) is never restarted.
        assert!(s(4 * 12) < WATCHDOG_RESTART_AFTER);
    }

    #[test]
    fn only_some_failures_go_into_the_event_record() {
        let recorded: Vec<u32> = (1..=40).filter(|n| hb_fail_recorded(*n)).collect();
        assert_eq!(recorded, vec![1, 2, 3, 4, 10, 20, 30, 40]);
    }

    // #191 P4: the user name (a child process on macOS) is not read every 3 s any more.
    #[test]
    fn the_user_name_is_compared_rarely() {
        assert!(USERNAME_CHECK >= Duration::from_secs(60));
        if cfg!(target_os = "macos") {
            assert!(USERNAME_CHECK >= Duration::from_secs(600));
        }
    }
}
