// Sense Remote: behaviour of the iPhone screens (#198): list, sheets, session and keyboard.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/mobile/ios_soft_keyboard.dart';
import 'package:flutter_hbb/sense/mobile/login_view.dart';
import 'package:flutter_hbb/sense/mobile/one_at_a_time.dart';
import 'package:flutter_hbb/sense/mobile/session/key_bar.dart';
import 'package:flutter_hbb/sense/mobile/session/session_covers.dart';
import 'package:flutter_hbb/sense/mobile/session/session_sheets.dart';
import 'package:flutter_hbb/sense/mobile/session/session_view.dart';
import 'package:flutter_hbb/sense/screens/session/layers/connect_cards.dart';
import 'package:flutter_hbb/sense/sense.dart';
import 'package:flutter_hbb/sense/strings/controller.dart';
import 'package:flutter_hbb/sense/strings/mobile.dart';
import 'package:flutter_test/flutter_test.dart';

import '../connect_cards/support.dart' show FakeConnectHost;
import '../controller_list/support.dart' show FakeLogin;
import 'support.dart';

/// Every control on screen is at least 44 × 44 pt.
void expectTouchable(WidgetTester tester) {
  for (final e in find.byType(SenseInteractive).evaluate()) {
    final size = e.size!;
    expect(size.height, greaterThanOrEqualTo(44), reason: '${e.widget.key} $size');
    expect(size.width, greaterThanOrEqualTo(44), reason: '${e.widget.key} $size');
  }
}

void main() {
  group('list', () {
    testWidgets('groups, counts and the most telling line', (tester) async {
      await pumpPhone(tester, tabs(computers()));
      expect(find.text('6 / 8 çevrimiçi'), findsOneWidget);
      expect(find.text('Tümü 8'), findsOneWidget);
      expect(find.text('Örnek Müze'), findsOneWidget);
      expect(find.text('Meşgul · Mevlüt bağlı'), findsOneWidget);
      expect(find.textContaining('son görülme'), findsOneWidget);
      expectTouchable(tester);
    });

    testWidgets('search and filter work together', (tester) async {
      await pumpPhone(tester, tabs(computers()));
      await tester.enterText(find.byType(TextField), 'kiosk');
      await tester.pump();
      expect(find.text('Galeri kioskı'), findsOneWidget);
      expect(find.text('Giriş kiosk 2'), findsOneWidget);
      expect(find.text('Media server A'), findsNothing);
      await tester.tap(find.byKey(const Key('sense-m-filter-online')));
      await tester.pump();
      expect(find.text('Giriş kiosk 2'), findsNothing);
      await tester.tap(find.byKey(const Key('sense-m-filter-attention')));
      await tester.pump();
      expect(find.text(SenseMobileStrings.noMatchTitle), findsOneWidget);
    });

    testWidgets('a row opens its computer; the panel can be asked again', (tester) async {
      String? opened;
      var asked = 0;
      await pumpPhone(tester, tabs(computers(stale: true, onOpen: (id) => opened = id, onRefresh: () async => asked++)));
      expect(find.text(SenseMobileStrings.lastKnown), findsOneWidget);
      await tester.tap(find.byKey(const Key('sense-m-list-retry')));
      await tester.pump();
      expect(asked, 1);
      await tester.tap(find.byKey(const Key('sense-m-pc-482913207')));
      expect(opened, '482913207');
    });

    testWidgets('pull down asks the panel', (tester) async {
      var asked = 0;
      await pumpPhone(tester, tabs(computers(onRefresh: () async => asked++)));
      await tester.fling(find.text('Örnek Müze'), const Offset(0, 400), 1000);
      await tester.pumpAndSettle();
      expect(asked, 1);
    });
  });

  group('turning the phone', () {
    for (final (name, phone) in const [('15', Phone.side), ('SE', Phone.seSide)]) {
      testWidgets('list and settings fit $name on its side', (tester) async {
        await pumpPhone(tester, tabs(computers()), phone: phone);
        expectTouchable(tester);
        // Two computers of a project stand beside each other.
        final a = tester.getRect(find.byKey(const Key('sense-m-pc-482913207')));
        final rows = [
          for (final e in find.byWidgetPredicate((w) => '${w.key}'.contains('sense-m-pc-')).evaluate())
            tester.getRect(find.byKey(e.widget.key!)),
        ];
        expect(rows.where((r) => r.top == a.top && r.left != a.left), isNotEmpty);
        await pumpPhone(tester, tabs(settings(), selected: 1), phone: phone);
        expectTouchable(tester);
      });
    }

    testWidgets('keeps the search, its keyboard focus and the filter', (tester) async {
      await pumpPhone(tester, tabs(computers()));
      await tester.tap(find.byKey(const Key('sense-m-filter-online')));
      await tester.enterText(find.byType(TextField), 'kiosk');
      await tester.pump();
      for (final phone in const [Phone.side, Phone.p15]) {
        await pumpPhone(tester, tabs(computers()), phone: phone);
        expect(find.text('Galeri kioskı'), findsOneWidget);
        expect(find.text('Giriş kiosk 2'), findsNothing);
        expect(tester.state<EditableTextState>(find.byType(EditableText)).widget.focusNode.hasFocus, isTrue);
      }
    });

    testWidgets('keeps a password that is being typed', (tester) async {
      final c = SenseConnectController(host: FakeConnectHost()..trustAvailable = false, autoStart: false);
      addTearDown(c.dispose);
      c.onMessage('input-password', '', '', false);
      final cover = SenseMobileConnectCover(controller: c, name: 'Media server A');
      await pumpPhone(tester, cover);
      await tester.enterText(find.byType(TextField), 'deneme');
      await pumpPhone(tester, cover, phone: Phone.side, keyboard: 200);
      final field = tester.widget<EditableText>(find.byType(EditableText));
      expect(field.controller.text, 'deneme');
      expect(field.focusNode.hasFocus, isTrue);
      // The field and its button are both over the keyboard.
      expect(tester.getRect(find.byKey(const Key('sense-m-c-connect'))).bottom, lessThanOrEqualTo(393 - 200));
    });
  });

  test('a refresh asked for while one runs comes after it, once', () async {
    final one = SenseOneAtATime();
    final gates = <Completer<void>>[];
    Future<void> job() => (gates..add(Completer<void>())).last.future;
    var done = 0;
    final first = one.run(job);
    unawaited(one.run(job)); // the timer's: the running one is enough
    unawaited(one.run(job, again: true).then((_) => done++));
    unawaited(one.run(job, again: true).then((_) => done++));
    expect(gates.length, 1);
    gates[0].complete();
    await first;
    await pumpEventQueue();
    expect((gates.length, done), (2, 0));
    gates[1].complete();
    await pumpEventQueue();
    expect((gates.length, done), (2, 2));
    unawaited(one.run(job));
    expect(gates.length, 3);
  });

  group('computer', () {
    testWidgets('connects; ghost start is a choice', (tester) async {
      final log = <String>[];
      await pumpPhone(tester, detail('482913209', log: log), phone: Phone.se);
      expectTouchable(tester);
      await tester.ensureVisible(find.byKey(const Key('sense-m-connect')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('sense-m-ghost-start')));
      await tester.tap(find.byKey(const Key('sense-m-connect')));
      expect(log, ['ghost:false', 'connect']);
    });

    testWidgets('busy, or without the right: no connection', (tester) async {
      final log = <String>[];
      await pumpPhone(tester, detail('482913210', log: log));
      await tester.tap(find.byKey(const Key('sense-m-connect')), warnIfMissed: false);
      expect(log, isEmpty);
      await pumpPhone(tester, detail('482913209', canConnect: false, log: log));
      expect(find.text(SenseMobileStrings.noRight), findsOneWidget);
      await tester.tap(find.byKey(const Key('sense-m-connect')), warnIfMissed: false);
      expect(log, isEmpty);
    });

    testWidgets('closes with the cross and beside the sheet', (tester) async {
      final log = <String>[];
      await pumpPhone(tester, detail('482913211', log: log));
      expect(find.text(SenseMobileStrings.tryAnyway), findsOneWidget);
      await tester.tap(find.byKey(const Key('sense-m-sheet-close')));
      await tester.tapAt(const Offset(200, 80));
      expect(log, ['close', 'close']);
    });
  });

  testWidgets('sign-in: opens the page, shows the code, gives up', (tester) async {
    final backend = FakeLogin();
    await pumpPhone(tester, SenseMobileLogin(backend: backend));
    await tester.tap(find.byKey(const Key('sense-m-login')));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('731 · 054'), findsOneWidget);
    expect(find.text('Tarayıcıda onayla'), findsOneWidget);
    expect(backend.calls, contains('open:https://panel.example/oidc'));
    await tester.tap(find.byKey(const Key('sense-m-login-cancel')));
    await tester.pump();
    expect(find.byKey(const Key('sense-m-login')), findsOneWidget);
    expect(backend.calls, contains('cancel'));
    await tester.pumpWidget(const SizedBox());
  });

  group('sign-in refused', () {
    for (final (sent, shown) in const [
      // The panel's sentences.
      ('En fazla 3 iPhone kullanabilirsiniz. Yenisini eklemek için eski telefonunuz panelden kaldırılmalı.', null),
      ('Bu telefonun kimliği değişti. Uygulamayı silip yeniden kurun.', null),
      ('iPhone doğrulanamadı. Uygulamayı güncelleyip yeniden giriş yapın.', null),
      ('iPhone cihaz kimliği doğrulanamadı.', null),
      // The core's.
      ('Giriş süresi doldu. Yeniden deneyin.', null),
      ('Panel bu telefondan girişi kabul etmedi. Ekibinize haber verin.', null),
      ('Telefonun güvenli deposu açılamadı. Telefonun kilidini açıp yeniden deneyin.', null),
      ('Giriş bu telefonda saklanamadı', null),
      // Not for a person.
      ('panel_unreachable', SenseCommonStrings.panelUnreachable),
      ('expected value at line 1 column 1', SenseCommonStrings.panelUnreachable),
      ('timeout', SenseControllerStrings.loginFailed),
      ('invalid_request', SenseControllerStrings.loginFailed),
    ]) {
      testWidgets(sent, (tester) async {
        final backend = FakeLogin()..results = [jsonEncode({'failed_msg': sent, 'url': ''})];
        await pumpPhone(tester, SenseMobileLogin(backend: backend), phone: Phone.se);
        await tester.tap(find.byKey(const Key('sense-m-login')));
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
        expect(find.text(shown ?? sent), findsOneWidget);
        expect(find.byKey(const Key('sense-m-login')), findsOneWidget);
        await tester.pumpWidget(const SizedBox());
      });
    }
  });

  testWidgets('sign-out asks once more in place', (tester) async {
    var out = 0;
    await pumpPhone(tester, tabs(settings(onSignOut: () async => out++), selected: 1));
    expectTouchable(tester);
    await tester.ensureVisible(find.byKey(const Key('sense-m-signout')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('sense-m-signout')));
    await tester.pump();
    expect(out, 0);
    await tester.ensureVisible(find.byKey(const Key('sense-m-signout-go')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('sense-m-signout-go')));
    await tester.pump();
    expect(out, 1);
  });

  group('session', () {
    for (final (name, phone) in const [('SE', Phone.se), ('15', Phone.p15)]) {
      testWidgets('upright on $name: buttons', (tester) async {
        final log = <String>[];
        await pumpPhone(tester, session(log: log), phone: phone);
        expectTouchable(tester);
        for (final k in ['left', 'right', 'action-screens', 'action-keyboard', 'action-chat', 'action-more', 'end']) {
          await tester.tap(find.byKey(Key('sense-m-$k')));
        }
        expect(log, ['left', 'right', 'sheet:screens', 'keyboard:true', 'sheet:chat', 'sheet:more', 'end']);
      });
    }

    testWidgets('on its side: the bar hides behind the Sense mark', (tester) async {
      final log = <String>[];
      await pumpPhone(tester, session(log: log), phone: Phone.seSide);
      expectTouchable(tester);
      expect(find.byKey(const Key('sense-m-pad')), findsNothing);
      await tester.tap(find.byKey(const Key('sense-m-action-hide')));
      await pumpPhone(tester, session(log: log, barOpen: false), phone: Phone.seSide);
      expect(find.byKey(const Key('sense-m-bar')), findsNothing);
      await tester.tap(find.byKey(const Key('sense-m-mark')));
      expect(log, ['bar:false', 'bar:true']);
    });

    testWidgets('special keys; the modifier shows that it is down', (tester) async {
      final log = <String>[];
      await pumpPhone(tester, session(log: log, keysOpen: true, mods: const {SenseMobileMod.ctrl}),
          phone: Phone.se, keyboard: 291);
      expectTouchable(tester);
      // A small phone keeps its touch pad over the keyboard.
      expect(tester.getSize(find.byKey(const Key('sense-m-pad'))).height, greaterThanOrEqualTo(44));
      final ctrl = tester.widget<SenseInteractive>(find.byKey(const Key('sense-m-mod-ctrl')));
      expect(ctrl.toggled, isTrue);
      await tester.tap(find.byKey(const Key('sense-m-mod-alt')));
      await tester.tap(find.byKey(const Key('sense-m-key-VK_ESCAPE')));
      await tester.dragUntilVisible(find.byKey(const Key('sense-m-key-VK_F11')),
          find.descendant(of: find.byKey(const Key('sense-m-keys')), matching: find.byType(ListView)), const Offset(-120, 0));
      await tester.tap(find.byKey(const Key('sense-m-key-VK_F11')));
      await tester.tap(find.byKey(const Key('sense-m-keys-close')));
      expect(log, ['mod:alt', 'key:VK_ESCAPE', 'key:VK_F11', 'keyboard:false']);
    });

    testWidgets('without mouse and keyboard rights nothing pretends to work', (tester) async {
      final log = <String>[];
      await pumpPhone(tester,
          session(log: log, info: const SenseMobileSessionInfo(name: 'Media server A', canInput: false)));
      expect(find.byKey(const Key('sense-m-left')), findsNothing);
      expect(find.text(SenseMobileStrings.viewOnly), findsOneWidget);
      await tester.tap(find.byKey(const Key('sense-m-action-keyboard')), warnIfMissed: false);
      expect(log, isEmpty);
    });
  });

  testWidgets('screens: ghost mode holds the screen', (tester) async {
    final picked = <int>[];
    Widget sheet(bool locked) => SenseMobileScreensSheet(
        displays: kDisplays, names: const ['', '', ''], current: 0, locked: locked, onPick: picked.add, onClose: () {});
    await pumpPhone(tester, sheet(true));
    await tester.tap(find.byKey(const Key('sense-m-screen-1')), warnIfMissed: false);
    expect(picked, isEmpty);
    await pumpPhone(tester, sheet(false));
    await tester.tap(find.byKey(const Key('sense-m-screen-1')));
    expect(picked, [1]);
  });

  testWidgets('chat sends what was typed once', (tester) async {
    final sent = <String>[];
    final chat = exampleChat(sent: sent);
    addTearDown(chat.dispose);
    await pumpPhone(tester, SenseMobileChatSheet(name: 'Media server A', chat: chat, onClose: () {}), keyboard: 291);
    await tester.enterText(find.byType(TextField), 'Merhaba');
    await tester.pump();
    await tester.tap(find.byKey(const Key('sense-m-chat-send')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('sense-m-chat-send')), warnIfMissed: false);
    expect(sent, ['Merhaba']);
    expect(find.text('Merhaba'), findsOneWidget);
  });

  testWidgets('locking the remote computer asks in place', (tester) async {
    var locked = 0;
    await pumpPhone(
        tester,
        SenseMobileMoreSheet(
          name: 'Media server A',
          ghostOn: false,
          ghostNote: null,
          onGhost: null,
          direct: false,
          onDirect: null,
          onCtrlAltDel: null,
          onLock: () => locked++,
          path: '—',
          latency: '—',
          rate: '—',
          onClose: () {},
        ));
    await tester.tap(find.byKey(const Key('sense-m-lock')));
    await tester.pump();
    expect(locked, 0);
    await tester.tap(find.byKey(const Key('sense-m-lock-go')));
    expect(locked, 1);
  });

  testWidgets('the password goes to the connection, is not remembered and leaves the field', (tester) async {
    final host = FakeConnectHost();
    final c = SenseConnectController(host: host, autoStart: false);
    addTearDown(c.dispose);
    c.onMessage('input-password', '', '', false);
    await pumpPhone(tester, AnimatedBuilder(animation: c, builder: (_, __) => SenseMobileConnectCover(controller: c)));
    expect(find.textContaining('hatırla'), findsNothing);
    await tester.enterText(find.byType(TextField), 'örnek-parola');
    await tester.tap(find.byKey(const Key('sense-m-c-connect')));
    await tester.pump();
    expect(host.calls, ['login:12:false']);
    expect(find.text(SenseMobileStrings.giveUp), findsOneWidget); // "Bağlanılıyor"
    c.onMessage('re-input-password', '', '', false);
    await tester.pump();
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, isEmpty);
    await tester.pumpWidget(const SizedBox());
  });

  group('iOS keyboard text', () {
    ({String value, int backspaces, String text})? change(String before, String after, [TextRange composing = TextRange.empty]) =>
        iosSoftKeyboardChange(
            oldValue: before, now: TextEditingValue(text: after, composing: composing), newValue: after);

    test('letters, a word, backspace', () {
      expect(change('111', '111a')?.text, 'a');
      expect(change('111a', '111abc')?.text, 'bc');
      expect(change('111ab', '111a')?.backspaces, 1);
      expect(change('111', '11')?.backspaces, 1);
    });

    test('a corrected word is replaced from the first difference', () {
      final c = change('111kitpa', '111kitap')!;
      expect((c.backspaces, c.text), (2, 'ap'));
    });

    test('an emoji is one backspace', () {
      for (final e in ['\u{1F600}', '\u{1F44D}\u{1F3FD}', '\u{1F468}\u200D\u{1F469}\u200D\u{1F467}']) {
        final c = change('111a$e', '111a')!;
        expect((c.backspaces, c.text), (1, ''));
        expect(change('111a', '111a$e')?.text, e);
      }
      // Two emoji that share their first code unit.
      final c = change('111\u{1F600}', '111\u{1F601}')!;
      expect((c.backspaces, c.text), (1, '\u{1F601}'));
    });

    test('nothing is sent while a word is composed', () {
      expect(change('111', '111n', const TextRange(start: 0, end: 4)), isNull);
    });
  });

  test('no one else approves the phone (#48)', () {
    final strings = File('lib/sense/strings/mobile.dart').readAsStringSync();
    expect(strings.toLowerCase(), isNot(contains('yönetici')));
    expect(strings, isNot(contains('Onay bekleniyor')));
  });

  test('the phone never names the upstream product', () {
    for (final f in [
      File('lib/sense/strings/mobile.dart'),
      ...Directory('lib/sense/mobile').listSync(recursive: true).whereType<File>(),
    ]) {
      for (final line in f.readAsLinesSync()) {
        final code = line.contains('//') ? line.substring(0, line.indexOf('//')) : line;
        expect(code.contains('RustDesk'), isFalse, reason: '${f.path}: $line');
      }
    }
  });
}
