// Sense Remote (Sürüm 20): the setup page asks the core whether a role is installed. Since
// Sürüm 14 a computer without a role runs with the closed default (outgoing only, settings and
// address book locked, `src/sense.rs` `role_settings(None)`), so these locks must never open the
// upgrade screen: a never-installed Windows computer got "Kurulu Sürüm 2 → Sürüm 19" and
// [Güncelle] failed with "Bu bilgisayarda kurulu Sense Remote bulunamadı".

import 'package:flutter_test/flutter_test.dart';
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

  group('macOS start-up and setup page', () {
    test('no role + closed default locks -> setup page with the wizard', () {
      // App still in Downloads / the disk image (stat fails: no move).
      expect(senseMacBootOpensSetup(role: noRoleClosed, needsMove: false), isTrue);
      expect(
          senseMacOffersUpgrade(role: noRoleClosed, current: 19, needsMove: false),
          isFalse);
      // App dragged to /Applications (owned by the user: "needs move"): still the wizard.
      expect(senseMacBootOpensSetup(role: noRoleClosed, needsMove: true), isTrue);
      expect(
          senseMacOffersUpgrade(role: noRoleClosed, current: 19, needsMove: true),
          isFalse);
    });

    test('installed role, bundle in place -> main window', () {
      for (final role in [host, controller, both]) {
        expect(senseMacBootOpensSetup(role: role, needsMove: false), isFalse);
      }
    });

    test('installed role, new app dragged over -> "Geçişi tamamla"', () {
      for (final role in [host, controller, both]) {
        expect(senseMacBootOpensSetup(role: role, needsMove: true), isTrue);
        expect(senseMacOffersUpgrade(role: role, current: 20, needsMove: true),
            isTrue);
        expect(senseMacOffersUpgrade(role: role, current: 0, needsMove: true),
            isFalse);
      }
    });
  });
}
