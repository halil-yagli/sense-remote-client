//! Sense Remote (karar #84, #86): every computer keeps a developer diagnostic record of each
//! connection and sends it to the panel when the connection ends, so the team can read both
//! sides of a connection per computer, whether or not anything went wrong.
//!
//! What is recorded: the Rust log in detail (the log files already run at debug level) plus the
//! Dart / Flutter errors and `debugPrint` lines ([`dart_line`], written into the same log by every
//! window) plus a measurement line every ten seconds on the Controller (`sense-metrics`: fps,
//! speed, codec, path, loss). Nothing is recorded or sent outside a connection.
//!
//! When it sends (only after the panel announced `logs_v1` in the heartbeat answer):
//! 1. a Host desktop connection ends ([`host_started`] / [`host_closed`], from
//!    `src/server/connection.rs`), whatever happened; `conn_no_video` when no frame went out;
//! 2. a Controller session ends ([`controller_started`] / [`controller_ended`], from
//!    `src/client/io_loop.rs`): `session`, `conn_no_video`, or `conn_failed`. The UI process only
//!    tells the `--server` process over the main IPC (see [`SenseLogIpc`]);
//! 3. an update ended in `failed` ([`on_update_state`], from the heartbeat);
//! 4. the panel asked for it (`sense_log_request` in the heartbeat answer, [`on_answer`]).
//!
//! The record of a connection is what the log files got after it started: the `--server` notes
//! the file positions when the connection starts ([`snapshot_offsets`]) and reads from there when
//! it ends. It carries what ties both sides together: this side's session id, the other
//! computer's id, start and end, version, platform, role (`Meta`).
//!
//! Everything below runs in the `--server` process: it is the one that holds the device key
//! (Windows: SYSTEM) and can read the logs of the service profile and of the user profiles. The
//! UI process never sends a path: it only names the peer and the reason, and the `--server`
//! decides what is read.
//!
//! Size: every file at most 1 MB, 2 MB together (a request the panel takes up to 2 MB of text).
//! Everything is **cleaned first** ([`sanitize`]): passwords, tokens, keys, `Authorization`, long
//! secret-looking values, e-mail addresses and user folder names are masked. The body is signed
//! with the device key (`sense-remote/client-log/v1\n`, contract `client-api/client-log.ts`); the
//! signature covers the SHA-256 of every file text. At most 30 connection records and three
//! error-triggered sends per hour per computer (kept in the local config, so a restart loop
//! cannot get past it).
//!
//! Sense Remote (#103, contract `Calisma/plan/2026-11-26_kayit-sozlesmesi.md`): every request
//! also carries the structured events of its time window (`sense-events.jsonl`, merged from the
//! event files of every process, see `super::diag`), first, within 1 MB. A connection open longer
//! than five minutes sends a chunk every five minutes (`periodic`, same `session_id`, only what
//! came since the last chunk the panel took); at the next start the `--server` sends what a
//! crash or a connection left open did not (`crash`). A panel that refuses these two reasons
//! (older panel) gets session records as before.
//!
//! Sense Remote (S21): a record that found no network waits (bounded) and goes after a later
//! heartbeat answer ([`retry`]).
//!
//! Logs can still hold customer computer details (names, addresses): the panel stores them
//! encrypted and deletes them after 30 days. Günlükler panel yöneticisine ve otomasyon tanılama
//! anahtarına açıktır (karar #84, 2026-12-18). Nothing here logs a log line, a key or a path of another user.

mod retry;

use hbb_common::{
    base64::{engine::general_purpose::URL_SAFE_NO_PAD, Engine as _},
    config, log,
    sodiumoxide::{self, crypto::sign},
    tokio,
};
use serde_derive::{Deserialize, Serialize};
use serde_json::{json, Map, Value};
use sha2::{Digest, Sha256};
use std::{
    collections::HashMap,
    fs,
    io::{Read, Seek, SeekFrom},
    path::{Path, PathBuf},
    sync::{
        atomic::{AtomicBool, AtomicI64, Ordering},
        Mutex,
    },
    time::{Duration, SystemTime},
};

/// Domain separation, same bytes as the panel (`CLIENT_LOG_SIGNING_PREFIX`).
pub const PREFIX: &[u8] = b"sense-remote/client-log/v1\n";
const PATH: &str = "/api/sense/logs";
/// `caps` entry of this build (`SENSE_CAPS.logs`).
pub const CAP_LOGS: &str = "logs";
/// `sense_panel_caps` entry the panel announces (`PANEL_CAPS.logsV1`).
pub const PANEL_CAP_LOGS: &str = "logs_v1";
/// Windows and macOS builds send logs (the platforms with a device key and an installer).
/// Sense Remote (#198): and the iPhone app, whose key the panel gets at the sign-in.
pub const SUPPORTED: bool = cfg!(any(windows, target_os = "macos", target_os = "ios"));

/// Sense Remote (#198): this process keeps and sends the records: the `--server`; on iOS the app
/// itself, there is no other process.
fn keeps_records() -> bool {
    cfg!(target_os = "ios") || crate::is_server()
}

/// Contract: every file at most 256 KB, together 1 MB, at most 8 files.
pub const MAX_FILE_BYTES: usize = 1024 * 1024;
pub const MAX_TOTAL_BYTES: usize = 2 * 1024 * 1024;
pub const MAX_FILES: usize = 8;
/// Error-triggered sends (update failed) per computer and hour.
pub const AUTO_PER_HOUR: usize = 3;
/// Session records (one per connection, whatever happened) per computer and hour.
pub const SESSION_PER_HOUR: usize = 30;
const WINDOW_S: i64 = 3600;
/// A panel request that failed is tried again no sooner than this.
const MANUAL_RETRY_S: i64 = 60;
/// Only log files written within this time are read (older ones are not about this problem).
const RECENT_S: u64 = 3 * 86_400;
/// Local config (`--server` process): Unix seconds of the automatic sends in the last hour,
/// comma separated; `ts` of the last request (the panel refuses a `ts` it has seen).
const OPTION_SENT: &str = "sense-log-sent";
const OPTION_SESSIONS: &str = "sense-log-sessions";
const OPTION_TS: &str = "sense-log-ts";
/// Sense Remote (#103, contract §2): chunks of a long connection and crash records, their own
/// hourly limits; when the last crash flag handled was written (Unix ms).
const OPTION_PERIODIC: &str = "sense-log-periodic";
const OPTION_CRASH: &str = "sense-log-crash";
const OPTION_CRASH_SEEN: &str = "sense-log-crash-seen";
/// A chunk of an open connection every five minutes.
pub const PERIODIC_S: i64 = 300;
/// Chunks per computer and hour (12 per connection; a Host and a Controller session at once).
pub const PERIODIC_PER_HOUR: usize = 24;
pub const CRASH_PER_HOUR: usize = 3;
/// A connection record open longer than this without a sign of life is closed (its end never
/// came). Sense Remote (O13): it is closed with its record and a `conn/end neden=sinir_24sa`
/// event, never silently; a Host connection that is still open starts a new record.
const MAX_SESSION_S: i64 = 24 * 3600;
/// Sense Remote (O10): the window process tells the `--server` that a Controller record is
/// alive at this status tick and every [`CONTROLLER_ALIVE_EVERY`] ticks after it (seconds).
pub const CONTROLLER_ALIVE_FIRST: u32 = 5;
pub const CONTROLLER_ALIVE_EVERY: u32 = 60;
/// No word from the window for this long: it is gone (crashed, killed); the record is closed
/// with `conn/end neden=ui_gitti` instead of sending chunks of a dead session for 24 hours.
const CONTROLLER_ALIVE_TIMEOUT_S: i64 = 180;
/// Sense Remote (O14): failed connection records have their own budget, so a flapping network
/// does not use up the session records of the hour.
pub const FAILED_PER_HOUR: usize = 10;
const OPTION_FAILED: &str = "sense-log-failed";
/// A failed round to the same computer this soon after the last failed record joins the next
/// record of that computer instead of sending its own.
const FAILED_MERGE_S: i64 = 120;
/// A joined failed round older than this is dropped (its lines stay in the local logs).
const FAILED_CARRY_MAX_S: i64 = 600;
/// Sense Remote (O11): version and role of the last `--server` run (`ver|role`).
const OPTION_RUN: &str = "sense-log-run";
/// Events of a crash record: this long before the panic.
const CRASH_BEFORE_MS: i64 = 15 * 60 * 1000;
/// Events of a panel request or an error-triggered send: the last hour.
const EVENTS_LOOKBACK_MS: i64 = 3600 * 1000;
/// A chunk stops this long before now (lines still in a writer's queue go into the next one).
const CHUNK_LAG_MS: i64 = 2000;
/// The merged events of a request take at most this much of its 2 MB.
const EVENTS_BUDGET: usize = MAX_FILE_BYTES;
/// User profiles read next to the service profile (Windows).
#[cfg(windows)]
const MAX_PROFILES: usize = 8;
/// A value of this many token characters or more looks like a key or a token.
const LONG_TOKEN_CHARS: usize = 40;

/// The panel announced `logs_v1` in the last heartbeat answer.
static PANEL_LOGS: AtomicBool = AtomicBool::new(false);
/// One send at a time.
static SENDING: AtomicBool = AtomicBool::new(false);
/// Last panel request tried, Unix seconds (retry gap).
static LAST_MANUAL: AtomicI64 = AtomicI64::new(0);
/// The failed update attempt the last heartbeat told (a send happens when it changes only).
static UPDATE_FAILED: Mutex<Option<FailedAttempt>> = Mutex::new(None);
/// Sense Remote (S21): order, target version and number of a failed update attempt.
type FailedAttempt = (Option<String>, Option<u32>, Option<u8>);
/// Serializes the read-modify-write of the local-config options.
static OPTIONS: Mutex<()> = Mutex::new(());
/// Sense Remote (#103): the panel refused a `periodic` / `crash` record (an older panel without
/// these reasons): neither is tried again in this run, and chunks no longer move a session's
/// start, so its end record still carries everything.
static NEW_REASONS_REFUSED: AtomicBool = AtomicBool::new(false);

// ---------------------------------------------------------------------------------------------
// Reasons and IPC
// ---------------------------------------------------------------------------------------------

/// Contract `ClientLogReason`.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Reason {
    /// A connection ended (whatever happened): the session record.
    Session,
    Manual,
    ConnNoVideo,
    ConnFailed,
    UpdateFailed,
    /// Sense Remote (#103): a five-minute chunk of a long connection (same `session_id`).
    Periodic,
    /// Sense Remote (#103): the previous run ended badly (panic, or a connection left open).
    Crash,
}

impl Reason {
    pub fn as_str(self) -> &'static str {
        match self {
            Reason::Session => "session",
            Reason::Manual => "manual",
            Reason::ConnNoVideo => "conn_no_video",
            Reason::ConnFailed => "conn_failed",
            Reason::UpdateFailed => "update_failed",
            Reason::Periodic => "periodic",
            Reason::Crash => "crash",
        }
    }

    /// What the UI process may name when a Controller session ends: the three connection reasons.
    fn from_ipc(name: &str) -> Option<Reason> {
        match name {
            "session" => Some(Reason::Session),
            "conn_no_video" => Some(Reason::ConnNoVideo),
            "conn_failed" => Some(Reason::ConnFailed),
            _ => None,
        }
    }
}

/// `Data::SenseLog` (src/ipc.rs): UI process -> `--server`, no answer. The messages carry no
/// path and no text: the `--server` checks the values and decides what it reads. The Controller
/// session lives in the UI process; the logs and the device key are the `--server`'s, so the UI
/// tells it when a session starts (the log positions are noted then) and when it ends.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(tag = "t", content = "c")]
pub enum SenseLogIpc {
    ControllerStart { sid: String, peer: String },
    ControllerEnd { sid: String, peer: String, reason: String },
    /// Sense Remote (O10, O11): the window's Controller session is alive (once a minute).
    ControllerAlive { sid: String, peer: String },
}

/// Contract `conn_peer_id`: 1–64 characters; here only the characters an id can have.
pub fn clean_peer(peer: &str) -> Option<String> {
    let peer = peer.trim();
    let ok = !peer.is_empty()
        && peer.len() <= 64
        && peer
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b == b'-' || b == b'_' || b == b'.');
    ok.then(|| peer.to_owned())
}

// ---------------------------------------------------------------------------------------------
// Pure part: cleaning
// ---------------------------------------------------------------------------------------------

fn is_name_char(c: char) -> bool {
    c.is_ascii_alphanumeric() || c == '_' || c == '-' || c == '.'
}

/// Names whose value must not be sent: `password`, `token`, `api_key`, `secretKey`, `key`,
/// `Authorization`, `cookie`, `private-key`, ... Not `keyboard` or `enable-keyboard` (permission
/// options are what the team needs to see).
pub fn is_secret_name(name: &str) -> bool {
    let lower = name.to_ascii_lowercase();
    // K39: the same whole words as the UI record (`senseUiSecretKey`: pin, 2fa, otp, salt).
    const WORDS: [&str; 22] = [
        "key",
        "keys",
        "pass",
        "pwd",
        "passwd",
        "password",
        "passphrase",
        "token",
        "tokens",
        "secret",
        "secrets",
        "auth",
        "authorization",
        "cookie",
        "credential",
        "credentials",
        "private",
        "sig",
        "signature",
        "otp",
        "pin",
        "2fa",
    ];
    if lower
        .split(|c: char| !c.is_ascii_alphanumeric())
        .any(|part| WORDS.contains(&part) || part == "salt" || part == "bearer")
    {
        return true;
    }
    ["key", "token", "password", "passwd", "secret"]
        .iter()
        .any(|suffix| lower.ends_with(suffix))
}

fn is_auth_name(name: &str) -> bool {
    name.to_ascii_lowercase()
        .split(|c: char| !c.is_ascii_alphanumeric())
        .any(|part| part == "auth" || part == "authorization" || part == "cookie")
}

/// End of the value that starts at `start` (a quoted value up to its closing quote, otherwise up
/// to a delimiter); `to_eol` takes the whole rest of the line (`Authorization: Bearer x`).
fn value_end(chars: &[char], start: usize, to_eol: bool) -> usize {
    if start >= chars.len() {
        return start;
    }
    if to_eol {
        return chars.len();
    }
    let first = chars[start];
    if first == '"' || first == '\'' {
        let mut k = start + 1;
        while k < chars.len() {
            if chars[k] == '\\' {
                k += 2;
                continue;
            }
            if chars[k] == first {
                return k + 1;
            }
            k += 1;
        }
        return chars.len();
    }
    // Sense Remote: brackets, parentheses and quotes inside the value are taken balanced up to
    // their close (`[1, 2, 3]`, `Some("x y")`, `{"a":"b"}`), so no part of a secret is left.
    let mut k = start;
    let mut stack: Vec<char> = Vec::new();
    while k < chars.len() {
        let c = chars[k];
        if let Some(&q) = stack.last() {
            if q == '"' || q == '\'' {
                if c == '\\' {
                    k += 2;
                    continue;
                }
                if c == q {
                    stack.pop();
                }
            } else if c == '"' || c == '\'' {
                stack.push(c);
            } else if matches!(c, '[' | '(' | '{') {
                stack.push(c);
            } else if (q == '[' && c == ']') || (q == '(' && c == ')') || (q == '{' && c == '}') {
                stack.pop();
            }
            k += 1;
            continue;
        }
        if c.is_whitespace() || matches!(c, ',' | ';' | '&' | ')' | '}' | ']') {
            break;
        }
        if matches!(c, '"' | '\'' | '[' | '(' | '{') {
            stack.push(c);
        }
        k += 1;
    }
    k.min(chars.len())
}

/// `name = value` / `name: value` / `"name":"value"` with a secret name: the value becomes `***`.
fn mask_key_values(line: &str) -> String {
    let chars: Vec<char> = line.chars().collect();
    let mut out = String::with_capacity(line.len());
    let mut i = 0;
    while i < chars.len() {
        let c = chars[i];
        if c == ':' || c == '=' {
            let mut end = i;
            while end > 0 && chars[end - 1] == ' ' {
                end -= 1;
            }
            if end > 0 && (chars[end - 1] == '"' || chars[end - 1] == '\'') {
                end -= 1;
            }
            let mut start = end;
            while start > 0 && is_name_char(chars[start - 1]) {
                start -= 1;
            }
            let name: String = chars[start..end].iter().collect();
            if !name.is_empty() && is_secret_name(&name) {
                out.push(c);
                let mut k = i + 1;
                while k < chars.len() && chars[k] == ' ' {
                    out.push(' ');
                    k += 1;
                }
                if k >= chars.len() {
                    i = k;
                    continue;
                }
                let quote = chars[k];
                let stop = value_end(&chars, k, is_auth_name(&name));
                if (quote == '"' || quote == '\'') && stop > k + 1 && chars[stop - 1] == quote {
                    out.push(quote);
                    out.push_str("***");
                    out.push(quote);
                } else {
                    out.push_str("***");
                }
                i = stop;
                continue;
            }
        }
        out.push(c);
        i += 1;
    }
    out
}

/// `Bearer <token>` anywhere in the line.
fn mask_bearer(line: &str) -> String {
    let lower = line.to_ascii_lowercase();
    let needle = "bearer ";
    let mut out = String::with_capacity(line.len());
    let mut from = 0;
    while let Some(pos) = lower[from..].find(needle) {
        let at = from + pos;
        let value_start = at + needle.len();
        out.push_str(&line[from..value_start]);
        let rest = &line[value_start..];
        // Sense Remote: a bracketed token (`Bearer [1, 2]`, `Bearer Some("x")`) is taken balanced.
        let token_len = if rest.starts_with(['[', '(', '{']) || rest.starts_with("Some(") {
            let rest_chars: Vec<char> = rest.chars().collect();
            rest_chars[..value_end(&rest_chars, 0, false)]
                .iter()
                .map(|c| c.len_utf8())
                .sum()
        } else {
            rest.find(|c: char| c.is_whitespace() || matches!(c, ',' | ';' | '"' | '\''))
                .unwrap_or(rest.len())
        };
        if token_len > 0 {
            out.push_str("***");
        }
        from = value_start + token_len;
    }
    out.push_str(&line[from..]);
    out
}

/// E-mail-like text (`name@host.tld`) becomes `***@***`.
fn mask_emails(line: &str) -> String {
    if !line.contains('@') {
        return line.to_owned();
    }
    let chars: Vec<char> = line.chars().collect();
    let local = |c: char| c.is_ascii_alphanumeric() || matches!(c, '.' | '_' | '%' | '+' | '-');
    let domain = |c: char| c.is_ascii_alphanumeric() || c == '.' || c == '-';
    let mut out = String::with_capacity(line.len());
    let mut i = 0;
    while i < chars.len() {
        if local(chars[i]) {
            // A run of local-part characters; it is an address when `@domain.tld` follows.
            let mut j = i;
            while j < chars.len() && local(chars[j]) {
                j += 1;
            }
            if j < chars.len() && chars[j] == '@' {
                let mut k = j + 1;
                while k < chars.len() && domain(chars[k]) {
                    k += 1;
                }
                let host: String = chars[j + 1..k].iter().collect();
                let host = host.trim_end_matches('.');
                let tld_ok = host
                    .rsplit_once('.')
                    .is_some_and(|(_, tld)| tld.len() >= 2 && tld.chars().all(|c| c.is_ascii_alphabetic()));
                if tld_ok && !host.starts_with('.') {
                    out.push_str("***@***");
                    i = j + 1 + host.chars().count();
                    continue;
                }
            }
            out.extend(&chars[i..j]);
            i = j;
        } else {
            out.push(chars[i]);
            i += 1;
        }
    }
    out
}

/// A run of [`LONG_TOKEN_CHARS`] base64 / hex characters or more is a key or a token.
fn mask_long_tokens(line: &str) -> String {
    let token = |c: char| c.is_ascii_alphanumeric() || matches!(c, '+' | '/' | '=' | '_' | '-');
    let chars: Vec<char> = line.chars().collect();
    let mut out = String::with_capacity(line.len());
    let mut i = 0;
    while i < chars.len() {
        if token(chars[i]) {
            let mut j = i;
            while j < chars.len() && token(chars[j]) {
                j += 1;
            }
            if j - i >= LONG_TOKEN_CHARS {
                out.push_str("[uzun-deger]");
            } else {
                out.extend(&chars[i..j]);
            }
            i = j;
        } else {
            out.push(chars[i]);
            i += 1;
        }
    }
    out
}

/// `C:\Users\Ayse\...` -> `C:\Users\<kullanici>\...` (also `/Users/x/` and `/home/x/`).
fn mask_user_dirs(line: &str) -> String {
    let mut text = line.to_owned();
    for prefix in ["\\users\\", "/users/", "/home/"] {
        let mut out = String::with_capacity(text.len());
        let lower = text.to_ascii_lowercase();
        let mut from = 0;
        while let Some(pos) = lower[from..].find(prefix) {
            let at = from + pos;
            let name_start = at + prefix.len();
            out.push_str(&text[from..name_start]);
            let rest = &text[name_start..];
            let stops: &[char] = &['\\', '/', ' ', '"', '\''];
            let name_len = rest.find(stops).unwrap_or(rest.len());
            let name = &rest[..name_len];
            let keep = name.is_empty()
                || name.starts_with('<')
                || ["public", "default", "all users"].contains(&name.to_ascii_lowercase().as_str());
            if keep {
                out.push_str(name);
            } else {
                out.push_str("<kullanici>");
            }
            from = name_start + name_len;
        }
        out.push_str(&text[from..]);
        text = out;
    }
    text
}

/// `<yol>/<dosya>.ext` for a path: the extension only, never a folder or file name.
fn masked_file(path: &str) -> String {
    let leaf = path.trim().rsplit(['/', '\\']).next().unwrap_or_default();
    match leaf.rsplit_once('.').map(|(_, e)| e.to_ascii_lowercase()) {
        Some(e) if !e.is_empty() && e.len() <= 8 && e.bytes().all(|b| b.is_ascii_alphanumeric()) => {
            format!("<yol>/<dosya>.{e}")
        }
        _ => "<yol>/<dosya>".to_owned(),
    }
}

/// #122 (S12, K68): RustDesk's transfer lines name the file and its folder (`new write File:
/// C:\Users\…\Desktop\rapor.pdf`, `New job 7, read … to remote sense:incoming/rapor.pdf`), and
/// the peer info debug line names the other computer's user and machine. None of it leaves the
/// computer: paths keep only their extension, user / machine names are hidden.
fn mask_file_paths(line: &str) -> String {
    for marker in ["new write File: ", "new read File: "] {
        if let Some(at) = line.find(marker) {
            let start = at + marker.len();
            return format!("{}{}", &line[..start], masked_file(&line[start..]));
        }
    }
    if let Some(at) = line.find("New job ") {
        // "New job <id>, read <path> to remote <path>, <n> files" / "…, write to <path> from
        // remote <path>": the id stays, the paths go.
        let rest = &line[at + "New job ".len()..];
        if let Some(comma) = rest.find(',') {
            let head = &line[..at + "New job ".len() + comma];
            return format!("{head}, <yol gizli>");
        }
    }
    let mut text = line.to_owned();
    for field in ["username: \"", "hostname: \""] {
        let mut from = 0;
        while let Some(pos) = text[from..].find(field) {
            let start = from + pos + field.len();
            let Some(len) = text[start..].find('"') else {
                break;
            };
            text.replace_range(start..start + len, "<gizli>");
            from = start + "<gizli>".len();
        }
    }
    text
}

/// The cleaning every line goes through before it leaves the computer.
pub fn sanitize_line(line: &str) -> String {
    let line: String = line
        .chars()
        .map(|c| if c.is_control() && c != '\t' { ' ' } else { c })
        .collect();
    let line = mask_file_paths(&line);
    let line = mask_key_values(&line);
    let line = mask_bearer(&line);
    let line = mask_emails(&line);
    let line = mask_long_tokens(&line);
    mask_user_dirs(&line)
}

/// [`sanitize_line`] for a whole text (lines joined with `\n`).
pub fn sanitize(text: &str) -> String {
    let mut out = String::with_capacity(text.len());
    for (n, line) in text.lines().enumerate() {
        if n > 0 {
            out.push('\n');
        }
        out.push_str(&sanitize_line(line));
    }
    if text.ends_with('\n') {
        out.push('\n');
    }
    out
}

/// The last `max` bytes of `bytes` as text, starting at a line start when there is one.
pub fn tail_text(bytes: &[u8], max: usize) -> String {
    if bytes.len() <= max {
        return String::from_utf8_lossy(bytes).into_owned();
    }
    let cut = &bytes[bytes.len() - max..];
    let start = cut.iter().position(|b| *b == b'\n').map_or(0, |p| p + 1);
    let text = String::from_utf8_lossy(&cut[start..]).into_owned();
    text.trim_start_matches('\u{FFFD}').to_owned()
}

/// `text` shortened from the front to at most `max` bytes (at a line start when there is one).
pub fn fit_bytes(text: &str, max: usize) -> String {
    if text.len() <= max {
        return text.to_owned();
    }
    let mut start = text.len() - max;
    while start < text.len() && !text.is_char_boundary(start) {
        start += 1;
    }
    let cut = &text[start..];
    match cut.find('\n') {
        Some(p) => cut[p + 1..].to_owned(),
        None => cut.to_owned(),
    }
}

// ---------------------------------------------------------------------------------------------
// Pure part: rate limit, signing
// ---------------------------------------------------------------------------------------------

/// The stored automatic-send times.
pub fn parse_sent(value: &str) -> Vec<i64> {
    value
        .split(',')
        .filter_map(|part| part.trim().parse::<i64>().ok())
        .filter(|t| *t > 0)
        .collect()
}

fn recent(sent: &[i64], now: i64) -> Vec<i64> {
    // A time far in the future (clock set back) does not count as "recent" for ever.
    sent.iter()
        .copied()
        .filter(|t| now - *t < WINDOW_S && *t <= now.saturating_add(WINDOW_S))
        .collect()
}

/// At most [`AUTO_PER_HOUR`] automatic sends in the last hour.
pub fn auto_allowed(sent: &[i64], now: i64) -> bool {
    recent(sent, now).len() < AUTO_PER_HOUR
}

/// The list to store after a send at `now` (older entries dropped).
pub fn record_send(sent: &[i64], now: i64) -> Vec<i64> {
    let mut list = recent(sent, now);
    list.push(now);
    list
}

fn join_sent(list: &[i64]) -> String {
    list.iter().map(i64::to_string).collect::<Vec<_>>().join(",")
}

/// One file of the request: a name (`server-sunucu.log`) and its cleaned text.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct LogFile {
    pub name: String,
    pub text: String,
}

/// What ties the request to a connection (contract `ClientLogUpload`): the other computer, this
/// side's own session id, start and end (Unix s), version, platform and role. Every field may be
/// missing; the signature covers all of them (`null` when missing).
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Meta {
    pub peer: Option<String>,
    pub session_id: Option<String>,
    pub started: Option<i64>,
    pub ended: Option<i64>,
    pub app_version: Option<u32>,
    pub platform: Option<String>,
    pub role: Option<String>,
}

/// Contract `ClientLogFile.name`: 1–64 characters of `A-Za-z0-9._-`.
pub fn is_file_name(name: &str) -> bool {
    !name.is_empty()
        && name.len() <= 64
        && name
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b == b'.' || b == b'_' || b == b'-')
}

fn sha256_hex(text: &str) -> String {
    hex::encode(Sha256::digest(text.as_bytes()))
}

/// The bytes the device signs: prefix ‖ JCS({id, uuid, ts, reason, conn_peer_id, session_id,
/// started_at, ended_at, app_version, platform, role, files:[{name, sha256}]}); a missing
/// field is `null`.
pub fn signed_bytes(
    id: &str,
    uuid: &str,
    ts: i64,
    reason: &str,
    meta: &Meta,
    files: &[LogFile],
) -> Vec<u8> {
    let mut object = Map::new();
    object.insert("id".to_owned(), json!(id));
    object.insert("uuid".to_owned(), json!(uuid));
    object.insert("ts".to_owned(), json!(ts));
    object.insert("reason".to_owned(), json!(reason));
    object.insert("conn_peer_id".to_owned(), json!(meta.peer));
    object.insert("session_id".to_owned(), json!(meta.session_id));
    object.insert("started_at".to_owned(), json!(meta.started));
    object.insert("ended_at".to_owned(), json!(meta.ended));
    object.insert("app_version".to_owned(), json!(meta.app_version));
    object.insert("platform".to_owned(), json!(meta.platform));
    object.insert("role".to_owned(), json!(meta.role));
    let digests: Vec<Value> = files
        .iter()
        .map(|f| json!({ "name": f.name, "sha256": sha256_hex(&f.text) }))
        .collect();
    object.insert("files".to_owned(), Value::Array(digests));
    let mut bytes = PREFIX.to_vec();
    bytes.extend_from_slice(super::report::canonical_json(&Value::Object(object)).as_bytes());
    bytes
}

/// The request body (`ClientLogUpload`) with its signature; `None` without a usable 64-byte
/// Ed25519 secret key. The key never leaves this call.
pub fn signed_body(
    id: &str,
    uuid: &str,
    ts: i64,
    reason: &str,
    meta: &Meta,
    files: &[LogFile],
    secret_key: &[u8],
) -> Option<Value> {
    let secret_key = sign::SecretKey::from_slice(secret_key)?;
    sodiumoxide::init().ok()?;
    let signature = sign::sign_detached(&signed_bytes(id, uuid, ts, reason, meta, files), &secret_key);
    let mut body = Map::new();
    body.insert("id".to_owned(), json!(id));
    body.insert("uuid".to_owned(), json!(uuid));
    body.insert("ts".to_owned(), json!(ts));
    body.insert("reason".to_owned(), json!(reason));
    // Fields the computer has not got are left out (the panel's schema takes them as optional).
    let put = |body: &mut Map<String, Value>, name: &str, value: Value| {
        if !value.is_null() {
            body.insert(name.to_owned(), value);
        }
    };
    put(&mut body, "conn_peer_id", json!(meta.peer));
    put(&mut body, "session_id", json!(meta.session_id));
    put(&mut body, "started_at", json!(meta.started));
    put(&mut body, "ended_at", json!(meta.ended));
    put(&mut body, "app_version", json!(meta.app_version));
    put(&mut body, "platform", json!(meta.platform));
    put(&mut body, "role", json!(meta.role));
    let list: Vec<Value> = files
        .iter()
        .map(|f| json!({ "name": f.name, "text": f.text }))
        .collect();
    body.insert("files".to_owned(), Value::Array(list));
    body.insert("sig".to_owned(), json!(URL_SAFE_NO_PAD.encode(signature.to_bytes())));
    Some(Value::Object(body))
}

/// Per-file byte budget for `count` files: 1 MB, less when 2 MB would not hold them.
pub fn per_file_budget(count: usize) -> usize {
    MAX_FILE_BYTES.min(MAX_TOTAL_BYTES / count.max(1))
}

// ---------------------------------------------------------------------------------------------
// Reading the log files (`--server`)
// ---------------------------------------------------------------------------------------------

/// Where each kind of log lives under a profile's log directory (`core_main`: the directory is
/// named after the first command-line switch; the main UI writes into the directory itself).
/// Dart errors and `debugPrint` lines are written into these same files by `dart_line`, as
/// lines with the `dart` target, by whichever process the Flutter window runs in.
const SOURCES: [(&str, &str); 9] = [
    ("server", "server"),
    ("service", "service"),
    ("cm", "cm"),
    ("ui", ""),
    ("flutter", "flutter_ffi"),
    ("window", "multi-window"),
    ("connect", "connect"),
    ("tray", "tray"),
    ("update", "sense-update-guard"),
];

/// Log file positions at one moment (`path -> length`): a session reads what was written after.
pub type Offsets = HashMap<PathBuf, u64>;

/// A real directory, not a link (a link in a folder a user can write would send this process
/// somewhere else).
pub(crate) fn is_plain_dir(path: &Path) -> bool {
    fs::symlink_metadata(path)
        .map(|m| m.is_dir() && !is_link(&m))
        .unwrap_or(false)
}

/// True for a link, junction or any other reparse point.
pub(crate) fn is_link(meta: &fs::Metadata) -> bool {
    if meta.file_type().is_symlink() {
        return true;
    }
    #[cfg(windows)]
    {
        use std::os::windows::fs::MetadataExt;
        // FILE_ATTRIBUTE_REPARSE_POINT (what GetFileAttributesW reports).
        if meta.file_attributes() & 0x400 != 0 {
            return true;
        }
    }
    false
}

/// Sense Remote: `dir` is a real directory under `root` and no component from `root` down to
/// it (itself included) is a link / junction: the SYSTEM service must not be sent elsewhere by
/// a link a user planted in a folder they can write. Checked on the canonical path too.
fn is_safe_dir_under(root: &Path, dir: &Path) -> bool {
    let Ok(rel) = dir.strip_prefix(root) else {
        return false;
    };
    let mut cur = root.to_path_buf();
    for part in rel.components() {
        cur.push(part);
        match fs::symlink_metadata(&cur) {
            Ok(m) if m.is_dir() && !is_link(&m) => {}
            _ => return false,
        }
    }
    match (fs::canonicalize(root), fs::canonicalize(dir)) {
        (Ok(r), Ok(d)) => d.starts_with(r),
        _ => false,
    }
}

/// The newest `.log` files of `dir` (written within [`RECENT_S`]), newest first.
fn recent_log_files(dir: &Path, now: SystemTime) -> Vec<(PathBuf, u64)> {
    let Ok(entries) = fs::read_dir(dir) else {
        return Vec::new();
    };
    let mut files: Vec<(PathBuf, SystemTime, u64)> = Vec::new();
    for entry in entries.flatten() {
        let path = entry.path();
        if path.extension().and_then(|e| e.to_str()) != Some("log") {
            continue;
        }
        let Ok(meta) = fs::symlink_metadata(&path) else {
            continue;
        };
        if !meta.is_file() || is_link(&meta) {
            continue;
        }
        let Ok(modified) = meta.modified() else {
            continue;
        };
        let age = now.duration_since(modified).unwrap_or(Duration::ZERO);
        if age.as_secs() > RECENT_S {
            continue;
        }
        files.push((path, modified, meta.len()));
    }
    files.sort_by(|a, b| b.1.cmp(&a.1));
    files.into_iter().map(|(path, _, len)| (path, len)).collect()
}

/// Sense Remote (Sürüm 11, W11): a file with exactly one name that is no link. A hard link a
/// standard user puts in their own log folder to a file only SYSTEM may read is not a reparse
/// point (`is_link` does not see it) but has a second name.
pub(crate) fn is_single_plain_file(links: u64, reparse_or_dir: bool) -> bool {
    links == 1 && !reparse_or_dir
}

/// Opens a log file for reading and checks it on the open handle (so it can not be swapped after
/// the check): one name, no link. Windows opens the link itself (`FILE_FLAG_OPEN_REPARSE_POINT`),
/// Unix refuses to follow one (`O_NOFOLLOW`).
fn open_log_file(path: &Path) -> Option<fs::File> {
    #[cfg(windows)]
    {
        use std::os::windows::{fs::OpenOptionsExt, io::AsRawHandle};
        use windows::Win32::{
            Foundation::HANDLE,
            Storage::FileSystem::{GetFileInformationByHandle, BY_HANDLE_FILE_INFORMATION},
        };
        const FILE_FLAG_OPEN_REPARSE_POINT: u32 = 0x0020_0000;
        // FILE_ATTRIBUTE_REPARSE_POINT | FILE_ATTRIBUTE_DIRECTORY.
        const NOT_PLAIN: u32 = 0x400 | 0x10;
        let file = fs::OpenOptions::new()
            .read(true)
            .custom_flags(FILE_FLAG_OPEN_REPARSE_POINT)
            .open(path)
            .ok()?;
        let mut info = BY_HANDLE_FILE_INFORMATION::default();
        unsafe { GetFileInformationByHandle(HANDLE(file.as_raw_handle()), &mut info) }.ok()?;
        if !is_single_plain_file(info.nNumberOfLinks as u64, info.dwFileAttributes & NOT_PLAIN != 0) {
            log::warn!("Sense Remote: log upload skipped a log file with several names or a link");
            return None;
        }
        Some(file)
    }
    #[cfg(unix)]
    {
        use std::os::unix::fs::{MetadataExt, OpenOptionsExt};
        let file = fs::OpenOptions::new()
            .read(true)
            .custom_flags(hbb_common::libc::O_NOFOLLOW)
            .open(path)
            .ok()?;
        let meta = file.metadata().ok()?;
        if !is_single_plain_file(meta.nlink(), !meta.is_file()) {
            log::warn!("Sense Remote: log upload skipped a log file with several names or a link");
            return None;
        }
        Some(file)
    }
    #[cfg(not(any(windows, unix)))]
    {
        fs::File::open(path).ok()
    }
}

/// The last `max` bytes of a file.
fn read_tail(path: &Path, len: u64, max: usize) -> Option<Vec<u8>> {
    let mut file = open_log_file(path)?;
    let start = len.saturating_sub(max as u64);
    file.seek(SeekFrom::Start(start)).ok()?;
    let mut bytes = Vec::new();
    file.take(max as u64).read_to_end(&mut bytes).ok()?;
    Some(bytes)
}

/// Recent text of a log directory, oldest line first, at most `budget` bytes: the newest file's
/// tail, and when it is short (the log just rotated) the end of the one before. With `since`
/// only what was written after those positions is read (a file the positions do not know, or
/// that is shorter than before, is read from its start). With `until` (S21: a record sent later)
/// nothing after those positions is read, nor a file that did not exist then.
fn read_recent(dir: &Path, budget: usize, now: SystemTime, since: Option<&Offsets>, until: Option<&Offsets>) -> Option<String> {
    if !is_plain_dir(dir) {
        return None;
    }
    let mut chunks: Vec<String> = Vec::new();
    let mut remaining = budget;
    for (path, len) in recent_log_files(dir, now) {
        if remaining == 0 {
            break;
        }
        let len = match until {
            None => len,
            Some(until) => match until.get(&path) {
                Some(end) if *end <= len => *end,
                _ => continue,
            },
        };
        let from = since
            .and_then(|offsets| offsets.get(&path).copied())
            .filter(|offset| *offset <= len)
            .unwrap_or(0);
        let span = (len - from) as usize;
        if span == 0 {
            continue;
        }
        // One byte more than the budget: a longer span is cut, and `tail_text` then moves the
        // cut to a line start.
        let Some(bytes) = read_tail(&path, len, span.min(remaining + 1)) else {
            continue;
        };
        let text = tail_text(&bytes, remaining);
        remaining = remaining.saturating_sub(text.len());
        if !text.trim().is_empty() {
            chunks.push(text);
        }
    }
    if chunks.is_empty() {
        return None;
    }
    chunks.reverse();
    Some(chunks.join("\n"))
}

/// `(tag, log directory)` of every profile this process may read: its own, and on Windows the
/// user profiles (the service reads what the UI processes write).
fn log_roots() -> Vec<(String, PathBuf)> {
    let own = config::Config::log_path();
    #[allow(unused_mut)]
    let mut roots = vec![("sunucu".to_owned(), own.clone())];
    #[cfg(windows)]
    {
        let drive = std::env::var("SystemDrive").unwrap_or_else(|_| "C:".to_owned());
        let users = PathBuf::from(format!("{drive}\\Users"));
        let app = hbb_common::config::APP_NAME.read().unwrap().clone();
        let mut found = 0;
        if let Ok(entries) = fs::read_dir(&users) {
            for entry in entries.flatten() {
                if found >= MAX_PROFILES {
                    break;
                }
                let name = entry.file_name().to_string_lossy().to_ascii_lowercase();
                if ["public", "default", "default user", "all users"].contains(&name.as_str()) {
                    continue;
                }
                let dir = entry.path().join("AppData").join("Roaming").join(&app).join("log");
                if dir == own || !is_plain_dir(&entry.path()) || !is_safe_dir_under(&users, &dir) {
                    continue;
                }
                found += 1;
                roots.push((format!("kullanici{found}"), dir));
            }
        }
    }
    roots
}

/// The directories to read, `(file name, directory)`, most useful first (a kind of log in every
/// profile before the next kind), within the first [`MAX_FILES`].
fn log_dirs() -> Vec<(String, PathBuf)> {
    let roots = log_roots();
    let mut dirs = Vec::new();
    for (label, sub) in SOURCES {
        for (tag, root) in &roots {
            let dir = if sub.is_empty() { root.clone() } else { root.join(sub) };
            dirs.push((format!("{label}-{tag}.log"), dir));
        }
    }
    dirs
}

/// Where every log file is now (a session started): the session later reads what came after.
pub fn snapshot_offsets(now: SystemTime) -> Offsets {
    let mut offsets = Offsets::new();
    for (_, dir) in log_dirs() {
        if !is_plain_dir(&dir) {
            continue;
        }
        for (path, len) in recent_log_files(&dir, now) {
            offsets.insert(path, len);
        }
    }
    offsets
}

/// Sense Remote (#103): the event directory of every profile this process reads.
fn event_dirs() -> Vec<PathBuf> {
    #[allow(unused_mut)]
    let mut dirs: Vec<PathBuf> = log_roots()
        .into_iter()
        .map(|(_, root)| root.join(super::diag::writer::DIR))
        .collect();
    // Sense Remote (S21): the root daemon's own (updates run there), its profile is closed to us.
    #[cfg(target_os = "macos")]
    dirs.push(super::diag::writer::daemon_events_dir());
    dirs
}

/// Byte budget of each of `count` raw log files when `used` bytes of the request are taken
/// (the merged events): 1 MB, less when the rest of the 2 MB would not hold them.
pub fn raw_budget(count: usize, used: usize) -> usize {
    MAX_FILE_BYTES.min(MAX_TOTAL_BYTES.saturating_sub(used) / count.max(1))
}

/// The files of this request: cleaned, within the budgets, at most [`MAX_FILES`]. With `since`
/// only what was written after a session started. Sense Remote (#103): with `events`
/// (`[from, to)` Unix ms) the event lines of that window come first, merged into
/// `sense-events.jsonl` (already cleaned line by line); the raw logs share the rest.
pub fn collect_files(
    now: SystemTime,
    since: Option<&Offsets>,
    until: Option<&Offsets>,
    events: Option<(i64, i64)>,
) -> Vec<LogFile> {
    let mut files: Vec<LogFile> = Vec::new();
    if let Some((from, to)) = events {
        if let Some(text) = super::diag::read::collect(&event_dirs(), from, to, EVENTS_BUDGET) {
            files.push(LogFile {
                name: super::diag::read::UPLOAD_NAME.to_owned(),
                text,
            });
        }
    }
    let used: usize = files.iter().map(|f| f.text.len()).sum();
    let mut raw: Vec<(String, String)> = Vec::new();
    for (name, dir) in log_dirs() {
        if files.len() + raw.len() >= MAX_FILES {
            break;
        }
        if let Some(text) = read_recent(&dir, MAX_FILE_BYTES, now, since, until) {
            raw.push((name, text));
        }
    }
    let budget = raw_budget(raw.len(), used);
    files.extend(
        raw.into_iter()
            .map(|(name, text)| LogFile {
                name,
                text: fit_bytes(&sanitize(&text), budget),
            })
            .filter(|file| is_file_name(&file.name) && !file.text.trim().is_empty()),
    );
    files
}

// ---------------------------------------------------------------------------------------------
// Sessions (`--server`)
// ---------------------------------------------------------------------------------------------

/// One connection being recorded: the other computer, when it started, which role this
/// computer had and where the log files were then.
struct Session {
    /// The id sent to the panel (`session_id`): the same for every chunk of this connection.
    sid: String,
    peer: Option<String>,
    started_s: i64,
    role: Option<String>,
    /// Log file positions when the connection started, later after the last chunk.
    offsets: Offsets,
    /// Sense Remote (#103): event lines before this (Unix ms) already went in a chunk.
    cut_ms: i64,
    /// When the last chunk was tried (Unix s); the start at first.
    last_chunk_s: i64,
    chunk_in_flight: bool,
    /// Sense Remote (O10): last "alive" word of the window (Controller records; `None` = the
    /// window never sent one, the 24-hour rule applies).
    alive_s: Option<i64>,
}

static SESSIONS: Mutex<Option<HashMap<String, Session>>> = Mutex::new(None);
/// Most sessions open at once (a leftover entry is dropped, oldest first).
const MAX_SESSIONS: usize = 32;
/// Events this long before a connection's start belong to its record (the start itself is
/// written by another process a moment earlier).
const SESSION_LEAD_MS: i64 = 5000;

/// The connection key of a Host connection (its connection id) and of a Controller session
/// (the id the UI process made): separate name spaces.
fn host_key(conn_id: i32) -> String {
    format!("h{conn_id}")
}

fn controller_key(sid: &str) -> String {
    format!("c{sid}")
}

/// Sense Remote (#103): the session id of a Host connection. Connection ids start again with
/// every run of the service; the panel groups the chunks of a connection by this id, so it
/// carries the start too.
pub fn host_sid(conn_id: i32, started_s: i64) -> String {
    format!("h{started_s}-{conn_id}")
}

/// This computer's role as the contract names it.
fn own_role() -> Option<String> {
    super::installed_role().map(|role| role.as_str().to_owned())
}

/// `windows-x64` / `macos-arm64` like the release platforms, `ios-arm64`; anything else `linux`.
pub fn platform_name() -> &'static str {
    if cfg!(windows) {
        "windows-x64"
    } else if cfg!(target_os = "macos") {
        "macos-arm64"
    } else if cfg!(target_os = "ios") {
        super::report::IOS_PLATFORM
    } else {
        "linux"
    }
}

/// Log positions as the open-session marker keeps them, and back (only ever used as keys).
pub fn offsets_to_strings(offsets: &Offsets) -> HashMap<String, u64> {
    offsets
        .iter()
        .map(|(path, len)| (path.to_string_lossy().into_owned(), *len))
        .collect()
}

pub fn offsets_from_strings(offsets: HashMap<String, u64>) -> Offsets {
    offsets
        .into_iter()
        .map(|(path, len)| (PathBuf::from(path), len))
        .collect()
}

fn open_marker(session: &Session) -> super::diag::crash::OpenSession {
    super::diag::crash::OpenSession {
        sid: session.sid.clone(),
        peer: session.peer.clone(),
        started_s: session.started_s,
        role: session.role.clone(),
        cut_ms: session.cut_ms,
        offsets: offsets_to_strings(&session.offsets),
        ..Default::default()
    }
}

fn session_meta(session: &Session, peer: Option<String>, ended: i64) -> Meta {
    Meta {
        peer: peer.or_else(|| session.peer.clone()),
        session_id: Some(session.sid.clone()),
        started: Some(session.started_s),
        ended: Some(ended.max(session.started_s)),
        app_version: Some(super::update::current_version()),
        platform: Some(platform_name().to_owned()),
        role: session.role.clone(),
    }
}

fn session_started(key: String, sid: String, peer: Option<String>) {
    if !SUPPORTED || !PANEL_LOGS.load(Ordering::Relaxed) {
        return;
    }
    let now = SystemTime::now();
    let started_s = now_s();
    let session = Session {
        sid,
        peer,
        started_s,
        role: own_role(),
        offsets: snapshot_offsets(now),
        cut_ms: super::diag::now_ms() - SESSION_LEAD_MS,
        last_chunk_s: started_s,
        chunk_in_flight: false,
        alive_s: None,
    };
    let dir = super::diag::writer::events_dir();
    super::diag::crash::write_open(&dir, &open_marker(&session));
    {
        let mut guard = SESSIONS.lock().unwrap_or_else(|e| e.into_inner());
        let map = guard.get_or_insert_with(HashMap::new);
        if map.len() >= MAX_SESSIONS {
            if let Some(oldest) = map
                .iter()
                .min_by_key(|(_, s)| s.started_s)
                .map(|(key, _)| key.clone())
            {
                if let Some(old) = map.remove(&oldest) {
                    super::diag::crash::remove_open(&dir, &old.sid);
                }
            }
        }
        map.insert(key, session);
    }
    // The computer as it is now goes into this record (displays may have changed).
    #[cfg(not(target_os = "ios"))] // Sense Remote (#198): no health or display reading there.
    let _ = std::thread::Builder::new()
        .name("sense-diag-info".to_owned())
        .spawn(super::diag::sys::emit_info);
}

/// The connection is over: its record (the logs and events since it started, or since its last
/// chunk) goes to the panel. A session whose start was not noted (the panel did not take logs
/// then) sends nothing.
fn session_ended(key: &str, reason: Reason, peer: Option<String>) {
    let session = SESSIONS
        .lock()
        .unwrap_or_else(|e| e.into_inner())
        .as_mut()
        .and_then(|map| map.remove(key));
    let Some(session) = session else {
        return;
    };
    super::diag::crash::remove_open(&super::diag::writer::events_dir(), &session.sid);
    if !SUPPORTED || !PANEL_LOGS.load(Ordering::Relaxed) {
        return;
    }
    let now = now_s();
    let mut meta = session_meta(&session, peer, now);
    let mut from = session.cut_ms;
    let mut offsets = session.offsets;
    // Sense Remote (O14): failed rounds to one computer in a row go in one record.
    if let Some(peer) = meta.peer.clone() {
        let mut guard = FAILED.lock().unwrap_or_else(|e| e.into_inner());
        let map = guard.get_or_insert_with(HashMap::new);
        let state = map.entry(peer).or_default();
        if reason == Reason::ConnFailed {
            if failed_round_joins(state.last_sent_s, now) {
                if state.carry.is_none() {
                    state.carry = Some(Carry {
                        cut_ms: from,
                        offsets,
                        started_s: meta.started.unwrap_or(now),
                        at_s: now,
                    });
                }
                log::info!("Sense Remote: failed round joins the next record of this computer");
                return;
            }
            state.last_sent_s = Some(now);
        }
        if let Some(carry) = state.carry.take().filter(|c| now - c.at_s < FAILED_CARRY_MAX_S) {
            if carry.cut_ms < from {
                from = carry.cut_ms;
                offsets = carry.offsets;
            }
            meta.started = Some(meta.started.unwrap_or(now).min(carry.started_s));
        }
        if map.len() > MAX_SESSIONS {
            map.retain(|_, s| s.last_sent_s.is_some_and(|t| now - t < FAILED_CARRY_MAX_S));
        }
    }
    let (budget_option, per_hour) = slot_of(reason);
    let mut record = retry::Pending {
        reason,
        meta,
        since: Some(offsets),
        until: None,
        from_ms: from,
        to_ms: super::diag::now_ms(),
        at_s: now,
        tries: 0,
        next_s: 0,
    };
    // S21: until the panel has it (or refused it) a marker says so, for the next start too.
    retry::mark(&super::diag::writer::events_dir(), &record);
    let spawned = std::thread::Builder::new()
        .name("sense-log-upload".to_owned())
        .spawn(move || {
            if take_slot(budget_option, per_hour, now_s()) {
                // The last lines of the other processes (the window's own end event) reach
                // their files first.
                std::thread::sleep(Duration::from_secs(2));
                record.to_ms = super::diag::now_ms();
                send_first(record);
            } else {
                retry::forget(&super::diag::writer::events_dir(), &record);
                log::info!("Sense Remote: session log skipped, {per_hour} an hour is the limit");
            }
        });
    if let Err(err) = spawned {
        log::warn!("Sense Remote: session log not started: {err}");
    }
}

/// Sense Remote (O14): failed rounds of one computer: when the last failed record went, and a
/// round that joins the next record.
#[derive(Default)]
struct FailedState {
    last_sent_s: Option<i64>,
    carry: Option<Carry>,
}

struct Carry {
    cut_ms: i64,
    offsets: Offsets,
    started_s: i64,
    at_s: i64,
}

static FAILED: Mutex<Option<HashMap<String, FailedState>>> = Mutex::new(None);

/// Pure: a failed round this soon after the last failed record of the computer sends nothing
/// of its own; it joins the next record.
pub fn failed_round_joins(last_sent_s: Option<i64>, now: i64) -> bool {
    last_sent_s.is_some_and(|t| now - t < FAILED_MERGE_S)
}

/// Sense Remote (O10, O13): what happens to an open record at `now`.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Expiry {
    Keep,
    /// The window stopped saying it is alive.
    UiGone,
    /// Open 24 hours without an end.
    Limit,
}

/// Pure: `alive_s` = the window's last "alive" word (Controller), `started_s` = the record's start.
pub fn session_expiry(alive_s: Option<i64>, started_s: i64, now: i64) -> Expiry {
    match alive_s {
        Some(alive) if now - alive >= CONTROLLER_ALIVE_TIMEOUT_S => Expiry::UiGone,
        Some(_) => Expiry::Keep,
        None if now - started_s >= MAX_SESSION_S => Expiry::Limit,
        None => Expiry::Keep,
    }
}

/// Pure (O11): the previous `--server` run had another version or role, so it was stopped by an
/// update or a role change, not by a crash. Unknown (first run) = no change.
pub fn run_changed(previous: &str, current: &str) -> bool {
    !previous.trim().is_empty() && previous.trim() != current
}

/// Sense Remote (Sürüm 22, D5): whether this run is the first of a computer or of a version (pure):
/// the panel then gets one short record, so a good installation or update leaves a trace too.
fn health_reason(previous: &str, current: &str) -> Option<&'static str> {
    fn version(stamp: &str) -> &str {
        stamp.trim().split('|').next().unwrap_or("")
    }
    if previous.trim().is_empty() {
        Some("ilk_kayit")
    } else {
        (version(previous) != version(current)).then_some("surum_degisti")
    }
}

/// The events of the last quarter of an hour (the update, the start) and no older log lines. Sent
/// as a chunk (`periodic`), the only fitting reason today's panel takes; tried once, a network
/// that is away waits in `retry` as every record does.
fn send_health_note(why: &str) {
    let now = now_s();
    if NEW_REASONS_REFUSED.load(Ordering::Relaxed)
        || !take_slot(OPTION_PERIODIC, PERIODIC_PER_HOUR, now)
    {
        return;
    }
    super::diag::event_in(
        None,
        "sys",
        "saglik",
        json!({ "neden": why, "surum": super::update::current_version() }),
    );
    // The event writer runs on its own thread.
    std::thread::sleep(Duration::from_secs(1));
    let now_ms = super::diag::now_ms();
    send_first(retry::Pending {
        reason: Reason::Periodic,
        meta: Meta {
            session_id: Some(format!("s{now}")),
            started: Some(now),
            ended: Some(now),
            app_version: Some(super::update::current_version()),
            platform: Some(platform_name().to_owned()),
            role: own_role(),
            ..Meta::default()
        },
        since: Some(snapshot_offsets(SystemTime::now())),
        until: None,
        from_ms: now_ms - CRASH_BEFORE_MS,
        to_ms: now_ms + 1000,
        at_s: now,
        tries: 0,
        next_s: 0,
    });
}

/// `ver|role` of this run.
fn run_stamp() -> String {
    format!("{}|{}", super::update::current_version(), own_role().unwrap_or_default())
}

/// Closes the records that expired (O10, O13) with a `conn/end` event in their own session, and
/// starts a new record for a Host connection that passed 24 hours (it is still open).
fn expire_sessions(now: i64) {
    let expired: Vec<(String, String, Option<String>, Expiry)> = {
        let guard = SESSIONS.lock().unwrap_or_else(|e| e.into_inner());
        guard
            .as_ref()
            .map(|map| {
                map.iter()
                    .filter_map(|(key, s)| match session_expiry(s.alive_s, s.started_s, now) {
                        Expiry::Keep => None,
                        e => Some((key.clone(), s.sid.clone(), s.peer.clone(), e)),
                    })
                    .collect()
            })
            .unwrap_or_default()
    };
    for (key, sid, peer, expiry) in expired {
        let host = key.starts_with('h');
        let neden = if expiry == Expiry::UiGone { "ui_gitti" } else { "sinir_24sa" };
        log::info!("Sense Remote: connection record closed ({neden})");
        super::diag::event_in(
            Some(&sid),
            "conn",
            "end",
            json!({ "taraf": if host { "host" } else { "controller" }, "neden": neden }),
        );
        session_ended(&key, Reason::Session, None);
        if host && expiry == Expiry::Limit {
            if let Ok(conn_id) = key[1..].parse::<i32>() {
                let new_sid = host_sid(conn_id, now);
                if super::diag::session().as_deref() == Some(sid.as_str()) {
                    super::diag::set_session(Some(&new_sid));
                }
                session_started(key, new_sid, peer);
            }
        }
    }
}

/// Sense Remote (O11): a Controller record the previous `--server` run left open goes back into
/// the table: the window may still be alive (only the service restarted). Its next "alive"
/// word keeps it; without one it closes as `ui_gitti` after [`CONTROLLER_ALIVE_TIMEOUT_S`].
fn restore_controller(open: super::diag::crash::OpenSession, now: i64) {
    let session = Session {
        sid: open.sid.clone(),
        peer: open.peer,
        started_s: open.started_s,
        role: open.role,
        offsets: offsets_from_strings(open.offsets),
        cut_ms: open.cut_ms,
        last_chunk_s: now,
        chunk_in_flight: false,
        alive_s: Some(now),
    };
    super::diag::crash::write_open(&super::diag::writer::events_dir(), &open_marker(&session));
    let mut guard = SESSIONS.lock().unwrap_or_else(|e| e.into_inner());
    let map = guard.get_or_insert_with(HashMap::new);
    if map.len() < MAX_SESSIONS {
        map.insert(open.sid, session);
    }
}

/// Sessions due for a chunk at `now` (pure): open longer than [`PERIODIC_S`] since the last
/// try, none in flight. `(key, last_chunk_s, in_flight)`.
pub fn chunks_due(sessions: &[(String, i64, bool)], now: i64) -> Vec<String> {
    let mut due: Vec<&(String, i64, bool)> = sessions
        .iter()
        .filter(|(_, last, in_flight)| !*in_flight && now - *last >= PERIODIC_S)
        .collect();
    due.sort_by_key(|(_, last, _)| *last);
    due.into_iter().map(|(key, _, _)| key.clone()).collect()
}

/// Sense Remote (#103, contract §2 `periodic`): every five minutes an open connection sends what
/// came since its last chunk, with the same session id. A chunk moves the session's start only
/// once the panel took it; a refused chunk is sent again with the next one or with the end.
fn periodic_tick() {
    let now = now_s();
    // Records whose end never came (the window process died, 24 hours passed) are closed with
    // their record (O10, O13).
    expire_sessions(now);
    if !SUPPORTED || !PANEL_LOGS.load(Ordering::Relaxed) || NEW_REASONS_REFUSED.load(Ordering::Relaxed) {
        return;
    }
    let state: Vec<(String, i64, bool)> = SESSIONS
        .lock()
        .unwrap_or_else(|e| e.into_inner())
        .as_ref()
        .map(|map| {
            map.iter()
                .map(|(key, s)| (key.clone(), s.last_chunk_s, s.chunk_in_flight))
                .collect()
        })
        .unwrap_or_default();
    for key in chunks_due(&state, now) {
        if !take_slot(OPTION_PERIODIC, PERIODIC_PER_HOUR, now) {
            log::info!("Sense Remote: log chunk skipped, {PERIODIC_PER_HOUR} an hour is the limit");
            return;
        }
        let to = super::diag::now_ms() - CHUNK_LAG_MS;
        let job = {
            let mut guard = SESSIONS.lock().unwrap_or_else(|e| e.into_inner());
            let job = guard.as_mut().and_then(|map| map.get_mut(&key)).map(|s| {
                s.last_chunk_s = now;
                s.chunk_in_flight = true;
                (session_meta(s, None, now), s.offsets.clone(), s.cut_ms)
            });
            job
        };
        let Some((meta, offsets, from)) = job else {
            continue;
        };
        let next_offsets = snapshot_offsets(SystemTime::now());
        let chunk_key = key.clone();
        let spawned = std::thread::Builder::new()
            .name("sense-log-chunk".to_owned())
            .spawn(move || {
                let outcome = send_blocking(Reason::Periodic, meta, Some(&offsets), None, Some((from, to)));
                let mut guard = SESSIONS.lock().unwrap_or_else(|e| e.into_inner());
                if let Some(s) = guard.as_mut().and_then(|map| map.get_mut(&chunk_key)) {
                    s.chunk_in_flight = false;
                    if outcome == Outcome::Sent {
                        s.cut_ms = to;
                        s.offsets = next_offsets;
                        super::diag::crash::write_open(&super::diag::writer::events_dir(), &open_marker(s));
                    }
                };
            });
        if let Err(err) = spawned {
            log::warn!("Sense Remote: log chunk not started: {err}");
            if let Some(s) = SESSIONS
                .lock()
                .unwrap_or_else(|e| e.into_inner())
                .as_mut()
                .and_then(|map| map.get_mut(&key))
            {
                s.chunk_in_flight = false;
            }
        }
    }
}

// ---------------------------------------------------------------------------------------------
// Crash records (`--server`, contract §2 `crash`)
// ---------------------------------------------------------------------------------------------

/// At the first heartbeat answer that takes logs: connections the previous run left open go with
/// their own session id, then the newest unhandled panic flag.
fn crash_check_once() {
    static DONE: AtomicBool = AtomicBool::new(false);
    if !SUPPORTED || DONE.swap(true, Ordering::SeqCst) {
        return;
    }
    let spawned = std::thread::Builder::new()
        .name("sense-log-crash".to_owned())
        .spawn(|| {
            let dir = super::diag::writer::events_dir();
            // Sense Remote (O11): the previous run ended with an update or a role change.
            let (health_note, stopped_on_purpose) = {
                let _lock = OPTIONS.lock().unwrap_or_else(|e| e.into_inner());
                let previous = config::LocalConfig::get_option(OPTION_RUN);
                let current = run_stamp();
                config::LocalConfig::set_option(OPTION_RUN.to_owned(), current.clone());
                (health_reason(&previous, &current), run_changed(&previous, &current))
            };
            for open in super::diag::crash::take_open(&dir) {
                // S21: an ended record the panel never got.
                if retry::restore(&open, now_s()) {
                    continue;
                }
                // A Controller window may have outlived the service: its record goes on.
                if open.sid.starts_with('c') {
                    restore_controller(open, now_s());
                    continue;
                }
                if stopped_on_purpose {
                    if NEW_REASONS_REFUSED.load(Ordering::Relaxed)
                        || !take_slot(OPTION_SESSIONS, SESSION_PER_HOUR, now_s())
                    {
                        continue;
                    }
                    super::diag::event_in(
                        Some(&open.sid),
                        "conn",
                        "end",
                        json!({ "taraf": "host", "neden": "servis_yeniden_basladi" }),
                    );
                    let meta = Meta {
                        peer: open.peer,
                        session_id: Some(open.sid),
                        started: Some(open.started_s),
                        ended: Some(now_s().max(open.started_s)),
                        app_version: Some(super::update::current_version()),
                        platform: Some(platform_name().to_owned()),
                        role: open.role,
                    };
                    let offsets = offsets_from_strings(open.offsets);
                    send_left_open(Reason::Session, meta, offsets, open.cut_ms);
                    continue;
                }
                if NEW_REASONS_REFUSED.load(Ordering::Relaxed)
                    || !take_slot(OPTION_CRASH, CRASH_PER_HOUR, now_s())
                {
                    break;
                }
                let meta = Meta {
                    peer: open.peer,
                    session_id: Some(open.sid),
                    started: Some(open.started_s),
                    ended: Some(now_s().max(open.started_s)),
                    app_version: Some(super::update::current_version()),
                    platform: Some(platform_name().to_owned()),
                    role: open.role,
                };
                let offsets = offsets_from_strings(open.offsets);
                log::info!("Sense Remote: the previous run left a connection record open");
                send_left_open(Reason::Crash, meta, offsets, open.cut_ms);
            }
            scan_panics();
            if let Some(why) = health_note {
                send_health_note(why);
            }
        });
    if let Err(err) = spawned {
        log::warn!("Sense Remote: crash check not started: {err}");
    }
}

/// A panic flag of any process newer than the last one handled: the events before it go to the
/// panel. When the panicked process had a connection record open here, that record ends with it.
fn scan_panics() {
    if !SUPPORTED || !PANEL_LOGS.load(Ordering::Relaxed) || NEW_REASONS_REFUSED.load(Ordering::Relaxed) {
        return;
    }
    let now_ms = super::diag::now_ms();
    let oldest = now_ms - (RECENT_S as i64) * 1000;
    let flags: Vec<super::diag::crash::PanicFlag> = event_dirs()
        .iter()
        .flat_map(|dir| super::diag::crash::read_flags(dir))
        .filter(|f| f.t >= oldest && f.t <= now_ms + 60_000)
        .collect();
    let flag = {
        let _lock = OPTIONS.lock().unwrap_or_else(|e| e.into_inner());
        let seen = config::LocalConfig::get_option(OPTION_CRASH_SEEN)
            .trim()
            .parse::<i64>()
            .unwrap_or(0);
        let Some(flag) = super::diag::crash::newest_unseen(&flags, seen) else {
            return;
        };
        // Handled before sending: a send that crashes again is not repeated in a loop.
        config::LocalConfig::set_option(OPTION_CRASH_SEEN.to_owned(), flag.t.to_string());
        flag
    };
    if !take_slot(OPTION_CRASH, CRASH_PER_HOUR, now_s()) {
        log::info!("Sense Remote: crash record skipped, {CRASH_PER_HOUR} an hour is the limit");
        return;
    }
    // The record of the connection the panicked process had open, if this process holds it.
    let open = flag.s.as_deref().and_then(|sid| {
        let mut guard = SESSIONS.lock().unwrap_or_else(|e| e.into_inner());
        let map = guard.as_mut()?;
        let key = map.iter().find(|(_, s)| s.sid == sid).map(|(key, _)| key.clone())?;
        map.remove(&key)
    });
    let (meta, offsets, from) = match open {
        Some(session) => {
            super::diag::crash::remove_open(&super::diag::writer::events_dir(), &session.sid);
            let meta = session_meta(&session, None, flag.t / 1000);
            (meta, Some(session.offsets), session.cut_ms)
        }
        None => {
            let meta = Meta {
                session_id: flag.s.clone(),
                started: Some((flag.t - CRASH_BEFORE_MS) / 1000),
                ended: Some(flag.t / 1000),
                app_version: Some(super::update::current_version()),
                platform: Some(platform_name().to_owned()),
                role: own_role(),
                ..Meta::default()
            };
            (meta, None, flag.t - CRASH_BEFORE_MS)
        }
    };
    log::info!("Sense Remote: a process panicked ({}), its record goes to the panel", flag.p);
    let to = flag.t + 5000;
    let spawned = std::thread::Builder::new()
        .name("sense-log-crash".to_owned())
        .spawn(move || {
            send_blocking(Reason::Crash, meta, offsets.as_ref(), None, Some((from, to)));
        });
    if let Err(err) = spawned {
        log::warn!("Sense Remote: crash record not started: {err}");
    }
}

/// The `--server`'s background work for the record: `sys/info` at start (hardware after two
/// minutes), `sys/load` every minute, chunks of long connections, panic flags.
fn start_ticker() {
    static STARTED: AtomicBool = AtomicBool::new(false);
    if STARTED.swap(true, Ordering::SeqCst) {
        return;
    }
    let spawned = std::thread::Builder::new()
        .name("sense-diag-tick".to_owned())
        .spawn(|| {
            // Sense Remote (#198): the iPhone app only sends chunks, and only while in front.
            #[cfg(target_os = "ios")]
            loop {
                std::thread::sleep(Duration::from_secs(30));
                if super::ios_beat::in_front() {
                    periodic_tick();
                    scan_panics();
                }
            }
            #[cfg(not(target_os = "ios"))]
            super::diag::sys::emit_info();
            #[cfg(not(target_os = "ios"))]
            let mut load = super::diag::sys::Load::default();
            #[cfg(not(target_os = "ios"))]
            let mut ticks: u64 = 0;
            #[cfg(not(target_os = "ios"))]
            loop {
                std::thread::sleep(Duration::from_secs(30));
                ticks = ticks.wrapping_add(1);
                // Hardware from the second minute on, until the inventory is there (K45).
                if ticks >= 4 {
                    super::diag::sys::refresh_hardware();
                }
                if ticks % 2 == 0 {
                    if let Some(fields) = load.sample() {
                        super::diag::event("sys", "load", fields);
                    }
                }
                periodic_tick();
                if ticks % 2 == 1 {
                    scan_panics();
                }
            }
        });
    if let Err(err) = spawned {
        log::warn!("Sense Remote: record ticker not started: {err}");
    }
}

// ---------------------------------------------------------------------------------------------
// Sending (`--server`)
// ---------------------------------------------------------------------------------------------

fn now_s() -> i64 {
    SystemTime::now()
        .duration_since(SystemTime::UNIX_EPOCH)
        .map(|d| d.as_secs() as i64)
        .unwrap_or(0)
}

/// Takes one of the hour's slots of the limiter kept under `option` (stored before sending, so a
/// crash loop is counted).
fn take_slot(option: &str, per_hour: usize, now: i64) -> bool {
    let _lock = OPTIONS.lock().unwrap_or_else(|e| e.into_inner());
    let sent = parse_sent(&config::LocalConfig::get_option(option));
    if recent(&sent, now).len() >= per_hour {
        return false;
    }
    config::LocalConfig::set_option(option.to_owned(), join_sent(&record_send(&sent, now)));
    true
}

/// `ts` of the next request: the clock, always above the last one sent.
fn next_ts() -> i64 {
    let _lock = OPTIONS.lock().unwrap_or_else(|e| e.into_inner());
    let last = super::report_sig::parse_reservation(&config::LocalConfig::get_option(OPTION_TS));
    let ts = super::report_sig::next_ts(last, now_s());
    config::LocalConfig::set_option(OPTION_TS.to_owned(), ts.to_string());
    ts
}

struct Flight;

impl Flight {
    fn begin() -> Option<Flight> {
        (!SENDING.swap(true, Ordering::SeqCst)).then_some(Flight)
    }
}

impl Drop for Flight {
    fn drop(&mut self) {
        SENDING.store(false, Ordering::SeqCst);
    }
}

/// How a send ended.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Outcome {
    Sent,
    Refused(u16),
    Failed,
    Nothing,
}

/// The hourly limiter of `reason`: its option and its slots.
fn slot_of(reason: Reason) -> (&'static str, usize) {
    match reason {
        Reason::ConnFailed => (OPTION_FAILED, FAILED_PER_HOUR),
        Reason::Crash => (OPTION_CRASH, CRASH_PER_HOUR),
        Reason::Periodic => (OPTION_PERIODIC, PERIODIC_PER_HOUR),
        Reason::UpdateFailed | Reason::Manual => (OPTION_SENT, AUTO_PER_HOUR),
        Reason::Session | Reason::ConnNoVideo => (OPTION_SESSIONS, SESSION_PER_HOUR),
    }
}

fn send_pending(p: &retry::Pending) -> Outcome {
    send_blocking(
        p.reason,
        p.meta.clone(),
        p.since.as_ref(),
        p.until.as_ref(),
        Some((p.from_ms, p.to_ms)),
    )
}

/// The first send of a record. Its log files end here: what is written while the panel answers
/// slowly belongs to the next session, also when this record goes again later.
fn send_first(mut record: retry::Pending) {
    record.until = Some(snapshot_offsets(SystemTime::now()));
    let outcome = send_pending(&record);
    retry::first_sent(record, outcome);
}

/// The record of a connection the previous run left open (its slot is taken).
fn send_left_open(reason: Reason, meta: Meta, offsets: Offsets, from_ms: i64) {
    let record = retry::Pending {
        reason,
        at_s: meta.ended.unwrap_or_else(now_s),
        meta,
        since: Some(offsets),
        until: None,
        from_ms,
        to_ms: super::diag::now_ms(),
        tries: 0,
        next_s: 0,
    };
    send_first(record);
}

/// Read, clean, sign and send. Blocking; runs on its own thread. Sessions of two connections
/// that end together wait for each other (one send at a time). `events`: the window of event
/// lines that goes with it (`[from, to)` Unix ms).
fn send_blocking(
    reason: Reason,
    meta: Meta,
    since: Option<&Offsets>,
    until: Option<&Offsets>,
    events: Option<(i64, i64)>,
) -> Outcome {
    let mut flight = Flight::begin();
    for _ in 0..30 {
        if flight.is_some() {
            break;
        }
        std::thread::sleep(Duration::from_secs(2));
        flight = Flight::begin();
    }
    let Some(_flight) = flight else {
        return Outcome::Failed;
    };
    let files = collect_files(SystemTime::now(), since, until, events);
    if files.is_empty() {
        log::info!("Sense Remote: no log to send ({})", reason.as_str());
        return Outcome::Nothing;
    }
    let id = config::Config::get_id();
    let uuid = crate::encode64(hbb_common::get_uuid());
    let (secret_key, _) = config::Config::get_key_pair();
    let ts = next_ts();
    let Some(body) = signed_body(&id, &uuid, ts, reason.as_str(), &meta, &files, &secret_key) else {
        log::warn!("Sense Remote: logs not sent, no device key");
        return Outcome::Failed;
    };
    let url = format!("{}{PATH}", super::api_server());
    let runtime = match tokio::runtime::Builder::new_current_thread().enable_all().build() {
        Ok(runtime) => runtime,
        Err(err) => {
            log::warn!("Sense Remote: logs not sent, no runtime: {err}");
            return Outcome::Failed;
        }
    };
    let answer = runtime.block_on(crate::common::post_request_with_status(url, body.to_string(), ""));
    // Only the outcome: never a log line, a key or a path.
    match answer {
        Ok((200, _)) => {
            log::info!(
                "Sense Remote: {} log file(s) sent to the panel ({})",
                files.len(),
                reason.as_str()
            );
            Outcome::Sent
        }
        Ok((status, _)) => {
            log::warn!("Sense Remote: logs not taken by the panel (status {status}, {})", reason.as_str());
            if status == 400 && matches!(reason, Reason::Periodic | Reason::Crash) {
                NEW_REASONS_REFUSED.store(true, Ordering::Relaxed);
                log::info!("Sense Remote: the panel takes no chunks or crash records; not tried again");
            }
            Outcome::Refused(status)
        }
        Err(_) => {
            log::warn!("Sense Remote: logs not sent, the panel is not reachable");
            Outcome::Failed
        }
    }
}

/// An error-triggered send (`--server` process): the panel takes logs, the hour's slots are not
/// used up. Never blocks the caller.
pub fn trigger_auto(reason: Reason, peer: Option<String>) {
    if !SUPPORTED || !PANEL_LOGS.load(Ordering::Relaxed) || reason == Reason::Manual {
        return;
    }
    let meta = Meta {
        peer,
        started: Some(now_s()),
        ended: Some(now_s()),
        app_version: Some(super::update::current_version()),
        platform: Some(platform_name().to_owned()),
        role: own_role(),
        ..Meta::default()
    };
    let now_ms = super::diag::now_ms();
    let record = retry::Pending {
        reason,
        meta,
        since: None,
        until: None,
        from_ms: now_ms - EVENTS_LOOKBACK_MS,
        to_ms: now_ms + 1000,
        at_s: now_s(),
        tries: 0,
        next_s: 0,
    };
    let spawned = std::thread::Builder::new()
        .name("sense-log-upload".to_owned())
        .spawn(move || {
            if take_slot(OPTION_SENT, AUTO_PER_HOUR, now_s()) {
                send_first(record);
            } else {
                log::info!("Sense Remote: log send skipped, {AUTO_PER_HOUR} an hour is the limit");
            }
        });
    if let Err(err) = spawned {
        log::warn!("Sense Remote: log send not started: {err}");
    }
}

/// The panel asked for the log (`sense_log_request`). Not counted in the hour's slots (the panel
/// limits it); a failed try is repeated no sooner than [`MANUAL_RETRY_S`].
fn trigger_manual() {
    if !SUPPORTED || !PANEL_LOGS.load(Ordering::Relaxed) || SENDING.load(Ordering::SeqCst) {
        return;
    }
    let now = now_s();
    if now - LAST_MANUAL.load(Ordering::SeqCst) < MANUAL_RETRY_S {
        return;
    }
    LAST_MANUAL.store(now, Ordering::SeqCst);
    let meta = Meta {
        started: Some(now),
        ended: Some(now),
        app_version: Some(super::update::current_version()),
        platform: Some(platform_name().to_owned()),
        role: own_role(),
        ..Meta::default()
    };
    let now_ms = super::diag::now_ms();
    let events = Some((now_ms - EVENTS_LOOKBACK_MS, now_ms + 1000));
    let spawned = std::thread::Builder::new()
        .name("sense-log-upload".to_owned())
        .spawn(move || {
            send_blocking(Reason::Manual, meta, None, None, events);
        });
    if let Err(err) = spawned {
        log::warn!("Sense Remote: log send not started: {err}");
    }
}

// ---------------------------------------------------------------------------------------------
// Call points
// ---------------------------------------------------------------------------------------------

/// Whether the panel announced `logs_v1`. Same rule as `health_v2::panel_takes_v2`.
pub fn panel_takes_logs(caps: Option<&[String]>) -> bool {
    caps.is_some_and(|caps| caps.iter().any(|cap| cap == PANEL_CAP_LOGS))
}

/// Every parsed heartbeat answer (`hbbs_http/sync.rs`): the panel's capabilities and its request.
/// Sense Remote (#103): the `--server`'s event record and its ticker start with the first one;
/// the first that takes logs also checks how the previous run ended.
pub fn on_answer(panel_caps: Option<&[String]>, log_request: bool) {
    let on = panel_takes_logs(panel_caps);
    if PANEL_LOGS.swap(on, Ordering::Relaxed) != on {
        log::info!("Sense Remote: panel logs_v1 {}", if on { "on" } else { "off" });
    }
    if keeps_records() {
        super::diag::init();
        start_ticker();
        if on {
            crash_check_once();
            retry::flush();
        }
    }
    if on && log_request {
        trigger_manual();
    }
}

/// A Host desktop connection was authorized (`src/server/connection.rs`): its record starts.
pub fn host_started(conn_id: i32, peer_id: &str) {
    let peer = clean_peer(peer_id);
    let sid = host_sid(conn_id, now_s());
    super::diag::set_session(Some(&sid));
    super::diag::event(
        "conn",
        "start",
        json!({ "taraf": "host", "baglanti": conn_id, "karsi": peer }),
    );
    session_started(host_key(conn_id), sid, peer);
}

/// A Host connection closed: `remote` = an authorized desktop connection (not file transfer,
/// port forward, terminal), `video_sent` = a video frame went out. Every desktop connection
/// leaves its record; one that closed without a frame is marked `conn_no_video`.
pub fn host_closed(conn_id: i32, remote: bool, video_sent: bool, peer_id: &str) {
    if !remote {
        return;
    }
    let reason = if video_sent { Reason::Session } else { Reason::ConnNoVideo };
    super::diag::event(
        "conn",
        "end",
        json!({ "taraf": "host", "baglanti": conn_id, "neden": reason.as_str(), "goruntu_gitti": video_sent }),
    );
    if let Some(current) = super::diag::session() {
        if current.starts_with('h') && current.ends_with(&format!("-{conn_id}")) {
            super::diag::end_session(&current);
        }
    }
    session_ended(&host_key(conn_id), reason, clean_peer(peer_id));
}

/// Every heartbeat (`update::extend_heartbeat`): the send happens when the update turns `failed`,
/// and (S21) again for every further attempt that failed, also one that began and ended between
/// two heartbeats.
#[cfg(not(target_os = "ios"))]
pub fn on_update_state(failed: bool) {
    let attempt = failed.then(|| {
        super::update::heartbeat_status()
            .map(|s| (s.oid, s.target, s.attempts))
            .unwrap_or_default()
    });
    let due = {
        let mut last = UPDATE_FAILED.lock().unwrap_or_else(|e| e.into_inner());
        new_failure(&mut last, attempt)
    };
    if due {
        trigger_auto(Reason::UpdateFailed, None);
    }
}

/// Pure: `now` is a failed attempt the last heartbeat did not tell yet.
fn new_failure(last: &mut Option<FailedAttempt>, now: Option<FailedAttempt>) -> bool {
    let due = now.is_some() && *last != now;
    *last = now;
    due
}

/// UI process (`src/client/io_loop.rs`): a Controller session starts. Returns the session id the
/// end call needs; tells the `--server` process (which notes the log positions). Never blocks,
/// never sends a path.
pub fn controller_started(peer_id: &str) -> Option<String> {
    if !SUPPORTED {
        return None;
    }
    let peer = clean_peer(peer_id)?;
    static COUNTER: AtomicI64 = AtomicI64::new(0);
    let sid = format!("{}-{}", now_s(), COUNTER.fetch_add(1, Ordering::Relaxed));
    // Sense Remote (#103): this process's events belong to the session from now on; O12: this
    // connection thread's (and its video threads') events to this session whatever the others do.
    super::diag::set_session(Some(&controller_key(&sid)));
    super::diag::set_thread_session(Some(&controller_key(&sid)));
    super::diag::event("conn", "start", json!({ "taraf": "controller", "karsi": peer }));
    let message = SenseLogIpc::ControllerStart {
        sid: sid.clone(),
        peer,
    };
    send_in_thread(message);
    Some(sid)
}

/// UI process: the Controller session `sid` ended for `reason` (`session`, `conn_no_video` or
/// `conn_failed`).
pub fn controller_ended(sid: &str, reason: Reason, peer_id: &str) {
    if !SUPPORTED || !matches!(reason, Reason::Session | Reason::ConnNoVideo | Reason::ConnFailed) {
        return;
    }
    super::diag::event("conn", "end", json!({ "taraf": "controller", "neden": reason.as_str() }));
    super::diag::end_session(&controller_key(sid));
    if super::diag::thread_session().as_deref() == Some(controller_key(sid).as_str()) {
        super::diag::set_thread_session(None);
    }
    let Some(peer) = clean_peer(peer_id) else {
        return;
    };
    send_in_thread(SenseLogIpc::ControllerEnd {
        sid: sid.to_owned(),
        peer,
        reason: reason.as_str().to_owned(),
    });
}

/// Sense Remote (O10): UI process, once a minute while a Controller session is open
/// (`io_loop`): the `--server` keeps the record open only while these come.
pub fn controller_alive(sid: &str, peer_id: &str) {
    if !SUPPORTED {
        return;
    }
    let Some(peer) = clean_peer(peer_id) else {
        return;
    };
    send_in_thread(SenseLogIpc::ControllerAlive {
        sid: sid.to_owned(),
        peer,
    });
}

/// Sense Remote (O10): status tick `n` of a Controller connection sends the alive word.
pub fn alive_tick(n: u32) -> bool {
    n == CONTROLLER_ALIVE_FIRST
        || (n > CONTROLLER_ALIVE_FIRST && (n - CONTROLLER_ALIVE_FIRST) % CONTROLLER_ALIVE_EVERY == 0)
}

// Sense Remote (#198): no `--server` on iOS; the app keeps the record itself and sends it to the
// panel (`keeps_records`). Handled here and now, so a start always comes before its end.
#[cfg(target_os = "ios")]
fn send_in_thread(message: SenseLogIpc) {
    on_main_ipc(message);
}

#[cfg(not(target_os = "ios"))]
fn send_in_thread(message: SenseLogIpc) {
    let _ = std::thread::Builder::new()
        .name("sense-log-ipc".to_owned())
        .spawn(move || send_to_server(message));
}

/// UI -> `--server`. Windows: only the SYSTEM-owned main pipe (the service's `--server`), as for
/// the identity requests; macOS: the user `--server`.
#[cfg(not(target_os = "ios"))]
#[tokio::main(flavor = "current_thread")]
async fn send_to_server(message: SenseLogIpc) {
    let data = crate::ipc::Data::SenseLog(message);
    #[cfg(windows)]
    match crate::ipc::connect_main_system(1_000).await {
        Ok(mut conn) => {
            let _ = conn.send(&data).await;
        }
        Err(err) => log::debug!("Sense Remote: the main IPC is not served by the service: {err}"),
    }
    // One way: not a bare send (see `set_data_async`).
    #[cfg(not(windows))]
    let _ = crate::ipc::set_data_async(&data).await;
}

/// Main IPC handler (`ipc::handle`): acts only in the `--server` process, only on clean ids and
/// the three connection reasons. No answer.
pub fn on_main_ipc(message: SenseLogIpc) {
    if !keeps_records() {
        return;
    }
    match message {
        SenseLogIpc::ControllerStart { sid, peer } => {
            let (Some(sid), Some(peer)) = (clean_peer(&sid), clean_peer(&peer)) else {
                return;
            };
            let key = controller_key(&sid);
            session_started(key.clone(), key, Some(peer));
        }
        SenseLogIpc::ControllerEnd { sid, peer, reason } => {
            let (Some(sid), Some(peer), Some(reason)) =
                (clean_peer(&sid), clean_peer(&peer), Reason::from_ipc(&reason))
            else {
                return;
            };
            session_ended(&controller_key(&sid), reason, Some(peer));
        }
        SenseLogIpc::ControllerAlive { sid, peer } => {
            let (Some(sid), Some(peer)) = (clean_peer(&sid), clean_peer(&peer)) else {
                return;
            };
            let key = controller_key(&sid);
            let now = now_s();
            let mark = |now: i64| -> bool {
                let mut guard = SESSIONS.lock().unwrap_or_else(|e| e.into_inner());
                match guard.as_mut().and_then(|map| map.get_mut(&key)) {
                    Some(s) => {
                        s.alive_s = Some(now);
                        true
                    }
                    None => false,
                }
            };
            // O11: the service restarted while the window lived on: the record starts again.
            if !mark(now) {
                session_started(key.clone(), key.clone(), Some(peer));
                mark(now);
            }
        }
    }
}

// ---------------------------------------------------------------------------------------------
// Dart lines
// ---------------------------------------------------------------------------------------------

/// Lines a window may send per second (a runaway `debugPrint` loop must not fill the disk).
const DART_LINES_PER_S: u32 = 300;
static DART_WINDOW: Mutex<(i64, u32)> = Mutex::new((0, 0));

fn dart_line_allowed(now: i64) -> bool {
    let mut window = DART_WINDOW.lock().unwrap_or_else(|e| e.into_inner());
    if window.0 != now {
        *window = (now, 0);
    }
    window.1 += 1;
    window.1 <= DART_LINES_PER_S
}

/// `main_sense_dart_log` (FFI): a Dart error or `debugPrint` line goes into this process's Rust
/// log, which is where the session record reads it from. `level` is `error`, `warn` or anything
/// else (debug). At most 4000 characters per line.
pub fn dart_line(level: &str, line: &str) {
    if !dart_line_allowed(now_s()) {
        return;
    }
    let line: String = line.chars().take(4000).collect();
    match level {
        "error" => log::error!(target: "dart", "{line}"),
        "warn" => log::warn!(target: "dart", "{line}"),
        _ => log::debug!(target: "dart", "{line}"),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn verify(pk: &str, bytes: &[u8], sig: &str) -> bool {
        let pk = sign::PublicKey::from_slice(&URL_SAFE_NO_PAD.decode(pk).unwrap()).unwrap();
        let Ok(sig) = URL_SAFE_NO_PAD.decode(sig) else {
            return false;
        };
        let Ok(sig) = sign::Signature::from_bytes(&sig) else {
            return false;
        };
        sign::verify_detached(&sig, bytes, &pk)
    }

    // ---- cleaning ----

    #[test]
    fn passwords_tokens_and_keys_are_masked() {
        let cases = [
            ("login with password=hunter2 ok", "login with password=*** ok"),
            ("password: hunter2", "password: ***"),
            ("Password = \"hunter two\" end", "Password = \"***\" end"),
            (r#"{"password":"abc","user":"x"}"#, r#"{"password":"***","user":"x"}"#),
            ("token=abc123def, next=1", "token=***, next=1"),
            ("api_key=XYZ&other=1", "api_key=***&other=1"),
            ("secretKey: S3CR3T", "secretKey: ***"),
            ("key=abcd", "key=***"),
            ("Authorization: Bearer abc.def.ghi", "Authorization: ***"),
            ("authorization=Basic Zm9vOmJhcg==", "authorization=***"),
            ("Cookie: a=1; b=2", "Cookie: ***"),
            ("sent header bearer abc123 done", "sent header bearer *** done"),
            ("permanent-password=Y1", "permanent-password=***"),
        ];
        for (input, want) in cases {
            assert_eq!(sanitize_line(input), want, "{input}");
        }
    }

    // #122 (S12, K68): lines as RustDesk writes them (fs.rs `new write {}`, io_loop.rs `New job`,
    // ui_session_interface.rs `handle_peer_info :{:?}`).
    #[test]
    fn file_names_and_peer_names_do_not_leave() {
        let cases = [
            (
                r"[src\fs.rs:624] new write File: C:\Users\halil\Downloads\Teklif Mart.pdf",
                r"[src\fs.rs:624] new write File: <yol>/<dosya>.pdf",
            ),
            (
                "new read File: /Users/ayse/Desktop/plan",
                "new read File: <yol>/<dosya>",
            ),
            (
                r"New job 6160385, read C:\Users\halil\Desktop\x.png to remote sense:incoming/x.png, 1 files",
                "New job 6160385, <yol gizli>",
            ),
            (
                "New job 6225921, write to /Users/a/Downloads/r.pdf from remote sense:offer/6225921/r.pdf",
                "New job 6225921, <yol gizli>",
            ),
            (
                r#"handle_peer_info :PeerInfo { username: "ayse", hostname: "MUZE-PC", platform: "Windows" }"#,
                r#"handle_peer_info :PeerInfo { username: "<gizli>", hostname: "<gizli>", platform: "Windows" }"#,
            ),
        ];
        for (input, want) in cases {
            assert_eq!(sanitize_line(input), want, "{input}");
        }
        assert_eq!(sanitize_line("sense chat file to the incoming folder"), "sense chat file to the incoming folder");
    }

    #[test]
    fn permission_options_and_plain_words_stay() {
        for line in [
            "enable-keyboard=Y",
            "enable-file-transfer: N",
            "access-mode = full",
            "keyboard layout changed",
            "wrong password", // a word, no value
            "connected to 192.168.1.20:21116 in 12 ms",
            "time 12:30:45 role=host version=4",
            "update state=failed error=download_failed",
            "peer id 123456789 uuid 0b2c4d6e-1111-4222-8333-444455556666",
        ] {
            assert_eq!(sanitize_line(line), line, "{line}");
        }
    }

    #[test]
    fn secret_names() {
        for name in [
            "password", "Password", "api_key", "apiKey", "secret_key", "token", "access-token",
            "key", "private-key", "Authorization", "cookie", "otp", "sig", "salt", "client_secret",
            // K39: whole words like the UI record.
            "pin", "PIN", "2fa", "2fa_code", "otp_pin", "user-pin", "otp-code",
        ] {
            assert!(is_secret_name(name), "{name}");
        }
        for name in [
            "keyboard", "enable-keyboard", "monkeyish", "version", "role", "error",
            // K39: only the whole word; these just contain the letters.
            "pinned", "spinner", "mapping", "typing", "pinch",
        ] {
            assert!(!is_secret_name(name), "{name}");
        }
    }

    #[test]
    fn emails_are_masked() {
        assert_eq!(
            sanitize_line("login ayse.yilmaz+x@sensedepartment.com ok"),
            "login ***@*** ok"
        );
        assert_eq!(sanitize_line("a@b.cc and c_d@e-f.org."), "***@*** and ***@***.");
        // Not an address: no domain dot, no letters after it, or only an "@".
        for line in ["user@localhost", "@handle", "a@b.1", "mail me @ noon", "x@.com"] {
            assert_eq!(sanitize_line(line), line, "{line}");
        }
    }

    #[test]
    fn long_secret_looking_values_are_masked() {
        let key = "A".repeat(43);
        assert_eq!(sanitize_line(&format!("pk {key} done")), "pk [uzun-deger] done");
        let hex64 = "0123456789abcdef".repeat(4);
        assert_eq!(sanitize_line(&hex64), "[uzun-deger]");
        // 39 characters stay.
        let short = "B".repeat(39);
        assert_eq!(sanitize_line(&short), short);
    }

    #[test]
    fn user_names_in_paths_are_masked() {
        assert_eq!(
            sanitize_line(r"opened C:\Users\Ayse Y\AppData\Roaming\SenseRemote\log"),
            r"opened C:\Users\<kullanici> Y\AppData\Roaming\SenseRemote\log"
        );
        assert_eq!(
            sanitize_line(r"C:\Users\ayse\AppData\x and /Users/mehmet/Library/Logs and /home/ece/.config"),
            r"C:\Users\<kullanici>\AppData\x and /Users/<kullanici>/Library/Logs and /home/<kullanici>/.config"
        );
        assert_eq!(sanitize_line(r"C:\Users\Public\x"), r"C:\Users\Public\x");
    }

    #[test]
    fn control_characters_go_but_tabs_and_newlines_stay() {
        assert_eq!(sanitize("a\u{0}b\tc\r\nd\n"), "a b\tc\nd\n");
    }

    #[test]
    fn nothing_secret_survives_a_realistic_block() {
        let text = "\
[2026-11-24 10:00:00] login ok user=ayse@sensedepartment.com password=hunter2
POST /api/heartbeat Authorization: Bearer eyJhbGciOiJFZERTQSJ9.payload.signature
device key: pk=zZ0aQ9ZXq1l2m3n4o5p6q7r8s9t0u1v2w3x4y5z6A7B8
config option permanent-password=Abc12345 and api-key=1234
connected peer 123456789
";
        let out = sanitize(text);
        for secret in ["hunter2", "ayse@", "eyJhbGci", "zZ0aQ9", "Abc12345", "1234\n", "payload"] {
            assert!(!out.contains(secret), "{secret} in {out}");
        }
        assert!(out.contains("connected peer 123456789"));
        assert!(out.contains("POST /api/heartbeat"));
    }

    // ---- sizes ----

    #[test]
    fn tail_starts_at_a_line_and_fits() {
        let text = "line one\nline two\nline three\n";
        assert_eq!(tail_text(text.as_bytes(), 1000), text);
        let tail = tail_text(text.as_bytes(), 20);
        assert_eq!(tail, "line three\n");
        // No newline in the window: the window itself.
        assert_eq!(tail_text(b"abcdefghij", 4), "ghij");
        // A cut inside a multi-byte character leaves no broken character.
        let tail = tail_text("ş\nçç".as_bytes(), 3);
        assert!(!tail.contains('\u{FFFD}'));
    }

    #[test]
    fn fit_bytes_keeps_the_end_on_a_line_start() {
        let text = "aaaa\nbbbb\ncccc\n";
        assert_eq!(fit_bytes(text, 100), text);
        assert_eq!(fit_bytes(text, 10), "cccc\n");
        assert!(fit_bytes(&"ş".repeat(100), 51).len() <= 51);
        assert!(fit_bytes(&"x".repeat(1000), 10).len() <= 10);
    }

    #[test]
    fn budgets_follow_the_contract() {
        assert_eq!(per_file_budget(0), MAX_FILE_BYTES);
        assert_eq!(per_file_budget(1), MAX_FILE_BYTES);
        assert_eq!(per_file_budget(2), MAX_FILE_BYTES);
        assert_eq!(per_file_budget(4), MAX_TOTAL_BYTES / 4);
        assert_eq!(per_file_budget(8), MAX_TOTAL_BYTES / 8);
        for count in 1..=MAX_FILES {
            assert!(per_file_budget(count) * count <= MAX_TOTAL_BYTES);
        }
    }

    #[test]
    fn file_and_peer_names() {
        assert!(is_file_name("server-sunucu.log"));
        assert!(is_file_name("ui-kullanici2.log"));
        let long = "a".repeat(65);
        for bad in ["", "../x", "a b", "ş.log", long.as_str()] {
            assert!(!is_file_name(bad), "{bad}");
        }
        assert_eq!(clean_peer(" 123456789 "), Some("123456789".to_owned()));
        assert_eq!(clean_peer("a-b_c.d"), Some("a-b_c.d".to_owned()));
        let long = "1".repeat(65);
        for bad in ["", "   ", "a b", "x\ny", "../x", long.as_str()] {
            assert_eq!(clean_peer(bad), None, "{bad}");
        }
    }

    // ---- rate limit ----

    #[test]
    fn three_automatic_sends_an_hour() {
        let now = 1_795_000_000;
        let mut sent = Vec::new();
        for n in 0..AUTO_PER_HOUR as i64 {
            assert!(auto_allowed(&sent, now + n));
            sent = record_send(&sent, now + n);
        }
        assert!(!auto_allowed(&sent, now + 10));
        assert!(!auto_allowed(&sent, now + WINDOW_S - 1));
        // The first one leaves the window: one slot is free again.
        assert!(auto_allowed(&sent, now + WINDOW_S));
        let after = record_send(&sent, now + WINDOW_S);
        assert_eq!(after.len(), AUTO_PER_HOUR);
        assert!(!after.contains(&now));
    }

    #[test]
    fn stored_times_round_trip_and_junk_is_dropped() {
        let list = vec![1_795_000_000, 1_795_000_100];
        assert_eq!(parse_sent(&join_sent(&list)), list);
        assert_eq!(parse_sent("x, ,0,-5,1795000000"), vec![1_795_000_000]);
        assert!(parse_sent("").is_empty());
        // A time far ahead (clock changed) does not block for ever.
        let now = 1_795_000_000;
        assert!(auto_allowed(&[now + 10 * WINDOW_S; 5], now));
    }

    // ---- request body ----

    fn peer(id: &str) -> Meta {
        Meta {
            peer: Some(id.to_owned()),
            ..Meta::default()
        }
    }

    fn files() -> Vec<LogFile> {
        vec![
            LogFile { name: "server-sunucu.log".to_owned(), text: "line \"1\"\nş\n".to_owned() },
            LogFile { name: "cm-kullanici1.log".to_owned(), text: String::new() },
        ]
    }

    #[test]
    fn signed_bytes_are_the_documented_object() {
        let bytes = signed_bytes("123456789", "dXVpZA", 1_795_000_000, "conn_failed", &peer("987654321"), &files());
        let text = String::from_utf8(bytes).unwrap();
        let rest = text.strip_prefix("sense-remote/client-log/v1\n").unwrap();
        let object: Value = serde_json::from_str(rest).unwrap();
        assert_eq!(object["id"], "123456789");
        assert_eq!(object["reason"], "conn_failed");
        assert_eq!(object["conn_peer_id"], "987654321");
        assert_eq!(object["files"][0]["name"], "server-sunucu.log");
        assert_eq!(object["files"][0]["sha256"], sha256_hex("line \"1\"\nş\n"));
        // Keys sorted, no spaces (JCS), and the text itself is not in the signed bytes.
        assert!(rest.starts_with("{\"app_version\":null,\"conn_peer_id\":"));
        assert!(!rest.contains("line"));
        // No peer: null.
        let none = signed_bytes("1", "u", 1, "manual", &Meta::default(), &[]);
        let none = String::from_utf8(none).unwrap();
        assert!(none.contains("\"conn_peer_id\":null"));
        assert!(none.contains("\"files\":[]"));
    }

    #[test]
    fn sha256_is_the_known_digest() {
        assert_eq!(
            sha256_hex(""),
            "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
        );
        assert_eq!(
            sha256_hex("abc"),
            "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        );
    }

    #[test]
    fn signed_body_verifies_with_the_device_key() {
        sodiumoxide::init().unwrap();
        let (pk, sk) = sign::gen_keypair();
        let body = signed_body("123456789", "dXVpZA", 1_795_000_000, "conn_no_video", &peer("987654321"), &files(), &sk.0)
            .unwrap();
        let keys: Vec<&String> = body.as_object().unwrap().keys().collect();
        assert_eq!(keys.len(), 7);
        for key in ["id", "uuid", "ts", "reason", "conn_peer_id", "files", "sig"] {
            assert!(body.get(key).is_some(), "{key}");
        }
        assert_eq!(body["files"][0]["text"], "line \"1\"\nş\n");
        assert_eq!(body["files"][0].as_object().unwrap().len(), 2);
        let sig = body["sig"].as_str().unwrap();
        assert_eq!(sig.len(), 86);
        let pk = URL_SAFE_NO_PAD.encode(pk.0);
        let good = signed_bytes("123456789", "dXVpZA", 1_795_000_000, "conn_no_video", &peer("987654321"), &files());
        assert!(verify(&pk, &good, sig));
        // Another text, reason, peer or time: the signature no longer holds.
        let mut changed = files();
        changed[0].text.push('x');
        for other in [
            signed_bytes("123456789", "dXVpZA", 1_795_000_000, "conn_no_video", &peer("987654321"), &changed),
            signed_bytes("123456789", "dXVpZA", 1_795_000_000, "conn_failed", &peer("987654321"), &files()),
            signed_bytes("123456789", "dXVpZA", 1_795_000_000, "conn_no_video", &Meta::default(), &files()),
            signed_bytes("123456789", "dXVpZA", 1_795_000_001, "conn_no_video", &peer("987654321"), &files()),
        ] {
            assert!(!verify(&pk, &other, sig));
        }
        // No peer: the field is left out (the panel's schema is strict about unknown names only).
        let body = signed_body("1", "u", 1, "manual", &Meta::default(), &[], &sk.0).unwrap();
        assert!(body.get("conn_peer_id").is_none());
        // No key, no body.
        assert_eq!(signed_body("1", "u", 1, "manual", &Meta::default(), &[], &[]), None);
        assert_eq!(signed_body("1", "u", 1, "manual", &Meta::default(), &[], &[0u8; 32]), None);
    }

    // ---- gates ----

    #[test]
    fn panel_capability() {
        assert!(panel_takes_logs(Some(&["health_v2".to_owned(), "logs_v1".to_owned()])));
        assert!(!panel_takes_logs(Some(&["health_v2".to_owned()])));
        assert!(!panel_takes_logs(Some(&[])));
        assert!(!panel_takes_logs(None));
    }

    #[test]
    fn ipc_takes_only_the_three_connection_reasons() {
        assert_eq!(Reason::from_ipc("session"), Some(Reason::Session));
        assert_eq!(Reason::from_ipc("conn_no_video"), Some(Reason::ConnNoVideo));
        assert_eq!(Reason::from_ipc("conn_failed"), Some(Reason::ConnFailed));
        for other in ["manual", "update_failed", "crash", "", "CONN_FAILED"] {
            assert_eq!(Reason::from_ipc(other), None, "{other}");
        }
        assert_eq!(Reason::Session.as_str(), "session");
        assert_eq!(Reason::ConnNoVideo.as_str(), "conn_no_video");
        assert_eq!(Reason::UpdateFailed.as_str(), "update_failed");
    }

    #[test]
    fn ipc_messages_round_trip_and_carry_no_path() {
        for message in [
            SenseLogIpc::ControllerStart {
                sid: "1795000000-0".to_owned(),
                peer: "987654321".to_owned(),
            },
            SenseLogIpc::ControllerEnd {
                sid: "1795000000-0".to_owned(),
                peer: "987654321".to_owned(),
                reason: "session".to_owned(),
            },
        ] {
            let json = serde_json::to_string(&message).unwrap();
            assert_eq!(serde_json::from_str::<SenseLogIpc>(&json).unwrap(), message);
            assert!(!json.contains('\\') && !json.contains('/'));
        }
    }

    // Sense Remote (O10): a Controller record whose window stopped saying it is alive closes in
    // minutes, not after 24 hours of chunks.
    #[test]
    fn a_dead_window_closes_its_record_in_minutes() {
        let start = 1_000_000;
        // The window said it is alive a minute ago: kept.
        assert_eq!(session_expiry(Some(start + 60), start, start + 120), Expiry::Keep);
        // Three minutes without a word: gone, long before the 24-hour limit.
        assert_eq!(
            session_expiry(Some(start), start, start + CONTROLLER_ALIVE_TIMEOUT_S),
            Expiry::UiGone
        );
        // Three chunks (15 min) of a dead session would have gone before; now none after 3 min.
        assert!(CONTROLLER_ALIVE_TIMEOUT_S < PERIODIC_S);
        // A window that never sent the word (older one) keeps the 24-hour rule.
        assert_eq!(session_expiry(None, start, start + MAX_SESSION_S - 1), Expiry::Keep);
        assert_eq!(session_expiry(None, start, start + MAX_SESSION_S), Expiry::Limit);
        // An alive window outlives 24 hours (a long museum session).
        assert_eq!(
            session_expiry(Some(start + MAX_SESSION_S + 10), start, start + MAX_SESSION_S + 20),
            Expiry::Keep
        );
    }

    #[test]
    fn alive_word_goes_soon_and_then_every_minute() {
        let ticks: Vec<u32> = (0..200).filter(|n| alive_tick(*n)).collect();
        assert_eq!(ticks, vec![5, 65, 125, 185]);
        assert!((CONTROLLER_ALIVE_EVERY as i64) * 2 < CONTROLLER_ALIVE_TIMEOUT_S);
    }

    // Sense Remote (O11): a service stopped for an update or a role change is not a crash.
    #[test]
    fn update_or_role_change_is_not_a_crash() {
        assert!(!run_changed("", "11|incoming"), "first run: no claim");
        assert!(!run_changed("11|incoming", "11|incoming"), "same run stamp: a real crash");
        assert!(run_changed("10|incoming", "11|incoming"), "update");
        assert!(run_changed("11|incoming", "11|both"), "role change");
    }

    // Sense Remote (Sürüm 22, D5): one short record after the installation and after an update.
    #[test]
    fn a_first_run_and_a_new_version_leave_one_record() {
        assert_eq!(health_reason("", "22|incoming"), Some("ilk_kayit"));
        assert_eq!(health_reason("21|incoming", "22|incoming"), Some("surum_degisti"));
        assert_eq!(health_reason("22|incoming", "22|incoming"), None, "a plain restart");
        assert_eq!(health_reason("22|incoming", "22|both"), None, "a role change");
        assert!(super::super::diag::line::is_kind("saglik"));
    }

    // Sense Remote (O14): failed rounds in a row do not use up the hour.
    #[test]
    fn failed_rounds_in_a_row_join_one_record() {
        assert!(!failed_round_joins(None, 1000));
        assert!(failed_round_joins(Some(1000), 1000 + FAILED_MERGE_S - 1));
        assert!(!failed_round_joins(Some(1000), 1000 + FAILED_MERGE_S));
        assert!(FAILED_PER_HOUR < SESSION_PER_HOUR);
        assert_ne!(OPTION_FAILED, OPTION_SESSIONS, "own budget");
    }

    #[test]
    fn alive_message_round_trips() {
        let message = SenseLogIpc::ControllerAlive {
            sid: "1795000000-0".to_owned(),
            peer: "987654321".to_owned(),
        };
        let json = serde_json::to_string(&message).unwrap();
        assert_eq!(serde_json::from_str::<SenseLogIpc>(&json).unwrap(), message);
        assert!(!json.contains('\\') && !json.contains('/'));
    }

    #[test]
    fn session_keys_do_not_collide() {
        assert_eq!(host_key(7), "h7");
        assert_eq!(controller_key("1795-0"), "c1795-0");
        assert_ne!(host_key(1), controller_key("1"));
    }

    #[test]
    fn platform_names_are_release_platforms() {
        let name = platform_name();
        assert!(["windows-x64", "macos-arm64", "linux"].contains(&name));
        assert!(name.len() <= 32);
    }

    #[test]
    fn dart_lines_are_limited_per_second() {
        let now = 1_795_000_000;
        let mut taken = 0;
        for _ in 0..DART_LINES_PER_S + 50 {
            if dart_line_allowed(now) {
                taken += 1;
            }
        }
        assert_eq!(taken, DART_LINES_PER_S);
        // The next second starts over.
        assert!(dart_line_allowed(now + 1));
    }

    #[test]
    fn session_request_carries_all_fields_and_the_signature_covers_them() {
        sodiumoxide::init().unwrap();
        let (pk, sk) = sign::gen_keypair();
        let meta = Meta {
            peer: Some("987654321".to_owned()),
            session_id: Some("h12".to_owned()),
            started: Some(1_795_000_000),
            ended: Some(1_795_000_090),
            app_version: Some(6),
            platform: Some("windows-x64".to_owned()),
            role: Some("host".to_owned()),
        };
        let body = signed_body("1", "u", 1_795_000_100, "session", &meta, &files(), &sk.0).unwrap();
        for (key, want) in [
            ("session_id", json!("h12")),
            ("started_at", json!(1_795_000_000)),
            ("ended_at", json!(1_795_000_090)),
            ("app_version", json!(6)),
            ("platform", json!("windows-x64")),
            ("role", json!("host")),
            ("conn_peer_id", json!("987654321")),
            ("reason", json!("session")),
        ] {
            assert_eq!(body[key], want, "{key}");
        }
        let sig = body["sig"].as_str().unwrap();
        let pk = URL_SAFE_NO_PAD.encode(pk.0);
        let good = signed_bytes("1", "u", 1_795_000_100, "session", &meta, &files());
        assert!(verify(&pk, &good, sig));
        // Every one of the fields is covered.
        let mut other = meta.clone();
        other.role = Some("controller".to_owned());
        assert!(!verify(&pk, &signed_bytes("1", "u", 1_795_000_100, "session", &other, &files()), sig));
        let mut other = meta.clone();
        other.ended = Some(1_795_000_091);
        assert!(!verify(&pk, &signed_bytes("1", "u", 1_795_000_100, "session", &other, &files()), sig));
        let mut other = meta;
        other.session_id = None;
        assert!(!verify(&pk, &signed_bytes("1", "u", 1_795_000_100, "session", &other, &files()), sig));
    }

    // ---- reading ----

    fn temp_dir(name: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!(
            "sense-log-upload-{name}-{}-{}",
            std::process::id(),
            now_s()
        ));
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(&dir).unwrap();
        dir
    }

    // Sürüm 11 (W11): a hard link in a log folder is not read.
    #[test]
    fn hard_linked_log_file_is_not_read() {
        assert!(is_single_plain_file(1, false));
        assert!(!is_single_plain_file(2, false));
        assert!(!is_single_plain_file(1, true));
        assert!(!is_single_plain_file(0, false));
        let dir = temp_dir("hardlink");
        let secret = dir.join("secret.txt");
        fs::write(&secret, "only SYSTEM may read this\n").unwrap();
        let logs = dir.join("log");
        fs::create_dir_all(&logs).unwrap();
        fs::hard_link(&secret, logs.join("server_rCURRENT.log")).unwrap();
        assert_eq!(read_recent(&logs, 1000, SystemTime::now(), None, None), None);
        // A plain log next to it is read as before.
        fs::write(logs.join("server_rOTHER.log"), "plain\n").unwrap();
        assert_eq!(read_recent(&logs, 1000, SystemTime::now(), None, None).as_deref(), Some("plain\n"));
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn read_recent_takes_the_newest_tail_and_skips_other_files() {
        let dir = temp_dir("recent");
        fs::write(dir.join("server_rCURRENT.log"), "one\ntwo\nthree\n").unwrap();
        fs::write(dir.join("notes.txt"), "not a log").unwrap();
        let text = read_recent(&dir, 1000, SystemTime::now(), None, None).unwrap();
        assert_eq!(text, "one\ntwo\nthree\n");
        // Budget smaller than the file: the end, whole lines only.
        let text = read_recent(&dir, 12, SystemTime::now(), None, None).unwrap();
        assert_eq!(text, "two\nthree\n");
        // Nothing recent: files older than the window are not about this problem.
        let far = SystemTime::now() + Duration::from_secs(RECENT_S + 3600);
        assert_eq!(read_recent(&dir, 1000, far, None, None), None);
        // A directory that does not exist, or is empty.
        assert_eq!(read_recent(&dir.join("none"), 1000, SystemTime::now(), None, None), None);
        let empty = temp_dir("empty");
        assert_eq!(read_recent(&empty, 1000, SystemTime::now(), None, None), None);
        let _ = fs::remove_dir_all(&dir);
        let _ = fs::remove_dir_all(&empty);
    }

    #[test]
    fn read_recent_joins_two_files_oldest_first() {
        let dir = temp_dir("two");
        fs::write(dir.join("a_r2026-11-23.log"), "old1\nold2\n").unwrap();
        // Make the second one newer.
        std::thread::sleep(Duration::from_millis(1100));
        fs::write(dir.join("a_rCURRENT.log"), "new1\n").unwrap();
        let text = read_recent(&dir, 1000, SystemTime::now(), None, None).unwrap();
        assert_eq!(text, "old1\nold2\n\nnew1\n");
        let _ = fs::remove_dir_all(&dir);
    }

    #[cfg(unix)]
    #[test]
    fn links_are_not_followed() {
        let dir = temp_dir("link");
        let secret = temp_dir("secret");
        fs::write(secret.join("passwd.log"), "root:x:0:0\n").unwrap();
        std::os::unix::fs::symlink(secret.join("passwd.log"), dir.join("evil.log")).unwrap();
        assert_eq!(read_recent(&dir, 1000, SystemTime::now(), None, None), None);
        let linked_dir = temp_dir("linkdir").join("server");
        std::os::unix::fs::symlink(&secret, &linked_dir).unwrap();
        assert_eq!(read_recent(&linked_dir, 1000, SystemTime::now(), None, None), None);
        let _ = fs::remove_dir_all(&dir);
        let _ = fs::remove_dir_all(&secret);
    }

    #[test]
    fn every_failed_update_attempt_is_sent_once() {
        let attempt = |n| Some((Some("o1".to_owned()), Some(21), Some(n)));
        let mut last = None;
        assert!(new_failure(&mut last, attempt(1)));
        assert!(!new_failure(&mut last, attempt(1)), "the next heartbeat tells the same one");
        assert!(new_failure(&mut last, attempt(2)), "no good heartbeat in between is needed");
        assert!(!new_failure(&mut last, None));
        assert!(new_failure(&mut last, attempt(2)));
    }

    #[test]
    fn a_record_sent_later_ends_where_it_ended() {
        let dir = temp_dir("until");
        let log = dir.join("server_rCURRENT.log");
        fs::write(&log, "before\nduring\n").unwrap();
        let since = Offsets::from([(log.clone(), 7)]);
        let until = Offsets::from([(log.clone(), 14)]);
        let mut file = fs::OpenOptions::new().append(true).open(&log).unwrap();
        std::io::Write::write_all(&mut file, b"after\n").unwrap();
        fs::write(dir.join("server_r2026-12-22.log"), "later file\n").unwrap();
        let text = read_recent(&dir, 1000, SystemTime::now(), Some(&since), Some(&until));
        assert_eq!(text.as_deref(), Some("during\n"));
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn a_session_reads_only_what_came_after_its_start() {
        let dir = temp_dir("since");
        let old = dir.join("server_rCURRENT.log");
        fs::write(&old, "before 1\nbefore 2\n").unwrap();
        let mut offsets = Offsets::new();
        for (path, len) in recent_log_files(&dir, SystemTime::now()) {
            offsets.insert(path, len);
        }
        assert_eq!(offsets.get(&old), Some(&18));
        // Nothing written yet: nothing to read.
        assert_eq!(read_recent(&dir, 1000, SystemTime::now(), Some(&offsets), None), None);
        // Appended during the session, and a file that did not exist at the start.
        let mut file = fs::OpenOptions::new().append(true).open(&old).unwrap();
        std::io::Write::write_all(&mut file, b"during 1\nduring 2\n").unwrap();
        fs::write(dir.join("server_r2026-11-24.log"), "rotated 1\n").unwrap();
        let text = read_recent(&dir, 1000, SystemTime::now(), Some(&offsets), None).unwrap();
        assert!(text.contains("during 1\nduring 2\n"), "{text}");
        assert!(text.contains("rotated 1"), "{text}");
        assert!(!text.contains("before"), "{text}");
        // A file now shorter than at the start (replaced): read from its start.
        let mut stale = Offsets::new();
        stale.insert(old.clone(), 10_000);
        let text = read_recent(&dir, 1000, SystemTime::now(), Some(&stale), None).unwrap();
        assert!(text.contains("before 1"), "{text}");
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn sanitize_masks_array_debug_and_json_secrets() {
        for (line, secret) in [
            ("password: [1, 2, 3]", "1, 2"),
            ("{\"token\":[\"abc\",\"def\"]}", "abc"),
            ("key=Some(\"sEcReT value\")", "sEcReT"),
            ("secret: {\"a\":\"zzz\", \"b\": 7}", "zzz"),
            ("Authorization: Bearer abcXYZ123", "abcXYZ"),
            ("x Bearer Some(\"tok en\") y", "tok"),
            ("passwd=(1, 2)", "1, 2"),
        ] {
            let out = sanitize_line(line);
            assert!(out.contains("***") && !out.contains(secret), "{line} -> {out}");
        }
        assert!(!sanitize_line("x Bearer Some(\"tok en\") y").contains("en\""));
        assert_eq!(sanitize_line("password: [1, 2, 3] ok"), "password: *** ok");
        assert_eq!(sanitize_line("key=Some(\"a b\") ok"), "key=*** ok");
        assert_eq!(sanitize_line("{\"token\":[\"a\",\"b\"],\"n\":1}"), "{\"token\":***,\"n\":1}");
    }

    #[test]
    fn safe_dir_rejects_links_in_any_component() {
        let root = temp_dir("safe_root");
        let real = root.join("a").join("b");
        fs::create_dir_all(&real).unwrap();
        assert!(is_safe_dir_under(&root, &real));
        assert!(!is_safe_dir_under(&root, &root.join("missing")));
        assert!(!is_safe_dir_under(&root, &temp_dir("safe_other")));
        // A link in the middle of the path.
        let target = temp_dir("safe_target");
        fs::create_dir_all(target.join("b")).unwrap();
        let link = root.join("l");
        #[cfg(unix)]
        let made = std::os::unix::fs::symlink(&target, &link).is_ok();
        #[cfg(windows)]
        let made = std::process::Command::new("cmd")
            .args(["/C", "mklink", "/J"])
            .arg(&link)
            .arg(&target)
            .output()
            .map(|o| o.status.success())
            .unwrap_or(false);
        #[cfg(not(any(unix, windows)))]
        let made = false;
        if made {
            assert!(!is_safe_dir_under(&root, &link.join("b")));
            assert!(!is_safe_dir_under(&root, &link));
            assert!(!is_plain_dir(&link));
        }
    }

    // --- Sense Remote (#103): chunks, crash records, events in the request ---

    #[test]
    fn new_reasons_follow_the_contract_and_the_ui_cannot_name_them() {
        assert_eq!(Reason::Periodic.as_str(), "periodic");
        assert_eq!(Reason::Crash.as_str(), "crash");
        assert_eq!(Reason::from_ipc("periodic"), None);
        assert_eq!(Reason::from_ipc("crash"), None);
    }

    #[test]
    fn events_take_their_share_and_raw_logs_the_rest() {
        assert_eq!(raw_budget(4, 0), per_file_budget(4));
        assert_eq!(raw_budget(1, 0), MAX_FILE_BYTES);
        assert_eq!(raw_budget(7, MAX_FILE_BYTES), (MAX_TOTAL_BYTES - MAX_FILE_BYTES) / 7);
        assert_eq!(raw_budget(3, MAX_TOTAL_BYTES + 5), 0);
        for count in 1..=MAX_FILES - 1 {
            assert!(raw_budget(count, EVENTS_BUDGET) * count + EVENTS_BUDGET <= MAX_TOTAL_BYTES);
        }
        assert!(is_file_name(crate::sense::diag::read::UPLOAD_NAME));
    }

    #[test]
    fn chunks_are_due_every_five_minutes_one_at_a_time() {
        let sessions = vec![
            ("h1".to_owned(), 1000, false),
            ("c2".to_owned(), 1000 + PERIODIC_S, false),
            ("c3".to_owned(), 900, true),
            ("h4".to_owned(), 700, false),
        ];
        assert_eq!(chunks_due(&sessions, 1000 + PERIODIC_S - 1), vec!["h4".to_owned()]);
        assert_eq!(chunks_due(&sessions, 1000 + PERIODIC_S), vec!["h4".to_owned(), "h1".to_owned()]);
        assert!(chunks_due(&[], 10).is_empty());
        // Twelve chunks an hour per connection.
        assert_eq!(3600 / PERIODIC_S, 12);
        assert!(PERIODIC_PER_HOUR >= 12);
    }

    #[test]
    fn host_session_ids_differ_across_runs_and_fit_the_contract() {
        let a = host_sid(1, 1_764_150_000);
        let b = host_sid(1, 1_764_160_000);
        assert_ne!(a, b);
        for sid in [a, b, host_sid(-3, 0), controller_key("1764150000-12")] {
            assert!(crate::sense::diag::line::is_session(&sid), "{sid}");
        }
    }

    #[test]
    fn open_session_offsets_round_trip() {
        let mut offsets = Offsets::new();
        offsets.insert(PathBuf::from("log").join("server").join("a.log"), 42);
        offsets.insert(PathBuf::from("b.log"), 7);
        assert_eq!(offsets_from_strings(offsets_to_strings(&offsets)), offsets);
    }

    #[test]
    fn a_request_with_events_is_signed_over_them() {
        let events = format!(
            "{}\n",
            crate::sense::diag::line::build_line(5, "conn", "rtt", "client", Some("c1-0"), &json!({"ms": 180})).unwrap()
        );
        let files = vec![LogFile {
            name: crate::sense::diag::read::UPLOAD_NAME.to_owned(),
            text: events,
        }];
        let meta = Meta {
            session_id: Some("c1-0".to_owned()),
            ..Meta::default()
        };
        let a = signed_bytes("1", "u", 9, Reason::Periodic.as_str(), &meta, &files);
        let text = String::from_utf8(a).unwrap();
        assert!(text.contains("\"reason\":\"periodic\""), "{text}");
        assert!(text.contains("\"name\":\"sense-events.jsonl\""), "{text}");
    }
}
