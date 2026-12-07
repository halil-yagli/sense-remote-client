// Sense Remote (Sürüm 14, UY14 #179; 2026-12-07 panel kesintisi dersi): when the panel answers
// with a page (HTML) or a server error instead of JSON, the sign-in failure is told as one error
// type, `panel_unreachable`, never as the parser's or the transport's own words. The app shows
// its Turkish sentence for it (`flutter/lib/sense/data/panel_error.dart`). A short readable
// message the panel itself sent (e.g. "Hesap kapalı") is kept.

/// The error type of a panel that did not answer with JSON (same word as the Dart side).
pub const PANEL_UNREACHABLE: &str = "panel_unreachable";

/// Longer than this, a message is not the panel's own short sentence.
const READABLE_MAX: usize = 120;

/// Pieces of parser / transport / server-error text (lower case). Kept in step with
/// `_technical` in `panel_error.dart`.
const TECHNICAL: &[&str] = &[
    "expected value",
    " column ",
    "<html",
    "<!doctype",
    "<head",
    "<body",
    "unexpected end",
    "unexpected token",
    "unexpected character",
    "invalid json",
    "invalid utf",
    "error decoding",
    "eof while",
    "trailing characters",
    "trailing comma",
    "deserializ",
    "bad gateway",
    "service unavailable",
    "gateway time",
    "internal server error",
    "connection refused",
    "connection reset",
    "connection closed",
    "connection error",
    "dns error",
    "tcp connect",
    "certificate",
    "os error",
    "timed out",
    "error sending request",
    "hyper",
    "reqwest",
    "socket",
];

/// Pure: whether `text` reads like a parser / transport / server-error message.
pub fn looks_unreachable(text: &str) -> bool {
    let t = text.to_lowercase();
    TECHNICAL.iter().any(|p| t.contains(p)) || has_http_5xx(&t)
}

/// "http 502", "http/1.1 503", "status 500" and the like.
fn has_http_5xx(t: &str) -> bool {
    let bytes = t.as_bytes();
    for (i, _) in t.match_indices("http").chain(t.match_indices("status")) {
        // look at the next few characters for a 5xx number
        let tail = &bytes[i..bytes.len().min(i + 16)];
        let s = String::from_utf8_lossy(tail);
        let digits: Vec<&str> = s
            .split(|c: char| !c.is_ascii_digit())
            .filter(|d| d.len() == 3)
            .collect();
        if digits.iter().any(|d| d.starts_with('5')) {
            return true;
        }
    }
    false
}

/// Pure: the `failed_msg` of a sign-in failure. `timeout` and short readable panel messages stay;
/// technical or long text becomes [`PANEL_UNREACHABLE`].
pub fn failed_msg(text: &str) -> String {
    let t = text.trim();
    if t == "timeout" || t == PANEL_UNREACHABLE {
        return t.to_owned();
    }
    if t.is_empty() || looks_unreachable(t) || t.chars().count() > READABLE_MAX {
        return PANEL_UNREACHABLE.to_owned();
    }
    t.to_owned()
}

/// PR #182 D-5: failed answers in a row while waiting for the sign-in approval before the wait
/// ends as `panel_unreachable` (instead of running into `timeout`).
pub const POLL_FAILURE_LIMIT: u32 = 5;

/// Counts failed answers in a row of the approval wait; a good answer resets it.
#[derive(Debug, Default)]
pub struct PollFailures(u32);

impl PollFailures {
    /// `true` when the wait should end as `panel_unreachable`.
    pub fn note(&mut self, failed: bool) -> bool {
        self.0 = if failed { self.0.saturating_add(1) } else { 0 };
        self.0 >= POLL_FAILURE_LIMIT
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn approval_wait_ends_after_failures_in_a_row() {
        let mut f = PollFailures::default();
        for _ in 0..POLL_FAILURE_LIMIT - 1 {
            assert!(!f.note(true));
        }
        assert!(!f.note(false), "a good answer resets");
        for _ in 0..POLL_FAILURE_LIMIT - 1 {
            assert!(!f.note(true));
        }
        assert!(f.note(true));
    }

    #[test]
    fn parser_and_server_errors_become_panel_unreachable() {
        let long = "x".repeat(121);
        for text in [
            "expected value at line 1 column 1",
            "<!DOCTYPE html><html><body>503</body></html>",
            "HTTP 502 Bad Gateway",
            "http/1.1 503",
            "Service Unavailable",
            "error sending request for url (https://x/api/oidc/auth): connection refused",
            "operation timed out",
            "tcp connect error: os error 10061",
            "",
            long.as_str(),
        ] {
            assert_eq!(failed_msg(text), PANEL_UNREACHABLE, "{text}");
        }
    }

    #[test]
    fn readable_panel_messages_and_timeout_stay() {
        assert_eq!(failed_msg("Hesap kapalı"), "Hesap kapalı");
        assert_eq!(failed_msg("timeout"), "timeout");
        assert_eq!(failed_msg("panel_unreachable"), PANEL_UNREACHABLE);
        assert_eq!(
            failed_msg("  Bu e-posta alanı kabul edilmiyor "),
            "Bu e-posta alanı kabul edilmiyor"
        );
        assert!(!looks_unreachable("Hesap kapalı"));
        assert!(!looks_unreachable("Status: account disabled"));
        assert!(looks_unreachable("status 500"));
    }
}
