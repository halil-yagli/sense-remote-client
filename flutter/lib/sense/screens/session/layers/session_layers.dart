// Sense Remote: the layers of one connection window, placed over everything in
// remote_page.dart (the top bar and popups included, YH O13 "her şeyin üstüne").
// While nothing is up the widget takes no clicks.
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart' show RenderBox;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../../../sense.dart';
import 'data/session_hub.dart';
import '../data/frame_rate.dart' show SenseFrameCap;
import '../popups/note/note_state.dart' show SenseSessionNotes;
import 'layer_controller.dart';
import 'layer_strings.dart';
import 'layer_spec.dart';
import 'layer_views.dart';
import 'link_machine.dart';
import 'session_end.dart' show SenseEndReason;

class SenseSessionLayers extends StatefulWidget {
  const SenseSessionLayers({
    super.key,
    required this.id,
    required this.controller,
    this.stripTop = SenseSizes.sessionToolbarHeight,
    this.listenToInput = true,
    this.shrinkTo,
  });

  /// Where the cards fly to (window coordinates); null = the logo of this window
  /// ([SenseDismissLogo], Sürüm 13 #180).
  final Offset? shrinkTo;

  /// Connection tab key (peer id).
  final String id;
  final SenseLayerController controller;

  /// The idle strip sits right under the top bar.
  final double stripTop;

  /// Mouse and keyboard anywhere in the window count as activity (O15).
  final bool listenToInput;

  @override
  State<SenseSessionLayers> createState() => _SenseSessionLayersState();
}

class _SenseSessionLayersState extends State<SenseSessionLayers> {
  final SenseToastController _toast = SenseToastController();
  int _recoveredSeen = 0;

  // Sürüm 12 (FO-A4): the note field of the ended card is open; the card was up last time.
  bool _noteOpen = false;
  bool _wasEnded = false;

  SenseLayerController get _c => widget.controller;

  @override
  void initState() {
    super.initState();
    _recoveredSeen = _c.recoveredSerial;
    _wasEnded = _c.ended != null;
    SenseSessionNotes.status(widget.id).addListener(_repaint);
    _c.addListener(_changed);
    SenseLayerController.attach(widget.id, _c);
    SenseSessionHub.register(widget.id, _c.onMessage);
    if (widget.listenToInput) {
      GestureBinding.instance.pointerRouter.addGlobalRoute(_onPointer);
      HardwareKeyboard.instance.addHandler(_onKey);
      // ignore: deprecated_member_use
      RawKeyboard.instance.addListener(_onRawKey);
    }
  }

  @override
  void dispose() {
    _c.removeListener(_changed);
    SenseSessionNotes.status(widget.id).removeListener(_repaint);
    SenseLayerController.detach(widget.id, _c);
    // Sürüm 13 (#180): the connection's layers are gone for good: their dots go with them.
    if (SenseLayerController.find(widget.id) == null) {
      SenseDismissStack.find(widget.id)?.sync((k) => !_kinds.contains(k));
    }
    SenseSessionHub.unregister(widget.id, _c.onMessage);
    if (widget.listenToInput) {
      GestureBinding.instance.pointerRouter.removeGlobalRoute(_onPointer);
      HardwareKeyboard.instance.removeHandler(_onKey);
      // ignore: deprecated_member_use
      RawKeyboard.instance.removeListener(_onRawKey);
    }
    _toast.dispose();
    super.dispose();
  }

  // Sürüm 11 (O4): the routes are global to the window, so with connections in tabs every
  // tab heard every input. Only input on this tab's area (the one on screen) counts.
  void _onPointer(PointerEvent e) {
    if (e is PointerMoveEvent ||
        e is PointerHoverEvent ||
        e is PointerDownEvent ||
        e is PointerScrollEvent) {
      if (_onScreen(at: e.position)) _c.activity();
    }
  }

  bool _onKey(KeyEvent e) {
    if (_onScreen()) _c.activity();
    return false;
  }

  // Sürüm 21: while the keyboard belongs to the remote computer the key grab (src/keyboard.rs)
  // takes every press; only the release comes to this window. [HardwareKeyboard] drops a release
  // whose press it did not see, [RawKeyboard] still reports it. Only "a key was used" is taken:
  // which key it was is not read, kept or logged. A held key gives no release, so it does not
  // keep the connection open.
  // ignore: deprecated_member_use
  void _onRawKey(RawKeyEvent e) {
    // ignore: deprecated_member_use
    if (e is RawKeyUpEvent && _onScreen()) _c.activity();
  }

  /// This connection's area is laid out on screen (a tab in the background is not), and
  /// [at] (window coordinates) is inside it when given.
  bool _onScreen({Offset? at}) {
    if (!mounted) return false;
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.attached || !box.hasSize) return false;
    final rect = box.localToGlobal(Offset.zero) & box.size;
    if (at != null) return rect.contains(at);
    final window = MediaQuery.maybeSizeOf(context);
    return window == null || rect.overlaps(Offset.zero & window);
  }

  void _repaint() {
    if (mounted) setState(() {});
  }

  // ---- Sürüm 13 (#180): "×" on every layer; the dot on the logo while the condition holds ----
  static const _kinds = {'weak', 'lost', 'ended', 'waiting', 'idle'};

  SenseDismissStack get _stack => SenseDismissStack.of(widget.id);

  void _hideLink() {
    final lost = _c.link.phase == SenseLinkPhase.lost;
    _c.minimize();
    if (!_c.minimized) return;
    _stack.dismiss(lost ? 'lost' : 'weak', lost ? SenseDismissLevel.err : SenseDismissLevel.warn, _c.restoreCard);
  }

  void _hideEnded() {
    final r = _c.ended?.reason;
    _c.hideEnded();
    if (!_c.endHidden) return;
    final mild = r == SenseEndReason.self || r == SenseEndReason.busy;
    _stack.dismiss('ended', mild ? SenseDismissLevel.warn : SenseDismissLevel.err, _c.showEnded);
  }

  void _hideWaiting() {
    _c.hideWaiting();
    if (_c.waitingHidden) _stack.dismiss('waiting', SenseDismissLevel.warn, _c.showWaiting);
  }

  void _hideIdle() {
    _c.hideIdle();
    if (_c.idleHidden) _stack.dismiss('idle', SenseDismissLevel.warn, _c.showIdle);
  }

  /// Prototype `disSync`: a closed card whose condition went away (or that opened again from
  /// somewhere else) loses its dot.
  void _syncDismissed() {
    final link = _c.link.phase;
    final still = <String>{
      if (_c.minimized) link == SenseLinkPhase.lost ? 'lost' : 'weak',
      if (_c.endHidden) 'ended',
      if (_c.waitingHidden) 'waiting',
      if (_c.idleHidden) 'idle',
    };
    SenseDismissStack.find(widget.id)?.sync((k) => !_kinds.contains(k) || still.contains(k));
  }

  void _changed() {
    _syncDismissed();
    // Sürüm 12 (FO-A4): connected again from the ended card: a new note for the new session.
    final ended = _c.ended != null;
    if (_wasEnded && !ended) {
      SenseSessionNotes.reset(widget.id);
      _noteOpen = false;
    }
    _wasEnded = ended;
    if (_c.recoveredSerial != _recoveredSeen) {
      _recoveredSeen = _c.recoveredSerial;
      _toast.show(SenseLayerStrings.recovered);
    }
    if (mounted) setState(() {});
  }

  /// Sürüm 12 (FO-A4): "Not ekle" on the ended card: the field opens, the count waits.
  void _openNote() {
    setState(() => _noteOpen = true);
    _c.holdHome = true;
  }

  /// "Kaydet": the note goes out (an empty one is not sent); the count starts again.
  void _saveNote(String text) {
    SenseSessionNotes.send(widget.id, text);
    setState(() => _noteOpen = false);
    _c.holdHome = false;
  }

  @override
  Widget build(BuildContext context) {
    final ended = _c.ended;
    final link = _c.link;
    final idle = _c.idle;
    // Sürüm 13 (#180): every card flies into the logo with "×" / Esc and back from it.
    Widget Function(double appear, double shrink, Offset to)? layer;
    String? layerKey;
    var hidden = false;
    VoidCallback? hide;
    if (ended != null) {
      layerKey = 'ended';
      hidden = _c.endHidden;
      hide = _hideEnded;
      layer = (t, s, to) => SenseEndedLayer(
            summary: ended,
            backHomeIn: _c.backHomeIn,
            reconnect: _c.reconnectState,
            failed: _c.reconnectFailed,
            onClose: _c.closeEnded,
            onReconnect: _c.reconnectEnded,
            appear: t,
            note: SenseSessionNotes.status(widget.id).value,
            noteOpen: _noteOpen,
            onAddNote: SenseSessionNotes.canSend(widget.id) ? _openNote : null,
            onSaveNote: _saveNote,
            onHide: _hideEnded,
            shrink: s,
            shrinkTo: widget.shrinkTo ?? to,
          );
    } else if (link.layerUp) {
      // Weak → lost keeps the layer (no second fade); the lost card has its "×" too.
      layerKey = 'link';
      hidden = _c.minimized;
      // #166 review E-1: Esc only on cards that cover the window; the weak card takes none
      // ("×" only), the lost one does.
      hide = link.phase == SenseLinkPhase.lost ? _hideLink : null;
      layer = (t, s, to) => SenseLinkLayer(
            view: link,
            onEnd: _c.endByUser,
            onMinimize: _hideLink,
            appear: t,
            shrink: s,
            shrinkTo: widget.shrinkTo ?? to,
          );
    } else if (_c.waitingImage) {
      // Sürüm 11 (#121): logged in, no picture yet: say so instead of a black screen.
      layerKey = 'waiting';
      hidden = _c.waitingHidden;
      hide = _hideWaiting;
      layer = (t, s, to) => SenseWaitingImageLayer(
          direct: _c.direct,
          onEnd: _c.endByUser,
          appear: t,
          onClose: _hideWaiting,
          shrink: s,
          shrinkTo: widget.shrinkTo ?? to);
    } else if (_c.infoOpen) {
      // Sürüm 10 (#110): the card opened from the logo area while the link is good. It closes
      // once (no dot): its own flight ([SenseOneShotFlight]). Sürüm 14 (#186): in the middle,
      // over a blurred screen.
      layerKey = 'info';
      layer = (t, s, to) => SenseLinkInfoLayer(
          view: link,
          direct: _c.direct,
          serverName: _c.serverName,
          frame: SenseFrameCap.of(widget.id).value,
          onClose: _c.closeInfo,
          appear: t);
    }
    final build = layer;
    return SenseToastHost(
      controller: _toast,
      child: Stack(
        children: [
          if (idle.warning && ended == null)
            Positioned(
              top: widget.stripTop,
              left: 0,
              right: 0,
              child: SenseFlyToLogo(
                key: const ValueKey('sense-fly-idle'),
                scope: widget.id,
                hidden: _c.idleHidden,
                // A strip takes no Esc (the remote screen keeps it); "×" closes it.
                child: SenseIdleStrip(secondsLeft: idle.secondsLeft, onContinue: _c.keepGoing, onClose: _hideIdle),
              ),
            ),
          if (build != null)
            Positioned.fill(
              child: layerKey == 'info'
                  ? _FadeIn(key: const ValueKey('info'), builder: (t) => build(t, 0, Offset.zero))
                  : SenseFlyToLogo(
                      key: ValueKey('sense-fly-$layerKey'),
                      scope: widget.id,
                      hidden: hidden,
                      onEscape: hide,
                      builder: (context, s, to) =>
                          _FadeIn(key: ValueKey(layerKey), builder: (t) => build(t, s, to)),
                    ),
            ),
        ],
      ),
    );
  }
}

/// Layer appearance (YH T4 "Katman belirmesi").
class _FadeIn extends StatelessWidget {
  const _FadeIn({super.key, required this.builder});

  final Widget Function(double appear) builder;

  @override
  Widget build(BuildContext context) {
    final off = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    if (off) return builder(1);
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: SenseMotion.layerFadeLong.duration,
      curve: SenseMotion.layerFadeLong.curve,
      builder: (context, v, _) => builder(v),
    );
  }
}
