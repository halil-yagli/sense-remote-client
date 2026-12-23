//! Sense Remote (Sürüm 21): records the panel did not get because there was no network (or the
//! panel itself was down) wait here and go again after a heartbeat answer, one per answer.
//!
//! Bounded: [`MAX_PENDING`] records, [`MAX_TRIES`] tries, [`MAX_AGE_S`]. A record the panel refused
//! (4xx) is never sent again. A connection record also keeps its marker on disk
//! (`diag::crash::OpenSession` with `ended_s`) until it is settled, so it outlives a restart; a
//! try is counted there before it is made, so a send that ends the process is not repeated
//! forever.

use super::{Meta, Offsets, Outcome, Reason};
use crate::sense::diag::{self, crash};
use hbb_common::log;
use std::{
    path::Path,
    sync::{
        atomic::{AtomicBool, Ordering},
        Mutex,
    },
};

pub(super) const MAX_PENDING: usize = 8;
pub(super) const MAX_TRIES: u8 = 5;
pub(super) const MAX_AGE_S: i64 = 24 * 3600;
const GAP_S: i64 = 60;

/// One record: what it is about and which part of the logs it covers.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(super) struct Pending {
    pub reason: Reason,
    pub meta: Meta,
    /// Log positions at its start and at its end (taken before the first send: a slow send must
    /// not let the lines of the next session in).
    pub since: Option<Offsets>,
    pub until: Option<Offsets>,
    /// Event window, Unix ms.
    pub from_ms: i64,
    pub to_ms: i64,
    pub at_s: i64,
    pub tries: u8,
    pub next_s: i64,
}

static QUEUE: Mutex<Vec<Pending>> = Mutex::new(Vec::new());

/// No answer, or an answer that says "later". Pure.
pub(super) fn worth_retry(outcome: Outcome) -> bool {
    match outcome {
        Outcome::Failed => true,
        Outcome::Refused(status) => status == 429 || status >= 500,
        Outcome::Sent | Outcome::Nothing => false,
    }
}

fn reason_from(name: &str) -> Option<Reason> {
    match name {
        "crash" => Some(Reason::Crash),
        other => Reason::from_ipc(other),
    }
}

/// Keeps the marker of a connection record (a record without a session has none).
pub(super) fn mark(dir: &Path, p: &Pending) {
    let (Some(sid), Some(ended)) = (p.meta.session_id.clone(), p.meta.ended) else {
        return;
    };
    crash::write_open(
        dir,
        &crash::OpenSession {
            sid,
            peer: p.meta.peer.clone(),
            started_s: p.meta.started.unwrap_or(ended),
            role: p.meta.role.clone(),
            cut_ms: p.from_ms,
            offsets: p.since.as_ref().map(super::offsets_to_strings).unwrap_or_default(),
            ended_s: Some(ended),
            reason: Some(p.reason.as_str().to_owned()),
            to_ms: p.to_ms,
            until: p.until.as_ref().map(super::offsets_to_strings),
            tries: p.tries,
            app_version: p.meta.app_version,
        },
    );
}

pub(super) fn forget(dir: &Path, p: &Pending) {
    if let Some(sid) = &p.meta.session_id {
        crash::remove_open(dir, sid);
    }
}

fn add(queue: &Mutex<Vec<Pending>>, dir: &Path, p: Pending) {
    let mut queue = queue.lock().unwrap_or_else(|e| e.into_inner());
    if queue.len() >= MAX_PENDING {
        let oldest = (0..queue.len()).min_by_key(|i| queue[*i].at_s).unwrap_or(0);
        forget(dir, &queue.remove(oldest));
    }
    mark(dir, &p);
    queue.push(p);
}

/// The first send of a record is over: it waits here, or it is settled.
pub(super) fn first_sent(mut p: Pending, outcome: Outcome) {
    let dir = diag::writer::events_dir();
    if !worth_retry(outcome) {
        forget(&dir, &p);
        return;
    }
    p.next_s = super::now_s();
    log::info!("Sense Remote: {} record waits for the panel", p.reason.as_str());
    add(&QUEUE, &dir, p);
}

/// The marker of an ended record, back from disk. Pure; `None` = an open connection's marker.
fn pending_from(open: &crash::OpenSession) -> Option<Pending> {
    let ended = open.ended_s?;
    let reason = reason_from(open.reason.as_deref()?)?;
    Some(Pending {
        reason,
        meta: Meta {
            peer: open.peer.clone(),
            session_id: Some(open.sid.clone()),
            started: Some(open.started_s),
            ended: Some(ended),
            app_version: open.app_version,
            platform: Some(super::platform_name().to_owned()),
            role: open.role.clone(),
        },
        since: Some(super::offsets_from_strings(open.offsets.clone())),
        until: open.until.clone().map(super::offsets_from_strings),
        from_ms: open.cut_ms,
        to_ms: open.to_ms,
        at_s: ended,
        tries: open.tries,
        next_s: 0,
    })
}

/// At start: true = `open` was the marker of an ended record (it waits here, or it is too old).
pub(super) fn restore(open: &crash::OpenSession, now: i64) -> bool {
    if open.ended_s.is_none() {
        return false;
    }
    if let Some(p) = pending_from(open) {
        if p.tries < MAX_TRIES && now - p.at_s < MAX_AGE_S {
            add(&QUEUE, &diag::writer::events_dir(), p);
        }
    }
    true
}

/// One waiting record goes again. `None` = nothing due, or no slot left this hour (`allow`).
fn run_one(
    queue: &Mutex<Vec<Pending>>,
    dir: &Path,
    now: i64,
    allow: impl Fn(Reason) -> bool,
    send: impl Fn(&Pending) -> Outcome,
) -> Option<Outcome> {
    let mut p = {
        let mut queue = queue.lock().unwrap_or_else(|e| e.into_inner());
        queue.retain(|p| {
            let keep = now - p.at_s < MAX_AGE_S;
            if !keep {
                forget(dir, p);
            }
            keep
        });
        // A reason without a slot left does not hold up the others.
        let mut refused: Vec<Reason> = Vec::new();
        let at = queue.iter().position(|p| {
            if p.next_s > now || refused.contains(&p.reason) {
                return false;
            }
            let ok = allow(p.reason);
            if !ok {
                refused.push(p.reason);
            }
            ok
        })?;
        queue.remove(at)
    };
    p.tries = p.tries.saturating_add(1);
    mark(dir, &p);
    let outcome = send(&p);
    if worth_retry(outcome) && p.tries < MAX_TRIES {
        p.next_s = now + (GAP_S << p.tries.min(6));
        add(queue, dir, p);
    } else {
        forget(dir, &p);
    }
    Some(outcome)
}

/// A heartbeat answer came, so the network is there. Never blocks.
pub(super) fn flush() {
    static RUNNING: AtomicBool = AtomicBool::new(false);
    if QUEUE.lock().unwrap_or_else(|e| e.into_inner()).is_empty()
        || RUNNING.swap(true, Ordering::SeqCst)
    {
        return;
    }
    let spawned = std::thread::Builder::new()
        .name("sense-log-retry".to_owned())
        .spawn(|| {
            run_one(
                &QUEUE,
                &diag::writer::events_dir(),
                super::now_s(),
                |reason| {
                    let (option, per_hour) = super::slot_of(reason);
                    super::take_slot(option, per_hour, super::now_s())
                },
                super::send_pending,
            );
            RUNNING.store(false, Ordering::SeqCst);
        });
    if let Err(err) = spawned {
        RUNNING.store(false, Ordering::SeqCst);
        log::warn!("Sense Remote: waiting records not sent: {err}");
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::{cell::RefCell, collections::HashMap, path::PathBuf};

    fn dir(name: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!("sense-log-retry-{name}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        dir
    }

    fn record(sid: &str, at_s: i64) -> Pending {
        Pending {
            reason: Reason::Session,
            meta: Meta {
                peer: Some("123456789".to_owned()),
                session_id: Some(sid.to_owned()),
                started: Some(at_s - 60),
                ended: Some(at_s),
                app_version: Some(21),
                platform: Some(super::super::platform_name().to_owned()),
                role: None,
            },
            since: Some(HashMap::from([(PathBuf::from("server.log"), 10)])),
            until: Some(HashMap::from([(PathBuf::from("server.log"), 90)])),
            from_ms: (at_s - 60) * 1000,
            to_ms: at_s * 1000,
            at_s,
            tries: 0,
            next_s: 0,
        }
    }

    #[test]
    fn a_record_without_network_goes_once_when_it_is_back() {
        let dir = dir("back");
        let queue = Mutex::new(Vec::new());
        add(&queue, &dir, record("h100-1", 1000));
        let answers = RefCell::new(vec![Outcome::Sent, Outcome::Failed]);
        let seen = RefCell::new(0);
        let send = |p: &Pending| {
            assert_eq!(p.to_ms, 1_000_000, "the window of the record, not of the retry");
            *seen.borrow_mut() += 1;
            answers.borrow_mut().pop().unwrap()
        };
        assert_eq!(run_one(&queue, &dir, 1010, |_| true, &send), Some(Outcome::Failed));
        let marker = dir.join("acik").join("h100-1.json");
        assert!(marker.exists(), "still not sent: the marker stays");
        assert_eq!(run_one(&queue, &dir, 1011, |_| true, &send), None, "not at once again");
        assert_eq!(run_one(&queue, &dir, 2000, |_| true, &send), Some(Outcome::Sent));
        assert!(!marker.exists());
        assert_eq!(run_one(&queue, &dir, 9000, |_| true, &send), None);
        assert_eq!(*seen.borrow(), 2);
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn a_refused_record_is_not_sent_again_and_tries_are_bounded() {
        let dir = dir("refused");
        let queue = Mutex::new(Vec::new());
        add(&queue, &dir, record("h100-1", 1000));
        assert!(run_one(&queue, &dir, 1010, |_| true, |_| Outcome::Refused(400)).is_some());
        assert!(queue.lock().unwrap().is_empty());
        assert!(worth_retry(Outcome::Refused(503)) && worth_retry(Outcome::Refused(429)));
        assert!(!worth_retry(Outcome::Refused(403)) && !worth_retry(Outcome::Nothing));

        add(&queue, &dir, record("h100-2", 1000));
        let mut sends = 0;
        for i in 0..50 {
            if run_one(&queue, &dir, 1010 + i * 1000, |_| true, |_| Outcome::Failed).is_some() {
                sends += 1;
            }
        }
        assert_eq!(sends, MAX_TRIES as i32);
        assert!(!dir.join("acik").join("h100-2.json").exists());
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn the_queue_is_bounded_in_count_and_age() {
        let dir = dir("bounds");
        let queue = Mutex::new(Vec::new());
        for i in 0..(MAX_PENDING as i64 + 3) {
            add(&queue, &dir, record(&format!("h{i}-1"), 1000 + i));
        }
        assert_eq!(queue.lock().unwrap().len(), MAX_PENDING);
        assert_eq!(queue.lock().unwrap()[0].at_s, 1003, "the oldest went");
        assert!(run_one(&queue, &dir, 1100, |_| false, |_| panic!("no slot")).is_none());
        assert_eq!(queue.lock().unwrap().len(), MAX_PENDING);
        assert!(run_one(&queue, &dir, 1100 + MAX_AGE_S, |_| true, |_| panic!("too old")).is_none());
        assert!(queue.lock().unwrap().is_empty());
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn a_reason_without_a_slot_does_not_hold_up_the_others() {
        let dir = dir("slots");
        let queue = Mutex::new(Vec::new());
        for sid in ["h100-1", "h100-2"] {
            add(&queue, &dir, Pending { reason: Reason::Crash, ..record(sid, 1000) });
        }
        add(&queue, &dir, record("h100-3", 1000));
        let asked = RefCell::new(Vec::new());
        let allow = |r: Reason| {
            asked.borrow_mut().push(r);
            r != Reason::Crash
        };
        let sent = run_one(&queue, &dir, 1010, allow, |p| {
            assert_eq!(p.reason, Reason::Session);
            Outcome::Sent
        });
        assert_eq!(sent, Some(Outcome::Sent));
        assert_eq!(*asked.borrow(), [Reason::Crash, Reason::Session], "asked once each");
        assert_eq!(queue.lock().unwrap().len(), 2);
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn a_waiting_record_outlives_a_restart() {
        let dir = dir("restart");
        let p = record("c100-1", 1000);
        mark(&dir, &p);
        let taken = crash::take_open(&dir);
        assert_eq!(taken.len(), 1);
        assert_eq!(pending_from(&taken[0]), Some(p));
        // The marker of a connection that was still open is not one of these.
        let open = crash::OpenSession {
            sid: "h5-1".to_owned(),
            started_s: 5,
            ..Default::default()
        };
        assert!(!restore(&open, 10));
        let _ = std::fs::remove_dir_all(&dir);
    }
}
