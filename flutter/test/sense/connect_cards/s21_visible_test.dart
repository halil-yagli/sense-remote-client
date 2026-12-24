// Sense Remote (S21, IA-1 / IA-2 / IA-5): whatever comes while a window connects is seen. An error
// no card knew opened RustDesk's box under "Bağlanılıyor" (an endless wait); the Windows session
// choice did too; "connect via relay" was never offered. One card at a time.
import 'package:flutter/widgets.dart';
import 'package:flutter_hbb/sense/screens/session/layers/connect_cards.dart';
import 'package:flutter_hbb/sense/screens/session/layers/layer_controller.dart';
import 'package:flutter_hbb/sense/screens/session/layers/layer_strings.dart';
import 'package:flutter_hbb/sense/strings/connect.dart';
import 'package:flutter_test/flutter_test.dart';

import '../session_layers/support.dart' show FakeClock, FakeHost;
import 'support.dart';

SenseConnectController _connecting(FakeConnectHost host, [SenseConnectKind kind = SenseConnectKind.screen]) =>
    SenseConnectController(host: host, kind: kind, autoStart: false)..showConnecting();

const _refused = 'The connection could not be encrypted (no verified peer key). Sense Remote does not open '
    'unencrypted connections; both computers must use the Sense Remote server.';

void main() {
  group('IA-1: an error without a card', () {
    for (final (title, text) in [
      ('Login Error', 'Please try 1 minute later'),
      ('Login Error', 'Too many wrong attempts'),
      ('Login Error', 'Someone turns on privacy mode, exit'),
      ('Error', 'No displays'),
      ('Connection Error', 'something nobody has seen before'),
    ]) {
      test('$text: a card instead of an endless wait, not retried alone', () {
        final host = FakeConnectHost();
        final c = _connecting(host);
        addTearDown(c.dispose);
        expect(c.onMessage('error', title, text, false), isTrue);
        expect(c.card, SenseConnectCard.error);
        expect(c.message, text);
        expect(c.retryIn, isNull);
        for (var i = 0; i < 70; i++) {
          c.tick();
        }
        expect(host.calls, isEmpty);
      });
    }

    test('RustDesk\'s own retry goes on, with the count on the card', () {
      final host = FakeConnectHost();
      final c = _connecting(host);
      addTearDown(c.dispose);
      c.onMessage('error', 'Connection Error', 'something else', true);
      expect(c.retryIn, 1);
      c.tick();
      expect(host.calls, ['retry']);
      expect(c.card, SenseConnectCard.connecting);
    });

    for (final text in ['Key mismatch', _refused]) {
      testWidgets('security refusal is read word for word and never retried alone: $text', (tester) async {
        final host = FakeConnectHost();
        final c = _connecting(host);
        addTearDown(c.dispose);
        expect(c.onMessage('error', 'Connection Error', text, true), isTrue);
        expect(c.card, SenseConnectCard.security);
        expect(c.retryIn, isNull);
        await pumpCard(tester, SenseConnectCardView(controller: c));
        expect(find.text(text), findsOneWidget);
        expect(find.byKey(const Key('sense-connect-retry')), findsNothing);
      });
    }

    testWidgets('the Turkish sentence and both ways out', (tester) async {
      final host = FakeConnectHost();
      final c = _connecting(host);
      addTearDown(c.dispose);
      c.onMessage('error', 'Login Error', 'Please try 1 minute later', false);
      await pumpCard(tester, SenseConnectCardView(controller: c));
      expect(find.text(SenseConnectStrings.errorBody('Please try 1 minute later')!), findsOneWidget);
      await tester.tap(find.byKey(const Key('sense-connect-retry')));
      expect(host.calls, ['retry']);
    });

    test('a question without a card: the waiting card steps into the logo, the box is seen', () {
      final c = _connecting(FakeConnectHost());
      addTearDown(c.dispose);
      expect(c.onMessage('insecure-connection-nocancel-hasclose', 'Insecure Connection', 'tip', false), isFalse);
      expect(c.hidden, isTrue);
    });

    test('RustDesk\'s own flow messages do not move the card', () {
      final c = _connecting(FakeConnectHost());
      addTearDown(c.dispose);
      for (final (type, title, text) in [
        ('success', 'Successful', 'Connected, waiting for image...'),
        ('restarting-show', 'Connecting...', 'Connection in progress. Please wait.'),
        ('error', 'Connection Error', 'sense_ended_here'),
      ]) {
        expect(c.onMessage(type, title, text, false), isFalse);
        expect((c.card, c.hidden), (SenseConnectCard.connecting, false), reason: text);
      }
    });

    test('in a running session the message stays with the layers and the stock box', () {
      final c = SenseConnectController(host: FakeConnectHost()..connected = true, autoStart: false);
      addTearDown(c.dispose);
      expect(c.onMessage('error', 'Error', 'something else', false), isFalse);
      expect(c.card, isNull);
    });
  });

  group('IA-5: through the relay', () {
    test('relay-hint is not an ordinary timeout', () {
      expect(senseConnectCardOf('relay-hint', 'Connection Error', 'deadline has elapsed'), SenseConnectCard.relay);
      expect(senseConnectCardOf('relay-hint2', 'Connection Error', 'reset (os error 10054)'), SenseConnectCard.relay);
    });

    testWidgets('"Aktarmayla bağlan" connects through the relay; the next retry is direct again', (tester) async {
      final host = FakeConnectHost();
      final c = _connecting(host);
      addTearDown(c.dispose);
      expect(c.onMessage('relay-hint2', 'Connection Error', 'deadline has elapsed', false), isTrue);
      expect(c.relayFirst, isTrue);
      await pumpCard(tester, SenseConnectCardView(controller: c));
      await tester.tap(find.byKey(const Key('sense-connect-relay')));
      expect(host.calls, ['relay']);
      expect(c.card, SenseConnectCard.connecting);
      for (var i = 0; i < 10; i++) {
        c.tick();
      }
      c.onMessage('error', 'Connection Error', 'Timeout', false);
      c.retryNow();
      expect(host.calls, ['relay', 'retry']);
    });

    test('a tunnel has nothing to retry: the timeout card', () {
      final c = SenseConnectController(host: FakeConnectHost(), kind: SenseConnectKind.tunnel, autoStart: false);
      addTearDown(c.dispose);
      c.onMessage('relay-hint', 'Connection Error', 'deadline', false);
      expect(c.card, SenseConnectCard.timeout);
    });
  });

  group('IA-2: which Windows session', () {
    test('the list of the core', () {
      expect(senseWindowsSessionsFrom('[{"sid":"1","name":"Console: a"},{"sid":"2","name":"RDP: b"}]'),
          [(sid: '1', name: 'Console: a'), (sid: '2', name: 'RDP: b')]);
      expect(senseWindowsSessionsFrom('x'), isEmpty);
      expect(SenseConnectController(host: FakeConnectHost(), autoStart: false).askSessions(const []), isFalse,
          reason: 'nothing to choose: the old way');
    });

    testWidgets('asked on the card; the choice is sent and the waiting card returns', (tester) async {
      final host = FakeConnectHost();
      final c = _connecting(host);
      addTearDown(c.dispose);
      expect(c.askSessions(const [(sid: '1', name: 'Birinci'), (sid: '2', name: 'İkinci')]), isTrue);
      await pumpCard(tester, SenseConnectCardView(controller: c));
      expect(find.text(SenseConnectStrings.sessionsTitle), findsOneWidget);
      await tester.tap(find.byKey(const Key('sense-dialog-choice-1')));
      await tester.tap(find.byKey(const Key('sense-connect-connect')));
      expect(host.calls, ['session:2']);
      expect(c.card, SenseConnectCard.connecting);
    });
  });

  group('one card at a time with the session layers', () {
    late FakeClock clock;
    late FakeHost host;
    late SenseLayerController layers;
    late SenseConnectController c;

    void seconds(int n, [void Function()? each]) {
      for (var i = 0; i < n; i++) {
        clock.advance(const Duration(seconds: 1));
        each?.call();
        layers.tick();
      }
    }

    setUp(() {
      clock = FakeClock();
      host = FakeHost(clock);
      layers = SenseLayerController(host: host, clock: () => clock.mono, wall: () => clock.wall, autoStart: false);
      SenseLayerController.attach('one', layers);
      c = SenseConnectController(host: FakeConnectHost(), autoStart: false)..scope = 'one';
    });
    tearDown(() {
      c.dispose();
      SenseLayerController.detach('one', layers);
      layers.dispose();
    });

    test('"Görüntü bekleniyor" gives way to the session choice and comes back after it', () {
      host.raw = SenseLinkRaw(waitingImage: true, probeAt: clock.wall);
      seconds(5);
      expect(layers.waitingImage, isTrue);
      c.askSessions(const [(sid: '1', name: 'a'), (sid: '2', name: 'b')]);
      expect(layers.waitingImage, isFalse);
      c.submitSession();
      expect(layers.waitingImage, isTrue);
    });

    test('an unknown error under "Görüntü bekleniyor" gets its card', () {
      host.raw = SenseLinkRaw(waitingImage: true, probeAt: clock.wall);
      seconds(5);
      expect(c.onMessage('error', 'Error', 'something else', false), isTrue);
      expect(c.card, SenseConnectCard.error);
      expect(layers.waitingImage, isFalse);
    });

    test('a password asked while the link is lost: the lost card goes, the window does not close', () {
      seconds(1, host.healthy);
      expect(layers.onMessage('error', 'Connection Error', 'Reset by the peer'), isTrue);
      expect(layers.link.layerUp, isTrue);
      expect(c.onMessage('input-password', 'Password Required', '', false), isTrue);
      expect(layers.link.layerUp, isFalse);
      host.calls.clear();
      seconds(120); // the user looks the password up
      expect(layers.ended, isNull);
      expect(host.calls, isNot(contains('retry')), reason: 'no new round under the password card');
      seconds(1, host.healthy);
      expect(layers.link.layerUp, isFalse);
    });

    test('a password asked after "Yeniden bağlan": the ended card goes', () {
      seconds(1, host.healthy);
      layers.onMessage('error', 'Connection Error', 'Closed manually by the peer');
      layers.reconnectEnded();
      c.onMessage('input-password', 'Password Required', '', false);
      expect(layers.ended, isNull);
      expect(layers.reconnectState, SenseReconnectState.idle);
      seconds(60);
      expect(layers.ended, isNull);
      expect(layers.link.layerUp, isFalse);
    });

    test('S22: a password asked after the reconnect\'s time ran out: one card, the window stays', () {
      seconds(1, host.healthy);
      layers.onMessage('error', 'Connection Error', 'Closed manually by the peer');
      layers.reconnectEnded();
      seconds(22);
      expect((layers.reconnectFailed, layers.ended != null), (true, true));
      expect(c.onMessage('input-2fa', '', '', false), isTrue);
      expect(layers.ended, isNull);
      host.calls.clear();
      seconds(60);
      expect(host.calls, isEmpty);
    });
  });

  group('S22: a camera connection that drops (that window has no session layers)', () {
    SenseConnectController running(SenseConnectKind kind) =>
        SenseConnectController(host: FakeConnectHost()..connected = true, kind: kind, autoStart: false);

    for (final (text, body) in [
      ('Reset by the peer', SenseLayerStrings.reasonGone),
      ('Closed manually by the peer', SenseLayerStrings.reasonHost),
      ('something else', 'something else'),
    ]) {
      testWidgets('$text: on the card, not in RustDesk\'s box', (tester) async {
        final c = running(SenseConnectKind.camera);
        addTearDown(c.dispose);
        expect(c.onMessage('error', 'Connection Error', text, false), isTrue);
        expect(c.card, SenseConnectCard.error);
        await pumpCard(tester, SenseConnectCardView(controller: c));
        expect(find.text(SenseLayerStrings.lostTitle), findsOneWidget);
        expect(find.text(body), findsOneWidget);
      });
    }

    test('the core\'s retry goes on; the next failure is an ordinary one', () {
      final c = running(SenseConnectKind.camera);
      addTearDown(c.dispose);
      final host = c.host as FakeConnectHost;
      c.onMessage('error', 'Connection Error', 'Reset by the peer', true);
      expect(c.retryIn, 1);
      c.tick();
      expect(host.calls, ['retry']);
      host.connected = false;
      c.onMessage('error', 'Connection Error', 'Closed manually by the peer', false);
      expect((c.dropped, c.card), (false, SenseConnectCard.denied));
    });

    test('a security refusal stays one; notices and other windows are as before', () {
      final c = running(SenseConnectKind.camera), files = running(SenseConnectKind.file);
      addTearDown(c.dispose);
      addTearDown(files.dispose);
      expect(c.onMessage('custom-nocancel', 'Note', 'something', false), isFalse);
      expect(c.onMessage('error', 'Connection Error', 'Key mismatch', true), isTrue);
      expect((c.card, c.retryIn), (SenseConnectCard.security, null));
      expect(files.onMessage('error', 'Connection Error', 'Reset by the peer', true), isFalse);
    });
  });
}
