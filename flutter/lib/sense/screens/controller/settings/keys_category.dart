// Sense Remote (Sürüm 14, #169; prototype `p14KeysHTML`): "Kısayol tuşları" in the Controller settings.
// One row per action: the key combination, "Değiştir / Ata" listens for the next combination,
// a taken combination asks first, the list is kept in the account (and in this computer).
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../../../../common/widgets/keyboard_shortcuts/shortcut_constants.dart';
import '../../../../common/widgets/keyboard_shortcuts/shortcut_utils.dart' show shortcutKeyNameForEvent;
import '../../../sense.dart';
import '../../../strings/settings.dart';
import 'widgets.dart';

/// One action the screen names (`defaultKey` null = no default).
typedef SenseKeyAction = ({String id, String label, String? defaultKey});

const List<String> _defaultMods = ['primary', 'alt', 'shift'];

/// The actions of the prototype, in its order. Defaults are the core's (Ctrl/Cmd+Alt+Shift).
final List<SenseKeyAction> senseKeyActions = [
  (id: kShortcutActionToggleFullscreen, label: SenseSettingsStrings.keyFullscreen, defaultKey: 'enter'),
  (id: kShortcutActionSwitchDisplayPrev, label: SenseSettingsStrings.keyPrevDisplay, defaultKey: 'arrow_left'),
  (id: kShortcutActionToggleToolbar, label: SenseSettingsStrings.keyToolbar, defaultKey: 'b'),
  (id: kShortcutActionCloseTab, label: SenseSettingsStrings.keyClose, defaultKey: 'q'),
  (id: kShortcutActionPrivacyMode1, label: SenseSettingsStrings.keyGhost, defaultKey: null),
];

/// A key combination: modifiers (`primary` = Ctrl, on a Mac Cmd; `ctrl`; `alt`; `shift`) and a key name.
class SenseCombo {
  const SenseCombo(this.mods, this.key);

  final Set<String> mods;
  final String key;

  /// Same combination = same id (modifier order does not matter).
  String get id {
    final m = mods.toList()..sort();
    return '${m.join('+')}+$key';
  }

  @override
  bool operator ==(Object other) => other is SenseCombo && other.id == id;

  @override
  int get hashCode => id.hashCode;

  Map<String, dynamic> toBinding(String action) => {
        'action': action,
        'mods': [
          for (final m in const ['primary', 'ctrl', 'alt', 'shift'])
            if (mods.contains(m)) m
        ],
        'key': key,
      };

  /// Text of the combination ("Ctrl+Alt+Shift+B"; on a Mac "Cmd+Option+Shift+B").
  String label({bool mac = false}) {
    final parts = <String>[
      if (mods.contains('primary')) mac ? 'Cmd' : 'Ctrl',
      if (mods.contains('ctrl')) 'Ctrl',
      if (mods.contains('alt')) mac ? 'Option' : 'Alt',
      if (mods.contains('shift')) 'Shift',
      senseKeyLabel(key),
    ];
    return parts.join('+');
  }
}

/// Pure: readable name of a stored key name.
String senseKeyLabel(String key) {
  const named = {
    'arrow_left': 'Sol ok',
    'arrow_right': 'Sağ ok',
    'arrow_up': 'Yukarı ok',
    'arrow_down': 'Aşağı ok',
    'enter': 'Enter',
    'space': 'Boşluk',
    'delete': 'Delete',
    'backspace': 'Backspace',
    'tab': 'Tab',
    'insert': 'Insert',
    'home': 'Home',
    'end': 'End',
    'page_up': 'Page Up',
    'page_down': 'Page Down',
  };
  final n = named[key];
  if (n != null) return n;
  if (key.startsWith('digit')) return key.substring(5);
  return key.toUpperCase();
}

/// Pure: the combination of a stored binding; null when it cannot be read.
SenseCombo? senseComboOf(Map<String, dynamic> binding) {
  final mods = binding['mods'];
  final key = binding['key'];
  if (mods is! List || key is! String) return null;
  return SenseCombo({for (final m in mods) '$m'}, key);
}

/// Pure: the combination bound to [action], or null.
SenseCombo? senseComboFor(List<Map<String, dynamic>> bindings, String action) {
  for (final b in bindings) {
    if (b['action'] == action) return senseComboOf(b);
  }
  return null;
}

/// Pure: the action that already holds [combo] (other than [action]); null when it is free.
String? senseConflict(List<Map<String, dynamic>> bindings, String action, SenseCombo combo) {
  for (final b in bindings) {
    if (b['action'] != action && senseComboOf(b) == combo) return b['action'] as String;
  }
  return null;
}

/// Pure: [bindings] with [combo] given to [action]; the action's old binding and whoever held
/// [combo] are emptied.
List<Map<String, dynamic>> senseAssign(List<Map<String, dynamic>> bindings, String action, SenseCombo combo) {
  return [
    for (final b in bindings)
      if (b['action'] != action && senseComboOf(b) != combo) Map<String, dynamic>.of(b),
    combo.toBinding(action),
  ];
}

/// Pure: the five actions of this screen back at their defaults; other bindings stay.
List<Map<String, dynamic>> senseResetKeys(List<Map<String, dynamic>> bindings) {
  final ids = {for (final a in senseKeyActions) a.id};
  var out = <Map<String, dynamic>>[
    for (final b in bindings)
      if (!ids.contains(b['action'])) Map<String, dynamic>.of(b)
  ];
  for (final a in senseKeyActions) {
    final key = a.defaultKey;
    if (key == null) continue;
    final combo = SenseCombo(_defaultMods.toSet(), key);
    out = [
      for (final b in out)
        if (senseComboOf(b) != combo) b,
      combo.toBinding(a.id),
    ];
  }
  return out;
}

/// Pure: how many of the five actions have a key.
int senseKeysAssigned(List<Map<String, dynamic>> bindings) =>
    senseKeyActions.where((a) => senseComboFor(bindings, a.id) != null).length;

/// Pure: label of an action (a name the screen does not know = "başka bir işlem").
String senseKeyActionLabel(String id) {
  for (final a in senseKeyActions) {
    if (a.id == id) return a.label;
  }
  return SenseSettingsStrings.keysOther;
}

/// Why a press was refused.
enum SenseCaptureError { needModifier, notAllowed }

/// Pure: the combination of a press, or why it is refused. [key] is the stored key name (null = a
/// key that cannot be a shortcut).
({SenseCombo? combo, SenseCaptureError? error}) senseCaptureCombo({
  required String? key,
  required bool primary,
  required bool ctrl,
  required bool alt,
  required bool shift,
}) {
  if (key == null) return (combo: null, error: SenseCaptureError.notAllowed);
  if (!primary && !ctrl && !alt) return (combo: null, error: SenseCaptureError.needModifier);
  return (
    combo: SenseCombo({if (primary) 'primary', if (ctrl) 'ctrl', if (alt) 'alt', if (shift) 'shift'}, key),
    error: null,
  );
}

class SenseKeysCategoryBody extends StatefulWidget {
  const SenseKeysCategoryBody({
    super.key,
    required this.bindings,
    required this.onChanged,
    this.mac = false,
  });

  /// The current bindings.
  final List<Map<String, dynamic>> bindings;

  /// Keeps the new list; false = it could not be written to the account.
  final Future<bool> Function(List<Map<String, dynamic>> bindings) onChanged;
  final bool mac;

  @override
  State<SenseKeysCategoryBody> createState() => _SenseKeysCategoryBodyState();
}

class _SenseKeysCategoryBodyState extends State<SenseKeysCategoryBody> {
  late List<Map<String, dynamic>> _bindings = [for (final b in widget.bindings) Map<String, dynamic>.of(b)];
  String? _listening;
  String? _message;
  SenseCombo? _pending;
  String? _conflict;
  String? _savedFor;
  bool _accountOk = true;
  final _focus = FocusNode();

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  void _listen(String id) {
    setState(() {
      _listening = id;
      _message = null;
      _pending = null;
      _conflict = null;
    });
    _focus.requestFocus();
  }

  void _stop() => setState(() {
        _listening = null;
        _pending = null;
        _conflict = null;
        _message = null;
      });

  Future<void> _commit(String savedFor, List<Map<String, dynamic>> next) async {
    setState(() {
      _bindings = next;
      _listening = null;
      _pending = null;
      _conflict = null;
      _message = null;
    });
    final ok = await widget.onChanged(next);
    if (!mounted) return;
    setState(() {
      _accountOk = ok;
      _savedFor = savedFor;
    });
  }

  static const _modifierKeys = [
    LogicalKeyboardKey.controlLeft,
    LogicalKeyboardKey.controlRight,
    LogicalKeyboardKey.altLeft,
    LogicalKeyboardKey.altRight,
    LogicalKeyboardKey.shiftLeft,
    LogicalKeyboardKey.shiftRight,
    LogicalKeyboardKey.metaLeft,
    LogicalKeyboardKey.metaRight,
  ];

  KeyEventResult _onKey(FocusNode node, KeyEvent e) {
    final id = _listening;
    if (id == null || e is! KeyDownEvent || _conflict != null) return KeyEventResult.ignored;
    if (e.logicalKey == LogicalKeyboardKey.escape) {
      _stop();
      return KeyEventResult.handled;
    }
    if (_modifierKeys.contains(e.logicalKey)) return KeyEventResult.handled;
    final kb = HardwareKeyboard.instance;
    final r = senseCaptureCombo(
      key: shortcutKeyNameForEvent(e),
      primary: widget.mac ? kb.isMetaPressed : kb.isControlPressed,
      ctrl: widget.mac && kb.isControlPressed,
      alt: kb.isAltPressed,
      shift: kb.isShiftPressed,
    );
    final combo = r.combo;
    if (combo == null) {
      setState(() => _message = r.error == SenseCaptureError.notAllowed
          ? SenseSettingsStrings.keysNotAllowed
          : SenseSettingsStrings.keysNeedModifier);
      return KeyEventResult.handled;
    }
    final other = senseConflict(_bindings, id, combo);
    if (other != null) {
      setState(() {
        _pending = combo;
        _conflict = other;
      });
    } else {
      _commit(id, senseAssign(_bindings, id, combo));
    }
    return KeyEventResult.handled;
  }

  Widget _row(SenseKeyAction a) {
    final combo = senseComboFor(_bindings, a.id);
    final listening = _listening == a.id;
    final pending = _pending;
    final conflict = _conflict;
    if (listening && conflict != null && pending != null) {
      final other = senseKeyActionLabel(conflict);
      return SenseSettingRow(
        key: Key('sense-set-key-${a.id}'),
        label: a.label,
        description: SenseSettingsStrings.keysConflict(pending.label(mac: widget.mac), other),
        last: false,
        control: Row(mainAxisSize: MainAxisSize.min, children: [
          SenseButton(
            key: Key('sense-set-key-${a.id}-cancel'),
            label: SenseSettingsStrings.keysCancel,
            size: SenseButtonSize.small,
            onPressed: _stop,
          ),
          const SizedBox(width: SenseUi.iconGap),
          SenseButton(
            key: Key('sense-set-key-${a.id}-force'),
            label: SenseSettingsStrings.keysForce(other),
            kind: SenseButtonKind.primary,
            size: SenseButtonSize.small,
            onPressed: () => _commit(a.id, senseAssign(_bindings, a.id, pending)),
          ),
        ]),
      );
    }
    if (listening) {
      return SenseSettingRow(
        key: Key('sense-set-key-${a.id}'),
        label: a.label,
        description: _message ?? SenseSettingsStrings.keysPress,
        last: false,
        control: Row(mainAxisSize: MainAxisSize.min, children: [
          Text(SenseSettingsStrings.keysPressChip,
              key: Key('sense-set-key-${a.id}-listening'),
              style: SenseTextStyles.of(size: SenseFontSize.hint, color: SenseColors.warn)),
          const SizedBox(width: SenseUi.iconGap),
          SenseButton(
            key: Key('sense-set-key-${a.id}-cancel'),
            label: SenseSettingsStrings.keysCancel,
            size: SenseButtonSize.small,
            onPressed: _stop,
          ),
        ]),
      );
    }
    final saved = _savedFor == a.id;
    return SenseSettingRow(
      key: Key('sense-set-key-${a.id}'),
      label: a.label,
      description: saved ? (_accountOk ? SenseSettingsStrings.keysSaved : SenseSettingsStrings.keysNotSaved) : null,
      last: false,
      control: Row(mainAxisSize: MainAxisSize.min, children: [
        SenseRowValue(combo?.label(mac: widget.mac) ?? SenseSettingsStrings.keysNotAssigned),
        const SizedBox(width: SenseUi.iconGap),
        SenseButton(
          key: Key('sense-set-key-${a.id}-change'),
          label: combo == null ? SenseSettingsStrings.keysAssign : SenseSettingsStrings.keysChange,
          size: SenseButtonSize.small,
          onPressed: () => _listen(a.id),
        ),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) => Focus(
        focusNode: _focus,
        onKeyEvent: _onKey,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final a in senseKeyActions) _row(a),
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(SenseSettingsStrings.keysHint(widget.mac),
                  style: SenseTextStyles.of(size: SenseFontSize.hint, color: SenseColors.textMuted)),
            ),
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Align(
                alignment: Alignment.centerLeft,
                child: SenseButton(
                  key: const Key('sense-set-keys-reset'),
                  label: SenseSettingsStrings.keysReset,
                  size: SenseButtonSize.small,
                  onPressed: () => _commit('', senseResetKeys(_bindings)),
                ),
              ),
            ),
          ],
        ),
      );
}
