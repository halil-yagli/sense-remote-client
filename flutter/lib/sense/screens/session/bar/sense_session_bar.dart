// Sense Remote: the one 46 px session bar (YH O1, T9; prototype `.bar`, `.brand`, `.peer`,
// `.cats`, `.cat`, `.right`, `.btn`).
//  Left   logo · computer name · "59 fps · 19 ms · %31 ölçekte" (FO-B2; orange "Dalgalı", red
//         "Görüntü gelmiyor"); pressing it opens the connection detail.
//  Lists  Ekranlar ▾ · Görüntü ▾ · Klavye ve fare ▾ · Eylemler ▾ · Sık kullanılanlar ▾
//         (Sürüm 12, #160; a star on a narrow window, #167) (right-aligned to the middle),
//         with the status tags (red "Kayıt" + blinking dot, orange "Yalnız izle" /
//         "Giriş kilitli").
//  Popups Bilgisayar durumu · Ekran bilgisi (left-aligned from the middle), each with the
//         dot of its worst value; the open one underlined.
//  Right  Hayalet mod (white "Hayalet mod açık" when on; no window) · Tam ekran · red Bitir
//         (no note window, decision 4).
//  Window Sürüm 14 (#184, #185): – küçült · ▢ büyüt / geri al · × kapat at the right end
//         (Windows, Linux); on macOS the system's traffic lights, with
//         `SenseSizes.sessionMacTrafficInset` kept free on the left (#187). An extra screen
//         window has no Bitir; its × closes only that window.
// The two middle groups are equally wide around the centre, where the Sense island hangs.
// Sürüm 14 (7a, K183): the window moves / maximises only from the empty bar: the buttons are
// not inside the drag area, so a 2–3 px slip still presses them, a click is not held back for
// a double click, and a quick double press never maximises the window.
import 'dart:async';

import 'package:flutter/material.dart';

import '../../../components/blink.dart';
import '../../../components/button.dart';
import '../../../components/caret.dart';
import '../../../components/sense_dismiss.dart' show SenseDismissLogo;
import '../../../components/sense_mark.dart';
import '../../../components/window_buttons.dart';
import '../../../diag_log.dart';
import '../../../strings/session.dart';
import '../../../tokens/sense_tokens.dart';
import '../../../tokens/theme.dart';
import '../data/grants.dart' show SenseGrant;
import '../data/session_state.dart';
import '../lists/backend.dart';
import '../lists/favorites/favorites_list.dart' show SenseFavoritesButton, SenseFavoritesHotkeys;
import '../lists/list_specs.dart' show senseRecordingShown;
import '../record_notice.dart' show SenseRecordNotice;
import '../lists/session_list.dart' show SenseStateChip;

/// The popups the bar opens (Bilgisayar durumu, Ekran bilgisi; drawn by their owner).
abstract class SenseBarPopups implements Listenable {
  bool isOpen(SenseBarPopup p);
  void toggle(SenseBarPopup p);
  void closeAll();

  /// Worst status inside the popup (T6), or null when unknown.
  SenseLevel? level(SenseBarPopup p);

  /// False when another popup (e.g. the chat) took the place of the open list.
  bool get menuAllowed;

  /// A bar list opened or closed (it holds the one popup place while open).
  void onMenu(bool open);
}

/// Sürüm 14 (O1, #184 #185 #187): what the window around the bar asks of it.
class SenseBarWindow {
  const SenseBarWindow({this.leadingInset = 0, this.buttons, this.extraScreen = false, this.screen});

  /// Room kept free on the left (macOS traffic lights: `SenseSizes.sessionMacTrafficInset`;
  /// 0 in full screen, where the lights are gone).
  final double leadingInset;

  /// – ▢ × at the right end; null on macOS (the system draws its own).
  final SenseWindowButtons? buttons;

  /// "Her ekranı ayrı pencerede aç": a window of one more screen. No Bitir in it (#184).
  final bool extraScreen;

  /// The screen an extra screen window shows (1-based): the name reads "PC-2 · Ekran 2".
  final int? screen;
}

/// Gap kept free in the middle of the bar for the island.
const double kSenseBarCentreGap = 40;

/// Sürüm 14: the narrowest the logo + computer name area gets before the lists would shrink.
const double kSenseBarBrandMinWidth = 100;

/// How long a ghost mode note stays next to the button.
const Duration kSenseGhostNoteHold = Duration(seconds: 5);

class SenseSessionBar extends StatefulWidget {
  const SenseSessionBar({
    super.key,
    required this.backend,
    required this.menus,
    required this.popups,
    this.links = const {},
    this.onDragStart,
    this.onDoubleTap,
    this.window = const SenseBarWindow(),
  });

  final SenseSessionBackend backend;

  /// Sürüm 14: window buttons, the macOS inset, extra screen window.
  final SenseBarWindow window;
  final SenseBarController menus;
  final SenseBarPopups popups;

  /// Key of each list button (the frame hangs the list under it).
  final Map<SenseBarMenu, GlobalKey> links;

  /// Window move / maximise from the empty bar (the remote window has no title bar).
  final VoidCallback? onDragStart;
  final VoidCallback? onDoubleTap;

  @override
  State<SenseSessionBar> createState() => _SenseSessionBarState();
}

class _SenseSessionBarState extends State<SenseSessionBar> {
  String? _note;
  Timer? _noteTimer;
  int _seenSerial = 0;

  // B14: the interface record "ghost on/off" is written when the state really changed.
  bool? _pendingGhost;
  Timer? _pendingGhostTimer;

  // B1: "Yalnız izleyerek başla" keeps the automatic ghost mode from starting; say so once.
  bool _startChecked = false;

  SenseSessionBackend get b => widget.backend;

  @override
  void initState() {
    super.initState();
    _seenSerial = b.ghostNoteSerial;
    b.addListener(_onBackend);
    _activateFavorites();
  }

  /// The window (tab) in front takes Ctrl+Alt+Shift+1–9 (K4).
  void _activateFavorites() {
    final m = b.favorites;
    if (m != null) SenseFavoritesHotkeys.activate(m);
  }

  @override
  void didUpdateWidget(SenseSessionBar old) {
    super.didUpdateWidget(old);
    if (old.backend != widget.backend) {
      old.backend.removeListener(_onBackend);
      widget.backend.addListener(_onBackend);
      _seenSerial = widget.backend.ghostNoteSerial;
      _activateFavorites();
    }
  }

  @override
  void dispose() {
    b.removeListener(_onBackend);
    _noteTimer?.cancel();
    _pendingGhostTimer?.cancel();
    super.dispose();
  }

  void _onBackend() {
    final pending = _pendingGhost;
    if (pending != null && b.ghostOn == pending) {
      _pendingGhost = null;
      _pendingGhostTimer?.cancel();
      senseUiGhost(pending, reason: 'user');
    }
    if (!_startChecked && b.ready) {
      _startChecked = true;
      if (b.viewOnly && !b.ghostOn && b.grants.allows(SenseGrant.privacyMode)) {
        _showNote(SenseSessionStrings.ghostSkippedViewOnly);
      }
    }
    if (b.ghostNoteSerial != _seenSerial) {
      _seenSerial = b.ghostNoteSerial;
      final code = b.ghostNote;
      if (code != null) _showNote(SenseSessionStrings.ghostNote(code));
    }
  }

  void _showNote(String text) {
    _noteTimer?.cancel();
    setState(() => _note = text);
    _noteTimer = Timer(kSenseGhostNoteHold, () {
      if (mounted) setState(() => _note = null);
    });
  }

  void _ghost() {
    if (!b.ghostOn && b.ghostNeedsDisplay1) {
      _showNote(SenseSessionStrings.ghostDisplay1);
      return;
    }
    _pendingGhost = !b.ghostOn;
    _pendingGhostTimer?.cancel();
    _pendingGhostTimer = Timer(const Duration(seconds: 6), () => _pendingGhost = null);
    b.toggleGhost();
  }

  /// B1: the grey ghost button says why it is grey.
  String _ghostTooltip() {
    if (b.ghostAvailable) return SenseSessionStrings.ghostTooltip;
    if (b.viewOnly && !b.ghostOn) return SenseSessionStrings.ghostUnavailableViewOnly;
    if (!b.grants.allows(SenseGrant.privacyMode)) return SenseSessionStrings.ghostUnavailableRights;
    return SenseSessionStrings.ghostUnavailable;
  }

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.maybeSizeOf(context)?.width ?? SenseSizes.minScreenWidth;
    final labels = senseBarLabels(width);
    final compact = width <= SenseBreakpoints.narrow;
    return ListenableBuilder(
      listenable: Listenable.merge([b, widget.menus, widget.popups, SenseRecordNotice.statusOf(b.peerId)]),
      builder: (context, _) {
        final ready = b.ready;
        final recording = senseRecordingShown(b);
        final menus = widget.menus;
        Widget menu(SenseBarMenu m, String label, {List<Widget> leading = const [], List<Widget> tags = const []}) {
          final button = _MenuButton(
            key: ValueKey('sense-bar-menu-${m.name}'),
            label: label,
            compact: compact,
            open: menus.isOpen(m),
            leading: leading,
            tags: tags,
            onTap: ready
                ? () {
                    if (!menus.isOpen(m)) widget.popups.closeAll();
                    senseUiList(m.name, open: !menus.isOpen(m));
                    menus.toggle(m);
                  }
                : null,
          );
          final key = widget.links[m];
          return key == null ? button : KeyedSubtree(key: key, child: button);
        }

        Widget popup(SenseBarPopup p, String label) => _PopupButton(
              key: ValueKey('sense-bar-popup-${p.name}'),
              label: label,
              active: widget.popups.isOpen(p),
              level: widget.popups.level(p),
              onTap: ready
                  ? () {
                      menus.close();
                      widget.popups.toggle(p);
                    }
                  : null,
            );

        // Sürüm 12 (#160, #167): the fifth list; a star with a tooltip on a narrow window.
        final favorites = b.favorites;
        Widget favoritesButton() {
          final m = SenseBarMenu.favorites;
          // Sürüm 14 (T9, T2): a star below 1500 px as in the prototype (`renderCats`), so the
          // lists never shrink their text to fit.
          final button = SenseFavoritesButton(
            compact: labels.short,
            open: menus.isOpen(m),
            onTap: ready
                ? () {
                    if (!menus.isOpen(m)) widget.popups.closeAll();
                    senseUiList(m.name, open: !menus.isOpen(m));
                    menus.toggle(m);
                  }
                : null,
          );
          final key = widget.links[m];
          return key == null ? button : KeyedSubtree(key: key, child: button);
        }

        final keyboardTag = b.inputLocked
            ? SenseSessionStrings.tagInputLocked
            : b.viewOnly
                ? SenseSessionStrings.tagViewOnly
                : null;
        final lists = Row(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          menu(SenseBarMenu.screens, labels.screens),
          menu(SenseBarMenu.display, labels.display),
          menu(SenseBarMenu.keyboard, labels.keyboard, tags: [
            if (keyboardTag != null)
              SenseStateChip(key: const ValueKey('sense-bar-tag-keyboard'), label: keyboardTag, level: SenseLevel.warn),
          ]),
          menu(SenseBarMenu.actions, labels.actions, leading: [
            if (recording)
              const SenseStatusDot(key: ValueKey('sense-bar-rec-dot'), color: SenseColors.hot, blinking: true, glow: true),
          ], tags: [
            if (recording)
              const SenseStateChip(
                  key: ValueKey('sense-bar-tag-recording'),
                  label: SenseSessionStrings.tagRecording,
                  level: SenseLevel.hot),
          ]),
          if (favorites != null) favoritesButton(),
        ]);
        final popups = Row(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          popup(SenseBarPopup.status, labels.status),
          popup(SenseBarPopup.info, labels.info),
        ]);

        final line = senseLinkLine(b.link);
        final left = _Brand(
          scope: b.peerId,
          name: widget.window.extraScreen && widget.window.screen != null
              ? SenseSessionStrings.extraScreenName(b.peerName, widget.window.screen!)
              : b.peerName,
          line: senseBarLineText(b.link, line.text, b.viewScalePercent),
          level: line.level,
          hint: line.hint,
          // Karar #94, Sürüm 10 (#110): the logo area opens the connection card (O13
          // layout): the minimized weak card comes back, with a good link the same card
          // shows the current values. Ekran bilgisi opens only from its own button.
          // One popup at a time: open lists and popups close first.
          // Sürüm 12 (#150): not tied to `ready`: the card opens while values are measured.
          // Sürüm 14 (#186, K-2): logo + name + line are one area and always open this card;
          // only the logo's dot brings closed cards back.
          onTap: b.link.onRestoreLayer != null
              ? () {
                  final open = b.link.onRestoreLayer!;
                  menus.close();
                  widget.popups.closeAll();
                  open();
                }
              : null,
        );

        final right = Container(
          padding: const EdgeInsets.symmetric(horizontal: 10),
          decoration: const BoxDecoration(border: Border(left: BorderSide(color: SenseColors.line))),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            if (_note != null) ...[
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 220),
                child: Text(_note!,
                    key: const ValueKey('sense-bar-ghost-note'),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.right,
                    style: SenseTextStyles.of(size: SenseFontSize.hintSmall, color: SenseColors.warn)),
              ),
              const SizedBox(width: 8),
            ],
            SenseButton(
              key: const ValueKey('sense-bar-ghost'),
              label: labels.ghost(b.ghostOn),
              tooltip: _ghostTooltip(),
              kind: b.ghostOn ? SenseButtonKind.on : SenseButtonKind.normal,
              onPressed: ready && b.ghostAvailable ? _ghost : null,
            ),
            const SizedBox(width: 6),
            SenseButton(
              key: const ValueKey('sense-bar-fullscreen'),
              label: b.fullscreen ? SenseSessionStrings.fullscreenExit : labels.fullscreen,
              onPressed: b.toggleFullscreen,
            ),
            // Sürüm 14 (#184): Bitir only in the main window; an extra screen window closes
            // with its own ×.
            if (!widget.window.extraScreen) ...[
              const SizedBox(width: 6),
              SenseButton(
                key: const ValueKey('sense-bar-end'),
                label: labels.end,
                tooltip: SenseSessionStrings.endTooltip,
                kind: SenseButtonKind.danger,
                onPressed: b.end,
              ),
            ],
          ]),
        );
        final buttons = widget.window.buttons;
        final rightEnd = buttons == null
            ? right
            : Row(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                right,
                const SizedBox(width: 4),
                buttons,
              ]);
        final drag = widget.onDragStart != null || widget.onDoubleTap != null;

        return Container(
          key: const ValueKey('sense-session-bar'),
          height: SenseSizes.sessionToolbarHeight,
          decoration: const BoxDecoration(
            color: SenseColors.bg,
            border: Border(bottom: BorderSide(color: SenseColors.line)),
          ),
          child: Stack(children: [
            // Sürüm 14 (7a, K183): the drag area lies under the bar's content, so it gets only
            // the clicks no button took (the empty bar, as in the side windows' title bar).
            if (drag)
              Positioned.fill(
                child: GestureDetector(
                  key: const ValueKey('sense-bar-drag'),
                  behavior: HitTestBehavior.opaque,
                  onPanStart: widget.onDragStart == null ? null : (_) => widget.onDragStart!(),
                  onDoubleTap: widget.onDoubleTap,
                ),
              ),
            // Sürüm 14 (O1): the macOS traffic light room moves only the left area; the centre
            // gap (and the island under it) stays in the middle of the window.
            Positioned.fill(
              child: CustomMultiChildLayout(
                delegate: _BarLayout(widget.window.leadingInset),
                children: [
                LayoutId(id: _Slot.left, child: left),
                LayoutId(
                    id: _Slot.lists,
                    child: FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.centerRight,
                        child: SizedBox(height: SenseSizes.sessionToolbarHeight - 1, child: lists))),
                LayoutId(
                    id: _Slot.popups,
                    child: FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.centerLeft,
                        child: SizedBox(height: SenseSizes.sessionToolbarHeight - 1, child: popups))),
                LayoutId(id: _Slot.right, child: rightEnd),
                ],
              ),
            ),
          ]),
        );
      },
    );
  }
}

/// FO-B2: the line under the computer name with the image scale: "59 fps · 19 ms · %31 ölçekte".
/// The scale is left out while there is no image to speak of (connecting, no image, reconnecting).
String senseBarLineText(SenseLinkSample s, String line, int? scalePct) {
  if (scalePct == null || s.reconnectAttempt != null) return line;
  final health = senseLinkHealth(s);
  if (health == SenseLinkHealth.connecting || health == SenseLinkHealth.noImage) return line;
  return SenseSessionStrings.barLineWithScale(line, scalePct);
}

/// Y2: the bar line without its " ölçekte" tail when the whole line does not fit [maxWidth].
String senseFitBarLine(String line, double maxWidth, TextStyle style, TextDirection direction) {
  const tail = SenseSessionStrings.scaleSuffix;
  if (!line.endsWith(tail) || !maxWidth.isFinite) return line;
  final painter = TextPainter(text: TextSpan(text: line, style: style), textDirection: direction, maxLines: 1)
    ..layout();
  final fits = painter.width <= maxWidth;
  painter.dispose();
  return fits ? line : line.substring(0, line.length - tail.length);
}

enum _Slot { left, lists, popups, right }

/// Left and right blocks at the edges; the two middle groups meet at the centre (prototype
/// grid `minmax(0,1fr) minmax(0,1fr)`), so the island is in the middle. A group that does
/// not fit its side is scaled down instead of overflowing.
class _BarLayout extends MultiChildLayoutDelegate {
  _BarLayout(this.inset);

  /// Room kept free on the left (macOS traffic lights).
  final double inset;

  @override
  void performLayout(Size size) {
    // The Container's bottom line is already outside this area (its border is padding), so
    // the whole height is free. Sürüm 14 (T2): taking off one more pixel made the 45 px high
    // lists and popups scale down to 44/45 everywhere.
    final h = size.height;
    final w = size.width;
    final half = w / 2 - kSenseBarCentreGap / 2;
    final rightSize = layoutChild(_Slot.right, BoxConstraints(maxWidth: w * 0.42, minHeight: h, maxHeight: h));
    // Each middle group may use the room on its own side; both stay against the centre.
    // Sürüm 14 (T9, T2): the lists keep their text size; when the left side is short (the
    // macOS inset), the computer name gives way first (it ends in "…"), down to its minimum.
    final leftNatural = w * 0.26;
    final listsRoom = (half - inset - kSenseBarBrandMinWidth).clamp(0.0, w);
    final listsSize = layoutChild(_Slot.lists, BoxConstraints(maxWidth: listsRoom, minHeight: h, maxHeight: h));
    final leftMax = (half - inset - listsSize.width).clamp(0.0, leftNatural).toDouble();
    layoutChild(_Slot.left, BoxConstraints(maxWidth: leftMax, minHeight: h, maxHeight: h));
    final popupsRoom = (w / 2 - rightSize.width - kSenseBarCentreGap / 2).clamp(0.0, w);
    final popupsSize = layoutChild(_Slot.popups, BoxConstraints(maxWidth: popupsRoom, minHeight: h, maxHeight: h));
    positionChild(_Slot.left, Offset(inset, 0));
    positionChild(_Slot.right, Offset(w - rightSize.width, 0));
    positionChild(_Slot.lists, Offset(w / 2 - kSenseBarCentreGap / 2 - listsSize.width, 0));
    positionChild(_Slot.popups, Offset(w / 2 + kSenseBarCentreGap / 2, 0));
    assert(popupsSize.width <= popupsRoom + 0.5);
  }

  @override
  bool shouldRelayout(_BarLayout oldDelegate) => oldDelegate.inset != inset;
}

class _Brand extends StatelessWidget {
  const _Brand({required this.name, required this.line, required this.level, this.hint, this.onTap, this.scope});
  final String name;

  /// Sürüm 13 (#180): the connection whose closed cards fly into this logo.
  final String? scope;
  final String line;
  final SenseLevel level;

  /// Karar #152: what the frame rate means right now (hover).
  final String? hint;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final lineColor = switch (level) {
      SenseLevel.warn => SenseColors.warn,
      SenseLevel.hot => SenseColors.dangerText,
      _ => SenseColors.textMuted,
    };
    final dotColor = switch (level) {
      SenseLevel.ok => SenseColors.ok,
      SenseLevel.warn => SenseColors.warn,
      SenseLevel.hot => SenseColors.hot,
      SenseLevel.unknown => SenseColors.textDim,
    };
    // Sürüm 14 (#186, K-2): logo + name + line are one area; a press anywhere on it opens the
    // connection card. Only the logo's dot (closed cards, #180) takes its own click.
    // A Container (not a DecoratedBox): the right border takes its own pixel, as before (the
    // locked bar goldens keep their places).
    return Container(
      decoration: const BoxDecoration(border: Border(right: BorderSide(color: SenseColors.line))),
      child: SenseInteractive(
        key: const ValueKey('sense-bar-link'),
        onTap: onTap,
        semanticLabel: SenseSessionStrings.linkDetail,
        tooltip: hint ?? SenseSessionStrings.linkDetail,
        builder: (context, s) => Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            // Sürüm 13 (#180): cards fly into this logo; a dot while a closed warning holds.
            SenseDismissLogo(scope: scope, dotOnly: true, child: const SenseMark(width: 26, height: 24)),
            const SizedBox(width: 10),
            Flexible(
              child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: SenseTextStyles.of(weight: SenseFontWeight.bold, height: 1.2)),
                Row(mainAxisSize: MainAxisSize.min, children: [
                  Container(
                    width: 6,
                    height: 6,
                    margin: const EdgeInsets.only(right: 5),
                    decoration: BoxDecoration(shape: BoxShape.circle, color: dotColor),
                  ),
                  Flexible(
                    // Sürüm 14 (Y2): the computer name gives way first; the line keeps the numbers
                    // ("60 fps · 18 ms · %38") and only then loses " ölçekte" or ends in "…".
                    child: LayoutBuilder(builder: (context, box) {
                      final style = SenseTextStyles.of(
                          size: SenseFontSize.hintSmall,
                          color: s.hovered ? SenseColors.text : lineColor,
                          height: 1.2);
                      return Text(senseFitBarLine(line, box.maxWidth, style, Directionality.of(context)),
                          key: const ValueKey('sense-bar-link-text'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: style);
                    }),
                  ),
                ]),
              ],
              ),
            ),
          ]),
        ),
      ),
    );
  }
}

/// A list opener (`.cat`): label + caret; open = raised background.
class _MenuButton extends StatelessWidget {
  const _MenuButton({
    super.key,
    required this.label,
    required this.open,
    required this.onTap,
    this.leading = const [],
    this.tags = const [],
    this.compact = false,
  });
  final String label;

  /// T9 narrow window (≤ 1300 px): tighter padding (the caret stays, FO-B9).
  final bool compact;
  final bool open;
  final VoidCallback? onTap;
  final List<Widget> leading;
  final List<Widget> tags;

  @override
  Widget build(BuildContext context) {
    return SenseInteractive(
      onTap: onTap,
      semanticLabel: label,
      selected: open,
      builder: (context, s) {
        final fg = open || s.hovered ? SenseColors.text : SenseColors.textSecondary;
        return Container(
          padding: EdgeInsets.symmetric(horizontal: compact ? 7 : 10),
          color: open ? SenseColors.raised : (s.hovered ? SenseColors.hover : null),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            for (final w in leading) ...[w, const SizedBox(width: 6)],
            Text(label,
                maxLines: 1,
                style: SenseTextStyles.of(weight: SenseFontWeight.medium, color: fg)),
            for (final w in tags) ...[const SizedBox(width: 6), w],
            // Sürüm 12 (FO-B9): the ▾ shows at every width, 1280 px too.
            SizedBox(width: compact ? 4 : 6),
            const SenseCaret(
              key: ValueKey('sense-bar-caret'),
              direction: SenseCaretDirection.down,
              size: 10,
              small: true,
            ),
          ]),
        );
      },
    );
  }
}

/// A popup opener: label + worst-value dot; the open one has a white underline.
class _PopupButton extends StatelessWidget {
  const _PopupButton({super.key, required this.label, required this.active, required this.onTap, this.level});
  final String label;
  final bool active;
  final SenseLevel? level;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final dot = switch (level) {
      SenseLevel.ok => SenseColors.ok,
      SenseLevel.warn => SenseColors.warn,
      SenseLevel.hot => SenseColors.hot,
      _ => null,
    };
    return SenseInteractive(
      onTap: onTap,
      semanticLabel: label,
      selected: active,
      builder: (context, s) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 10),
        decoration: BoxDecoration(
          color: s.hovered ? SenseColors.hover : null,
          border: Border(bottom: BorderSide(color: active ? SenseColors.text : SenseColors.bg.withOpacity(0), width: 2)),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Text(label,
              maxLines: 1,
              style: SenseTextStyles.of(
                  weight: SenseFontWeight.medium,
                  color: active || s.hovered ? SenseColors.text : SenseColors.textSecondary)),
          if (dot != null) ...[
            const SizedBox(width: 7),
            SenseStatusDot(color: dot, size: 7, glow: level == SenseLevel.hot),
          ],
        ]),
      ),
    );
  }
}
