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
import 'package:flutter_hbb/sense/mobile/session/session_lists.dart';
import 'package:flutter_hbb/sense/mobile/session/session_sheets.dart';
import 'package:flutter_hbb/sense/mobile/session/session_view.dart';
import 'package:flutter_hbb/sense/screens/session/data/grants.dart';
import 'package:flutter_hbb/sense/screens/session/layers/connect_cards.dart';
import 'package:flutter_hbb/sense/screens/session/lists/favorites/catalog.dart' show SenseFavKeys;
import 'package:flutter_hbb/sense/screens/session/lists/list_specs.dart';
import 'package:flutter_hbb/sense/screens/session/lists/rules.dart' show SenseRd;
import 'package:flutter_hbb/sense/screens/shared/chat/chat_controller.dart' show SenseChatController;
import 'package:flutter_hbb/sense/screens/shared/chat/chat_entry.dart';
import 'package:flutter_hbb/sense/sense.dart';
import 'package:flutter_hbb/sense/strings/controller.dart';
import 'package:flutter_hbb/sense/strings/favorites.dart';
import 'package:flutter_hbb/sense/strings/mobile.dart';
import 'package:flutter_hbb/sense/strings/note.dart';
import 'package:flutter_hbb/sense/strings/session.dart';
import 'package:flutter_test/flutter_test.dart';

import '../connect_cards/support.dart' show FakeConnectHost;
import '../controller_list/support.dart' show FakeLogin;
import '../favorites/support.dart' show FakeFavIo, kResIp;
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

    testWidgets('over the relay: only where a connection can be opened', (tester) async {
      final relay = find.byKey(const Key('sense-m-connect-relay'));
      final log = <String>[];
      for (final phone in const [Phone.p15, Phone.side]) {
        await pumpPhone(tester, detail('482913209', log: log), phone: phone);
        await tester.ensureVisible(relay);
        await tester.pump();
        await tester.tap(relay);
        for (final (id, right) in const [('482913209', false), ('482913210', true), ('482913211', true)]) {
          await pumpPhone(tester, detail(id, canConnect: right), phone: phone);
          expect(relay, findsNothing, reason: '$id $right');
        }
      }
      expect(log, ['relay', 'relay']);
    });

    for (final phone in const [Phone.side, Phone.seSide]) {
      testWidgets('${phone.size}: what connects is in sight without scrolling', (tester) async {
        final log = <String>[];
        await pumpPhone(tester, detail('482913207', log: log), phone: phone);
        expectTouchable(tester);
        await tester.tap(find.byKey(const Key('sense-m-connect')));
        await tester.tap(find.byKey(const Key('sense-m-connect-relay')));
        expect(log, ['connect', 'relay']);
        await pumpPhone(tester, detail('482913207', canConnect: false), phone: phone);
        final why = tester.getRect(find.text(SenseMobileStrings.noRight));
        final button = tester.getRect(find.byKey(const Key('sense-m-connect')));
        expect(button.bottom, lessThanOrEqualTo(phone.size.height));
        expect(button.top - why.bottom, inInclusiveRange(0, 12));
      });
    }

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
        for (final k in ['left', 'right', 'action-screens', 'action-view', 'action-keyboard', 'action-actions',
            'action-chat', 'info', 'end']) {
          await tester.tap(find.byKey(Key('sense-m-$k')));
        }
        expect(log, ['left', 'right', 'sheet:screens', 'sheet:view', 'keyboard:true', 'sheet:actions', 'sheet:chat',
            'sheet:info', 'end']);
      });
    }

    testWidgets('on its side: the bar hides behind the Sense mark', (tester) async {
      final log = <String>[];
      await pumpPhone(tester, session(log: log), phone: Phone.seSide);
      expectTouchable(tester);
      expect(find.byKey(const Key('sense-m-pad')), findsNothing);
      // "Bitir" is last and apart from its neighbour.
      final hide = tester.getRect(find.byKey(const Key('sense-m-action-hide')));
      expect(tester.getRect(find.byKey(const Key('sense-m-end'))).left, greaterThanOrEqualTo(hide.right + 12));
      await tester.tap(find.byKey(const Key('sense-m-action-hide')));
      await pumpPhone(tester, session(log: log, barOpen: false), phone: Phone.seSide);
      expect(find.byKey(const Key('sense-m-bar')), findsNothing);
      await tester.tap(find.byKey(const Key('sense-m-mark')));
      expect(log, ['bar:false', 'bar:true']);
    });

    for (final phone in const [Phone.se, Phone.seSide]) {
      testWidgets('${phone.size}: the counter does not cover the word', (tester) async {
        await pumpPhone(tester, session(), phone: phone);
        final chat = find.byKey(const Key('sense-m-action-chat'));
        Rect of(String text) => tester.getRect(find.descendant(of: chat, matching: find.text(text)));
        expect(of('1').overlaps(of(SenseMobileStrings.chat)), isFalse);
      });
    }

    testWidgets('on its side: only the pill itself takes the touch', (tester) async {
      final log = <String>[];
      await pumpPhone(tester, session(log: log), phone: Phone.side);
      final pill = tester.getRect(find.byKey(const Key('sense-m-info')));
      await tester.tapAt(pill.centerLeft - const Offset(4, 0));
      await tester.tapAt(pill.centerRight + const Offset(4, 0));
      expect(log, isEmpty);
      await tester.tapAt(pill.center);
      expect(log, ['sheet:info']);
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
      await pumpPhone(tester,
          session(info: const SenseMobileSessionInfo(name: 'Media server A', canInput: false, viewOnly: true)));
      expect(find.text(SenseMobileStrings.viewOnlyChosen), findsOneWidget);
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

  group('chat on screen', () {
    SenseChatController longChat() {
      final chat = exampleChat();
      addTearDown(chat.dispose);
      for (var i = 0; i < 20; i++) {
        chat.receiveText('Mesaj $i');
      }
      return chat;
    }

    ScrollPosition at(WidgetTester tester) => tester
        .state<ScrollableState>(
            find.descendant(of: find.byType(SingleChildScrollView), matching: find.byType(Scrollable)).first)
        .position;

    testWidgets('stays at the last message', (tester) async {
      final chat = longChat();
      final sheet = SenseMobileChatSheet(name: 'Media server A', chat: chat, onClose: () {});
      await pumpPhone(tester, sheet);
      await tester.pump();
      expect(at(tester).extentAfter, 0);
      for (final (phone, keyboard) in const [(Phone.p15, 291.0), (Phone.side, 200.0), (Phone.side, 0.0)]) {
        await pumpPhone(tester, sheet, phone: phone, keyboard: keyboard);
        await tester.pump();
        expect(at(tester).extentAfter, 0, reason: '${phone.size} $keyboard');
      }
      chat.receiveText('Yeni mesaj');
      await tester.pump();
      await tester.pump();
      expect(at(tester).extentAfter, 0);
    });

    testWidgets('does not pull down a person who reads further up', (tester) async {
      final chat = longChat();
      await pumpPhone(tester, SenseMobileChatSheet(name: 'Media server A', chat: chat, onClose: () {}));
      await tester.pump();
      await tester.drag(find.byType(SingleChildScrollView), const Offset(0, 300));
      await tester.pumpAndSettle();
      final read = at(tester).pixels;
      expect(at(tester).extentAfter, greaterThan(100));
      chat.receiveText('Yeni mesaj');
      await tester.pump();
      await tester.pump();
      expect(at(tester).pixels, read);
      await tester.enterText(find.byType(TextField), 'Tamam'); // the own message is always shown
      await tester.pump();
      await tester.tap(find.byKey(const Key('sense-m-chat-send')));
      await tester.pump();
      await tester.pump();
      expect(at(tester).extentAfter, 0);
    });

    testWidgets('a file from the site is shown and says that it cannot be opened', (tester) async {
      final chat = exampleChat();
      addTearDown(chat.dispose);
      SenseFileJob job(String id, String name, SenseFileState state) => SenseFileJob(
          id: id,
          name: name,
          kind: SenseFileKind.doc,
          dir: SenseFileDir.incoming,
          done: 500000,
          total: 1000000,
          state: state);
      chat.applyJobs([
        job('1', 'plan.pdf', SenseFileState.ok),
        job('2', 'liste.pdf', SenseFileState.err),
        job('3', 'video.mp4', SenseFileState.run),
      ]);
      expect(chat.unread, 3);
      await pumpPhone(tester, SenseMobileChatSheet(name: 'Media server A', chat: chat, onClose: () {}));
      expect(find.text('plan.pdf'), findsOneWidget);
      expect(find.text(SenseMobileStrings.fileArrived), findsOneWidget);
      expect(find.text(SenseMobileStrings.fileFailed), findsOneWidget);
      expect(find.textContaining('%50'), findsOneWidget);
    });
  });

  group('view and actions', () {
    Finder row(String id) => find.byKey(Key('sense-m-$id'));

    Future<void> tap(WidgetTester tester, String id) async {
      await tester.ensureVisible(row(id));
      await tester.pump();
      await tester.tap(row(id));
      await tester.pump();
    }

    test('the phone rows are entries of the desktop lists', () async {
      final b = await exampleBackend();
      final ids = [
        for (final spec in [senseDisplayList(b), senseKeyboardList(b), senseActionsList(b)])
          for (final e in spec.allEntries) e.id,
      ];
      for (final id in [
        ...kSenseMobileViewRows,
        ...kSenseMobileActionRows,
        'display.quality',
        'keyboard.viewOnly',
        'actions.restart',
      ]) {
        expect(ids, contains(id));
      }
    });

    for (final phone in const [Phone.se, Phone.side, Phone.seSide]) {
      testWidgets('${phone.size}: every control can be touched', (tester) async {
        final b = await exampleBackend(favorites: ['win.taskmgr', 'win.ipinfo']);
        await pumpPhone(tester, viewSheet(b), phone: phone);
        expectTouchable(tester);
        await pumpPhone(tester, actionsSheet(b), phone: phone);
        expectTouchable(tester);
      });
    }

    testWidgets('view: quality, refresh, sound, view only', (tester) async {
      final log = <String>[];
      final b = await exampleBackend();
      await pumpPhone(tester, viewSheet(b, log: log));
      await tap(tester, 'choice-low');
      expect(b.imageQuality, SenseRd.qualityLow);
      await tap(tester, 'display.mute');
      expect(b.muted, isTrue);
      await tap(tester, 'direct');
      await tap(tester, 'keyboard.viewOnly');
      expect(b.viewOnly, isTrue);
      expect(log, [
        'Kalite · Hızlı',
        '${SenseSessionStrings.mute} · açık',
        'direct:true',
        '${SenseSessionStrings.viewOnly} · açık',
      ]);
      log.clear();
      await tap(tester, 'display.refresh');
      expect(b.calls, contains('refreshVideo'));
      expect(log, [SenseSessionStrings.refresh, 'close']);
    });

    testWidgets('only the phone\'s rows, in its order', (tester) async {
      final b = await exampleBackend();
      await pumpPhone(tester, actionsSheet(b));
      expect(find.text(SenseSessionStrings.screenshot), findsNothing);
      expect(find.text(SenseSessionStrings.terminal), findsNothing);
      expect(find.text(SenseSessionStrings.elevation), findsNothing);
      final tops = [
        for (final id in ['ghost', ...kSenseMobileActionRows, 'actions.restart']) tester.getTopLeft(row(id)).dy,
      ];
      expect(tops, [...tops]..sort());
    });

    testWidgets('without the right a row says so and does nothing', (tester) async {
      final b = await exampleBackend();
      b.grants = const SenseSessionGrants(SenseGrantsState.ok, {SenseGrant.connect});
      b.favoritesModel!.setInputAllowed(false);
      await pumpPhone(tester, actionsSheet(b));
      expect(find.text(SenseSessionStrings.noRights), findsWidgets);
      for (final id in ['actions.ctrlAltDel', 'actions.lock', 'actions.blockInput', 'actions.restart']) {
        await tester.ensureVisible(row(id));
        await tester.pump();
        await tester.tap(row(id), warnIfMissed: false);
        await tester.pump();
      }
      expect(b.calls, isEmpty);
      expect(b.inputLocked, isFalse);
      expect(find.text(SenseMobileStrings.giveUp), findsNothing);
    });

    testWidgets('locking and restarting ask in place', (tester) async {
      final log = <String>[];
      final b = await exampleBackend();
      await pumpPhone(tester, actionsSheet(b, log: log));
      for (final (id, question, call) in const [
        ('actions.lock', SenseSessionStrings.lockConfirm, 'lockScreen'),
        ('actions.restart', SenseSessionStrings.restartConfirm, 'restart'),
      ]) {
        await tap(tester, id);
        expect(find.text(question), findsOneWidget);
        expect(b.calls, isNot(contains(call)));
        await tester.ensureVisible(find.text(SenseMobileStrings.giveUp));
        await tester.pump();
        await tester.tap(find.text(SenseMobileStrings.giveUp));
        await tester.pump();
        expect(find.text(question), findsNothing);
        await tap(tester, id);
        await tap(tester, '$id-go');
        expect(b.calls, contains(call));
      }
      expect(log, [SenseSessionStrings.lockScreen, 'close', SenseSessionStrings.toastRestart, 'close']);
    });

    testWidgets('a sheet that goes on below shows its mark', (tester) async {
      await pumpPhone(tester, actionsSheet(await exampleBackend(favorites: ['win.taskmgr', 'win.ipinfo', 'win.netadapt'])),
          phone: Phone.se);
      await tester.pump();
      final bar = tester.state<RawScrollbarState>(find.byType(RawScrollbar));
      expect(bar.widget.controller!.position.maxScrollExtent, greaterThan(0));
      expect(bar.scrollbarPainter.fadeoutOpacityAnimation.value, 1);
    });

    testWidgets('typing an empty clipboard says so', (tester) async {
      final log = <String>[];
      final b = await exampleBackend()
        ..clipboardHasText = false;
      await pumpPhone(tester, actionsSheet(b, log: log));
      await tap(tester, 'actions.typeClipboard');
      expect(log, contains(SenseSessionStrings.clipboardEmpty));
      expect(log, isNot(contains(SenseSessionStrings.typed)));
    });

    testWidgets('a clipboard that cannot be read says so', (tester) async {
      final log = <String>[];
      final b = await exampleBackend()
        ..clipboardFails = true;
      await pumpPhone(tester, actionsSheet(b, log: log));
      await tap(tester, 'actions.typeClipboard');
      expect(log, contains(SenseMobileStrings.actionFailed));
    });

    testWidgets('locking the mouse and keyboard there does not claim it worked', (tester) async {
      final log = <String>[];
      final b = await exampleBackend();
      await pumpPhone(tester, actionsSheet(b, log: log));
      await tap(tester, 'actions.blockInput');
      expect(log, isEmpty);
    });

    for (final (phone, keyboard) in const [(Phone.se, 260.0), (Phone.side, 200.0)]) {
      testWidgets('${phone.size}: a note is written over the keyboard', (tester) async {
        final log = <String>[];
        final b = await exampleBackend();
        final sheet = actionsSheet(b, log: log);
        await pumpPhone(tester, sheet, phone: phone);
        await tap(tester, 'actions.note');
        await tester.pump();
        expect(tester.widget<EditableText>(find.byType(EditableText)).focusNode.hasFocus, isTrue);
        await pumpPhone(tester, sheet, phone: phone, keyboard: keyboard);
        expect(tester.getRect(row('note-save')).bottom, lessThanOrEqualTo(phone.size.height - keyboard));
        await tester.tap(row('note-save'));
        expect(log, [SenseNoteStrings.emptyToast]);
        log.clear();
        await tester.enterText(find.byType(TextField), 'Sürücü güncellendi');
        await tester.tap(row('note-save'));
        expect(log, ['note:Sürücü güncellendi', SenseNoteStrings.savedToast, 'close']);
        expect(b.calls, isNot(contains('note')), reason: 'not the desktop popup');
      });
    }

    testWidgets('favorites: the person\'s own, without what the phone cannot show', (tester) async {
      final io = FakeFavIo()..host['win.ipinfo'] = (_) => (ok: true, err: null, res: kResIp);
      final b = await exampleBackend(
          favorites: ['win.minall', 'win.ping', 'win.killhung', 'win.cad', 'win.lock', 'win.logoff', 'win.ipinfo'], io: io);
      await pumpPhone(tester, actionsSheet(b));
      expect([for (final f in senseMobileFavorites(b.favorites)) f.id], ['win.minall', 'win.logoff', 'win.ipinfo']);
      await tap(tester, 'fav-win.logoff'); // asks first, with the text of the catalogue
      expect(row('fav-win.logoff-go'), findsOneWidget);
      expect(io.sent, isEmpty);
      await tap(tester, 'fav-win.ipinfo');
      await tester.pump(const Duration(milliseconds: 10));
      await tester.pump();
      expect(find.text('192.168.10.42'), findsOneWidget);
      await tap(tester, 'fav-win.minall');
      expect(io.keys, [SenseFavKeys.winD]);
      b.favorites!.setInputAllowed(false);
      await tester.pump();
      expect(find.text(SenseFavoritesStrings.title), findsNothing);
    });
  });

  testWidgets('connection sheet', (tester) async {
    SenseMobileInfoSheet sheet({bool weak = false, bool? direct, int? ms, int? fps}) => SenseMobileInfoSheet(
        name: 'Media server A', weak: weak, direct: direct, ms: ms, fps: fps, onClose: () {});
    await pumpPhone(tester, sheet(direct: true, ms: 21, fps: 58));
    expect(find.text(SenseMobileStrings.linkGood), findsOneWidget);
    expect(find.text('Doğrudan yol, 21 ms'), findsOneWidget);
    expect(find.text('58 fps'), findsOneWidget);
    await pumpPhone(tester, sheet(weak: true, direct: false, ms: 420, fps: 6));
    expect(find.text(SenseMobileStrings.weak), findsOneWidget);
    await pumpPhone(tester, sheet());
    expect(find.text(SenseMobileStrings.statsNone), findsOneWidget);
    expect(find.text(SenseMobileStrings.unknown), findsNWidgets(3));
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
