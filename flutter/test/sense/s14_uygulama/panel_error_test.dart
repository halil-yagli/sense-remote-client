// Sürüm 14 UY14: a panel failure is never shown raw (panel kesintisi dersi).
import 'dart:convert';

import 'package:flutter_hbb/sense/data/panel_error.dart';
import 'package:flutter_hbb/sense/screens/controller/login/login_controller.dart';
import 'package:flutter_hbb/sense/strings/common.dart';
import 'package:flutter_test/flutter_test.dart';

import '../controller_list/support.dart';

void main() {
  const text = 'Panele şu an ulaşılamıyor. Birazdan tekrar deneyin.';

  test('the sentence is the agreed one', () {
    expect(SenseCommonStrings.panelUnreachable, text);
  });

  test('error type panel_unreachable becomes the sentence, whatever the detail', () {
    expect(senseFriendlyFailure(error: kSensePanelUnreachable, detail: 'x'), text);
    expect(senseFriendlyFailure(error: kSensePanelUnreachable), text);
  });

  test('parser and transport words never reach the screen', () {
    for (final raw in [
      'expected value at line 1 column 1',
      'error decoding response body: expected value at line 1 column 1',
      '<!DOCTYPE html><html><body>502 Bad Gateway</body></html>',
      '<html>',
      'HTTP 503',
      'HTTP 502, Bad Gateway',
      'Service Unavailable',
      'error sending request for url (https://x)',
      'connection refused (os error 111)',
    ]) {
      expect(senseFriendlyFailure(error: 'failed', detail: raw, fallback: 'f'), text, reason: raw);
    }
  });

  test('a readable panel message and the fallback stay', () {
    expect(senseFriendlyFailure(error: 'failed', detail: 'Hesap kapalı', fallback: 'f'), 'Hesap kapalı');
    expect(senseFriendlyFailure(error: 'failed', fallback: 'f'), 'f');
    expect(senseFriendlyFailure(), '');
  });

  test('a very long text is not shown', () {
    expect(senseFriendlyFailure(detail: 'a' * 200, fallback: 'f'), text);
  });

  test('Controller sign-in: a parser error from the panel becomes panelUnreachable', () async {
    final fake = FakeLogin()
      ..results = [
        jsonEncode({'state_msg': '', 'failed_msg': 'expected value at line 1 column 1'}),
      ];
    final c = SenseLoginController(fake, interval: const Duration(hours: 1));
    await c.start();
    await pumpEventQueue();
    expect(c.stage, SenseLoginStage.failed);
    expect(c.error, SenseLoginError.panelUnreachable);
    c.dispose();
  });

  test('Controller sign-in: error type panel_unreachable is the same', () async {
    final fake = FakeLogin()
      ..results = [
        jsonEncode({'state_msg': '', 'failed_msg': kSensePanelUnreachable}),
      ];
    final c = SenseLoginController(fake, interval: const Duration(hours: 1));
    await c.start();
    await pumpEventQueue();
    expect(c.error, SenseLoginError.panelUnreachable);
    c.dispose();
  });
}
