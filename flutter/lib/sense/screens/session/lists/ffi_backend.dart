// Sense Remote: the session backend over the RustDesk session (TK9 §3). Every list item
// calls the same RustDesk function as the stock menu it replaces; the conditions are in
// rules.dart. Differences from the stock menus, all on purpose:
//  - no dialog where Sense has an in-place step: restart asks in the list (T7), the
//    keyboard type and trackpad speed are set in the list (no chooser / dialog windows),
//    custom quality is set in the list (no custom quality dialog);
//  - ghost mode never opens a window (S9-b): a short note next to the button instead;
//  - Bitir closes without the note window (decision 4).
// Sürüm 9 (Paket L): View camera, Terminal as administrator, Always connect via relay, the
// drawing settings (texture / D3D) and the custom resolution call the same RustDesk
// functions as the peer card, the settings page and the resolution menu.
import 'package:flutter_hbb/sense/screens/session/sense_swap_key_default.dart';
import 'dart:async';
import 'dart:io' show Directory;
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';

import '../../../../common.dart';
import '../../../../common/shared_state.dart';
import '../../../../common/widgets/dialog.dart' show showRequestElevationDialog, showAuditDialog;
import '../../../../common/widgets/keyboard_shortcuts/display.dart';
import '../../../../common/widgets/keyboard_shortcuts/shortcut_constants.dart' show kShortcutLocalConfigKey;
import '../../../../common/widgets/toolbar.dart'
    show TToggleMenu, allowDisplaySwitchInPrivacyMode, toolbarPrivacyMode;
import '../../../../consts.dart';
import '../../../diag_log.dart';
import '../../../components/popup_host.dart' show SensePopupHost;
import '../../../strings/terminal.dart' show SenseTerminalStrings;
import '../../terminal/terminal_admin.dart' show senseRequestAdminTerminal;
import '../bar/session_popups.dart' show SenseSessionPopups;
import '../popups/terminal/terminal_popup.dart' show senseShowTerminalPopup, SenseTerminalPopup;
import '../popups/note/note_popup.dart' show senseEndWithNote, senseAddNote;
import '../../../../desktop/widgets/kb_layout_type_chooser.dart' show KBLayoutType;
import '../../../../desktop/widgets/remote_toolbar.dart' show ScreenAdjustor, ToolbarState;
import '../../../../models/model.dart';
import '../../../../models/platform_model.dart';
import '../../../../models/shortcut_model.dart';
import '../../../../models/state_model.dart' show stateGlobal;
import '../../../../utils/scale.dart' show getSessionCustomScalePercent;
import '../../../strings/session.dart';
import '../../../tokens/sense_tokens.dart' show SenseSizes;
import '../data/frame_rate.dart';
import '../data/account_view_prefs.dart';
import '../data/grants.dart';
import '../data/peer_status.dart' show SensePeerStatusFeed;
import '../data/session_state.dart';
import '../layers/layer_controller.dart' show SenseLayerController;
import '../sense_remote_window.dart' show SenseAutoGhost, senseGhostToggle;
import '../session_shortcuts.dart' show SenseSessionShortcuts;
import '../record_notice.dart' show senseOpenRecordFolder;
import 'backend.dart';
import 'favorites/favorites_ffi.dart';
import 'favorites/favorites_list.dart';
import 'rules.dart';
import '../../shared/call/call_hub.dart' show SenseCallRegistry;

/// Platform addition a peer sends when it can show its cameras (RustDesk server,
/// Windows and Linux only).
const String kSensePlatformAdditionsSupportViewCamera = 'support_view_camera';

/// The six read-only shortcut rows of O5 and their RustDesk actions.
const List<(String, String)> kSenseShortcutRows = [
  (kShortcutActionToggleFullscreen, SenseSessionStrings.scFullscreen),
  (kShortcutActionToggleToolbar, SenseSessionStrings.scToolbar),
  (kShortcutActionSwitchDisplayNext, SenseSessionStrings.scNextScreen),
  (kShortcutActionSendCtrlAltDel, SenseSessionStrings.scCtrlAltDel),
  (kShortcutActionScreenshot, SenseSessionStrings.scScreenshot),
  (kShortcutActionCloseTab, SenseSessionStrings.scEnd),
];

/// "Ctrl+Alt+Shift+Enter" for a binding map (`{mods:[…], key:…}`), as RustDesk shows it.
String senseShortcutText(Map<String, Object?> binding, {required bool mac}) {
  final mods = binding['mods'] is List ? (binding['mods'] as List).whereType<String>().toList() : const <String>[];
  final parts = <String>[];
  for (final m in ['primary', 'ctrl', 'alt', 'shift']) {
    if (!mods.contains(m)) continue;
    parts.add(switch (m) {
      'primary' => mac ? 'Cmd' : 'Ctrl',
      'ctrl' => 'Ctrl',
      'alt' => mac ? 'Option' : 'Alt',
      _ => 'Shift',
    });
  }
  final key = (binding['key'] ?? '').toString();
  parts.add(switch (key) {
    'delete' => 'Del',
    'enter' => 'Enter',
    // Words, not arrow glyphs: Poppins has none (G1).
    'arrow_left' => 'Sol',
    'arrow_right' => 'Sağ',
    'arrow_up' => 'Yukarı',
    'arrow_down' => 'Aşağı',
    _ => key.startsWith('digit') ? key.substring(5) : key.toUpperCase(),
  });
  return parts.join('+');
}

class SenseFfiSessionBackend extends SenseSessionBackend {
  SenseFfiSessionBackend({
    required this.ffi,
    required this.toolbarState,
    required this.contextOf,
    this.phone = false,
  }) {
    _signals = SenseSessionEvents.of(ffi.id);
    _listen();
    // Sürüm 14 (7a, K186): Ctrl+Alt+Shift+Q / +C take the Sense way (Bitir with the note step,
    // the Sense chat), not RustDesk's tab close and floating chat.
    if (!phone) SenseSessionShortcuts.bind(ffi, end: end, chat: _toggleChat);
  }

  /// Sürüm 14 (K186): Ctrl+Alt+Shift+C opens / closes the Sense chat of this connection.
  void _toggleChat() {
    final chat = ffi.chatModel.senseChat;
    if (chat == null) return;
    if (chat.isOpen) {
      chat.minimize();
    } else {
      chat.open();
    }
  }

  final FFI ffi;
  final ToolbarState toolbarState;

  /// The iPhone's session page (sense/mobile/session): it has no bar, window or key bindings,
  /// always fits the picture, and starts ghost mode itself.
  final bool phone;

  /// A context under the window's navigator (dialogs that stay: elevation, note; new
  /// connection windows).
  final BuildContext Function() contextOf;

  late final SenseSessionSignals _signals;
  final List<Worker> _workers = [];
  bool _disposed = false;

  // Async values held after [refresh].
  String _viewStyle = SenseRd.viewAdaptive;
  String _imageQuality = SenseRd.qualityBalanced;
  String _scrollStyle = SenseRd.scrollAuto;
  String _keyboardMode = SenseRd.modeMap;
  String _codec = 'auto';
  List<String> _codecs = const ['auto'];
  int _customScale = 100;
  int _customQuality = 50;
  int _customFps = 30;
  bool _publicRelay = false;
  bool _localMultiScreens = false;
  bool _canAdjust = false;
  bool _forceRelay = false;

  /// U169: quality, scaling and key bindings follow the person's account.
  SenseAccountViewPrefs account = const SenseAccountViewPrefs();
  bool _accountApplied = false;

  late final ScreenAdjustor _adjustor =
      ScreenAdjustor(id: ffi.id, ffi: ffi, cbExitFullscreen: () => stateGlobal.setFullscreen(false));

  SessionID get _sid => ffi.sessionId;
  PeerInfo get _pi => ffi.ffiModel.pi;
  FfiModel get _m => ffi.ffiModel;

  void _notify() {
    if (_disposed) return;
    _syncFavorites();
    notifyListeners();
  }

  void _listen() {
    _m.addListener(_notify);
    if (!phone) {
      ffi.qualityMonitorModel.addListener(_onQuality);
      ffi.qualityMonitorModel.addListener(_notify);
      // O1 "%N ölçekte" follows the canvas.
      ffi.canvasModel.addListener(_notify);
    }
    ffi.recordingModel.addListener(_notify);
    _signals.addListener(_notify);
    void watch(RxInterface<Object?> rx) => _workers.add(ever(rx, (_) => _notify()));
    watch(_pi.isSet);
    watch(_pi.displaysCount);
    watch(stateGlobal.fullscreen);
    if (!phone) _workers.add(ever(toolbarState.hide, (_) => syncInset()));
    watch(toolbarState.hide);
    if (!phone) _workers.add(ever(_pi.isSet, (_) => syncInset()));
    // Sürüm 14 (7a, #169, K184): the account's quality, scale and key bindings are put in the
    // session as soon as it is ready, not when a list is opened for the first time.
    _workers.add(ever(_pi.isSet, (_) => _applyAccountOnce()));
    _applyAccountOnce();
    watch(ffi.inputModel.relativeMouseMode);
    // Karar #95: ghost mode opens by itself when the first image arrives.
    if (!phone) {
      _workers.add(ever(_m.waitForFirstImage, (_) => _autoGhostOnImage()));
      _autoGhostOnImage();
    }
    for (final find in <RxInterface<Object?> Function()>[
      () => PrivacyModeState.find(ffi.id),
      () => BlockInputState.find(ffi.id),
      () => CurrentDisplayState.find(ffi.id),
      () => ShowRemoteCursorState.find(ffi.id),
    ]) {
      try {
        watch(find());
      } catch (_) {
        // Not registered yet for this peer; the model listener covers the change.
      }
    }
  }

  @override
  void dispose() {
    _disposed = true;
    if (!phone) SenseSessionShortcuts.unbind(ffi);
    _m.removeListener(_notify);
    ffi.qualityMonitorModel.removeListener(_onQuality);
    ffi.qualityMonitorModel.removeListener(_notify);
    _feed?.removeListener(_publishFrame);
    ffi.recordingModel.removeListener(_notify);
    ffi.canvasModel.removeListener(_notify);
    _signals.removeListener(_notify);
    for (final w in _workers) {
      w.dispose();
    }
    _disposeFavorites();
    super.dispose();
  }

  bool _toggleOpt(String option) => bind.sessionGetToggleOptionSync(sessionId: _sid, arg: option);

  Future<void> _flip(String option) async {
    await bind.sessionToggleOption(sessionId: _sid, value: option);
    _notify();
  }

  void _set(String option, bool v) {
    if (_toggleOpt(option) != v) _flip(option);
  }

  T _try<T>(T Function() f, T fallback) {
    try {
      return f();
    } catch (_) {
      return fallback;
    }
  }

  // ---- Session ----
  @override
  String get peerId => ffi.id;

  @override
  String get peerName {
    final alias = _try(() => bind.mainGetPeerOptionSync(id: ffi.id, key: 'alias'), '');
    if (alias.isNotEmpty) return alias;
    return _pi.hostname.isNotEmpty ? _pi.hostname : ffi.id;
  }

  @override
  bool get ready => _pi.isSet.isTrue;

  SensePeerOs get _os => switch (_pi.platform) {
        kPeerPlatformWindows => SensePeerOs.windows,
        kPeerPlatformMacOS => SensePeerOs.mac,
        kPeerPlatformLinux => SensePeerOs.linux,
        kPeerPlatformAndroid => SensePeerOs.android,
        _ => SensePeerOs.other,
      };

  bool get _fileClipboard {
    final old = versionCmp(_pi.version, '1.2.4') < 0 && isWindows && _pi.platform == kPeerPlatformWindows;
    final now = versionCmp(_pi.version, '1.2.4') >= 0 &&
        bind.mainHasFileClipboard() &&
        _pi.platformAdditions.containsKey(kPlatformAdditionsHasFileClipboard);
    return old || now;
  }

  @override
  SensePeerFacts get facts => SensePeerFacts(
        os: _os,
        localMac: isMacOS,
        version: _pi.version,
        defaultConn: ffi.connType == ConnType.defaultConn,
        viewOnly: _m.viewOnly,
        keyboard: _m.keyboard,
        sasEnabled: _pi.sasEnabled,
        deniedPerms: {
          for (final e in _m.permissions.entries)
            if (e.value == false) e.key,
        },
        displaysCount: _pi.displays.length,
        supportMultiDisplay: _pi.isSupportMultiDisplay,
        currentDisplay: _pi.currentDisplay,
        multiUiSession: _try(() => bind.sessionIsMultiUiSession(sessionId: _sid), false),
        localMultiScreens: _localMultiScreens,
        installed: _pi.isInstalled,
        rustDeskIdd: _pi.isRustDeskIdd,
        amyuniIdd: _pi.isAmyuniIdd,
        cursorEmbedded: _pi.cursorEmbedded,
        wayland: _pi.isWayland,
        localWayland: isLinux && _try(() => bind.mainCurrentIsWayland(), false),
        codecFormat: ffi.qualityMonitorModel.data.codecFormat,
        privacyOn: ghostOn,
        resolutionsCount: _pi.resolutions.length,
        virtualResolution: _m.isVirtualDisplayResolution,
        screenshotSupported: isDesktop &&
            _try(() => bind.sessionGetCommonSync(sessionId: _sid, key: 'is_screenshot_supported', param: ''), '') ==
                'true',
        elevationOffered: ffi.elevationModel.showRequestMenu,
        accountDisabled: _try(() => bind.isDisableAccount(), false),
        hideRecordingButton: _try(() => bind.mainGetLocalOption(key: kOptionHideRecordingButton), '') == 'Y',
        recording: ffi.recordingModel.start,
        relativeMouseSupported: ffi.inputModel.isRelativeMouseModeSupported,
        fileClipboard: _fileClipboard,
        audioPerm: _m.permissions['audio'] != false,
        viewCameraSupported: _pi.platformAdditions[kSensePlatformAdditionsSupportViewCamera] == true,
        localWindows: isWindows,
        // Sürüm 14 (G-C2).
        videoCallOn: SenseCallRegistry.videoOn(_sid.toString()),
      );

  @override
  SenseSessionGrants get grants => senseReadSessionGrants();

  // ---- Frame rate (karar #152, data/frame_rate.dart) ----
  final SenseFrameMeter _meter = SenseFrameMeter();
  final Stopwatch _meterClock = Stopwatch()..start();
  int? _drawnFps;
  DateTime? _troubleSince;
  bool _frameCapRead = false;
  SensePeerStatusFeed? _feed;
  Duration? _drawnLoggedAt;

  /// One quality update a second: the frames drawn now, the moving-picture memory, the
  /// trouble clock, and what the connection card reads.
  void _onQuality() {
    if (_disposed) return;
    if (!_frameCapRead && ready) _readFrameCap();
    final decoded = senseParseFps(ffi.qualityMonitorModel.data.fps);
    if (decoded == null) return;
    final screenHz = senseScreenHz();
    final drawn = senseDrawnFps(decoded: decoded, screenHz: screenHz);
    _drawnFps = drawn;
    final base = _linkSample(withMemory: false);
    final state = senseFrameState(base);
    final now = _meterClock.elapsed;
    _meter.add(at: now, fps: drawn, still: state == SenseFrameState.still);
    final trouble = senseLinkHealth(base) == SenseLinkHealth.wavy;
    _troubleSince = trouble ? (_troubleSince ?? DateTime.now()) : null;
    // Decoded and drawn differ (more frames come than this screen refreshes): write it down,
    // at most every ten seconds.
    final logged = _drawnLoggedAt;
    if (state != SenseFrameState.still && drawn != decoded && (logged == null || now - logged >= const Duration(seconds: 10))) {
      _drawnLoggedAt = now;
      senseUiEvent('frame_rate', {'decoded': decoded, 'drawn': drawn, 'ekran_hz': screenHz?.round()});
    }
    _publishFrame();
  }

  /// Reads the session's frame limit once, and the Host's refresh rate (panel status).
  Future<void> _readFrameCap() async {
    _frameCapRead = true;
    final feed = SensePeerStatusFeed.of(ffi.id);
    _feed = feed..addListener(_publishFrame);
    if (feed.data == null && feed.fetchedAt == null) feed.refresh();
    try {
      _imageQuality = await bind.sessionGetImageQuality(sessionId: _sid) ?? _imageQuality;
      final fps = await bind.sessionGetOption(sessionId: _sid, arg: 'custom-fps');
      _customFps = int.tryParse(fps ?? '') ?? _customFps;
    } catch (_) {}
    _publishFrame();
  }

  /// The watched Host display's refresh rate (Hz) from the panel status, when known.
  int? _remoteHz() {
    final ds = _feed?.data?.status.displays;
    if (ds == null || ds.isEmpty) return null;
    final watched = _pi.currentDisplay;
    final d = ds.where((e) => e.index == watched).firstOrNull ??
        ds.where((e) => e.primary == true).firstOrNull ??
        ds.first;
    final hz = d.refreshHz?.round();
    return hz == null || hz <= 0 ? null : hz;
  }

  SenseFrameInfo _frameInfo() {
    final hz = _remoteHz();
    return SenseFrameInfo(
      drawnFps: _drawnFps,
      recentFps: _meter.recent(_meterClock.elapsed),
      reachableFps: senseReachableFps(
          refreshHz: hz?.toDouble(),
          // Sürüm 12 (U168c): same rule as the core (`src/sense/fps_policy.rs`): 60 on a direct link.
          cap: senseSessionFpsCap(
              imageQuality: _imageQuality,
              customFps: _customFps,
              direct: _try(() => ConnectionTypeState.find(ffi.id).direct.value == ConnectionType.strDirect, false))),
      remoteHz: hz,
    );
  }

  void _publishFrame() {
    if (_disposed) return;
    SenseFrameCap.of(ffi.id).value = _frameInfo();
  }

  @override
  SenseLinkSample get link => _linkSample(withMemory: true);

  SenseLinkSample _linkSample({required bool withMemory}) {
    final d = ffi.qualityMonitorModel.data;
    final ct = _try(() => ConnectionTypeState.find(ffi.id), null);
    final path = ct == null || ct.direct.value == kInvalidValueStr
        ? SenseLinkPath.unknown
        : ct.direct.value == ConnectionType.strDirect
            ? SenseLinkPath.direct
            : SenseLinkPath.relay;
    final at = d.lastFrameAt;
    final info = withMemory ? _frameInfo() : null;
    final since = _troubleSince;
    return SenseLinkSample(
      path: path,
      // Karar #152: the rate drawn on this screen (decoded, capped by its refresh rate).
      fps: _drawnFps ?? senseParseFps(d.fps),
      recentFps: info?.recentFps,
      reachableFps: info?.reachableFps,
      remoteHz: info?.remoteHz,
      troubleSecs: withMemory && since != null ? DateTime.now().difference(since).inSeconds : null,
      rttMs: senseParseMs(d.delay),
      lastFrameMs: d.lastFrameMs == null || at == null
          ? null
          : d.lastFrameMs! + DateTime.now().difference(at).inMilliseconds,
      lossPct: d.lossEst,
      // O13: the connection layer decides "Dalgalı" (C4); the T6 limits only without it.
      wavy: SenseLayerController.find(ffi.id)?.wavy.value,
      // Sürüm 12 (FO-A12): "Kesildi · Yeniden bağlanılıyor (N. deneme)" while the link is lost.
      reconnectAttempt: SenseLayerController.find(ffi.id)?.reconnectInfo?.attempt,
      // Sürüm 10 (#110): the logo area opens the link card (minimized weak card, or the
      // same card with the current values while the link is good) — not Ekran bilgisi.
      // Sürüm 12 (#150): looked up on the click, not when the bar was built, so the area
      // is never left disabled because the bar was built before the layer was mounted.
      onRestoreLayer: _openLinkCard,
    );
  }

  /// U169: once per session, the account's quality, scaling and key bindings are put in this
  /// session. With no account store, or nothing set yet, the local values stay as they are.
  Future<void> _applyAccount() async {
    try {
      final a = await account.read();
      if (a == null) return;
      final q = a.quality;
      if (q != null) {
        await bind.sessionSetImageQuality(sessionId: _sid, value: q);
        if (q == kRemoteImageQualityCustom && a.fps != null && showCustomFps) {
          await bind.sessionSetCustomFps(sessionId: _sid, fps: a.fps!);
        }
      }
      final style = phone ? null : a.scale;
      // "Custom scale" has no account value: a custom choice here is not overwritten.
      if (style != null && await bind.sessionGetViewStyle(sessionId: _sid) != SenseRd.viewCustom) {
        await bind.sessionSetViewStyle(sessionId: _sid, value: style);
        await ffi.canvasModel.updateViewStyle();
      }
      final keys = phone ? null : a.bindings;
      if (keys != null) {
        final merged = SenseAccountViewPrefs.mergeBindings(bind.mainGetLocalOption(key: kShortcutLocalConfigKey), keys);
        if (merged != null) {
          await bind.mainSetLocalOption(key: kShortcutLocalConfigKey, value: merged);
          bind.mainReloadKeyboardShortcuts();
        }
      }
    } catch (e) {
      debugPrint('Sense session account prefs: $e');
    }
  }

  /// Sürüm 14 (#186): the connection area opens the connection card, always and only it (a weak
  /// or lost card closed with "×" is that same card). Other closed cards come back only from
  /// the logo's dot (K-2), so `restoreLast` is not called here any more.
  void _openLinkCard() {
    final layer = SenseLayerController.find(ffi.id);
    if (layer == null) return;
    // A second press closes the open card (prototype `p14LinkToggle`).
    if (layer.infoOpen) {
      layer.closeInfo();
    } else {
      layer.openCard();
    }
  }

  /// U169, Sürüm 14 (K184): once per session, when it is ready.
  Future<void> _applyAccountOnce() async {
    if (_disposed || !ready || _accountApplied) return;
    _accountApplied = true;
    await _applyAccount();
    if (!_disposed) await refresh();
  }

  @override
  Future<void> refresh() async {
    if (!ready) return;
    if (!_accountApplied) {
      _accountApplied = true;
      await _applyAccount();
    }
    try {
      _viewStyle = await bind.sessionGetViewStyle(sessionId: _sid) ?? _viewStyle;
      _imageQuality = await bind.sessionGetImageQuality(sessionId: _sid) ?? _imageQuality;
      _scrollStyle = await bind.sessionGetScrollStyle(sessionId: _sid) ?? _scrollStyle;
      _keyboardMode = await bind.sessionGetKeyboardMode(sessionId: _sid) ?? SenseRd.modeLegacy;
      _codec = await bind.sessionGetOption(sessionId: _sid, arg: kOptionCodecPreference) ?? 'auto';
      if (_codec.isEmpty) _codec = 'auto';
      _codecs = _parseCodecs(await bind.sessionAlternativeCodecs(sessionId: _sid));
      _customScale = await getSessionCustomScalePercent(_sid);
      final q = await bind.sessionGetCustomImageQuality(sessionId: _sid);
      if (q != null && q.isNotEmpty) _customQuality = q[0];
      final fps = await bind.sessionGetOption(sessionId: _sid, arg: 'custom-fps');
      _customFps = int.tryParse(fps ?? '') ?? _customFps;
      final direct = _try(() => ConnectionTypeState.find(ffi.id).direct.value == ConnectionType.strDirect, false);
      _publicRelay = await bind.mainIsUsingPublicServer() && !direct;
      if (!phone) {
        _localMultiScreens = (await getScreenRectList()).length > 1;
        _canAdjust = await _adjustor.isWindowCanBeAdjusted();
      }
      _forceRelay =
          option2bool(kOptionForceAlwaysRelay, await bind.sessionGetOption(sessionId: _sid, arg: kOptionForceAlwaysRelay) ?? '');
      KBLayoutType.value = bind.getLocalKbLayoutType();
    } catch (e) {
      debugPrint('Sense session refresh: $e');
    }
    _notify();
  }

  static List<String> _parseCodecs(String raw) {
    try {
      final j = jsonDecode(raw) as Map;
      return [
        'auto',
        if (j['vp8'] == true) 'vp8',
        'vp9',
        if (j['av1'] == true) 'av1',
        if (j['h264'] == true) 'h264',
        if (j['h265'] == true) 'h265',
      ];
    } catch (_) {
      return const ['auto'];
    }
  }

  // ---- Bar ----
  @override
  bool get barHidden => toolbarState.hide.isTrue;

  @override
  void toggleBar() => toolbarState.switchHide(_sid);

  /// The remote screen starts under the tab strip and the bar: tell the canvas, so
  /// "Sığdır" fits the image into what is left (state_model `tabBarHeight`).
  void syncInset() {
    final h = barHidden ? 0.0 : SenseSizes.sessionToolbarHeight;
    if (stateGlobal.senseBarHeight.value != h) stateGlobal.senseBarHeight.value = h;
    if (ready) ffi.canvasModel.updateViewStyle();
  }

  @override
  bool get fullscreen => stateGlobal.fullscreen.isTrue;

  @override
  void toggleFullscreen() => stateGlobal.setFullscreen(!fullscreen);

  /// Decision 4: no note window; the note is in Eylemler › Oturuma not ekle.
  /// Sürüm 11 (O2): the connection ends in every window that shows it (a display in its own
  /// window, "Tüm ekranlarımı kullan"), not only in this one.
  /// Sürüm 12 (FO-A4, FO-A11): "Bitir" goes through the note step of BK — with "Oturum bitince
  /// not sor" on the note popup comes first (Vazgeç keeps the connection); the ended card then
  /// says "Bağlantıyı sen bitirdin". Without the connection layer: the old direct end.
  ///
  /// S21: when a tab closes, another session's "Bitir" and × come to the same place under the
  /// pointer; a press that follows at once was meant for the closed one ([tabClosed]).
  @override
  void end() {
    final closed = _tabClosedAt;
    if (closed != null && DateTime.now().difference(closed) < endHoldAfterTab) return;
    if (SenseLayerController.find(ffi.id) == null) {
      _endAll();
      return;
    }
    senseEndWithNote(
      contextOf(),
      peerId: ffi.id,
      ask: _try(() => mainGetLocalBoolOptionSync(kOptionAllowAskForNoteAtEndOfConnection), false),
      computer: _computerName(),
      popups: SenseSessionPopups.of(ffi.id, ffi).controller,
    );
  }

  static DateTime? _tabClosedAt;

  /// S21: how long "Bitir" and the window's × wait after a tab of this window closed (seen on a
  /// device: the next press came 760 ms after the tab went and ended the live session beside it).
  static const Duration endHoldAfterTab = Duration(milliseconds: 1200);

  /// S21: a tab of this window closed ([SenseSessionTabFrame]).
  static void tabClosed({DateTime? at}) => _tabClosedAt = at ?? DateTime.now();

  /// The computer's name for popups: alias or host name, never the ID (ST 16).
  String _computerName() {
    final alias = _try(() => bind.mainGetPeerOptionSync(id: ffi.id, key: 'alias'), '');
    return alias.isNotEmpty ? alias : _pi.hostname;
  }

  void _endAll() {
    // The other windows are found through this window's session: close it only afterwards.
    bind
        .sessionSenseEndAll(sessionId: ffi.sessionId)
        .catchError((_) {})
        .whenComplete(() => closeConnection(id: ffi.id));
  }

  RxString? get _privacy => _try<RxString?>(() => PrivacyModeState.find(ffi.id), null);

  final SenseAutoGhost _autoGhost = SenseAutoGhost();

  /// Not written to the peer's saved options by us: the next session simply starts
  /// on again (each backend has its own [SenseAutoGhost]).
  void _autoGhostOnImage() {
    if (_disposed || _m.waitForFirstImage.value) return;
    try {
      if (_autoGhost.run(
        start: _m.senseStartSerial,
        ready: ready,
        on: ghostOn,
        available: ghostAvailable,
        needsDisplay1: ghostNeedsDisplay1,
        toggle: senseGhostToggle(_ghostMenus, ghostOn),
      )) {
        senseUiGhost(true, reason: 'session-start');
      }
    } catch (e) {
      debugPrint('Sense ghost auto start: $e'); // never breaks the connection
    }
  }

  @override
  bool get ghostOn => (_privacy?.value ?? '').isNotEmpty;

  List<TToggleMenu> get _ghostMenus {
    final p = _privacy;
    if (p == null) return const [];
    return toolbarPrivacyMode(p, contextOf(), ffi.id, ffi);
  }

  @override
  bool get ghostAvailable {
    if (!ready || (!grants.allows(SenseGrant.privacyMode) && !ghostOn)) return false;
    return senseGhostToggle(_ghostMenus, ghostOn) != null;
  }

  String? get _ghostImpl {
    final impls = _pi.platformAdditions[kPlatformAdditionsSupportedPrivacyModeImpl] as List<dynamic>?;
    if (impls == null) return kPrivacyModeImplMag;
    if (impls.isEmpty) return null;
    return (impls.first as List<dynamic>).first as String;
  }

  @override
  bool get ghostNeedsDisplay1 {
    final impl = _ghostImpl;
    if (impl == null) return false;
    if (allowDisplaySwitchInPrivacyMode(_pi, impl)) return false;
    final multi = _try(() => bind.sessionIsMultiUiSession(sessionId: _sid), false);
    return !(_pi.currentDisplay == 0 && !multi);
  }

  @override
  void toggleGhost() {
    _signals.clearPrivacyNote();
    senseGhostToggle(_ghostMenus, ghostOn)?.call();
  }

  @override
  String? get ghostNote => _signals.privacyNote;

  @override
  int get ghostNoteSerial => _signals.privacySerial;

  @override
  bool get inputLocked => _try(() => BlockInputState.find(ffi.id).value, false);

  @override
  bool get recordingOn => ffi.recordingModel.start;

  // ---- O3 ----
  @override
  List<SenseDisplayRef> get displays => [
        for (var i = 0; i < _pi.displays.length; i++)
          SenseDisplayRef(i,
              primary: _pi.primaryDisplay == i, width: _pi.displays[i].width, height: _pi.displays[i].height),
      ];

  @override
  int get currentDisplay => _pi.currentDisplay;

  /// Same as the stock monitor buttons (separate window when "Her ekranı ayrı pencerede aç").
  @override
  void openDisplay(int i) {
    if (_pi.currentDisplay == i) return;
    senseUiDisplay(from: _pi.currentDisplay == kAllDisplayValue ? 'all' : _pi.currentDisplay, to: i == kAllDisplayValue ? 'all' : i);
    if (individualWindows && i != kAllDisplayValue) {
      openMonitorInNewTabOrWindow(i, ffi.id, _pi);
    } else {
      openMonitorInTheSameTab(i, ffi, _pi);
    }
    _notify();
  }

  @override
  bool get individualWindows =>
      _try(() => bind.sessionGetDisplaysAsIndividualWindows(sessionId: _sid), 'N') == 'Y';

  @override
  void setIndividualWindows(bool v) {
    bind.sessionSetDisplaysAsIndividualWindows(sessionId: _sid, value: v ? 'Y' : 'N');
    _notify();
  }

  @override
  List<SenseResolution> get resolutions => [for (final r in _pi.resolutions) SenseResolution(r.width, r.height)];

  @override
  SenseResolution? get currentResolution {
    final rect = _m.rect;
    if (rect == null || _pi.currentDisplay == kAllDisplayValue) return null;
    final scale = _pi.scaleOfDisplay(_pi.currentDisplay);
    return SenseResolution((rect.width / scale).round(), (rect.height / scale).round());
  }

  @override
  SenseResolution? get originalResolution {
    final d = _pi.tryGetDisplayIfNotAllDisplay();
    if (d == null || !d.isOriginalResolutionSet) return null;
    final r = SenseResolution(d.originalWidth, d.originalHeight);
    return resolutions.contains(r) ? r : null;
  }

  @override
  SenseResolution? get fitLocalResolution {
    try {
      final j = jsonDecode(bind.mainGetMainDisplay()) as Map;
      final local = SenseResolution(j['w'] as int, j['h'] as int);
      if (_m.isVirtualDisplayResolution || resolutions.contains(local)) return local;
    } catch (_) {}
    return null;
  }

  @override
  void setResolution(SenseResolution r) {
    if (_pi.currentDisplay == kAllDisplayValue) return;
    bind.sessionChangeResolution(sessionId: _sid, display: _pi.currentDisplay, width: r.width, height: r.height);
    _notify();
  }

  @override
  bool get useAllMyDisplays =>
      _try(() => bind.sessionGetUseAllMyDisplaysForTheRemoteSession(sessionId: _sid), 'N') == 'Y';

  /// Sürüm 10 (#116): whether this session's windows are spread over the local monitors.
  /// Starts as RustDesk left it at connect (`tryUseAllMyDisplaysForTheRemoteSession` runs
  /// when the stored value is "Y" and both sides have several screens).
  bool? _spread;
  bool _allMinePending = false;

  bool get _canSpread => _pi.isSupportMultiDisplay && _pi.displays.length > 1 && _localMultiScreens;

  @override
  bool get useAllMyDisplaysPending => _allMinePending;

  /// Sürüm 10 (#116): on → spread at once through RustDesk's own layout path (display 1
  /// full screen here, the others in their own windows on the other monitors). Off → the
  /// extra windows are separate RustDesk windows this session cannot close, so the change
  /// waits for the next connection and the row says so. On where this session cannot spread
  /// (single screen on either side) only stores the choice, with no hint (K49).
  /// "Her ekranı ayrı pencerede aç"
  /// (#97) is not touched.
  @override
  void setUseAllMyDisplays(bool v) {
    final spread = _spread ??= useAllMyDisplays && _canSpread;
    bind.sessionSetUseAllMyDisplaysForTheRemoteSession(sessionId: _sid, value: v ? 'Y' : 'N');
    if (v == spread) {
      _allMinePending = false;
    } else if (v && _canSpread) {
      _spread = true;
      _allMinePending = false;
      unawaited(Future<void>(() async {
        try {
          await _m.tryUseAllMyDisplaysForTheRemoteSession(ffi.id);
        } catch (e) {
          debugPrint('Sense: use all my displays failed: $e');
        }
      }));
    } else {
      // Off after spreading: the extra windows go at the next connection. On while this
      // session cannot spread (one remote display, one local monitor or no multi-display
      // support): no connection would change that, so no "yeni bağlantıda geçerli" (K49).
      _allMinePending = !v;
    }
    _notify();
  }

  @override
  int get virtualDisplayCount =>
      _pi.isRustDeskIdd ? _pi.RustDeskVirtualDisplays.length : _pi.amyuniVirtualDisplayCount;

  @override
  bool get canAddVirtualDisplay => virtualDisplayCount < kMaxVirtualDisplayCount;

  @override
  void addVirtualDisplay() {
    if (_pi.isRustDeskIdd) {
      final used = _pi.RustDeskVirtualDisplays;
      for (var i = 1; i <= kMaxVirtualDisplayCount; i++) {
        if (!used.contains(i)) {
          bind.sessionToggleVirtualDisplay(sessionId: _sid, index: i, on: true);
          return;
        }
      }
    } else {
      bind.sessionToggleVirtualDisplay(sessionId: _sid, index: 0, on: true);
    }
  }

  @override
  void removeAllVirtualDisplays() =>
      bind.sessionToggleVirtualDisplay(sessionId: _sid, index: kAllVirtualDisplay, on: false);

  // ---- O4 ----
  @override
  String get viewStyle => _viewStyle;

  @override
  void setViewStyle(String v) {
    _viewStyle = v;
    unawaited(account.writeScale(v));
    bind.sessionSetViewStyle(sessionId: _sid, value: v).then((_) => ffi.canvasModel.updateViewStyle());
    _notify();
  }

  @override
  int get customScalePercent => _customScale;

  @override
  void setCustomScalePercent(int v) async {
    _customScale = v;
    _viewStyle = SenseRd.viewCustom;
    _notify();
    await bind.sessionSetFlutterOption(sessionId: _sid, k: kCustomScalePercentKey, v: v.toString());
    await bind.sessionSetViewStyle(sessionId: _sid, value: kRemoteViewStyleCustom);
    await ffi.canvasModel.updateViewStyle();
  }

  @override
  String get imageQuality => _imageQuality;

  @override
  void setImageQuality(String v) async {
    _imageQuality = v;
    _publishFrame();
    _notify();
    unawaited(account.writeQuality(v, fps: showCustomFps ? _customFps : null));
    await bind.sessionSetImageQuality(sessionId: _sid, value: v);
    if (v == kRemoteImageQualityCustom) {
      await bind.sessionSetCustomImageQuality(sessionId: _sid, value: _customQuality);
      if (showCustomFps) await bind.sessionSetCustomFps(sessionId: _sid, fps: _customFps);
    }
  }

  @override
  void refreshVideo() => sessionRefreshVideo(_sid, _pi);

  @override
  String get scrollStyle => _scrollStyle;

  @override
  void setScrollStyle(String v) async {
    _scrollStyle = v;
    _notify();
    await bind.sessionSetScrollStyle(sessionId: _sid, value: v);
    ffi.canvasModel.updateScrollStyle();
  }

  /// "Görünümü sıfırla": RustDesk's mobile "Reset canvas", wired for the desktop (TK9 §3).
  @override
  /// Sürüm 14 (7a): on the desktop only the view is reset. RustDesk's `cursorModel.reset()`
  /// also moves the remote mouse to the screen's top left corner (stock offers it on mobile only).
  void resetView() {
    if (isDesktop) {
      ffi.canvasModel.reset();
    } else {
      ffi.cursorModel.reset();
    }
  }

  @override
  bool get canAdjustWindow => _canAdjust;

  @override
  void adjustWindow() => _adjustor.doAdjustWindow(contextOf());

  @override
  int get customQuality => _customQuality;

  @override
  void setCustomQuality(int v) {
    _customQuality = v;
    bind.sessionSetCustomImageQuality(sessionId: _sid, value: v);
    _notify();
  }

  @override
  int get customFps => _customFps;

  @override
  void setCustomFps(int v) {
    _customFps = v;
    _publishFrame();
    if (_imageQuality == kRemoteImageQualityCustom) unawaited(account.writeQuality(_imageQuality, fps: v));
    bind.sessionSetCustomFps(sessionId: _sid, fps: v);
    _notify();
  }

  @override
  bool get showCustomFps => SenseRules.customFps(facts, publicServerRelay: _publicRelay);

  @override
  bool get showMoreQuality => SenseRules.moreQuality(facts, publicServerRelay: _publicRelay);

  @override
  bool get trueColor => _toggleOpt('i444');

  @override
  void setTrueColor(bool v) async {
    if (_toggleOpt('i444') == v) return;
    await bind.sessionToggleOption(sessionId: _sid, value: 'i444');
    bind.sessionChangePreferCodec(sessionId: _sid);
    _notify();
  }

  @override
  List<String> get codecs => _codecs;

  @override
  String get codec => _codec;

  @override
  void setCodec(String v) async {
    _codec = v;
    _notify();
    await bind.sessionPeerOption(sessionId: _sid, name: kOptionCodecPreference, value: v);
    bind.sessionChangePreferCodec(sessionId: _sid);
  }

  @override
  String? get activeCodec => ffi.qualityMonitorModel.data.codecFormat;

  @override
  bool get muted => _toggleOpt('disable-audio');

  @override
  void setMuted(bool v) => _set('disable-audio', v);

  @override
  int? get viewScalePercent {
    if (!ready) return null;
    final s = _try(() => ffi.canvasModel.scale, 0.0);
    if (!s.isFinite || s <= 0) return null;
    return (s * 100).round();
  }

  /// Same getter / setter as the RustDesk settings page ("Use texture rendering").
  @override
  bool get textureRender => _try(() => bind.mainGetUseTextureRender(), false);

  @override
  void setTextureRender(bool v) async {
    await bind.mainSetLocalOption(key: kOptionTextureRender, value: v ? 'Y' : 'N');
    _notify();
  }

  @override
  bool get d3dRender => _try(() => mainGetLocalBoolOptionSync(kOptionD3DRender), false);

  @override
  void setD3dRender(bool v) async {
    await mainSetLocalBoolOption(kOptionD3DRender, v);
    _notify();
  }

  // ---- O5 ----
  @override
  List<String> get keyboardModes {
    bool supported(String m) => _try(() => bind.sessionIsKeyboardModeSupported(sessionId: _sid, mode: m), false);
    String? only;
    if (isInputSourceFlutter && isDesktop) {
      if (supported(kKeyMapMode)) {
        only = kKeyMapMode;
      } else if (supported(kKeyLegacyMode)) {
        only = kKeyLegacyMode;
      }
    }
    return [
      for (final m in [kKeyMapMode, kKeyTranslateMode, kKeyLegacyMode])
        if ((only == null || m == only) && supported(m) && (!_pi.isWayland || m == kKeyMapMode)) m,
    ];
  }

  @override
  String get keyboardMode => _keyboardMode;

  @override
  void setKeyboardMode(String v) async {
    _keyboardMode = v;
    _notify();
    await bind.sessionSetKeyboardMode(sessionId: _sid, value: v);
    await ffi.inputModel.updateKeyboardMode();
  }

  @override
  bool get viewOnly => _m.viewOnly;

  @override
  void setViewOnly(bool v) async {
    if (_m.viewOnly == v) return;
    await bind.sessionToggleOption(sessionId: _sid, value: kOptionToggleViewOnly);
    final now = await bind.sessionGetToggleOption(sessionId: _sid, arg: kOptionToggleViewOnly);
    _m.setViewOnly(ffi.id, now ?? v);
    final mine = await bind.sessionGetToggleOption(sessionId: _sid, arg: kOptionToggleShowMyCursor);
    _m.setShowMyCursor(mine ?? v);
    _notify();
  }

  @override
  bool get swapCtrlCmd => _toggleOpt('allow_swap_key');

  @override
  void setSwapCtrlCmd(bool v) {
    // Sense Remote (S7, #91): the user's choice is remembered for this computer.
    bind.sessionPeerOption(sessionId: _sid, name: kSenseSwapKeyDecidedOption, value: 'Y');
    _set(kSenseSwapKeyOption, v);
  }

  @override
  String get localKbLayout => KBLayoutType.value;

  @override
  void setLocalKbLayout(String v) async {
    await bind.setLocalKbLayoutType(kbLayoutType: v);
    KBLayoutType.value = bind.getLocalKbLayoutType();
    _notify();
  }

  @override
  bool get shortcutsEnabled => _try(() => ShortcutModel.isEnabled(), false);

  @override
  List<SenseShortcutRow> get shortcuts {
    final defaults = {
      for (final b in [...kDefaultShortcutBindings, ...kSenseDefaultShortcutBindings]) b['action'] as String: b,
    };
    return [
      for (final (id, label) in kSenseShortcutRows)
        SenseShortcutRow(
          id,
          label,
          _try(() => ShortcutDisplay.formatFor(id, requireEnabled: false), null) ??
              (defaults[id] == null ? null : senseShortcutText(defaults[id]!, mac: isMacOS)),
        ),
    ];
  }

  @override
  bool get showRemoteCursor => _try(() => ShowRemoteCursorState.find(ffi.id).value, _toggleOpt('show-remote-cursor'));

  @override
  bool get showRemoteCursorLocked {
    if (_pi.currentDisplay == kAllDisplayValue || _try(() => bind.sessionIsMultiUiSession(sessionId: _sid), false)) {
      return false;
    }
    return _try(() => ShowRemoteCursorLockState.find(ffi.id).value, false);
  }

  @override
  void setShowRemoteCursor(bool v) async {
    if (showRemoteCursor == v) return;
    await bind.sessionToggleOption(sessionId: _sid, value: 'show-remote-cursor');
    final now = bind.sessionGetToggleOptionSync(sessionId: _sid, arg: 'show-remote-cursor');
    _try(() => ShowRemoteCursorState.find(ffi.id).value = now, null);
    _notify();
  }

  @override
  bool get showMyCursor => _m.showMyCursor;

  /// Same as the stock "Show my cursor": turning it on also turns view only on.
  @override
  void setShowMyCursor(bool v) async {
    if (_m.showMyCursor == v) return;
    await bind.sessionToggleOption(sessionId: _sid, value: kOptionToggleShowMyCursor);
    final mine = await bind.sessionGetToggleOption(sessionId: _sid, arg: kOptionToggleShowMyCursor) ?? v;
    _m.setShowMyCursor(mine);
    if (mine && !_m.viewOnly) {
      await bind.sessionToggleOption(sessionId: _sid, value: kOptionToggleViewOnly);
      final vo = await bind.sessionGetToggleOption(sessionId: _sid, arg: kOptionToggleViewOnly);
      _m.setViewOnly(ffi.id, vo ?? true);
    }
    _notify();
  }

  @override
  bool get followRemoteCursor => _toggleOpt('follow-remote-cursor');

  /// Following the remote cursor also shows it and locks "show remote cursor" (stock).
  @override
  void setFollowRemoteCursor(bool v) async {
    if (followRemoteCursor == v) return;
    await bind.sessionToggleOption(sessionId: _sid, value: 'follow-remote-cursor');
    final now = _toggleOpt('follow-remote-cursor');
    _try(() => ShowRemoteCursorLockState.find(ffi.id).value = now, null);
    if (now && !_toggleOpt('show-remote-cursor')) {
      await bind.sessionToggleOption(sessionId: _sid, value: 'show-remote-cursor');
      _try(() => ShowRemoteCursorState.find(ffi.id).value = _toggleOpt('show-remote-cursor'), null);
    }
    _notify();
  }

  @override
  bool get followRemoteWindow => _toggleOpt('follow-remote-window');

  @override
  void setFollowRemoteWindow(bool v) => _set('follow-remote-window', v);

  @override
  bool get zoomCursor => _try(() => PeerBoolOption.find(ffi.id, 'zoom-cursor').value, _toggleOpt('zoom-cursor'));

  @override
  void setZoomCursor(bool v) async {
    if (zoomCursor == v) return;
    await bind.sessionToggleOption(sessionId: _sid, value: 'zoom-cursor');
    _try(() => PeerBoolOption.find(ffi.id, 'zoom-cursor').value = _toggleOpt('zoom-cursor'), null);
    _notify();
  }

  @override
  bool get relativeMouse => ffi.inputModel.relativeMouseMode.value;

  @override
  void setRelativeMouse(bool v) {
    final before = ffi.inputModel.relativeMouseMode.value;
    if (!ffi.inputModel.setRelativeMouseMode(v)) ffi.inputModel.relativeMouseMode.value = before;
    _notify();
  }

  @override
  bool get reverseWheel {
    var v = _try(() => bind.sessionGetReverseMouseWheelSync(sessionId: _sid), null) ?? '';
    if (v.isEmpty) v = _try(() => bind.mainGetUserDefaultOption(key: kKeyReverseMouseWheel), '');
    return v == 'Y';
  }

  @override
  void setReverseWheel(bool v) async {
    await bind.sessionSetReverseMouseWheel(sessionId: _sid, value: v ? 'Y' : 'N');
    _notify();
  }

  @override
  bool get swapMouseButtons => _toggleOpt('swap-left-right-mouse');

  @override
  void setSwapMouseButtons(bool v) => _set('swap-left-right-mouse', v);

  @override
  int get trackpadSpeed => ffi.inputModel.trackpadSpeed;

  /// Trackpad speed in the list, not in a dialog (TK9 §3).
  @override
  void setTrackpadSpeed(int v) async {
    await bind.sessionSetTrackpadSpeed(sessionId: _sid, value: v);
    await ffi.inputModel.updateTrackpadSpeed();
    _notify();
  }

  // ---- O6 ----
  @override
  void ctrlAltDel() => bind.sessionCtrlAltDel(sessionId: _sid);

  @override
  bool get screenshotBusy => _m.timerScreenshot != null;

  /// 30 s wait after each screenshot, like the stock menu.
  @override
  void screenshot() {
    if (_m.timerScreenshot != null || _pi.currentDisplay == kAllDisplayValue) return;
    bind.sessionTakeScreenshot(sessionId: _sid, display: _pi.currentDisplay);
    _m.timerScreenshot = Timer(const Duration(seconds: 30), () {
      _m.timerScreenshot = null;
      _notify();
    });
    _notify();
  }

  @override
  void lockScreen() => bind.sessionLockScreen(sessionId: _sid);

  /// The list asked already (in place); no dialog here.
  @override
  void restart() => bind.sessionRestartRemoteDevice(sessionId: _sid);

  @override
  void setBlockInput(bool v) {
    final state = _try<RxBool?>(() => BlockInputState.find(ffi.id), null);
    if (state == null || state.value == v) return;
    bind.sessionToggleOption(sessionId: _sid, value: v ? 'block-input' : 'unblock-input');
    state.value = v;
    _notify();
  }

  @override
  void toggleRecording() => ffi.recordingModel.toggle();

  /// Sürüm 14 (7a, K188): false when the clipboard held no text (nothing was typed).
  @override
  Future<bool> typeClipboard() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text;
    // iOS may ask the person before it gives the text: the session can be over by then, and on the
    // phone the next one has the same session id.
    if (_disposed || text == null || text.isEmpty) return false;
    await bind.sessionInputString(sessionId: _sid, value: text);
    return true;
  }

  @override
  bool get fileCopyPaste => _toggleOpt(kOptionEnableFileCopyPaste);

  @override
  void setFileCopyPaste(bool v) => _set(kOptionEnableFileCopyPaste, v);

  @override
  bool get clipboardDisabled => _toggleOpt('disable-clipboard');

  @override
  void setClipboardDisabled(bool v) => _set('disable-clipboard', v);

  void _connectWithToken({bool files = false, bool terminal = false, bool tunnel = false, bool camera = false}) {
    final token = bind.sessionGetConnToken(sessionId: _sid);
    connect(contextOf(), ffi.id,
        loginMethod: bind.sessionGetCommonSync(sessionId: _sid, key: 'login_method', param: '') ?? '',
        isFileTransfer: files,
        isViewCamera: camera,
        isTerminal: terminal,
        isTcpTunneling: tunnel,
        connToken: token);
  }

  @override
  void openRemoteFiles() => _connectWithToken(files: true);

  @override
  void requestElevation() => showRequestElevationDialog(_sid, ffi.dialogManager);

  @override
  bool get lockAfterEnd => _toggleOpt('lock-after-session-end');

  @override
  void setLockAfterEnd(bool v) => _set('lock-after-session-end', v);

  @override
  void addNote() => senseAddNote(contextOf(),
      peerId: ffi.id, computer: _computerName(), popups: SenseSessionPopups.of(ffi.id, ffi).controller);

  @override
  void openTerminal() => _connectWithToken(terminal: true);

  /// Sürüm 12 (#157, FO-A5): the Sense admin terminal — the popup's in-place step, then the
  /// terminal window asks the panel ticket (no Windows password). The stock
  /// `setEnvTerminalAdmin` path stays only inside TT's window as the fallback when the Host
  /// answers `unsupported`.
  @override
  void openTerminalAdmin() {
    final computer = _computerName();
    final ctx = contextOf();
    if (SensePopupHost.maybeOf(ctx) != null) {
      senseShowTerminalPopup(ctx, admin: true, computer: computer, peerId: ffi.id, onOpen: openTerminal);
      return;
    }
    // The bar's context is outside the remote page's popup host: open the same popup on this
    // session's popup place (one popup at a time, the place the overlay draws).
    final popups = SenseSessionPopups.of(ffi.id, ffi).controller;
    popups.open(
      SenseTerminalStrings.popupId,
      (_) => SenseTerminalPopup(
        computer: computer,
        onClose: () => popups.close(SenseTerminalStrings.popupId),
        onOpenAdmin: () {
          popups.close(SenseTerminalStrings.popupId);
          senseRequestAdminTerminal(ffi.id);
          openTerminal();
        },
      ),
    );
  }

  @override
  void openTunnel() => _connectWithToken(tunnel: true);

  @override
  void openCamera() => _connectWithToken(camera: true);

  @override
  bool get forceRelay => _forceRelay;

  @override
  bool get forceRelayEverywhere =>
      _try(() => option2bool(kOptionForceAlwaysRelay, bind.mainGetOptionSync(key: kOptionForceAlwaysRelay)), false);

  /// Written to this computer's saved options through the session, so it is kept when the
  /// session saves its config; RustDesk reads it when the next connection starts.
  @override
  void setForceRelay(bool v) async {
    _forceRelay = v;
    _notify();
    await bind.sessionPeerOption(
        sessionId: _sid, name: kOptionForceAlwaysRelay, value: bool2option(kOptionForceAlwaysRelay, v));
  }

  @override
  String get fingerprint => _try(() => FingerprintState.find(ffi.id).value, '');

  @override
  void copyFingerprint() {
    final f = fingerprint;
    if (f.isNotEmpty) Clipboard.setData(ClipboardData(text: f));
  }

  // ---- Sürüm 12 (#151) ----
  bool _hostChatVisible = false;

  @override
  bool get hostChatVisible => _hostChatVisible;

  /// `sense.host-chat-visible {on}` to the Host (plan §2.1); the Host turns it off by itself
  /// when the session ends. A refused send ("no_session", …) keeps the switch where it was.
  @override
  void setHostChatVisible(bool v) async {
    final was = _hostChatVisible;
    _hostChatVisible = v;
    _notify();
    String err;
    try {
      err = await bind.sessionSenseSendMsg(
          sessionId: _sid, name: 'sense.host-chat-visible', json: jsonEncode({'on': v}));
    } catch (_) {
      err = 'failed';
    }
    if (_disposed) return;
    if (err.isNotEmpty) {
      debugPrint('[sense] host-chat-visible not sent: $err');
      _hostChatVisible = was;
      _notify();
    }
  }

  // ---- Sürüm 12 (#156) ----
  @override
  bool get canOpenRecordFolder => true;

  /// The folder RustDesk records into on this computer (`video-save-directory`).
  @override
  void openRecordFolder() async {
    final dir = _try(() => bind.mainVideoSaveDirectory(root: false), '');
    if (dir.isEmpty) return;
    try {
      // The folder is made with the first recording; open it before that too.
      await Directory(dir).create(recursive: true);
    } catch (_) {}
    await senseOpenRecordFolder(dir);
  }

  // ---- Sürüm 12 (#160–#163): "Sık kullanılanlar", the fifth list ----
  SenseFavoritesModel? _fav;

  /// The global event the core sends when the account's preferences changed (#169).
  static const String _prefsHandler = 'sense-favorites';
  static bool _prefsRegistered = false;

  SenseFavOs? get _favOs => ready ? SenseFavOs.fromPlatform(_pi.platform) : null;

  /// Keyboard and mouse permission, and not "Yalnız izle" (#160: grey rows otherwise).
  bool get _favInput => grants.allows(SenseGrant.control) && !viewOnly;

  @override
  SenseFavoritesModel? get favorites {
    if (_disposed) return null;
    final existing = _fav;
    if (existing != null) return existing.os == null ? null : existing;
    final os = _favOs;
    if (os == null) return null;
    final m = SenseFavoritesModel(
      io: SenseFavoritesFfiIo(_sid),
      os: os,
      peerId: ffi.id,
      computerName: peerName,
      inputAllowed: _favInput,
      localMac: isMacOS,
      // The IP card's fallback while the Host's own answer is on its way (or an older Host).
      ipInfo: () {
        final d = SensePeerStatusFeed.of(ffi.id).data;
        return senseFavIpInfoFrom(d?.status, d?.inventory);
      },
    );
    _fav = m;
    SenseFavoritesHotkeys.activate(m);
    // Ctrl+Alt+Shift+1–9 through the shortcut matcher, when it is bound there (K4).
    for (var n = 1; n <= 9; n++) {
      ffi.shortcutModel.register('${SenseFavoritesHotkeys.actionPrefix}$n', () {
        SenseFavoritesHotkeys.handleAction('${SenseFavoritesHotkeys.actionPrefix}$n');
      });
    }
    if (!_prefsRegistered) {
      _prefsRegistered = platformFFI.registerEventHandler(
          SenseFavoritesEvents.prefsChanged, _prefsHandler, (evt) async => SenseFavoritesEvents.handleGlobal(evt),
          replace: true);
    }
    return m;
  }

  /// Keeps the list's facts in step with the session (system, permission, name).
  void _syncFavorites() {
    final m = _fav;
    if (m == null) return;
    final os = _favOs;
    if (os != null) m.setOs(os);
    m.setInputAllowed(_favInput);
    final name = peerName;
    if (name.isNotEmpty) m.computerName = name;
  }

  void _disposeFavorites() {
    final m = _fav;
    _fav = null;
    if (m == null) return;
    for (var n = 1; n <= 9; n++) {
      ffi.shortcutModel.unregister('${SenseFavoritesHotkeys.actionPrefix}$n');
    }
    m.dispose();
  }
}
