//! Sense Remote (Sürüm 18, "ilk bağlantıda siyah ekran"): how long a connection takes to set up.
//!
//! Panel records (v17, Mac Controller → Windows Host, 2026-12-17) showed the picture was never
//! black: the connection came late or not at all.
//! - Over the internet the stock direct TCP try waits up to 18 s (`CONNECT_TIMEOUT`) or
//!   `punch time × 6` before the relay is even asked. Here it gets at most
//!   [`WAN_DIRECT_CAP_MS`] when a relay is there to fall back on ([`wan_direct_timeout_ms`]); the
//!   relay request keeps its own timeouts (`client.rs` `request_relay`, `create_relay`).
//! - A new round of a session (reconnect) waited on the file clipboard channel the old round
//!   still held (`clipboard::get_rx_cliprdr_client` is per peer id, its receiver is a lock held
//!   for the whole loop). The old round now leaves at its next tick once a newer round started
//!   (`io_loop.rs`), and the new one waits for the lock at most [`CLIP_LOCK_WAIT_MS`].
//! - [`SetupClock`]: one `conn/setup` event per round, from the start to the first frame, with
//!   the path it took.

use serde_json::{json, Value};
use std::time::Instant;

/// Longest direct TCP try toward a computer on the internet when a relay can take over. The
/// direct connections measured in the field were made in about 1 s (2026-12-17).
pub const WAN_DIRECT_CAP_MS: u64 = 4_000;

/// The direct try's timeout over the internet: the stock value, at most [`WAN_DIRECT_CAP_MS`]
/// when there is a relay to fall back on. Without a relay the stock value stays (nothing to
/// fall back on). Same-network peers do not come here (`link_quality::direct_timeout_ms`).
pub fn wan_direct_timeout_ms(stock_ms: u64, relay_available: bool) -> u64 {
    if relay_available {
        stock_ms.min(WAN_DIRECT_CAP_MS)
    } else {
        stock_ms
    }
}

/// Codex İ1: the relay failed after a capped direct try. TCP tries again with what is left of
/// the stock time (`elapsed_ms` since the direct try started), at least 1 s; `None` when the
/// direct try was not capped (it already had its full time).
pub fn direct_retry_ms(stock_ms: u64, tried_ms: u64, elapsed_ms: u64) -> Option<u64> {
    if stock_ms <= tried_ms {
        return None;
    }
    Some(stock_ms.saturating_sub(elapsed_ms).max(1_000))
}

/// How long a new round waits for the file clipboard channel of its peer before it goes on
/// with a channel of its own (file copy and paste is then off for this round only).
pub const CLIP_LOCK_WAIT_MS: u64 = 3_000;

/// The setup of one connection round, from its start to its first frame.
#[derive(Debug, Default)]
pub struct SetupClock {
    start: Option<Instant>,
    transport_ms: Option<u64>,
    login_ms: Option<u64>,
    path: Option<(bool, String)>,
    done: bool,
}

impl SetupClock {
    /// The round started (before `Client::start`).
    pub fn start(&mut self) {
        *self = Self {
            start: Some(Instant::now()),
            ..Default::default()
        };
    }

    fn since(&self) -> Option<u64> {
        self.start.map(|t| t.elapsed().as_millis() as u64)
    }

    /// The transport is up (direct or relay) and secured.
    pub fn transport(&mut self, direct: bool, stream: &str) {
        self.transport_ms = self.since();
        self.path = Some((direct, stream.to_owned()));
    }

    /// The Host's peer info came (login succeeded).
    pub fn login(&mut self) {
        if self.login_ms.is_none() {
            self.login_ms = self.since();
        }
    }

    /// The first frame came: the `conn/setup` fields, once per round.
    pub fn first_frame(&mut self) -> Option<Value> {
        if self.done {
            return None;
        }
        let total = self.since()?;
        self.done = true;
        Some(setup_fields(total, self.transport_ms, self.login_ms, self.path.as_ref()))
    }
}

/// `conn/setup` fields: `ms` start → first video packet received (`olcu: ilk_paket`; not yet
/// decoded or drawn — the picture on screen is `ui/first_image`, Codex İ3), `baglanti_ms`
/// start → transport up, `giris_ms` start → login, `yol` `direct` | `relay`, `akis` the
/// transport (`TCP`, `Relay` …).
pub fn setup_fields(
    total_ms: u64,
    transport_ms: Option<u64>,
    login_ms: Option<u64>,
    path: Option<&(bool, String)>,
) -> Value {
    json!({
        "ms": total_ms,
        "olcu": "ilk_paket",
        "baglanti_ms": transport_ms,
        "giris_ms": login_ms,
        "yol": path.map(|(direct, _)| if *direct { "direct" } else { "relay" }),
        "akis": path.map(|(_, stream)| stream.as_str()),
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_internet_direct_try_is_capped_when_a_relay_can_take_over() {
        // 2026-12-17 12:58: 18 000 ms (stock CONNECT_TIMEOUT), then the relay came at 18.2 s.
        assert_eq!(wan_direct_timeout_ms(18_000, true), WAN_DIRECT_CAP_MS);
        // 13:11:51: punch 3 167 ms × 6.
        assert_eq!(wan_direct_timeout_ms(19_002, true), WAN_DIRECT_CAP_MS);
        // A shorter stock value stays (after a failure: punch × 3 or 6, at least 1 s).
        assert_eq!(wan_direct_timeout_ms(1_000, true), 1_000);
        assert_eq!(wan_direct_timeout_ms(3_999, true), 3_999);
        assert!(WAN_DIRECT_CAP_MS >= 3_000 && WAN_DIRECT_CAP_MS <= 5_000);
    }

    #[test]
    fn without_a_relay_the_stock_direct_timeout_stays() {
        assert_eq!(wan_direct_timeout_ms(18_000, false), 18_000);
        assert_eq!(wan_direct_timeout_ms(1_000, false), 1_000);
    }

    #[test]
    fn a_failed_relay_gives_tcp_the_rest_of_the_stock_time() {
        // Capped at 4 s, the relay failed at 4.5 s: 13.5 s more of the stock 18 s.
        assert_eq!(direct_retry_ms(18_000, 4_000, 4_500), Some(13_500));
        // The relay took longer than the stock time: still one short try.
        assert_eq!(direct_retry_ms(18_000, 4_000, 25_000), Some(1_000));
        // Not capped: the direct try already had its time.
        assert_eq!(direct_retry_ms(4_000, 4_000, 4_500), None);
        assert_eq!(direct_retry_ms(1_000, 1_000, 2_000), None);
    }

    #[test]
    fn the_clipboard_wait_is_short_but_not_zero() {
        assert!(CLIP_LOCK_WAIT_MS > 0 && CLIP_LOCK_WAIT_MS <= 5_000);
    }

    #[test]
    fn setup_is_written_once_per_round_with_its_path() {
        let mut c = SetupClock::default();
        // Not started: nothing to say.
        assert!(c.first_frame().is_none());
        c.start();
        c.transport(false, "Relay");
        c.login();
        let v = c.first_frame().expect("first frame after start");
        assert_eq!(v["yol"], "relay");
        assert_eq!(v["akis"], "Relay");
        assert_eq!(v["olcu"], "ilk_paket");
        assert!(v["ms"].as_u64().is_some());
        assert!(v["baglanti_ms"].as_u64().unwrap() <= v["ms"].as_u64().unwrap());
        assert!(v["giris_ms"].as_u64().unwrap() <= v["ms"].as_u64().unwrap());
        // The next frames of the round write nothing.
        assert!(c.first_frame().is_none());
        // A new round starts over.
        c.start();
        c.transport(true, "TCP");
        let v = c.first_frame().unwrap();
        assert_eq!(v["yol"], "direct");
        assert_eq!(v["giris_ms"], Value::Null);
    }

    #[test]
    fn setup_fields_without_a_path_are_null() {
        let v = setup_fields(5_000, None, None, None);
        assert_eq!(v["ms"], 5_000);
        assert_eq!(v["yol"], Value::Null);
        assert_eq!(v["baglanti_ms"], Value::Null);
    }
}
