// Sense Remote: golden images of the iPhone screens (#198), on an iPhone SE, an iPhone 15 and on
// its side. Compared by eye with the prototype's IPHONE block.
@Tags(['golden'])
library;

import 'package:flutter/material.dart';
import 'package:flutter_hbb/sense/mobile/login_view.dart';
import 'package:flutter_hbb/sense/mobile/mobile_sheet.dart';
import 'package:flutter_hbb/sense/mobile/session/key_bar.dart';
import 'package:flutter_hbb/sense/mobile/session/session_covers.dart';
import 'package:flutter_hbb/sense/mobile/session/session_sheets.dart';
import 'package:flutter_hbb/sense/mobile/session/session_view.dart';
import 'package:flutter_hbb/sense/mobile/computers_view.dart' show SenseMobileListState;
import 'package:flutter_hbb/sense/screens/session/layers/connect_cards.dart';
import 'package:flutter_test/flutter_test.dart';

import '../connect_cards/support.dart' show FakeConnectHost;
import '../controller_list/support.dart' show FakeLogin;
import '../session_bar/fake_backend.dart' show FakeBackend;
import 'support.dart';

void shot(
  String name,
  Widget Function() build, {
  List<(String, Phone)> on = const [('15', Phone.p15)],
  double keyboard = 0,
  Future<void> Function(WidgetTester tester)? act,
}) {
  for (final (suffix, phone) in on) {
    final file = '${name}_$suffix';
    testWidgets(file, (tester) async {
      await pumpPhone(tester, build(), phone: phone, keyboard: keyboard);
      if (act != null) await act(tester);
      await expectLater(find.byType(Scaffold), matchesGoldenFile(goldenFile(file)));
      await tester.pumpWidget(const SizedBox()); // timers of the page end
    }, skip: goldenSkip(file));
  }
}

const _upright = [('se', Phone.se), ('15', Phone.p15)];
const _side = [('side', Phone.side)];
const _all = [('se', Phone.se), ('15', Phone.p15), ('side', Phone.side)];

Widget sheet(Widget s, {bool bar = true}) => SenseMobileSheetHost(page: session(barOpen: bar), sheet: s, onClose: () {});

Widget screens({bool locked = false}) => sheet(SenseMobileScreensSheet(
      displays: kDisplays,
      names: const ['Ofis', 'Ana salon', ''],
      current: 1,
      locked: locked,
      onPick: (_) {},
      onClose: () {},
    ));

Widget info() => sheet(SenseMobileInfoSheet(
    name: 'Media server A', weak: false, direct: true, ms: 21, fps: 58, onClose: () {}));

Widget cover(Widget c) => Stack(fit: StackFit.expand, children: [session(), c]);

Widget connect(String type) {
  final c = SenseConnectController(host: FakeConnectHost()..trustAvailable = false, autoStart: false);
  addTearDown(c.dispose);
  c.onMessage(type, '', '', false);
  return cover(AnimatedBuilder(
      animation: c, builder: (_, __) => SenseMobileConnectCover(controller: c, name: 'Media server A')));
}

void main() {
  late FakeBackend backend;
  setUp(() async => backend = await exampleBackend(favorites: ['win.taskmgr', 'win.ipinfo', 'win.netadapt']));

  shot('login', () => SenseMobileLogin(backend: FakeLogin()), on: _all);
  shot('login_code', () => SenseMobileLogin(backend: FakeLogin()), on: _all, act: (tester) async {
    await tester.tap(find.byKey(const Key('sense-m-login')));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
  });

  shot('list', () => tabs(computers()), on: const [..._all, ('se_side', Phone.seSide)]);
  shot('list_error', () => tabs(computers(stale: true)));
  shot('list_empty', () => tabs(computers(projects: const [])));
  shot('list_unreachable', () => tabs(computers(projects: const [], state: SenseMobileListState.error)));

  shot('pc_attention', () => detail('482913207'), on: _all);
  shot('pc_healthy', () => detail('482913209'));
  shot('pc_busy', () => detail('482913210'));
  shot('pc_off', () => detail('482913211'));

  shot('session', () => session(), on: _all);
  shot('session_direct',
      () => session(info: const SenseMobileSessionInfo(name: 'Media server A', stats: '58 fps · 21 ms', direct: true)));
  shot('session_mark', () => session(barOpen: false), on: const [('side', Phone.side)]);
  shot('session_small', () => session(), on: const [('side', Phone.seSide)]);
  shot('keyboard', () => session(keysOpen: true, mods: const {SenseMobileMod.ctrl}), on: _upright, keyboard: 291);
  shot('keyboard', () => session(keysOpen: true), on: const [('side', Phone.side)], keyboard: 200);

  shot('screens', screens, on: const [('15', Phone.p15), ('side', Phone.side)]);
  shot('screens_locked', () => screens(locked: true));
  chatSheet() {
    final chat = exampleChat()
      ..send('Projeksiyon şu an açık mı?')
      ..receiveText('Açık, görüntü geldi.');
    addTearDown(chat.dispose);
    return sheet(SenseMobileChatSheet(name: 'Media server A', chat: chat, onClose: () {}));
  }

  shot('chat', chatSheet);
  shot('chat', chatSheet, on: _side, keyboard: 200);
  shot('view', () => sheet(viewSheet(backend)), on: const [('15', Phone.p15), ('side', Phone.side)]);
  shot('actions', () => sheet(actionsSheet(backend)), on: _all);
  shot('info', info, on: const [('15', Phone.p15), ('side', Phone.side)]);

  shot('lost', () => cover(SenseMobileLostCover(afterBackground: true, onGiveUp: () {})), on: _all);
  shot(
      'ended',
      () => cover(SenseMobileEndedCover(
            reason: 'Sahadaki kişi bağlantıyı bitirdi',
            connecting: false,
            failed: false,
            busy: false,
            backHomeIn: 20,
            onReconnect: () {},
            onList: () {},
          )),
      on: const [('15', Phone.p15), ('side', Phone.side)]);
  shot('connect_password', () => connect('input-password'));
  shot('connect_password', () => connect('input-password'), on: _side, keyboard: 200);
  shot('connect_accept', () => connect('wait-remote-accept-nook'));

  shot('settings', () => tabs(settings(), selected: 1), on: _all);
}
