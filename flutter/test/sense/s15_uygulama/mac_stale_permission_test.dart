// Sürüm 15 S15-2 (#197; prototype `#mac-eski-izin`): a macOS permission that System Settings shows on
// but the app reads as missing. The row says so, "Düzelt" opens the pane and the three steps inside
// the row, "Yeniden denetle" reads the permission again at once. States: Eksik, Düzelt açıldı,
// Düzeldi, Hâlâ eksik.
import 'package:flutter/material.dart';
import 'package:flutter_hbb/sense/data/option_keys.dart';
import 'package:flutter_hbb/sense/screens/controller/sense_home_strings.dart';
import 'package:flutter_hbb/sense/screens/controller/settings/data/incoming.dart';
import 'package:flutter_hbb/sense/screens/controller/settings/data/settings_backend.dart';
import 'package:flutter_hbb/sense/screens/controller/settings/mac_category.dart';
import 'package:flutter_hbb/sense/screens/controller/settings/sense_settings_page.dart';
import 'package:flutter_hbb/sense/screens/controller/shell/controller_shell.dart';
import 'package:flutter_hbb/sense/screens/host/data/role.dart';
import 'package:flutter_hbb/sense/screens/host/mac_dot.dart';
import 'package:flutter_hbb/sense/screens/host/sense_home_mac.dart';
import 'package:flutter_hbb/sense/strings/settings.dart';
import 'package:flutter_hbb/sense/tokens/sense_tokens.dart';
import 'package:flutter_test/flutter_test.dart';

import '../controller_settings/support.dart';

const _all = SenseMacPermissions(screenRecording: true, accessibility: true, inputMonitoring: true);
const _noScreen = SenseMacPermissions(accessibility: true, inputMonitoring: true);
const _granted = SenseMacAv(camera: 'granted', microphone: 'granted');

class _FakeSystem implements SenseMacPermissionSystem {
  _FakeSystem(SenseMacPermissions state) : now = ValueNotifier(state);

  /// The system state; the shell's menu dot follows it like SenseMacDotWatch does.
  final ValueNotifier<SenseMacPermissions> now;
  SenseMacPermissions get state => now.value;
  set state(SenseMacPermissions v) => now.value = v;
  final opened = <SenseMacPermission>[];
  int reads = 0;
  @override
  SenseMacPermissions read() {
    reads++;
    return state;
  }

  @override
  Future<void> open(SenseMacPermission permission) async => opened.add(permission);
  @override
  Future<String> restartAgent() async => '';
}

class _FakeAv implements SenseMacAvSystem {
  @override
  SenseMacAv read() => _granted;
  @override
  Future<void> open(String kind, String? s) async {}
}

const _row = Key('sense-set-mac-screen');
const _state = Key('sense-set-mac-screen-state');
const _why = Key('sense-set-mac-screen-why');
const _fix = Key('sense-set-mac-screen-fix');
const _recheck = Key('sense-set-mac-screen-recheck');
const _guideRecheck = Key('sense-set-mac-screen-guide-recheck');
const _guideReopen = Key('sense-set-mac-screen-guide-reopen');
const _guideClose = Key('sense-set-mac-screen-guide-close');

String _text(WidgetTester tester, Key key) => tester.widget<Text>(find.byKey(key)).data!;

Widget _view(_FakeSystem system, {bool shell = false}) {
  final settings = SenseSettingsView(
    backend: _Backend(),
    initialOpen: SenseSettingsCategory.mac,
    isWindowsHost: false,
    mac: true,
    macSystem: system,
    macAv: _FakeAv(),
    roleBackend: _Role(),
  );
  if (!shell) return SizedBox(width: 1180, height: 1400, child: settings);
  return RepaintBoundary(
    key: const Key('golden'),
    child: SizedBox(
      width: 1180,
      height: 720,
      child: ValueListenableBuilder<SenseMacPermissions>(
        valueListenable: system.now,
        child: settings,
        builder: (context, state, settings) => SenseControllerShellView(
          role: SenseHomeRole.both,
          nav: SenseControllerNav.settings,
          onNav: (_) {},
          signedIn: true,
          name: 'Halil',
          email: 'halil@example.com',
          computerCount: 8,
          version: 4,
          settingsLevel: senseMacDotLevel(SenseHomeRole.both, state, _granted),
          child: settings!,
        ),
      ),
    ),
  );
}

Future<void> _pump(WidgetTester tester, _FakeSystem system, {bool animate = false, bool shell = false}) async {
  await pumpSense(tester, _view(system, shell: shell),
      size: shell ? const Size(1180, 720) : const Size(1180, 1400), center: false, animate: animate);
  // With motion on, repeating animations elsewhere would never settle.
  animate ? await tester.pump(const Duration(milliseconds: 600)) : await tester.pumpAndSettle();
}

void main() {
  group('pure state', () {
    test('the face of a row from the system answer and what the user did', () {
      expect(senseMacFixView(true, null), SenseMacFixView.granted);
      expect(senseMacFixView(false, null), SenseMacFixView.missing);
      expect(senseMacFixView(false, SenseMacFixStep.guide), SenseMacFixView.guide);
      expect(senseMacFixView(false, SenseMacFixStep.checked), SenseMacFixView.still);
      expect(senseMacFixView(true, SenseMacFixStep.guide), SenseMacFixView.fixed,
          reason: 'granted while the steps are open (the page polls): Düzeldi');
      expect(senseMacFixView(true, SenseMacFixStep.checked), SenseMacFixView.fixed);
    });

    test('only the system permissions can be read again; camera and microphone keep their prompt', () {
      final rows = senseMacRows(SenseHomeRole.both, _noScreen, const SenseMacAv(camera: 'denied'),
          onSystem: (_) {}, onAv: (_, __) {}, onRecheck: (_) {});
      expect(rows.where((r) => r.onRecheck != null).map((r) => r.id), ['screen', 'accessibility', 'input']);
      expect(rows.where((r) => r.onRecheck == null).map((r) => r.id), ['camera', 'microphone']);
    });

    test('step 3 names Screen Recording only for it', () {
      expect(SenseSettingsStrings.macStep3(true), contains('Ekran kaydını yeni açılışta okur'));
      expect(SenseSettingsStrings.macStep3(false), contains('Yeniden açılınca izin tekrar okunur'));
    });
  });

  group('the row in macOS izinleri', () {
    testWidgets('Eksik: "Gerekli", the reason, Düzelt and Yeniden denetle; no İzni ver', (tester) async {
      await _pump(tester, _FakeSystem(_noScreen));
      expect(_text(tester, _state), SenseSettingsStrings.macNeeded);
      expect(_text(tester, _why), SenseSettingsStrings.macStaleWhy);
      expect(find.byKey(_fix), findsOneWidget);
      expect(find.byKey(_recheck), findsOneWidget);
      expect(find.byKey(const Key('sense-set-mac-screen-give')), findsNothing);
      // A granted row stays as it was.
      expect(find.byKey(const Key('sense-set-mac-accessibility-why')), findsNothing);
      expect(find.byKey(const Key('sense-set-mac-accessibility-fix')), findsNothing);
    });

    testWidgets('Düzelt opens the pane and the three steps inside the row', (tester) async {
      final system = _FakeSystem(_noScreen);
      await _pump(tester, system);
      await tester.tap(find.byKey(_fix));
      await tester.pumpAndSettle();
      expect(system.opened, [SenseMacPermission.screenRecording]);
      final card = find.byKey(const Key('sense-set-mac-screen-guide-guide'));
      expect(find.descendant(of: find.byKey(_row), matching: card), findsOneWidget,
          reason: 'inside the row, no separate window');
      expect(find.byType(Dialog), findsNothing);
      expect(find.textContaining(SenseSettingsStrings.macGuideTitle), findsOneWidget);
      expect(find.byKey(_fix), findsNothing);
      // "Sistem Ayarları'nı yeniden aç" opens the same pane again.
      await tester.tap(find.byKey(_guideReopen));
      await tester.pump();
      expect(system.opened, [SenseMacPermission.screenRecording, SenseMacPermission.screenRecording]);
      // "Kapat" goes back to Eksik.
      await tester.tap(find.byKey(_guideClose));
      await tester.pumpAndSettle();
      expect(card, findsNothing);
      expect(find.byKey(_fix), findsOneWidget);
    });

    testWidgets('Yeniden denetle reads at once: Düzeldi, and the category clears', (tester) async {
      final system = _FakeSystem(_noScreen);
      await _pump(tester, system);
      expect(find.text(SenseSettingsStrings.macMissing), findsOneWidget);
      await tester.tap(find.byKey(_fix));
      await tester.pumpAndSettle();
      system.state = _all; // the user removed and added Sense Remote again
      final before = system.reads;
      await tester.tap(find.byKey(_guideRecheck));
      await tester.pump();
      expect(system.reads, greaterThan(before), reason: 'read at the press, not at the next poll');
      expect(_text(tester, _state), SenseSettingsStrings.macGranted);
      expect(_text(tester, _why), SenseSettingsStrings.macFixed);
      expect(find.byKey(const Key('sense-set-mac-screen-guide-guide')), findsNothing);
      expect(find.text(SenseSettingsStrings.macAllGranted), findsOneWidget);
    });

    testWidgets('Yeniden denetle still "no": Hâlâ eksik and the steps open again', (tester) async {
      final system = _FakeSystem(_noScreen);
      await _pump(tester, system);
      await tester.tap(find.byKey(_recheck));
      await tester.pumpAndSettle();
      expect(_text(tester, _state), SenseSettingsStrings.macStill);
      expect(_text(tester, _why), SenseSettingsStrings.macStillWhy);
      expect(find.byKey(const Key('sense-set-mac-screen-guide-still')), findsOneWidget);
      expect(find.textContaining(SenseSettingsStrings.macGuideTitleAgain), findsOneWidget);
      expect(find.text(SenseSettingsStrings.macGuideTipAgain), findsOneWidget);
      expect(find.byKey(_fix), findsNothing);
    });

    testWidgets('less motion: the card is there at once, no slide', (tester) async {
      await _pump(tester, _FakeSystem(_noScreen)); // pumpSense: animations off by default
      await tester.tap(find.byKey(_fix));
      await tester.pump();
      final card = find.byType(SenseMacStepCard);
      expect(find.descendant(of: card, matching: find.byType(TweenAnimationBuilder<double>)), findsNothing);
    });

    testWidgets('with motion: the card slides in over 0,18 s', (tester) async {
      await _pump(tester, _FakeSystem(_noScreen), animate: true);
      await tester.tap(find.byKey(_fix));
      await tester.pump();
      final card = find.byType(SenseMacStepCard);
      expect(find.descendant(of: card, matching: find.byType(TweenAnimationBuilder<double>)), findsOneWidget);
      await tester.pump(SenseMotion.toolbarHide.duration + const Duration(milliseconds: 20));
      final opacity = tester.widget<Opacity>(find.descendant(of: card, matching: find.byType(Opacity)).first);
      expect(opacity.opacity, 1);
    });
  });

  // Images of the four states (golden workflow on Linux), next to the prototype `#mac-eski-izin`.
  group('golden images', () {
    Future<void> shot(WidgetTester tester, String name, Future<void> Function(_FakeSystem) act) async {
      final system = _FakeSystem(_noScreen);
      await _pump(tester, system, shell: true);
      await act(system);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await expectLater(find.byKey(const Key('golden')), matchesGoldenFile(goldenPath(name)));
    }

    testWidgets('Eksik', (tester) async {
      await shot(tester, 'mac_stale_missing', (_) async {});
    }, skip: goldenSkip('mac_stale_missing'), tags: const ['golden']);

    testWidgets('Düzelt açıldı', (tester) async {
      await shot(tester, 'mac_stale_guide', (_) async => tester.tap(find.byKey(_fix)));
    }, skip: goldenSkip('mac_stale_guide'), tags: const ['golden']);

    testWidgets('Düzeldi', (tester) async {
      await shot(tester, 'mac_stale_fixed', (system) async {
        await tester.tap(find.byKey(_fix));
        await tester.pumpAndSettle();
        system.state = _all;
        await tester.tap(find.byKey(_guideRecheck));
      });
    }, skip: goldenSkip('mac_stale_fixed'), tags: const ['golden']);

    testWidgets('Hâlâ eksik', (tester) async {
      await shot(tester, 'mac_stale_still', (_) async {
        await tester.tap(find.byKey(_fix));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(_guideRecheck));
      });
    }, skip: goldenSkip('mac_stale_still'), tags: const ['golden']);
  });
}

class _FakeIncoming implements SenseIncomingDirSource {
  @override
  Future<String> current() async => '';
  @override
  Future<void> set(String path) async {}
}

class _Backend extends SenseSettingsBackend {
  @override
  final SenseIncomingDirSource incoming = _FakeIncoming();
  @override
  String read(String key, SenseOptionStore store) => '';
  @override
  Future<void> write(String key, SenseOptionStore store, String value) async {}
  @override
  bool readBool(String key, SenseOptionStore store) => false;
  @override
  Future<void> writeBool(String key, SenseOptionStore store, bool value) async {}
  @override
  bool shortcutsEnabled() => false;
  @override
  Future<void> setShortcutsEnabled(bool value) async {}
  @override
  bool shortcutsPassThrough() => false;
  @override
  Future<void> setShortcutsPassThrough(bool value) async {}
  @override
  String recordDir() => '';
  @override
  Future<String?> pickDirectory(String initial) async => null;
  @override
  bool locked(String key) => false;
  @override
  SenseHomeRole role() => SenseHomeRole.both;
}

class _Role implements SenseRoleBackend {
  @override
  Future<String> status() async => '{"roles":["host_controller"],"pending":null,"error":null}';
  @override
  Future<String> begin(String target) async => '{"error":"unavailable"}';
  @override
  Future<String> changeStatus() async => '{"error":"unavailable"}';
  @override
  Future<void> cancel() async {}
}
