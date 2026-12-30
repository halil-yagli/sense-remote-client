// Sense Remote: the special keys above the iOS keyboard (prototype `.ip-keys`): the modifiers
// stay pressed until they are tapped again.
import 'package:flutter/material.dart';

import '../../sense.dart';
import '../../strings/mobile.dart';
import '../mobile_ui.dart';

enum SenseMobileMod { ctrl, alt, shift, win }

class SenseMobileKeyBar extends StatelessWidget {
  const SenseMobileKeyBar({
    super.key,
    required this.mods,
    required this.mac,
    required this.onMod,
    required this.onKey,
    required this.onCtrlAltDel,
    required this.onClose,
  });

  final Set<SenseMobileMod> mods;

  /// The remote computer is a Mac: "Cmd" instead of "Win".
  final bool mac;
  final ValueChanged<SenseMobileMod> onMod;

  /// RustDesk key name ("VK_ESCAPE").
  final ValueChanged<String> onKey;

  /// Null = the remote computer does not take it.
  final VoidCallback? onCtrlAltDel;
  final VoidCallback onClose;

  static const double height = SenseMobileSize.touch + 12;

  @override
  Widget build(BuildContext context) => Container(
        key: const Key('sense-m-keys'),
        height: height,
        color: SenseColors.surface,
        child: Row(children: [
          Expanded(
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
              children: [
                _mod(SenseMobileMod.ctrl, SenseMobileStrings.keyCtrl),
                _mod(SenseMobileMod.alt, SenseMobileStrings.keyAlt),
                _mod(SenseMobileMod.shift, SenseMobileStrings.keyShift),
                _mod(SenseMobileMod.win, mac ? SenseMobileStrings.keyCmd : SenseMobileStrings.keyWin),
                _key('VK_ESCAPE', SenseMobileStrings.keyEsc),
                _key('VK_TAB', SenseMobileStrings.keyTab),
                if (onCtrlAltDel != null)
                  _cap(const Key('sense-m-key-cad'), SenseMobileStrings.keyCtrlAltDel, onCtrlAltDel!),
                _key('VK_LEFT', SenseMobileStrings.keyLeft, glyph: SenseGlyphKind.left),
                _key('VK_UP', SenseMobileStrings.keyUp, glyph: SenseGlyphKind.up),
                _key('VK_DOWN', SenseMobileStrings.keyDown, glyph: SenseGlyphKind.down),
                _key('VK_RIGHT', SenseMobileStrings.keyRight, glyph: SenseGlyphKind.right),
                for (final n in const [1, 2, 5, 11]) _key('VK_F$n', 'F$n'),
              ],
            ),
          ),
          const ColoredBox(color: SenseColors.line, child: SizedBox(width: 1, height: 28)),
          // The iOS keyboard has no key that closes it.
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6),
            child: _cap(const Key('sense-m-keys-close'), SenseMobileStrings.close, onClose, plain: true),
          ),
        ]),
      );

  Widget _mod(SenseMobileMod m, String label) =>
      _cap(Key('sense-m-mod-${m.name}'), label, () => onMod(m), on: mods.contains(m));

  Widget _key(String name, String label, {SenseGlyphKind? glyph}) =>
      _cap(Key('sense-m-key-$name'), label, () => onKey(name), glyph: glyph);

  Widget _cap(Key key, String label, VoidCallback onTap, {bool? on, SenseGlyphKind? glyph, bool plain = false}) => Padding(
        padding: EdgeInsets.only(right: plain ? 0 : 6),
        child: SenseInteractive(
          key: key,
          onTap: onTap,
          toggled: on,
          semanticLabel: label,
          builder: (context, s) {
            final fg = on == true ? SenseColors.bg : SenseColors.text;
            return ExcludeSemantics(
              child: Container(
                constraints: const BoxConstraints(minWidth: 46),
                height: SenseMobileSize.touch,
                alignment: Alignment.center,
                padding: const EdgeInsets.symmetric(horizontal: 11),
                decoration: BoxDecoration(
                  color: on == true
                      ? SenseColors.text
                      : plain
                          ? null
                          : s.pressed
                              ? SenseColors.lineStrong
                              : SenseColors.line,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: glyph != null
                    ? SenseGlyph(glyph, size: SenseMobileSize.group, color: fg)
                    : Text(label,
                        style: senseMobileText(SenseMobileSize.action, weight: SenseFontWeight.medium, color: fg)),
              ),
            );
          },
        ),
      );
}
