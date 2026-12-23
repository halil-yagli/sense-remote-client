// Sense Remote (update plan 2026-11-21, §3.6): tests of the update state machine (`engine.rs`).
use super::*;
use crate::sense::update::manifest::{BuildStatement, PLATFORM_WINDOWS};

const NOW: i64 = 1_795_000_000;
const OID: &str = "upd_0123456789abcdef";
const OID2: &str = "upd_fedcba9876543210";

fn release(version: u32) -> Release {
    let sha256 = format!("{version:064x}");
    let file = format!("SenseRemote-Kurulum-{version}.exe");
    Release {
        k: "0011223344556677".to_owned(),
        version,
        platform: PLATFORM_WINDOWS.to_owned(),
        file: file.clone(),
        url: format!("https://panel.example/indir/{file}"),
        sha256: sha256.clone(),
        size: 1000,
        notes_url: Some(format!("https://panel.example/#surum-{version}")),
        notes_summary: None,
        published_at: NOW - 60,
        iat: NOW - 60,
        exp: NOW + 7 * 86_400,
        build: BuildStatement {
            k: "8899aabbccddeeff".to_owned(),
            version,
            platform: PLATFORM_WINDOWS.to_owned(),
            file,
            sha256,
            size: 1000,
            commit: "0".repeat(40),
            run_id: 1,
            iat: NOW - 600,
        },
    }
}

fn order(oid: &str, version: u32, window: Window) -> Order {
    Order {
        k: "0011223344556677".to_owned(),
        oid: oid.to_owned(),
        version,
        platform: PLATFORM_WINDOWS.to_owned(),
        sha256: format!("{version:064x}"),
        window,
        iat: NOW - 60,
        exp: NOW + 2 * 86_400,
        kind: JobKind::Update,
    }
}

/// Idle for long, at noon, plenty of disk, no delay.
fn ctx() -> Ctx {
    Ctx {
        now_s: NOW,
        local_hour: 12,
        installed: 3,
        idle_s: 3600,
        connected: false,
        free_bytes: Some(1 << 40),
        jitter_s: 0,
        panel_fresh: true,
    }
}

/// A connection is open right now.
fn connected() -> Ctx {
    Ctx { idle_s: 0, connected: true, ..ctx() }
}

fn run(state: State, events: Vec<Event>, ctx: &Ctx) -> (State, Vec<Action>) {
    let mut state = state;
    let mut all = Vec::new();
    for event in events {
        let (next_state, actions) = next(state, event, ctx);
        state = next_state;
        all.extend(actions);
    }
    (state, all)
}

fn available(version: u32) -> State {
    next(State::default(), Event::Release(Ok(release(version))), &ctx()).0
}

fn hint(release: Option<u32>, oid: Option<&str>) -> Event {
    Event::Hint(Hint {
        release,
        oid: oid.map(str::to_owned),
    })
}

fn drop_of(version: u32) -> Action {
    Action::DropFile {
        file: format!("SenseRemote-Kurulum-{version}.exe"),
    }
}

#[test]
fn a_newer_release_makes_available_and_an_older_one_is_ignored() {
    let (state, actions) = next(State::default(), Event::Release(Ok(release(4))), &ctx());
    assert_eq!(state.phase, UpdateState::Available);
    assert_eq!(state.target_version(), Some(4));
    assert_eq!(actions, vec![Action::Persist]);
    for version in [2, 3] {
        let (same, actions) =
            next(State::default(), Event::Release(Ok(release(version))), &ctx());
        assert_eq!(same, State::default(), "{version}");
        assert!(actions.is_empty());
    }
}

#[test]
fn the_unsigned_hint_alone_never_offers_a_version() {
    let (state, actions) = next(State::default(), hint(Some(9), Some(OID)), &ctx());
    assert_eq!(state.phase, UpdateState::Idle);
    assert_eq!(state.target_version(), None);
    assert_eq!(state.gui_status(3, None).target, None);
    assert!(actions.is_empty());
}

#[test]
fn a_refused_notice_or_order_only_sets_the_error() {
    let held = available(4);
    let (state, _) = next(held.clone(), Event::Release(Err(Reason::BadSignature)), &ctx());
    assert_eq!(state.phase, UpdateState::Available);
    assert_eq!(state.release, held.release);
    assert_eq!(state.error, Some(UpdateError::ManifestInvalid));
    assert_eq!(state.error_detail.as_deref(), Some("bad_signature"));
    let (state, _) = next(held, Event::Order(Err(Reason::ReleaseMismatch)), &ctx());
    assert_eq!(state.error, Some(UpdateError::OrderInvalid));
    assert_eq!(state.error_detail.as_deref(), Some("release_mismatch"));
    assert_eq!(state.order, None);
    let status = state.status(NOW, None);
    assert_eq!(status.error_detail.as_deref(), Some("release_mismatch"));
}

#[test]
fn local_request_downloads_at_once_when_idle() {
    let (state, actions) = next(available(4), Event::InstallRequested { version: 4 }, &ctx());
    assert_eq!(state.phase, UpdateState::Downloading);
    assert_eq!(state.source, Some(UpdateSource::Local));
    assert_eq!(state.attempts, 1);
    assert_eq!(actions, vec![Action::Persist, Action::Download]);
}

#[test]
fn install_request_answers() {
    let c = ctx();
    assert_eq!(check_install(&State::default(), 4, &c), Err(NO_RELEASE));
    assert_eq!(check_install(&available(4), 5, &c), Err(NO_RELEASE));
    assert_eq!(check_install(&available(4), 4, &c), Ok(()));
    let newer_installed = Ctx { installed: 4, ..c };
    assert_eq!(check_install(&available(4), 4, &newer_installed), Err(NOT_NEWER));
    let (downloading, _) = next(available(4), Event::InstallRequested { version: 4 }, &c);
    assert_eq!(check_install(&downloading, 4, &c), Err(BUSY));
    // A refused request changes nothing.
    let (same, actions) = next(available(4), Event::InstallRequested { version: 5 }, &c);
    assert_eq!(same, available(4));
    assert!(actions.is_empty());
}

#[test]
fn panel_order_waits_its_random_delay() {
    let delayed = Ctx { jitter_s: 600, ..ctx() };
    let (state, actions) = next(available(4), Event::Order(Ok(order(OID, 4, Window::Idle))), &delayed);
    assert_eq!(state.phase, UpdateState::Scheduled);
    assert_eq!(state.source, Some(UpdateSource::Panel));
    assert_eq!(state.not_before_s, Some(NOW + 600));
    assert_eq!(actions, vec![Action::Persist]);
    let early = Ctx { now_s: NOW + 599, ..ctx() };
    let (state, actions) = next(state, Event::Tick, &early);
    assert_eq!(state.phase, UpdateState::Scheduled);
    assert!(actions.is_empty());
    let late = Ctx { now_s: NOW + 600, ..ctx() };
    let (state, actions) = next(state, Event::Tick, &late);
    assert_eq!(state.phase, UpdateState::Downloading);
    assert_eq!(actions, vec![Action::Persist, Action::Download]);
    // The delay is never longer than 15 minutes.
    let huge = Ctx { jitter_s: u64::MAX, ..ctx() };
    let (state, _) = next(available(4), Event::Order(Ok(order(OID, 4, Window::Idle))), &huge);
    assert_eq!(state.not_before_s, Some(NOW + 900));
}

#[test]
fn an_order_for_another_file_is_not_taken() {
    let mut other = order(OID, 4, Window::Idle);
    other.sha256 = "f".repeat(64);
    let (state, actions) = next(available(4), Event::Order(Ok(other)), &ctx());
    assert_eq!(state, available(4));
    assert!(actions.is_empty());
    let (state, _) = next(State::default(), Event::Order(Ok(order(OID, 4, Window::Idle))), &ctx());
    assert_eq!(state, State::default());
}

#[test]
fn panel_order_never_during_a_connection_and_only_after_120_s_idle() {
    for idle_s in [0, 119] {
        let busy = Ctx { idle_s, connected: idle_s == 0, ..ctx() };
        let (state, actions) =
            next(available(4), Event::Order(Ok(order(OID, 4, Window::Idle))), &busy);
        assert_eq!(state.phase, UpdateState::WaitingIdle, "{idle_s}");
        assert_eq!(state.blocked, Some(Blocked::SessionActive));
        assert_eq!(state.gui_status(3, None).blocked, Some(Blocked::SessionActive));
        assert_eq!(actions, vec![Action::Persist]);
        let (state, actions) = next(state, Event::Tick, &busy);
        assert_eq!(state.phase, UpdateState::WaitingIdle);
        assert!(actions.is_empty());
    }
    let idle = Ctx { idle_s: 120, ..ctx() };
    let (waiting, _) =
        next(available(4), Event::Order(Ok(order(OID, 4, Window::Idle))), &connected());
    let (state, actions) = next(waiting, Event::Tick, &idle);
    assert_eq!(state.phase, UpdateState::Downloading);
    assert_eq!(actions, vec![Action::Persist, Action::Download]);
}

// Sense Remote (#134, D7): the user's own "Güncelle" waits only while a connection is open,
// not for 120 s without a break (the panel's "Bağlantı yokken" rule).
#[test]
fn local_request_waits_only_while_connected() {
    let (state, actions) = next(available(4), Event::InstallRequested { version: 4 }, &connected());
    assert_eq!(state.phase, UpdateState::WaitingIdle);
    assert_eq!(state.blocked, Some(Blocked::SessionActive));
    assert_eq!(actions, vec![Action::Persist]);
    let (state, actions) = next(state, Event::Tick, &connected());
    assert_eq!(state.phase, UpdateState::WaitingIdle);
    assert!(actions.is_empty());
    // The connection ended a moment ago: no 120 s wait.
    let just_ended = Ctx { idle_s: 0, connected: false, ..ctx() };
    let (state, actions) = next(state, Event::Tick, &just_ended);
    assert_eq!(state.phase, UpdateState::Downloading);
    assert_eq!(actions, vec![Action::Persist, Action::Download]);
    // Nothing open, idle for 5 s: at once.
    let short = Ctx { idle_s: 5, connected: false, ..ctx() };
    let (state, _) = next(available(4), Event::InstallRequested { version: 4 }, &short);
    assert_eq!(state.phase, UpdateState::Downloading);
    // A connection that started after the download still waits before installing.
    let (verifying, _) = next(state, Event::Downloaded, &short);
    let (state, actions) = next(verifying, Event::Verified, &connected());
    assert_eq!(state.phase, UpdateState::Scheduled);
    assert!(!actions.contains(&Action::Install));
}

// Sense Remote (#134, D7/D9): "Kapat ve kur" (the user confirmed in the strip) installs with a
// connection open, like a `now` order; the platform side closes the sessions first.
#[test]
fn install_now_waits_for_nothing_and_ends_with_the_job() {
    let (state, actions) =
        next(available(4), Event::InstallNowRequested { version: 4 }, &connected());
    assert_eq!(state.phase, UpdateState::Downloading);
    assert!(state.local_now);
    assert_eq!(state.source, Some(UpdateSource::Local));
    assert!(actions.contains(&Action::Download));
    let (state, _) = next(state, Event::Downloaded, &connected());
    let (state, actions) = next(state, Event::Verified, &connected());
    assert_eq!(state.phase, UpdateState::Installing);
    assert!(actions.contains(&Action::Install));
    // A failed attempt ends the consent: the automatic retry waits for the connection again.
    let (failed, _) = next(state, Event::Failed(UpdateError::InstallFailed), &connected());
    assert!(!failed.local_now);
    assert_eq!(failed.phase, UpdateState::Available);
    // Pressed while a waiting job downloads: taken, installed once verified.
    let (waiting, _) = next(available(4), Event::InstallRequested { version: 4 }, &ctx());
    assert_eq!(waiting.phase, UpdateState::Downloading);
    assert_eq!(check_install(&waiting, 4, &ctx()), Err(BUSY));
    assert_eq!(check_install_now(&waiting, 4, &ctx()), Ok(()));
    let (now, actions) = next(waiting, Event::InstallNowRequested { version: 4 }, &connected());
    assert_eq!(now.phase, UpdateState::Downloading);
    assert!(now.local_now);
    assert!(actions.is_empty(), "the running download is not started again");
    let (now, _) = next(now, Event::Downloaded, &connected());
    let (now, actions) = next(now, Event::Verified, &connected());
    assert!(actions.contains(&Action::Install));
    // Not while installing; not for another version.
    assert_eq!(check_install_now(&now, 4, &ctx()), Err(BUSY));
    assert_eq!(check_install_now(&available(4), 5, &ctx()), Err(NO_RELEASE));
    // "Vazgeç" ends a local consent.
    let (local, _) = next(available(4), Event::InstallNowRequested { version: 4 }, &ctx());
    let (cancelled, _) = next(local, Event::CancelRequested, &ctx());
    assert!(!cancelled.local_now);
}

// Sense Remote (#134, D9): a held panel `idle` order can be hurried from the app.
#[test]
fn local_request_hurries_a_waiting_panel_order() {
    let delayed = Ctx { jitter_s: 900, ..connected() };
    let (ordered, _) = next(available(4), Event::Order(Ok(order(OID, 4, Window::Idle))), &delayed);
    assert_eq!(ordered.phase, UpdateState::Scheduled);
    assert_eq!(check_install(&ordered, 4, &connected()), Ok(()));
    let (state, _) = next(ordered, Event::InstallNowRequested { version: 4 }, &connected());
    assert_eq!(state.phase, UpdateState::Downloading);
    assert_eq!(state.source, Some(UpdateSource::Local));
    assert_eq!(state.order.as_ref().map(|o| o.oid.as_str()), Some(OID));
}

#[test]
fn night_window_waits_for_03_to_05() {
    let (state, _) = next(available(4), Event::Order(Ok(order(OID, 4, Window::Night))), &ctx());
    assert_eq!(state.phase, UpdateState::WaitingIdle);
    assert_eq!(state.blocked, Some(Blocked::NightWindow));
    for hour in [0, 2, 5, 23] {
        let c = Ctx { local_hour: hour, ..ctx() };
        assert_eq!(next(state.clone(), Event::Tick, &c).0.phase, UpdateState::WaitingIdle);
    }
    for hour in [3, 4] {
        let c = Ctx { local_hour: hour, ..ctx() };
        assert_eq!(next(state.clone(), Event::Tick, &c).0.phase, UpdateState::Downloading);
    }
    // At night but with a connection: still waiting, for the connection.
    let c = Ctx { local_hour: 3, idle_s: 10, connected: true, ..ctx() };
    let (busy, _) = next(state, Event::Tick, &c);
    assert_eq!(busy.blocked, Some(Blocked::SessionActive));
}

// Sense Remote (#134): the person at the computer asked, so a held order's night window and
// random delay do not hold the local request back ("Şimdi güncelle" in the night strip).
#[test]
fn local_request_skips_the_delay_and_the_panels_night_window() {
    let delayed = Ctx { jitter_s: 900, ..ctx() };
    let (ordered, _) = next(available(4), Event::Order(Ok(order(OID, 4, Window::Night))), &delayed);
    let (state, actions) = next(ordered, Event::InstallRequested { version: 4 }, &ctx());
    assert_eq!(state.phase, UpdateState::Downloading);
    assert_eq!(state.source, Some(UpdateSource::Local));
    assert!(actions.contains(&Action::Download));
    // An `idle` order: the local request starts at once, without the delay.
    let (ordered, _) = next(available(4), Event::Order(Ok(order(OID, 4, Window::Idle))), &delayed);
    let (state, _) = next(ordered, Event::InstallRequested { version: 4 }, &ctx());
    assert_eq!(state.phase, UpdateState::Downloading);
    // A night order arriving while a local request waits for a connection: still the local
    // job, which starts once the connection ended, at noon.
    let (waiting, _) = next(available(4), Event::InstallRequested { version: 4 }, &connected());
    let (state, _) = next(waiting, Event::Order(Ok(order(OID, 4, Window::Night))), &connected());
    assert_eq!(state.source, Some(UpdateSource::Local));
    assert_eq!(state.blocked, Some(Blocked::SessionActive));
    let (state, _) = next(state, Event::Tick, &ctx());
    assert_eq!(state.phase, UpdateState::Downloading);
}

#[test]
fn an_older_notice_never_replaces_a_newer_one() {
    let held = available(5);
    let (state, actions) = next(held.clone(), Event::Release(Ok(release(4))), &ctx());
    assert_eq!(state, held);
    assert!(actions.is_empty());
    let (ordered, _) = next(held, Event::Order(Ok(order(OID, 5, Window::Night))), &ctx());
    let (state, _) = next(ordered.clone(), Event::Release(Ok(release(4))), &ctx());
    assert_eq!(state, ordered);
}

#[test]
fn full_path_to_installing() {
    let (state, actions) = run(
        available(4),
        vec![
            Event::InstallRequested { version: 4 },
            Event::DownloadProgress(40),
        ],
        &ctx(),
    );
    assert_eq!(state.status(NOW, None).progress_pct, Some(40));
    assert_eq!(actions, vec![Action::Persist, Action::Download]);
    let (state, actions) = next(state, Event::Downloaded, &ctx());
    assert_eq!(state.phase, UpdateState::Verifying);
    assert!(state.downloaded);
    assert_eq!(actions, vec![Action::Persist, Action::Verify]);
    let (state, actions) = next(state, Event::Verified, &ctx());
    assert_eq!(state.phase, UpdateState::Installing);
    assert_eq!(actions, vec![Action::Persist, Action::Install]);
}

#[test]
fn connection_after_the_download_goes_back_to_scheduled_and_keeps_the_file() {
    let (verifying, _) = run(
        available(4),
        vec![Event::InstallRequested { version: 4 }, Event::Downloaded],
        &ctx(),
    );
    let busy = Ctx { idle_s: 5, connected: true, ..ctx() };
    let (state, actions) = next(verifying.clone(), Event::Verified, &busy);
    assert_eq!(state.phase, UpdateState::Scheduled);
    assert!(state.downloaded);
    assert!(!actions.iter().any(|a| matches!(a, Action::DropFile { .. } | Action::Install)));
    // The installer refusing because a connection just started is the same.
    let (installing, _) = next(verifying, Event::Verified, &ctx());
    let (state2, actions) = next(installing, Event::Failed(UpdateError::Busy), &ctx());
    assert_eq!(state2.phase, UpdateState::Scheduled);
    assert!(state2.downloaded);
    assert!(!actions.iter().any(|a| matches!(a, Action::DropFile { .. })));
    // Idle again: verified once more, not downloaded again, no new attempt.
    let (state, actions) = next(state, Event::Tick, &ctx());
    assert_eq!(state.phase, UpdateState::Verifying);
    assert_eq!(state.attempts, 1);
    assert_eq!(actions, vec![Action::Persist, Action::Verify]);
}

#[test]
fn not_enough_disk_fails_the_attempt() {
    for free_bytes in [None, Some(2999)] {
        let small = Ctx { free_bytes, ..ctx() };
        let (state, actions) = next(available(4), Event::InstallRequested { version: 4 }, &small);
        assert_eq!(state.phase, UpdateState::Available);
        assert_eq!(state.error, Some(UpdateError::DiskSpace));
        assert!(!actions.contains(&Action::Download));
    }
    let exact = Ctx { free_bytes: Some(3000), ..ctx() };
    let (state, _) = next(available(4), Event::InstallRequested { version: 4 }, &exact);
    assert_eq!(state.phase, UpdateState::Downloading);
}

#[test]
fn three_attempts_with_growing_waits_then_failed() {
    let (mut state, _) = next(available(4), Event::Order(Ok(order(OID, 4, Window::Idle))), &ctx());
    let mut now = NOW;
    for (attempt, wait) in [(1u8, 1800i64), (2, 7200)] {
        let c = Ctx { now_s: now, ..ctx() };
        assert_eq!(state.phase, UpdateState::Downloading);
        assert_eq!(state.attempts, attempt);
        let (failed, _) = next(state, Event::Failed(UpdateError::HashMismatch), &c);
        assert_eq!(failed.phase, UpdateState::Available);
        assert_eq!(failed.error, Some(UpdateError::HashMismatch));
        assert_eq!(failed.not_before_s, Some(now + wait));
        let before = Ctx { now_s: now + wait - 1, ..ctx() };
        let (waiting, actions) = next(failed, Event::Tick, &before);
        assert_eq!(waiting.phase, UpdateState::Available);
        assert!(actions.is_empty());
        now += wait;
        let after = Ctx { now_s: now, ..ctx() };
        state = next(waiting, Event::Tick, &after).0;
    }
    assert_eq!(state.attempts, 3);
    let c = Ctx { now_s: now, ..ctx() };
    let (failed, _) = next(state, Event::Failed(UpdateError::DownloadFailed), &c);
    assert_eq!(failed.phase, UpdateState::Failed);
    let later = Ctx { now_s: now + 86_400, ..ctx() };
    assert_eq!(next(failed.clone(), Event::Tick, &later).0.phase, UpdateState::Failed);
    // Sense Remote (#134): the automatic attempts stop, but the user's "Tekrar dene" is taken
    // at once (before: `busy` for 24 h).
    assert_eq!(check_install(&failed, 4, &c), Ok(()));
    // "Tekrar dene" in the panel: a new oid starts the counter again.
    let (retry, _) = next(failed, Event::Order(Ok(order(OID2, 4, Window::Idle))), &c);
    assert_eq!(retry.phase, UpdateState::Downloading);
    assert_eq!(retry.attempts, 1);
}

// Sense Remote (Sürüm 21, KG-2): a download that can not start uses up no attempt; it is tried
// again after 1, 5, 15 and then every 30 minutes, and starts when the network is there.
#[test]
fn an_unreachable_server_uses_up_no_attempt() {
    let (mut state, _) = next(available(4), Event::Order(Ok(order(OID, 4, Window::Idle))), &ctx());
    let mut now = NOW;
    for round in 0..10usize {
        let c = Ctx { now_s: now, ..ctx() };
        assert_eq!(state.phase, UpdateState::Downloading, "{round}");
        let (waiting, _) = next(state, Event::Unreachable, &c);
        assert_eq!(waiting.phase, UpdateState::Available, "{round}");
        assert_eq!((waiting.attempts, waiting.first_attempt_s), (0, None), "{round}");
        assert_eq!(waiting.error, Some(UpdateError::DownloadFailed));
        let wait = [60, 300, 900].get(round).copied().unwrap_or(1800);
        assert_eq!(waiting.gui_status(3, None).retry_at, Some(now + wait), "{round}");
        let early = Ctx { now_s: now + wait - 1, ..ctx() };
        let (still, actions) = next(waiting, Event::Tick, &early);
        assert_eq!(still.phase, UpdateState::Available);
        assert!(actions.is_empty());
        now += wait;
        state = next(still, Event::Tick, &Ctx { now_s: now, ..ctx() }).0;
    }
    // The server is reached: the short waits start over, and a bad file counts as before.
    let c = Ctx { now_s: now, ..ctx() };
    let (state, _) = next(state, Event::DownloadProgress(0), &c);
    assert_eq!((state.unreachable, state.attempts), (0, 1));
    let (failed, _) = next(state, Event::Failed(UpdateError::HashMismatch), &c);
    assert_eq!((failed.attempts, failed.not_before_s), (1, Some(now + RETRY_AFTER_S[0])));
}

// Sense Remote (Sürüm 21, KG-2): attempts already used stay used.
#[test]
fn an_unreachable_server_keeps_the_real_failures() {
    let (state, _) = next(available(4), Event::Order(Ok(order(OID, 4, Window::Idle))), &ctx());
    let (state, _) = next(state, Event::Failed(UpdateError::HashMismatch), &ctx());
    let c = Ctx { now_s: NOW + RETRY_AFTER_S[0], ..ctx() };
    let (state, _) = next(state, Event::Tick, &c);
    assert_eq!((state.phase, state.attempts), (UpdateState::Downloading, 2));
    let (state, _) = next(state, Event::Unreachable, &c);
    assert_eq!((state.attempts, state.first_attempt_s), (1, Some(NOW)));
}

// Sense Remote (Sürüm 21, KG-2): a computer that just woke up has no recent panel answer: nothing
// is downloaded until the panel answered; a file already here and the user's press do not wait.
#[test]
fn a_download_starts_by_itself_only_after_a_recent_panel_answer() {
    assert!(!panel_fresh(None, NOW));
    assert!(panel_fresh(Some(NOW), NOW));
    assert!(panel_fresh(Some(NOW - PANEL_FRESH_S), NOW));
    assert!(!panel_fresh(Some(NOW - PANEL_FRESH_S - 1), NOW));
    assert!(!panel_fresh(Some(NOW + 1), NOW));

    let delayed = Ctx { jitter_s: 60, ..ctx() };
    let (waiting, _) = next(available(4), Event::Order(Ok(order(OID, 4, Window::Idle))), &delayed);
    let woke = Ctx { now_s: NOW + 1500, panel_fresh: false, ..ctx() };
    let (state, actions) = next(waiting, Event::Tick, &woke);
    assert_eq!((state.phase, state.attempts), (UpdateState::Scheduled, 0));
    assert!(state.waits_panel && !actions.contains(&Action::Download));
    let (state, actions) = next(state, Event::Tick, &Ctx { panel_fresh: true, ..woke });
    assert_eq!(state.phase, UpdateState::Downloading);
    assert!(!state.waits_panel && actions.contains(&Action::Download));

    let (pressed, _) = next(available(4), Event::InstallRequested { version: 4 }, &woke);
    assert_eq!(pressed.phase, UpdateState::Downloading);

    let kept = State { phase: UpdateState::Scheduled, downloaded: true, ..state };
    assert_eq!(next(kept, Event::Tick, &woke).0.phase, UpdateState::Verifying);
}

// Sense Remote (#134, D2, K-U2): three failures, then the user's "Tekrar dene" starts a new
// attempt at once, with a new attempt period; its failure is retried by itself again.
#[test]
fn user_retry_after_three_failures_starts_new_attempt() {
    let mut state = available(4);
    for _ in 0..3 {
        state = next(state, Event::InstallRequested { version: 4 }, &ctx()).0;
        assert_eq!(state.phase, UpdateState::Downloading);
        state = next(state, Event::Failed(UpdateError::DownloadFailed), &ctx()).0;
    }
    // Each press opened a new period: still `available`, waiting for the automatic retry.
    assert_eq!(state.phase, UpdateState::Available);
    assert_eq!(state.attempts, 1);
    // Three automatic failures in a row make `failed`.
    let mut now = NOW;
    for wait in [1800, 7200] {
        now += wait;
        let c = Ctx { now_s: now, ..ctx() };
        state = next(state, Event::Tick, &c).0;
        assert_eq!(state.phase, UpdateState::Downloading);
        state = next(state, Event::Failed(UpdateError::DownloadFailed), &c).0;
    }
    assert_eq!(state.phase, UpdateState::Failed);
    assert_eq!(state.attempts, 3);
    let c = Ctx { now_s: now, ..ctx() };
    assert_eq!(check_install(&state, 4, &c), Ok(()));
    let (retry, actions) = next(state, Event::InstallRequested { version: 4 }, &c);
    assert_eq!(retry.phase, UpdateState::Downloading);
    assert_eq!(retry.attempts, 1);
    assert_eq!(retry.first_attempt_s, Some(now));
    assert_eq!(retry.error, None);
    assert_eq!(actions, vec![Action::Persist, Action::Download]);
}

// Sense Remote (#134, D3, K-U3): a failed attempt that is retried by itself is in GuiStatus
// (error, attempts, when the next attempt starts), so the strip can say it.
#[test]
fn failed_attempt_is_visible_with_its_retry_time() {
    let (downloading, _) = next(available(4), Event::InstallRequested { version: 4 }, &ctx());
    let (failed, _) = next(downloading, Event::Failed(UpdateError::DownloadFailed), &ctx());
    let gui = failed.gui_status(3, Some(NOW));
    assert_eq!(gui.state, UpdateState::Available);
    assert_eq!(gui.error, Some(UpdateError::DownloadFailed));
    assert_eq!(gui.source, Some(UpdateSource::Local));
    assert_eq!(gui.attempts, Some(1));
    assert_eq!(gui.retry_at, Some(NOW + RETRY_AFTER_S[0]));
    // Nothing waiting: no retry time, no attempts.
    let plain = available(4).gui_status(3, None);
    assert_eq!((plain.attempts, plain.retry_at), (None, None));
    // The press clears the error at once.
    let (again, _) = next(failed, Event::InstallRequested { version: 4 }, &ctx());
    assert_eq!(again.gui_status(3, None).error, None);
}

// Sense Remote (#134, K-U6): after a restart the stored three attempts do not lock the user
// out: the press is taken whatever the attempt period says.
// Sürüm 22: the clock was a year ahead when the download failed, then it was put right.
#[test]
fn a_clock_set_back_does_not_hold_an_update_for_ever() {
    let year = 365 * 86_400;
    let ahead = Ctx { now_s: NOW + year, ..ctx() };
    let mut state = available(4);
    state.source = Some(UpdateSource::Panel);
    state.attempts = 1;
    state.first_attempt_s = Some(ahead.now_s);
    state.not_before_s = Some(ahead.now_s + 1800);
    // While the clock is ahead it waits its half hour, and says so.
    assert_eq!(state.status(ahead.now_s, None).retry_at, Some(ahead.now_s + 1800));
    // Put right: no far away time for the panel, and the download starts.
    assert_eq!(state.status(NOW, None).retry_at, None);
    let (next_state, actions) = next(state.clone(), Event::Tick, &ctx());
    assert_eq!(next_state.phase, UpdateState::Downloading);
    assert!(actions.contains(&Action::Download));
    assert_eq!((next_state.attempts, next_state.first_attempt_s), (2, Some(NOW)));
    // A real wait is kept, up to the longest one.
    for wait in [1, RETRY_AFTER_S[2]] {
        state.not_before_s = Some(NOW + wait);
        assert_eq!(next(state.clone(), Event::Tick, &ctx()).0.phase, UpdateState::Available);
        assert_eq!(state.status(NOW, None).retry_at, Some(NOW + wait));
    }
}

#[test]
fn idle_time_runs_on_after_the_clock_was_set_back() {
    let mut since = None;
    assert_eq!(idle_time(&mut since, NOW), 0);
    since = Some(NOW);
    assert_eq!(idle_time(&mut since, NOW + 60), 60);
    assert_eq!(idle_time(&mut since, NOW - 86_400), 0);
    assert_eq!(idle_time(&mut since, NOW - 86_400 + 120), 120);
}

#[test]
fn restart_with_attempts_used_up_still_takes_the_press() {
    let stored = Ok(Some(Persisted {
        state: StoredState::Failed,
        target: Some(4),
        from: None,
        from_id: None,
        from_key_hash: None,
        oid: None,
        source: Some(UpdateSource::Local),
        attempts: 3,
        last_error: Some(UpdateError::DownloadFailed),
        started_at: None,
        healthy_at: None,
    }));
    let restored = State::restore(&stored, NOW);
    assert_eq!(restored.phase, UpdateState::Failed);
    let (held, _) = next(restored, Event::Release(Ok(release(4))), &ctx());
    let later = Ctx { now_s: NOW + 3600, ..ctx() };
    assert_eq!(check_install(&held, 4, &later), Ok(()));
    let (state, _) = next(held, Event::InstallRequested { version: 4 }, &later);
    assert_eq!(state.phase, UpdateState::Downloading);
    assert_eq!(state.attempts, 1);
}

#[test]
fn failed_verification_drops_the_file() {
    let (verifying, _) = run(
        available(4),
        vec![Event::InstallRequested { version: 4 }, Event::Downloaded],
        &ctx(),
    );
    let (state, actions) = next(verifying, Event::Failed(UpdateError::HashMismatch), &ctx());
    assert!(!state.downloaded);
    assert!(actions.contains(&drop_of(4)));
}

#[test]
fn two_null_hints_in_a_row_drop_available() {
    let (state, _) = next(available(4), hint(None, None), &ctx());
    assert_eq!(state.phase, UpdateState::Available);
    let (state, _) = next(state, hint(Some(4), None), &ctx());
    let (state, _) = next(state, hint(None, None), &ctx());
    assert_eq!(state.phase, UpdateState::Available, "the counter restarts");
    let (state, actions) = next(state, hint(None, None), &ctx());
    assert_eq!(state.phase, UpdateState::Idle);
    assert_eq!(state.release, None);
    assert_eq!(actions, vec![Action::Persist]);
}

#[test]
fn hint_cancels_the_order_only_before_the_download() {
    let delayed = Ctx { jitter_s: 300, ..ctx() };
    let (scheduled, _) = next(available(4), Event::Order(Ok(order(OID, 4, Window::Idle))), &delayed);
    // The same oid keeps it.
    let (kept, _) = next(scheduled.clone(), hint(Some(4), Some(OID)), &ctx());
    assert_eq!(kept.phase, UpdateState::Scheduled);
    for other in [None, Some(OID2)] {
        let (state, _) = next(scheduled.clone(), hint(Some(4), other), &ctx());
        assert_eq!(state.phase, UpdateState::Available, "{other:?}");
        assert_eq!(state.order, None);
        assert_eq!(state.source, None);
        assert!(state.release.is_some());
    }
    // Once downloading, a cancel has no effect; neither has the release going away.
    let (downloading, _) = next(available(4), Event::Order(Ok(order(OID, 4, Window::Idle))), &ctx());
    assert_eq!(downloading.phase, UpdateState::Downloading);
    let (state, actions) = run(
        downloading.clone(),
        vec![hint(None, None), hint(None, None), Event::Release(Ok(release(5)))],
        &ctx(),
    );
    assert_eq!(state.phase, UpdateState::Downloading);
    assert_eq!(state.order, downloading.order);
    assert_eq!(state.target_version(), Some(4));
    assert!(actions.is_empty());
}

#[test]
fn cancel_of_a_waiting_order_drops_the_kept_file() {
    let busy = connected();
    let (scheduled, _) = run(
        available(4),
        vec![
            Event::Order(Ok(order(OID, 4, Window::Idle))),
            Event::Downloaded,
        ],
        &ctx(),
    );
    let (waiting, _) = next(scheduled, Event::Verified, &busy);
    assert!(waiting.downloaded);
    let (state, actions) = next(waiting, hint(Some(4), None), &ctx());
    assert_eq!(state.phase, UpdateState::Available);
    assert!(!state.downloaded);
    assert!(actions.contains(&drop_of(4)));
}

#[test]
fn a_newer_release_replaces_the_waiting_one() {
    let busy = connected();
    let (waiting, _) = next(available(4), Event::Order(Ok(order(OID, 4, Window::Idle))), &busy);
    assert_eq!(waiting.phase, UpdateState::WaitingIdle);
    let (state, _) = next(waiting, Event::Release(Ok(release(5))), &busy);
    assert_eq!(state.phase, UpdateState::Available);
    assert_eq!(state.target_version(), Some(5));
    assert_eq!(state.order, None);
    // The same file signed again only refreshes it.
    let mut again = release(5);
    again.exp += 100;
    let (refreshed, actions) = next(state.clone(), Event::Release(Ok(again.clone())), &ctx());
    assert_eq!(refreshed.release, Some(again));
    assert_eq!(refreshed.phase, UpdateState::Available);
    assert!(actions.is_empty());
}

#[test]
fn expired_release_and_order_are_dropped_before_the_start() {
    let delayed = Ctx { jitter_s: 900, ..ctx() };
    let (scheduled, _) = next(available(4), Event::Order(Ok(order(OID, 4, Window::Idle))), &delayed);
    let order_gone = Ctx { now_s: NOW + 2 * 86_400 + 301, ..ctx() };
    let busy_order_gone = Ctx { idle_s: 0, ..order_gone };
    let (state, _) = next(scheduled, Event::Tick, &busy_order_gone);
    assert_eq!(state.order, None);
    assert_eq!(state.phase, UpdateState::Available);
    let release_gone = Ctx { now_s: NOW + 7 * 86_400 + 301, ..ctx() };
    let (state, _) = next(state, Event::Tick, &release_gone);
    assert_eq!(state.phase, UpdateState::Idle);
    assert_eq!(state.release, None);
}

#[test]
fn installed_and_rolled_back_end_after_one_report() {
    let stored = |state, error| {
        Ok(Some(Persisted {
            state,
            target: Some(4),
            from: Some(3),
            from_id: Some("123456789".to_owned()),
            from_key_hash: None,
            oid: Some(OID.to_owned()),
            source: Some(UpdateSource::Panel),
            attempts: 1,
            last_error: error,
            started_at: Some(NOW - 100),
            healthy_at: Some(NOW - 50),
        }))
    };
    let installed = State::restore(&stored(StoredState::Installed, None), NOW);
    assert_eq!(installed.phase, UpdateState::Installed);
    let status = installed.status(NOW, Some(SignKind::Unsigned));
    assert_eq!((status.target, status.from), (Some(4), Some(3)));
    assert_eq!(status.oid.as_deref(), Some(OID));
    let last = installed.gui_status(4, None).last_result.unwrap();
    assert_eq!((last.state, last.from, last.to, last.at), (UpdateState::Installed, 3, 4, NOW - 50));
    let (idle, _) = next(installed, Event::Reported, &ctx());
    assert_eq!(idle.phase, UpdateState::Idle);
    assert!(idle.last_result.is_some());

    let rolled = State::restore(
        &stored(StoredState::RolledBack, Some(UpdateError::IdentityChanged)),
        NOW,
    );
    assert_eq!(rolled.phase, UpdateState::RolledBack);
    let (failed, _) = next(rolled, Event::Reported, &ctx());
    assert_eq!(failed.phase, UpdateState::Failed);
    assert_eq!(failed.error, Some(UpdateError::IdentityChanged));

    for state in [StoredState::Installing, StoredState::Unhealthy] {
        let restored = State::restore(&stored(state, None), NOW);
        assert_eq!(restored.phase, UpdateState::Installing);
        // Nothing moves an installation the guard is watching.
        let (same, actions) = run(
            restored.clone(),
            vec![Event::Tick, Event::Release(Ok(release(5))), hint(None, None), Event::Reported],
            &ctx(),
        );
        assert_eq!(same.phase, UpdateState::Installing);
        assert!(actions.is_empty());
    }
    assert_eq!(State::restore(&Ok(None), NOW), State::default());
    assert_eq!(State::restore(&Err("bad".to_owned()), NOW), State::default());
    let downloading = State::restore(&stored(StoredState::Downloading, None), NOW);
    assert_eq!(downloading.phase, UpdateState::Idle);
    assert_eq!((downloading.attempts, downloading.counted_oid.as_deref()), (1, Some(OID)));
}

#[test]
fn the_same_order_after_a_restart_keeps_counting() {
    let mut stored = State::restore(
        &Ok(Some(Persisted {
            state: StoredState::Downloading,
            target: Some(4),
            from: None,
            from_id: None,
            from_key_hash: None,
            oid: Some(OID.to_owned()),
            source: Some(UpdateSource::Panel),
            attempts: 3,
            last_error: None,
            started_at: None,
            healthy_at: None,
        })),
        NOW,
    );
    stored = next(stored, Event::Release(Ok(release(4))), &ctx()).0;
    let (state, _) = next(stored, Event::Order(Ok(order(OID, 4, Window::Idle))), &ctx());
    assert_eq!(state.phase, UpdateState::Failed);
}

#[test]
fn persisted_keeps_what_the_platform_side_owns() {
    let (installing, _) = run(
        available(4),
        vec![
            Event::InstallRequested { version: 4 },
            Event::Downloaded,
            Event::Verified,
        ],
        &ctx(),
    );
    let fresh = installing.persisted(None).unwrap();
    assert_eq!(fresh.state, StoredState::Installing);
    assert_eq!((fresh.target, fresh.source, fresh.attempts), (Some(4), Some(UpdateSource::Local), 1));
    // Before the platform side started: the engine may write.
    let mut platform = fresh.clone();
    platform.from_id = Some("123456789".to_owned());
    let (failed, _) = next(installing.clone(), Event::Failed(UpdateError::InstallFailed), &ctx());
    let written = failed.persisted(Some(platform.clone())).unwrap();
    assert_eq!(written.state, StoredState::Available);
    assert_eq!(written.from_id.as_deref(), Some("123456789"), "same target: merged");
    // Once it started (`started_at`) or the version marked itself unhealthy: never.
    platform.started_at = Some(NOW);
    assert_eq!(failed.persisted(Some(platform.clone())), None);
    platform.state = StoredState::Unhealthy;
    assert_eq!(installing.persisted(Some(platform.clone())), None);
    // `installed` stays for the guard until new work starts.
    platform.state = StoredState::Installed;
    assert_eq!(State::default().persisted(Some(platform.clone())), None);
    let (scheduled, _) = next(available(5), Event::InstallRequested { version: 5 }, &connected());
    let next_job = scheduled.persisted(Some(platform)).unwrap();
    assert_eq!((next_job.state, next_job.target), (StoredState::WaitingIdle, Some(5)));
    assert_eq!(next_job.from_id, None, "another target: not merged");
}

#[test]
fn status_reports_have_and_hides_progress_outside_downloading() {
    let (state, _) = next(available(4), Event::Order(Ok(order(OID, 4, Window::Night))), &ctx());
    let status = state.status(NOW, Some(SignKind::Unsigned));
    assert_eq!(status.state, UpdateState::WaitingIdle);
    assert_eq!(
        status.have,
        Some(Have {
            release: Some(4),
            release_exp: Some(NOW + 7 * 86_400),
            oid: Some(OID.to_owned()),
        })
    );
    assert_eq!(status.progress_pct, None);
    assert_eq!(status.attempts, None);
    assert_eq!(State::default().status(NOW, None).have, None);
    let gui = state.gui_status(3, Some(NOW));
    assert_eq!(gui.notes_url.as_deref(), Some("https://panel.example/#surum-4"));
    assert_eq!(gui.notes_summary, None);
    assert_eq!(gui.blocked, Some(Blocked::NightWindow));
    assert_eq!(gui.checked_at, Some(NOW));
    // A detail that does not fit the contract is never reported.
    let mut odd = state;
    odd.error_detail = Some("Not-A-Name".to_owned());
    assert_eq!(odd.status(NOW, None).error_detail, None);
    assert_eq!(odd.gui_status(3, None).error_detail, None);
}

#[test]
fn installed_by_hand_meanwhile_drops_the_job() {
    let busy = connected();
    let (waiting, _) = next(available(4), Event::InstallRequested { version: 4 }, &busy);
    let now_4 = Ctx { installed: 4, ..ctx() };
    let (state, _) = next(waiting, Event::Tick, &now_4);
    assert_eq!(state.phase, UpdateState::Idle);
    assert_eq!(state.release, None);
}

// Sense Remote (D3e, #68): "Vazgeç" while downloading.
#[test]
fn cancel_stops_the_users_own_download_and_does_not_count() {
    let c = ctx();
    let (downloading, _) = next(available(4), Event::InstallRequested { version: 4 }, &c);
    let (downloading, _) = next(downloading, Event::DownloadProgress(40), &c);
    assert_eq!(check_cancel(&downloading), Ok(()));
    let (state, actions) = next(downloading, Event::CancelRequested, &c);
    assert_eq!(state.phase, UpdateState::Available);
    assert_eq!(state.source, None);
    assert_eq!(state.progress_pct, None);
    assert_eq!(state.attempts, 0);
    assert_eq!(state.first_attempt_s, None);
    assert_eq!(actions, vec![Action::Persist, Action::AbortDownload]);
    // Nothing starts again by itself...
    let (state, actions) = next(state, Event::Tick, &c);
    assert_eq!(state.phase, UpdateState::Available);
    assert!(actions.is_empty());
    // ...a late progress or "downloaded" of the stopped task changes nothing...
    let (state, actions) = run(state, vec![Event::DownloadProgress(90), Event::Downloaded], &c);
    assert_eq!(state.phase, UpdateState::Available);
    assert!(actions.is_empty());
    // ...and "Güncelle" works again at once.
    assert_eq!(check_install(&state, 4, &c), Ok(()));
    let (state, actions) = next(state, Event::InstallRequested { version: 4 }, &c);
    assert_eq!(state.phase, UpdateState::Downloading);
    assert_eq!(actions, vec![Action::Persist, Action::Download]);
}

#[test]
fn cancel_answers_and_never_stops_a_panel_order_or_an_installation() {
    let c = ctx();
    assert_eq!(check_cancel(&State::default()), Err(NOT_DOWNLOADING));
    assert_eq!(check_cancel(&available(4)), Err(NOT_DOWNLOADING));
    let (ordered, _) = next(available(4), Event::Order(Ok(order(OID, 4, Window::Idle))), &c);
    assert_eq!(ordered.phase, UpdateState::Downloading);
    assert_eq!(check_cancel(&ordered), Err(PANEL_ORDER));
    let (same, actions) = next(ordered.clone(), Event::CancelRequested, &c);
    assert_eq!(same, ordered);
    assert!(actions.is_empty());
    let (local, _) = next(available(4), Event::InstallRequested { version: 4 }, &c);
    let (verifying, _) = next(local, Event::Downloaded, &c);
    assert_eq!(check_cancel(&verifying), Err(NOT_DOWNLOADING));
    let (same, actions) = next(verifying.clone(), Event::CancelRequested, &c);
    assert_eq!(same, verifying);
    assert!(actions.is_empty());
}

// Sense Remote: a `now` order starts at once and installs at once, with sessions open, at
// night or not, without the random delay; `idle` and `night` still wait.
#[test]
fn now_order_waits_for_nothing() {
    let busy = Ctx { local_hour: 12, jitter_s: 600, ..connected() };
    let (state, actions) = next(available(4), Event::Order(Ok(order(OID, 4, Window::Now))), &busy);
    assert_eq!(state.phase, UpdateState::Downloading);
    assert_eq!(state.blocked, None);
    assert!(actions.contains(&Action::Download));
    let (state, _) = next(state, Event::Downloaded, &busy);
    assert_eq!(state.phase, UpdateState::Verifying);
    let (state, actions) = next(state, Event::Verified, &busy);
    assert_eq!(state.phase, UpdateState::Installing);
    assert!(actions.contains(&Action::Install));
    // The same situation with the other windows waits.
    for window in [Window::Idle, Window::Night] {
        let (state, actions) = next(available(4), Event::Order(Ok(order(OID, 4, window))), &busy);
        assert_ne!(state.phase, UpdateState::Downloading, "{window:?}");
        assert!(!actions.contains(&Action::Download), "{window:?}");
    }
}

// ---- Sense Remote (Sürüm 13, karar #181): rollback orders ------------------------------------

const RBK: &str = "rbk_VGVzdFJvbGxiYWNrMDAwMQ";
const RBK2: &str = "rbk_T3RoZXJSb2xsYmFjazAxMA";

fn rollback_order(oid: &str, version: u32, window: Window) -> Order {
    Order {
        kind: JobKind::Rollback,
        oid: oid.to_owned(),
        exp: NOW + 86_400,
        ..order(OID, version, window)
    }
}

/// Version 15 installed, idle for long.
fn on_15() -> Ctx {
    Ctx { installed: 15, ..ctx() }
}

/// Version 15 installed, a connection open.
fn busy_15() -> Ctx {
    Ctx { installed: 15, ..connected() }
}

fn rollback(oid: &str, version: u32, window: Window) -> Event {
    Event::Rollback(Ok((release(version), rollback_order(oid, version, window))))
}

#[test]
fn rollback_order_runs_as_a_panel_job_to_the_older_version() {
    let (state, actions) = next(State::default(), rollback(RBK, 14, Window::Now), &on_15());
    assert_eq!(state.phase, UpdateState::Downloading);
    assert_eq!(state.source, Some(UpdateSource::Panel));
    assert_eq!(state.target_version(), Some(14));
    assert_eq!(state.rollback_oid(), Some(RBK));
    assert_eq!(actions.first(), Some(&Action::Persist));
    assert!(actions.contains(&Action::Download));
    let (state, _) = next(state, Event::Downloaded, &on_15());
    let (state, actions) = next(state, Event::Verified, &on_15());
    assert_eq!(state.phase, UpdateState::Installing);
    assert!(actions.contains(&Action::Install));
    // Reported with the rollback id; stored with it, source `panel` (Persisted unchanged).
    let status = state.status(NOW, None);
    assert_eq!((status.oid.as_deref(), status.target), (Some(RBK), Some(14)));
    let stored = state.persisted(None).unwrap();
    assert_eq!((stored.oid.as_deref(), stored.target), (Some(RBK), Some(14)));
    assert_eq!(stored.source, Some(UpdateSource::Panel));
}

#[test]
fn idle_rollback_waits_like_an_idle_order() {
    let (state, actions) = next(State::default(), rollback(RBK, 14, Window::Idle), &busy_15());
    assert_eq!(state.phase, UpdateState::WaitingIdle);
    assert!(!actions.contains(&Action::Download));
}

#[test]
fn the_same_rollback_again_only_refreshes_it() {
    let (state, _) = next(State::default(), rollback(RBK, 14, Window::Idle), &busy_15());
    let (again, actions) = next(state.clone(), rollback(RBK, 14, Window::Idle), &busy_15());
    assert_eq!(again.phase, state.phase);
    assert_eq!(again.attempts, state.attempts);
    assert!(actions.is_empty());
}

// The older notice is never "new version ready", and the app's buttons can not install it.
#[test]
fn rollback_is_never_offered_as_an_update() {
    // An older notice alone stays ignored (step 12).
    let (alone, _) = next(State::default(), Event::Release(Ok(release(14))), &on_15());
    assert_eq!(alone, State::default());
    // With its order, a failed attempt waits as `available`: the UI sees `scheduled`.
    let (state, _) = next(State::default(), rollback(RBK, 14, Window::Now), &on_15());
    let (state, _) = next(state, Event::Failed(UpdateError::DownloadFailed), &on_15());
    assert_eq!(state.phase, UpdateState::Available);
    assert_eq!(state.gui_status(15, None).state, UpdateState::Scheduled);
    assert_eq!(check_install(&state, 14, &on_15()), Err(NOT_NEWER));
    assert_eq!(check_install_now(&state, 14, &on_15()), Err(NOT_NEWER));
    assert_eq!(check_cancel(&state), Err(NOT_DOWNLOADING));
}

// Dropping the rollback order drops its older notice with it.
#[test]
fn cancel_hint_or_expiry_drops_the_rollback_and_its_notice() {
    let (waiting, _) = next(State::default(), rollback(RBK, 14, Window::Idle), &busy_15());
    assert_eq!(waiting.phase, UpdateState::WaitingIdle);
    // The panel's hint names the open rollback: kept.
    let (kept, _) = next(waiting.clone(), hint(Some(14), Some(RBK)), &busy_15());
    assert_eq!(kept.rollback_oid(), Some(RBK));
    // Cancelled in the panel (no open job any more): order and notice go.
    let (dropped, _) = next(waiting.clone(), hint(None, None), &busy_15());
    assert_eq!(dropped.phase, UpdateState::Idle);
    assert!(dropped.release.is_none() && dropped.order.is_none());
    // Expired: the same.
    let late = Ctx { now_s: NOW + 86_400 + 301, ..busy_15() };
    let (expired, _) = next(waiting, Event::Tick, &late);
    assert!(expired.release.is_none() && expired.order.is_none());
    assert_ne!(expired.phase, UpdateState::Available);
}

#[test]
fn a_rollback_that_breaks_the_rules_is_not_taken() {
    // At or above the installed version, or below the floor: nothing (the verifier refused it
    // already; the machine checks again).
    for (version, installed) in [(15, 15), (16, 15), (13, 15), (14, 14)] {
        let c = Ctx { installed, ..ctx() };
        let (state, actions) = next(State::default(), rollback(RBK, version, Window::Now), &c);
        assert_eq!(state, State::default(), "{version} over {installed}");
        assert!(actions.is_empty());
    }
    // A rollback event whose order is not a rollback order.
    let mut wrong = rollback_order(RBK, 14, Window::Now);
    wrong.kind = JobKind::Update;
    let (state, _) = next(State::default(), Event::Rollback(Ok((release(14), wrong))), &on_15());
    assert_eq!(state, State::default());
    // A rollback order handed in as an update order.
    let (held, _) = next(available(16), Event::Order(Ok(rollback_order(RBK, 16, Window::Now))), &on_15());
    assert_eq!(held.order, None);
    // Order and notice for different files.
    let mut other = rollback_order(RBK, 14, Window::Now);
    other.sha256 = "ff".repeat(32);
    let (state, _) = next(State::default(), Event::Rollback(Ok((release(14), other))), &on_15());
    assert_eq!(state, State::default());
}

#[test]
fn a_refused_rollback_only_sets_the_error() {
    for reason in [Reason::Replayed, Reason::BelowFloor, Reason::FromMismatch, Reason::NotOlder] {
        let (state, actions) = next(available(16), Event::Rollback(Err(reason)), &on_15());
        assert_eq!(state.error, Some(UpdateError::OrderInvalid));
        assert_eq!(state.error_detail.as_deref(), Some(reason.as_str()));
        assert_eq!(state.phase, UpdateState::Available);
        assert_eq!(state.target_version(), Some(16));
        assert!(actions.is_empty());
    }
}

#[test]
fn a_rollback_replaces_a_waiting_update_but_not_a_running_job() {
    let (update, _) = next(available(16), Event::Order(Ok(order(OID, 16, Window::Idle))), &busy_15());
    assert_eq!(update.phase, UpdateState::WaitingIdle);
    let (state, _) = next(update, rollback(RBK, 14, Window::Now), &on_15());
    assert_eq!(state.rollback_oid(), Some(RBK));
    assert_eq!(state.target_version(), Some(14));
    // A new rollback id starts its attempts again.
    let (state, _) = next(state, Event::Failed(UpdateError::DownloadFailed), &on_15());
    assert_eq!(state.attempts, 1);
    let (other, _) = next(state, rollback(RBK2, 14, Window::Now), &on_15());
    assert_eq!(other.rollback_oid(), Some(RBK2));
    assert_eq!(other.attempts, 1); // the new attempt it started at once
    // While downloading, nothing replaces the job.
    let (running, _) = next(State::default(), rollback(RBK, 14, Window::Now), &on_15());
    assert_eq!(running.phase, UpdateState::Downloading);
    let (same, _) = next(running, rollback(RBK2, 14, Window::Now), &on_15());
    assert_eq!(same.rollback_oid(), Some(RBK));
}

// The normal paths still never go down: an update order for an older version is not taken,
// "Güncelle" has nothing to install.
#[test]
fn normal_paths_still_refuse_a_downgrade() {
    let (state, _) = next(State::default(), Event::Order(Ok(order(OID, 14, Window::Now))), &on_15());
    assert_eq!(state, State::default());
    assert_eq!(check_install(&State::default(), 14, &on_15()), Err(NO_RELEASE));
}

// D1: an order the engine does not take now (a job under way) is not "seen": the runner asks
// `takes_rollback` first and stores the id only when it is true.
#[test]
fn a_rollback_during_a_running_job_is_not_taken_and_stays_usable() {
    let (running, _) = next(available(16), Event::Order(Ok(order(OID, 16, Window::Now))), &on_15());
    assert_eq!(running.phase, UpdateState::Downloading);
    let (r, o) = (release(14), rollback_order(RBK, 14, Window::Now));
    assert!(!takes_rollback(&running, &r, &o, 15));
    let (same, _) = next(running.clone(), Event::Rollback(Ok((r.clone(), o.clone()))), &on_15());
    assert_eq!(same.rollback_oid(), None);
    // Once the job ended (here: failed, waiting for its retry) the same order is taken.
    let (waiting, _) = next(running, Event::Failed(UpdateError::DownloadFailed), &on_15());
    assert!(takes_rollback(&waiting, &r, &o, 15));
    let (taken, _) = next(waiting, Event::Rollback(Ok((r, o))), &on_15());
    assert_eq!(taken.rollback_oid(), Some(RBK));
}

// D1: after a restart of the service the stored rollback (downloading) goes on with the same
// order: taken again, its attempts kept.
#[test]
fn a_rollback_resumes_after_a_restart_with_the_same_id() {
    let (state, _) = next(State::default(), rollback(RBK, 14, Window::Now), &on_15());
    assert_eq!(state.phase, UpdateState::Downloading);
    let stored = state.persisted(None).unwrap();
    assert_eq!(stored.oid.as_deref(), Some(RBK));
    let restored = State::restore(&Ok(Some(stored.clone())), NOW);
    assert_eq!(restored.phase, UpdateState::Idle);
    assert_eq!(
        crate::sense::update::rollback_seen::resumable_oid(restored.rollback_oid(), Some(&stored)).as_deref(),
        Some(RBK)
    );
    let (again, _) = next(restored, rollback(RBK, 14, Window::Now), &on_15());
    assert_eq!(again.rollback_oid(), Some(RBK));
    assert_eq!(again.phase, UpdateState::Downloading);
    assert_eq!(again.attempts, 2); // the restored attempt plus this one, same id
}
