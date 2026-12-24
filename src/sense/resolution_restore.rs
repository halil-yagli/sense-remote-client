//! Sense Remote (Sürüm 21): the screen resolutions a session changed, on disk, so the original
//! comes back even when this process ends before the session does (restart, Windows user change,
//! service stop, crash). On Windows such a change is written to the registry and stays.
//!
//! `display_service` tells [`changed`] and [`restored`]; a new `--server` calls [`at_start`].
//! There a screen is set back only while it still has the size the session gave it: a size
//! somebody chose since then is left alone. Only display names and sizes, no session data.

use hbb_common::{config::Config, log};
use serde_derive::{Deserialize, Serialize};
use std::{
    collections::BTreeMap,
    path::Path,
    sync::Mutex,
    time::{Duration, SystemTime, UNIX_EPOCH},
};

const FILE: &str = "sense_resolutions.json";
/// Older entries are dropped: nobody waits for that size any more.
const MAX_AGE_S: i64 = 7 * 24 * 3600;
/// A screen may appear seconds after the service (computer start, user change).
const TRIES: u32 = 6;
const TRY_EVERY: Duration = Duration::from_secs(10);

static FILE_LOCK: Mutex<()> = Mutex::new(());
/// Held while a screen's size is read and changed (S22): taken before every other lock here.
static SCREENS: Mutex<()> = Mutex::new(());

/// One change of a screen's size at a time: a session's, its undoing and [`at_start`].
pub fn screens() -> std::sync::MutexGuard<'static, ()> {
    SCREENS.lock().unwrap_or_else(|e| e.into_inner())
}

type Size = (i32, i32);

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
struct Entry {
    original: Size,
    changed: Size,
    at: i64,
}

type Entries = BTreeMap<String, Entry>;

#[derive(Debug, PartialEq, Eq)]
enum Step {
    /// Set back to this size.
    Restore(Size),
    /// Nothing to do any more.
    Forget,
    /// The screen is not there (yet).
    Wait,
}

fn step(entry: &Entry, current: Option<Size>, now: i64) -> Step {
    if now - entry.at > MAX_AGE_S {
        return Step::Forget;
    }
    match current {
        None => Step::Wait,
        Some(size) if size == entry.changed && size != entry.original => {
            Step::Restore(entry.original)
        }
        Some(_) => Step::Forget,
    }
}

/// A change follows an earlier one that was never undone: the first original stays.
fn record(entries: &mut Entries, name: &str, original: Size, changed: Size, now: i64) {
    let original = match entries.get(name) {
        Some(old) if old.changed == original => old.original,
        _ => original,
    };
    entries.insert(
        name.to_owned(),
        Entry {
            original,
            changed,
            at: now,
        },
    );
}

/// The change just recorded did not happen, the screen still has `actual`: an earlier change
/// stays recorded with its original.
fn undo(entries: &mut Entries, name: &str, actual: Size) {
    if let Some(entry) = entries.get_mut(name) {
        entry.changed = actual;
        if entry.original == actual {
            entries.remove(name);
        }
    }
}

fn read(path: &Path) -> Entries {
    std::fs::read_to_string(path)
        .ok()
        .and_then(|text| serde_json::from_str(&text).ok())
        .unwrap_or_default()
}

/// Temporary file, then rename; no entries = no file.
fn write(path: &Path, entries: &Entries) -> std::io::Result<()> {
    if entries.is_empty() {
        return match std::fs::remove_file(path) {
            Err(err) if err.kind() != std::io::ErrorKind::NotFound => Err(err),
            _ => Ok(()),
        };
    }
    let tmp = path.with_extension("json.tmp");
    std::fs::write(&tmp, serde_json::to_string(entries)?)?;
    std::fs::rename(&tmp, path)
}

fn update(path: &Path, change: impl FnOnce(&mut Entries)) {
    let _one = FILE_LOCK.lock().unwrap_or_else(|e| e.into_inner());
    let before = read(path);
    let mut entries = before.clone();
    change(&mut entries);
    if entries != before {
        if let Err(err) = write(path, &entries) {
            log::warn!("Sense Remote: changed resolution not stored: {err}");
        }
    }
}

fn now_s() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0, |d| d.as_secs() as i64)
}

/// A session is about to change the resolution of a screen.
pub fn changed(name: &str, original: Size, changed: Size) {
    update(&Config::path(FILE), |entries| {
        record(entries, name, original, changed, now_s())
    });
}

/// The system refused the change told to [`changed`].
pub fn refused(name: &str, actual: Size) {
    update(&Config::path(FILE), |entries| undo(entries, name, actual));
}

/// The screen has its original resolution again.
pub fn restored(name: &str) {
    update(&Config::path(FILE), |entries| {
        entries.remove(name);
    });
}

/// One pass over the stored entries; true = some screen is still missing.
fn pass(
    path: &Path,
    now: i64,
    current: impl Fn(&str) -> Option<Size>,
    set: impl Fn(&str, Size) -> bool,
) -> bool {
    let entries = {
        let _one = FILE_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        read(path)
    };
    let mut missing = false;
    for (name, entry) in &entries {
        // A session that starts now changes this screen before the look or after the change.
        let _one = screens();
        let done = match step(entry, current(name), now) {
            Step::Restore(size) => set(name, size),
            Step::Forget => true,
            Step::Wait => false,
        };
        if done {
            // Only the entry seen here: a session may have written a new one meanwhile.
            update(path, |all| {
                if all.get(name) == Some(entry) {
                    all.remove(name);
                }
            });
        }
        missing |= !done;
    }
    missing
}

/// A new `--server`: what an ended one could not set back. `in_session` names the screens a
/// session of this process changed; they are set back when that session ends.
pub fn at_start(in_session: fn(&str) -> bool) {
    let path = Config::path(FILE);
    if !path.exists() {
        return;
    }
    let work = move || {
        for _ in 0..TRIES {
            let missing = pass(
                &path,
                now_s(),
                |name| {
                    if in_session(name) {
                        return None;
                    }
                    crate::platform::current_resolution(name)
                        .ok()
                        .map(|r| (r.width, r.height))
                },
                |name, (w, h)| {
                    log::info!("Sense Remote: resolution of '{name}' set back to {w}x{h} after a restart");
                    crate::platform::change_resolution(name, w as _, h as _)
                        .map_err(|err| log::warn!("Sense Remote: resolution not set back: {err}"))
                        .is_ok()
                },
            );
            if !missing {
                return;
            }
            std::thread::sleep(TRY_EVERY);
        }
    };
    if let Err(err) = std::thread::Builder::new()
        .name("sense-resolution".to_owned())
        .spawn(work)
    {
        log::warn!("Sense Remote: resolution restore not started: {err}");
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::cell::RefCell;

    const FULL: Size = (3840, 2160);
    const SMALL: Size = (1920, 1080);

    fn file(name: &str) -> std::path::PathBuf {
        let path = std::env::temp_dir().join(format!(
            "sense_resolutions_{}_{name}.json",
            std::process::id()
        ));
        let _ = std::fs::remove_file(&path);
        path
    }

    fn one(path: &Path, at: i64) {
        update(path, |e| record(e, "D1", FULL, SMALL, at));
    }

    #[test]
    fn a_restart_sets_the_original_back_once() {
        let path = file("restart");
        one(&path, 100);
        let set = RefCell::new(Vec::new());
        let missing = pass(&path, 200, |_| Some(SMALL), |n, s| {
            set.borrow_mut().push((n.to_owned(), s));
            true
        });
        assert!(!missing);
        assert_eq!(*set.borrow(), [("D1".to_owned(), FULL)]);
        assert!(!path.exists(), "nothing left for the next start");
    }

    // S22: no session changes a screen between the look at it and its change.
    #[test]
    fn a_session_waits_for_the_look_and_the_change() {
        let path = file("race");
        one(&path, 100);
        let held = || std::thread::spawn(|| SCREENS.try_lock().is_err()).join().unwrap();
        assert!(!pass(
            &path,
            200,
            |_| {
                assert!(held());
                Some(SMALL)
            },
            |_, _| {
                assert!(held());
                true
            }
        ));
    }

    #[test]
    fn a_size_chosen_since_is_left_alone() {
        let path = file("chosen");
        one(&path, 100);
        assert!(!pass(&path, 200, |_| Some((2560, 1440)), |_, _| panic!("not ours")));
        assert!(!path.exists());
    }

    #[test]
    fn a_missing_screen_waits_and_a_failed_change_is_kept() {
        let path = file("missing");
        one(&path, 100);
        assert!(pass(&path, 200, |_| None, |_, _| panic!("no screen")));
        assert!(pass(&path, 200, |_| Some(SMALL), |_, _| false));
        assert!(path.exists());
        assert!(!pass(&path, 100 + MAX_AGE_S + 1, |_| None, |_, _| panic!("too old")));
        assert!(!path.exists());
    }

    #[test]
    fn a_refused_change_keeps_the_way_back() {
        let path = file("refused");
        one(&path, 100);
        update(&path, |e| record(e, "D1", SMALL, (1234, 777), 101));
        update(&path, |e| undo(e, "D1", SMALL));
        let set = RefCell::new(Vec::new());
        assert!(!pass(&path, 200, |_| Some(SMALL), |_, s| {
            set.borrow_mut().push(s);
            true
        }));
        assert_eq!(*set.borrow(), [FULL]);
        // The first change refused: nothing to set back.
        let mut e = Entries::new();
        record(&mut e, "D1", FULL, (1234, 777), 1);
        undo(&mut e, "D1", FULL);
        assert!(e.is_empty());
    }

    #[test]
    fn the_first_original_stays_over_several_changes() {
        let mut e = Entries::new();
        record(&mut e, "D1", FULL, SMALL, 1);
        record(&mut e, "D1", SMALL, (1280, 720), 2);
        assert_eq!(e["D1"].original, FULL);
        assert_eq!(e["D1"].changed, (1280, 720));
        // Somebody else chose another size in between: that one is the original now.
        record(&mut e, "D1", (2560, 1440), SMALL, 3);
        assert_eq!(e["D1"].original, (2560, 1440));
    }
}
