// Sense Remote (Sürüm 14, GUV-Ç K-1, G2): "sense_refused {"neden": …}" — from the Host's login
// error or from this Controller's `session_add_sync` — is a Sense connecting card with a Turkish
// reason, never RustDesk's stock box with the raw text. Only "Kapat" (retrying does not help).
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_hbb/sense/components/sense_dismiss.dart' show SenseDismissLevel;
import 'package:flutter_hbb/sense/screens/session/layers/connect_cards.dart';
import 'package:flutter_hbb/sense/screens/session/layers/data/session_hub.dart';
import 'package:flutter_hbb/sense/strings/connect.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support.dart';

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
