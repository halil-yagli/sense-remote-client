// Sense Remote: the chat on the Controller window (YH O10, O11 sesli, O12,
// #62). The Sense icon sits at the bottom right of the remote screen and can be
// dragged; a press opens the chat next to it (bottom half: grows up; right
// half: right-aligned to the icon). "–" turns it back into the icon; there is
// no close. Only one popup at a time (T7): opening the chat closes the open
// popup, and any popup opening turns the chat back into the icon.
//
// Sürüm 15 (#196 A): a video call lives inside the chat (stage, one button row). While
// the call shows video, "–" — and another popup opening (the one exception to T7: the
// chat is not closed, it gets small) — turn the chat into the call card at the icon's
// corner, not the icon; the pictures go on. ⤢ widens the chat to 640 px.
//
// Pure layout + behaviour; the connection is wired in session_chat.dart.

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import '../../../sense.dart';
import '../../../strings/chat.dart';
import '../../shared/chat/chat_controller.dart';
import '../../shared/chat/chat_popup.dart';
import '../../shared/call/call_card.dart';
import '../../shared/call/call_flow.dart';
import '../../shared/call/call_hub.dart';
import '../../shared/call/call_stage.dart';
import '../../shared/call/data/cam_state.dart';
import '../popups/status/status_widgets.dart' show SenseChatIconPlacement;
import 'chat_icon.dart';
import 'chat_notice.dart';

abstract final class SenseChatLayerSize {
  /// Icon start: 20 px from the bottom-right corner (`.chatico`).
  static const double iconInset = 20;

  /// The icon never goes closer than this to an edge.
  static const double iconEdge = 8;

  /// The popup keeps this gap to the area's edges (`.side`).
  static const double popupEdge = 10;

  /// Notification card gap from the bottom-right corner.
  static const double noticeInset = 20;

  /// Sürüm 14: ringing card from the top (`.p14ring`).
  static const double callCardTop = 14;
}

class SenseChatLayer extends StatefulWidget {
  const SenseChatLayer({
    super.key,
    required this.controller,
    required this.computerName,
    this.labels = SenseChatLabels.controller,
    this.popups,
    this.windowFocused,
    this.onBringToFront,
    this.systemNotify,
    this.pickFiles,
    this.dropBuilder,
    this.animate = true,
    this.iconPlacement,
    this.callHub,
    this.callFlow,
    this.callTop = 0,
    this.callPicture,
  });

  final SenseChatController controller;

  /// Sürüm 14 (O11): the video call of this connection — the stage in the chat (Sürüm
  /// 15 #196), the call card at the icon, camera ring on the icon. Null = voice only.
  final SenseCallHub? callHub;

  /// Sürüm 14 (O11 G-A1 G-A2): ringing card at the top centre, 30 sn, "Cevap yok".
  final SenseCallFlow? callFlow;

  /// The ringing card stays below this (the session bar).
  final double callTop;

  /// Goldens: a still picture for the stage.
  final SenseCallPicture? callPicture;

  /// Sense Remote (C1): where the icon is, for the right popups to end above it.
  final ValueNotifier<SenseChatIconPlacement?>? iconPlacement;

  /// Remote computer's name for the notification card.
  final String computerName;
  final SenseChatLabels labels;

  /// The window's popup holder (T7 one popup). Null when the window has none.
  final SensePopupController? popups;

  /// True while the window has focus; the card shows only when it is false.
  /// Null = always focused (no card).
  final ValueListenable<bool>? windowFocused;

  /// Brings the window forward (card press).
  final VoidCallback? onBringToFront;

  /// #62 (D3e): shows an operating-system notification (title, body); true
  /// when the system showed it. Then the in-app card is not drawn, and the
  /// chat opens the next time the window gets the focus (a press on the
  /// notification brings the window forward). Null or false: the in-app card.
  final Future<bool> Function(String title, String body)? systemNotify;
  final Future<List<String>> Function()? pickFiles;
  final SenseFileDropBuilder? dropBuilder;
  final bool animate;

  @override
  State<SenseChatLayer> createState() => SenseChatLayerState();
}

class SenseChatLayerState extends State<SenseChatLayer> {
  /// Top-left of the icon; null = the default corner.
  Offset? _icon;
  Size _area = Size.zero;
  StreamSubscription<SenseChatIncoming>? _sub;
  SenseChatIncoming? _notice;

  /// A system notification was shown: open the chat when the focus returns.
  bool _openOnFocus = false;
  ValueListenable<bool>? _focusSource;
  bool _noticeVisible = false;
  Timer? _noticeTimer;

  SenseChatController get c => widget.controller;

  /// Icon position in the layer (tests).
  Offset get iconOffset => _iconAt(_area);
  bool get noticeVisible => _noticeVisible;

  @override
  void initState() {
    super.initState();
    _sub = c.incoming.listen(_onIncoming);
    widget.popups?.addListener(_onPopups);
    c.addListener(_onChat);
    widget.callHub?.addListener(_onHub);
    _watchFocus(widget.windowFocused);
  }

  void _onHub() {
    if (mounted) setState(() {});
  }

  void _watchFocus(ValueListenable<bool>? source) {
    _focusSource?.removeListener(_onFocus);
    _focusSource = source;
    source?.addListener(_onFocus);
  }

  void _onFocus() {
    if (!_focused || !_openOnFocus) return;
    _openOnFocus = false;
    if (mounted && !c.isOpen) c.open();
  }

  @override
  void didUpdateWidget(SenseChatLayer old) {
    super.didUpdateWidget(old);
    if (old.controller != widget.controller) {
      _sub?.cancel();
      _sub = c.incoming.listen(_onIncoming);
      old.controller.removeListener(_onChat);
      c.addListener(_onChat);
    }
    if (old.popups != widget.popups) {
      old.popups?.removeListener(_onPopups);
      widget.popups?.addListener(_onPopups);
    }
    if (old.windowFocused != widget.windowFocused) _watchFocus(widget.windowFocused);
    if (old.callHub != widget.callHub) {
      old.callHub?.removeListener(_onHub);
      widget.callHub?.addListener(_onHub);
    }
  }

  @override
  void dispose() {
    _sub?.cancel();
    _noticeTimer?.cancel();
    widget.popups?.removeListener(_onPopups);
    _focusSource?.removeListener(_onFocus);
    c.removeListener(_onChat);
    widget.callHub?.removeListener(_onHub);
    super.dispose();
  }

  bool _wasOpen = false;

  void _onChat() {
    // Chat opened: close the other popup (one popup at a time).
    if (c.isOpen && !_wasOpen) {
      _openOnFocus = false;
      widget.popups?.close();
      _hideNotice();
    }
    _wasOpen = c.isOpen;
    if (mounted) setState(() {});
  }

  void _onPopups() {
    // Another popup opened: the chat goes back to the icon (during a video call: to the
    // call card, #196).
    if (widget.popups?.isOpen == true && c.isOpen) c.minimize();
  }

  bool get _focused => widget.windowFocused?.value ?? true;

  void _onIncoming(SenseChatIncoming m) {
    if (_focused) return;
    final author = widget.labels.peer;
    final notice = SenseChatIncoming(
      text: m.isFile
          ? SenseChatStrings.noticeFile(author, m.text)
          : SenseChatStrings.noticeBody(author, m.text),
      isFile: m.isFile,
      at: m.at,
    );
    final notify = widget.systemNotify;
    if (notify == null) {
      _showNotice(notice);
      return;
    }
    // #62: the operating system's notification; the in-app card only when the
    // system could not show it.
    notify(SenseChatStrings.noticeTitle(widget.computerName), notice.text)
        .catchError((_) => false)
        .then((shown) {
      if (!mounted) return;
      if (shown) {
        _openOnFocus = true;
        // The focus may have come back while the system was asked.
        _onFocus();
      } else if (!_focused) {
        _showNotice(notice);
      }
    });
  }

  void _showNotice(SenseChatIncoming notice) {
    setState(() {
      _notice = notice;
      _noticeVisible = true;
    });
    _noticeTimer?.cancel();
    _noticeTimer = Timer(SenseChatNoticeSize.hold, _hideNotice);
  }

  void _hideNotice() {
    _noticeTimer?.cancel();
    _noticeTimer = null;
    if (_noticeVisible && mounted) setState(() => _noticeVisible = false);
  }

  void _closeNotice() {
    _hideNotice();
    if (mounted) setState(() => _notice = null);
  }

  void _noticeTap() {
    widget.onBringToFront?.call();
    _hideNotice();
    c.open();
  }

  Offset _iconAt(Size area) {
    const s = SenseSizes.chatIcon;
    final def = Offset(area.width - s - SenseChatLayerSize.iconInset,
        area.height - s - SenseChatLayerSize.iconInset);
    final p = _icon ?? def;
    const e = SenseChatLayerSize.iconEdge;
    return Offset(
      p.dx.clamp(e, math.max(e, area.width - s - e)),
      p.dy.clamp(e, math.max(e, area.height - s - e)),
    );
  }

  void _drag(Offset delta) {
    setState(() => _icon = _iconAt(_area) + delta);
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, box) {
      _area = Size(box.maxWidth, box.maxHeight);
      final icon = _iconAt(_area);
      final place = widget.iconPlacement;
      if (place != null) {
        final next = SenseChatIconPlacement(
            icon: icon & const Size.square(SenseSizes.chatIcon), area: _area);
        if (place.value != next) {
          WidgetsBinding.instance.addPostFrameCallback((_) => place.value = next);
        }
      }
      final hub = widget.callHub;
      final flow = widget.callFlow;
      return Stack(clipBehavior: Clip.none, children: [
        if (flow != null)
          Positioned(
            left: 0,
            right: 0,
            top: widget.callTop + SenseChatLayerSize.callCardTop,
            child: Center(
              child: SenseCallCard(
                flow: flow,
                peerName: widget.labels.peer,
                video: hub?.state.videoCall ?? false,
                // #196: with the chat open a video call rings in its stage.
                ringInChat: c.isOpen && (hub?.ringVideo ?? false),
              ),
            ),
          ),
        if (!c.isOpen && (hub?.showVideo ?? false)) _miniCard(icon, hub!),
        if (!c.isOpen && !(hub?.showVideo ?? false))
          Positioned(
            left: icon.dx,
            top: icon.dy,
            child: SenseChatIcon(
              unread: c.unread,
              inCall: c.phase == SenseCallPhase.active || c.phase == SenseCallPhase.calling,
              camOn: hub != null && hub.running && hub.state.video && hub.state.me == SenseCamStatus.on,
              transferring: c.transferring,
              onTap: c.open,
              onDrag: _drag,
            ),
          ),
        if (c.isOpen) _popup(context, icon),
        if (_notice != null)
          Positioned(
            right: SenseChatLayerSize.noticeInset,
            bottom: SenseChatLayerSize.noticeInset + SenseSizes.chatIcon,
            child: SenseChatNoticeSlide(
              visible: _noticeVisible,
              // Sürüm 13 (#180): "×" / Esc fly the notice into the logo; it is gone then.
              child: SenseOneShotFlight(
                onClose: _closeNotice,
                builder: (close) => SenseChatNotice(
                  computer: widget.computerName,
                  line: _notice!.text,
                  onTap: _noticeTap,
                  onClose: close,
                ),
              ),
            ),
          ),
      ]);
    });
  }

  /// #196 A: the call card (264 px) in the icon's place, pinned to the icon's corner like
  /// the chat; not dragged.
  Widget _miniCard(Offset icon, SenseCallHub hub) {
    const s = SenseSizes.chatIcon;
    const edge = SenseChatLayerSize.popupEdge;
    const width = SenseCallStageSize.miniWidth;
    final w = _area.width;
    final h = _area.height;
    final rightHalf = icon.dx + s / 2 > w / 2;
    final bottomHalf = icon.dy + s / 2 > h / 2;
    return Positioned(
      key: const Key('sense-call-mini-slot'),
      left: rightHalf ? null : math.min(math.max(edge, icon.dx), math.max(edge, w - width - edge)),
      right: rightHalf ? math.min(math.max(edge, w - (icon.dx + s)), math.max(edge, w - width - edge)) : null,
      top: bottomHalf ? null : math.max(edge, icon.dy),
      bottom: bottomHalf ? math.max(edge, h - (icon.dy + s)) : null,
      child: SenseCallMiniCard(
        hub: hub,
        peerName: widget.labels.peer,
        unread: c.unread,
        onOpen: c.open,
        picture: widget.callPicture,
      ),
    );
  }

  Widget _popup(BuildContext context, Offset icon) {
    const s = SenseSizes.chatIcon;
    const edge = SenseChatLayerSize.popupEdge;
    final w = _area.width;
    final h = _area.height;
    final windowWidth = MediaQuery.maybeSizeOf(context)?.width ?? w;
    final hub = widget.callHub;
    // #196 A (prototype `.ks-pane`): during a video call the chat is 440 px at every window
    // size (1280×720 too) and ⤢ makes it 640 px; never wider than the area.
    final wanted = hub != null && (hub.showVideo || hub.ringVideo)
        ? (hub.showVideo && hub.wide ? SenseCallStageSize.wideChat : SenseCallStageSize.chat)
        : SenseLayout.popupWidth(windowWidth);
    final width = math.min(wanted, math.max(0.0, w - 2 * edge));
    final rightHalf = icon.dx + s / 2 > w / 2;
    final bottomHalf = icon.dy + s / 2 > h / 2;
    final right = math.max(edge, w - (icon.dx + s));
    final left = math.max(edge, icon.dx);
    final bottom = math.max(edge, h - (icon.dy + s));
    final top = math.max(edge, icon.dy);
    final maxHeight = math.max(0.0, bottomHalf ? h - bottom - edge : h - top - edge);
    return Positioned(
      key: const Key('sense-chat-slot'),
      left: rightHalf ? null : math.min(left, math.max(edge, w - width - edge)),
      right: rightHalf ? math.min(right, math.max(edge, w - width - edge)) : null,
      top: bottomHalf ? null : top,
      bottom: bottomHalf ? bottom : null,
      width: width,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxHeight),
        child: SenseChatPopup(
          controller: c,
          labels: widget.labels,
          onMinimize: c.minimize,
          pickFiles: widget.pickFiles,
          dropBuilder: widget.dropBuilder,
          from: bottomHalf ? SensePopupFrom.bottom : SensePopupFrom.top,
          animateIn: widget.animate,
          videoCall: widget.callHub?.state.videoCall ?? false,
          callHub: widget.callHub,
          callFlow: widget.callFlow,
          callPicture: widget.callPicture,
          canWiden: true,
        ),
      ),
    );
  }
}
