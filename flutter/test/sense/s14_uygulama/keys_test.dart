// Sürüm 14 UY14 (#169): "Kısayol tuşları" — model and screen.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common/widgets/keyboard_shortcuts/shortcut_constants.dart';
import 'package:flutter_hbb/sense/screens/controller/settings/keys_category.dart';
import 'package:flutter_test/flutter_test.dart';

import '../controller_settings/support.dart';

List<Map<String, dynamic>> _defaults() => senseResetKeys(const []);

void main() {
  group('model', () {
    test('defaults: four keys, Hayalet mod unassigned', () {
      final b = _defaults();
      expect(senseKeysAssigned(b), 4);
      expect(senseComboFor(b, kShortcutActionPrivacyMode1), isNull);
      expect(senseComboFor(b, kShortcutActionToggleToolbar)!.label(), 'Ctrl+Alt+Shift+B');
      expect(senseComboFor(b, kShortcutActionToggleToolbar)!.label(mac: true), 'Cmd+Option+Shift+B');
      expect(senseComboFor(b, kShortcutActionSwitchDisplayPrev)!.label(), 'Ctrl+Alt+Shift+Sol ok');
    });

    test('a press needs Ctrl/Cmd or Alt; a key that is no shortcut is refused', () {
      final shiftOnly = senseCaptureCombo(key: 'a', primary: false, ctrl: false, alt: false, shift: true);
      expect(shiftOnly.error, SenseCaptureError.needModifier);
      final none = senseCaptureCombo(key: null, primary: true, ctrl: false, alt: false, shift: false);
      expect(none.error, SenseCaptureError.notAllowed);
      final ok = senseCaptureCombo(key: 'k', primary: true, ctrl: false, alt: true, shift: false);
      expect(ok.combo!.label(), 'Ctrl+Alt+K');
      expect(ok.combo!.toBinding('x'), {
        'action': 'x',
        'mods': ['primary', 'alt'],
        'key': 'k',
      });
    });

    test('conflict names the holder; assigning empties the holder and the old key', () {
      final b = _defaults();
      final taken = senseComboFor(b, kShortcutActionCloseTab)!;
      expect(senseConflict(b, kShortcutActionToggleToolbar, taken), kShortcutActionCloseTab);
      expect(senseConflict(b, kShortcutActionCloseTab, taken), isNull, reason: 'its own key is no conflict');
      final next = senseAssign(b, kShortcutActionToggleToolbar, taken);
      expect(senseComboFor(next, kShortcutActionToggleToolbar), taken);
      expect(senseComboFor(next, kShortcutActionCloseTab), isNull);
      expect(senseKeysAssigned(next), 3);
    });

    test('other bindings stay; reset brings only these actions back', () {
      final other = {
        'action': kShortcutActionScreenshot,
        'mods': ['primary', 'alt', 'shift'],
        'key': 'p'
      };
      final b = [other, ..._defaults()];
      final changed = senseAssign(b, kShortcutActionToggleToolbar, const SenseCombo({'alt'}, 'z'));
      final back = senseResetKeys(changed);
      expect(back.where((x) => x['action'] == kShortcutActionScreenshot), hasLength(1));
      expect(senseComboFor(back, kShortcutActionToggleToolbar)!.label(), 'Ctrl+Alt+Shift+B');
    });

    test('an unknown holder is named "başka bir işlem"', () {
      expect(senseKeyActionLabel(kShortcutActionScreenshot), 'başka bir işlem');
      expect(senseKeyActionLabel(kShortcutActionCloseTab), 'Bağlantıyı bitir');
    });
  });

  group('screen', () {
    late List<List<Map<String, dynamic>>> saved;

    Future<void> pump(WidgetTester tester, {bool accountOk = true, bool mac = false}) async {
      saved = [];
      await pumpSense(
          tester,
          SizedBox(
            width: 900,
            height: 900,
            child: SingleChildScrollView(
              child: SenseKeysCategoryBody(
                bindings: _defaults(),
                mac: mac,
                onChanged: (b) async {
                  saved.add(b);
                  return accountOk;
                },
              ),
            ),
          ),
          size: const Size(900, 900),
          center: false);
    }

    String id(String a) => 'sense-set-key-$a';

    testWidgets('Değiştir listens; Esc cancels', (tester) async {
      await pump(tester);
      await tester.tap(find.byKey(Key('${id(kShortcutActionToggleToolbar)}-change')));
      await tester.pump();
      expect(find.byKey(Key('${id(kShortcutActionToggleToolbar)}-listening')), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      expect(find.byKey(Key('${id(kShortcutActionToggleToolbar)}-listening')), findsNothing);
      expect(saved, isEmpty);
    });

    testWidgets('a free combination is kept and "Kaydedildi" shows', (tester) async {
      await pump(tester);
      await tester.tap(find.byKey(Key('${id(kShortcutActionPrivacyMode1)}-change')));
      await tester.pump();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.keyG, physicalKey: PhysicalKeyboardKey.keyG);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.keyG, physicalKey: PhysicalKeyboardKey.keyG);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      expect(saved, hasLength(1));
      expect(senseComboFor(saved.single, kShortcutActionPrivacyMode1)!.label(), 'Ctrl+Alt+G');
      expect(find.text('Kaydedildi · hesabına yazıldı'), findsOneWidget);
    });

    testWidgets('a press without Ctrl/Alt is refused with the reason', (tester) async {
      await pump(tester);
      await tester.tap(find.byKey(Key('${id(kShortcutActionPrivacyMode1)}-change')));
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.keyG, physicalKey: PhysicalKeyboardKey.keyG);
      await tester.pump();
      expect(find.text('En az Ctrl (Mac: Cmd) ya da Alt ile birlikte bas'), findsOneWidget);
      expect(saved, isEmpty);
    });

    testWidgets('a taken combination asks; Vazgeç keeps, "Yine de ata" moves it', (tester) async {
      await pump(tester);
      Future<void> pressTaken() async {
        await tester.tap(find.byKey(Key('${id(kShortcutActionPrivacyMode1)}-change')));
        await tester.pump();
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.keyQ, physicalKey: PhysicalKeyboardKey.keyQ);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.keyQ, physicalKey: PhysicalKeyboardKey.keyQ);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pump();
      }

      await pressTaken();
      expect(find.text('Ctrl+Alt+Shift+Q tuşu “Bağlantıyı bitir” için kullanılıyor.'), findsOneWidget);
      await tester.tap(find.byKey(Key('${id(kShortcutActionPrivacyMode1)}-cancel')));
      await tester.pump();
      expect(saved, isEmpty);

      await pressTaken();
      await tester.tap(find.byKey(Key('${id(kShortcutActionPrivacyMode1)}-force')));
      await tester.pumpAndSettle();
      expect(saved, hasLength(1));
      expect(senseComboFor(saved.single, kShortcutActionCloseTab), isNull);
      expect(senseComboFor(saved.single, kShortcutActionPrivacyMode1)!.label(), 'Ctrl+Alt+Shift+Q');
    });

    testWidgets('account could not store: the row says so', (tester) async {
      await pump(tester, accountOk: false);
      await tester.tap(find.byKey(Key('${id(kShortcutActionPrivacyMode1)}-change')));
      await tester.pump();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.keyG, physicalKey: PhysicalKeyboardKey.keyG);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.keyG, physicalKey: PhysicalKeyboardKey.keyG);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
      await tester.pumpAndSettle();
      expect(find.text('Bu bilgisayara kaydedildi · hesaba yazılamadı'), findsOneWidget);
    });
  });
}
