// Sense Remote (Sürüm 20): the setup page asks the core whether a role is installed. Since
// Sürüm 14 a computer without a role runs with the closed default (outgoing only, settings and
// address book locked, `src/sense.rs` `role_settings(None)`), so these locks must never open the
// upgrade screen: a never-installed Windows computer got "Kurulu Sürüm 2 → Sürüm 19" and
// [Güncelle] failed with "Bu bilgisayarda kurulu Sense Remote bulunamadı".

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_hbb/sense/screens/install/sense_install_page.dart' show senseInstallBootFrom;
import 'package:flutter_hbb/sense/screens/install/sense_install_wizard.dart';

/// No role written; the closed default of `role_settings(None)` is on.
const noRoleClosed = SenseInstallRoleSignals(
    coreRole: false,
    incomingOnly: false,
    outgoingOnly: true,
    settingsDisabled: true);

/// No role, no locks (a build without the closed default).
const noRoleOpen = SenseInstallRoleSignals(
    coreRole: false,
    incomingOnly: false,
    outgoingOnly: false,
    settingsDisabled: false);

/// Installed roles with their hard settings (`role_settings(Some(..))`).
const host = SenseInstallRoleSignals(
    coreRole: true,
    incomingOnly: true,
    outgoingOnly: false,
    settingsDisabled: true);
const controller = SenseInstallRoleSignals(
    coreRole: true,
    incomingOnly: false,
    outgoingOnly: true,
    settingsDisabled: false);
const both = SenseInstallRoleSignals(
    coreRole: true,
    incomingOnly: false,
    outgoingOnly: false,
    settingsDisabled: true);

bool boot(SenseInstallRoleSignals role,
        {String reason = '', bool needsMove = false, bool lately = false}) =>
    senseMacBootOpensSetup(
        roleInstalled: senseInstallRoleInstalled(role),
        reason: reason,
        needsMove: needsMove,
        registeredLately: lately);

void main() {
  group('Windows setup file: role from the core, not from the locks', () {
    test('no role + closed default locks -> the normal wizard', () {
      expect(senseInstallRoleInstalled(noRoleClosed), isFalse);
      // Sürüm 19 setup file on a computer with no Sense Remote: HKLM Version missing (0).
      expect(
          senseInstallUpgradeMode(role: noRoleClosed, installed: 0, current: 19),
          SenseUpgradeMode.none);
      // Leftover Version without a role (half removed): still the wizard.
      expect(
          senseInstallUpgradeMode(role: noRoleClosed, installed: 12, current: 19),
          SenseUpgradeMode.none);
    });

    test('no role, no locks -> the normal wizard', () {
      expect(senseInstallRoleInstalled(noRoleOpen), isFalse);
      expect(
          senseInstallUpgradeMode(role: noRoleOpen, installed: 0, current: 19),
          SenseUpgradeMode.none);
    });

    test('role + Version 0 (version 2 or older wrote none) -> upgrade', () {
      for (final role in [host, controller, both]) {
        expect(senseInstallRoleInstalled(role), isTrue);
        expect(senseInstallUpgradeMode(role: role, installed: 0, current: 20),
            SenseUpgradeMode.upgrade);
      }
    });

    test('role + older Version -> upgrade (19 -> 20)', () {
      for (final role in [host, controller, both]) {
        expect(senseInstallUpgradeMode(role: role, installed: 19, current: 20),
            SenseUpgradeMode.upgrade);
      }
    });

    test('role + same or newer Version -> only the note', () {
      for (final role in [host, controller, both]) {
        expect(senseInstallUpgradeMode(role: role, installed: 20, current: 20),
            SenseUpgradeMode.current);
        expect(senseInstallUpgradeMode(role: role, installed: 21, current: 20),
            SenseUpgradeMode.current);
      }
    });

    test('a build without a Sense version keeps the wizard', () {
      expect(senseInstallUpgradeMode(role: host, installed: 19, current: 0),
          SenseUpgradeMode.none);
    });

    test('upgrade screen shows the installed role sides', () {
      expect((host.host, host.controller), (true, false));
      expect((controller.host, controller.controller), (false, true));
      expect((both.host, both.controller), (true, true));
    });
  });

  group('Sürüm 21: start-up readers', () {
    Future<bool> start(
            {bool Function()? role, Future<String> Function()? reason, Duration? timeout}) =>
        senseInstallBootFrom(
            roleInstalled: role ?? () => false,
            reason: reason ?? () async => 'no_role',
            needsMove: () async => false,
            registeredLately: () => false,
            timeout: timeout ?? const Duration(seconds: 5));

    test('KG-7: a reader that throws or hangs opens the main window', () async {
      expect(await start(), isTrue);
      expect(await start(role: () => throw StateError('ffi')), isFalse);
      expect(await start(reason: () async => throw StateError('ffi')), isFalse);
      expect(
          await start(
              reason: () => Completer<String>().future,
              timeout: const Duration(milliseconds: 20)),
          isFalse);
    });

    test('reason and registration time', () {
      expect(senseInstallReason('{"unconfigured":false,"reason":"no_envelope","role":"host"}'),
          'no_envelope');
      for (final bad in ['', 'x', '[]', '{}', '{"reason":3}']) {
        expect(senseInstallReason(bad), '', reason: bad);
      }
      expect(senseRegisteredLately('1000', 1000), isTrue);
      expect(senseRegisteredLately('1000', 1000 + 24 * 3600), isTrue);
      expect(senseRegisteredLately('1000', 1001 + 24 * 3600), isFalse);
      expect(senseRegisteredLately('1000', 999), isFalse);
      expect(senseRegisteredLately('', 1000), isFalse);
    });

    test('KG-1: "Panele yeniden kaydet" never installs an older version', () {
      bool offered(int installed, int current, {String reason = '', bool mac = false}) =>
          senseOffersReregister(mac: mac, installed: installed, current: current, reason: reason);
      expect(offered(21, 21), isTrue);
      expect(offered(22, 21), isFalse);
      expect(offered(22, 21, reason: 'no_envelope'), isFalse);
      expect(offered(20, 21), isFalse);
      expect(offered(20, 21, reason: 'no_envelope'), isTrue);
      expect(offered(0, 21, mac: true), isTrue);
    });
  });

  group('macOS start-up and setup page', () {
    test('no role + closed default locks -> setup page with the wizard', () {
      // App still in Downloads / the disk image (stat fails: no move).
      expect(boot(noRoleClosed, reason: 'no_role'), isTrue);
      expect(
          senseMacOffersUpgrade(role: noRoleClosed, current: 19, needsMove: false),
          isFalse);
      // App dragged to /Applications (owned by the user: "needs move"): still the wizard.
      expect(boot(noRoleClosed, reason: 'no_role', needsMove: true), isTrue);
      expect(
          senseMacOffersUpgrade(role: noRoleClosed, current: 19, needsMove: true),
          isFalse);
    });

    test('installed role, bundle in place -> main window', () {
      for (final role in [host, controller, both]) {
        expect(boot(role), isFalse);
      }
    });

    test('installed role, new app dragged over -> "Geçişi tamamla"', () {
      for (final role in [host, controller, both]) {
        expect(boot(role, needsMove: true), isTrue);
        expect(senseMacOffersUpgrade(role: role, current: 20, needsMove: true),
            isTrue);
        expect(senseMacOffersUpgrade(role: role, current: 0, needsMove: true),
            isFalse);
      }
    });

    // Sürüm 21 (KG-4): an unreadable role is not "no role": the locked screen of the main window.
    test('role can not be read -> main window, not the wizard', () {
      expect(boot(noRoleClosed, reason: 'role_unreadable'), isFalse);
      expect(boot(noRoleClosed, reason: ''), isFalse);
    });

    // Sürüm 21 (KG-1): only a computer that never got a panel envelope goes back to the wizard.
    test('registration never finished -> setup page; any other wait -> main window', () {
      expect(boot(host, reason: 'no_envelope'), isTrue);
      expect(boot(both, reason: 'no_envelope'), isTrue);
      expect(boot(host, reason: 'no_envelope', lately: true), isFalse);
      for (final reason in ['', 'envelope_unreadable', 'signed_out', 'grants_expired']) {
        expect(boot(both, reason: reason), isFalse, reason: reason);
      }
    });
  });
}
