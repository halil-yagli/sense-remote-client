// Sense Remote (Sürüm 21): the setup page reports which screen it opened. The first-install smoke
// test on CI (tools/smoke/ilk-kurulum-dumani.ps1 / .sh) waits for exactly this event.

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_hbb/sense/diag_log.dart';
import 'package:flutter_hbb/sense/screens/install/sense_install_page.dart';
import 'package:flutter_hbb/sense/screens/install/sense_install_wizard.dart';

SenseUpgrade upgradeOf(SenseUpgradeMode mode) => SenseUpgrade(
    mode: mode,
    installed: 19,
    current: 20,
    host: true,
    controller: true,
    run: () async => '');

void main() {
  final events = <(String, String, Map<String, Object?>)>[];

  setUp(() {
    events.clear();
    senseDiagTestSink = (_, __) {};
    senseDiagEventTestSink = (c, k, f) => events.add((c, k, f));
  });
  tearDown(() {
    senseDiagTestSink = null;
    senseDiagEventTestSink = null;
  });

  test('one ui/install_route event with the opened screen', () {
    for (final (upgrade, route) in [
      (null, 'wizard'),
      (upgradeOf(SenseUpgradeMode.none), 'wizard'),
      (upgradeOf(SenseUpgradeMode.upgrade), 'upgrade'),
      (upgradeOf(SenseUpgradeMode.current), 'current'),
    ]) {
      events.clear();
      senseReportInstallRoute(upgrade);
      expect(events, hasLength(1));
      final (category, kind, fields) = events.single;
      expect((category, kind), ('ui', 'install_route'));
      expect(fields, {'route': route});
    }
  });
}
