// Sense Remote (Sürüm 13, #180): every card closes with "×" and Esc, flies into the Sense logo
// at the top left, leaves a dot while its condition holds (orange warning, red error), comes
// back from the logo with the reverse flight, and closing never ends the connection.
// Prototype: `popX`, `popBack`, `popClear`, `popDot`, `disSync` (Controller ekranı → "Takılı kart
// (bağlantı sağlam)").
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/sense/components/sense_dialog.dart' show SenseDialog;
import 'package:flutter_hbb/sense/diag_log.dart';
import 'package:flutter_hbb/sense/sense.dart';
import 'package:flutter_hbb/sense/screens/session/bar/sense_session_frame.dart';
import 'package:flutter_hbb/sense/screens/session/layers/connect_cards.dart';
import 'package:flutter_hbb/sense/screens/session/layers/layer_controller.dart';
import 'package:flutter_hbb/sense/screens/session/layers/layer_strings.dart';
import 'package:flutter_hbb/sense/screens/session/layers/link_machine.dart';
import 'package:flutter_hbb/sense/screens/session/layers/session_layers.dart';
import 'package:flutter_hbb/sense/screens/session/record_notice.dart';
import 'package:flutter_hbb/sense/strings/connect.dart';
import 'package:flutter_test/flutter_test.dart';

import '../connect_cards/support.dart' show FakeConnectHost;
import '../session_bar/fake_backend.dart' show FakeBackend, FakePopups;
import '../session_layers/support.dart' show FakeClock, FakeHost;

const String _goldenDir = 'test/goldens/s13_kapat';
String _golden(String name) => '../../goldens/s13_kapat/$name.png';
bool _skip(String name) => !autoUpdateGoldenFiles && !File('$_goldenDir/$name.png').existsSync();

const _logoKey = ValueKey('sense-dismiss-logo');
const _dotKey = ValueKey('sense-dismiss-dot');

/// A connection window: the Sense logo at the top left (the bar's place) and [layer] over it.
Widget _window(String scope, Widget layer, {bool animate = false}) => MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: senseTheme(),
      darkTheme: senseTheme(),
      themeMode: kSenseThemeMode,
      builder: (context, w) => MediaQuery(
        data: MediaQuery.of(context).copyWith(disableAnimations: !animate),
        child: w!,
      ),
      home: Scaffold(
        backgroundColor: SenseColors.bg,
        body: Stack(children: [
          Positioned(
            left: 14,
            top: 10,
            child: SenseDismissLogo(scope: scope, child: const SenseMark(width: 26, height: 24)),
          ),
          Positioned.fill(child: layer),
        ]),
      ),
    );

Future<void> _size(WidgetTester tester) async {
  tester.view.physicalSize = const Size(1280, 720);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

Color? _dotColor(WidgetTester tester) {
  final f = find.descendant(of: find.byKey(_dotKey), matching: find.byType(Container));
  if (f.evaluate().isEmpty) return null;
  final d = tester.widget<Container>(f.first).decoration as BoxDecoration?;
  return d?.color;
}

void main() {
  late List<(String, String, Map<String, Object?>)> events;

  setUp(() {
    SenseDismissStack.resetAll();
    events = [];
    senseDiagEventTestSink = (c, k, f) => events.add((c, k, f));
  });
  tearDown(() => senseDiagEventTestSink = null);

  Map<String, Object?> last(String kind) => events.lastWhere((e) => e.$2 == kind).$3;

  group('stack (popDot, popBack, popClear, disSync)', () {
    test('dot: red when any closed card is an error; last closed comes back first', () {
      final s = SenseDismissStack.of('k');
      final back = <String>[];
      expect(s.dot, isNull);
      s.dismiss('weak', SenseDismissLevel.warn, () => back.add('weak'));
      expect(s.dot, SenseDismissLevel.warn);
      s.dismiss('timeout', SenseDismissLevel.err, () => back.add('timeout'));
      expect(s.dot, SenseDismissLevel.err);
      expect(last('card_dismiss'), {'kind': 'timeout'});
      expect(s.restoreLast(), isTrue);
      expect(back, ['timeout']);
      expect(last('card_restore'), {'kind': 'timeout'});
      expect(s.dot, SenseDismissLevel.warn);
      s.clear('weak');
      expect(s.dot, isNull);
      expect(s.restoreLast(), isFalse);
    });

    test('sync drops what is over; retag keeps the dot without a record', () {
      final s = SenseDismissStack.of('k2');
      s.dismiss('timeout', SenseDismissLevel.err, () {});
      final n = events.length;
      s.retag('connecting', SenseDismissLevel.warn, () {});
      s.clear('timeout');
      expect(events.length, n, reason: 'no record for a card that only changed its name');
      expect(s.kinds, ['connecting']);
      s.sync((k) => k != 'connecting');
      expect(s.isEmpty, isTrue);
    });
  });

  group('connecting cards: every kind', () {
    final kinds = <String, (List<String>, SenseConnectCard, SenseDismissLevel)>{
      'password': (['input-password', 'Password Required', ''], SenseConnectCard.password, SenseDismissLevel.warn),
      'wrong password': (['re-input-password', 'Wrong Password', ''], SenseConnectCard.passwordWrong, SenseDismissLevel.err),
      '2-step code': (['input-2fa', '2FA', ''], SenseConnectCard.otp, SenseDismissLevel.warn),
      'offline': (['error', 'Connection Error', 'Remote desktop is offline'], SenseConnectCard.offline, SenseDismissLevel.warn),
      'busy': (['error', 'Connection Error', 'sense_busy'], SenseConnectCard.busy, SenseDismissLevel.warn),
      'timeout': (['error', 'Connection Error', 'Timeout'], SenseConnectCard.timeout, SenseDismissLevel.err),
      'network': (['error', 'Connection Error', 'Failed to connect via rendezvous server'], SenseConnectCard.network, SenseDismissLevel.err),
      'failed': (['error', 'Connection Error', 'Reset by the peer'], SenseConnectCard.failed, SenseDismissLevel.err),
      'waiting accept': (['wait-remote-accept-nook', 'Prompt', ''], SenseConnectCard.waitingAccept, SenseDismissLevel.warn),
    };

    for (final MapEntry(key: name, value: (msg, card, level)) in kinds.entries) {
      for (final esc in [false, true]) {
        testWidgets('$name: ${esc ? 'Esc' : '×'} flies it into the logo, the connection stays, the logo brings it back',
            (tester) async {
          await _size(tester);
          final host = FakeConnectHost();
          final c = SenseConnectController(host: host, autoStart: false)..scope = 'w';
          addTearDown(c.dispose);
          c.onMessage(msg[0], msg[1], msg[2], false);
          expect(c.card, card);
          await tester.pumpWidget(_window('w', SenseConnectLayer(id: 'w', controller: c)));
          await tester.pump();
          expect(find.byKey(const Key('sense-layer-minimize')), findsOneWidget);
          if (esc) {
            await tester.sendKeyEvent(LogicalKeyboardKey.escape);
          } else {
            await tester.tap(find.byKey(const Key('sense-layer-minimize')));
          }
          await tester.pump();
          expect(c.hidden, isTrue);
          expect(c.card, card, reason: 'the card is only in the logo');
          expect(find.byKey(const Key('sense-layer-minimize')), findsNothing);
          expect(host.calls.where((x) => x == 'close'), isEmpty, reason: 'closing never ends the connection');
          expect(last('card_dismiss'), {'kind': senseConnectCardName(card)});
          expect(SenseDismissStack.find('w')!.dot, level);
          expect(_dotColor(tester), level == SenseDismissLevel.err ? SenseColors.dangerText : SenseColors.warn);

          await tester.tap(find.byKey(_logoKey));
          await tester.pump();
          expect(c.hidden, isFalse);
          expect(find.byKey(const Key('sense-layer-minimize')), findsOneWidget);
          expect(find.byKey(_dotKey), findsNothing);
          expect(last('card_restore'), {'kind': senseConnectCardName(card)});
          await tester.pumpWidget(const SizedBox());
        });
      }
    }

    testWidgets('Bağlanılıyor: closed, it goes away with the session and so does the dot', (tester) async {
      await _size(tester);
      final host = FakeConnectHost();
      final c = SenseConnectController(host: host, autoStart: false)
        ..scope = 'w'
        ..showConnecting();
      addTearDown(c.dispose);
      await tester.pumpWidget(_window('w', SenseConnectLayer(id: 'w', controller: c)));
      await tester.tap(find.byKey(const Key('sense-layer-minimize')));
      await tester.pump();
      expect(find.byKey(_dotKey), findsOneWidget);
      host.connected = true;
      c.tick();
      await tester.pump();
      expect(c.card, isNull);
      expect(find.byKey(_dotKey), findsNothing, reason: 'the condition went away: the dot goes by itself');
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a closed error stays in the logo through RustDesk\'s retry; a new answer card comes out',
        (tester) async {
      await _size(tester);
      final host = FakeConnectHost();
      final c = SenseConnectController(host: host, autoStart: false)..scope = 'w';
      addTearDown(c.dispose);
      c.onMessage('error', 'Connection Error', 'Timeout', true);
      await tester.pumpWidget(_window('w', SenseConnectLayer(id: 'w', controller: c)));
      await tester.tap(find.byKey(const Key('sense-layer-minimize')));
      await tester.pump();
      c.tick(); // the automatic retry (1 s)
      await tester.pump();
      expect(host.calls, ['retry']);
      expect(c.card, SenseConnectCard.connecting);
      expect(c.hidden, isTrue);
      expect(SenseDismissStack.find('w')!.kinds, ['connecting']);
      expect(SenseDismissStack.find('w')!.dot, SenseDismissLevel.warn);
      c.onMessage('input-password', 'Password Required', '', false);
      await tester.pump();
      expect(c.hidden, isFalse);
      expect(find.byKey(_dotKey), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('offline closed: empty screen and a dot (golden)', (tester) async {
      await _size(tester);
      final host = FakeConnectHost();
      final c = SenseConnectController(host: host, autoStart: false)..scope = 'peer-1';
      addTearDown(c.dispose);
      c.onMessage('error', 'Connection Error', 'Remote desktop is offline', false);
      final popups = FakePopups()
        ..statusLevel = SenseLevel.ok
        ..infoLevel = null;
      await tester.pumpWidget(MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: senseTheme(),
        builder: (context, w) => MediaQuery(data: MediaQuery.of(context).copyWith(disableAnimations: true), child: w!),
        home: Scaffold(
          body: RepaintBoundary(
            key: const Key('golden'),
            child: Stack(children: [
              Positioned.fill(
                child: SenseSessionFrame(
                  backend: FakeBackend(),
                  popups: popups,
                  child: const SenseGlowScene(style: SenseGlowStyle.scene),
                ),
              ),
              Positioned.fill(child: SenseConnectLayer(id: 'peer-1', controller: c)),
            ]),
          ),
        ),
      ));
      await tester.pump();
      await tester.tap(find.byKey(const Key('sense-layer-minimize')));
      await tester.pump();
      expect(find.text(SenseConnectStrings.offlineTitle), findsNothing);
      expect(find.byKey(_dotKey), findsOneWidget);
      expect(_dotColor(tester), SenseColors.warn);
      await expectLater(find.byKey(const Key('golden')), matchesGoldenFile(_golden('offline_closed_dot')));
      await tester.pumpWidget(const SizedBox());
    }, skip: _skip('offline_closed_dot'), tags: ['golden']);

    testWidgets('the flight: ~250 ms into the logo, offstage at the end, back the same way', (tester) async {
      await _size(tester);
      final c = SenseConnectController(host: FakeConnectHost(), autoStart: false)..scope = 'w';
      addTearDown(c.dispose);
      c.onMessage('error', 'Connection Error', 'Timeout', false);
      await tester.pumpWidget(_window('w', SenseConnectLayer(id: 'w', controller: c), animate: true));
      await tester.pump(const Duration(milliseconds: 500));
      await tester.tap(find.byKey(const Key('sense-layer-minimize')));
      await tester.pump(); // the flight starts after this frame
      await tester.pump(); // the ticker's first frame
      await tester.pump(const Duration(milliseconds: 120));
      final flight = tester.state<SenseFlyToLogoState>(find.byType(SenseFlyToLogo));
      expect(flight.progress, inExclusiveRange(0.2, 0.8));
      await tester.pump(const Duration(milliseconds: 200));
      expect(flight.progress, 1);
      expect(find.text(SenseConnectStrings.timeoutTitle), findsNothing);
      await tester.tap(find.byKey(_logoKey));
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 120));
      expect(flight.progress, inExclusiveRange(0.2, 0.8));
      expect(find.text(SenseConnectStrings.timeoutTitle), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 200));
      expect(flight.progress, 0);
      await tester.pumpWidget(const SizedBox());
    });
  });

  group('session layers', () {
    late FakeClock clock;
    late FakeHost host;
    late SenseLayerController c;

    setUp(() {
      clock = FakeClock();
      host = FakeHost(clock)..healthy();
      c = SenseLayerController(
        host: host,
        idleLimit: const Duration(minutes: 30),
        clock: () => clock.mono,
        wall: () => clock.wall,
        autoStart: false,
      );
    });
    tearDown(() => c.dispose());

    Future<void> seconds(WidgetTester tester, int n, [void Function()? each]) async {
      for (var i = 0; i < n; i++) {
        clock.advance(const Duration(seconds: 1));
        each?.call();
        c.tick();
      }
      await tester.pump();
    }

    Widget layers() => _window('p1', SenseSessionLayers(id: 'p1', controller: c, listenToInput: false));

    for (final esc in [false, true]) {
      testWidgets('weak card: ${esc ? 'Esc' : '×'} → orange dot; recovery takes the dot away', (tester) async {
        await _size(tester);
        await tester.pumpWidget(layers());
        await seconds(tester, 16, host.weakFps);
        expect(find.text(SenseLayerStrings.weakTitle), findsOneWidget);
        if (esc) {
          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        } else {
          await tester.tap(find.byKey(const Key('sense-layer-minimize')));
        }
        await tester.pump();
        expect(find.text(SenseLayerStrings.weakTitle), findsNothing);
        expect(c.ended, isNull);
        expect(_dotColor(tester), SenseColors.warn);
        expect(last('card_dismiss'), {'kind': 'weak'});
        await seconds(tester, 4, host.healthy);
        expect(find.byKey(_dotKey), findsNothing);
        await tester.pumpWidget(const SizedBox());
      });
    }

    testWidgets('lost card: × → red dot, reconnect goes on; the logo brings it back', (tester) async {
      await _size(tester);
      await tester.pumpWidget(layers());
      await seconds(tester, 1, host.healthy);
      await seconds(tester, 10);
      c.onMessage('restarting-show', 'Connecting...', 'Connection in progress.');
      await tester.pump();
      expect(find.text(SenseLayerStrings.lostTitle), findsOneWidget);
      await tester.tap(find.byKey(const Key('sense-layer-minimize')));
      await tester.pump();
      expect(find.text(SenseLayerStrings.lostTitle), findsNothing);
      expect(_dotColor(tester), SenseColors.dangerText);
      await seconds(tester, 3);
      expect(host.calls, contains('retry'), reason: 'closing the card does not stop the reconnect');
      await tester.tap(find.byKey(_logoKey));
      await tester.pump();
      expect(find.text(SenseLayerStrings.lostTitle), findsOneWidget);
      expect(last('card_restore'), {'kind': 'lost'});
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('ended card: × stops the count back home, the logo starts it again', (tester) async {
      await _size(tester);
      await tester.pumpWidget(layers());
      await seconds(tester, 2, host.healthy);
      c.onMessage('error', 'Connection Error', 'Closed manually by the peer');
      await tester.pump();
      await seconds(tester, 2);
      final left = c.backHomeIn;
      expect(left, inInclusiveRange(1, 4));
      await tester.tap(find.byKey(const Key('sense-layer-minimize')));
      await tester.pump();
      expect(find.byKey(const Key('sense-layer-ended')), findsNothing);
      expect(_dotColor(tester), SenseColors.dangerText);
      await seconds(tester, 30);
      expect(host.calls, isNot(contains('home')), reason: 'the count waits while the card is closed');
      expect(c.backHomeIn, left);
      await tester.tap(find.byKey(_logoKey));
      await tester.pump();
      expect(find.byKey(const Key('sense-layer-ended')), findsOneWidget);
      await seconds(tester, left + 1);
      expect(host.calls, contains('home'), reason: 'opened again, the count goes on');
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('Görüntü bekleniyor: × → dot; the first picture takes it away', (tester) async {
      await _size(tester);
      await tester.pumpWidget(layers());
      void waiting() => host.raw = SenseLinkRaw(delay: '20', fps: '0', probeAt: clock.wall, waitingImage: true);
      await seconds(tester, 4, waiting);
      expect(find.byKey(const Key('sense-layer-waiting')), findsOneWidget);
      await tester.tap(find.byKey(const Key('sense-layer-minimize')));
      await tester.pump();
      expect(find.byKey(const Key('sense-layer-waiting')), findsNothing);
      expect(find.byKey(_dotKey), findsOneWidget);
      await seconds(tester, 1, host.healthy);
      expect(find.byKey(_dotKey), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('idle strip: × and Esc → dot; activity takes it away', (tester) async {
      await _size(tester);
      await tester.pumpWidget(layers());
      await seconds(tester, 29 * 60 + 2, host.healthy);
      expect(find.byKey(const Key('sense-idle-strip')), findsOneWidget);
      await tester.tap(find.byKey(const Key('sense-idle-close')));
      await tester.pump();
      expect(find.byKey(const Key('sense-idle-strip')), findsNothing);
      expect(_dotColor(tester), SenseColors.warn);
      await tester.tap(find.byKey(_logoKey));
      await tester.pump();
      expect(find.byKey(const Key('sense-idle-strip')), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      expect(find.byKey(const Key('sense-idle-strip')), findsNothing);
      c.keepGoing();
      await tester.pump();
      expect(find.byKey(_dotKey), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('good-link card: × flies it away and closes it, no dot', (tester) async {
      await _size(tester);
      await tester.pumpWidget(layers());
      await seconds(tester, 2, host.healthy);
      c.openCard();
      await tester.pump();
      expect(find.byKey(const Key('sense-layer-info')), findsOneWidget);
      await tester.tap(find.byKey(const Key('sense-layer-info-close')));
      await tester.pump();
      expect(c.infoOpen, isFalse);
      expect(find.byKey(_dotKey), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });
  });

  group('one-shot cards', () {
    testWidgets('a popup in its host: Esc flies it away (~250 ms), then it closes', (tester) async {
      await _size(tester);
      final c = SensePopupController();
      addTearDown(c.dispose);
      await tester.pumpWidget(_window(
          'w',
          SensePopupHost(controller: c, child: const Focus(autofocus: true, child: SizedBox.expand())),
          animate: true));
      c.open('status', (_) => SensePopupShell(title: 'Bilgisayar durumu', onClose: () => c.close(), body: const SizedBox(height: 40)));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump(); // the ticker's first frame
      await tester.pump(const Duration(milliseconds: 100));
      expect(c.isOpen, isTrue, reason: 'still flying');
      await tester.pump(const Duration(milliseconds: 200));
      expect(c.isOpen, isFalse);
      c.open('status', (_) => SensePopupShell(title: 'Bilgisayar durumu', onClose: () => c.close(), body: const SizedBox(height: 40)));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.byKey(const Key('sense-popup-close')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(c.isOpen, isFalse);
      expect(find.byKey(_dotKey), findsNothing, reason: 'a popup leaves no dot');
    });

    testWidgets('a Sense dialog: × flies it away, then cancel', (tester) async {
      await _size(tester);
      var cancelled = 0;
      await tester.pumpWidget(_window('w', Center(child: SenseDialog(title: 'Uzak masaüstü', message: 'Bekleniyor', onCancel: () => cancelled++))));
      await tester.tap(find.byKey(const Key('sense-popup-close')));
      await tester.pump();
      expect(cancelled, 1);
    });

    testWidgets('a failed recording note: × leaves a red dot for the rest of its time', (tester) async {
      await _size(tester);
      final overlay = GlobalKey<OverlayState>();
      await tester.pumpWidget(_window('rec', Overlay(key: overlay, initialEntries: [OverlayEntry(builder: (_) => const SizedBox.expand())])));
      SenseRecordNotice.showTextIn(overlay.currentState!, 'Kayıt başlatılamadı · dosya oluşturulamadı', scope: 'rec', error: true);
      await tester.pump();
      expect(find.byKey(const Key('sense-record-notice')), findsOneWidget);
      await tester.tap(find.byKey(const Key('sense-record-notice-close')));
      await tester.pump();
      await tester.pump();
      expect(find.byKey(const Key('sense-record-notice')), findsNothing);
      expect(_dotColor(tester), SenseColors.dangerText);
      await tester.tap(find.byKey(_logoKey));
      await tester.pump();
      expect(find.byKey(const Key('sense-record-notice')), findsOneWidget, reason: 'the logo shows it again');
      SenseRecordNotice.hide();
      await tester.pump(const Duration(seconds: 11));
      expect(find.byKey(_dotKey), findsNothing);
    });
  });

  group('logo (golden)', () {
    testWidgets('no dot · orange · red', (tester) async {
      await _size(tester);
      SenseDismissStack.of('a').dismiss('weak', SenseDismissLevel.warn, () {});
      SenseDismissStack.of('b').dismiss('lost', SenseDismissLevel.err, () {});
      await tester.pumpWidget(MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: senseTheme(),
        builder: (context, w) => MediaQuery(data: MediaQuery.of(context).copyWith(disableAnimations: true), child: w!),
        home: Scaffold(
          backgroundColor: SenseColors.bg,
          body: Center(
            child: RepaintBoundary(
              key: const Key('golden'),
              child: Container(
                color: SenseColors.surface,
                padding: const EdgeInsets.all(16),
                child: const Row(mainAxisSize: MainAxisSize.min, children: [
                  SenseDismissLogo(scope: 'none', child: SenseMark(width: 26, height: 24)),
                  SizedBox(width: 24),
                  SenseDismissLogo(scope: 'a', child: SenseMark(width: 26, height: 24)),
                  SizedBox(width: 24),
                  SenseDismissLogo(scope: 'b', child: SenseMark(width: 26, height: 24)),
                ]),
              ),
            ),
          ),
        ),
      ));
      await tester.pump();
      expect(find.byKey(_dotKey), findsNWidgets(2));
      await expectLater(find.byKey(const Key('golden')), matchesGoldenFile(_golden('logo_dots')));
    }, skip: _skip('logo_dots'), tags: ['golden']);
  });
}
