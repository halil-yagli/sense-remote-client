// Sense Remote: window side of the Host-side Sense icon (YH H3, H4).
//
// RustDesk shows a 300x490 connection manager window on the controlled
// computer. Sense Remote replaces it (Windows and macOS) with a small,
// draggable, always-on-top icon (64 × 64 area, transparent logo); clicking it
// opens the card in the same window. Dropped at the left or right screen edge
// it becomes an 18 × 52 tab there; pressing the tab brings the icon back.
// The window is only resized and moved here, never hidden while a connection
// is active: the connection must stay visible on the controlled side
// (workshop CLAUDE.md, Security).
//
// macOS (plan 2026-11-21, M6): the icon is placed in points inside
// `NSScreen.visibleFrame` (no menu bar, no Dock), follows the user to every
// Space and stays above full screen apps. Stage Manager is checked on a Mac.
//
// Windows (#99, Sürüm 9): the window is frameless. With the hidden title bar
// style, window_manager keeps an 8 px resize border left, right and below
// (WM_NCCALCSIZE, not scaled with the monitor), so the Flutter view was 16 px
// narrower and 8 px lower than the window these rules size: the 64 px icon did
// not fit (half a logo inside the click region) and the card sat 8 px in with
// dark strips beside it. Frameless, the view is the whole window. After every
// resize the Flutter view is made to present a frame at the final size (see
// senseCmRefreshFlutterView), and the sizes go into the record (`[ui] cm.window`).
//
// #107 (Sürüm 10): a captioned window cannot be narrower than SM_CXMIN
// (136 px), so the 64 × 64 icon was 136 × 64; the window is a popup window
// now. Once every connection ended the window closes after 5 s whatever the
// card does meanwhile (SenseCmEndedCloser).
//
// #109: the card and the icon are left out of screen capture (Windows
// WDA_EXCLUDEFROMCAPTURE, macOS sharingType none): the Controller does not see
// the Host's icon next to its own. The Host user still sees the window.
// #151, #172 (Sürüm 12): while the Controller asks to see the card ("Karşı
// tarafın sohbet penceresini göster"), it goes back into the picture
// (SenseCmCaptureSwitch); it leaves again when the Controller stops asking or
// the connection ends.
//
// #193 (Sürüm 14; YH H3, H8): the connection manager starts on the login
// request, before the password is checked. A stranger who knows the ID could
// make the icon appear (and take the focus) with wrong passwords. Now the
// window starts hidden and shows only once a connection is authorized (or
// waits for "Kabul et" when the approve mode allows clicking,
// [senseCmMayShow]); on Windows it never takes the focus by itself
// (WS_EX_NOACTIVATE, shown with SW_SHOWNOACTIVATE) except while the card is
// open (the chat needs the keyboard).

import 'dart:async';
import 'dart:ffi' hide Size;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:ffi/ffi.dart';
import 'package:get/get.dart';
import 'package:win32/win32.dart' as win32;
import 'package:window_manager/window_manager.dart';
import 'package:window_size/window_size.dart' as window_size;

import '../../../common.dart';
import '../../../consts.dart' show kOptionApproveMode;
import '../../../models/platform_model.dart';
import '../../diag_log.dart';
import '../../diag_text.dart';
import '../../window/sense_window_scale.dart';
import 'sense_cm_ended.dart';
import 'sense_cm_geometry.dart';
import 'sense_cm_region.dart';

class SenseCm {
  SenseCm._();

  /// Icon mode on this platform (see [senseCmEnabledOn]).
  static bool get enabled =>
      _enabledOverride ??
      senseCmEnabledOn(
          windows: isWindows,
          macOS: isMacOS,
          compatibleUi: kUseCompatibleUiMode);
  static bool? _enabledOverride;

  @visibleForTesting
  static set enabledForTest(bool? value) => _enabledOverride = value;

  /// The card is open (the window is card sized).
  static final RxBool open = false.obs;

  /// The icon is an edge tab (H3 "Kenara saklı"); null = normal icon.
  static final Rxn<SenseCmEdge> edge = Rxn<SenseCmEdge>();

  /// Connection shown in the card; -1 picks the first one.
  static final RxInt selected = (-1).obs;

  /// When each connection was first seen authorized, for "bağlı · 03:42".
  static final Map<int, DateTime> connectedSince = {};

  static SenseCmAnchor _anchor = SenseCmAnchor.bottomRight;

  /// Corner the open card is pinned to (it grows away from it).
  static SenseCmAnchor get anchor => _anchor;
  static bool _busy = false;

  /// #218: [openPanel] is under way.
  static bool get opening => _opening;
  static bool _opening = false;

  /// True when a chat message for [connId] is on screen right now.
  static bool isShowingChat(int connId) =>
      open.value && (selected.value == connId || selected.value < 0);

  /// Shows the collapsed icon at its remembered place (bottom right first).
  ///
  /// #218: waits for an open or close that is under way. At the start of a connection the card
  /// opened while the icon was being placed, and the window ended up at the other one's size.
  static Future<void> showIcon() async {
    for (var i = 0; _busy && i < 150; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    _busy = true;
    try {
      await _placeIcon();
    } finally {
      _busy = false;
    }
  }

  static Future<void> _placeIcon() async {
    open.value = false;
    edge.value = null;
    senseCmSetNoActivate(true); // #193
    await _prepareMacWindow();
    final screens = await _workAreas();
    final remembered = parseSenseCmPosition(
        bind.mainGetLocalOption(key: kSenseCmPositionOption));
    final area =
        senseCmWorkAreaFor(remembered, screens.map((s) => s.$1).toList());
    if (area != null && remembered != null) {
      final scale = screens.firstWhere((s) => s.$1 == area).$2;
      final size = kSenseCmIconSize * scale;
      await _setBounds(clampSenseCmRect(
          Rect.fromLTWH(remembered.dx, remembered.dy, size.width, size.height),
          area));
      return;
    }
    final current = await _currentWorkArea(screens);
    if (current == null) {
      await windowManager.setSize(kSenseCmIconSize);
      return;
    }
    final (work, scale) = current;
    await _setBounds(senseCmDefaultIconRect(
        work, kSenseCmIconSize * scale, kSenseCmMargin * scale));
  }

  /// Opens the card out of the icon (from the edge tab it opens beside the
  /// icon's way back).
  static Future<void> openPanel() async {
    if (open.value || _busy || _opening) return;
    _opening = true;
    try {
      await _openPanel();
    } finally {
      _opening = false;
    }
  }

  static Future<void> _openPanel() async {
    // #193: the card (auto-open for a waiting login, "Bağlantı sona erdi") never comes up for a
    // login that is still being checked or was refused: no window, no focus.
    if (!senseCmMayShow(
        gFFI.serverModel.clients
            .map((c) => (authorized: c.authorized, disconnected: c.disconnected)),
        canAccept: _senseCmCanAccept())) {
      return;
    }
    if (edge.value != null) await restoreFromEdge();
    _busy = true;
    senseUiPopup('host.card', open: true);
    try {
      final info = await _windowInfo();
      if (info != null) {
        final (frame, area, scale) = info;
        _anchor = senseCmAnchorFor(frame, area);
        open.value = true;
        await _setBounds(senseCmPanelRect(
            frame, kSenseCmPanelSize * scale, area, _anchor));
      } else {
        open.value = true;
        await windowManager.setSize(kSenseCmPanelSize);
      }
      // #193: the open card takes the keyboard (chat); the icon never does.
      senseCmSetNoActivate(false);
      await windowManager.focus();
    } finally {
      _busy = false;
    }
  }

  /// "–": closes the card, the icon stays where the card was opened.
  static Future<void> closePanel() async {
    if (!open.value || _busy) return;
    _busy = true;
    senseUiPopup('host.card', open: false);
    try {
      open.value = false;
      senseCmSetNoActivate(true); // #193: the icon never takes the keyboard.
      final info = await _windowInfo();
      if (info != null) {
        final (frame, area, scale) = info;
        final rect = senseCmIconRectFromPanel(
            frame, kSenseCmIconSize * scale, area, _anchor);
        await _setBounds(rect);
        _remember(rect.topLeft);
      } else {
        await windowManager.setSize(kSenseCmIconSize);
      }
    } finally {
      _busy = false;
    }
  }

  static Future<void> toggle() => open.value ? closePanel() : openPanel();

  /// #101: when every connection ended (null while one is live).
  static final Rxn<DateTime> endedAt = Rxn<DateTime>();
  static final SenseCmEndedCloser _ended = SenseCmEndedCloser();

  /// #101: every connection has ended. The card opens with "Bağlantı sona erdi"
  /// and the window closes by itself after [kSenseCmEndedLinger], whatever the
  /// card does meanwhile (#107: open, icon or edge tab, clicks included).
  static void onAllEnded() {
    // #151, #172: whatever was asked, the card leaves the picture again.
    unawaited(syncCapture(inPicture: false, why: 'ended'));
    if (!_ended.start(() => unawaited(_closeAfterEnd()))) return;
    endedAt.value = DateTime.now();
    senseUiEvent('cm.ended', {'closeInS': kSenseCmEndedLinger.inSeconds});
    if (!open.value) unawaited(openPanel());
  }

  /// #107: the window was shown again (ServerModel does this every 0.5 s while
  /// the list is not empty). Only a live connection stops the countdown.
  static void onClientsShown(Iterable<bool> disconnected) {
    if (_ended.onClients(disconnected)) {
      endedAt.value = null;
      senseUiEvent('cm.ended', {'cancelled': 'new connection'});
    }
  }

  /// Stops the countdown (tests; a new connection goes via [onClientsShown]).
  static void cancelEnded() {
    _ended.cancel();
    endedAt.value = null;
  }

  /// Seconds left on the "Bağlantı sona erdi" card; null when not closing.
  static int? endedSecondsLeft(DateTime now) {
    final at = endedAt.value;
    return at == null ? null : senseCmEndedSecondsLeft(at, now);
  }

  /// Same as the card's "Kapat": drop the ended connections, then close the
  /// window once none is left (the CM process ends with it).
  static Future<void> _closeAfterEnd() async {
    endedAt.value = null;
    try {
      final clients = gFFI.serverModel.clients;
      if (!senseCmAllEnded(clients.map((c) => c.disconnected))) {
        senseUiEvent('cm.closed', {'reason': 'ended', 'skipped': 'live'});
        return;
      }
      for (final id in clients.map((c) => c.id).toList()) {
        await bind.cmRemoveDisconnectedConnection(connId: id);
      }
      final left = await bind.cmGetClientsLength();
      if (left == 0) {
        senseUiEvent('cm.closed', {'reason': 'ended'});
        await windowManager.close();
      } else {
        senseUiEvent('cm.closed', {'reason': 'ended', 'skipped': 'left=$left'});
      }
    } catch (e) {
      senseUiEvent('cm.closed', {'reason': 'ended', 'error': '${e.runtimeType}'});
      debugPrint('Sense CM: closing after the end failed: $e');
    }
  }

  /// Called after the user dragged the window. Dropped at the left or right
  /// edge, the icon becomes the edge tab.
  static Future<void> onMoved() async {
    if (open.value || _busy || edge.value != null) return;
    final info = await _windowInfo();
    if (info == null) return;
    final (frame, area, scale) = info;
    final side = senseCmEdgeFor(frame, area, kSenseCmEdgeSnap * scale);
    if (side == null) {
      _remember(frame.topLeft);
      return;
    }
    _busy = true;
    try {
      final tab = senseCmEdgeRect(frame, area, side, kSenseCmEdgeSize * scale,
          kSenseCmEdgeTopShift * scale);
      edge.value = side;
      senseUiEvent('cm.edge', {'side': side.name, 'hidden': true});
      await _setBounds(tab);
      // The next connection shows the icon where the tab gives it back.
      _remember(senseCmIconFromEdge(tab, area, side, kSenseCmIconSize * scale,
              kSenseCmEdgeInset * scale, kSenseCmEdgeTopShift * scale)
          .topLeft);
    } finally {
      _busy = false;
    }
  }

  /// The edge tab was pressed: the icon comes back beside the edge.
  static Future<void> restoreFromEdge() async {
    final side = edge.value;
    if (side == null || _busy) return;
    _busy = true;
    try {
      final info = await _windowInfo();
      edge.value = null;
      senseUiEvent('cm.edge', {'side': side.name, 'hidden': false});
      if (info == null) {
        await windowManager.setSize(kSenseCmIconSize);
        return;
      }
      final (frame, area, scale) = info;
      final rect = senseCmIconFromEdge(frame, area, side,
          kSenseCmIconSize * scale, kSenseCmEdgeInset * scale,
          kSenseCmEdgeTopShift * scale);
      await _setBounds(rect);
      _remember(rect.topLeft);
    } finally {
      _busy = false;
    }
  }

  static void _remember(Offset topLeft) {
    bind.mainSetLocalOption(
        key: kSenseCmPositionOption, value: formatSenseCmPosition(topLeft));
  }

  static const _macHostChannel = MethodChannel('org.rustdesk.rustdesk/host');

  /// Sense Remote (macOS): what makes the RustDesk window an icon there.
  /// Runs every time the icon is shown; each call only sets a window flag.
  static Future<void> _prepareMacWindow() async {
    if (!isMacOS) return;
    try {
      // A 64 pt window has no room for the close/minimize/zoom buttons, and
      // the icon must not be minimized away during a connection.
      await windowManager.setTitleBarStyle(TitleBarStyle.hidden,
          windowButtonVisibility: false);
      await windowManager.setMinimizable(false);
      // The system shadow would draw a frame around the transparent window.
      await windowManager.setHasShadow(false);
      // Every Space, and above full screen apps (the process is an accessory
      // app by now: showCmWindow hides the Dock icon first).
      await windowManager.setVisibleOnAllWorkspaces(true,
          visibleOnFullScreen: true);
      // Flutter paints black behind the widgets on macOS; clear it so no
      // black square shows around the rounded icon (design review T3-4).
      await _macHostChannel.invokeMethod('senseCmClearBackground');
      // #109: on the Host's screen, not in the Controller's picture.
      await _excludeMacFromCapture();
    } catch (e) {
      debugPrint('Sense CM: macOS window setup failed: $e');
    }
  }

  static bool _macCaptureDone = false;

  /// #151, #172: in or out of the Controller's picture (out by default, #109).
  static final SenseCmCaptureSwitch capture = SenseCmCaptureSwitch(_applyCapture);

  /// #151, #172: the card goes into the picture while the Controller asked
  /// ("Karşı tarafın sohbet penceresini göster") and leaves it when it stops
  /// asking or the connection ends. Only a change touches the window; it goes
  /// into the record as `cm.capture` (`excluded`, `why`).
  static Future<void> syncCapture(
      {required bool inPicture, required String why}) async {
    if (!enabled) return;
    final fields = await capture.set(inPicture: inPicture, why: why);
    if (fields != null) senseUiEvent('cm.capture', fields);
  }

  static Future<bool> _applyCapture(bool excluded) async {
    if (isWindows) {
      final (done, error) = senseCmSetCaptureExcluded(excluded);
      if (!done) debugPrint('Sense CM: capture affinity error $error');
      return done;
    }
    if (isMacOS) {
      try {
        return await _macHostChannel.invokeMethod<bool>(
                'senseCmSetCaptureExcluded', {'excluded': excluded}) ==
            true;
      } catch (e) {
        debugPrint('Sense CM: macOS capture switch failed: $e');
        return false;
      }
    }
    return false;
  }

  /// #109 (macOS): `sharingType = .none` on the CM window, once per start.
  static Future<void> _excludeMacFromCapture() async {
    if (_macCaptureDone) return;
    _macCaptureDone = true;
    try {
      final done =
          await _macHostChannel.invokeMethod<bool>('senseCmExcludeFromCapture');
      senseUiEvent('cm.capture', {'excluded': done == true});
    } catch (e) {
      senseUiEvent('cm.capture', {'excluded': false, 'error': '${e.runtimeType}'});
    }
  }

  /// Windows (#99): frameless window, no system border or rounded corners.
  /// #107: a popup window, so the icon is really 64 × 64 (see
  /// senseCmPopupStyle). #109: left out of screen capture (Controller), still
  /// on the Host's screen. Runs before the first bounds are set (startup).
  static Future<void> _prepareWindowsWindow() async {
    if (!isWindows) return;
    try {
      await windowManager.setAsFrameless();
      await windowManager.setHasShadow(false);
      senseCmPlainFrame();
      senseCmSetNoActivate(true); // #193
      final popup = senseCmPopupFrame();
      final (excluded, error) = senseCmExcludeFromCapture();
      senseUiEvent('cm.capture', {
        'excluded': excluded,
        if (!excluded) 'error': error,
        'popup': popup,
      });
    } catch (e) {
      debugPrint('Sense CM: Windows window setup failed: $e');
    }
  }

  static Future<void> _setBounds(Rect rect) async {
    // Window sizes below the system minimum track size get clamped by
    // Windows; the window manager reports this minimum instead. On macOS
    // `rect` is in points and the pixel ratio is not used at all.
    await windowManager.setMinimumSize(kSenseCmEdgeSize);
    // #107: a caption would hold the icon at 136 px wide (SM_CXMIN).
    if (isWindows) senseCmPopupFrame();
    await windowManager.setBounds(rect, ignoreDevicePixelRatio: true);
    await _settleBounds(rect);
    _applyRegion(rect);
    await _settleView(rect);
  }

  static String get _mode =>
      open.value ? 'card' : (edge.value != null ? 'edge' : 'icon');

  /// Windows (#99): after the resizes, the Flutter view presents a frame at
  /// the final size (a stretched old frame was the squeezed card), and the
  /// asked-for / real window size, client and view size, DPI, monitor and the
  /// Flutter drawing size go into the record, so a device run proves it.
  static Future<void> _settleView(Rect want) async {
    if (!isWindows) return;
    try {
      final before = senseCmWindowMetrics();
      await senseCmRefreshFlutterView();
      await _nextFrame();
      final after = senseCmWindowMetrics();
      final view = WidgetsBinding.instance.platformDispatcher.views.first;
      final info = await window_size.getWindowInfo();
      final screen = info.screen;
      senseUiEvent('cm.window', {
        'mode': _mode,
        'want': senseUiRect(want.left, want.top, want.width, want.height),
        if (after != null) ...{
          'got': senseUiRect(after.window.left, after.window.top,
              after.window.width, after.window.height),
          'client': senseUiSize(after.client.width, after.client.height),
          'view': senseUiSize(after.view.width, after.view.height),
          'dpi': after.dpi,
        },
        if (before != null)
          'viewBefore': senseUiSize(before.view.width, before.view.height),
        'flutter':
            senseUiSize(view.physicalSize.width, view.physicalSize.height),
        'dpr': view.devicePixelRatio.toStringAsFixed(2),
        'scale': info.scaleFactor.toStringAsFixed(2),
        if (screen != null) ...{
          'monitor': senseUiRect(screen.frame.left, screen.frame.top,
              screen.frame.width, screen.frame.height),
          'monitorScale': screen.scaleFactor.toStringAsFixed(2),
        },
        'match': after == null
            ? '-'
            : senseViewMatches(
                want: want,
                window: after.window,
                client: after.client,
                flutter: view.physicalSize),
      });
    } catch (e) {
      debugPrint('Sense CM: view check failed: $e');
    }
  }

  /// The next frame (or a short wait when none comes, e.g. hidden window).
  static Future<void> _nextFrame() async {
    WidgetsBinding.instance.scheduleFrame();
    await WidgetsBinding.instance.endOfFrame
        .timeout(const Duration(milliseconds: 300), onTimeout: () {});
  }

  /// Every monitor once per start, for the record (#99: 3 monitors, mixed DPI).
  static Future<void> _logScreens() async {
    if (!isWindows) return;
    try {
      final list = await window_size.getScreenList();
      for (var i = 0; i < list.length; i++) {
        final s = list[i];
        senseUiEvent('cm.screen', {
          'n': i,
          'frame': senseUiRect(
              s.frame.left, s.frame.top, s.frame.width, s.frame.height),
          'work': senseUiRect(s.visibleFrame.left, s.visibleFrame.top,
              s.visibleFrame.width, s.visibleFrame.height),
          'scale': s.scaleFactor.toStringAsFixed(2),
        });
      }
    } catch (e) {
      debugPrint('Sense CM: screen record failed: $e');
    }
  }

  /// Windows (S7, #88): a window moved to a monitor with another scale is resized by the
  /// system to that scale (WM_DPICHANGED), so the card ended up at the wrong size with the
  /// Flutter surface still at the old one. The bounds are read back and set again (now on the
  /// right monitor, the system leaves the size alone) until they are the asked-for ones.
  static Future<void> _settleBounds(Rect rect) async {
    if (!isWindows) return;
    try {
      for (var i = 0; i < kSenseBoundsRetries; i++) {
        final got = (await window_size.getWindowInfo()).frame;
        if (senseBoundsMatch(rect, got)) return;
        await windowManager.setBounds(rect, ignoreDevicePixelRatio: true);
      }
    } catch (e) {
      debugPrint('Sense CM: bounds check failed: $e');
    }
  }

  /// Windows: clear corners of the icon let clicks through (H3).
  static void _applyRegion(Rect rect) {
    if (!isWindows) return;
    final iconMode = !open.value && edge.value == null;
    final scale = rect.width / kSenseCmIconSize.width;
    senseCmSetWindowRegion(
      width: rect.width.round(),
      height: rect.height.round(),
      radius: iconMode ? kSenseCmIconRegionRadius * scale : null,
    );
  }

  /// (work area, unit scale) of every monitor in window units (physical
  /// pixels on Windows, points on macOS); the primary monitor comes first.
  static Future<List<(Rect, double)>> _workAreas() async {
    try {
      final list = await window_size.getScreenList();
      return senseCmWorkAreas(
          list.map((s) => (s.frame, s.visibleFrame, s.scaleFactor)).toList(),
          macOS: isMacOS);
    } catch (e) {
      debugPrint('Sense CM: screen list failed: $e');
      return [];
    }
  }

  /// First start: the primary monitor; without a screen list, the monitor
  /// the window is on.
  static Future<(Rect, double)?> _currentWorkArea(
      List<(Rect, double)> screens) async {
    if (screens.isNotEmpty) return screens.first;
    final info = await _windowInfo();
    return info == null ? null : (info.$2, info.$3);
  }

  /// (window frame, work area of its monitor, unit scale), window units.
  static Future<(Rect, Rect, double)?> _windowInfo() async {
    try {
      final window = await window_size.getWindowInfo();
      final screen = window.screen;
      if (screen == null) return null;
      if (isMacOS) {
        // Sense Remote: see senseCmMacTopOffset.
        final offset = senseCmMacTopOffset(
            (await window_size.getScreenList()).map((s) => s.frame).toList());
        return (
          senseCmMacRect(window.frame, offset),
          senseCmMacRect(screen.visibleFrame, offset),
          1.0
        );
      }
      return (window.frame, screen.visibleFrame, window.scaleFactor);
    } catch (e) {
      debugPrint('Sense CM: window info failed: $e');
      return null;
    }
  }
}

/// Sense Remote: the Host-side connection window in icon mode (`showCmWindow` in main.dart).
/// The small icon at its remembered place (bottom right first), always on top and off the
/// task bar. Returns whether the window is ready to show again.
Future<bool> senseCmShowWindow(
    {required bool isStartup,
    required bool readyToShow,
    required WindowOptions Function(Size size) startupOptions}) async {
  // #101/#107: a new connection while the "Bağlantı sona erdi" card was up.
  // Only a live connection stops the countdown: this runs every 0.5 s while
  // ended connections are still in the list (ServerModel's check).
  SenseCm.onClientsShown(gFFI.serverModel.clients.map((c) => c.disconnected));
  // #193: nothing on the Host's screen until a connection is authorized (or waits for a click).
  final mayShow = senseCmMayShow(
      gFFI.serverModel.clients.map((c) => (authorized: c.authorized, disconnected: c.disconnected)),
      canAccept: _senseCmCanAccept());
  if (isStartup) {
    WindowOptions windowOptions = startupOptions(kSenseCmIconSize);
    // #193: transparent and hidden from the first frame (the runner may show it by itself).
    await windowManager.setOpacity(0);
    await windowManager.waitUntilReadyToShow(windowOptions, null);
    await SenseCm._prepareWindowsWindow();
    await SenseCm._logScreens();
    bind.mainHideDock();
    await windowManager.setSkipTaskbar(true);
    await windowManager.hide();
    senseUiEvent('cm.window', {'hidden_start': true});
    if (mayShow) await _senseCmShowQuietly();
    return true;
  } else if (readyToShow) {
    if (!mayShow) return readyToShow;
    if (await windowManager.getOpacity() != 1 ||
        !await windowManager.isVisible()) {
      await _senseCmShowQuietly();
    } else if (await windowManager.isMinimized()) {
      // "Show desktop" and similar must not take the icon away.
      await windowManager.restore();
    }
  }
  return readyToShow;
}

/// #193: the approve mode lets the Host user click "Kabul et" ('click' or both, '' in RustDesk).
/// Unreadable: password only (nothing shows before the password is right).
bool _senseCmCanAccept() {
  try {
    return bind.mainGetOptionSync(key: kOptionApproveMode) != 'password';
  } catch (_) {
    return false;
  }
}

/// #193 (YH H3, H8): pure — the Host-side icon may be on screen. Only for an authorized
/// connection (also after it ended: the "Bağlantı sona erdi" card), or for one waiting for
/// "Kabul et" when the approve mode allows clicking ([canAccept]). A login that is still being
/// checked (wrong password attempts) shows nothing.
bool senseCmMayShow(Iterable<({bool authorized, bool disconnected})> clients,
    {required bool canAccept}) {
  for (final c in clients) {
    if (c.authorized) return true;
    if (canAccept && !c.disconnected) return true;
  }
  return false;
}

/// #193: icon at its place, opaque, on top — without taking the focus (Windows).
Future<void> _senseCmShowQuietly() async {
  await SenseCm.showIcon();
  await windowManager.setOpacity(1);
  if (isWindows && senseCmShowNoActivate()) {
    senseUiEvent('cm.window', {'shown': 'noactivate'});
    return;
  }
  await windowManager.show();
  await windowManager.setAlwaysOnTop(true);
  senseUiEvent('cm.window', {'shown': 'plain'});
}

// --- #193: Windows window that does not take the focus ---------------------

typedef _GetLongC = IntPtr Function(IntPtr, Int32);
typedef _GetLongD = int Function(int, int);
typedef _SetLongC = IntPtr Function(IntPtr, Int32, IntPtr);
typedef _SetLongD = int Function(int, int, int);
final _cmGetWindowLongPtr = DynamicLibrary.open('user32.dll')
    .lookupFunction<_GetLongC, _GetLongD>('GetWindowLongPtrW');
final _cmSetWindowLongPtr = DynamicLibrary.open('user32.dll')
    .lookupFunction<_SetLongC, _SetLongD>('SetWindowLongPtrW');

const int _kGwlExStyle = -20;

/// WS_EX_NOACTIVATE: a click does not make the window the foreground window.
const int kSenseWsExNoActivate = 0x08000000;

/// WS_EX_TRANSPARENT: set by the server process for a moment while the Controller uses the mouse
/// (#218, src/sense/click_through.rs).
const int kSenseWsExTransparent = 0x00000020;

/// Pure: [exStyle] with or without WS_EX_NOACTIVATE. The server's momentary WS_EX_TRANSPARENT is
/// never written back, or the person at the Host could no longer click the card.
int senseCmNoActivateStyle(int exStyle, bool on) {
  final base = exStyle & ~kSenseWsExTransparent;
  return on ? (base | kSenseWsExNoActivate) : (base & ~kSenseWsExNoActivate);
}

int _cmHwnd = 0;

/// The runner window of this (CM) process.
int _cmOwnWindow() {
  if (_cmHwnd != 0 && win32.IsWindow(_cmHwnd) != 0) return _cmHwnd;
  _cmHwnd = 0;
  final cls = 'FLUTTER_RUNNER_WIN32_WINDOW'.toNativeUtf16();
  final pid = calloc<Uint32>();
  try {
    final me = win32.GetCurrentProcessId();
    var hwnd = win32.FindWindowEx(0, 0, cls, nullptr);
    while (hwnd != 0) {
      win32.GetWindowThreadProcessId(hwnd, pid);
      if (pid.value == me) {
        _cmHwnd = hwnd;
        break;
      }
      hwnd = win32.FindWindowEx(0, hwnd, cls, nullptr);
    }
  } finally {
    calloc.free(pid);
    calloc.free(cls);
  }
  return _cmHwnd;
}

/// Sets or clears WS_EX_NOACTIVATE (Windows; elsewhere nothing). False when it could not.
bool senseCmSetNoActivate(bool on) {
  if (!isWindows) return false;
  try {
    final hwnd = _cmOwnWindow();
    if (hwnd == 0) return false;
    final old = _cmGetWindowLongPtr(hwnd, _kGwlExStyle) & 0xFFFFFFFF;
    final want = senseCmNoActivateStyle(old, on);
    if (want != old) _cmSetWindowLongPtr(hwnd, _kGwlExStyle, want);
    return true;
  } catch (e) {
    debugPrint('Sense CM: no-activate style failed: $e');
    return false;
  }
}

/// Shows the window on top without activating it (SW_SHOWNOACTIVATE, HWND_TOPMOST with
/// SWP_NOACTIVATE). False when the window is not found (the caller shows it the plain way).
bool senseCmShowNoActivate() {
  try {
    final hwnd = _cmOwnWindow();
    if (hwnd == 0) return false;
    senseCmSetNoActivate(true);
    const swShowNoActivate = 4;
    win32.ShowWindow(hwnd, swShowNoActivate);
    // HWND_TOPMOST = -1; SWP_NOSIZE | SWP_NOMOVE | SWP_NOACTIVATE | SWP_SHOWWINDOW
    const flags = 0x0001 | 0x0002 | 0x0010 | 0x0040;
    win32.SetWindowPos(hwnd, -1, 0, 0, 0, 0, flags);
    return true;
  } catch (e) {
    debugPrint('Sense CM: quiet show failed: $e');
    return false;
  }
}

/// #151, #172: whether the card is left out of screen capture. Starts out
/// (#109: the window is excluded when it is prepared); [set] only calls the
/// window when the wish changes. A failed call is recorded as it really is:
/// a failed "put in" leaves the card out, a failed "leave out" (Windows before
/// 10 2004) leaves it in, as #109 always did there.
class SenseCmCaptureSwitch {
  SenseCmCaptureSwitch(this._apply);

  final Future<bool> Function(bool excluded) _apply;
  bool _wantExcluded = true;

  /// What was last asked of the window (true = out of the picture).
  bool get wantExcluded => _wantExcluded;

  /// Returns the `cm.capture` record fields when the window was asked to
  /// change, null when nothing changed.
  Future<Map<String, Object?>?> set(
      {required bool inPicture, required String why}) async {
    final want = !inPicture;
    if (want == _wantExcluded) return null;
    _wantExcluded = want;
    final done = await _apply(want);
    return {'excluded': done ? want : !want, 'why': why, if (!done) 'failed': true};
  }
}
