// Sense Remote (Sürüm 13, B-1, B-2, B-11): the connecting cards of the side windows (files,
// terminal, tunnel) belong to the page's own session. For every window kind:
// "başarısız deneme → Kapat → aynı bilgisayara yeniden aç" and "aynı bilgisayara art arda iki
// oturum". The page below is built like file_manager_page / terminal_page / port_forward_page:
// the card layer is attached in build with the page's own session (`session:`, its FFI) and
// removed on the first line of dispose with that session (`SenseConnectCards.remove`). A new page replacing the old one at the same place is built
// BEFORE the old one is disposed (Flutter's order), the race of the scan (tarama B, B-1).
import 'package:flutter/material.dart';
import 'package:flutter_hbb/sense/diag_log.dart';
import 'package:flutter_hbb/sense/screens/session/layers/connect_cards.dart';
import 'package:flutter_hbb/sense/screens/session/layers/data/session_hub.dart';
import 'package:flutter_hbb/sense/screens/shared/owned_get.dart';
import 'package:flutter_hbb/sense/screens/tunnel/tunnel_connect.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';

import '../connect_cards/support.dart';

const _id = '123456789';

/// A side window page: one session per page object.
class _SidePage extends StatefulWidget {
  const _SidePage({super.key, required this.host, required this.kind, required this.session});

  final SenseConnectHost host;
  final SenseConnectKind kind;

  /// The page's FFI stand-in.
  final Object session;

  @override
  State<_SidePage> createState() => _SidePageState();
}

class _SidePageState extends State<_SidePage> {
  @override
  void dispose() {
    SenseConnectCards.remove(_id, session: widget.session);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      SenseConnectCards.attach(_id, kind: widget.kind, session: widget.session, host: widget.host);
}

/// The window's host as the page builds it (the tunnel wraps it).
SenseConnectHost _host(FakeConnectHost inner, SenseConnectKind kind) =>
    kind == SenseConnectKind.tunnel ? SenseTunnelConnectHost(inner, id: _id) : inner;

final _sessions = <String, Object>{};

/// Page [key] (a new key = a new page object = a new session).
Future<void> _page(WidgetTester tester, String key, SenseConnectHost host, SenseConnectKind kind) =>
    pumpCard(tester,
        _SidePage(key: ValueKey(key), host: host, kind: kind, session: _sessions.putIfAbsent(key, () => Object())));

void main() {
  setUp(() {
    _sessions.clear();
    senseDiagEventTestSink = (_, __, ___) {};
  });
  tearDown(() => senseDiagEventTestSink = null);

  const kinds = [SenseConnectKind.file, SenseConnectKind.terminal, SenseConnectKind.tunnel];

  for (final kind in kinds) {
    group('${kind.name} window', () {
      testWidgets('başarısız deneme → Kapat → aynı bilgisayara yeniden aç: the new page has its own card',
          (tester) async {
        final a = FakeConnectHost();
        await _page(tester, 'a', _host(a, kind), kind);
        expect(SenseSessionHub.onMessage(_id, 'error', 'Connection Error', 'Remote desktop is offline'), isTrue);
        await tester.pump();
        expect(find.text('Çevrimdışı'), findsOneWidget);
        await tester.tap(find.byKey(const Key('sense-connect-close')));
        expect(a.calls, contains('close'));
        final old = SenseConnectCards.find(_id);

        // The same computer again: the new page is built before the old one is disposed.
        final b = FakeConnectHost();
        await _page(tester, 'b', _host(b, kind), kind);
        final now = SenseConnectCards.find(_id);
        expect(now, isNotNull);
        expect(identical(now, old), isFalse, reason: 'never the old session\'s controller');
        if (kind == SenseConnectKind.tunnel) {
          expect((now!.host as SenseTunnelConnectHost).inner, same(b));
          expect(find.text('Çevrimdışı'), findsNothing, reason: 'no card until a program uses the tunnel');
        } else {
          expect(now!.host, same(b));
          expect(find.text('Bağlanılıyor'), findsOneWidget);
          expect(find.text('Çevrimdışı'), findsNothing);
        }

        // The old page's late close does not take the new page's controller.
        SenseConnectCards.remove(_id, session: _sessions['a']);
        expect(identical(SenseConnectCards.find(_id), now), isTrue);

        // Messages reach the new page (its hub record survived the old dispose).
        expect(SenseSessionHub.onMessage(_id, 'input-password', 'Password Required', ''), isTrue);
        await tester.pump();
        expect(find.text('Parola gerekiyor'), findsOneWidget);

        // Up: the card goes on the next tick.
        await tester.enterText(find.byKey(const Key('sense-connect-field')), 'abc');
        await tester.tap(find.byKey(const Key('sense-connect-connect')));
        await tester.pump();
        b.connected = true;
        await tester.pump(const Duration(seconds: 2));
        expect(find.byType(SenseConnectCardView), findsNothing);

        await tester.pumpWidget(const SizedBox());
        expect(SenseConnectCards.find(_id), isNull, reason: 'the page took its own controller away');
      });

      testWidgets('aynı bilgisayara art arda iki oturum', (tester) async {
        final a = FakeConnectHost();
        await _page(tester, 'a', _host(a, kind), kind);
        a.connected = true;
        await tester.pump(const Duration(seconds: 2));
        expect(find.byType(SenseConnectCardView), findsNothing);
        final first = SenseConnectCards.find(_id);

        final b = FakeConnectHost();
        await _page(tester, 'b', _host(b, kind), kind);
        final second = SenseConnectCards.find(_id);
        expect(identical(first, second), isFalse);
        if (kind != SenseConnectKind.tunnel) {
          expect(find.text('Bağlanılıyor'), findsOneWidget, reason: 'the second session starts at its own card');
        }
        b.connected = true;
        await tester.pump(const Duration(seconds: 2));
        expect(find.byType(SenseConnectCardView), findsNothing);
        expect(identical(SenseConnectCards.find(_id), second), isTrue);

        await tester.pumpWidget(const SizedBox());
        expect(SenseConnectCards.find(_id), isNull);
      });
    });
  }

  group('SenseConnectCards with the page session', () {
    test('a new session gets a fresh controller; an old session removes only its own', () {
      final a = FakeConnectHost(), b = FakeConnectHost();
      final sa = Object(), sb = Object();
      final ca = SenseConnectCards.controllerFor('x', kind: SenseConnectKind.file, host: a, session: sa);
      final cb = SenseConnectCards.controllerFor('x', kind: SenseConnectKind.file, host: b, session: sb);
      expect(identical(ca, cb), isFalse);
      expect(cb.host, same(b));
      SenseConnectCards.remove('x', session: sa);
      expect(SenseConnectCards.find('x'), same(cb));
      SenseConnectCards.remove('x', session: sb);
      expect(SenseConnectCards.find('x'), isNull);
      ca.dispose();
    });
  });

  group('B-11 GetX record of the page session', () {
    tearDown(() => Get.delete<_Session>(tag: 'ft_x', force: true));

    test('a newer page\'s record survives the old page\'s late delete', () {
      final old = _Session(), fresh = _Session();
      SenseOwnedGet.put<_Session>('ft_x', old);
      SenseOwnedGet.put<_Session>('ft_x', fresh);
      expect(Get.find<_Session>(tag: 'ft_x'), same(fresh), reason: 'Get.put alone would keep the old one');
      SenseOwnedGet.delete<_Session>('ft_x', old);
      expect(Get.find<_Session>(tag: 'ft_x'), same(fresh));
      SenseOwnedGet.delete<_Session>('ft_x', fresh);
      expect(Get.isRegistered<_Session>(tag: 'ft_x'), isFalse);
    });
  });

  group('B-2 tunnel "Yeniden dene"', () {
    SenseConnectController tunnel(FakeConnectHost inner) => SenseConnectCards.controllerFor('t',
        kind: SenseConnectKind.tunnel, host: SenseTunnelConnectHost(inner, id: 't'), session: inner);
    tearDown(() => SenseConnectCards.remove('t'));

    // Sürüm 14 (KG, D13-5): replaces "automatic retry takes the card down after ~1 s". RustDesk
    // does not reconnect a tunnel, so there is no automatic retry: the error card stays until the
    // user acts, and a later error still gets its card.
    test('no automatic retry: the error card stays, a later error still gets its card', () async {
      final inner = FakeConnectHost();
      final c = tunnel(inner);
      expect(c.onMessage('error', 'Connection Error', 'Timeout', true), isTrue);
      expect(c.card, SenseConnectCard.timeout);
      c.tick();
      await Future<void>.delayed(Duration.zero);
      c.tick();
      expect(inner.calls, isEmpty);
      expect(c.card, SenseConnectCard.timeout, reason: 'the card waits for the user');
      expect(c.onMessage('error', 'Connection Error', 'Timeout', true), isTrue);
      expect(c.card, SenseConnectCard.timeout);
    });

    test('by hand (offline card): Yeniden dene → list again', () async {
      final inner = FakeConnectHost();
      final c = tunnel(inner);
      c.onMessage('error', 'Connection Error', 'Remote desktop is offline', false);
      expect(c.card, SenseConnectCard.offline);
      c.retryNow();
      await Future<void>.delayed(Duration.zero);
      expect(c.card, isNull);
      // The tunnel used again: a password asked still gets its card.
      expect(c.onMessage('input-password', 'Password Required', '', false), isTrue);
      expect(c.card, SenseConnectCard.password);
    });

    test('a password sent keeps "Bağlanılıyor" until the tunnel is really up', () async {
      final inner = FakeConnectHost();
      final c = tunnel(inner);
      c.onMessage('input-password', 'Password Required', '', false);
      c.submitPassword('abc');
      await Future<void>.delayed(Duration.zero);
      c.tick();
      expect(c.card, SenseConnectCard.connecting);
      inner.connected = true;
      c.tick();
      expect(c.card, isNull);
    });
  });
}

class _Session {}
