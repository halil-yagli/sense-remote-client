// Sense Remote: puts the Sense session frame around the remote tabs of a connection window
// (`remote_tab_page.dart` → `pageViewBuilder`). It follows the selected tab, keeps one
// session backend per tab, and applies decision 3 (TK9): with one session the RustDesk tab
// strip is hidden; with several it stays as the thin 28 px strip above the bar.
// Sürüm 14 (O1, #184 #185 #187): with the strip hidden the bar carries the window buttons
// (Windows, Linux) or keeps the room of the macOS traffic lights.
import 'package:desktop_multi_window/desktop_multi_window.dart' show WindowController;
import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../../../common.dart' show isMacOS;
import '../../../../main.dart' show kWindowId;
import '../../../../desktop/pages/remote_page.dart';
import '../../../../models/state_model.dart' show stateGlobal;
import '../../../../desktop/widgets/tabbar_widget.dart'
    show DesktopTabController, startDragging, toggleMaximize;
import '../../../components/sense_dismiss.dart' show SenseDismissStack;
import '../../../diag_log.dart' show senseUiButton;
import '../../../components/window_buttons.dart';
import '../../../strings/session.dart';
import '../../../tokens/sense_tokens.dart';
import '../data/session_state.dart';
import '../lists/ffi_backend.dart';
import 'session_popups.dart';
import 'sense_session_bar.dart' show SenseBarWindow;
import 'sense_session_frame.dart';

/// Decision 3: the tab strip shows only with more than one session, never in full screen.
bool senseShowTabStrip({required int tabs, required bool fullscreen}) => tabs > 1 && !fullscreen;

/// Sürüm 14 (#184): a window RustDesk opened for one more screen of a connection that is
/// already shown ("Her ekranı ayrı pencerede aç", "Tüm ekranlarımı kullan"): it came from
/// another window and joined that session for one display. A tab moved to its own window
/// brings its session id and is a main window.
bool senseIsExtraScreenWindow({required int? tabWindowId, required int? display, required bool hasSessionId}) =>
    tabWindowId != null && display != null && !hasSessionId;

/// Sürüm 14 (O1, #184 #185 #187): what the bar of a connection window draws for the window.
///  - macOS: the system's traffic lights; the bar keeps their room on the left, except in full
///    screen (the lights are gone) and while the tab strip is up (the lights sit on the strip).
///  - Windows, Linux: – ▢ × at the right end while the tab strip is hidden (with the strip, its
///    own buttons are there); none in full screen.
SenseBarWindow senseBarWindowFor({
  required bool mac,
  required bool fullscreen,
  required bool tabStrip,
  required bool maximized,
  required bool extraScreen,
  int? screen,
  VoidCallback? onMinimize,
  VoidCallback? onToggleMaximize,
  VoidCallback? onClose,
}) {
  if (mac) {
    return SenseBarWindow(
      leadingInset: fullscreen || tabStrip ? 0 : SenseSizes.sessionMacTrafficInset,
      extraScreen: extraScreen,
      screen: screen,
    );
  }
  return SenseBarWindow(
    extraScreen: extraScreen,
    screen: screen,
    buttons: fullscreen || tabStrip
        ? null
        : SenseWindowButtons(
            labels: SenseWindowButtonLabels(
              minimize: SenseSessionStrings.winMinimize,
              maximize: SenseSessionStrings.winMaximize,
              restore: SenseSessionStrings.winRestore,
              close: extraScreen ? SenseSessionStrings.winCloseExtra : SenseSessionStrings.winCloseMain,
            ),
            maximized: maximized,
            onMinimize: onMinimize,
            onToggleMaximize: onToggleMaximize,
            onClose: onClose,
          ),
  );
}

class SenseSessionTabFrame extends StatefulWidget {
  const SenseSessionTabFrame({super.key, required this.controller, required this.child, this.onWindowClose});

  final DesktopTabController controller;

  /// RustDesk's page view of the tabs.
  final Widget child;

  /// The window's stock close logic (remote_tab_page `handleWindowCloseButton`): true = the
  /// window may close. Sürüm 14 (#184): an extra screen window's × goes this way, so only that
  /// window closes and the connection goes on in the others.
  final Future<bool> Function()? onWindowClose;

  @override
  State<SenseSessionTabFrame> createState() => _SenseSessionTabFrameState();
}

class _SenseSessionTabFrameState extends State<SenseSessionTabFrame> {
  final Map<String, SenseFfiSessionBackend> _backends = {};
  final List<Worker> _workers = [];
  bool _retryScheduled = false;
  final Set<String> _synced = {};

  @override
  void initState() {
    super.initState();
    _workers.add(ever(widget.controller.state, (_) => _onTabs()));
    _workers.add(ever(stateGlobal.showTabBar, (_) => _applyTabStrip()));
    _workers.add(ever(stateGlobal.fullscreen, (_) => _applyTabStrip()));
    WidgetsBinding.instance.addPostFrameCallback((_) => _applyTabStrip());
  }

  @override
  void dispose() {
    for (final w in _workers) {
      w.dispose();
    }
    for (final b in _backends.values) {
      b.dispose();
    }
    super.dispose();
  }

  void _applyTabStrip() {
    final want = senseShowTabStrip(
      tabs: widget.controller.state.value.tabs.length,
      fullscreen: stateGlobal.fullscreen.isTrue,
    );
    if (stateGlobal.showTabBar.value != want) stateGlobal.showTabBar.value = want;
    for (final b in _backends.values) {
      b.syncInset();
    }
  }

  void _onTabs() {
    final keys = {for (final t in widget.controller.state.value.tabs) t.key};
    for (final gone in _backends.keys.where((k) => !keys.contains(k)).toList()) {
      SenseFfiSessionBackend.tabClosed(); // S21: a second click must not end the next session
      _backends.remove(gone)?.dispose();
      SenseSessionPopups.remove(gone);
      SenseSessionEvents.remove(gone);
      // Sürüm 14 (D13-2): the closed cards of an ended session never come into the next one
      // (RustDesk reuses a closed connection window for the next connection).
      SenseDismissStack.forget(gone);
    }
    _applyTabStrip();
    if (mounted) setState(() {});
  }

  /// The selected tab's session, or null while its page is not built yet.
  ({SenseFfiSessionBackend backend, SenseSessionPopups popups})? _current() {
    final state = widget.controller.state.value;
    if (state.tabs.isEmpty) return null;
    final index = state.selected.clamp(0, state.tabs.length - 1);
    final tab = state.tabs[index];
    final page = tab.page;
    if (page is! RemotePage) return null;
    try {
      final ffi = page.ffi;
      // Sürüm 13 (B-5): a new page of the same computer (same tab key) is a new session: its
      // own backend, not the old session's.
      final old = _backends[tab.key];
      if (old != null && !identical(old.ffi, ffi) && !ffi.closed) {
        _backends.remove(tab.key)?.dispose();
        _synced.remove(tab.key);
        // Sürüm 14 (D13-2): the new session starts without the old one's logo dot.
        SenseDismissStack.forget(tab.key);
      }
      final backend = _backends.putIfAbsent(
        tab.key,
        () => SenseFfiSessionBackend(ffi: ffi, toolbarState: page.toolbarState, contextOf: () => context),
      );
      final popups = SenseSessionPopups.of(tab.key, ffi);
      if (!_synced.contains(tab.key)) {
        _synced.add(tab.key);
        WidgetsBinding.instance.addPostFrameCallback((_) => backend.syncInset());
      }
      return (backend: backend, popups: popups);
    } catch (_) {
      // The page state is created in this frame; look again after it.
      if (!_retryScheduled) {
        _retryScheduled = true;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          _retryScheduled = false;
          if (mounted) setState(() {});
        });
      }
      return null;
    }
  }

  /// The selected tab's page, when it is a remote page.
  RemotePage? _page() {
    final state = widget.controller.state.value;
    if (state.tabs.isEmpty) return null;
    final page = state.tabs[state.selected.clamp(0, state.tabs.length - 1)].page;
    return page is RemotePage ? page : null;
  }

  WindowController? get _window => kWindowId == null ? null : WindowController.fromWindowId(kWindowId!);

  void _toggleMaximize() => toggleMaximize(false).then((v) => stateGlobal.setMaximized(v));

  /// "×" of an extra screen window (or of a window whose session is not built yet): the
  /// window's stock close, for this window only.
  Future<void> _closeThisWindow() async {
    final ok = await widget.onWindowClose?.call() ?? true;
    if (ok) Future.delayed(Duration.zero, () => _window?.close());
  }

  @override
  Widget build(BuildContext context) {
    return Obx(() {
      // Rebuild on tab changes and selection.
      widget.controller.state.value.selected;
      final cur = _current();
      final page = _page();
      final extra = page != null &&
          senseIsExtraScreenWindow(
              tabWindowId: page.tabWindowId, display: page.display, hasSessionId: page.sessionId != null);
      final backend = cur?.backend;
      final window = senseBarWindowFor(
        mac: isMacOS,
        fullscreen: stateGlobal.fullscreen.isTrue,
        tabStrip: stateGlobal.showTabBar.isTrue,
        maximized: stateGlobal.isMaximized.isTrue,
        extraScreen: extra,
        // RustDesk counts the screens from 0; the bar says "Ekran 2" for the second one.
        screen: extra && page?.display != null ? page!.display! + 1 : null,
        onMinimize: () => _window?.minimize(),
        onToggleMaximize: _toggleMaximize,
        // Main window: the same end as Bitir (note step, every window of the connection, the
        // "Bağlantıyı sen bitirdin" card; O20). Extra screen window: only this window (#184).
        onClose: () {
          senseUiButton('pencere.kapat', where: 'session.bar'); // S21: it left no record before
          extra || backend == null ? _closeThisWindow() : backend.end();
        },
      );
      // One layout for every state (no session yet, tab switches): the remote pages never
      // change place in the tree, so RemotePage is built once and never rebuilt.
      return SenseSessionFrame(
        backend: backend,
        popups: cur?.popups,
        onDragStart: () => startDragging(false),
        onDoubleTap: _toggleMaximize,
        window: window,
        child: widget.child,
      );
    });
  }
}
