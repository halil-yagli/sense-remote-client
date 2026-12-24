// Sense Remote: puts the Sense camera bars around the camera tabs of a camera window
// (`view_camera_tab_page.dart` → `pageViewBuilder`; YH O6 / O22 "Kamerayı görüntüle"). RustDesk's
// floating toolbar is not drawn in Sense windows (kSenseRemoteWindow), so these bars are the
// camera window's only controls: the top bar (computer, status) and the bar under the picture
// (camera choice, Görüntü al, Ekrana dön; prototype `.cbar`). The RustDesk tab strip stays
// (window buttons); the canvas is told both bars' heights so the camera image fits between them.
//
// Sürüm 14 KG (TK14-1, "öneri uygulandı"): the camera stays a window of its own, in the
// prototype's layout. Taking its picture into the session window is not safe: the camera
// session is a second session of the same computer id, and the GetX tag, `CurrentDisplayState`,
// `PrivacyModeState`, `ConnectionTypeState` and `stateGlobal` are all keyed by that id or global
// to the window, so the camera would overwrite the remote screen's display state.
//
// Sürüm 14 (GÖR-B bağlama): camera names come with the display list (`Display.senseName`); the
// Host camera's state (izin yok / başka uygulama kullanıyor / kamera yok / yetki kapalı) and fps
// from `session_sense_cam_state` (`{"view": true, ...}`), read once a second.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../../common.dart' show closeConnection, openMonitorInTheSameTab;
import '../../../common/shared_state.dart' show ConnectionType, ConnectionTypeState;
import '../../../desktop/pages/view_camera_page.dart' show ViewCameraPage;
import '../../../desktop/widgets/tabbar_widget.dart' show DesktopTabController, startDragging, toggleMaximize;
import '../../../models/model.dart' show FFI;
import '../../../models/platform_model.dart' show bind;
import '../../../models/state_model.dart' show stateGlobal;
import '../../tokens/sense_tokens.dart';
import '../session/layers/connect_cards.dart' show SenseConnectCard, SenseConnectCards, SenseConnectController;
import 'sense_camera_bar.dart';
import 'sense_camera_controls.dart';

class SenseCameraTabFrame extends StatefulWidget {
  const SenseCameraTabFrame({super.key, required this.controller, required this.child});

  final DesktopTabController controller;

  /// RustDesk's page view of the camera tabs.
  final Widget child;

  @override
  State<SenseCameraTabFrame> createState() => _SenseCameraTabFrameState();
}

class _SenseCameraTabFrameState extends State<SenseCameraTabFrame> {
  FFI? _ffi;
  bool _retryScheduled = false;

  /// Sürüm 14 (GÖR-B): what the core says about the Host camera (state, fps); read once a
  /// second while the window is open (cheap, synchronous).
  SenseCameraView? _view;
  Timer? _viewTimer;

  /// S22: the connecting card of the shown camera ([_cardFirst]).
  SenseConnectController? _cards;
  bool _cardUp = false;

  @override
  void initState() {
    super.initState();
    _viewTimer = Timer.periodic(const Duration(seconds: 1), (_) => _readView());
    // The canvas starts under the tab strip and this bar (state_model `tabBarHeight`).
    stateGlobal.senseBarHeight.value = SenseSizes.sessionToolbarHeight;
    // … and ends above the bar under the picture (O22).
    stateGlobal.senseBottomBarHeight.value = SenseSizes.sessionToolbarHeight;
  }

  @override
  void dispose() {
    _viewTimer?.cancel();
    stateGlobal.senseBottomBarHeight.value = 0;
    _ffi?.ffiModel.removeListener(_changed);
    _cards?.removeListener(_cardChanged);
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  /// S22: the card is seen instead of the notice: an error or a question, or "Bağlanılıyor" of a
  /// new try. The first connection's "Bağlanılıyor" waits for a picture that never comes while
  /// the camera is refused: there the notice stays on top.
  bool _cardFirst() {
    final c = _cards;
    final card = c?.card;
    if (card == null || c!.hidden) return false;
    final waiting = card == SenseConnectCard.connecting || card == SenseConnectCard.waitingAccept;
    return !waiting || (_ffi?.ffiModel.senseReconnecting ?? false);
  }

  /// The card's notifications come every second; only a change matters here. It may come while
  /// the page builds, so the rebuild waits.
  void _cardChanged() {
    if (_cardFirst() == _cardUp) return;
    scheduleMicrotask(_changed);
  }

  void _watchCard(FFI? ffi) {
    final c = ffi == null ? null : SenseConnectCards.find(ffi.id);
    if (!identical(c, _cards)) {
      _cards?.removeListener(_cardChanged);
      c?.addListener(_cardChanged);
      _cards = c;
    }
    _cardUp = _cardFirst();
  }

  void _readView() {
    final ffi = _ffi;
    if (ffi != null && !identical(SenseConnectCards.find(ffi.id), _cards)) _changed();
    final next = ffi == null
        ? null
        : SenseCameraView.parse(_try(() => bind.sessionSenseCamState(sessionId: ffi.sessionId), ''));
    if (next == _view) return;
    _view = next;
    _changed();
  }

  /// The selected tab's session, or null while its page is not built yet.
  FFI? _current() {
    final state = widget.controller.state.value;
    if (state.tabs.isEmpty) return null;
    final page = state.tabs[state.selected.clamp(0, state.tabs.length - 1)].page;
    if (page is! ViewCameraPage) return null;
    try {
      final ffi = page.ffi;
      if (!identical(ffi, _ffi)) {
        _ffi?.ffiModel.removeListener(_changed);
        ffi.ffiModel.addListener(_changed);
        _ffi = ffi;
        _view = null;
      }
      return ffi;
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

  static T _try<T>(T Function() f, T fallback) {
    try {
      return f();
    } catch (_) {
      return fallback;
    }
  }

  SenseCameraBarState _state(FFI? ffi) {
    if (ffi == null) return const SenseCameraBarState(name: '');
    final pi = ffi.ffiModel.pi;
    final alias = _try(() => bind.mainGetPeerOptionSync(id: ffi.id, key: 'alias'), '');
    final name = alias.isNotEmpty ? alias : (pi.hostname.isNotEmpty ? pi.hostname : ffi.id);
    final ct = _try<ConnectionType?>(() => ConnectionTypeState.find(ffi.id), null);
    final bool? relay = ct == null || !ct.isValid() ? null : ct.direct.value != ConnectionType.strDirect;
    final current = pi.currentDisplay < 0 ? 0 : pi.currentDisplay;
    final shown = current < pi.displays.length ? pi.displays[current] : null;
    // Sürüm 14 (GÖR-B): camera names from the display list, state and fps from the core.
    final names = [for (final d in pi.displays) d.senseName];
    final view = _view;
    return SenseCameraBarState(
      name: name,
      ready: pi.isSet.isTrue,
      cameras: pi.displays.length,
      current: current,
      relay: relay,
      names: names.any((n) => n.trim().isNotEmpty) ? names : null,
      width: shown?.width ?? 0,
      height: shown?.height ?? 0,
      fps: view?.fps ?? 0,
      problem: view?.problem,
    );
  }

  /// "Görüntü al": the stock screenshot of the camera session's current picture; the stock
  /// event handler saves it to İndirilenler and shows "Bu bilgisayara kaydedildi".
  void _take(FFI ffi) {
    final m = ffi.ffiModel;
    if (m.timerScreenshot != null) return;
    bind.sessionTakeScreenshot(sessionId: ffi.sessionId, display: m.pi.currentDisplay);
    m.timerScreenshot = Timer(const Duration(seconds: 30), () {
      m.timerScreenshot = null;
      _changed();
    });
    _changed();
  }

  @override
  Widget build(BuildContext context) {
    return Obx(() {
      // Rebuild on tab changes and selection.
      widget.controller.state.value.selected;
      final ffi = _current();
      _watchCard(ffi);
      final state = _state(ffi);
      // "Ekrana dön": the camera connection ends and its window closes; the session window it
      // was opened from stays as it was.
      void back() => closeConnection(id: ffi?.id);
      final problem = state.shownProblem;
      final hasPicture = state.ready && problem == SenseCameraProblem.none;
      return Column(children: [
        SenseCameraBar(
          state: state,
          scope: ffi?.id,
          onDragStart: () => startDragging(false),
          onDoubleTap: () => toggleMaximize(false).then((v) => stateGlobal.setMaximized(v)),
        ),
        Expanded(
          child: Stack(children: [
            Positioned.fill(child: widget.child),
            if (hasPicture)
              Positioned(left: 0, right: 0, top: 0, child: IgnorePointer(child: SenseCameraChips(state: state))),
            // S22: under the notice a connecting or error card was never seen.
            if (problem != SenseCameraProblem.none && !_cardUp)
              Positioned.fill(
                child: SenseCameraNotice(
                  problem: problem,
                  // With the "Bağlanılıyor" card, as every other retry.
                  onRetry: ffi == null
                      ? null
                      : () => ffi.ffiModel.reconnect(ffi.dialogManager, ffi.sessionId, false),
                  onBack: back,
                ),
              ),
          ]),
        ),
        SenseCameraControls(
          state: state,
          onPick: ffi == null
              ? null
              : (i) {
                  final pi = ffi.ffiModel.pi;
                  if (pi.currentDisplay != i) openMonitorInTheSameTab(i, ffi, pi);
                },
          onTake: ffi == null || !hasPicture || ffi.ffiModel.timerScreenshot != null ? null : () => _take(ffi),
          onBack: back,
        ),
      ]);
    });
  }
}
