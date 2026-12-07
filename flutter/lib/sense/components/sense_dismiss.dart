// Sense Remote (Sürüm 13, #180): one way to close every card, popup and notice.
//
// User (#180): "her popup ne olursa olsun kapatılabilsin ve kapatında sol üsteki logoya doğru
// animasyonla kaybolsun". Prototype `popX(el,{lvl,ui,after,to})`, `popBack`, `popClear`,
// `popDot`, `disSync` (Controller ekranı → "Takılı kart (bağlantı sağlam)"):
//  - "×" (and Esc) on the card; the card flies ~250 ms (`ease`) into the Sense logo at the top
//    left of its window and gets small (`scale(.06)`, fades out). Closing never ends the
//    connection.
//  - A warning that still holds leaves a small dot on the logo (orange warning, red error;
//    [SenseDismissStack]); a click on the logo brings the last closed card back with the reverse
//    flight; when the condition goes away the dot goes by itself ([SenseDismissStack.clear]).
//  - A one-shot thing (popup, list, notice, the good-link card) flies and closes: no dot.
// Karar #94 (the weak card shrinks into the bar's logo area) is the first case of this; the
// session layers use the same widget now ([SenseFlyToLogo]).
//
// Records: `ui/card_dismiss {kind}` and `ui/card_restore {kind}` (no text of the card).
import 'dart:async' show scheduleMicrotask;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart' show RenderBox;
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../diag_log.dart' show senseUiEvent;
import '../strings/common.dart';
import '../tokens/sense_tokens.dart';
import 'blink.dart';
import 'button.dart';
import 'focus_return.dart' show senseReturnFocus;
import 'glyph.dart';

/// Look and motion of the flight (prototype `.popfly`, `.ldot`).
abstract final class SenseDismissLook {
  /// `transition: transform .25s ease, opacity .25s ease`.
  static const Duration flight = Duration(milliseconds: 250);
  static const Curve curve = SenseCurves.ease;

  /// `scale(.06)` at the end of the flight.
  static const double endScale = 0.06;

  /// `.ldot`: 9 px, 2 px black ring, blinking.
  static const double dot = 9;
  static const double dotRing = 2;

  /// The dot sits on the logo's top right corner.
  static const double dotInset = -3;

  /// Sürüm 14 (#186): the dot's click area reaches this far past the dot (`.ldot.on::after`).
  static const double dotTapPad = 9;

  /// The "×" (`.nx`), same as the layer card's: 26 px, 7 px in from the corner.
  static const double closeSize = 26;
  static const double closeInset = 7;

  /// Logo centre when no logo said where it is: the session bar's mark (14 px padding, 26 px
  /// wide, in the 44 px bar).
  static const Offset fallbackLogo = Offset(27, 22);
}

/// Colour of the dot a closed card leaves.
enum SenseDismissLevel { warn, err }

class SenseDismissEntry {
  const SenseDismissEntry(this.kind, this.level, this.restore);

  /// What was closed (record name: `connecting`, `weak`, `ended`, …).
  final String kind;
  final SenseDismissLevel level;

  /// Opens it again (the reverse flight is the card's own).
  final VoidCallback restore;
}

/// The closed warnings of one window (or one connection tab), last closed on top.
class SenseDismissStack extends ChangeNotifier {
  SenseDismissStack._(this.scope);

  static final Map<String, SenseDismissStack> _all = {};

  /// The stack of [scope] (the connection id; '' = the window).
  static SenseDismissStack of(String scope) => _all.putIfAbsent(scope, () => SenseDismissStack._(scope));

  /// The stack of [scope] if anything used it.
  static SenseDismissStack? find(String scope) => _all[scope];

  /// The stack of the nearest [SenseDismissScope] ('' when none).
  static SenseDismissStack maybeOf(BuildContext context) => of(SenseDismissScope.scopeOf(context) ?? '');

  /// Tests: start clean.
  @visibleForTesting
  static void resetAll() {
    _all.clear();
    _anyLogo = null;
  }

  final String scope;
  final List<SenseDismissEntry> _entries = [];

  // Where this window's logo is (window coordinates), asked when a flight starts.
  Rect? Function()? _logo;
  static Rect? Function()? _anyLogo;

  bool get isEmpty => _entries.isEmpty;
  bool get isNotEmpty => _entries.isNotEmpty;

  /// Closed kinds, oldest first.
  List<String> get kinds => [for (final e in _entries) e.kind];

  bool has(String kind) => _entries.any((e) => e.kind == kind);

  /// The dot on the logo: red when any closed card is an error, orange otherwise, none when empty.
  SenseDismissLevel? get dot {
    if (_entries.isEmpty) return null;
    return _entries.any((e) => e.level == SenseDismissLevel.err) ? SenseDismissLevel.err : SenseDismissLevel.warn;
  }

  /// Centre of the logo cards fly to (window coordinates).
  Offset get logoCentre => (_logo?.call() ?? _anyLogo?.call())?.center ?? SenseDismissLook.fallbackLogo;

  /// "×" / Esc on a card whose condition still holds. Recorded as `ui/card_dismiss`.
  void dismiss(String kind, SenseDismissLevel level, VoidCallback restore) {
    _entries.removeWhere((e) => e.kind == kind);
    _entries.add(SenseDismissEntry(kind, level, restore));
    senseUiEvent('card_dismiss', {'kind': kind});
    _changed();
  }

  /// A closed card changed into another one while it stays closed ("Bağlanılıyor" after an
  /// error): the entry takes the new name, nothing is recorded.
  void retag(String kind, SenseDismissLevel level, VoidCallback restore) {
    _entries.removeWhere((e) => e.kind == kind);
    _entries.add(SenseDismissEntry(kind, level, restore));
    _changed();
  }

  /// A click on the logo: the last closed card opens again. Recorded as `ui/card_restore`.
  bool restoreLast() {
    if (_entries.isEmpty) return false;
    final e = _entries.removeLast();
    senseUiEvent('card_restore', {'kind': e.kind});
    _changed();
    e.restore();
    return true;
  }

  /// [kind] opened again from somewhere else (its own button): recorded, no callback.
  void restored(String kind) {
    final n = _entries.length;
    _entries.removeWhere((e) => e.kind == kind);
    if (_entries.length == n) return;
    senseUiEvent('card_restore', {'kind': kind});
    _changed();
  }

  /// The condition of [kind] went away (or a new card took its place): its dot goes.
  void clear(String kind) {
    final n = _entries.length;
    _entries.removeWhere((e) => e.kind == kind);
    if (_entries.length != n) _changed();
  }

  /// Sürüm 14 (D13-2): a new session of the same connection starts with no closed cards: the
  /// dot of the last session never moves into the next one. Nothing is recorded.
  static void forget(String scope) {
    final s = _all[scope];
    if (s == null || s._entries.isEmpty) return;
    s._entries.clear();
    s._changed();
  }

  /// Drops every entry whose kind [active] says is over (prototype `disSync`).
  void sync(bool Function(String kind) active) {
    final n = _entries.length;
    _entries.removeWhere((e) => !active(e.kind));
    if (_entries.length != n) _changed();
  }

  void _changed() {
    // Never notify inside a build (a card may be cleared while its page builds).
    if (SchedulerBinding.instance.schedulerPhase == SchedulerPhase.persistentCallbacks) {
      SchedulerBinding.instance.addPostFrameCallback((_) => notifyListeners());
    } else {
      notifyListeners();
    }
  }
}

/// Which connection the widgets below belong to (their logo and dot).
class SenseDismissScope extends InheritedWidget {
  const SenseDismissScope({super.key, required this.scope, required super.child});

  final String scope;

  static String? scopeOf(BuildContext context) =>
      context.getInheritedWidgetOfExactType<SenseDismissScope>()?.scope;

  @override
  bool updateShouldNotify(SenseDismissScope old) => old.scope != scope;
}

/// The "×" of a card (`.nx`): glyph only, white on hover.
class SenseDismissButton extends StatelessWidget {
  const SenseDismissButton(
      {super.key, required this.onTap, this.tooltip, this.size = SenseDismissLook.closeSize, this.color, this.hover});

  final VoidCallback onTap;
  final String? tooltip;
  final double size;

  /// Glyph colour (default muted) and on hover (default white): a light pill passes dark ones.
  final Color? color;
  final Color? hover;

  @override
  Widget build(BuildContext context) => SenseInteractive(
        onTap: onTap,
        semanticLabel: tooltip ?? SenseCommonStrings.closeToLogo,
        tooltip: tooltip ?? SenseCommonStrings.closeToLogo,
        builder: (context, s) => SizedBox(
          width: size,
          height: size,
          child: Center(
            child: SenseGlyph(SenseGlyphKind.cross,
                size: SenseFontSize.body,
                color: s.hovered ? (hover ?? SenseColors.text) : (color ?? SenseColors.textMuted)),
          ),
        ),
      );
}

/// Draws a closing card: 0 = in place, 1 = in the logo. [to] is the logo centre in this widget's
/// own coordinates (a card on a veil moves its card there and fades the veil).
typedef SenseFlightBuilder = Widget Function(BuildContext context, double t, Offset to);

/// A card that flies into the logo when [hidden] turns true and back when it turns false; or,
/// with [flyAway], once before it closes. While fully in the logo it is offstage (it keeps its
/// state, e.g. a typed password, and takes no clicks).
class SenseFlyToLogo extends StatefulWidget {
  const SenseFlyToLogo({
    super.key,
    this.scope,
    this.hidden = false,
    this.child,
    this.builder,
    this.onEscape,
  }) : assert(child != null || builder != null);

  /// The connection whose logo is the target (null: the nearest [SenseDismissScope]).
  final String? scope;

  /// Closed: flies into the logo and stays there.
  final bool hidden;

  /// Moved and faded as a whole (notices, strips, popups).
  final Widget? child;

  /// Draws the flight itself (cards on a veil).
  final SenseFlightBuilder? builder;

  /// Esc, for a card that covers the window (it takes the clicks): the card takes the keyboard
  /// focus while it is up (a field in it keeps its own) and gives it back when it goes. Esc then
  /// reaches only this card; nothing is caught window-wide, so the remote screen keeps its Esc
  /// whenever it has the focus (#166 review E-1). Strips and notices pass null: "×" only.
  /// A popup or list open above the card takes Esc first (one layer per Esc, O-2).
  final VoidCallback? onEscape;

  /// The nearest flight above [context] flies away and then runs [after]; with none, [after]
  /// runs at once. Popups, lists and dialogs close this way.
  static void flyAway(BuildContext context, VoidCallback after) {
    final s = context.findAncestorStateOfType<SenseFlyToLogoState>();
    if (s == null || !s.mounted) {
      after();
      return;
    }
    s.flyAway(after);
  }

  @override
  State<SenseFlyToLogo> createState() => SenseFlyToLogoState();
}

class SenseFlyToLogoState extends State<SenseFlyToLogo> with SingleTickerProviderStateMixin {
  late final AnimationController _c =
      AnimationController(vsync: this, duration: SenseDismissLook.flight, value: widget.hidden ? 1 : 0);
  late final CurvedAnimation _t = CurvedAnimation(parent: _c, curve: SenseDismissLook.curve);
  final GlobalKey _box = GlobalKey();
  Offset _delta = Offset.zero;
  Offset? _to;
  VoidCallback? _after;
  bool _spent = false;

  /// 0 = in place … 1 = in the logo (tests).
  double get progress => _c.value;

  @override
  void initState() {
    super.initState();
    _c.addListener(_repaint);
    _c.addStatusListener(_status);
    _syncEscape();
  }

  @override
  void didUpdateWidget(SenseFlyToLogo old) {
    super.didUpdateWidget(old);
    if (old.hidden != widget.hidden) {
      if (!widget.hidden) _spent = false;
      _go(widget.hidden ? 1 : 0);
    }
    _syncEscape();
  }

  @override
  void dispose() {
    _dropEscape();
    _focus.dispose();
    _t.dispose();
    _c.dispose();
    super.dispose();
  }

  void _repaint() {
    if (mounted) setState(() {});
  }

  /// Flies into the logo, then [after] (once).
  void flyAway(VoidCallback after) {
    if (_after != null) return;
    _after = after;
    _spent = true;
    _syncEscape();
    _go(1);
    if (_c.value >= 1) _status(AnimationStatus.completed);
    // A flight asked for inside a build starts after it (_go); nothing else to do here.
  }

  void _status(AnimationStatus s) {
    if (s != AnimationStatus.completed) return;
    final after = _after;
    if (after == null) return;
    _after = null;
    after();
    // The owner kept it (nothing closed it): it comes back instead of staying invisible.
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (!mounted || widget.hidden || !_spent) return;
      _spent = false;
      _c.value = 0;
      _syncEscape();
    });
  }

  void _go(double target) {
    final off = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    if (off) {
      _c.value = target;
      return;
    }
    // Boxes are measured outside build and layout (a parent may build us inside its layout).
    if (SchedulerBinding.instance.schedulerPhase == SchedulerPhase.persistentCallbacks) {
      SchedulerBinding.instance.addPostFrameCallback((_) {
        if (mounted) _start(target);
      });
    } else {
      _start(target);
    }
  }

  void _start(double target) {
    _measure();
    if (target >= 1) {
      _c.forward();
    } else {
      _c.reverse();
    }
  }

  Offset _target() {
    final s = widget.scope != null ? SenseDismissStack.of(widget.scope!) : SenseDismissStack.maybeOf(context);
    return s.logoCentre;
  }

  void _measure() {
    final target = _target();
    final self = context.findRenderObject();
    if (self is RenderBox && self.attached && self.hasSize) _to = self.globalToLocal(target);
    // Measured in place only (mid-flight the box is already moved); from the logo with no
    // earlier measure the moved centre is still the resting one (scale keeps the centre).
    if (_c.value > 0 && _delta != Offset.zero) return;
    final box = _box.currentContext?.findRenderObject();
    if (box is RenderBox && box.attached && box.hasSize) {
      _delta = target - box.localToGlobal(box.size.center(Offset.zero));
    }
  }

  // ---- Esc: only while the focus is inside this (covering) card ----
  final FocusNode _focus = FocusNode(debugLabel: 'sense-card');
  FocusNode? _before;
  bool _wantFocus = false;

  bool get _escapable => widget.onEscape != null && !widget.hidden && !_spent;

  /// Takes the focus when the card shows (after any field of the card took its own) and gives
  /// it back when the card goes.
  void _syncEscape() {
    final want = _escapable;
    if (want == _wantFocus) return;
    _wantFocus = want;
    if (want) {
      _before = FocusManager.instance.primaryFocus;
      // After the frame, behind the focus manager's own update: a field's autofocus inside the
      // card goes first.
      SchedulerBinding.instance.addPostFrameCallback((_) => scheduleMicrotask(() {
            if (!mounted || !_wantFocus || _focus.hasFocus) return;
            _focus.requestFocus();
          }));
    } else {
      _dropEscape();
    }
  }

  void _dropEscape() {
    if (!_focus.hasFocus) return;
    final before = _before;
    _focus.unfocus();
    if (before != null && !identical(before, _focus)) senseReturnFocus(before);
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent e) {
    if (e is! KeyDownEvent || e.logicalKey != LogicalKeyboardKey.escape) return KeyEventResult.ignored;
    if (!_escapable || _c.value > 0) return KeyEventResult.ignored;
    widget.onEscape!();
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final t = _t.value;
    final away = _c.value >= 1 && (widget.hidden || _spent);
    final Widget body;
    final b = widget.builder;
    if (b != null) {
      body = KeyedSubtree(key: _box, child: b(context, t, _to ?? SenseDismissLook.fallbackLogo));
    } else {
      final scale = 1 - (1 - SenseDismissLook.endScale) * t;
      body = Opacity(
        opacity: (1 - t).clamp(0.0, 1.0),
        child: Transform(
          alignment: Alignment.center,
          transform: Matrix4.translationValues(_delta.dx * t, _delta.dy * t, 0)..scale(scale, scale, 1),
          child: KeyedSubtree(key: _box, child: widget.child!),
        ),
      );
    }
    return Offstage(
      offstage: away,
      child: IgnorePointer(
        ignoring: _c.value > 0,
        child: Focus(
          focusNode: _focus,
          canRequestFocus: _escapable,
          skipTraversal: true,
          onKeyEvent: _onKey,
          // A click on the card gives it the focus back (a field in it takes its own).
          child: Listener(
            behavior: HitTestBehavior.translucent,
            onPointerDown: (_) {
              if (_escapable && !_focus.hasFocus) _focus.requestFocus();
            },
            child: body,
          ),
        ),
      ),
    );
  }
}

/// The Sense logo cards fly into (session bar, camera bar, side windows): says where it is,
/// shows the dot of closed warnings and opens the last closed card on a click. With nothing
/// closed a click does [onTap] (or nothing).
class SenseDismissLogo extends StatefulWidget {
  const SenseDismissLogo({super.key, this.scope, required this.child, this.onTap, this.dotOnly = false});

  /// The connection (null: the nearest [SenseDismissScope], else the window).
  final String? scope;
  final Widget child;
  final VoidCallback? onTap;

  /// Sürüm 14 (#186, K-2): only the dot brings closed cards back; the rest of the logo takes no
  /// click, so the area around it (the session bar's connection area) gets it.
  final bool dotOnly;

  @override
  State<SenseDismissLogo> createState() => _SenseDismissLogoState();
}

class _SenseDismissLogoState extends State<SenseDismissLogo> {
  SenseDismissStack? _stack;

  Rect? _rect() {
    if (!mounted) return null;
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.attached || !box.hasSize) return null;
    return box.localToGlobal(Offset.zero) & box.size;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _bind();
  }

  @override
  void didUpdateWidget(SenseDismissLogo old) {
    super.didUpdateWidget(old);
    if (old.scope != widget.scope) _bind();
  }

  void _bind() {
    final next = widget.scope != null ? SenseDismissStack.of(widget.scope!) : SenseDismissStack.maybeOf(context);
    if (identical(next, _stack)) return;
    _unbind();
    _stack = next..addListener(_changed);
    next._logo = _rect;
    SenseDismissStack._anyLogo = _rect;
  }

  void _unbind() {
    final s = _stack;
    if (s == null) return;
    s.removeListener(_changed);
    if (s._logo == _rect) s._logo = null;
    if (SenseDismissStack._anyLogo == _rect) SenseDismissStack._anyLogo = null;
    _stack = null;
  }

  @override
  void dispose() {
    _unbind();
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  void _tap() {
    final s = _stack;
    if (s != null && s.isNotEmpty) {
      s.restoreLast();
      return;
    }
    widget.onTap?.call();
  }

  @override
  Widget build(BuildContext context) {
    final s = _stack;
    final level = s?.dot;
    final active = level != null || widget.onTap != null;
    final dot = level == null
        ? null
        : Positioned(
            key: const ValueKey('sense-dismiss-dot'),
            top: SenseDismissLook.dotInset,
            right: SenseDismissLook.dotInset,
            child: IgnorePointer(
              child: SenseBlink(
                child: Container(
                  width: SenseDismissLook.dot,
                  height: SenseDismissLook.dot,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: level == SenseDismissLevel.err ? SenseColors.dangerText : SenseColors.warn,
                    border: Border.all(color: SenseColors.bg, width: SenseDismissLook.dotRing),
                  ),
                ),
              ),
            ),
          );
    if (widget.dotOnly) {
      // The dot's click area reaches past the dot (prototype `.ldot.on::after{inset:-9px}`).
      final tap = level == null
          ? null
          : Positioned(
              top: SenseDismissLook.dotInset - SenseDismissLook.dotTapPad,
              right: SenseDismissLook.dotInset - SenseDismissLook.dotTapPad,
              child: Semantics(
                button: true,
                label: SenseCommonStrings.reopenFromLogo,
                child: MouseRegion(
                  cursor: SystemMouseCursors.click,
                  child: GestureDetector(
                    key: const ValueKey('sense-dismiss-dot-tap'),
                    behavior: HitTestBehavior.opaque,
                    onTap: _tap,
                    child: const SizedBox.square(dimension: SenseDismissLook.dot + 2 * SenseDismissLook.dotTapPad),
                  ),
                ),
              ),
            );
      return Stack(
        key: const ValueKey('sense-dismiss-logo'),
        clipBehavior: Clip.none,
        children: [widget.child, if (dot != null) dot, if (tap != null) tap],
      );
    }
    final logo = Stack(clipBehavior: Clip.none, children: [widget.child, if (dot != null) dot]);
    if (!active) return KeyedSubtree(key: const ValueKey('sense-dismiss-logo'), child: logo);
    return Semantics(
      button: true,
      label: level != null ? SenseCommonStrings.reopenFromLogo : null,
      child: MouseRegion(
        key: const ValueKey('sense-dismiss-logo'),
        cursor: SystemMouseCursors.click,
        child: GestureDetector(behavior: HitTestBehavior.opaque, onTap: _tap, child: logo),
      ),
    );
  }
}

/// Sürüm 13 (#180): a card that closes once (no dot): "×" and Esc fly it into the logo, then
/// [onClose] runs. [builder] gets the flying close for its own "×".
class SenseOneShotFlight extends StatefulWidget {
  const SenseOneShotFlight({super.key, required this.onClose, required this.builder, this.scope, this.escape = false});

  final VoidCallback onClose;
  final Widget Function(VoidCallback close) builder;
  final String? scope;

  /// Esc closes it too while the focus is in it (off by default: popups, lists and dialogs
  /// have their own Esc, notices take none).
  final bool escape;

  /// Flies the nearest one-shot card above [context] away, then closes it ([onClose]).
  static void closeOf(BuildContext context) {
    final s = context.findAncestorStateOfType<SenseOneShotFlightState>();
    s?._close();
  }

  @override
  State<SenseOneShotFlight> createState() => SenseOneShotFlightState();
}

class SenseOneShotFlightState extends State<SenseOneShotFlight> {
  final GlobalKey<SenseFlyToLogoState> _flight = GlobalKey();

  /// Flies away, then [SenseOneShotFlight.onClose] (tests, owners with their own Esc).
  void close() => _close();

  void _close() {
    final f = _flight.currentState;
    if (f == null) {
      widget.onClose();
    } else {
      f.flyAway(widget.onClose);
    }
  }

  @override
  Widget build(BuildContext context) =>
      SenseFlyToLogo(key: _flight, scope: widget.scope, onEscape: widget.escape ? _close : null, child: widget.builder(_close));
}
