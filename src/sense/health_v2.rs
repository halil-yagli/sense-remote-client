//! Sense Remote (S6): state and wiring of the detailed health data (`health_model`).
//!
//! - `set_panel_caps`: the heartbeat answer's `sense_panel_caps`. Only with `health_v2` in it
//!   does this build add the inventory to sysinfo and the live fields to `health` (the panel's
//!   schema is strict; an older panel gets today's body unchanged).
//! - Inventory: read in a background thread at start and every `INVENTORY_INTERVAL`, with time
//!   limits inside (`inventory_win` / `inventory_mac`). `inventory_changed` tells the sync loop to
//!   upload sysinfo again when the read inventory differs from the one in the last sysinfo
//!   (summary comparison, `health_model::inventory_summary`).
//! - Live values: `extend_health`, called by `report::measure_health` (in the background, at the
//!   pace of `pace()`). Sense Remote (Sürüm 14, #191): the heavy parts (process list and the
//!   platform tools) only when `take_heavy` says so: while someone looks at this computer in the
//!   panel (`health_live`), or rarely with a panel that cannot tell.

// Sense Remote: platform parts are unused on other targets.
#![allow(dead_code)]

use super::{health_model::*, report::SenseHealth};
use hbb_common::{
    log,
    sysinfo::{Networks, System},
};
use std::{
    sync::{
        atomic::{AtomicBool, Ordering},
        Mutex,
    },
    time::Instant,
};

static PANEL_V2: AtomicBool = AtomicBool::new(false);
static CONNECTED: AtomicBool = AtomicBool::new(false);
/// Sense Remote (Sürüm 14, #191): the panel tells when someone looks (`health_watch`).
static PANEL_WATCH: AtomicBool = AtomicBool::new(false);
/// Sense Remote (Sürüm 14, #191): last answer that said someone looks (`health_live`).
static LIVE_SEEN: Mutex<Option<Instant>> = Mutex::new(None);
/// Sense Remote (Sürüm 14, #191): last measurement with the heavy readings.
static LAST_HEAVY: Mutex<Option<Instant>> = Mutex::new(None);

/// Sense Remote (O8): whether a remote session is open on this computer (sync loop, from the
/// `--server` connection list). Shortens the health interval (`health_model::health_interval`).
pub fn set_connected(connected: bool) {
    CONNECTED.store(connected, Ordering::Relaxed);
}

pub fn connected() -> bool {
    CONNECTED.load(Ordering::Relaxed)
}

/// Sense Remote (Sürüm 14, #191): someone looks at this computer in the panel now.
pub fn live() -> bool {
    live_now(*LIVE_SEEN.lock().unwrap_or_else(|e| e.into_inner()), Instant::now())
}

/// Sense Remote (Sürüm 14, #191): the health pace now (idle / session / someone looking).
pub fn pace() -> HealthPace {
    health_pace(live(), connected())
}

/// Sense Remote (Sürüm 14, #191): whether the measurement starting now runs the heavy readings
/// (`health_model::heavy_due`); records it when it does.
pub fn take_heavy(pace: HealthPace) -> bool {
    let now = Instant::now();
    let mut last = LAST_HEAVY.lock().unwrap_or_else(|e| e.into_inner());
    let heavy = heavy_due(pace, PANEL_WATCH.load(Ordering::Relaxed), *last, now);
    if heavy {
        *last = Some(now);
    }
    heavy
}

#[derive(Default)]
struct InventoryState {
    latest: Option<Inventory>,
    latest_summary: Option<String>,
    sent_summary: Option<String>,
    started: Option<Instant>,
    running: bool,
    /// Sense Remote (Sürüm 10, #117; Sürüm 14, #191): failed readings in a row (wait before the
    /// next one: `health_model::inventory_wait`).
    failures: u32,
}

static INVENTORY: Mutex<InventoryState> = Mutex::new(InventoryState {
    latest: None,
    latest_summary: None,
    sent_summary: None,
    started: None,
    running: false,
    failures: 0,
});

/// Whether the panel takes the v2 fields (last heartbeat answer).
pub fn enabled() -> bool {
    PANEL_V2.load(Ordering::Relaxed)
}

/// From every parsed heartbeat answer.
pub fn set_panel_caps(caps: Option<&[String]>) {
    let v2 = panel_takes_v2(caps);
    if PANEL_V2.swap(v2, Ordering::Relaxed) != v2 {
        log::info!("Sense Remote: panel health_v2 {}", if v2 { "on" } else { "off" });
    }
    // Sense Remote (Sürüm 14, #191): whether the panel tells when someone looks, and whether
    // someone looks now.
    let has = |cap: &str| caps.is_some_and(|caps| caps.iter().any(|c| c == cap));
    let watch = has(CAP_HEALTH_WATCH);
    if PANEL_WATCH.swap(watch, Ordering::Relaxed) != watch {
        log::info!("Sense Remote: panel health_watch {}", if watch { "on" } else { "off" });
    }
    if has(CAP_HEALTH_LIVE) {
        *LIVE_SEEN.lock().unwrap_or_else(|e| e.into_inner()) = Some(Instant::now());
    }
    if v2 {
        start_inventory_if_due();
    }
}

/// Sense Remote (Sürüm 10, denetim K45): the event record's hardware (`diag::sys`) asks for the
/// inventory without reading it itself. Starts the background reading when it is due (also
/// without the panel's `health_v2`: the reading is only kept here then, not sent in sysinfo).
/// Never blocks; a failed reading is retried after `health_model::inventory_wait`.
pub fn request_inventory() {
    start_inventory_if_due();
}

fn start_inventory_if_due() {
    if !SUPPORTED {
        return;
    }
    {
        let mut state = INVENTORY.lock().unwrap_or_else(|e| e.into_inner());
        if !inventory_refresh_due(state.started, state.running, state.failures, Instant::now()) {
            return;
        }
        state.running = true;
        state.started = Some(Instant::now());
    }
    std::thread::spawn(|| {
        let started = Instant::now();
        let read = collect_inventory().map(|mut inventory| {
            inventory.at = super::report::unix_now();
            inventory
        });
        // Sürüm 11 (#119): which parts this reading has (a part that always comes back empty
        // was invisible before).
        if let Some(inventory) = &read {
            log::info!(
                "Sense Remote: inventory/read {} ms={}",
                inventory_part_counts(inventory),
                started.elapsed().as_millis()
            );
            let missing = inventory_missing_parts(inventory);
            if !missing.is_empty() {
                log::warn!("Sense Remote: inventory/read empty parts: {}", missing.join(","));
            }
        }
        let mut state = INVENTORY.lock().unwrap_or_else(|e| e.into_inner());
        state.running = false;
        state.failures = if read.is_some() { 0 } else { state.failures.saturating_add(1) };
        let failures = state.failures;
        let changed = match read {
            Some(inventory) => {
                // Sürüm 10 (#117): a part whose query failed this time keeps the last value, so a
                // busy WMI never replaces the panel's inventory with an almost empty one.
                let inventory = keep_known_parts(state.latest.as_ref(), inventory);
                let summary = inventory_summary(&inventory);
                let changed = state.latest_summary.as_ref() != Some(&summary);
                state.latest_summary = Some(summary);
                state.latest = Some(inventory);
                Some(changed)
            }
            None => None,
        };
        drop(state);
        // Logged after the lock is released (nothing waits on the inventory while a log is written).
        match changed {
            Some(true) => log::info!("Sense Remote: inventory read (changed)"),
            Some(false) => {}
            None => log::warn!(
                "Sense Remote: inventory could not be read ({failures} in a row), next try in {}s",
                inventory_wait(failures).as_secs()
            ),
        }
    });
}

const SUPPORTED: bool = cfg!(any(windows, target_os = "macos"));

#[cfg(windows)]
fn collect_inventory() -> Option<Inventory> {
    super::inventory_win::collect()
}

#[cfg(target_os = "macos")]
fn collect_inventory() -> Option<Inventory> {
    super::inventory_mac::collect()
}

#[cfg(not(any(windows, target_os = "macos")))]
fn collect_inventory() -> Option<Inventory> {
    None
}

/// `sysinfo.sense.inventory`: the latest read inventory while v2 is on (`None` otherwise or
/// before the first reading). Records what was put in, for `inventory_changed`.
pub fn inventory_for_sysinfo() -> Option<Inventory> {
    let v2 = enabled();
    if v2 {
        start_inventory_if_due();
    }
    let mut state = INVENTORY.lock().unwrap_or_else(|e| e.into_inner());
    if !v2 || state.latest.is_none() {
        state.sent_summary = None;
        return None;
    }
    state.sent_summary = state.latest_summary.clone();
    state.latest.clone()
}

/// True when sysinfo should be uploaded again for the inventory (see
/// `health_model::inventory_resend_needed`). Starts a due background reading.
pub fn inventory_changed() -> bool {
    let v2 = enabled();
    if v2 {
        start_inventory_if_due();
    }
    let state = INVENTORY.lock().unwrap_or_else(|e| e.into_inner());
    let resend = inventory_resend_needed(
        v2,
        state.latest_summary.as_deref(),
        state.sent_summary.as_deref(),
    );
    if resend {
        log::info!("Sense Remote: inventory differs from the last sysinfo");
    }
    resend
}

/// The latest read inventory (`None` before the first good reading). Sense Remote (Sürüm 10,
/// #117): also the event record's hardware (`diag::sys`), so the inventory is read by one reader.
pub fn inventory_snapshot() -> Option<Inventory> {
    INVENTORY
        .lock()
        .unwrap_or_else(|e| e.into_inner())
        .latest
        .clone()
}

// ---------------------------------------------------------------------------------------------
// Live values
// ---------------------------------------------------------------------------------------------

static NETWORKS: Mutex<Option<(Networks, Instant)>> = Mutex::new(None);

/// Adds the v2 live fields to `health`. `system` has fresh CPU / memory values (the caller's
/// kept `System`, so process CPU shares are averages since the previous health).
/// Sense Remote (Sürüm 14, #191): `heavy` = also the process list and the platform tools
/// (`take_heavy`); without it only in-process readings (no child process, no process scan).
pub fn extend_health(health: &mut SenseHealth, system: &mut System, heavy: bool) {
    if total_mb(system.available_memory()) > 0 {
        health.mem_available_mb = Some(total_mb(system.available_memory()));
    }
    if system.total_swap() > 0 {
        health.swap_total_mb = Some(total_mb(system.total_swap()));
        health.swap_used_mb = Some(total_mb(system.used_swap().min(system.total_swap())));
    }
    if heavy {
        system.refresh_processes();
        health.top_processes = top_processes(
            system
                .processes()
                .values()
                .map(|p| (p.name(), p.cpu_usage())),
            system.cpus().len(),
        );
    }

    let inventory = inventory_snapshot();
    health.net_io = net_io(inventory.as_ref());
    platform_extend(health, inventory.as_ref(), heavy);
}

fn total_mb(bytes: u64) -> u64 {
    bytes_to_mb(bytes)
}

#[cfg(windows)]
fn platform_extend(health: &mut SenseHealth, inventory: Option<&Inventory>, heavy: bool) {
    let base_mhz = inventory.and_then(|i| i.cpu.as_ref()).and_then(|c| c.base_mhz);
    super::health_win::extend(health, base_mhz, heavy);
}

#[cfg(target_os = "macos")]
fn platform_extend(health: &mut SenseHealth, inventory: Option<&Inventory>, heavy: bool) {
    let gpu = inventory
        .and_then(|i| i.gpus.as_ref())
        .filter(|g| g.len() == 1)
        .map(|g| (g[0].name.clone(), g[0].integrated == Some(true)));
    super::health_mac::extend(health, gpu, heavy);
}

#[cfg(not(any(windows, target_os = "macos")))]
fn platform_extend(_health: &mut SenseHealth, _inventory: Option<&Inventory>, _heavy: bool) {}

/// Traffic per adapter since the previous health. With an inventory only its adapters (by name
/// on Windows, by BSD name on macOS); without one, adapters that do not look virtual.
fn net_io(inventory: Option<&Inventory>) -> Option<Vec<NetLive>> {
    let now = Instant::now();
    let mut guard = NETWORKS.lock().unwrap_or_else(|e| e.into_inner());
    if guard.is_none() {
        // The first reading is only the baseline.
        *guard = Some((Networks::new_with_refreshed_list(), now));
        return None;
    }
    let (networks, last) = guard.as_mut()?;
    networks.refresh_list();
    let elapsed = now.saturating_duration_since(*last);
    *last = now;
    let known: Option<Vec<String>> = inventory.and_then(|i| i.network.as_ref()).map(|list| {
        list.iter()
            .map(|a| a.device.clone().unwrap_or_else(|| a.name.clone()))
            .collect()
    });
    let secs = elapsed.as_secs_f64();
    if secs < 0.5 {
        return None;
    }
    let mut out: Vec<NetLive> = networks
        .list()
        .iter()
        .filter(|(name, _)| match &known {
            Some(known) => known.iter().any(|k| k == *name),
            None => !super::network::looks_virtual(name, "") && !name.starts_with("lo"),
        })
        .filter_map(|(name, data)| {
            Some(NetLive {
                name: text(name)?,
                rx_bps: bps(data.received() as f64 / secs)?,
                tx_bps: bps(data.transmitted() as f64 / secs)?,
            })
        })
        .collect();
    out.sort_by(|a, b| a.name.cmp(&b.name));
    out.truncate(MAX_ITEMS);
    non_empty(out)
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Without `health_v2` from the panel nothing new goes out and no reading starts; on a
    /// platform without readers v2 on still sends no inventory.
    #[test]
    fn nothing_new_without_the_panel_capability() {
        set_panel_caps(None);
        assert!(!enabled());
        assert_eq!(inventory_for_sysinfo(), None);
        assert!(!inventory_changed());
        if !SUPPORTED {
            set_panel_caps(Some(&[CAP_HEALTH_V2.to_owned()][..]));
            assert!(enabled());
            assert_eq!(inventory_for_sysinfo(), None);
            assert!(!inventory_changed());
            set_panel_caps(Some(&[][..]));
            assert!(!enabled());
        }
    }

    #[test]
    fn live_extension_fits_the_contract() {
        let mut system = System::new();
        system.refresh_memory();
        let mut health = SenseHealth::default();
        extend_health(&mut health, &mut system, true);
        let value = serde_json::to_value(&health).unwrap();
        let back: SenseHealth = serde_json::from_value(value).unwrap();
        assert_eq!(back, health);
        for p in health.top_processes.unwrap_or_default() {
            assert!(p.cpu_pct > 0.0 && p.cpu_pct <= 100.0 && !p.name.is_empty());
        }
    }
}
