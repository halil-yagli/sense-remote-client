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

  @override
  void initState() {
    super.initState();
    // The canvas starts under the tab strip and this bar (state_model `tabBarHeight`).
    stateGlobal.senseBarHeight.value = SenseSizes.sessionToolbarHeight;
    // … and ends above the bar under the picture (O22).
    stateGlobal.senseBottomBarHeight.value = SenseSizes.sessionToolbarHeight;
  }

  @override
  void dispose() {
    stateGlobal.senseBottomBarHeight.value = 0;
    _ffi?.ffiModel.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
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
    return SenseCameraBarState(
      name: name,
      ready: pi.isSet.isTrue,
      cameras: pi.displays.length,
      current: current,
      relay: relay,
      width: shown?.width ?? 0,
      height: shown?.height ?? 0,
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
            if (problem != SenseCameraProblem.none)
              Positioned.fill(
                child: SenseCameraNotice(
                  problem: problem,
                  onRetry: ffi == null ? null : () => bind.sessionReconnect(sessionId: ffi.sessionId, forceRelay: false),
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
