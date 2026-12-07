// Sense Remote (Sürüm 14, #193, A3/B3): how the main window starts on Windows — launch reason
// (STARTUPINFO) × "the person closed the main window" → shown / focused — and the watchdog event.
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_hbb/sense/diag_log.dart';
import 'package:flutter_hbb/sense/platform/quiet_start.dart';

void main() {
  group('#193 A3: launch reason from STARTUPINFO', () {
    test('no STARTF_USESHOWWINDOW or unreadable: the person started it', () {
      expect(senseLaunchReasonFor(), SenseLaunchReason.user);
      expect(senseLaunchReasonFor(flags: 0, showWindow: 7), SenseLaunchReason.user);
      expect(senseLaunchReasonFor(flags: 0x100, showWindow: 7), SenseLaunchReason.user);
    });

    test('shortcut / Explorer (SW_SHOWNORMAL, SW_SHOW, SW_SHOWDEFAULT, SW_MAXIMIZE): the person', () {
      for (final sw in const [1, 3, 5, 9, 10]) {
        expect(senseLaunchReasonFor(flags: kSenseStartfUseShowWindow, showWindow: sw),
            SenseLaunchReason.user,
            reason: 'show command $sw');
      }
    });

    test('update / restart (SW_SHOWMINNOACTIVE from the core) and every "not in front" command', () {
      for (final sw in const [0, 2, 4, 6, 7, 8]) {
        expect(senseLaunchReasonFor(flags: kSenseStartfUseShowWindow | 0x100, showWindow: sw),
            SenseLaunchReason.background,
            reason: 'show command $sw');
      }
    });
  });

  group('#193 A3: launch reason × closed by the person', () {
    const cases = [
      (SenseLaunchReason.user, false, SenseMainWindowStart.showAndFocus),
      (SenseLaunchReason.user, true, SenseMainWindowStart.showAndFocus),
      (SenseLaunchReason.background, false, SenseMainWindowStart.minimizedNoActivate),
      (SenseLaunchReason.background, true, SenseMainWindowStart.stayHidden),
    ];
    for (final (reason, closed, want) in cases) {
      test('${reason.name}, closed=$closed → ${want.name}', () {
        expect(senseMainWindowStart(reason: reason, userClosed: closed), want);
      });
    }

    test('a background start never shows and focuses', () {
      for (final closed in const [false, true]) {
        expect(senseMainWindowStart(reason: SenseLaunchReason.background, userClosed: closed),
            isNot(SenseMainWindowStart.showAndFocus));
      }
    });
  });

  test('#193 macOS path unchanged: a minimized or marked window does not take the focus', () {
    expect(senseMayTakeFocus(minimized: false), isTrue);
    expect(senseMayTakeFocus(minimized: true), isFalse);
    expect(senseMayTakeFocus(minimized: false, markerAge: const Duration(seconds: 5)), isFalse);
    expect(senseMayTakeFocus(minimized: false, markerAge: kSenseBackgroundMarkerTtl), isTrue);
  });

  test('#193 B3: the watchdog event idle/visible_action with its action', () {
    final events = <(String, String, Map<String, Object?>)>[];
    final lines = <String>[];
    senseDiagEventTestSink = (c, k, f) => events.add((c, k, f));
    senseDiagTestSink = (level, line) => lines.add(line);
    addTearDown(() {
      senseDiagEventTestSink = null;
      senseDiagTestSink = null;
    });
    senseIdleVisible('pencere_simge');
    expect(events, hasLength(1));
    expect(events.single.$1, 'idle');
    expect(events.single.$2, 'visible_action');
    expect(events.single.$3, {'eylem': 'pencere_simge'});
    expect(lines.single, contains('idle_visible'));
    expect(lines.single, contains('pencere_simge'));
  });
}
