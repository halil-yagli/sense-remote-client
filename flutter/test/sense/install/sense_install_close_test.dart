// Sense Remote (Sürüm 14, #190; YH K5): the setup window's close (Windows Alt+F4 / taskbar,
// macOS close button) never leaves an installed computer unregistered and never interrupts a
// step. Bug: on Windows Alt+F4 closed the window during the install; the elevated script went on,
// the role and service were written, the registration never ran (kurulum akışı taraması B7).
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_hbb/sense/screens/install/sense_install_page.dart'
    show SenseInstallClose, senseInstallCloseAction;

void main() {
  test('a running step (precheck, install, registration, upgrade): ignored', () {
    for (final installed in [false, true]) {
      for (final registered in [false, true]) {
        expect(
            senseInstallCloseAction(
                working: true, installed: installed, registered: registered),
            SenseInstallClose.ignore);
      }
    }
  });

  test('installed but not registered: ignored (no "Kaydı atla")', () {
    expect(senseInstallCloseAction(working: false, installed: true, registered: false),
        SenseInstallClose.ignore);
  });

  test('installed and registered: leaves through finish', () {
    expect(senseInstallCloseAction(working: false, installed: true, registered: true),
        SenseInstallClose.finish);
  });

  test('nothing installed (or the upgrade page): quits', () {
    expect(senseInstallCloseAction(working: false, installed: false, registered: false),
        SenseInstallClose.quit);
    expect(
        senseInstallCloseAction(
            working: false, installed: false, registered: false, upgrade: true),
        SenseInstallClose.quit);
  });
}
