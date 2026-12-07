// Sense Remote (Sürüm 14, #193, A3): remembers that the person closed the main window (Windows).
// Closing only hides the window (the process lives on), and an update starts every such process
// again; with this mark the window stays closed after that start (quiet_start.dart). The mark goes
// when the window gets the focus again (the person opened it: shortcut, tray, taskbar).
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:window_manager/window_manager.dart';

import '../../models/platform_model.dart';
import 'quiet_start.dart';

/// The person closed the main window (Windows; elsewhere nothing).
Future<void> senseMarkMainWindowClosed() async {
  if (!Platform.isWindows) return;
  try {
    await bind.setLocalFlutterOption(k: kSenseMainWindowClosedKey, v: 'Y');
  } catch (e) {
    debugPrint('Sense: main window closed mark failed: $e');
  }
}

/// The main window is open again (the person opened it).
Future<void> senseClearMainWindowClosed() async {
  try {
    if (bind.getLocalFlutterOption(k: kSenseMainWindowClosedKey) != 'Y') return;
    await bind.setLocalFlutterOption(k: kSenseMainWindowClosedKey, v: '');
  } catch (e) {
    debugPrint('Sense: main window closed mark not cleared: $e');
  }
}

class _SenseMainWindowReopenWatch with WindowListener {
  @override
  void onWindowFocus() => senseClearMainWindowClosed();
}

_SenseMainWindowReopenWatch? _watch;

/// Clears the mark whenever the main window gets the focus (Windows; once per process).
void senseWatchMainWindowReopen() {
  if (!Platform.isWindows || _watch != null) return;
  _watch = _SenseMainWindowReopenWatch();
  windowManager.addListener(_watch!);
}
