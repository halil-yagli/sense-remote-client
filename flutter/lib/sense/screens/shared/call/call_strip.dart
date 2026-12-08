// Sense Remote: the one button row of a video call (prototype `#kamera-sohbet` A
// `.ks-ctl`, Sürüm 15 #196): Mikrofon and Kamera (each with ▾ for its list), a short
// status, the call's time and red "Aramayı bitir" ("Bitir" on the call card). It sits under
// the stage inside the chat; the buttons are no longer in two places. No screen sharing
// button (#195).

import 'dart:ui' show FontFeature;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../sense.dart';
import '../../../strings/call.dart';
import '../chat/chat_call.dart';
import 'call_hub.dart';
import 'data/cam_state.dart';

abstract final class SenseCallStripSize {
  /// `.ks-cb` 34×30, `.ks-dd` 18×30.
  static const double button = 34;
  static const double caret = 18;
  static const double height = 30;
  static const double gap = 6;
  static const double icon = 15;
  static const double radius = 7;

  /// `.strip .dm{width:290px}`.
  static const double menu = 290;
  static const double menuGap = 6;
  static const double offFill = 0.14;
  static const double offLine = 0.45;
  static const double faded = 0.5;
}

class SenseCallStrip extends StatelessWidget {
  const SenseCallStrip({
    super.key,
    required this.hub,
    required this.elapsed,
    required this.onEnd,
    this.endLabel = SenseCallStrings.endCall,
  });

  final SenseCallHub hub;
  final Duration elapsed;
  final VoidCallback onEnd;

  /// "Aramayı bitir" in the chat, "Bitir" on the narrow call card.
  final String endLabel;

  @override
  Widget build(BuildContext context) {
    final s = hub.state;
    final cam = senseCamButtonLook(s);
    final status = cam.status;
    return SizedBox(
      key: const Key('sense-call-strip'),
      height: SenseCallStripSize.height,
      child: Row(children: [
        SenseMicButton(
          call: hub.chat.call,
          muted: !hub.micOn,
          setMuted: (m) => hub.setMic(!m),
          menuWidth: SenseCallStripSize.menu,
          trigger: (context, {required open, required muted, required openMenu}) => _Pair(
            keyName: 'mic',
            glyph: SenseGlyphKind.mic,
            off: muted,
            open: open,
            tip: muted ? SenseCallStrings.micOffTip : SenseCallStrings.micOn,
            menuTip: SenseCallStrings.micMenu,
            onPress: () => hub.setMic(muted),
            onMenu: openMenu,
          ),
        ),
        if (cam.shown) ...[
          const SizedBox(width: SenseCallStripSize.gap),
          _CameraButton(hub: hub, look: cam),
        ],
        if (status != null) ...[
          const SizedBox(width: SenseCallStripSize.gap),
          Flexible(
            child: Text(
              status,
              key: const Key('sense-call-strip-status'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: SenseTextStyles.of(
                size: SenseFontSize.hintSmall,
                color: cam.shown ? SenseColors.dangerTextSoft : SenseColors.textMuted,
              ),
            ),
          ),
        ],
        const Spacer(),
        Text(
          senseCallMmss(elapsed),
          key: const Key('sense-call-strip-time'),
          style: SenseTextStyles.of(
            size: SenseFontSize.hint,
            color: SenseColors.textSecondary,
          ).copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
        ),
        const SizedBox(width: SenseCallStripSize.gap),
        SenseButton(
          key: const Key('sense-call-strip-end'),
          label: endLabel,
          kind: SenseButtonKind.danger,
          size: SenseButtonSize.small,
          onPressed: onEnd,
        ),
      ]),
    );
  }
}

/// Icon button + ▾ (`.cwrap .ib` + `.dd`). [off] = red tint (microphone / camera off).
class _Pair extends StatelessWidget {
  const _Pair({
    required this.keyName,
    required this.glyph,
    required this.off,
    required this.open,
    required this.tip,
    required this.menuTip,
    required this.onPress,
    required this.onMenu,
    this.enabled = true,
  });

  final String keyName;
  final SenseGlyphKind glyph;
  final bool off;
  final bool open;
  final bool enabled;
  final String tip;
  final String menuTip;
  final VoidCallback onPress;
  final VoidCallback onMenu;

  @override
  Widget build(BuildContext context) {
    final fg = off ? SenseColors.dangerTextSoft : SenseColors.text;
    Color fill(SenseInteractionState s) =>
        off ? SenseColors.hot.withOpacity(SenseCallStripSize.offFill) : (s.hovered ? SenseColors.hover : SenseColors.bg);
    final line = open
        ? SenseColors.text
        : (off ? SenseColors.hot.withOpacity(SenseCallStripSize.offLine) : SenseColors.line);
    const left = BorderRadius.horizontal(left: Radius.circular(SenseCallStripSize.radius));
    const right = BorderRadius.horizontal(right: Radius.circular(SenseCallStripSize.radius));
    final pair = Row(mainAxisSize: MainAxisSize.min, children: [
      SenseInteractive(
        key: Key('sense-call-$keyName'),
        onTap: enabled ? onPress : null,
        tooltip: tip,
        semanticLabel: tip,
        toggled: !off,
        builder: (context, s) => SenseFocusRing(
          visible: s.focused,
          radius: SenseCallStripSize.radius,
          child: Container(
            width: SenseCallStripSize.button,
            height: SenseCallStripSize.height,
            alignment: Alignment.center,
            decoration: BoxDecoration(color: fill(s), border: Border.all(color: line), borderRadius: left),
            child: SenseGlyph(glyph, size: SenseCallStripSize.icon, color: fg),
          ),
        ),
      ),
      SenseInteractive(
        key: Key('sense-call-$keyName-menu'),
        onTap: enabled ? onMenu : null,
        tooltip: menuTip,
        semanticLabel: menuTip,
        builder: (context, s) => SenseFocusRing(
          visible: s.focused,
          radius: SenseCallStripSize.radius,
          child: Container(
            width: SenseCallStripSize.caret,
            height: SenseCallStripSize.height,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: fill(s),
              border: Border(
                top: BorderSide(color: line),
                right: BorderSide(color: line),
                bottom: BorderSide(color: line),
              ),
              borderRadius: right,
            ),
            child: const SenseGlyph(SenseGlyphKind.caretDown, size: SenseFontSize.capsSmall, color: SenseColors.textDim),
          ),
        ),
      ),
    ]);
    return enabled ? pair : Opacity(opacity: SenseCallStripSize.faded, child: pair);
  }
}

/// Kamera + ▾ and its list: cameras of this computer, then "Kamerayı kapat".
class _CameraButton extends StatefulWidget {
  const _CameraButton({required this.hub, required this.look});

  final SenseCallHub hub;
  final SenseCamButtonLook look;

  @override
  State<_CameraButton> createState() => _CameraButtonState();
}

class _CameraButtonState extends State<_CameraButton> {
  final OverlayPortalController _portal = OverlayPortalController();
  final LayerLink _link = LayerLink();
  final Object _tapGroup = Object();

  void _toggle() {
    if (_portal.isShowing) {
      setState(_portal.hide);
    } else {
      widget.hub.loadCameras();
      setState(_portal.show);
    }
  }

  void _close() {
    if (_portal.isShowing) setState(_portal.hide);
  }

  @override
  Widget build(BuildContext context) {
    final look = widget.look;
    return TapRegion(
      groupId: _tapGroup,
      onTapOutside: (_) => _close(),
      child: CompositedTransformTarget(
        link: _link,
        child: OverlayPortal(
          controller: _portal,
          overlayChildBuilder: _menu,
          child: _Pair(
            keyName: 'cam',
            glyph: SenseGlyphKind.camera,
            off: !look.on,
            open: _portal.isShowing,
            enabled: look.enabled,
            tip: look.on ? SenseCallStrings.camOnTip : SenseCallStrings.camOffTip,
            menuTip: SenseCallStrings.camMenu,
            onPress: widget.hub.toggleCamera,
            onMenu: _toggle,
          ),
        ),
      ),
    );
  }

  Widget _menu(BuildContext context) {
    final hub = widget.hub;
    final on = widget.look.on;
    return CompositedTransformFollower(
      link: _link,
      targetAnchor: Alignment.bottomLeft,
      followerAnchor: Alignment.topLeft,
      offset: const Offset(0, SenseCallStripSize.menuGap),
      showWhenUnlinked: false,
      child: Align(
        alignment: Alignment.topLeft,
        child: TapRegion(
          groupId: _tapGroup,
          child: CallbackShortcuts(
            bindings: {const SingleActivator(LogicalKeyboardKey.escape): _close},
            child: FocusScope(
              autofocus: true,
              child: ListenableBuilder(
                listenable: hub,
                builder: (context, _) => Container(
                  key: const Key('sense-cam-menu'),
                  width: SenseCallStripSize.menu,
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  decoration: BoxDecoration(
                    color: SenseColors.surface,
                    border: Border.all(color: SenseColors.line),
                    borderRadius: BorderRadius.circular(SenseRadii.categoryLarge),
                    boxShadow: [
                      BoxShadow(color: SenseColors.bg.withOpacity(0.7), offset: const Offset(0, 18), blurRadius: 50),
                    ],
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const SenseCallMenuHeader(SenseCallStrings.camsHeader),
                      for (var i = 0; i < hub.cameras.length; i++)
                        SenseCallMenuItem(
                          key: Key('sense-cam-item-$i'),
                          label: hub.cameras[i].name,
                          selected: on && hub.cameras[i].id == hub.cameraId,
                          onTap: () {
                            _close();
                            hub.chooseCamera(hub.cameras[i].id);
                          },
                        ),
                      Container(height: 1, margin: const EdgeInsets.symmetric(vertical: 6), color: SenseColors.line),
                      SenseCallMenuItem(
                        key: const Key('sense-cam-off'),
                        label: SenseCallStrings.camOffItem,
                        selected: !on,
                        danger: true,
                        onTap: () {
                          _close();
                          hub.stopCamera();
                        },
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
