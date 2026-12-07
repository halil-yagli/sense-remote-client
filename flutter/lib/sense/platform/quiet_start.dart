// Sense Remote (Sürüm 14, #193 "boşta görünmezlik", YŞ notu → OT-W; A3/B3 2026-12-08): a window an
// update, a service restart or a rollback opened again never comes to the front.
//  - Windows: the core starts it minimized without the focus (`SW_SHOWMINNOACTIVE`,
//    `run_exe_in_session_minimized`). `windowManager.show()` must NOT be called then: the
//    window_manager plugin's Windows `Show()` calls `SetForegroundWindow` right after
//    `ShowWindowAsync(SW_SHOW)`, so it activates the window (or flashes its taskbar button) even
//    without `focus()`. Such a start is read from this process's STARTUPINFO
//    ([senseLaunchReasonFor]) and the window is shown with Win32 `SW_SHOWMINNOACTIVE` instead
//    (`quiet_show_windows.dart`). A main window the person closed (hidden, the process lives
//    on) stays closed after such a start ([senseMainWindowStart], [kSenseMainWindowClosedKey]).
//  - macOS (unchanged): the update leaves a fresh marker in the user's own Library/Caches
//    (`src/sense/update/restore_mac.rs`, the same name and 60 s limit as `AppDelegate.swift`);
//    the app does not activate itself, and Dart must not `focus()` either ([senseMayTakeFocus]).
// A window opened by the person shows and takes the focus as before.
import 'dart:io';

/// The marker of a background launch, relative to the home folder (same as the core).
const String kSenseBackgroundMarker = 'Library/Caches/.sense-remote-bg-open';

/// A marker older than this is from an earlier launch (same as the core and the Swift file).
const Duration kSenseBackgroundMarkerTtl = Duration(seconds: 60);

/// Local option (per user): 'Y' while the person has the main window closed (Windows). Set when
/// the main window is closed (hidden), cleared when it gets the focus again.
const String kSenseMainWindowClosedKey = 'sense-main-window-closed';

/// Pure: whether the main window may take the focus after it was shown (macOS path).
/// [minimized]: the window is minimized right after `show()`.
/// [markerAge]: age of the macOS marker, null when there is none.
bool senseMayTakeFocus({required bool minimized, Duration? markerAge}) {
  if (minimized) return false;
  if (markerAge != null && !markerAge.isNegative && markerAge < kSenseBackgroundMarkerTtl) return false;
  return true;
}

/// Age of the macOS marker, null when there is none (or not on macOS).
Duration? senseBackgroundMarkerAge({DateTime? now}) {
  if (!Platform.isMacOS) return null;
  final home = Platform.environment['HOME'];
  if (home == null || home.isEmpty) return null;
  try {
    final f = File('$home/$kSenseBackgroundMarker');
    if (!f.existsSync()) return null;
    return (now ?? DateTime.now()).difference(f.lastModifiedSync());
  } catch (_) {
    return null;
  }
}

/// Why this process was started.
enum SenseLaunchReason {
  /// The person opened it (shortcut, Start menu, the exe): show it and take the focus.
  user,

  /// Something else did (update, service restart, rollback): never in front.
  background,
}

/// STARTF_USESHOWWINDOW: the STARTUPINFO's `wShowWindow` is meant.
const int kSenseStartfUseShowWindow = 0x00000001;

/// Show commands that mean "not in front": SW_HIDE (0), SW_SHOWMINIMIZED (2),
/// SW_SHOWNOACTIVATE (4), SW_MINIMIZE (6), SW_SHOWMINNOACTIVE (7, what the core uses), SW_SHOWNA (8).
const Set<int> kSenseQuietShowCommands = {0, 2, 4, 6, 7, 8};

/// Pure: the launch reason from this process's STARTUPINFO ([flags] = `dwFlags`,
/// [showWindow] = `wShowWindow`); null (unreadable) is a launch by the person.
SenseLaunchReason senseLaunchReasonFor({int? flags, int? showWindow}) {
  if (flags == null || showWindow == null) return SenseLaunchReason.user;
  if (flags & kSenseStartfUseShowWindow == 0) return SenseLaunchReason.user;
  return kSenseQuietShowCommands.contains(showWindow)
      ? SenseLaunchReason.background
      : SenseLaunchReason.user;
}

/// How the main window starts (Windows).
enum SenseMainWindowStart {
  /// Shown and focused (a launch by the person).
  showAndFocus,

  /// Shown minimized without the focus (`SW_SHOWMINNOACTIVE`): a taskbar button, nothing in front.
  minimizedNoActivate,

  /// Not shown at all: the person had closed it.
  stayHidden,
}

/// Pure (#193, A3): launch reason × "the person closed the main window" → how it starts.
/// A launch by the person always shows and focuses (and opens a closed window again).
SenseMainWindowStart senseMainWindowStart(
    {required SenseLaunchReason reason, required bool userClosed}) {
  if (reason == SenseLaunchReason.user) return SenseMainWindowStart.showAndFocus;
  return userClosed ? SenseMainWindowStart.stayHidden : SenseMainWindowStart.minimizedNoActivate;
}
