// Sense Remote (Sürüm 14, #193 "boşta görünmezlik", YŞ notu → OT-W): a window an update, a
// service restart or a rollback opened again comes back behind the others, never in front.
//  - Windows: the core starts it minimized without the focus (`SW_SHOWMINNOACTIVE`,
//    `run_exe_in_session_minimized`); the first `show()` keeps that, `focus()` would undo it.
//  - macOS: the update leaves a fresh marker in the user's own Library/Caches
//    (`src/sense/update/restore_mac.rs`, the same name and 60 s limit as `AppDelegate.swift`);
//    the app does not activate itself, and Dart must not `focus()` either.
// A window opened by the person (no marker, not minimized) shows and takes the focus as before.
import 'dart:io';

/// The marker of a background launch, relative to the home folder (same as the core).
const String kSenseBackgroundMarker = 'Library/Caches/.sense-remote-bg-open';

/// A marker older than this is from an earlier launch (same as the core and the Swift file).
const Duration kSenseBackgroundMarkerTtl = Duration(seconds: 60);

/// Pure: whether the main window may take the focus after it was shown.
/// [minimized]: the window is minimized right after `show()` (Windows background start).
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
