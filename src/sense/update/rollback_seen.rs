//! Sense Remote (Sürüm 13, karar #181): rollback order ids this computer already accepted, so
//! the same signed order can never run twice (`rollback::verify` → `replayed`).
//!
//! - An id is written BEFORE anything is downloaded (`remember`); a write that fails refuses the
//!   order (nothing runs that could later be replayed).
//! - Each id is kept until its order's `exp + KEEP_AFTER_EXP_S` (after that the order is
//!   `expired` anyway), at most `MAX_SEEN` ids. A full list of live ids refuses a new one instead
//!   of forgetting an old one (32 rollbacks within a day is not normal use).
//! - Its own file, apart from the update store (`Persisted` keeps its format for older builds):
//!   Windows `<ProgramData>\SenseRemote\update\rollback-seen.json` (the protected folder,
//!   SYSTEM and Administrators only, `apply_win::prepare_update_dir`); macOS
//!   `/Library/Application Support/SenseRemote/rollback-seen.json` (root:wheel 0644, the
//!   `update.json` rules, `store_mac`). Only the privileged process reads and writes it.
//! - Unreadable or broken: treated as "every id seen" (fail closed), never as empty.
//!
//! The list logic and the file text are pure and tested on every platform.

use super::{
    engine::Event,
    manifest::Release,
    order::Order,
    rollback::is_rollback_id,
    store::{Persisted, StoredState},
};
use hbb_common::log;
use serde_derive::{Deserialize, Serialize};

/// File name in the privileged folder.
pub const FILE_NAME: &str = "rollback-seen.json";
/// Ids kept at most.
pub const MAX_SEEN: usize = 32;
/// How long an id stays after its order expired (the clock skew allowed for `exp`).
pub const KEEP_AFTER_EXP_S: i64 = 300;

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct Entry {
    oid: String,
    /// Unix seconds: forgotten after this.
    until: i64,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct FileV1 {
    v: u8,
    seen: Vec<Entry>,
}

/// The seen ids. `blocked` = the stored list could not be read: every id counts as seen.
#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct SeenList {
    entries: Vec<Entry>,
    blocked: bool,
}

impl SeenList {
    /// Nothing seen yet.
    pub const fn empty() -> Self {
        Self {
            entries: Vec::new(),
            blocked: false,
        }
    }

    /// What an unreadable store gives: nothing passes.
    pub fn blocked() -> Self {
        Self {
            entries: Vec::new(),
            blocked: true,
        }
    }

    /// Whether `oid` was accepted before and is still remembered at `now_s`.
    pub fn contains(&self, oid: &str, now_s: i64) -> bool {
        self.blocked || self.entries.iter().any(|e| e.oid == oid && e.until >= now_s)
    }

    /// Adds `oid` (order expiring at `exp`), dropping ids whose time is over. `Err` when the
    /// list is blocked or full of live ids.
    pub fn record(&mut self, oid: &str, exp: i64, now_s: i64) -> Result<(), String> {
        if self.blocked {
            return Err("seen list not readable".to_owned());
        }
        if !is_rollback_id(oid) {
            return Err("not a rollback id".to_owned());
        }
        self.entries.retain(|e| e.until >= now_s && e.oid != oid);
        if self.entries.len() >= MAX_SEEN {
            return Err("seen list full".to_owned());
        }
        self.entries.push(Entry {
            oid: oid.to_owned(),
            until: exp.saturating_add(KEEP_AFTER_EXP_S),
        });
        Ok(())
    }

    pub fn len(&self) -> usize {
        self.entries.len()
    }

    /// The stored text; `None` (nothing stored) is the empty list.
    pub fn parse(text: Option<&[u8]>) -> Self {
        let Some(bytes) = text else {
            return Self::default();
        };
        match serde_json::from_slice::<FileV1>(bytes) {
            Ok(file)
                if file.v == 1
                    && file.seen.len() <= MAX_SEEN
                    && file.seen.iter().all(|e| is_rollback_id(&e.oid)) =>
            {
                Self {
                    entries: file.seen,
                    blocked: false,
                }
            }
            _ => Self::blocked(),
        }
    }

    pub fn to_bytes(&self) -> Vec<u8> {
        let file = FileV1 {
            v: 1,
            seen: self.entries.clone(),
        };
        let mut bytes = serde_json::to_vec(&file).unwrap_or_default();
        bytes.push(b'\n');
        bytes
    }
}

/// The stored list; blocked when it can not be read (or on a platform without updates).
pub fn load() -> SeenList {
    match read_bytes() {
        Ok(bytes) => SeenList::parse(bytes.as_deref()),
        Err(err) => {
            log::error!("Sense Remote: rollback seen list not readable: {err}");
            SeenList::blocked()
        }
    }
}

/// The rollback this computer is working on, so that the panel's next copy of the same order
/// (it sends it with every answer until `have.oid` names it) is not taken for a replay: the
/// engine's own held order, else after a restart a stored job that is not finished (waiting,
/// downloading, verifying) with a rollback id. A finished, failed, cancelled or other job gives
/// nothing: its order is a replay. Expiry, device and `from` are checked before this anyway.
pub fn resumable_oid(engine_oid: Option<&str>, stored: Option<&Persisted>) -> Option<String> {
    if let Some(oid) = engine_oid {
        return Some(oid.to_owned());
    }
    let stored = stored?;
    let unfinished = matches!(
        stored.state,
        StoredState::Available
            | StoredState::Scheduled
            | StoredState::WaitingIdle
            | StoredState::Downloading
            | StoredState::Verifying
    );
    stored
        .oid
        .as_deref()
        .filter(|oid| unfinished && is_rollback_id(oid))
        .map(str::to_owned)
}

/// IO: a verified rollback order's id goes to the list right before the engine takes it, and
/// only when it does (`takes`, the engine's own rule for this state: a job under way first
/// finishes, and an order it does not take now must still be usable with the next answer). A
/// rollback the engine already works on (`held_oid`) is not written again. When the id can not
/// be stored the order is refused (`replayed`: it must not run without the replay guard).
pub fn remember(
    event: Event,
    held_oid: Option<&str>,
    now_s: i64,
    takes: impl FnOnce(&Release, &Order) -> bool,
) -> Event {
    let Event::Rollback(Ok((release, order))) = event else {
        return event;
    };
    if held_oid == Some(order.oid.as_str()) || !takes(&release, &order) {
        return Event::Rollback(Ok((release, order)));
    }
    let mut list = load();
    let stored = list
        .record(&order.oid, order.exp, now_s)
        .and_then(|()| write_bytes(&list.to_bytes()));
    match stored {
        Ok(()) => Event::Rollback(Ok((release, order))),
        Err(err) => {
            log::error!("Sense Remote: rollback order refused, id not stored: {err}");
            Event::Rollback(Err(super::manifest::Reason::Replayed))
        }
    }
}

fn read_bytes() -> Result<Option<Vec<u8>>, String> {
    #[cfg(windows)]
    {
        let dir = super::apply_win::prepare_update_dir().ok_or("update folder not safe")?;
        let path = dir.join(FILE_NAME);
        match std::fs::symlink_metadata(&path) {
            Ok(meta) if meta.file_type().is_file() => {}
            Ok(_) => return Err("not a plain file".to_owned()),
            Err(err) if err.kind() == std::io::ErrorKind::NotFound => return Ok(None),
            Err(err) => return Err(err.to_string()),
        }
        let bytes = std::fs::read(&path).map_err(|err| err.to_string())?;
        if bytes.len() > 16 * 1024 {
            return Err("file too large".to_owned());
        }
        Ok(Some(bytes))
    }
    #[cfg(target_os = "macos")]
    {
        super::store_mac::read_root_file(FILE_NAME)
    }
    #[cfg(not(any(windows, target_os = "macos")))]
    {
        Err(super::UNSUPPORTED.to_owned())
    }
}

fn write_bytes(bytes: &[u8]) -> Result<(), String> {
    #[cfg(windows)]
    {
        let dir = super::apply_win::prepare_update_dir().ok_or("update folder not safe")?;
        let temp = dir.join(format!(".{FILE_NAME}.tmp"));
        let _ = std::fs::remove_file(&temp);
        std::fs::write(&temp, bytes).map_err(|err| format!("write: {err}"))?;
        // Replaces the old file (MoveFileEx with REPLACE_EXISTING).
        std::fs::rename(&temp, dir.join(FILE_NAME)).map_err(|err| {
            let _ = std::fs::remove_file(&temp);
            format!("rename: {err}")
        })
    }
    #[cfg(target_os = "macos")]
    {
        super::store_mac::write_root_file(FILE_NAME, bytes)
    }
    #[cfg(not(any(windows, target_os = "macos")))]
    {
        let _ = bytes;
        Err(super::UNSUPPORTED.to_owned())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const A: &str = "rbk_VGVzdFJvbGxiYWNrMDAwMQ";
    const B: &str = "rbk_T3RoZXJSb2xsYmFjazAxMA";
    const NOW: i64 = 1_800_000_000;

    fn id(n: usize) -> String {
        format!("rbk_{n:022}")
    }

    #[test]
    fn remembers_until_exp_plus_skew() {
        let mut list = SeenList::default();
        assert!(!list.contains(A, NOW));
        list.record(A, NOW + 100, NOW).unwrap();
        assert!(list.contains(A, NOW));
        assert!(list.contains(A, NOW + 100 + KEEP_AFTER_EXP_S));
        assert!(!list.contains(A, NOW + 101 + KEEP_AFTER_EXP_S));
        assert!(!list.contains(B, NOW));
    }

    #[test]
    fn survives_a_restart_through_the_file_text() {
        let mut list = SeenList::default();
        list.record(A, NOW + 86_400, NOW).unwrap();
        list.record(B, NOW + 86_400, NOW).unwrap();
        let again = SeenList::parse(Some(&list.to_bytes()));
        assert_eq!(again, list);
        assert!(again.contains(A, NOW + 3600) && again.contains(B, NOW + 3600));
    }

    #[test]
    fn nothing_stored_is_empty_but_broken_is_blocked() {
        assert_eq!(SeenList::parse(None), SeenList::default());
        for bad in [
            &b""[..],
            b"not json",
            br#"{"v":2,"seen":[]}"#,
            br#"{"v":1,"seen":[],"x":1}"#,
            br#"{"v":1,"seen":[{"oid":"upd_0123456789abcdef","until":1}]}"#,
        ] {
            let list = SeenList::parse(Some(bad));
            assert!(list.contains(A, NOW), "{}", String::from_utf8_lossy(bad));
            assert!(list.clone().record(A, NOW, NOW).is_err());
        }
        assert!(SeenList::blocked().contains(B, NOW));
    }

    #[test]
    fn full_of_live_ids_refuses_instead_of_forgetting() {
        let mut list = SeenList::default();
        for n in 0..MAX_SEEN {
            list.record(&id(n), NOW + 86_400, NOW).unwrap();
        }
        assert_eq!(list.len(), MAX_SEEN);
        assert!(list.record(A, NOW + 86_400, NOW).is_err());
        assert!(list.contains(&id(0), NOW));
        // Once their time is over, room again.
        let later = NOW + 86_400 + KEEP_AFTER_EXP_S + 1;
        list.record(A, later + 86_400, later).unwrap();
        assert_eq!(list.len(), 1);
    }

    #[test]
    fn only_rollback_ids_are_recorded() {
        let mut list = SeenList::default();
        assert!(list.record("upd_0123456789abcdef", NOW, NOW).is_err());
        assert_eq!(list.len(), 0);
    }

    // D1: the same rollback after a restart of the service goes on; a finished, failed or
    // cancelled one (or another job) is a replay.
    #[test]
    fn a_stored_unfinished_rollback_is_resumed() {
        let stored = |state, oid: &str| Persisted {
            state,
            target: Some(13),
            from: Some(14),
            from_id: None,
            from_key_hash: None,
            oid: Some(oid.to_owned()),
            source: Some(crate::sense::update::UpdateSource::Panel),
            attempts: 1,
            last_error: None,
            started_at: None,
            healthy_at: None,
        };
        assert_eq!(resumable_oid(Some(B), None), Some(B.to_owned()));
        assert_eq!(resumable_oid(None, None), None);
        for state in [
            StoredState::Available,
            StoredState::Scheduled,
            StoredState::WaitingIdle,
            StoredState::Downloading,
            StoredState::Verifying,
        ] {
            assert_eq!(resumable_oid(None, Some(&stored(state, A))), Some(A.to_owned()), "{state:?}");
        }
        for state in [
            StoredState::Idle,
            StoredState::Installing,
            StoredState::Unhealthy,
            StoredState::Installed,
            StoredState::Failed,
            StoredState::RolledBack,
        ] {
            assert_eq!(resumable_oid(None, Some(&stored(state, A))), None, "{state:?}");
        }
        // An update order's job never makes a rollback id resumable.
        assert_eq!(
            resumable_oid(None, Some(&stored(StoredState::Downloading, "upd_0123456789abcdef"))),
            None
        );
        // The verifier: the stored job's own id passes although seen; another id is a replay.
        let mut seen = SeenList::empty();
        seen.record(A, NOW + 3600, NOW).unwrap();
        let resumed = resumable_oid(None, Some(&stored(StoredState::Downloading, A)));
        assert!(seen.contains(A, NOW) && resumed.as_deref() == Some(A));
        assert_ne!(resumed.as_deref(), Some(B));
    }

    #[test]
    fn recording_the_same_id_again_keeps_one_entry() {
        let mut list = SeenList::default();
        list.record(A, NOW + 10, NOW).unwrap();
        list.record(A, NOW + 20, NOW).unwrap();
        assert_eq!(list.len(), 1);
    }

    // Other events and an order the engine already holds pass without touching the store.
    #[test]
    fn remember_passes_other_events_untouched() {
        let tick = remember(Event::Tick, None, NOW, |_, _| true);
        assert_eq!(tick, Event::Tick);
        let refused = remember(
            Event::Rollback(Err(super::super::manifest::Reason::Expired)),
            None,
            NOW,
            |_, _| true,
        );
        assert_eq!(refused, Event::Rollback(Err(super::super::manifest::Reason::Expired)));
    }

    // Where nothing can be stored (Linux) an accepted order is refused, never let through.
    #[cfg(not(any(windows, target_os = "macos")))]
    #[test]
    fn without_a_store_the_order_is_refused() {
        use crate::sense::update::{
            manifest::{BuildStatement, Reason, Release, PLATFORM_WINDOWS},
            order::{Order, Window},
            JobKind,
        };
        let build = BuildStatement {
            k: "8899aabbccddeeff".to_owned(),
            version: 13,
            platform: PLATFORM_WINDOWS.to_owned(),
            file: "SenseRemote-Kurulum-13.exe".to_owned(),
            sha256: "a1".repeat(32),
            size: 1,
            commit: "0".repeat(40),
            run_id: 1,
            iat: NOW,
        };
        let release = Release {
            k: "0011223344556677".to_owned(),
            version: 13,
            platform: PLATFORM_WINDOWS.to_owned(),
            file: build.file.clone(),
            url: String::new(),
            sha256: build.sha256.clone(),
            size: 1,
            notes_url: None,
            notes_summary: None,
            published_at: NOW,
            iat: NOW,
            exp: NOW + 3600,
            build,
        };
        let order = Order {
            k: "0011223344556677".to_owned(),
            oid: A.to_owned(),
            version: 13,
            platform: release.platform.clone(),
            sha256: release.sha256.clone(),
            window: Window::Idle,
            iat: NOW,
            exp: NOW + 3600,
            kind: JobKind::Rollback,
        };
        let held = remember(Event::Rollback(Ok((release.clone(), order.clone()))), Some(A), NOW, |_, _| true);
        assert!(matches!(held, Event::Rollback(Ok(_))));
        // Not taken by the engine now (a job under way): nothing stored, the order stays usable.
        let later = remember(Event::Rollback(Ok((release.clone(), order.clone()))), None, NOW, |_, _| false);
        assert!(matches!(later, Event::Rollback(Ok(_))));
        let fresh = remember(Event::Rollback(Ok((release, order))), None, NOW, |_, _| true);
        assert_eq!(fresh, Event::Rollback(Err(Reason::Replayed)));
    }
}
