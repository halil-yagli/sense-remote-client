//! Sense Remote (update plan 2026-11-21, §5.2): the guard. Package U2 (decision) with U3 / U4
//! (the actions, `super::apply`).
//!
//! Before an installation the old program is copied aside and a guard is registered that runs
//! from that copy (`--sense-update-guard`; Windows: scheduled task as SYSTEM at start-up and
//! every minute; macOS: launchd job as root, `RunAtLoad` + every 60 s). An installation only
//! becomes permanent once the new version declared itself healthy (§5.3); a new version that
//! is broken can therefore not prevent the rollback, and a power cut continues at boot.
//!
//! `decide`:
//! - `installing`, no `healthy_at`, `now - started_at > HEALTH_TIMEOUT_S` → roll back
//! - `unhealthy` → roll back at once
//! - `installed` (healthy), `rolled_back`, `failed` → remove the guard (the copy of the old
//!   version stays until the next update)
//! - Sense Remote (Sürüm 22): the 300 s are time the computer was awake (`guard_watch`), and on
//!   macOS the update script, which checks and undoes its own work, is left to finish first
//! - store unreadable or breaking its rules → do nothing and log (safe side)
//! - anything else → nothing

use super::store::{Persisted, StoredState};
use hbb_common::log;

/// How long a new version has to declare itself healthy.
pub const HEALTH_TIMEOUT_S: i64 = 300;
/// How long (awake) a running update script holds the guard back.
const SCRIPT_MAX_S: i64 = 900;
/// The same on the wall clock, when the awake time is not known (a night's sleep fits in).
const SCRIPT_MAX_WALL_S: i64 = 12 * 3600;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum GuardAction {
    /// `super::apply::roll_back`.
    RollBack,
    /// `super::apply::remove_guard`.
    RemoveGuard,
    Nothing,
}

/// Pure. `state` is `store::read()` as it came.
pub fn decide(state: &Result<Option<Persisted>, String>, now_s: i64) -> GuardAction {
    let Ok(Some(state)) = state else {
        return GuardAction::Nothing; // unreadable or broken: the safe side
    };
    match state.state {
        StoredState::Unhealthy => GuardAction::RollBack,
        StoredState::Installing => match (state.healthy_at, state.started_at) {
            // A start time in the future (clock moved back) waits rather than rolls back.
            (None, Some(started)) if now_s - started > HEALTH_TIMEOUT_S => GuardAction::RollBack,
            _ => GuardAction::Nothing,
        },
        StoredState::Installed => {
            if state.healthy_at.is_some() {
                GuardAction::RemoveGuard
            } else {
                GuardAction::Nothing // breaks the rule: healthy without a time
            }
        }
        StoredState::RolledBack | StoredState::Failed => GuardAction::RemoveGuard,
        _ => GuardAction::Nothing,
    }
}

/// Pure: the time `decide` works with. `awake_s` = awake time since `started_at` (`None` = not
/// known: the wall clock, as before Sürüm 22).
pub fn decision_time(
    started_at: Option<i64>,
    now_s: i64,
    awake_s: Option<i64>,
    script_running: bool,
) -> i64 {
    let Some(started) = started_at else {
        return now_s;
    };
    let (mut awake, script_max) = match awake_s {
        Some(awake) => (awake, SCRIPT_MAX_S),
        None => (now_s.saturating_sub(started), SCRIPT_MAX_WALL_S),
    };
    if script_running && awake <= script_max {
        awake = awake.min(HEALTH_TIMEOUT_S);
    }
    started.saturating_add(awake)
}

/// The update script of macOS (`platform/macos.rs`) still works on the installation.
fn update_script_running() -> bool {
    #[cfg(target_os = "macos")]
    {
        std::process::Command::new("/usr/bin/pgrep")
            .args(["-U", "0", "-f", "/rustdesk_update.sh"])
            .output()
            .is_ok_and(|output| output.status.success())
    }
    #[cfg(not(target_os = "macos"))]
    false
}

/// `--sense-update-guard`: reads the store, decides, acts. Returns the exit code (0 = nothing
/// to do or done, 1 = the action failed; the guard runs again a minute later).
pub fn run() -> i32 {
    let stored = super::store::read();
    if let Err(err) = &stored {
        log::warn!("Sense Remote: update guard: store not usable: {err}");
    }
    let now_s = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_secs() as i64)
        .unwrap_or(0);
    let installing = match &stored {
        Ok(Some(state)) if state.state == StoredState::Installing => state.started_at,
        _ => None,
    };
    let awake_s = installing.and_then(|started| {
        let file = super::apply::guard_watch_file()?;
        super::guard_watch::awake_s(&file, started, super::guard_watch::clock())
    });
    let script = installing.is_some() && update_script_running();
    let action = decide(&stored, decision_time(installing, now_s, awake_s, script));
    let result = match action {
        GuardAction::Nothing => return 0,
        GuardAction::RollBack => super::apply::roll_back(),
        GuardAction::RemoveGuard => super::apply::remove_guard(),
    };
    match result {
        Ok(()) => {
            log::info!("Sense Remote: update guard: {action:?} done");
            0
        }
        Err(err) => {
            log::error!("Sense Remote: update guard: {action:?} failed: {}", err.as_str());
            1
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const NOW: i64 = 1_795_000_000;

    fn stored(state: StoredState, started_at: Option<i64>, healthy_at: Option<i64>) -> Persisted {
        Persisted {
            state,
            target: Some(4),
            from: Some(3),
            from_id: None,
            from_key_hash: None,
            oid: None,
            source: None,
            attempts: 1,
            last_error: None,
            started_at,
            healthy_at,
        }
    }

    fn decide_on(state: StoredState, started_at: Option<i64>, healthy_at: Option<i64>) -> GuardAction {
        decide(&Ok(Some(stored(state, started_at, healthy_at))), NOW)
    }

    // Sense Remote (Sürüm 22): sleep, a long power cut, a clock set back, a slow script.
    #[test]
    fn only_awake_time_ends_the_wait() {
        use GuardAction::*;
        let state = Ok(Some(stored(StoredState::Installing, Some(NOW), None)));
        let act = |now, awake, script| decide(&state, decision_time(Some(NOW), now, awake, script));
        // Two days asleep or without power: the new version has not had its time yet.
        assert_eq!(act(NOW + 172_800, Some(40), false), Nothing);
        assert_eq!(act(NOW + 172_800, Some(301), false), RollBack);
        // The clock was set back: it does not wait for the old time.
        assert_eq!(act(NOW - 86_400, Some(301), false), RollBack);
        // The script still works: left alone, but not for ever.
        assert_eq!(act(NOW + 400, Some(400), true), Nothing);
        assert_eq!(act(NOW + 1000, Some(901), true), RollBack);
        // The awake time is not known: the wall clock, as before.
        assert_eq!(act(NOW + 301, None, false), RollBack);
        assert_eq!(act(NOW + 299, None, true), Nothing);
        assert_eq!(act(NOW - 86_400, None, false), Nothing);
        // The time file can not be written (full disk): the script is still left to finish.
        assert_eq!(act(NOW + 301, None, true), Nothing);
        assert_eq!(act(NOW + 12 * 3600 + 1, None, true), RollBack);
        // A broken new version never waits.
        let broken = Ok(Some(stored(StoredState::Unhealthy, Some(NOW), None)));
        assert_eq!(decide(&broken, decision_time(None, NOW, None, true)), RollBack);
    }

    // The table of plan §5.2.
    #[test]
    fn decision_table() {
        use GuardAction::*;
        use StoredState as S;
        // installing, not healthy, more than 300 s: roll back.
        assert_eq!(decide_on(S::Installing, Some(NOW - 301), None), RollBack);
        assert_eq!(decide_on(S::Installing, Some(NOW - 300), None), Nothing);
        assert_eq!(decide_on(S::Installing, Some(NOW + 600), None), Nothing);
        assert_eq!(decide_on(S::Installing, Some(NOW - 3600), Some(NOW - 3500)), Nothing);
        // installing without a start time breaks the rules: nothing.
        assert_eq!(decide_on(S::Installing, None, None), Nothing);
        // unhealthy: at once.
        assert_eq!(decide_on(S::Unhealthy, Some(NOW), None), RollBack);
        assert_eq!(decide_on(S::Unhealthy, None, None), RollBack);
        // installed (healthy), rolled back, failed: the guard goes.
        assert_eq!(decide_on(S::Installed, Some(NOW - 100), Some(NOW - 50)), RemoveGuard);
        assert_eq!(decide_on(S::Installed, Some(NOW - 100), None), Nothing);
        assert_eq!(decide_on(S::RolledBack, None, None), RemoveGuard);
        assert_eq!(decide_on(S::Failed, None, None), RemoveGuard);
        // everything before an installation: nothing.
        for state in [
            S::Idle,
            S::Available,
            S::Scheduled,
            S::WaitingIdle,
            S::Downloading,
            S::Verifying,
        ] {
            assert_eq!(decide_on(state, Some(NOW - 9999), None), Nothing, "{state:?}");
        }
        // unreadable or missing store: nothing.
        assert_eq!(decide(&Err("owner".to_owned()), NOW), Nothing);
        assert_eq!(decide(&Ok(None), NOW), Nothing);
    }
}
