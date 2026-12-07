// Sense Remote (Sürüm 14, #193, A3): Windows side of the quiet start (see quiet_start.dart).
// Reads this process's STARTUPINFO and shows the main window minimized without activating it,
// straight through Win32 (the window_manager plugin's `show()` calls SetForegroundWindow).
// Same way as the Host icon window (`senseCmShowNoActivate`).
import 'dart:ffi';
import 'dart:io' show Platform;

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';
import 'package:win32/win32.dart' as win32;

typedef _GetStartupInfoC = Void Function(Pointer<Uint8>);
typedef _GetStartupInfoD = void Function(Pointer<Uint8>);

/// `(dwFlags, wShowWindow)` of this process's STARTUPINFOW; null when unreadable or not Windows.
({int flags, int showWindow})? senseReadStartupShow() {
  if (!Platform.isWindows) return null;
  // STARTUPINFOW layout: cb (DWORD), 3 pointers, 8 DWORDs (dwX … dwFlags), wShowWindow (WORD),
  // cbReserved2 (WORD), lpReserved2 (pointer), 3 handles.
  final p = sizeOf<IntPtr>();
  final flagsAt = 4 * p + 28;
  final showAt = 4 * p + 32;
  final reserved2At = ((4 * p + 36) + p - 1) ~/ p * p;
  final size = reserved2At + 4 * p;
  final buf = calloc<Uint8>(size);
  try {
    final getStartupInfo = DynamicLibrary.open('kernel32.dll')
        .lookupFunction<_GetStartupInfoC, _GetStartupInfoD>('GetStartupInfoW');
    buf.cast<Uint32>().value = size;
    getStartupInfo(buf);
    final flags = Pointer<Uint32>.fromAddress(buf.address + flagsAt).value;
    final show = Pointer<Uint16>.fromAddress(buf.address + showAt).value;
    return (flags: flags, showWindow: show);
  } catch (e) {
    debugPrint('Sense: startup info unreadable: $e');
    return null;
  } finally {
    calloc.free(buf);
  }
}

/// The runner window of this process (at start only the main window exists).
int _senseOwnRunnerWindow() {
  final cls = 'FLUTTER_RUNNER_WIN32_WINDOW'.toNativeUtf16();
  final pid = calloc<Uint32>();
  try {
    final me = win32.GetCurrentProcessId();
    var hwnd = win32.FindWindowEx(0, 0, cls, nullptr);
    while (hwnd != 0) {
      win32.GetWindowThreadProcessId(hwnd, pid);
      if (pid.value == me) return hwnd;
      hwnd = win32.FindWindowEx(0, hwnd, cls, nullptr);
    }
    return 0;
  } finally {
    calloc.free(pid);
    calloc.free(cls);
  }
}

/// Shows the main window minimized without activating it (`SW_SHOWMINNOACTIVE`): a taskbar
/// button, no focus, nothing over the other windows. False when the window is not found.
bool senseMainShowMinimizedNoActivate() {
  if (!Platform.isWindows) return false;
  try {
    final hwnd = _senseOwnRunnerWindow();
    if (hwnd == 0) return false;
    const swShowMinNoActive = 7;
    win32.ShowWindow(hwnd, swShowMinNoActive);
    return true;
  } catch (e) {
    debugPrint('Sense: quiet main window show failed: $e');
    return false;
  }
}
