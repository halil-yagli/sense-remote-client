//! Sense Remote (#218, Windows): the Controller's clicks go through the Host card and icon.
//!
//! The Host's Sense card is always on top and left out of the picture (#109), and it refuses the
//! Controller's clicks. The Controller therefore met dead spots it could not see: a button of
//! Chrome or any other program that happened to be under the card. While the Controller uses the
//! mouse over the card, the window gets WS_EX_TRANSPARENT, so the system gives the event to the
//! window below. It is taken off shortly after the Controller's last event: the person at the
//! Host keeps seeing the card and can use it. When the Controller asked to see the card (#151),
//! the card is in the picture and nothing is changed here.

use std::{
    sync::Mutex,
    time::{Duration, Instant},
};
use winapi::{
    shared::windef::{HWND, POINT},
    um::{
        handleapi::CloseHandle,
        processthreadsapi::OpenProcess,
        winbase::QueryFullProcessImageNameW,
        winnt::PROCESS_QUERY_LIMITED_INFORMATION,
        winuser::{
            GetAncestor, GetClassNameW, GetCursorPos, GetWindowDisplayAffinity, GetWindowLongPtrW,
            GetWindowThreadProcessId, IsHungAppWindow, IsWindow, SetLayeredWindowAttributes,
            SetWindowLongPtrW, WindowFromPoint, GA_ROOT, GWL_EXSTYLE, LWA_ALPHA, WS_EX_LAYERED,
            WS_EX_TRANSPARENT,
        },
    },
};

/// flutter/windows/runner/win32_window.cpp
const RUNNER_CLASS: &str = "FLUTTER_RUNNER_WIN32_WINDOW";
/// WDA_EXCLUDEFROMCAPTURE
const EXCLUDED: u32 = 0x11;
/// How long after the Controller's last event the card takes clicks again.
const HOLD: Duration = Duration::from_millis(700);
const TICK: Duration = Duration::from_millis(100);

struct Passing {
    hwnd: usize,
    last: Instant,
}

static PASSING: Mutex<Option<Passing>> = Mutex::new(None);

/// Called before each mouse event of the Controller is injected. `target` is where the event goes
/// to; `None` means where the pointer is now.
pub fn before_peer_event(target: Option<(i32, i32)>) {
    let mut passing = PASSING.lock().unwrap_or_else(|e| e.into_inner());
    if let Some(p) = passing.as_mut() {
        p.last = Instant::now();
    }
    let Some(hwnd) = hidden_card_at(target) else {
        return;
    };
    if !set_pass(hwnd, true) {
        return;
    }
    let watched = passing.is_some();
    *passing = Some(Passing {
        hwnd: hwnd as usize,
        last: Instant::now(),
    });
    if !watched && std::thread::Builder::new()
        .name("sense-click-through".into())
        .spawn(restore_when_idle)
        .is_err()
    {
        set_pass(hwnd, false);
        *passing = None;
    }
}

fn restore_when_idle() {
    loop {
        std::thread::sleep(TICK);
        let mut passing = PASSING.lock().unwrap_or_else(|e| e.into_inner());
        let Some(p) = passing.as_ref() else { return };
        if p.last.elapsed() >= HOLD {
            set_pass(p.hwnd as HWND, false);
            *passing = None;
            return;
        }
    }
}

/// Our own card or icon at the point, when it is left out of the picture.
fn hidden_card_at(target: Option<(i32, i32)>) -> Option<HWND> {
    unsafe {
        let mut pt = POINT { x: 0, y: 0 };
        match target {
            Some((x, y)) => pt = POINT { x, y },
            None => {
                if GetCursorPos(&mut pt) == 0 {
                    return None;
                }
            }
        }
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
            assert_ne!(class_name(hwnd), RUNNER_CLASS);
            DestroyWindow(hwnd);
            assert!(!set_pass(hwnd, true));
        }
    }
}
