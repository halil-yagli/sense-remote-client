//! Sense Remote (Sürüm 14, YŞ, #193; macOS): an update, a restart of the service or a rollback
//! must not bring a window in front of the application on the screen.
//!
//! What opens the app again (`open`) is started with `-g` (not in the foreground), and only for
//! a window that was open before (`platform::macos` update script: a process with any `--flag`
//! is the tray or a service, not a window). The app itself decides in
//! `flutter/macos/Runner/AppDelegate.swift` whether to call `activate(ignoringOtherApps:)`: a
//! background process (`--server`, `--service`, `--tray`, `--update`, `--check-hwcodec-config`)
//! never does, and neither does a launch that left a fresh marker file for its user (this
//! module): `open -g` alone would be undone by the app's own `activate`.
//!
//! The marker is `/tmp/.sense-remote-bg-open-<uid>`; it only suppresses a focus grab, so
//! anyone creating one gains nothing. The same name and the same age limit are in the Swift
//! file; a test here keeps the update script's copy of the name in step.

use std::path::PathBuf;

/// Start of the marker file name (the user id follows).
pub const MARKER_PREFIX: &str = "/tmp/.sense-remote-bg-open-";
/// A marker older than this is ignored (the launch it was made for is long over).
pub const MARKER_TTL_S: u64 = 60;

pub fn marker_path(uid: u32) -> PathBuf {
    PathBuf::from(format!("{MARKER_PREFIX}{uid}"))
}

/// Pure: whether a marker of this age still counts.
pub fn marker_fresh(age_s: u64) -> bool {
    age_s < MARKER_TTL_S
}

/// Leaves the marker for this user: the next launch of the app does not take the focus.
#[cfg(target_os = "macos")]
pub fn mark_background() {
    // SAFETY: `getuid` has no preconditions.
    let uid = unsafe { hbb_common::libc::getuid() };
    let _ = std::fs::write(marker_path(uid), b"1");
}

/// Leaves the marker and opens the app without bringing it forward. The caller is a user
/// process (`--server`, the app); the root update script does the same in shell.
#[cfg(target_os = "macos")]
pub fn open_in_background(app_path: &str) -> std::io::Result<std::process::Child> {
    mark_background();
    std::process::Command::new("open")
        .arg("-g")
        .arg("-n")
        .arg(app_path)
        .spawn()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn marker_is_per_user_and_expires() {
        assert_eq!(marker_path(501), PathBuf::from("/tmp/.sense-remote-bg-open-501"));
        assert!(marker_fresh(0));
        assert!(marker_fresh(MARKER_TTL_S - 1));
        assert!(!marker_fresh(MARKER_TTL_S));
    }

    // The three places that name the marker (this module, the root update script and the Swift
    // file) say the same thing, and the update script opens in the background.
    #[test]
    fn script_and_swift_use_the_same_marker_and_open_in_background() {
        let script = include_str!("../../platform/macos.rs").replace("\r\n", "\n");
        assert!(script.contains(MARKER_PREFIX), "update script marker");
        assert!(script.contains("open -g -a \"{app_bundle}\""), "update script open -g");
        let swift = include_str!("../../../flutter/macos/Runner/AppDelegate.swift").replace("\r\n", "\n");
        assert!(swift.contains(MARKER_PREFIX), "swift marker");
        assert!(swift.contains(&format!("< {MARKER_TTL_S}")), "swift ttl");
    }
}
