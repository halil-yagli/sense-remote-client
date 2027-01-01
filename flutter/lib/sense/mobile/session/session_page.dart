// Sense Remote: one remote session on the iPhone. Starts and closes the connection the way
// RustDesk's mobile page does (mobile/pages/remote_page.dart) and binds the Sense views; the
// connection states come from the same controllers as the desktop window.
import 'dart:async';

import 'package:flutter/gestures.dart' show GestureBinding;
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart' show SchedulerBinding, SchedulerPhase;
import 'package:flutter/services.dart';
import 'package:flutter_keyboard_visibility/flutter_keyboard_visibility.dart';
import 'package:get/get.dart';

import '../../../common.dart';
import '../../../common/shared_state.dart';
import '../../../common/widgets/remote_input.dart' show RawTouchGestureDetectorRegion;
import '../../../common/widgets/toolbar.dart' show allowDisplaySwitchInPrivacyMode, toolbarPrivacyMode;
import '../../../consts.dart';
import '../../../desktop/widgets/remote_toolbar.dart' show ToolbarState;
import '../../../mobile/ios_soft_keyboard.dart';
import '../../../mobile/pages/remote_page.dart' show handleMobileLocalKeyEvent, initText;
import '../../../models/chat_model.dart' show ChatModel, MessageKey, VoiceCallStatus;
import '../../../models/input_model.dart' show InputModel, MouseButtons;
import '../../../models/model.dart' show FfiModel, PeerInfo;
import '../../../models/platform_model.dart' show bind;
import '../../screens/session/chat_icon/session_chat.dart' show senseSessionChatController;
import '../../screens/session/data/grants.dart';
import '../../screens/session/data/session_state.dart'
    show SenseSessionEvents, SenseSessionSignals, senseParseFps, senseParseMs;
import '../../screens/session/layers/connect_cards.dart';
import '../../screens/session/layers/data/session_bridge.dart' show SenseFfiConnectHost;
import '../../screens/session/layers/data/session_hub.dart';
import '../../screens/session/layers/layer_controller.dart';
import '../../screens/session/layers/layer_strings.dart';
import '../../screens/session/layers/link_machine.dart' show SenseLinkPhase;
import '../../screens/session/layers/session_layers_ffi.dart' show SenseConnectionLayers;
import '../../screens/session/lists/ffi_backend.dart' show SenseFfiSessionBackend;
import '../../screens/session/popups/note/note_state.dart' show SenseSessionNotes;
import '../../screens/session/sense_remote_window.dart'
    show SenseAutoGhost, SenseRemoteSession, senseGhostToggle, senseMapDisplays;
import '../../screens/shared/chat/chat_controller.dart';
import '../../sense.dart';
import '../../strings/mobile.dart';
import '../../strings/session.dart';
import '../mobile_sheet.dart';
import 'key_bar.dart';
import 'session_canvas.dart';
import 'session_covers.dart';
import 'session_lists.dart';
import 'session_sheets.dart';
import 'session_view.dart';

/// The page before this one is still letting go of the shared session: a new connection waits.
/// Set the moment a page starts to leave, not when its slide-out is over.
Future<void>? _closing;
bool _opening = false;

/// The person is signing out: no connection opens (it could keep a password after them).
bool senseMobileSigningOut = false;

/// [relay]: this one connection goes over the relay server.
Future<void> senseOpenMobileSession(BuildContext context,
    {required String id, required String name, bool relay = false}) async {
  if (_opening || senseMobileSigningOut) return;
  _opening = true;
  try {
    final navigator = Navigator.of(context);
    await _closing;
    final peer = await bind.mainHandleRelayId(id: id);
    // Signed out meanwhile: the list is gone, nothing opens any more.
    if (!navigator.mounted || !context.mounted) return;
    final closed = Completer<void>();
    unawaited(navigator
        .push(MaterialPageRoute<void>(
      builder: (_) => SenseMobileSessionPage(
          id: peer, name: name, forceRelay: relay || peer != id, onClosed: closed.complete),
    ))
        .whenComplete(() {
      final done = _closing = closed.future;
      unawaited(done.whenComplete(() {
        if (identical(_closing, done)) _closing = null;
      }));
    }));
  } finally {
    _opening = false;
  }
}

/// The phone is no trusted device of a computer. A password the person chose to keep is in the
/// Keychain of this phone only (`sense_secrets.rs`).
@visibleForTesting
class SensePhoneConnectHost extends SenseFfiConnectHost {
  SensePhoneConnectHost(super.id, super.ffi);

  @override
  bool get trustAvailable => false;

  @override
  void send2fa(String code, bool trust) => super.send2fa(code, false);
}

class SenseMobileSessionPage extends StatefulWidget {
  const SenseMobileSessionPage({super.key, required this.id, required this.name, this.forceRelay = false, this.onClosed});

  final String id;
  final String name;
  final bool forceRelay;

  /// The session is let go of: the next one may start.
  final VoidCallback? onClosed;

  @override
  State<SenseMobileSessionPage> createState() => _SenseMobileSessionPageState();
}

class _SenseMobileSessionPageState extends State<SenseMobileSessionPage> with WidgetsBindingObserver {
  final UniqueKey _awake = UniqueKey();
  final GlobalKey _picture = GlobalKey();
  final GlobalKey _fieldKey = GlobalKey();
  final FocusNode _remoteKeys = FocusNode();
  final FocusNode _softKeys = FocusNode();
  final TextEditingController _soft = TextEditingController(text: initText);
  final KeyboardVisibilityController _keyboard = KeyboardVisibilityController();
  final SenseAutoGhost _autoGhost = SenseAutoGhost();
  late final StreamSubscription<bool> _keyboardSub;
  late final SenseLayerController _layer;
  late final SenseConnectController _connect;
  late final SenseChatController _chat;
  late final SenseSessionSignals _signals;

  /// The desktop bar's session backend: Görüntü and Eylemler show its lists.
  late final SenseFfiSessionBackend _backend;
  late final List<Worker> _flags;
  Timer? _tick;
  Timer? _keyTimer;
  Timer? _hideTimer;

  String _softValue = initText;
  bool _field = false;
  bool _keysOpen = false;
  bool _barOpen = true;
  bool? _wide;
  SenseMobileSheetKind? _sheet;

  FfiModel get _m => gFFI.ffiModel;
  PeerInfo get _pi => _m.pi;
  InputModel get _input => gFFI.inputModel;
  SessionID get _sid => gFFI.sessionId;

  @override
  void initState() {
    super.initState();
    initSharedStates(widget.id);
    gFFI.chatModel.voiceCallStatus.value = VoiceCallStatus.notStarted;

    // The cards first: a refusal may come at once.
    _connect = SenseConnectCards.controllerFor(widget.id,
        kind: SenseConnectKind.screen, host: SensePhoneConnectHost(widget.id, gFFI), session: gFFI)
      ..addListener(_changed)
      ..start();
    SenseSessionHub.registerConnect(widget.id, _connect.onMessage, onConnecting: _connect.showConnecting);

    _m.updateEventListener(_sid, widget.id);
    gFFI.start(widget.id, forceRelay: widget.forceRelay);

    _layer = SenseConnectionLayers.controllerFor(widget.id, gFFI)..addListener(_changed);
    SenseLayerController.attach(widget.id, _layer);
    SenseSessionHub.register(widget.id, _layer.onMessage);
    _signals = SenseSessionEvents.of(widget.id)..addListener(_changed);
    _backend = SenseFfiSessionBackend(
        ffi: gFFI, toolbarState: ToolbarState(), contextOf: () => context, phone: true)
      ..addListener(_changed);
    _chat = senseSessionChatController(gFFI)
      ..addListener(_chatChanged)
      ..startPolling(); // files sent from the site
    gFFI.chatModel
      ..changeCurrentKey(MessageKey(widget.id, ChatModel.clientModeID))
      ..attachSenseChat(_chat);

    WakelockManager.enable(_awake);
    _input
      ..listenToMouse(true)
      ..keyboardInputAllowed = true;
    gFFI.qualityMonitorModel.checkShowQualityMonitor(_sid);
    gFFI.imageModel.addCallbackOnFirstImage((_) => _onImage());
    _m.addListener(_changed);
    _flags = [ever(_m.waitForFirstImage, (_) => _changed()), ever(_pi.isSet, (_) => _changed())];
    _keyboardSub = _keyboard.onChange.listen(_onKeyboard);
    HardwareKeyboard.instance.addHandler(_onLocalKey);
    GestureBinding.instance.pointerRouter.addGlobalRoute(_onPointer);
    WidgetsBinding.instance.addObserver(this);
    senseReadSessionGrants(); // the first answer is ready by the first picture
    _tick = Timer.periodic(const Duration(seconds: 1), (_) => _onTick());
  }

  @override
  void dispose() {
    final id = widget.id;
    final sid = _sid;
    _tick?.cancel();
    _keyTimer?.cancel();
    _hideTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    HardwareKeyboard.instance.removeHandler(_onLocalKey);
    GestureBinding.instance.pointerRouter.removeGlobalRoute(_onPointer);
    // First of all, as in RustDesk's page: iOS may stop the app during the awaits below.
    unawaited(bind.sessionClose(sessionId: sid));
    _m.removeListener(_changed);
    for (final w in _flags) {
      w.dispose();
    }
    _signals.removeListener(_changed);
    _backend
      ..removeListener(_changed)
      ..dispose();
    _connect
      ..removeListener(_changed)
      ..stop();
    SenseSessionHub.unregisterConnect(id, _connect.onMessage);
    SenseConnectCards.remove(id, session: gFFI);
    _layer.removeListener(_changed);
    SenseLayerController.detach(id, _layer);
    SenseSessionHub.unregister(id, _layer.onMessage);
    SenseConnectionLayers.remove(id, session: gFFI);
    gFFI.chatModel.detachSenseChat(_chat);
    _chat
      ..removeListener(_chatChanged)
      ..clear()
      ..dispose();
    _input
      ..listenToMouse(false)
      ..resetModifiers();
    gFFI.imageModel.disposeImage();
    gFFI.cursorModel.disposeImages();
    unawaited(_keyboardSub.cancel());
    _remoteKeys.dispose();
    _softKeys.dispose();
    _soft.dispose();
    unawaited(_close(id));
    super.dispose();
  }

  Future<void> _close(String id) async {
    final closed = widget.onClosed;
    try {
      await gFFI.close();
    } catch (e) {
      debugPrint('Sense Remote: closing the session: $e');
    } finally {
      try {
        gFFI.canvasModel.senseViewRect = null;
        gFFI.dialogManager.dismissAll();
        WakelockManager.disable(_awake);
        removeSharedStates(id);
        SenseRemoteSession.remove(id);
        gFFI.chatModel.onVoiceCallClosed('End connection');
        await SystemChrome.setEnabledSystemUIMode(SystemUiMode.manual, overlays: SystemUiOverlay.values);
      } finally {
        closed?.call(); // whatever happened, the next session may start
      }
    }
  }

  // ------------------------------------------------------------------ events

  void _changed() {
    if (!mounted) return;
    // A model may speak while the page is being built.
    if (SchedulerBinding.instance.schedulerPhase == SchedulerPhase.persistentCallbacks) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _changed());
      return;
    }
    _connect.setFlowing(_ready);
    setState(() {});
  }

  void _onTick() {
    _startGhost();
    _changed();
  }

  void _onImage() {
    if (!mounted) return;
    unawaited(_fitPicture());
    _startGhost();
    _changed();
  }

  /// The whole remote screen fits the picture area; a pinch zooms in from there.
  Future<void> _fitPicture() async {
    await bind.sessionSetViewStyle(sessionId: _sid, value: kRemoteViewStyleAdaptive);
    if (mounted) await gFFI.canvasModel.updateViewStyle();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) {
      _input.resetModifiers(); // a held Ctrl does not wait for the return
      _layer.appPaused();
    } else if (state == AppLifecycleState.resumed) {
      _layer.appResumed();
    }
  }

  void _onPointer(PointerEvent e) {
    if (e is PointerDownEvent || e is PointerMoveEvent) _layer.activity();
  }

  bool _onLocalKey(KeyEvent e) {
    _layer.activity();
    return handleMobileLocalKeyEvent(e, remoteFocused: _remoteKeys.hasPrimaryFocus, inputModel: _input);
  }

  void _chatChanged() {
    // No calls on the phone (#198): the other side hears at once instead of ringing on.
    if (_chat.phase == SenseCallPhase.incoming) {
      unawaited(_chat.endCall());
      if (_sheet != SenseMobileSheetKind.chat) _chat.minimize();
      return;
    }
    _changed();
  }

  // ------------------------------------------------------------------ keyboard

  void _setKeys(bool open) {
    _keyTimer?.cancel();
    if (!open) {
      _releaseMods();
      _softKeys.unfocus();
      setState(() {
        _keysOpen = false;
        _field = false;
      });
      _refocusRemote();
      return;
    }
    // A fresh field each time: backspace needs text in front of the cursor (see [initText]).
    _softValue = initText;
    _soft.text = initText;
    setState(() {
      _sheet = null;
      _keysOpen = true;
      _field = false;
    });
    _keyTimer = Timer(kMobileDelaySoftKeyboard, () {
      if (!mounted) return;
      setState(() => _field = true);
      _keyTimer = Timer(kMobileDelaySoftKeyboardFocus, () {
        if (mounted) _softKeys.requestFocus();
      });
    });
  }

  void _onKeyboard(bool visible) {
    _hideTimer?.cancel();
    if (!mounted || visible || !_keysOpen || !_field) return;
    // Closed by iOS itself; while the phone turns it only goes away for a moment.
    _hideTimer = Timer(const Duration(milliseconds: 300), () {
      if (mounted && _keysOpen && _field && !_keyboard.isVisible) _setKeys(false);
    });
  }

  /// iOS drops the physical keyboard's focus with the soft keyboard (flutter#39900).
  void _refocusRemote() {
    _keyTimer = Timer(const Duration(milliseconds: 150), () {
      if (mounted && _sheet == null && !_keysOpen) _remoteKeys.requestFocus();
    });
  }

  void _onSoft(String value) {
    _layer.activity();
    final change = iosSoftKeyboardChange(oldValue: _softValue, now: _soft.value, newValue: value);
    if (change == null) return;
    _softValue = change.value;
    for (var i = 0; i < change.backspaces; i++) {
      _input.inputKey('VK_BACK');
    }
    final text = change.text;
    if (text.length > 1) {
      bind.sessionInputString(sessionId: _sid, value: text);
    } else if (text.isNotEmpty) {
      _input.inputKey(switch (text) { '\n' => 'VK_RETURN', ' ' => 'VK_SPACE', _ => text });
    }
  }

  Set<SenseMobileMod> get _mods => {
        if (_input.ctrl) SenseMobileMod.ctrl,
        if (_input.alt) SenseMobileMod.alt,
        if (_input.shift) SenseMobileMod.shift,
        if (_input.command) SenseMobileMod.win,
      };

  void _toggleMod(SenseMobileMod m) => setState(() {
        switch (m) {
          case SenseMobileMod.ctrl:
            _input.ctrl = !_input.ctrl;
          case SenseMobileMod.alt:
            _input.alt = !_input.alt;
          case SenseMobileMod.shift:
            _input.shift = !_input.shift;
          case SenseMobileMod.win:
            _input.command = !_input.command;
        }
      });

  void _releaseMods() => _input.resetModifiers();

  // ------------------------------------------------------------------ ghost mode (#95, B7)

  bool get _ready => _pi.isSet.value && !_m.waitForFirstImage.value;

  RxString? get _privacy {
    try {
      return PrivacyModeState.find(widget.id);
    } catch (_) {
      return null;
    }
  }

  bool get _ghostOn => (_privacy?.value ?? '').isNotEmpty;

  VoidCallback? get _ghostToggle {
    final p = _privacy;
    if (p == null || !_ready) return null;
    return senseGhostToggle(toolbarPrivacyMode(p, context, widget.id, gFFI), _ghostOn);
  }

  /// Same rule as the desktop bar (lists/ffi_backend.dart `ghostNeedsDisplay1`).
  bool get _ghostNeedsScreen1 {
    final impls = _pi.platformAdditions[kPlatformAdditionsSupportedPrivacyModeImpl];
    final impl = impls is List && impls.isNotEmpty && impls.first is List ? '${(impls.first as List).first}' : '';
    return !allowDisplaySwitchInPrivacyMode(_pi, impl) && _pi.currentDisplay != 0;
  }

  void _startGhost() {
    if (!mounted || !_ready || _m.senseReconnecting || _layer.ended != null) return;
    final grants = senseReadSessionGrants();
    _autoGhost.run(
      start: _m.senseStartSerial,
      ready: true,
      on: _ghostOn,
      available: grants.allows(SenseGrant.privacyMode),
      needsDisplay1: _ghostNeedsScreen1,
      toggle: _ghostToggle,
    );
  }

  // ------------------------------------------------------------------ actions

  void _setDirect(bool on) {
    if (_m.touchMode == on) return;
    _m.toggleTouchMode();
    bind.mainSetLocalOption(key: kOptionTouchMode, value: _m.touchMode ? 'Y' : 'N');
  }

  void _openSheet(SenseMobileSheetKind? kind) {
    if (kind == SenseMobileSheetKind.chat) {
      _chat.open();
    } else {
      _chat.minimize();
    }
    if (kind == SenseMobileSheetKind.view || kind == SenseMobileSheetKind.actions) unawaited(_backend.refresh());
    setState(() => _sheet = kind);
    if (kind == null) {
      FocusManager.instance.primaryFocus?.unfocus();
      _refocusRemote();
    }
  }

  void _pickScreen(int i) {
    if (i != _pi.currentDisplay) openMonitorInTheSameTab(i, gFFI, _pi);
    _openSheet(null);
  }

  /// This page is above its own toast host.
  void _notify(String message) {
    final below = _picture.currentContext;
    if (mounted && below != null) SenseToast.show(below, message);
  }

  String get _name => widget.name.isNotEmpty ? widget.name : _connect.host.peerName;

  // ------------------------------------------------------------------ build

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final wide = media.size.width > media.size.height;
    if (wide != _wide) {
      _wide = wide;
      unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.manual,
          overlays: wide ? const [] : SystemUiOverlay.values));
    }
    final cover = _cover();
    return PopScope(
      canPop: false, // no swipe back out of a live session: "Bitir"
      child: AnnotatedRegion<SystemUiOverlayStyle>(
        value: SystemUiOverlayStyle.light,
        child: Scaffold(
          backgroundColor: SenseColors.bg,
          resizeToAvoidBottomInset: false,
          body: SenseToastHost(
            child: Stack(fit: StackFit.expand, children: [
              // The session keeps its state under a cover; the cover takes its place on screen.
              ExcludeSemantics(
                excluding: cover != null,
                child: SenseMobileSheetHost(
                  sheet: cover == null ? _sheetView() : null,
                  onClose: () => _openSheet(null),
                  page: _session(),
                ),
              ),
              if (cover == null && _layer.idle.warning)
                Positioned(
                  left: media.padding.left + 12,
                  right: media.padding.right + 12,
                  top: media.padding.top + 8,
                  child: SenseMobileIdleStrip(seconds: _layer.idle.secondsLeft, onKeep: _layer.keepGoing),
                ),
              if (cover != null) cover,
            ]),
          ),
        ),
      ),
    );
  }

  /// One cover at a time, the most telling first.
  Widget? _cover() {
    if (_connect.card != null && !_connect.hidden) {
      return SenseMobileConnectCover(key: const Key('sense-m-connect-cover'), controller: _connect, name: widget.name);
    }
    final ended = _layer.ended;
    if (ended != null) {
      return SenseMobileEndedCover(
        reason: ended.reasonText,
        connecting: _layer.reconnectState == SenseReconnectState.connecting,
        busy: _layer.reconnectState == SenseReconnectState.busy,
        failed: _layer.reconnectFailed,
        backHomeIn: _layer.backHomeIn,
        onReconnect: _layer.reconnectEnded,
        onList: _layer.closeEnded,
      );
    }
    if (_layer.link.phase == SenseLinkPhase.lost) {
      return SenseMobileLostCover(afterBackground: _layer.afterAway, onGiveUp: _layer.endByUser);
    }
    if (_layer.waitingImage) {
      return SenseMobileCover(
        title: SenseLayerStrings.waitingTitle,
        text: SenseLayerStrings.waitingStatus,
        breathe: true,
        buttons: [SenseMobileButtonEnd(onTap: _layer.endByUser)],
      );
    }
    return null;
  }

  Widget _session() {
    final q = gFFI.qualityMonitorModel.data;
    final fps = senseParseFps(q.fps);
    final ms = senseParseMs(q.delay);
    final displays = _pi.displays;
    final current = _pi.currentDisplay;
    final canInput = _m.keyboard && !_m.viewOnly;
    return SenseMobileSession(
      info: SenseMobileSessionInfo(
        name: _name,
        stats: SenseMobileStrings.stats(fps?.toString(), ms?.toString()),
        weak: _layer.link.phase == SenseLinkPhase.weak,
        screenLabel: displays.length > 1 && current >= 0 && current < displays.length
            ? senseMobileScreenTitle(senseMapDisplays(_pi)[current], displays[current].senseName, long: true)
            : '',
        direct: _m.touchMode,
        canInput: canInput,
        viewOnly: _m.keyboard && _m.viewOnly,
        mac: _pi.platform == kPeerPlatformMacOS,
        canCtrlAltDel: _canCtrlAltDel,
        unread: _chat.unread,
      ),
      picture: SenseMobileCanvas(key: _picture, id: widget.id, keys: _remoteKeys),
      padArea: (child) => RawTouchGestureDetectorRegion(ffi: gFFI, child: child),
      keyboardField: _field ? _softField() : const SizedBox.shrink(),
      keysOpen: _keysOpen,
      barOpen: _barOpen,
      mods: _mods,
      onBar: (v) => setState(() => _barOpen = v),
      onSheet: _openSheet,
      onKeyboard: _setKeys,
      onLeft: () => _input.tap(MouseButtons.left),
      onRight: () => _input.tap(MouseButtons.right),
      onMod: _toggleMod,
      onKey: _input.inputKey,
      onCtrlAltDel: _ctrlAltDel,
      onEnd: _layer.endByUser,
    );
  }

  Widget _softField() => TextField(
        key: _fieldKey,
        controller: _soft,
        focusNode: _softKeys,
        maxLines: null,
        keyboardType: TextInputType.multiline,
        textInputAction: TextInputAction.newline,
        autocorrect: false,
        enableSuggestions: false,
        showCursor: false,
        smartDashesType: SmartDashesType.disabled,
        smartQuotesType: SmartQuotesType.disabled,
        onChanged: _onSoft,
      );

  bool get _canCtrlAltDel =>
      _m.keyboard && !_m.viewOnly && (_pi.platform == kPeerPlatformLinux || _pi.sasEnabled);

  void _ctrlAltDel() => bind.sessionCtrlAltDel(sessionId: _sid);

  Widget? _sheetView() {
    void close() => _openSheet(null);
    switch (_sheet) {
      case null:
        return null;
      case SenseMobileSheetKind.chat:
        return SenseMobileChatSheet(name: _name, chat: _chat, onClose: close);
      case SenseMobileSheetKind.screens:
        final privacy = _privacy?.value ?? '';
        return SenseMobileScreensSheet(
          displays: senseMapDisplays(_pi),
          names: [for (final d in _pi.displays) d.senseName],
          current: _pi.currentDisplay,
          locked: privacy.isNotEmpty && !allowDisplaySwitchInPrivacyMode(_pi, privacy),
          onPick: _pickScreen,
          onClose: close,
        );
      case SenseMobileSheetKind.view:
        return SenseMobileViewSheet(
          name: _name,
          backend: _backend,
          direct: _m.touchMode,
          onDirect: _m.keyboard && !_m.viewOnly && !_m.isPeerAndroid ? _setDirect : null,
          notify: _notify,
          onClose: close,
        );
      case SenseMobileSheetKind.info:
        final q = gFFI.qualityMonitorModel.data;
        return SenseMobileInfoSheet(
          name: _name,
          weak: _layer.link.phase == SenseLinkPhase.weak,
          direct: _layer.direct,
          ms: senseParseMs(q.delay),
          fps: senseParseFps(q.fps),
          onClose: close,
        );
      case SenseMobileSheetKind.actions:
        final allowed = senseReadSessionGrants().allows(SenseGrant.privacyMode) || _ghostOn;
        final toggle = _ghostToggle;
        final note = _signals.privacyNote;
        final blocked = !allowed
            ? SenseSessionStrings.ghostUnavailableRights
            : !_ghostOn && _m.keyboard && _m.viewOnly
                ? SenseMobileStrings.ghostViewOnly
                : !_ghostOn && _ghostNeedsScreen1
                    ? SenseSessionStrings.ghostDisplay1
                    : toggle == null
                        ? SenseSessionStrings.ghostUnavailable
                        : null;
        return SenseMobileActionsSheet(
          name: _name,
          backend: _backend,
          ghostOn: _ghostOn,
          ghostNote: blocked ?? (note == null ? null : SenseSessionStrings.ghostNote(note)),
          onGhost: blocked != null
              ? null
              : (_) {
                  _signals.clearPrivacyNote();
                  toggle?.call();
                },
          note: SenseSessionNotes.lastText(widget.id),
          onNote: (text) => SenseSessionNotes.send(widget.id, text),
          notify: _notify,
          onClose: close,
        );
    }
  }
}
