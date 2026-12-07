// Sense Remote (Sürüm 14, 7a bulgu 4, K186, YH O5 O20): two default session shortcuts take the
// Sense way instead of RustDesk's:
//  - Ctrl/Cmd+Alt+Shift+Q "Bağlantıyı bitir" → the session's Bitir (the note step, every window
//    of the connection, the "Bağlantıyı sen bitirdin" card) — the same flow as the Bitir button
//    and the main window's × (O20), not RustDesk's plain tab close;
//  - Ctrl/Cmd+Alt+Shift+C → the Sense chat of the connection, not RustDesk's floating chat.
//
// RustDesk registers its own handlers when the first image arrives
// (`registerSessionShortcutActions`, remote_page.dart); the session backend binds the Sense ones
// when it is made, and remote_page calls [apply] right after the stock registration, so the
// Sense handlers always win, whichever comes first. Without a bound backend the stock handlers
// stay.
import 'package:flutter/foundation.dart';

import '../../../common/widgets/keyboard_shortcuts/shortcut_constants.dart'
    show kShortcutActionCloseTab, kShortcutActionToggleChat;
import '../../../models/model.dart' show FFI;

/// The Sense handlers of one session (an FFI).
class SenseSessionShortcutTargets {
  const SenseSessionShortcutTargets({required this.end, required this.chat});

  final VoidCallback end;
  final VoidCallback chat;
}

abstract final class SenseSessionShortcuts {
  static final Map<FFI, SenseSessionShortcutTargets> _bound = {};

  /// The actions this file takes over.
  static const List<String> actions = [kShortcutActionCloseTab, kShortcutActionToggleChat];

  /// The session backend of [ffi] is up: its handlers win from now on.
  static void bind(FFI ffi, {required VoidCallback end, required VoidCallback chat}) {
    _bound[ffi] = SenseSessionShortcutTargets(end: end, chat: chat);
    apply(ffi);
  }

  /// The backend is gone: forget its handlers (the stock ones come back with the next
  /// registration of RustDesk).
  static void unbind(FFI ffi) => _bound.remove(ffi);

  @visibleForTesting
  static SenseSessionShortcutTargets? targetsOf(FFI ffi) => _bound[ffi];

  /// Puts the Sense handlers of [ffi] over RustDesk's (no-op when none are bound).
  static void apply(FFI ffi) {
    final t = _bound[ffi];
    if (t == null) return;
    ffi.shortcutModel.register(kShortcutActionCloseTab, () => t.end());
    ffi.shortcutModel.register(kShortcutActionToggleChat, () => t.chat());
  }
}
