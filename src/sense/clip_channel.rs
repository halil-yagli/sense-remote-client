//! Sense Remote (Sürüm 20, Codex K1): the file clipboard channel of one connection round.
//!
//! The channel is registered per peer id (`clipboard::get_rx_cliprdr_client`) and its receiver
//! is a lock a round holds for its whole loop. When a round ended, its lock was let go first and
//! its record removed after; a new round could take the same receiver in between, and the removal
//! then dropped its sender. `recv()` on that receiver is `None` every time, and the connection
//! loop spun on it (CPU load, file clipboard dead). Now:
//! - the record is removed while the round still holds the lock, and only if it is still this
//!   round's record ([`clipboard::remove_channel_if_owned`], `io_loop.rs` `SenseClipChannel`);
//! - a closed receiver is not polled again ([`ClipRxGate`]), noted once in the event record.

/// Whether the connection loop still polls its file clipboard receiver.
#[derive(Debug)]
pub struct ClipRxGate {
    open: bool,
}

impl Default for ClipRxGate {
    fn default() -> Self {
        Self { open: true }
    }
}

impl ClipRxGate {
    /// The `select!` branch condition.
    pub fn is_open(&self) -> bool {
        self.open
    }

    /// Takes one `recv()` result. `true` only the first time the receiver is found closed (the
    /// caller notes it once); the gate is then shut.
    pub fn on_recv<T>(&mut self, msg: &Option<T>) -> bool {
        if msg.is_none() && self.open {
            self.open = false;
            return true;
        }
        false
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use hbb_common::tokio::{self, sync::mpsc, time};
    use std::time::Duration;

    #[test]
    fn a_message_keeps_it_open() {
        let mut g = ClipRxGate::default();
        assert!(!g.on_recv(&Some(1)));
        assert!(g.is_open());
    }

    #[test]
    fn the_first_none_shuts_it_once() {
        let mut g = ClipRxGate::default();
        assert!(g.on_recv::<i32>(&None));
        assert!(!g.is_open());
        assert!(!g.on_recv::<i32>(&None));
    }

    /// The loop's shape: a closed receiver beside a ticking timer. Over 200 ms the clipboard
    /// branch runs once, not over and over.
    async fn clip_branch_runs(gated: bool) -> u32 {
        let (tx, mut rx) = mpsc::unbounded_channel::<i32>();
        drop(tx);
        let mut gate = ClipRxGate::default();
        let mut tick = time::interval(Duration::from_millis(10));
        let end = time::Instant::now() + Duration::from_millis(200);
        let mut runs = 0u32;
        while time::Instant::now() < end && runs < 100_000 {
            tokio::select! {
                m = rx.recv(), if !gated || gate.is_open() => {
                    runs += 1;
                    gate.on_recv(&m);
                }
                _ = tick.tick() => {}
            }
        }
        runs
    }

    #[tokio::test]
    async fn a_closed_receiver_does_not_spin_the_loop() {
        assert_eq!(clip_branch_runs(true).await, 1);
    }

    #[tokio::test]
    async fn without_the_gate_it_spins() {
        assert!(clip_branch_runs(false).await > 100);
    }

    /// The race: a round's record must not be removed by an older round that ended later.
    #[test]
    fn only_the_own_record_is_removed() {
        let peer = "sense-clip-channel-test-peer";
        let (conn_id, rx) = clipboard::get_rx_cliprdr_client(peer);
        let stranger = std::sync::Arc::new(hbb_common::tokio::sync::Mutex::new(
            mpsc::unbounded_channel::<clipboard::ClipboardFile>().1,
        ));
        assert!(!clipboard::remove_channel_if_owned(conn_id, &stranger));
        assert_eq!(clipboard::get_rx_cliprdr_client(peer).0, conn_id);
        assert!(clipboard::remove_channel_if_owned(conn_id, &rx));
        assert!(!clipboard::remove_channel_if_owned(conn_id, &rx));
        let (fresh, fresh_rx) = clipboard::get_rx_cliprdr_client(peer);
        assert_ne!(fresh, conn_id);
        assert!(clipboard::remove_channel_if_owned(fresh, &fresh_rx));
    }
}
