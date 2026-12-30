// Sense Remote: the iPhone's remote session (prototype `ipSess` upright, `ipLand` on its side).
// Pure: the picture, the hidden keyboard field and the sheet come in as widgets; session_page.dart
// binds them.
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../sense.dart';
import '../../strings/mobile.dart';
import '../../strings/session.dart';
import '../mobile_ui.dart';
import 'key_bar.dart';

enum SenseMobileSheetKind { screens, view, actions, chat, info }

/// What the session page shows of the connection.
class SenseMobileSessionInfo {
  const SenseMobileSessionInfo({
    required this.name,
    this.stats = '',
    this.weak = false,
    this.screenLabel = '',
    this.direct = false,
    this.canInput = true,
    this.viewOnly = false,
    this.mac = false,
    this.canCtrlAltDel = false,
    this.unread = 0,
  });

  final String name;

  /// "58 fps · 21 ms", empty while nothing is measured.
  final String stats;
  final bool weak;

  /// "Ekran 2 · Ana salon", empty with a single screen.
  final String screenLabel;

  /// A tap on the picture clicks there (instead of the touch pad).
  final bool direct;

  /// Mouse and keyboard are allowed on this connection.
  final bool canInput;

  /// The person chose "Yalnız izle" themselves.
  final bool viewOnly;
  final bool mac;
  final bool canCtrlAltDel;
  final int unread;
}

class SenseMobileSession extends StatelessWidget {
  const SenseMobileSession({
    super.key,
    required this.info,
    required this.picture,
    required this.padArea,
    required this.keyboardField,
    required this.keysOpen,
    required this.barOpen,
    required this.mods,
    required this.onBar,
    required this.onSheet,
    required this.onKeyboard,
    required this.onLeft,
    required this.onRight,
    required this.onMod,
    required this.onKey,
    required this.onCtrlAltDel,
    required this.onEnd,
  });

  final SenseMobileSessionInfo info;
  final Widget picture;

  /// Puts the touch gestures of the remote mouse on the pad.
  final Widget Function(Widget child) padArea;
  final Widget keyboardField;
  final bool keysOpen;

  /// On its side only: the bar with the actions is open (else the Sense mark).
  final bool barOpen;
  final Set<SenseMobileMod> mods;
  final ValueChanged<bool> onBar;
  final ValueChanged<SenseMobileSheetKind> onSheet;
  final ValueChanged<bool> onKeyboard;
  final VoidCallback onLeft;
  final VoidCallback onRight;
  final ValueChanged<SenseMobileMod> onMod;
  final ValueChanged<String> onKey;
  final VoidCallback onCtrlAltDel;
  final VoidCallback onEnd;

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    return ColoredBox(
      color: SenseColors.bg,
      child: Stack(fit: StackFit.expand, children: [
        // The iOS keyboard needs a field to write into; it is never seen.
        Positioned(left: 0, top: 0, width: 1, height: 1, child: Opacity(opacity: 0, child: keyboardField)),
        media.size.width > media.size.height ? _side(media) : _upright(media),
      ]),
    );
  }

  String get _stats => info.weak
      ? [SenseMobileStrings.weak, if (info.stats.isNotEmpty) info.stats].join(' · ')
      : (info.stats.isEmpty ? SenseMobileStrings.statsNone : info.stats);

  Widget _keys() => SenseMobileKeyBar(
        mods: mods,
        mac: info.mac,
        onMod: onMod,
        onKey: onKey,
        onCtrlAltDel: info.canCtrlAltDel ? onCtrlAltDel : null,
        onClose: () => onKeyboard(false),
      );

  // ------------------------------------------------------------------ upright

  static const double _headerHeight = 56;
  static const double _hintHeight = 30;

  /// Pad with its margins, at its smallest.
  static const double _padMin = 84;

  Widget _upright(MediaQueryData media) {
    final keyboard = keysOpen ? media.viewInsets.bottom : 0.0;
    final bottom = keyboard > 0 ? keyboard : media.padding.bottom;
    // 16:9 across the phone; over the keyboard of a small phone the picture gives way, so the
    // touch pad never disappears.
    final free = media.size.height - media.padding.top - _headerHeight - SenseMobileKeyBar.height - bottom;
    final full = media.size.width * 9 / 16;
    final hint = keysOpen && free - full >= _padMin + _hintHeight;
    final picture = keysOpen ? math.max(80.0, math.min(full, free - _padMin - (hint ? _hintHeight : 0))) : full;
    return Padding(
      padding: EdgeInsets.only(top: media.padding.top),
      child: Column(children: [
        _header(),
        SizedBox(
          width: double.infinity,
          height: picture,
          child: Stack(fit: StackFit.expand, children: [
            ColoredBox(color: SenseColors.surface, child: this.picture),
            if (info.screenLabel.isNotEmpty)
              Positioned(
                left: 10,
                top: 8,
                child: IgnorePointer(
                  child: Text(info.screenLabel,
                      style: senseMobileText(SenseMobileSize.tiny, color: SenseColors.textSecondary).copyWith(
                          shadows: const [Shadow(color: SenseColors.bg, blurRadius: 4)])),
                ),
              ),
          ]),
        ),
        if (hint)
          Container(
            height: _hintHeight,
            padding: const EdgeInsets.fromLTRB(18, 10, 18, 0),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text(SenseMobileStrings.keyboardHint,
                  style: senseMobileText(SenseMobileSize.small, color: SenseColors.textMuted)),
            ),
          ),
        Expanded(child: Padding(padding: const EdgeInsets.all(12), child: _pad())),
        if (keysOpen)
          _keys()
        else ...[
          if (!info.direct && info.canInput)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Row(children: [
                Expanded(child: _click('left', SenseMobileStrings.leftClick, onLeft)),
                const SizedBox(width: 10),
                Expanded(child: _click('right', SenseMobileStrings.rightClick, onRight)),
              ]),
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 8, 8, 4),
            child: Row(children: [for (final a in _actions()) Expanded(child: a)]),
          ),
        ],
        SizedBox(height: bottom),
      ]),
    );
  }

  Widget _header() => Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 12, 8),
        child: Row(children: [
          const SenseMark(width: 28, height: 26),
          const SizedBox(width: 10),
          Expanded(
            child: SenseInteractive(
              key: const Key('sense-m-info'),
              onTap: () => onSheet(SenseMobileSheetKind.info),
              builder: (context, s) => ConstrainedBox(
                constraints: const BoxConstraints(minHeight: SenseMobileSize.touch, minWidth: double.infinity),
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisAlignment: MainAxisAlignment.center,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(info.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: senseMobileText(SenseMobileSize.body, weight: SenseFontWeight.bold)),
                      Text(_stats,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: senseMobileText(SenseMobileSize.small,
                              color: info.weak ? SenseColors.warn : SenseColors.textMuted)),
                    ]),
              ),
            ),
          ),
          const SizedBox(width: 10),
          _end(),
        ]),
      );

  Widget _end() => SizedBox(
        width: 68,
        child: SenseMobileButton(
          key: const Key('sense-m-end'),
          label: SenseMobileStrings.end,
          kind: SenseMobileButtonKind.danger,
          height: SenseMobileSize.touch,
          size: SenseMobileSize.action,
          onTap: onEnd,
        ),
      );

  Widget _click(String key, String label, VoidCallback onTap) => SenseMobileButton(
      key: Key('sense-m-$key'), label: label, height: 50, size: SenseMobileSize.body, onTap: onTap);

  Widget _pad() {
    final lines = !info.canInput
        ? [info.viewOnly ? SenseMobileStrings.viewOnlyChosen : SenseMobileStrings.viewOnly]
        : info.direct
            ? SenseMobileStrings.directHelp
            : SenseMobileStrings.padHelp;
    final box = Container(
      key: const Key('sense-m-pad'),
      width: double.infinity,
      height: double.infinity,
      alignment: Alignment.center,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: BoxDecoration(
        color: SenseColors.surface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: SenseColors.line),
      ),
      child: LayoutBuilder(
        builder: (context, b) => FittedBox(
          fit: BoxFit.scaleDown,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Text(info.direct ? SenseMobileStrings.direct : SenseMobileStrings.pad,
                style: senseMobileText(SenseMobileSize.body, weight: SenseFontWeight.medium)),
            // Beside the keyboard there is no room for the help.
            if (b.maxHeight > 110) ...[
              const SizedBox(height: 4),
              for (final l in lines)
                Text(l, style: senseMobileText(SenseMobileSize.small, color: SenseColors.textMuted, height: 1.6)),
            ],
          ]),
        ),
      ),
    );
    return info.direct || !info.canInput ? box : padArea(box);
  }

  List<Widget> _actions() => [
        _action('screens', SenseMobileStrings.screensAction, () => onSheet(SenseMobileSheetKind.screens)),
        _action('view', SenseSessionStrings.display, () => onSheet(SenseMobileSheetKind.view)),
        _action('keyboard', SenseMobileStrings.keyboard, info.canInput ? () => onKeyboard(true) : null),
        _action('actions', SenseSessionStrings.actions, () => onSheet(SenseMobileSheetKind.actions)),
        _action('chat', SenseMobileStrings.chat, () => onSheet(SenseMobileSheetKind.chat), badge: info.unread),
      ];

  Widget _action(String key, String label, VoidCallback? onTap, {int badge = 0}) => SenseInteractive(
        key: Key('sense-m-action-$key'),
        onTap: onTap,
        builder: (context, s) => SizedBox(
          height: 46,
          child: Stack(clipBehavior: Clip.none, children: [
            Positioned.fill(
              left: 2,
              right: 2,
              child: Center(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(label,
                      maxLines: 1,
                      style: senseMobileText(SenseMobileSize.action,
                          weight: SenseFontWeight.medium,
                          color: onTap == null
                              ? SenseColors.textDim
                              : s.pressed
                                  ? SenseColors.textMuted
                                  : SenseColors.text)),
                ),
              ),
            ),
            // Over the word, never on it.
            if (badge > 0) Positioned(right: 2, top: -6, child: _Badge(count: badge)),
          ]),
        ),
      );

  // ------------------------------------------------------------------ on its side

  Widget _side(MediaQueryData media) {
    final keyboard = keysOpen ? media.viewInsets.bottom : 0.0;
    final low = media.padding.bottom < 10 ? 10.0 : media.padding.bottom;
    return Padding(
      padding: EdgeInsets.only(bottom: keyboard),
      child: Column(children: [
        Expanded(
          child: Stack(fit: StackFit.expand, children: [
            picture,
            Positioned(
              top: 4,
              left: 60,
              right: 60,
              // Beside the pill a touch goes on to the remote screen.
              child: Center(
                child: SenseInteractive(
                  key: const Key('sense-m-info'),
                  onTap: () => onSheet(SenseMobileSheetKind.info),
                  builder: (context, s) =>
                      SizedBox(height: SenseMobileSize.touch, child: Center(widthFactor: 1, child: _pill())),
                ),
              ),
            ),
            if (!keysOpen && barOpen)
              Positioned(
                left: media.padding.left + 12,
                right: media.padding.right + 12,
                bottom: low,
                child: Center(child: _bar()),
              ),
            if (!keysOpen && !barOpen)
              Positioned(right: media.padding.right + 16, bottom: low + 6, child: _markButton()),
          ]),
        ),
        if (keysOpen)
          Padding(
            padding: EdgeInsets.only(left: media.padding.left, right: media.padding.right),
            child: _keys(),
          ),
      ]),
    );
  }

  Widget _pill() => Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
        decoration: BoxDecoration(color: SenseColors.bg.withOpacity(.6), borderRadius: BorderRadius.circular(16)),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          SenseLed(level: info.weak ? SenseLevel.warn : SenseLevel.ok, size: 7),
          const SizedBox(width: 8),
          Flexible(
            child: Text('${info.name} · $_stats',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: senseMobileText(SenseMobileSize.small, color: SenseColors.textSecondary)),
          ),
        ]),
      );

  Widget _bar() => Container(
        key: const Key('sense-m-bar'),
        constraints: const BoxConstraints(maxWidth: 640),
        padding: const EdgeInsets.all(6),
        decoration: BoxDecoration(
          color: SenseColors.bg.withOpacity(.88),
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: SenseColors.lineStrong),
        ),
        child: Row(children: [
          for (final a in _actions()) Expanded(child: a),
          Expanded(child: _action('hide', SenseMobileStrings.hideBar, () => onBar(false))),
          // Last and apart: a thumb that misses its neighbour must not end the session.
          const SizedBox(width: 12),
          Expanded(child: _end()),
        ]),
      );

  Widget _markButton() => SenseInteractive(
        key: const Key('sense-m-mark'),
        semanticLabel: SenseMobileStrings.openBar,
        onTap: () => onBar(true),
        builder: (context, s) => Stack(clipBehavior: Clip.none, children: [
          Container(
            width: 54,
            height: 54,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: s.pressed ? SenseColors.hover : SenseColors.bg.withOpacity(.75),
              shape: BoxShape.circle,
              border: Border.all(color: SenseColors.lineStrong),
            ),
            child: const SenseMark(width: 26, height: 24),
          ),
          if (info.unread > 0) Positioned(right: -2, top: -2, child: _Badge(count: info.unread)),
        ]),
      );
}

class _Badge extends StatelessWidget {
  const _Badge({required this.count});

  final int count;

  @override
  Widget build(BuildContext context) => Container(
        constraints: const BoxConstraints(minWidth: 18),
        height: 18,
        alignment: Alignment.center,
        padding: const EdgeInsets.symmetric(horizontal: 5),
        decoration: BoxDecoration(color: SenseColors.text, borderRadius: BorderRadius.circular(9)),
        child: Text(count > 9 ? '9+' : '$count',
            style: senseMobileText(SenseMobileSize.tiny, weight: SenseFontWeight.bold, color: SenseColors.bg, height: 1)),
      );
}
