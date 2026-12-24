//! Sense Remote (Sürüm 22): how long a new version really had to declare itself healthy.
//!
//! The guard compared wall clock times: a computer that slept or was without power in the middle
//! of an update came back with the five minutes long over, and the guard put the old version
//! back before the new one had started; a clock set back kept it waiting. Now only the time the
//! computer was awake counts, added up from one guard run to the next in
//! `guard-watch.json` (beside the copy of the old version, only the guard writes it):
//! - same boot: the time the "awake" clock moved since the last run;
//! - after a restart (that clock is lower): at least `AFTER_BOOT_S` are left, at most `BOOTS`
//!   times; one restart more, or `RUNS` guard runs, and the time is over whatever the clocks
//!   say, so a computer that restarts again and again still rolls back;
//! - the same second as the last run says nothing (the start-up and the minute trigger can fall
//!   together): only the run counts;
//! - no clock, or the file can not be written: `None`, the guard uses the wall clock as before.

use serde_derive::{Deserialize, Serialize};
use std::path::Path;

pub const FILE: &str = "guard-watch.json";
/// Left to the new version after a restart.
const AFTER_BOOT_S: i64 = 120;
/// Restarts that get it, the fourth included: a service that starts at last is not cut off.
const BOOTS: u32 = 4;
/// Guard runs (one a minute, one at every start) without a healthy version. Ends every loop the
/// clock does not show: restarts always a little later after the start look like one long run.
const RUNS: u32 = 20;

#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct Watch {
    /// `Persisted::started_at`: another installation starts from zero.
    pub started_at: i64,
    /// The awake clock at the last run (seconds since the computer started).
    pub clock: i64,
    /// Awake time counted so far.
    pub awake: i64,
    #[serde(default)]
    pub boots: u32,
    #[serde(default)]
    pub runs: u32,
}

/// Pure: the next `Watch`.
pub fn advance(before: Option<&Watch>, started_at: i64, clock: i64) -> Watch {
    let before = before.filter(|w| w.started_at == started_at && w.awake >= 0);
    let Some(before) = before else {
        return Watch { started_at, clock, ..Default::default() };
    };
    let (mut awake, mut boots) = (before.awake, before.boots);
    let runs = before.runs.saturating_add(1);
    if clock >= before.clock {
        awake = awake.saturating_add(clock - before.clock);
    } else {
        boots = boots.saturating_add(1);
        if boots <= BOOTS {
            awake = awake.min(super::guard::HEALTH_TIMEOUT_S - AFTER_BOOT_S);
        }
    }
    if boots > BOOTS || runs >= RUNS {
        awake = awake.max(super::guard::HEALTH_TIMEOUT_S + 1);
    }
    Watch { started_at, clock, awake, boots, runs }
}

/// Awake seconds since the installation `started_at`, counted up to `clock` and stored.
pub fn awake_s(file: &Path, started_at: i64, clock: Option<i64>) -> Option<i64> {
    let before = std::fs::read(file)
        .ok()
        .and_then(|bytes| serde_json::from_slice::<Watch>(&bytes).ok());
    let next = advance(before.as_ref(), started_at, clock?);
    let bytes = serde_json::to_vec(&next).ok()?;
    let temp = file.with_extension("tmp");
    let written = std::fs::write(&temp, bytes).and_then(|()| std::fs::rename(&temp, file));
    if let Err(err) = written {
        hbb_common::log::warn!("Sense Remote: guard time not stored: {err}");
        return None;
    }
    Some(next.awake)
}

/// Seconds this computer has been awake since it started; `None` = not readable.
#[cfg(unix)]
pub fn clock() -> Option<i64> {
    use hbb_common::libc;
    // macOS: MONOTONIC runs on while asleep, UPTIME_RAW does not. Linux: MONOTONIC stops.
    #[cfg(target_os = "macos")]
    const ID: libc::clockid_t = libc::CLOCK_UPTIME_RAW;
    #[cfg(not(target_os = "macos"))]
    const ID: libc::clockid_t = libc::CLOCK_MONOTONIC;
    // SAFETY: plain values; the call only fills `ts`.
    let mut ts: libc::timespec = unsafe { std::mem::zeroed() };
    (unsafe { libc::clock_gettime(ID, &mut ts) } == 0).then_some(ts.tv_sec as i64)
}

#[cfg(windows)]
pub fn clock() -> Option<i64> {
    #[link(name = "kernel32")]
    extern "system" {
        // 100 ns units since the start, without sleep and hibernation (Windows 7 and later).
        fn QueryUnbiasedInterruptTime(time: *mut u64) -> i32;
    }
    let mut time = 0u64;
    // SAFETY: the call only fills `time`.
    (unsafe { QueryUnbiasedInterruptTime(&mut time) } != 0).then_some((time / 10_000_000) as i64)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::sense::update::guard::HEALTH_TIMEOUT_S;

    /// Guard runs at these awake clock values; the counted time after each.
    fn runs(clocks: &[i64]) -> Vec<i64> {
        let mut watch: Option<Watch> = None;
        clocks
            .iter()
            .map(|clock| {
                let next = advance(watch.as_ref(), 1000, *clock);
                let awake = next.awake;
                watch = Some(next);
                awake
            })
            .collect()
    }

    #[test]
    fn sleep_does_not_count_and_awake_time_does() {
        // The awake clock hardly moves through a night, whatever the wall clock says.
        assert_eq!(runs(&[500, 560, 565, 625]), [0, 60, 65, 125]);
        // Short wake-ups add up: a version that never gets healthy is not kept for ever.
        let clocks: Vec<i64> = (0..80).map(|i| 500 + i * 5).collect();
        assert!(*runs(&clocks).last().unwrap() > HEALTH_TIMEOUT_S);
    }

    #[test]
    fn a_power_cut_leaves_the_new_version_time_to_start() {
        // 290 s counted, then the power goes and comes back two days later.
        let after = runs(&[500, 790, 20, 80, 140, 141]);
        assert_eq!(after[2], HEALTH_TIMEOUT_S - AFTER_BOOT_S);
        assert!(after[4] <= HEALTH_TIMEOUT_S && after[5] > HEALTH_TIMEOUT_S);
        // Early cut: what was left stays.
        assert_eq!(runs(&[500, 530, 20, 80]), [0, 30, 30, 90]);
    }

    #[test]
    fn endless_restarts_still_end_in_a_rollback() {
        let mut clocks = Vec::new();
        for _ in 0..20 {
            clocks.extend([90, 100, 10]);
        }
        assert!(*runs(&clocks).last().unwrap() > HEALTH_TIMEOUT_S);
        // One guard run after each start, a little earlier each time: the fifth restart ends it.
        let earlier = runs(&[90, 80, 70, 60, 50, 40]);
        assert!(earlier[4] <= HEALTH_TIMEOUT_S && earlier[5] > HEALTH_TIMEOUT_S, "{earlier:?}");
        // Always as long after the start, or a little later: no restart to see, the number of
        // runs ends it.
        for clocks in [vec![60; 40], (60..100).collect::<Vec<i64>>()] {
            let counted = runs(&clocks);
            let (before, over) = counted.split_at(RUNS as usize);
            assert!(before.iter().all(|t| *t <= HEALTH_TIMEOUT_S), "{counted:?}");
            // Once over it stays over.
            assert!(over.iter().all(|t| *t > HEALTH_TIMEOUT_S), "{counted:?}");
        }
    }

    // The start-up trigger and the minute trigger in the same second are one start.
    #[test]
    fn two_runs_in_the_same_second_are_no_restart() {
        let mut watch = advance(None, 1000, 500);
        for _ in 0..6 {
            watch = advance(Some(&watch), 1000, 500);
        }
        assert_eq!((watch.awake, watch.boots, watch.runs), (0, 0, 6));
        // All restarts are still there for real ones.
        let after = advance(Some(&watch), 1000, 20);
        assert_eq!((after.boots, after.awake), (1, 0));
    }

    // Restarted four times while installing, the time nearly over before each: the service gets
    // its time after the last start too, and no more than that.
    #[test]
    fn the_fourth_restart_leaves_the_service_time_as_well() {
        let mut clocks = vec![10];
        for _ in 0..4 {
            clocks.extend([100, 10]);
        }
        clocks.extend([10 + AFTER_BOOT_S, 11 + AFTER_BOOT_S]);
        let counted = runs(&clocks);
        assert_eq!(counted[8], HEALTH_TIMEOUT_S - AFTER_BOOT_S, "{counted:?}");
        assert!(counted[9] <= HEALTH_TIMEOUT_S && counted[10] > HEALTH_TIMEOUT_S, "{counted:?}");
    }

    #[test]
    fn another_installation_starts_from_zero() {
        let old = Watch { started_at: 1, clock: 10, awake: 900, boots: 9, runs: 30 };
        assert_eq!(advance(Some(&old), 2, 50), Watch { started_at: 2, clock: 50, awake: 0, ..Default::default() });
    }

    #[test]
    fn the_time_is_kept_between_runs_or_not_known_at_all() {
        let dir = std::env::temp_dir().join(format!("sense-guard-watch-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        // The folder is missing (or full): no answer, the caller goes by the wall clock.
        assert_eq!(awake_s(&dir.join(FILE), 7, Some(10)), None);
        std::fs::create_dir_all(&dir).unwrap();
        assert_eq!(awake_s(&dir.join(FILE), 7, Some(10)), Some(0));
        assert_eq!(awake_s(&dir.join(FILE), 7, Some(70)), Some(60));
        assert_eq!(awake_s(&dir.join(FILE), 7, None), None);
        // Half written by a power cut: counted anew.
        std::fs::write(dir.join(FILE), "{\"star").unwrap();
        assert_eq!(awake_s(&dir.join(FILE), 7, Some(100)), Some(0));
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn the_awake_clock_runs_forward() {
        let a = clock().unwrap();
        assert!(a > 0 && clock().unwrap() >= a);
    }
}
