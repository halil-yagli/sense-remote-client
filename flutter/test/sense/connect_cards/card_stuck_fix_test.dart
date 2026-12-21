// Sense Remote (Sürüm 13, #177): the connecting card does not stay up over a working session.
// Covers what remount_stuck_test.dart (the proving test of the s13-tarama-A review) does not:
// the camera window, the session layers' hub entry, the safety path without the tick, the
// "Yeniden dene" lock, the "x", the card_hide record, an old session under the same id (B4,
// B-1) and the session layers bound to the live FFI (B5, B-6).
import 'package:flutter/material.dart';
import 'package:flutter_hbb/sense/diag_log.dart';
import 'package:flutter_hbb/sense/sense.dart';
import 'package:flutter_hbb/sense/screens/session/layers/connect_cards.dart';
import 'package:flutter_hbb/sense/screens/session/layers/data/owner_registry.dart';
import 'package:flutter_hbb/sense/screens/session/layers/data/session_hub.dart';
import 'package:flutter_hbb/sense/screens/session/layers/layer_controller.dart';
import 'package:flutter_hbb/sense/screens/session/layers/session_layers.dart';
import 'package:flutter_hbb/sense/screens/session/layers/session_layers_ffi.dart';
import 'package:flutter_hbb/sense/screens/session/popups/note/note_state.dart';
import 'package:flutter_test/flutter_test.dart';

import '../session_layers/support.dart' show FakeClock, FakeHost;
import 'support.dart';

Widget _app(Widget body) => MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: senseTheme(),
      builder: (context, w) => MediaQuery(
        data: MediaQuery.of(context).copyWith(disableAnimations: true),
        child: w!,
      ),
      home: Scaffold(body: body),
    );

/// The camera window body (view_camera_page.dart): [picture, inner stack, cards]; the first
/// picture puts it into BlockableOverlay.
Widget _camera(String id, FakeConnectHost host, {required bool wrapped, bool flowing = false}) {
  final cards = SenseConnectCards.attach(id, kind: SenseConnectKind.camera, host: host, flowing: flowing);
  final body = Stack(children: [
    const Positioned.fill(child: SizedBox.expand()),
    const Positioned.fill(child: SizedBox.expand()),
    Positioned.fill(key: const ValueKey('sense-connect-cards'), child: cards),
  ]);
  return _app(wrapped ? Padding(padding: EdgeInsets.zero, child: body) : body);
}

Future<void> _seconds(WidgetTester tester, int n) async {
  for (var i = 0; i < n; i++) {
    await tester.pump(const Duration(seconds: 1));
  }
}

const _connecting = ValueKey('sense-connect-connecting');

void main() {
  late List<(String, String, Map<String, Object?>)> events;

  setUp(() {
    events = [];
    senseDiagEventTestSink = (c, k, f) => events.add((c, k, f));
  });
  tearDown(() => senseDiagEventTestSink = null);

  List<String> kinds() => events.map((e) => e.$2).toList();

  group('owner registry', () {
    test('the last holder of the same owner frees the id; another owner never does', () {
      final r = SenseOwnerRegistry<Object>();
      final a = Object();
      final b = Object();
      expect(r.hold('x', a), isTrue);
      expect(r.hold('x', a), isFalse, reason: 'the new widget before the old dispose');
      expect(r.release('x', a), isFalse);
      expect(r['x'], same(a));
      expect(r.release('x', a), isTrue);
      expect(r['x'], isNull);
      r.hold('x', a);
      r.hold('x', b);
      expect(r.release('x', a), isFalse, reason: 'an old owner leaves the new one alone');
      expect(r['x'], same(b));
      expect(r.drop('x', only: a), isNull);
      expect(r.drop('x', only: b), same(b));
    });
  });

  group('camera window (B2)', () {
    testWidgets('remounted by the first picture, the card still goes when the session is up', (tester) async {
      const id = 's13-cam';
      addTearDown(() => SenseConnectCards.remove(id));
      final host = FakeConnectHost();
      await tester.pumpWidget(_camera(id, host, wrapped: false));
      await tester.pump();
      expect(find.byKey(_connecting), findsOneWidget);
      host
        ..step = 2
        ..connected = true;
      await tester.pumpWidget(_camera(id, host, wrapped: true));
      final c = SenseConnectCards.find(id)!;
      expect(c.holders, 1);
      expect(c.ticking, isTrue, reason: 'the old dispose must not stop the new widget\'s tick');
      expect(SenseSessionHub.hasConnect(id), isTrue);
      await _seconds(tester, 2);
      expect(find.byKey(_connecting), findsNothing);
      final hide = events.where((e) => e.$2 == 'card_hide').single.$3;
      expect(hide['kind'], 'connecting');
      expect(hide['why'], 'connected');
      expect(hide['win'], 'camera');
      expect(hide['ms'], isA<int>());
      await tester.pumpWidget(const SizedBox());
      expect(c.ticking, isFalse, reason: 'the tick stops with the last layer widget');
      expect(SenseSessionHub.hasConnect(id), isFalse);
    });
  });

  group('session layers hub entry (B3)', () {
    testWidgets('remounted SenseSessionLayers keeps its hub entry ("Kesildi" stays Sense)', (tester) async {
      final clock = FakeClock();
      final c = SenseLayerController(
          host: FakeHost(clock)..healthy(), clock: () => clock.mono, wall: () => clock.wall, autoStart: false);
      addTearDown(c.dispose);
      Widget window({required bool wrapped}) {
        final layer = SenseSessionLayers(id: 's13-layers', controller: c, listenToInput: false);
        return _app(Stack(children: [
          const Positioned.fill(child: SizedBox.expand()),
          Positioned.fill(child: wrapped ? Padding(padding: EdgeInsets.zero, child: layer) : layer),
        ]));
      }

      await tester.pumpWidget(window(wrapped: false));
      await tester.pumpWidget(window(wrapped: true));
      expect(SenseSessionHub.hasLayers('s13-layers'), isTrue,
          reason: 'the old dispose must not drop the new widget\'s entry');
      expect(SenseLayerController.find('s13-layers'), same(c));
      await tester.pumpWidget(const SizedBox());
      expect(SenseSessionHub.hasLayers('s13-layers'), isFalse);
      expect(SenseLayerController.find('s13-layers'), isNull);
    });
  });

  group('safety (B7)', () {
    testWidgets('picture flows but the tick never asked: the card goes in 2 s and card_stuck is written',
        (tester) async {
      // A host that never says "connected" stands for a tick that does not see the session.
      final host = FakeConnectHost();
      final c = SenseConnectController(host: host, autoStart: false)..showConnecting();
      addTearDown(c.dispose);
      await pumpCard(tester, SenseConnectLayer(id: 's13-safe', controller: c, flowing: true));
      expect(find.byKey(_connecting), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 1900));
      expect(find.byKey(_connecting), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.byKey(_connecting), findsNothing);
      expect(kinds(), containsAllInOrder(['card', 'card_stuck', 'card_hide']));
      final stuck = events.firstWhere((e) => e.$2 == 'card_stuck').$3;
      expect(stuck['kind'], 'connecting');
      expect(stuck['ctl'], c.serial);
      expect(events.firstWhere((e) => e.$2 == 'card_hide').$3['why'], 'stuck');
      expect(host.calls, isEmpty, reason: 'the connection is left as it is');
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('no picture yet: the card stays', (tester) async {
      final c = SenseConnectController(host: FakeConnectHost(), autoStart: false)..showConnecting();
      addTearDown(c.dispose);
      await pumpCard(tester, SenseConnectLayer(id: 's13-safe2', controller: c));
      await _seconds(tester, 4);
      expect(find.byKey(_connecting), findsOneWidget);
      expect(kinds(), isNot(contains('card_stuck')));
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('S21: connecting again over the old picture: the card stays until the new one flows',
        (tester) async {
      final host = FakeConnectHost()..connected = true;
      final c = SenseConnectController(host: host, kind: SenseConnectKind.camera, autoStart: false);
      addTearDown(c.dispose);
      Widget page(bool flowing) => _app(SenseConnectLayer(id: 'safe4', controller: c, flowing: flowing));
      await tester.pumpWidget(page(true));
      expect(c.card, isNull);
      host.connected = false;
      c.showConnecting();
      await _seconds(tester, 5);
      expect(c.card, SenseConnectCard.connecting, reason: 'the frozen picture is not the new session');
      await tester.pumpWidget(page(false)); // the new session's peer info
      await tester.pumpWidget(page(true)); // its first picture
      await _seconds(tester, 3);
      expect(c.card, isNull, reason: 'the safety works again');
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a password card is not a stuck card', (tester) async {
      final c = SenseConnectController(host: FakeConnectHost(), autoStart: false)
        ..onMessage('input-password', 'Password Required', '', false);
      addTearDown(c.dispose);
      await pumpCard(tester, SenseConnectLayer(id: 's13-safe3', controller: c, flowing: true));
      await _seconds(tester, 3);
      expect(c.card, SenseConnectCard.password);
      await tester.pumpWidget(const SizedBox());
    });
  });

  group('"Yeniden dene" lock (B6)', () {
    testWidgets('two quick presses make one try; it unlocks after the lock', (tester) async {
      final host = FakeConnectHost();
      final c = SenseConnectController(host: host, autoStart: false)
        ..onMessage('error', 'Connection Error', 'Remote desktop is offline', false);
      addTearDown(c.dispose);
      await pumpCard(tester, SenseConnectCardView(controller: c));
      await tester.tap(find.byKey(const Key('sense-connect-retry')));
      // The try fails at once (device: 12–28 ms) and the card is back before the second press.
      c.onMessage('error', 'Connection Error', 'Remote desktop is offline', false);
      await tester.pump(const Duration(milliseconds: 100));
      expect(c.retrying, isTrue);
      await tester.tap(find.byKey(const Key('sense-connect-retry')), warnIfMissed: false);
      c.retryNow();
      expect(host.calls, ['retry']);
      c
        ..tick()
        ..tick();
      expect(c.retrying, isFalse);
      c.retryNow();
      expect(host.calls, ['retry', 'retry']);
    });

    test('the automatic retry is not held back', () {
      final host = FakeConnectHost();
      final c = SenseConnectController(host: host, autoStart: false);
      addTearDown(c.dispose);
      c.retryNow();
      c.onMessage('error', 'Connection Error', 'Timeout', true);
      c.tick();
      expect(host.calls, ['retry', 'retry']);
    });
  });

  group('"x" (#177; Sürüm 13 #180: every card, into the logo)', () {
    testWidgets('flies the card into the logo, the connection stays, Bağlanılıyor stays there',
        (tester) async {
      SenseDismissStack.resetAll();
      final host = FakeConnectHost();
      final c = SenseConnectController(host: host, autoStart: false)..showConnecting();
      addTearDown(c.dispose);
      await pumpCard(tester, SenseConnectLayer(id: 's13-x', controller: c));
      await tester.tap(find.byKey(const Key('sense-layer-minimize')));
      await tester.pump();
      expect(find.byKey(_connecting), findsNothing);
      expect(c.hidden, isTrue);
      expect(host.calls, isEmpty, reason: '"x" never closes the connection');
      expect(events.lastWhere((e) => e.$2 == 'card_dismiss').$3['kind'], 'connecting');
      expect(SenseDismissStack.find('s13-x')!.dot, SenseDismissLevel.warn);
      c.showConnecting();
      expect(c.hidden, isTrue, reason: "RustDesk's own retry leaves it in the logo");
      // A card that needs an answer still comes.
      c.onMessage('input-password', 'Password Required', '', false);
      expect(c.card, SenseConnectCard.password);
      expect(c.hidden, isFalse);
      expect(SenseDismissStack.find('s13-x')!.isEmpty, isTrue);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('cards that need a decision have an "x" too', (tester) async {
      final c = SenseConnectController(host: FakeConnectHost(), autoStart: false)
        ..onMessage('input-password', 'Password Required', '', false);
      addTearDown(c.dispose);
      await pumpCard(tester, SenseConnectCardView(controller: c));
      expect(find.byKey(const Key('sense-layer-minimize')), findsOneWidget);
    });
  });

  group('old session under the same id (B4, B-1)', () {
    test('a new session gets a new controller; the old page removes only its own', () {
      const id = 's13-stale';
      addTearDown(() => SenseConnectCards.remove(id));
      final oldFfi = Object();
      final newFfi = Object();
      final a = SenseConnectCards.controllerFor(id,
          kind: SenseConnectKind.camera, host: FakeConnectHost(), session: oldFfi);
      final b = SenseConnectCards.controllerFor(id,
          kind: SenseConnectKind.camera, host: FakeConnectHost()..connected = true, session: newFfi);
      expect(b, isNot(same(a)));
      expect(b.card, SenseConnectCard.connecting);
      // The old camera page's clean-up runs late.
      SenseConnectCards.remove(id, session: oldFfi);
      expect(SenseConnectCards.find(id), same(b));
      SenseConnectCards.remove(id, session: newFfi);
      expect(SenseConnectCards.find(id), isNull);
      a.dispose();
    });

    test('the same session rebuilt: same controller, latest bridge', () {
      const id = 's13-same';
      addTearDown(() => SenseConnectCards.remove(id));
      final ffi = Object();
      final h1 = FakeConnectHost();
      final h2 = FakeConnectHost();
      final a = SenseConnectCards.controllerFor(id, kind: SenseConnectKind.screen, host: h1, session: ffi);
      final b = SenseConnectCards.controllerFor(id, kind: SenseConnectKind.screen, host: h2, session: ffi);
      expect(b, same(a));
      expect(b.host, same(h2));
    });
  });

  group('session layers bound to the live session (B5, B-6)', () {
    test('a new FFI keeps the controller, rebinds the host and sends the note to it', () {
      const id = 's13-ffi';
      addTearDown(() => SenseConnectionLayers.remove(id));
      final clock = FakeClock();
      final oldFfi = Object();
      final newFfi = Object();
      final sent = <String>[];
      final oldHost = FakeHost(clock);
      final newHost = FakeHost(clock);
      var loads = 0;
      final a = SenseConnectionLayers.bindSession(id, oldFfi,
          host: () => oldHost,
          loadIdle: (_) => loads++,
          sendNote: (n) => sent.add('old:$n'),
          autoStart: false);
      final b = SenseConnectionLayers.bindSession(id, newFfi,
          host: () => newHost,
          loadIdle: (_) => loads++,
          sendNote: (n) => sent.add('new:$n'),
          autoStart: false);
      expect(b, same(a), reason: 'the ended card and the timers stay');
      expect(b.host, same(newHost));
      expect(loads, 1, reason: 'the idle limit is read once; again on reconnect');
      b.onReconnected?.call();
      expect(loads, 2);
      expect(SenseSessionNotes.send(id, 'not'), isTrue);
      expect(sent, ['new:not'], reason: 'the note goes to the live session');
      SenseConnectionLayers.remove(id, session: oldFfi);
      expect(SenseSessionNotes.canSend(id), isTrue, reason: 'an old page leaves the new one alone');
      SenseConnectionLayers.remove(id, session: newFfi);
      expect(SenseSessionNotes.canSend(id), isFalse);
    });
  });
}
