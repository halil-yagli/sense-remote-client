// Sense Remote (Sürüm 22, Y1-b): tells the panel when this computer goes to sleep. A Mac asleep
// wakes by itself for a few seconds now and then (dark wake) and its heartbeat then showed it as
// "online" for hours. `sense.asleep = true` goes with the heartbeat sent right before sleep and
// with those of a dark wake; at any other time the field is left out. Display only, unsigned.
// If the last heartbeat does not get through, the panel sees what it saw before: offline.
use hbb_common::log;
use serde_json::Value;
use std::{
    sync::{
        atomic::{AtomicBool, Ordering},
        Mutex,
    },
    time::{Duration, Instant},
};

/// The heartbeat right before sleep must not hold the computer up longer than this.
const LAST_HEARTBEAT_WAIT: Duration = Duration::from_millis(1500);
/// A notice of sleep is over after this, whatever happened to the sleep.
const NOTICE_LASTS: Duration = Duration::from_secs(30);

lazy_static::lazy_static! {
    static ref GOING: hbb_common::tokio::sync::Notify = Default::default();
}
/// When the system said it goes to sleep.
static NOTICE: Mutex<Option<Instant>> = Mutex::new(None);
/// The heartbeat for the current notice was sent.
static TOLD: AtomicBool = AtomicBool::new(false);
/// Awake only for background work (macOS).
static DARK: AtomicBool = AtomicBool::new(false);

fn notice() -> std::sync::MutexGuard<'static, Option<Instant>> {
    NOTICE.lock().unwrap_or_else(|e| e.into_inner())
}

/// Pure: a notice counts for `NOTICE_LASTS`.
fn notice_holds(since: Option<Instant>, now: Instant) -> bool {
    since.is_some_and(|t| now.saturating_duration_since(t) < NOTICE_LASTS)
}

/// The system is about to sleep: asks for a heartbeat and waits shortly for it. On the system's
/// notification thread; returning lets the computer sleep.
#[cfg_attr(not(any(windows, target_os = "macos")), allow(dead_code))]
fn will_sleep(wait: Duration) {
    TOLD.store(false, Ordering::SeqCst);
    *notice() = Some(Instant::now());
    GOING.notify_one();
    let start = Instant::now();
    while !TOLD.load(Ordering::SeqCst) && start.elapsed() < wait {
        std::thread::sleep(Duration::from_millis(50));
    }
}

/// Awake again (the system's notice, or the heartbeat loop saw the gap).
pub fn awake() {
    *notice() = None;
}

/// Waits for the next notice of sleep.
pub async fn going_to_sleep() {
    GOING.notified().await;
}

/// The heartbeat for the notice went out (or failed).
pub fn told() {
    TOLD.store(true, Ordering::SeqCst);
}

/// Adds `sense.asleep`, outside the signed report. Only for a panel that knows this version's
/// fields (one panel release reads both, `update_retry` names it); any other gets the body as it was.
pub fn extend_heartbeat(sense: &mut Value) {
    extend(sense, super::report_sig::panel_has(super::update::PANEL_CAP_RETRY));
}

fn extend(sense: &mut Value, panel_reads: bool) {
    if !panel_reads {
        return;
    }
    if DARK.load(Ordering::SeqCst) || notice_holds(*notice(), Instant::now()) {
        sense["asleep"] = Value::Bool(true);
    }
}

/// Whether the last look found a dark wake; it is then looked at again before each heartbeat.
pub fn dark() -> bool {
    DARK.load(Ordering::SeqCst)
}

/// After a sleep: is this a dark wake? Blocking (a short command on macOS). `true` = the
/// computer has just become fully awake.
pub fn refresh_dark() -> bool {
    #[cfg(target_os = "macos")]
    let now = std::process::Command::new("/usr/bin/pmset")
        .args(["-g", "systemstate"])
        .output()
        .ok()
        .and_then(|out| parse_dark(&String::from_utf8_lossy(&out.stdout)))
        .unwrap_or(false);
    #[cfg(not(target_os = "macos"))]
    let now = false;
    DARK.swap(now, Ordering::SeqCst) && !now
}

/// Pure: `pmset -g systemstate`; a fully awake Mac has the "Graphics" capability, a dark wake
/// only CPU (and network, disk). `None` = the line is not there (then nothing is claimed).
#[cfg_attr(not(target_os = "macos"), allow(dead_code))]
fn parse_dark(text: &str) -> Option<bool> {
    let line = text.lines().find(|l| l.contains("System Capabilities are"))?;
    let has = |name: &str| line.split_whitespace().any(|word| word == name);
    has("CPU").then(|| !has("Graphics"))
}

/// Starts listening for the system's notices. Without it only the dark wake is reported.
pub fn start() {
    static STARTED: std::sync::Once = std::sync::Once::new();
    STARTED.call_once(|| {
        #[cfg(target_os = "macos")]
        if let Err(err) = std::thread::Builder::new()
            .name("sense-power".to_owned())
            .spawn(mac::listen)
        {
            log::warn!("Sense Remote: no sleep notices: {err}");
        }
        #[cfg(windows)]
        if !win::listen() {
            log::info!("Sense Remote: no sleep notices on this Windows");
        }
        #[cfg(not(any(windows, target_os = "macos")))]
        log::debug!("Sense Remote: no sleep notices on this platform");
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
            POWERED_ON => super::awake(),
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
    use winapi::um::libloaderapi::{GetProcAddress, LoadLibraryExA, LOAD_LIBRARY_SEARCH_SYSTEM32};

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
            PBT_APMRESUMESUSPEND | PBT_APMRESUMEAUTOMATIC => super::awake(),
            _ => {}
        }
        0
    }

    /// `PowerRegisterSuspendResumeNotification` (Windows 8 and later; looked up, so Windows 7
    /// still starts). It needs no window. Never unregistered: it lives as long as the process.
    pub fn listen() -> bool {
        unsafe {
            let module = LoadLibraryExA(
                b"powrprof.dll\0".as_ptr() as _,
                std::ptr::null_mut(),
                LOAD_LIBRARY_SEARCH_SYSTEM32,
            );
            if module.is_null() {
                return false;
            }
            let proc = GetProcAddress(
                module,
                b"PowerRegisterSuspendResumeNotification\0".as_ptr() as _,
            );
            if proc.is_null() {
                return false;
            }
            let register: Register = std::mem::transmute(proc);
            let subscribe = Box::into_raw(Box::new(Subscribe {
                callback: on_power,
                context: std::ptr::null_mut(),
            }));
            let mut handle = std::ptr::null_mut();
            register(DEVICE_NOTIFY_CALLBACK, subscribe as *mut c_void, &mut handle) == 0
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
        refresh_dark();
        assert!(!dark());
    }

    #[cfg(windows)]
    #[test]
    fn windows_takes_the_registration() {
        assert!(win::listen());
    }

    #[test]
    fn asleep_is_sent_only_between_the_notice_and_the_wake() {
        let body = |panel_reads| {
            let mut sense = serde_json::json!({ "role": "host" });
            extend(&mut sense, panel_reads);
            sense.to_string()
        };
        let asleep = || {
            let sense: Value = serde_json::from_str(&body(true)).unwrap();
            sense.get("asleep").cloned()
        };
        assert_eq!(asleep(), None);
        // Nobody sends the heartbeat: the computer still goes to sleep after the short wait.
        let start = Instant::now();
        will_sleep(Duration::from_millis(100));
        assert!(start.elapsed() < Duration::from_secs(5));
        assert_eq!(asleep(), Some(Value::Bool(true)));
        // Today's panel: the body is the same to the byte, also right before sleep.
        assert_eq!(body(false), r#"{"role":"host"}"#);
        awake();
        assert_eq!(body(true), r#"{"role":"host"}"#);
        assert_eq!(asleep(), None);
        // A sleep that never came does not hold for ever.
        let then = Instant::now();
        assert!(notice_holds(Some(then), then + Duration::from_secs(29)));
        assert!(!notice_holds(Some(then), then + NOTICE_LASTS));
    }
}
