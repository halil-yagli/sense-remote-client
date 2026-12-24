// Sense Remote (Sürüm 14, GUV-Ç K-1, G2): "sense_refused {"neden": …}" — from the Host's login
// error or from this Controller's `session_add_sync` — is a Sense connecting card with a Turkish
// reason, never RustDesk's stock box with the raw text. Only "Kapat" (retrying does not help).
import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_hbb/sense/components/sense_dismiss.dart' show SenseDismissLevel;
import 'package:flutter_hbb/sense/screens/session/layers/connect_cards.dart';
import 'package:flutter_hbb/sense/screens/session/layers/data/session_hub.dart';
import 'package:flutter_hbb/sense/screens/session/layers/layer_controller.dart';
import 'package:flutter_hbb/sense/strings/connect.dart';
import 'package:flutter_test/flutter_test.dart';

import '../session_layers/support.dart' show FakeClock, FakeHost;
import 'support.dart';

const _outdated = 'sense_refused {"neden":"actor_invalid"}';
const String _goldenDir = 'test/goldens/connect_cards';
String _golden(String name) => '../../goldens/connect_cards/$name.png';
bool _skip(String name) => !autoUpdateGoldenFiles && !File('$_goldenDir/$name.png').existsSync();

const String _hostText = 'sense_refused {"neden":"actor_missing"}';
const String _localText =
    'Failed to add session with id 482913207, sense_refused {"neden":"grants_expired"}';

SenseConnectController _controller(FakeConnectHost host) =>
    SenseConnectController(host: host, autoStart: false);

void main() {
  test('both refusal texts give the refused card', () {
    expect(senseConnectCardOf('error', 'Login Error', _hostText), SenseConnectCard.refused);
    expect(senseConnectCardOf('error', 'Connection Error', _localText), SenseConnectCard.refused);
    // Codes that contain words of other rules ("unreadable", "missing") still go here.
    expect(senseConnectCardOf('error', 'Login Error', 'sense_refused {"neden":"envelope_unreadable"}'),
        SenseConnectCard.refused);
    expect(senseConnectCardName(SenseConnectCard.refused), 'refused');
    expect(SenseConnectController.levelOf(SenseConnectCard.refused), SenseDismissLevel.err);
  });

  test('reason: code and side', () {
    expect(senseRefusedReasonOf(_hostText), (code: 'actor_missing', local: false));
    expect(senseRefusedReasonOf(_localText), (code: 'grants_expired', local: true));
    expect(senseRefusedReasonOf('sense_refused'), (code: '', local: false));
    expect(senseRefusedReasonOf('sense_refused {broken'), (code: '', local: false));
  });

  testWidgets('Host refusal: Turkish text, code, only Kapat', (tester) async {
    final host = FakeConnectHost();
    final c = _controller(host);
    expect(c.onMessage('error', 'Login Error', _hostText, true), isTrue);
    await pumpCard(tester, SenseConnectCardView(controller: c));
    expect(find.text('Kimliğin doğrulanamadı'), findsOneWidget);
    expect(find.text('Kod: actor_missing'), findsOneWidget);
    expect(find.textContaining('sense_refused'), findsNothing);
    expect(find.byKey(const Key('sense-connect-retry')), findsNothing);
    expect(c.retryIn, isNull);
    await tester.tap(find.byKey(const Key('sense-connect-close')));
    expect(host.calls, ['close']);
  });

  testWidgets('own gate: grants expired', (tester) async {
    final c = _controller(FakeConnectHost())..onMessage('error', 'Connection Error', _localText, false);
    await pumpCard(tester, SenseConnectCardView(controller: c));
    expect(find.text('Yetkilerin yenilenemedi'), findsOneWidget);
    expect(find.textContaining('Failed to add session'), findsNothing);
  });

  test('every GUV-Ç code has its own Turkish text', () {
    const host = [
      'no_role', 'role_unreadable', 'not_host', 'no_envelope', 'envelope_unreadable', //
      'actor_missing', 'actor_invalid', 'actor_no_connect',
    ];
    const local = [
      'signed_out', 'grants_expired', 'grants_invalid', 'no_permission', 'not_controller', //
      'no_role', 'role_unreadable',
    ];
    final generalHost = SenseConnectStrings.refused('x', local: false, name: 'A');
    final generalLocal = SenseConnectStrings.refused('x', local: true, name: 'A');
    for (final code in host) {
      expect(SenseConnectStrings.refused(code, local: false, name: 'A'), isNot(generalHost), reason: code);
    }
    for (final code in local) {
      expect(SenseConnectStrings.refused(code, local: true, name: 'A'), isNot(generalLocal), reason: code);
    }
  });

  group('S22: the panel changed the access while the session is open', () {
    for (final kind in [
      SenseConnectKind.screen,
      SenseConnectKind.file,
      SenseConnectKind.terminal,
      SenseConnectKind.camera,
    ]) {
      testWidgets('${kind.name}: the Turkish card, no raw text, no reconnect by itself', (tester) async {
        final host = FakeConnectHost()..connected = true;
        final c = SenseConnectController(host: host, kind: kind, autoStart: false);
        addTearDown(c.dispose);
        expect(c.onMessage('error', 'Connection Error', _outdated, true), isTrue);
        await pumpCard(tester, SenseConnectCardView(controller: c));
        expect(find.text('Yetkin değişti'), findsOneWidget);
        expect(find.textContaining('sense_refused'), findsNothing);
        for (var i = 0; i < 70; i++) {
          c.tick();
        }
        await tester.pump();
        expect(c.card, SenseConnectCard.refused);
        // The new proof is fetched at once; connecting again is the user's decision.
        expect(host.calls, ['renew']);
        await tester.tap(find.byKey(const Key('sense-connect-retry')));
        expect(host.calls, ['renew', 'retry']);
      });
    }

    testWidgets('no access any more: its own card, nothing to renew or retry', (tester) async {
      final host = FakeConnectHost()..connected = true;
      final c = _controller(host);
      addTearDown(c.dispose);
      expect(c.onMessage('error', 'Connection Error', 'sense_refused {"neden":"actor_no_connect"}', true), isTrue);
      await pumpCard(tester, SenseConnectCardView(controller: c));
      expect(find.text('Bağlanma yetkin yok'), findsOneWidget);
      expect(find.byKey(const Key('sense-connect-retry')), findsNothing);
      expect(host.calls, isEmpty);
    });

    test('the session layers do not take the silence for a lost link', () {
      final clock = FakeClock();
      final host = FakeHost(clock);
      final layers =
          SenseLayerController(host: host, clock: () => clock.mono, wall: () => clock.wall, autoStart: false);
      SenseLayerController.attach('red', layers);
      final c = _controller(FakeConnectHost()..connected = true)..scope = 'red';
      addTearDown(() {
        c.dispose();
        SenseLayerController.detach('red', layers);
        layers.dispose();
      });
      void second() {
        clock.advance(const Duration(seconds: 1));
        layers.tick();
      }

      for (var i = 0; i < 3; i++) {
        host.healthy();
        second();
      }
      expect(c.onMessage('error', 'Connection Error', _outdated, false), isTrue);
      host.calls.clear();
      for (var i = 0; i < 120; i++) {
        second();
      }
      expect(host.calls, isNot(contains('retry')));
      expect(layers.ended, isNull);
      expect(layers.link.layerUp, isFalse);
    });
  });

  group('S22: a permission of the computer goes while its window is open', () {
    for (final (kind, text, permission) in [
      (SenseConnectKind.file, 'No permission of file transfer', SenseConnectStrings.permFile),
      (SenseConnectKind.terminal, 'No permission of terminal', SenseConnectStrings.permTerminal),
      (SenseConnectKind.camera, 'No permission of viewing camera', SenseConnectStrings.permCamera),
    ]) {
      testWidgets('${kind.name}: the card names it, only the user connects again', (tester) async {
        final host = FakeConnectHost()..connected = true;
        final c = SenseConnectController(host: host, kind: kind, autoStart: false);
        addTearDown(c.dispose);
        // The core still marks this text as one to retry.
        expect(c.onMessage('error', 'Connection Error', text, true), isTrue);
        await pumpCard(tester, SenseConnectCardView(controller: c));
        expect(find.text(SenseConnectStrings.noPermissionTitle), findsOneWidget);
        expect(find.text(SenseConnectStrings.noPermissionPolicyBody(host.peerName, permission)), findsOneWidget);
        expect(find.textContaining('No permission'), findsNothing);
        for (var i = 0; i < 70; i++) {
          c.tick();
        }
        await tester.pump();
        expect(c.card, SenseConnectCard.noPermission);
        expect(host.calls, isEmpty);
        await tester.tap(find.byKey(const Key('sense-connect-retry')));
        expect(host.calls, ['retry']);
      });
    }

    test('a notice inside a running session is not taken for it', () {
      final c = _controller(FakeConnectHost()..connected = true);
      addTearDown(c.dispose);
      expect(c.onMessage('error', 'Error', 'No permission', false), isFalse);
      expect(c.card, isNull);
    });
  });

  group('S22: a login with an outdated proof', () {
    late FakeConnectHost host;
    late SenseConnectController c;
    setUp(() {
      host = FakeConnectHost();
      c = _controller(host)..showConnecting();
    });
    tearDown(() => c.dispose());
    bool refuse() => c.onMessage('error', 'Login Error', _outdated, false);

    test('the proof is renewed and the login tried once more, not twice', () async {
      expect(refuse(), isTrue);
      expect(c.card, SenseConnectCard.connecting);
      await pumpEventQueue();
      expect(host.calls, ['renew', 'retry']);
      expect(refuse(), isTrue);
      await pumpEventQueue();
      expect(c.card, SenseConnectCard.refused);
      expect(host.calls, ['renew', 'retry']);
    });

    test('a session that came up, or the user, gives the one try back', () async {
      refuse();
      await pumpEventQueue();
      host.connected = true;
      c.tick();
      expect(c.card, isNull);
      host.connected = false;
      c.showConnecting();
      refuse();
      await pumpEventQueue();
      expect(host.calls, ['renew', 'retry', 'renew', 'retry']);
      refuse();
      expect(c.card, SenseConnectCard.refused);
      c.retryNow();
      refuse();
      await pumpEventQueue();
      expect(host.calls, ['renew', 'retry', 'renew', 'retry', 'retry', 'renew', 'retry']);
    });

    test('the panel does not renew it (or does not answer): the card, no retry', () async {
      host.renew = () async => false;
      refuse();
      await pumpEventQueue();
      expect(c.card, SenseConnectCard.refused);
      expect(c.refused?.code, 'actor_invalid');
      host.renew = () => Future<bool>.error('no network');
      c.retryNow();
      refuse();
      await pumpEventQueue();
      expect(c.card, SenseConnectCard.refused);
      expect(host.calls, ['renew', 'retry', 'renew']);
    });

    test('an answer that comes after another message is not used', () async {
      final answer = Completer<bool>();
      host.renew = () => answer.future;
      refuse();
      c.onMessage('input-password', 'Password Required', '', false);
      answer.complete(true);
      await pumpEventQueue();
      expect(c.card, SenseConnectCard.password);
      expect(host.calls, ['renew']);
    });

    test('other refusals and a tunnel are never tried again', () async {
      c.onMessage('error', 'Login Error', _hostText, false);
      await pumpEventQueue();
      expect(host.calls, isEmpty);
      final tunnel = SenseConnectController(host: host, kind: SenseConnectKind.tunnel, autoStart: false);
      addTearDown(tunnel.dispose);
      tunnel.onMessage('error', 'Login Error', _outdated, false);
      await pumpEventQueue();
      expect(tunnel.card, SenseConnectCard.refused);
      expect(host.calls, ['renew']);
    });
  });

  testWidgets('the refusal waits for the window\'s cards (at most 3 s)', (tester) async {
    var delivered = 0;
    SenseSessionHub.whenConnectReady('nobody', () => delivered++);
    await tester.pump(const Duration(seconds: 2));
    expect(delivered, 0);
    await tester.pump(const Duration(seconds: 2));
    expect(delivered, 1);
    bool handler(String a, String b, String c, bool d) => true;
    SenseSessionHub.registerConnect('w-ready', handler);
    SenseSessionHub.whenConnectReady('w-ready', () => delivered++);
    expect(delivered, 2);
    SenseSessionHub.unregisterConnect('w-ready', handler);
  });

  for (final (name, text) in [
    ('s14_refused_actor_missing', _hostText),
    ('s14_refused_grants_expired', _localText),
  ]) {
    testWidgets('golden $name', (tester) async {
      final c = _controller(FakeConnectHost())..onMessage('error', 'Login Error', text, false);
      await pumpCard(tester, SenseConnectCardView(controller: c));
      await expectLater(find.byKey(const Key('golden')), matchesGoldenFile(_golden(name)));
    }, skip: _skip(name), tags: const ['golden']);
  }
}
