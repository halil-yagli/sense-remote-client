// Sense Remote (Sürüm 14, #190; GUV-Ç `enroll::precheck`): every answer of the permission check
// before the install has a Turkish text and an action, also the codes this computer adds before
// asking the panel (`not-signed-in`, `invalid-role`, `network`). Nothing is installed on any of
// them.
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_hbb/sense/screens/install/sense_install_model.dart';
import 'package:flutter_hbb/sense/strings/install.dart';

void main() {
  test('GUV-Ç answer shape', () {
    final ok = SensePrecheck.fromJson(
        '{"ok":true,"projects":[{"id":"p1","name":"A","locations":[{"id":"l1","name":"B"}]}],"existing":false}');
    expect(ok.ok, isTrue);
    expect(SensePrecheck.fromJson('{"ok":false,"code":"not-signed-in"}').code, 'not-signed-in');
    expect(SensePrecheck.fromJson('{"ok":false,"code":"network"}').ok, isFalse);
  });

  test('actions of the codes this computer adds', () {
    expect(sensePrecheckAction('not-signed-in'), SensePrecheckAction.relogin);
    expect(sensePrecheckAction('invalid-role'), SensePrecheckAction.stop);
    expect(sensePrecheckAction('domain_denied'), SensePrecheckAction.foreign);
    expect(sensePrecheckAction('network'), SensePrecheckAction.retry);
    expect(sensePrecheckAction('retry'), SensePrecheckAction.retry);
  });

  test('every code has its own Turkish text', () {
    const codes = [
      // panel (EnrollPrecheckCode)
      'token_invalid', 'install_scope', 'device_mismatch', 'permission_denied', 'device_closed',
      'domain_denied', 'uuid_mismatch', 'validation', 'rate_limited', 'retry',
      // this computer (GUV-Ç)
      'not-signed-in', 'invalid-role', 'network',
    ];
    for (final code in codes) {
      expect(kSenseInstallTr.containsKey('precheck-$code'), isTrue, reason: code);
      expect(kSenseInstallTr['precheck-$code'], isNot(contains('RustDesk')));
    }
  });
}
