//! Sense Remote (#218, Windows): the Controller's clicks go through the Host card and icon.
//!
//! The Host's Sense card is always on top and left out of the picture (#109), and it refuses the
//! Controller's clicks. The Controller therefore met dead spots it could not see: a button of
//! Chrome or any other program that happened to be under the card. While the Controller uses the
//! mouse over the card, the window gets WS_EX_TRANSPARENT, so the system gives the event to the
//! window below. It is taken off as soon as the Controller leaves the card or stops, or the person
//! at the Host moves the mouse: that person keeps seeing the card and can use it. When the
//! Controller asked to see the card (#151), it is in the picture and nothing is changed here.

use std::{
    collections::VecDeque,
    sync::Mutex,
    time::{Duration, Instant},
};
use winapi::{
    shared::windef::{HWND, POINT, RECT},
    um::{
        handleapi::CloseHandle,
        processthreadsapi::OpenProcess,
        winbase::QueryFullProcessImageNameW,
        winnt::PROCESS_QUERY_LIMITED_INFORMATION,
        winuser::{
            GetAncestor, GetClassNameW, GetCursorPos, GetWindowDisplayAffinity, GetWindowLongPtrW,
            GetWindowRect, GetWindowThreadProcessId, IsHungAppWindow, IsWindow, SetLayeredWindowAttributes,
            SetWindowLongPtrW, WindowFromPoint, GA_ROOT, GWL_EXSTYLE, LWA_ALPHA, WS_EX_LAYERED,
            WS_EX_TRANSPARENT,
        },
    },
};

/// flutter/windows/runner/win32_window.cpp
const RUNNER_CLASS: &str = "FLUTTER_RUNNER_WIN32_WINDOW";
/// WDA_EXCLUDEFROMCAPTURE
const EXCLUDED: u32 = 0x11;
/// How long after the Controller's last event over it the card takes clicks again.
const HOLD: Duration = Duration::from_millis(700);
const TICK: Duration = Duration::from_millis(100);

/// After the person at the Host moved the mouse, the card takes clicks for at least this long.
const HOST_TURN: Duration = Duration::from_secs(2);
/// The pointer this far from every recent target of the Controller was moved at the Host.
const NEAR: i32 = 4;
const TARGETS: usize = 32;

struct Passing {
    hwnd: usize,
    last: Instant,
}

struct State {
    passing: Option<Passing>,
    /// Where the Controller last moved the pointer to (newest last).
    targets: VecDeque<(i32, i32)>,
    host_until: Option<Instant>,
    /// One [`restore`] thread at a time.
    watching: bool,
}

static STATE: Mutex<State> = Mutex::new(State {
    passing: None,
    targets: VecDeque::new(),
    host_until: None,
    watching: false,
});

/// Called before each mouse event of the Controller is injected. `target` is where the event goes
/// to; `None` means where the pointer is now. `relative`: the event moves the pointer by a
/// distance, so the earlier targets say nothing about where the Controller has it.
pub fn before_peer_event(target: Option<(i32, i32)>, relative: bool) {
    let mut state = STATE.lock().unwrap_or_else(|e| e.into_inner());
    if relative {
        state.targets.clear();
    }
    if let Some(t) = target {
        if state.targets.len() == TARGETS {
            state.targets.pop_front();
        }
        state.targets.push_back(t);
    }
    let Some(at) = target.or_else(cursor) else {
        return;
    };
    if let Some(hwnd) = state.passing.as_ref().map(|p| p.hwnd as HWND) {
        if in_window(hwnd, at) {
            state.passing = Some(Passing {
                hwnd: hwnd as usize,
                last: Instant::now(),
            });
        } else if take_back(hwnd) {
            // Off the card: the person at the Host can use it at once.
            state.passing = None;
        }
        return;
    }
    if state.host_until.map_or(false, |t| Instant::now() < t) {
        return;
    }
    let Some(hwnd) = hidden_card_at(at) else {
        return;
    };
    if !set_pass(hwnd, true) {
        return;
    }
    state.passing = Some(Passing {
        hwnd: hwnd as usize,
        last: Instant::now(),
    });
    if state.watching {
        return;
    }
    state.watching = std::thread::Builder::new()
        .name("sense-click-through".into())
        .spawn(restore)
        .is_ok();
    if !state.watching && take_back(hwnd) {
        state.passing = None;
    }
}

/// Gives the clicks back to the card: the Controller stopped, or the person at the Host moved the
/// mouse. Tried again on the next tick while the card's process does not answer.
fn restore() {
    loop {
        std::thread::sleep(TICK);
        let mut state = STATE.lock().unwrap_or_else(|e| e.into_inner());
        let Some((hwnd, last)) = state.passing.as_ref().map(|p| (p.hwnd as HWND, p.last)) else {
            state.watching = false;
            return;
        };
        let host = cursor().map_or(false, |c| moved_at_host(c, &state.targets));
        if host {
            state.host_until = Some(Instant::now() + HOST_TURN);
        }
        if (host || last.elapsed() >= HOLD) && take_back(hwnd) {
            state.passing = None;
            state.watching = false;
            return;
        }
    }
}

/// Several targets are kept: the pointer may still be on its way to the newest one. Without any
/// (relative mouse mode) nothing can be told.
fn moved_at_host(cursor: (i32, i32), targets: &VecDeque<(i32, i32)>) -> bool {
    !targets.is_empty()
        && !targets
            .iter()
            .any(|t| (t.0 - cursor.0).abs() <= NEAR && (t.1 - cursor.1).abs() <= NEAR)
}

/// True when the card takes clicks again, or is gone.
fn take_back(hwnd: HWND) -> bool {
    set_pass(hwnd, false) || unsafe { IsWindow(hwnd) } == 0
}

fn cursor() -> Option<(i32, i32)> {
    let mut pt = POINT { x: 0, y: 0 };
    (unsafe { GetCursorPos(&mut pt) } != 0).then_some((pt.x, pt.y))
}

fn in_window(hwnd: HWND, at: (i32, i32)) -> bool {
    let mut r = RECT {
        left: 0,
        top: 0,
        right: 0,
        bottom: 0,
    };
    unsafe { GetWindowRect(hwnd, &mut r) != 0 }
        && (r.left..r.right).contains(&at.0)
        && (r.top..r.bottom).contains(&at.1)
}

/// Our own card or icon at the point, when it is left out of the picture.
fn hidden_card_at(at: (i32, i32)) -> Option<HWND> {
    unsafe {
        let pt = POINT { x: at.0, y: at.1 };
        let hwnd = GetAncestor(WindowFromPoint(pt), GA_ROOT);
        if hwnd.is_null() || class_name(hwnd) != RUNNER_CLASS {
            return None;
        }
        let mut affinity = 0;
        if GetWindowDisplayAffinity(hwnd, &mut affinity) == 0 || affinity != EXCLUDED {
            return None;
        }
        is_our_program(hwnd).then_some(hwnd)
    }
}

unsafe fn class_name(hwnd: HWND) -> String {
    let mut buf = [0u16; 64];
    let n = GetClassNameW(hwnd, buf.as_mut_ptr(), buf.len() as i32).max(0) as usize;
    String::from_utf16_lossy(&buf[..n.min(buf.len())])
}

/// Other Flutter programs use the same window class and may leave themselves out of capture.
unsafe fn is_our_program(hwnd: HWND) -> bool {
    let mut pid = 0;
    GetWindowThreadProcessId(hwnd, &mut pid);
    let process = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, 0, pid);
    if process.is_null() {
        return false;
    }
    let mut buf = [0u16; 1024];
    let mut len = buf.len() as u32;
    let ok = QueryFullProcessImageNameW(process, 0, buf.as_mut_ptr(), &mut len) != 0;
    CloseHandle(process);
    ok && std::env::current_exe().map_or(false, |own| {
        own.to_string_lossy()
            .eq_ignore_ascii_case(&String::from_utf16_lossy(&buf[..len as usize]))
    })
}

fn pass_style(style: u32, on: bool) -> u32 {
    if on {
        style | WS_EX_TRANSPARENT | WS_EX_LAYERED
    } else {
        // The window was layered before (its opacity is set); it stays that way.
        style & !WS_EX_TRANSPARENT
    }
}

fn set_pass(hwnd: HWND, on: bool) -> bool {
    unsafe {
        // Changing the style waits for the window's thread: never wait for a stuck one.
        if IsWindow(hwnd) == 0 || IsHungAppWindow(hwnd) != 0 {
            return false;
        }
        let old = GetWindowLongPtrW(hwnd, GWL_EXSTYLE) as u32;
        let want = pass_style(old, on);
        if want != old {
            SetWindowLongPtrW(hwnd, GWL_EXSTYLE, want as isize);
            if on && old & WS_EX_LAYERED == 0 {
                // A layered window without attributes is not drawn: the Host must keep seeing it.
                SetLayeredWindowAttributes(hwnd, 0, 255, LWA_ALPHA);
            }
        }
        GetWindowLongPtrW(hwnd, GWL_EXSTYLE) as u32 == want
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use winapi::um::winuser::{
        CreateWindowExW, DestroyWindow, WS_EX_NOACTIVATE, WS_EX_TOPMOST, WS_POPUP,
    };

    #[test]
    fn only_the_click_bits_change() {
        let card = WS_EX_TOPMOST | WS_EX_LAYERED | WS_EX_NOACTIVATE;
        let passing = pass_style(card, true);
        assert_eq!(passing, card | WS_EX_TRANSPARENT);
        assert_eq!(pass_style(passing, false), card);
        assert_ne!(pass_style(0, true) & WS_EX_LAYERED, 0);
    }

    #[test]
    fn a_pointer_moved_at_the_host_is_told_apart() {
        let targets = VecDeque::from([(10, 10), (200, 200)]);
        assert!(!moved_at_host((12, 9), &targets)); // still on its way
        assert!(!moved_at_host((200, 203), &targets));
        assert!(moved_at_host((260, 200), &targets));
        assert!(!moved_at_host((260, 200), &VecDeque::new()));
    }

    #[test]
    fn a_real_window_passes_clicks_and_takes_them_again() {
        let class: Vec<u16> = "STATIC\0".encode_utf16().collect();
        unsafe {
            // Never shown.
            let hwnd = CreateWindowExW(
                0,
                class.as_ptr(),
                std::ptr::null(),
                WS_POPUP,
                0,
                0,
                10,
                10,
                std::ptr::null_mut(),
                std::ptr::null_mut(),
                std::ptr::null_mut(),
                std::ptr::null_mut(),
            );
            assert!(!hwnd.is_null());
            assert!(set_pass(hwnd, true));
            assert_ne!(
                GetWindowLongPtrW(hwnd, GWL_EXSTYLE) as u32 & WS_EX_TRANSPARENT,
                0
            );
            assert!(set_pass(hwnd, false));
            assert_eq!(
                GetWindowLongPtrW(hwnd, GWL_EXSTYLE) as u32 & WS_EX_TRANSPARENT,
                0
            );
            assert!(is_our_program(hwnd));
            assert!(in_window(hwnd, (5, 5)));
            assert!(!in_window(hwnd, (10, 5)));
            assert!(take_back(hwnd));
            assert_ne!(class_name(hwnd), RUNNER_CLASS);
            DestroyWindow(hwnd);
            assert!(!set_pass(hwnd, true));
            assert!(take_back(hwnd)); // gone: nothing left to give back
        }
    }
}
