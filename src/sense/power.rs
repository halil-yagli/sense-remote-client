// Sense Remote (Sürüm 22, Y1-b): tells the panel when this computer goes to sleep. A Mac asleep
// wakes by itself for a few seconds now and then (dark wake) and its heartbeat then showed it as
// "online" for hours. `sense.asleep = true` goes with the heartbeat sent right before sleep and
// with those of a dark wake; at any other time the field is left out. Display only, unsigned.
// If the last heartbeat does not get through, the panel sees what it saw before: offline.
//
// The heartbeat loop never depends on any of this: the notices come on a thread of their own and
// the look at the power state (a command) is waited for `LOOK_WAIT` at most.
use hbb_common::log;
use serde_json::Value;
use std::{
    sync::{
        Mutex, MutexGuard,
    },
    time::{Duration, Instant},
};

/// The heartbeat right before sleep must not hold the computer up longer than this.
const LAST_HEARTBEAT_WAIT: Duration = Duration::from_millis(1500);
/// A notice of sleep is over after this, whatever happened to the sleep.
const NOTICE_LASTS_S: u64 = 30;
/// The heartbeat waits this long for a look; the command itself is stopped after `LOOK_LIMIT`.
const LOOK_WAIT: Duration = Duration::from_secs(2);
#[cfg(target_os = "macos")]
const LOOK_LIMIT: Duration = Duration::from_secs(5);
/// Looks after one sleep while no answer comes.
const LOOKS: u8 = 5;

lazy_static::lazy_static! {
    static ref GOING: hbb_common::tokio::sync::Notify = Default::default();
}
static POWER: Mutex<Power> = Mutex::new(Power::new());

fn power() -> MutexGuard<'static, Power> {
    POWER.lock().unwrap_or_else(|e| e.into_inner())
}

/// What is known; every step is pure (`now` / `wall_s` = the two clocks; the first one stands
/// still in a Mac's sleep, so both are asked).
#[derive(Debug)]
struct Power {
    /// When the system said it goes to sleep.
    notice: Option<(Instant, i64)>,
    /// That notice waits for its heartbeat.
    pending: bool,
    /// Its number, and the last one whose heartbeat ended: a slow heartbeat for an earlier
    /// notice does not count for the next one.
    number: u64,
    told: u64,
    /// Awake only for background work (macOS); kept while a look gives no answer.
    dark: bool,
    /// Looks left to find out whether the computer is fully awake.
    looks: u8,
    looking: bool,
    /// Moves with every sleep and wake: an answer from before it does not count.
    epoch: u64,
}

impl Power {
    const fn new() -> Self {
        Self { notice: None, pending: false, number: 0, told: 0, dark: false, looks: 0, looking: false, epoch: 0 }
    }

    fn holds(&self, now: Instant, wall_s: i64) -> bool {
        self.notice.is_some_and(|(at, at_s)| {
            now.saturating_duration_since(at).as_secs() < NOTICE_LASTS_S
                && (0..NOTICE_LASTS_S as i64).contains(&(wall_s - at_s))
        })
    }

    fn will_sleep(&mut self, now: Instant, wall_s: i64) -> u64 {
        self.notice = Some((now, wall_s));
        self.pending = true;
        self.looks = LOOKS;
        self.epoch += 1;
        self.number += 1;
        self.number
    }

    /// The notice that still waits for its heartbeat. One the computer slept over does not.
    fn take_notice(&mut self, now: Instant, wall_s: i64) -> Option<u64> {
        (std::mem::take(&mut self.pending) && self.holds(now, wall_s)).then_some(self.number)
    }

    /// The system says it is fully awake.
    fn powered_on(&mut self) {
        self.notice = None;
        self.pending = false;
        self.dark = false;
        self.looks = LOOKS;
        self.epoch += 1;
    }

    /// The heartbeat loop saw a gap. A notice newer than the gap (asleep again soon) stays.
    fn slept(&mut self, now: Instant, wall_s: i64) {
        if !self.holds(now, wall_s) {
            self.notice = None;
            self.pending = false;
        }
        self.looks = LOOKS;
        self.epoch += 1;
    }

    /// Starts a look when one is needed and none runs; the epoch it belongs to.
    fn start_look(&mut self, now: Instant, wall_s: i64) -> Option<u64> {
        let needed = self.dark || (self.looks > 0 && !self.holds(now, wall_s));
        if self.looking || !needed {
            return None;
        }
        self.looking = true;
        self.looks = self.looks.saturating_sub(1);
        Some(self.epoch)
    }

    /// A look ended; `None` = no answer, the last known state stays. `true` = the computer has
    /// just become fully awake.
    fn looked(&mut self, epoch: u64, dark: Option<bool>) -> bool {
        self.looking = false;
        let Some(dark) = dark.filter(|_| epoch == self.epoch) else {
            return false;
        };
        self.looks = 0;
        std::mem::replace(&mut self.dark, dark) && !dark
    }

    fn asleep(&self, now: Instant, wall_s: i64) -> bool {
        self.dark || self.holds(now, wall_s)
    }
}

fn wall_s() -> i64 {
    hbb_common::get_time() / 1000
}

/// The system is about to sleep: asks for a heartbeat and waits shortly for it. On the system's
/// notification thread; returning lets the computer sleep.
#[cfg_attr(not(any(windows, target_os = "macos")), allow(dead_code))]
fn will_sleep(wait: Duration) {
    let number = power().will_sleep(Instant::now(), wall_s());
    GOING.notify_one();
    let start = Instant::now();
    while power().told < number && start.elapsed() < wait {
        std::thread::sleep(Duration::from_millis(50));
    }
}

/// The system's notice that it is awake.
#[cfg_attr(not(any(windows, target_os = "macos")), allow(dead_code))]
fn powered_on() {
    power().powered_on();
}

/// The heartbeat loop saw that the computer slept.
pub fn slept() {
    power().slept(Instant::now(), wall_s());
}

/// Waits for the next notice of sleep; `take_notice` then says whether it still counts.
pub async fn going_to_sleep() {
    GOING.notified().await;
}

pub fn take_notice() -> Option<u64> {
    power().take_notice(Instant::now(), wall_s())
}

/// The heartbeat for this notice went out (or failed).
pub fn told(notice: u64) {
    power().told = notice;
}

/// Adds `sense.asleep`, outside the signed report. Only for a panel that knows this version's
/// fields (one panel release reads both, `update_retry` names it); any other gets the body as it was.
pub fn extend_heartbeat(sense: &mut Value) {
    let asleep = power().asleep(Instant::now(), wall_s());
    extend(sense, super::report_sig::panel_has(super::update::PANEL_CAP_RETRY), asleep);
}

fn extend(sense: &mut Value, panel_reads: bool, asleep: bool) {
    if panel_reads && asleep {
        sense["asleep"] = Value::Bool(true);
    }
}

/// After a sleep, and while a dark wake lasts: looks at the power state again. `true` = the
/// computer has just become fully awake. Returns within `LOOK_WAIT` whatever the command does; a
/// later answer still counts for the next heartbeat.
pub async fn look() -> bool {
    look_with(&POWER, look_now, LOOK_WAIT).await
}

async fn look_with(
    power: &'static Mutex<Power>,
    look: fn() -> Option<bool>,
    wait: Duration,
) -> bool {
    let lock = move || power.lock().unwrap_or_else(|e| e.into_inner());
    let Some(epoch) = lock().start_look(Instant::now(), wall_s()) else {
        return false;
    };
    let (tx, rx) = hbb_common::tokio::sync::oneshot::channel();
    let spawned = std::thread::Builder::new()
        .name("sense-power-look".to_owned())
        .spawn(move || {
            let dark = look();
            let woke = lock().looked(epoch, dark);
            let _ = tx.send(woke);
        });
    if spawned.is_err() {
        return lock().looked(epoch, None);
    }
    matches!(hbb_common::tokio::time::timeout(wait, rx).await, Ok(Ok(true)))
}

#[cfg(target_os = "macos")]
fn look_now() -> Option<bool> {
    parse_dark(&super::health_cmd::run("/usr/bin/pmset", &["-g", "systemstate"], LOOK_LIMIT)?)
}

/// No dark wake elsewhere.
#[cfg(not(target_os = "macos"))]
fn look_now() -> Option<bool> {
    Some(false)
}

/// Pure: `pmset -g systemstate`; a fully awake Mac has the "Graphics" capability, a dark wake
/// only CPU (and network, disk). `None` = the line is not there (then nothing is claimed).
#[cfg_attr(not(target_os = "macos"), allow(dead_code))]
fn parse_dark(text: &str) -> Option<bool> {
    let line = text.lines().find(|l| l.contains("System Capabilities are"))?;
    let has = |name: &str| line.split_whitespace().any(|word| word == name);
    has("CPU").then(|| !has("Graphics"))
}

/// Starts listening for the system's notices, on a thread of its own. Without it only the dark
/// wake is reported.
pub fn start() {
    static STARTED: std::sync::Once = std::sync::Once::new();
    STARTED.call_once(|| {
        let spawned = std::thread::Builder::new().name("sense-power".to_owned()).spawn(|| {
            #[cfg(target_os = "macos")]
            mac::listen();
            #[cfg(windows)]
            if !win::listen() {
                log::info!("Sense Remote: no sleep notices on this Windows");
            }
        });
        if let Err(err) = spawned {
            log::warn!("Sense Remote: no sleep notices: {err}");
        }
    });
}

#[cfg(target_os = "macos")]
mod mac {
    use core_foundation::runloop::{
        kCFRunLoopCommonModes, CFRunLoopAddSource, CFRunLoopGetCurrent, CFRunLoopRun,
        CFRunLoopSourceRef,
    };
    use std::{
        ffi::c_void,
        sync::atomic::{AtomicU32, Ordering},
    };

    // Only C's own types, as in `network.rs` (the bridge generator copies the declarations).
    #[link(name = "IOKit", kind = "framework")]
    extern "C" {
        fn IORegisterForSystemPower(
            refcon: *mut c_void,
            port: *mut *mut c_void,
            callback: *const c_void,
            notifier: *mut u32,
        ) -> u32;
        fn IONotificationPortGetRunLoopSource(port: *mut c_void) -> *mut c_void;
        fn IOAllowPowerChange(root: u32, id: isize) -> i32;
    }

    const CAN_SLEEP: u32 = 0xe000_0270;
    const WILL_SLEEP: u32 = 0xe000_0280;
    const POWERED_ON: u32 = 0xe000_0300;
    static ROOT: AtomicU32 = AtomicU32::new(0);

    extern "C" fn on_power(_: *mut c_void, _: u32, message: u32, id: *mut c_void) {
        match message {
            WILL_SLEEP => super::will_sleep(super::LAST_HEARTBEAT_WAIT),
            POWERED_ON => super::powered_on(),
            _ => {}
        }
        // Unanswered, the Mac would wait 30 s for us.
        if matches!(message, CAN_SLEEP | WILL_SLEEP) {
            unsafe { IOAllowPowerChange(ROOT.load(Ordering::SeqCst), id as isize) };
        }
    }

    pub fn listen() {
        unsafe {
            let (mut port, mut notifier) = (std::ptr::null_mut(), 0u32);
            let callback = on_power as extern "C" fn(*mut c_void, u32, u32, *mut c_void);
            let root = IORegisterForSystemPower(
                std::ptr::null_mut(),
                &mut port,
                callback as *const c_void,
                &mut notifier,
            );
            if root == 0 || port.is_null() {
                hbb_common::log::warn!("Sense Remote: no sleep notices from macOS");
                return;
            }
            ROOT.store(root, Ordering::SeqCst);
            CFRunLoopAddSource(
                CFRunLoopGetCurrent(),
                IONotificationPortGetRunLoopSource(port) as CFRunLoopSourceRef,
                kCFRunLoopCommonModes,
            );
            CFRunLoopRun();
        }
    }
}

#[cfg(windows)]
mod win {
    use std::ffi::c_void;
    use winapi::um::libloaderapi::{
        FreeLibrary, GetProcAddress, LoadLibraryExA, LOAD_LIBRARY_SEARCH_SYSTEM32,
    };

    const DEVICE_NOTIFY_CALLBACK: u32 = 2;
    const PBT_APMSUSPEND: u32 = 0x4;
    const PBT_APMRESUMESUSPEND: u32 = 0x7;
    const PBT_APMRESUMEAUTOMATIC: u32 = 0x12;

    type Callback = unsafe extern "system" fn(*mut c_void, u32, *mut c_void) -> u32;
    type Register = unsafe extern "system" fn(u32, *mut c_void, *mut *mut c_void) -> u32;

    #[repr(C)]
    struct Subscribe {
        callback: Callback,
        context: *mut c_void,
    }

    unsafe extern "system" fn on_power(_: *mut c_void, kind: u32, _: *mut c_void) -> u32 {
        match kind {
            PBT_APMSUSPEND => super::will_sleep(super::LAST_HEARTBEAT_WAIT),
            PBT_APMRESUMESUSPEND | PBT_APMRESUMEAUTOMATIC => super::powered_on(),
            _ => {}
        }
        0
    }

    /// `PowerRegisterSuspendResumeNotification` (Windows 8 and later; looked up, so Windows 7
    /// still starts). It needs no window. Never unregistered: it lives as long as the process.
    pub fn listen() -> bool {
        listen_with(b"PowerRegisterSuspendResumeNotification\0", DEVICE_NOTIFY_CALLBACK)
    }

    /// Nothing is kept unless the registration is taken.
    pub fn listen_with(name: &'static [u8], flags: u32) -> bool {
        unsafe {
            let module = LoadLibraryExA(
                b"powrprof.dll\0".as_ptr() as _,
                std::ptr::null_mut(),
                LOAD_LIBRARY_SEARCH_SYSTEM32,
            );
            if module.is_null() {
                return false;
            }
            let proc = GetProcAddress(module, name.as_ptr() as _);
            if proc.is_null() {
                FreeLibrary(module);
                return false;
            }
            let register: Register = std::mem::transmute(proc);
            let subscribe = Box::into_raw(Box::new(Subscribe {
                callback: on_power,
                context: std::ptr::null_mut(),
            }));
            let mut handle = std::ptr::null_mut();
            let taken = register(flags, subscribe as *mut c_void, &mut handle) == 0;
            if !taken {
                drop(Box::from_raw(subscribe));
                FreeLibrary(module);
            }
            taken
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_dark_wake_is_told_from_a_real_one() {
        let text = |caps: &str| {
            format!("Current System Capabilities are: {caps} \nCurrent Power State: 4\n")
        };
        assert_eq!(parse_dark(&text("CPU Graphics Audio Network")), Some(false));
        assert_eq!(parse_dark(&text("CPU Network")), Some(true));
        assert_eq!(parse_dark(&text("CPU")), Some(true));
        // Not understood: nothing is claimed.
        assert_eq!(parse_dark(&text("")), None);
        assert_eq!(parse_dark("Usage: pmset <options>"), None);
    }

    // The Mac that runs the tests is awake: the real command must not say otherwise.
    #[cfg(target_os = "macos")]
    #[test]
    fn this_mac_is_awake() {
        assert_ne!(look_now(), Some(true));
    }

    #[cfg(windows)]
    #[test]
    fn windows_takes_the_registration_or_nothing_stays() {
        assert!(win::listen());
        assert!(!win::listen_with(b"NoSuchFunctionInPowrprof\0", 2));
    }

    /// Both clocks after `s` seconds awake and `asleep_s` asleep (a Mac: the first one stops).
    fn at(start: Instant, s: u64, asleep_s: i64) -> (Instant, i64) {
        (start + Duration::from_secs(s), 1_795_000_000 + s as i64 + asleep_s)
    }

    #[test]
    fn a_notice_slept_over_is_cancelled() {
        let t = Instant::now();
        let mut p = Power::new();
        // A heartbeat hangs, the notice waits, the short wait ends and the Mac sleeps an hour.
        let (now, wall) = at(t, 0, 0);
        p.will_sleep(now, wall);
        assert!(p.asleep(now, wall));
        let (now, wall) = at(t, 5, 3600);
        assert!(!p.asleep(now, wall));
        assert_eq!(p.take_notice(now, wall), None, "must not be handled after the wake");
        // Also when the gap was lost in the hanging heartbeat the state is looked at.
        let look = p.start_look(now, wall).expect("a look after every sleep");
        assert!(!p.looked(look, Some(true)));
        assert!(p.asleep(now, wall), "dark wake");
        // Windows: the wake is told at once, before the loop gets to the notice.
        let (now, wall) = at(t, 10, 3600);
        p.will_sleep(now, wall);
        p.powered_on();
        assert_eq!(p.take_notice(now, wall), None);
        assert!(!p.asleep(now, wall));
    }

    #[test]
    fn a_notice_in_time_is_taken_once() {
        let (now, wall) = at(Instant::now(), 0, 0);
        let mut p = Power::new();
        assert_eq!(p.take_notice(now, wall), None);
        let first = p.will_sleep(now, wall);
        assert_eq!(p.take_notice(now, wall), Some(first));
        assert_eq!(p.take_notice(now, wall), None);
        // It is about to sleep: no look yet.
        assert_eq!(p.start_look(now, wall), None);
        // Asleep again right after a dark wake: the gap of the first sleep does not cancel it.
        let second = p.will_sleep(now, wall);
        p.slept(now, wall);
        // The first heartbeat ends only now: the second notice still waits for its own.
        p.told = first;
        assert!(p.told < second);
        assert_eq!(p.take_notice(now, wall), Some(second));
        assert!(p.asleep(now, wall));
        // A sleep that never came does not hold for ever.
        assert!(!p.asleep(now + Duration::from_secs(30), wall + 30));
        // A clock set back does not either.
        assert!(!p.asleep(now, wall - 60));
    }

    #[test]
    fn no_answer_keeps_the_last_known_state() {
        let (now, wall) = at(Instant::now(), 0, 0);
        let mut p = Power::new();
        p.slept(now, wall);
        // Nothing known yet: asked again a few times, nothing claimed.
        for _ in 0..LOOKS {
            let look = p.start_look(now, wall).unwrap();
            assert_eq!(p.start_look(now, wall), None, "one at a time");
            assert!(!p.looked(look, None) && !p.asleep(now, wall));
        }
        assert_eq!(p.start_look(now, wall), None);
        // Dark wake, then the command fails: still asleep, and still looked at.
        p.slept(now, wall);
        let look = p.start_look(now, wall).unwrap();
        p.looked(look, Some(true));
        for _ in 0..20 {
            let look = p.start_look(now, wall).unwrap();
            assert!(!p.looked(look, None) && p.asleep(now, wall));
        }
        let look = p.start_look(now, wall).unwrap();
        assert!(p.looked(look, Some(false)), "just became awake");
        assert!(!p.asleep(now, wall));
        // An answer from before the next sleep or wake does not count.
        p.slept(now, wall);
        let look = p.start_look(now, wall).unwrap();
        p.powered_on();
        assert!(!p.looked(look, Some(true)) && !p.asleep(now, wall));
        assert!(p.start_look(now, wall).is_some(), "asked again");
    }

    #[test]
    fn a_command_that_never_ends_does_not_hold_the_heartbeat() {
        static HUNG: Mutex<Power> = Mutex::new(Power::new());
        HUNG.lock().unwrap().dark = true;
        fn hang() -> Option<bool> {
            std::thread::sleep(Duration::from_secs(600));
            None
        }
        let runtime = hbb_common::tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .unwrap();
        let start = Instant::now();
        runtime.block_on(async {
            for _ in 0..100 {
                assert!(!look_with(&HUNG, hang, Duration::from_millis(100)).await);
            }
        });
        // Waited for once; while it hangs the next heartbeats do not wait at all.
        assert!(start.elapsed() < Duration::from_secs(10), "{:?}", start.elapsed());
        assert!(HUNG.lock().unwrap().dark, "the last known state stays");
    }

    #[test]
    fn asleep_goes_only_to_a_panel_that_reads_it() {
        let body = |panel_reads, asleep| {
            let mut sense = serde_json::json!({ "role": "host" });
            extend(&mut sense, panel_reads, asleep);
            sense.to_string()
        };
        assert!(body(true, true).contains(r#""asleep":true"#));
        // Awake, or today's panel: the body is the same to the byte.
        for (reads, asleep) in [(true, false), (false, true), (false, false)] {
            assert_eq!(body(reads, asleep), r#"{"role":"host"}"#);
        }
    }

    // Nobody sends the heartbeat: the computer still goes to sleep after the short wait.
    #[test]
    fn the_sleep_is_never_held_up() {
        let start = Instant::now();
        will_sleep(Duration::from_millis(100));
        assert!(start.elapsed() < Duration::from_secs(5));
        assert!(take_notice().is_some());
        powered_on();
    }
}
