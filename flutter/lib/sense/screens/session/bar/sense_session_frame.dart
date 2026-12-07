// Sense Remote: the session window frame (YH O1, O2, O7). The 46 px bar on top, the remote
// screen under it (the bar never covers it), the Sense island hanging from the bar's
// bottom edge, the 3 px navy → purple ghost line on top of the screen while ghost mode is
// on, and the open list hanging under its button. A tap outside the list closes it; a
// choice keeps it open and shows a short notification.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../components/sense_dismiss.dart' show SenseOneShotFlight, SenseOneShotFlightState;
import '../../../components/toast.dart';
import '../../../tokens/sense_tokens.dart';
import '../data/session_state.dart';
import '../island/sense_island.dart';
import '../layers/layer_controller.dart' show SenseLayerController;
import '../lists/backend.dart';
import '../lists/favorites/favorites_list.dart' show SenseFavoritesList;
import '../lists/list_specs.dart';
import '../lists/session_list.dart';
import '../record_notice.dart' show SenseRecordNotice;
import 'sense_session_bar.dart';

/// Ghost mode line on top of the remote screen (prototype `.ghostline`).
const double kSenseGhostLineHeight = 3;

/// Space kept under an open list (T3 popup bottom gap is for popups; lists go further).
const double kSenseListBottomGap = 12;

class SenseSessionFrame extends StatefulWidget {
  const SenseSessionFrame({
    super.key,
    this.backend,
    this.popups,
    required this.child,
    this.menus,
    this.onDragStart,
    this.onDoubleTap,
    this.window = const SenseBarWindow(),
  });

  /// Null while the selected tab's session is not built yet: the frame is drawn with an
  /// empty bar, in the same layout, so the remote page is never moved or rebuilt.
  final SenseSessionBackend? backend;
  final SenseBarPopups? popups;

  /// The remote screen.
  final Widget child;
  final SenseBarController? menus;
  final VoidCallback? onDragStart;
  final VoidCallback? onDoubleTap;

  /// Sürüm 14 (O1): window buttons, the macOS traffic light inset, extra screen window.
  final SenseBarWindow window;

  @override
  State<SenseSessionFrame> createState() => _SenseSessionFrameState();
}

class _SenseSessionFrameState extends State<SenseSessionFrame> {
  SenseBarController? _own;
  SenseBarController get _menus => widget.menus ?? (_own ??= SenseBarController());
  final Map<SenseBarMenu, GlobalKey> _links = {for (final m in SenseBarMenu.values) m: GlobalKey()};

  // Sürüm 13 (#180): the open list's flight into the logo (Esc flies it away).
  final GlobalKey<SenseOneShotFlightState> _listFlight = GlobalKey();
  final GlobalKey _area = GlobalKey();

  /// Left edge of [m]'s button in the frame, kept so the list stays on screen.
  double _anchorX(SenseBarMenu m, double width) {
    final button = _links[m]?.currentContext?.findRenderObject();
    final area = _area.currentContext?.findRenderObject();
    if (button is! RenderBox || area is! RenderBox || !button.attached || !area.attached) return 0;
    final x = button.localToGlobal(Offset.zero, ancestor: area).dx;
    return x.clamp(0.0, (width - kSenseListWidth).clamp(0.0, width)).toDouble();
  }
  SenseBarMenu? _lastOpen;

  @override
  void initState() {
    super.initState();
    _menus.addListener(_onMenus);
    widget.popups?.addListener(_onPopups);
  }

  @override
  void didUpdateWidget(SenseSessionFrame old) {
    super.didUpdateWidget(old);
    if (old.backend != widget.backend) _menus.close();
    if (old.popups != widget.popups) {
      old.popups?.removeListener(_onPopups);
      widget.popups?.addListener(_onPopups);
    }
  }

  @override
  void dispose() {
    _menus.removeListener(_onMenus);
    widget.popups?.removeListener(_onPopups);
    _own?.dispose();
    super.dispose();
  }

  void _onMenus() {
    final open = _menus.openMenu;
    if (open != null && open != _lastOpen) widget.backend?.refresh();
    if ((open == null) != (_lastOpen == null)) widget.popups?.onMenu(open != null);
    _lastOpen = open;
  }

  /// Another popup (chat, status) took the one place: the list closes (T7).
  void _onPopups() {
    final popups = widget.popups;
    if (popups != null && !popups.menuAllowed && _menus.openMenu != null) _menus.close();
  }

  /// The open list: one of the four spec lists, or "Sık kullanılanlar" (Sürüm 12, #160).
  Widget _list(BuildContext context, SenseBarMenu open, SenseSessionBackend b, double maxHeight) {
    void notify(String m) {
      if (context.mounted) SenseToast.show(context, m);
    }
    final fav = open == SenseBarMenu.favorites ? b.favorites : null;
    if (fav != null) {
      // The model's own results (a shortcut ran, the Host refused) come as toasts too.
      fav.onNotice = notify;
      // Sürüm 14 (7a, K185): the open list takes the focus, so Esc closes it instead of going
      // to the remote computer (the remote view keeps every key it has the focus for).
      return SenseOneShotFlight(
        key: _listFlight,
        onClose: _menus.close,
        escape: true,
        builder: (close) => KeyedSubtree(
          key: const ValueKey('sense-list-favorites'),
          child: SenseFavoritesList(model: fav, maxHeight: maxHeight, onNotify: notify, onClose: close),
        ),
      );
    }
    // Sürüm 13 (#180): "×" and Esc fly the list into the logo, then it closes.
    // Sürüm 14 (7a, K185): Esc reaches the list also while the remote view had the focus.
    return SenseOneShotFlight(
      key: _listFlight,
      onClose: _menus.close,
      escape: true,
      builder: (close) => SenseSessionList(
        key: ValueKey('sense-list-${open.name}'),
        spec: senseBuildList(open, b),
        maxHeight: maxHeight,
        onNotify: notify,
        onClose: close,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final b = widget.backend;
    final popups = widget.popups;
    // B3: the connection card (opened from the logo) is one of the popups: Esc closes it.
    final layer = b == null ? null : SenseLayerController.find(b.peerId);
    return SenseToastHost(
      child: Builder(builder: (context) {
        return ListenableBuilder(
          listenable: Listenable.merge([
            if (b != null) b,
            if (b != null) SenseRecordNotice.statusOf(b.peerId),
            _menus,
            if (layer != null) layer,
          ]),
          builder: (context, _) {
            // Sürüm 14 (7a bulgu 8, K188): the favourites' results (Ctrl+Alt+Shift+1–9, a Host
            // refusal) show also when the list was never opened.
            final fav = b?.favorites;
            if (fav != null && fav.onNotice == null) {
              fav.onNotice = (m) {
                if (context.mounted) SenseToast.show(context, m);
              };
            }
            final hidden = b?.barHidden ?? false;
            final motion = SenseMotion.toolbarHide;
            final open = _menus.openMenu;
            final Widget bar = b == null || popups == null
                ? _EmptyBar(window: widget.window, onDragStart: widget.onDragStart, onDoubleTap: widget.onDoubleTap)
                : SenseSessionBar(
                    backend: b,
                    menus: _menus,
                    popups: popups,
                    links: _links,
                    onDragStart: widget.onDragStart,
                    onDoubleTap: widget.onDoubleTap,
                    window: widget.window,
                  );
            // Esc is taken only while a list or the card is up, so the remote keeps its Esc.
            // Sürüm 13 (#180): the list flies into the logo first.
            final cardOpen = layer?.infoOpen ?? false;
            return CallbackShortcuts(
              bindings: {
                if (open != null || cardOpen)
                  const SingleActivator(LogicalKeyboardKey.escape): () {
                    final f = _listFlight.currentState;
                    if (_menus.openMenu == null) {
                      layer?.closeInfo();
                    } else if (f != null) {
                      f.close();
                    } else {
                      _menus.close();
                    }
                  },
              },
              child: Stack(key: _area, children: [
              Column(children: [
                AnimatedContainer(
                  key: const ValueKey('sense-bar-slot'),
                  duration: motion.duration,
                  curve: motion.curve,
                  height: hidden ? 0 : SenseSizes.sessionToolbarHeight,
                  child: ClipRect(
                    child: OverflowBox(
                      alignment: Alignment.bottomCenter,
                      minHeight: SenseSizes.sessionToolbarHeight,
                      maxHeight: SenseSizes.sessionToolbarHeight,
                      child: bar,
                    ),
                  ),
                ),
                Expanded(
                  child: LayoutBuilder(builder: (context, c) {
                    return Stack(children: [
                      Positioned.fill(child: widget.child),
                      if (b != null && b.ghostOn)
                        const Positioned(
                          key: ValueKey('sense-ghost-line'),
                          top: 0,
                          left: 0,
                          right: 0,
                          height: kSenseGhostLineHeight,
                          child: IgnorePointer(
                            child: DecoratedBox(decoration: BoxDecoration(gradient: SenseGradients.glow)),
                          ),
                        ),
                      if (open != null && !hidden && b != null) ...[
                        Positioned.fill(
                          child: GestureDetector(
                            key: const ValueKey('sense-list-barrier'),
                            behavior: HitTestBehavior.opaque,
                            onTap: _menus.close,
                          ),
                        ),
                        Positioned(
                          left: _anchorX(open, c.maxWidth),
                          top: 0,
                          child: _list(context, open, b, (c.maxHeight - kSenseListBottomGap).clamp(120.0, double.infinity)),
                        ),
                      ],
                    ]);
                  }),
                ),
              ]),
              AnimatedPositioned(
                duration: motion.duration,
                curve: motion.curve,
                top: hidden ? 0 : SenseSizes.sessionToolbarHeight - 1,
                left: 0,
                right: 0,
                // Prototype: the handle is not drawn while a list is open (it would sit on
                // the list's first rows).
                child: b == null || (open != null && !hidden)
                    ? const SizedBox.shrink(key: ValueKey('sense-island-gone'))
                    : Center(
                  child: SenseIsland(
                    barHidden: hidden,
                    onTap: () {
                      _menus.close();
                      b.toggleBar();
                    },
                  ),
                ),
              ),
            ]),
            );
          },
        );
      }),
    );
  }
}

/// The bar before the selected tab's session is built: empty, but the window can still be
/// moved, minimised, maximised and closed (Sürüm 14, #185).
class _EmptyBar extends StatelessWidget {
  const _EmptyBar({required this.window, this.onDragStart, this.onDoubleTap});

  final SenseBarWindow window;
  final VoidCallback? onDragStart;
  final VoidCallback? onDoubleTap;

  @override
  Widget build(BuildContext context) {
    final buttons = window.buttons;
    return ColoredBox(
      key: const ValueKey('sense-bar-empty'),
      color: SenseColors.bg,
      child: Stack(children: [
        Positioned.fill(
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onPanStart: onDragStart == null ? null : (_) => onDragStart!(),
            onDoubleTap: onDoubleTap,
          ),
        ),
        if (buttons != null) Positioned(top: 0, right: 0, bottom: 1, child: buttons),
      ]),
    );
  }
}
