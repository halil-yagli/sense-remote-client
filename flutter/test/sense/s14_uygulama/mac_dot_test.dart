// Sürüm 14 UY14 (E5): the Mac permission dot and the "macOS izinleri" category.
import 'package:flutter/material.dart';
import 'package:flutter_hbb/sense/data/option_keys.dart';
import 'package:flutter_hbb/sense/screens/controller/sense_home_strings.dart';
import 'package:flutter_hbb/sense/screens/controller/settings/data/incoming.dart';
import 'package:flutter_hbb/sense/screens/controller/settings/data/settings_backend.dart';
import 'package:flutter_hbb/sense/screens/controller/settings/mac_category.dart';
import 'package:flutter_hbb/sense/screens/controller/settings/sense_settings_page.dart';
import 'package:flutter_hbb/sense/screens/controller/settings/keys_category.dart' show senseResetKeys;
import 'package:flutter_hbb/sense/screens/controller/shell/controller_shell.dart';
import 'package:flutter_hbb/sense/screens/host/data/role.dart';
import 'package:flutter_hbb/sense/screens/host/mac_dot.dart';
import 'package:flutter_hbb/sense/screens/host/sense_home_mac.dart';
import 'package:flutter_hbb/sense/strings/settings.dart';
import 'package:flutter_hbb/sense/tokens/sense_tokens.dart';
import 'package:flutter_test/flutter_test.dart';

import '../controller_settings/support.dart';

const _all = SenseMacPermissions(screenRecording: true, accessibility: true, inputMonitoring: true);
const _granted = SenseMacAv(camera: 'granted', microphone: 'granted');

class _FakeSystem implements SenseMacPermissionSystem {
  _FakeSystem(this.state);
  SenseMacPermissions state;
  final opened = <SenseMacPermission>[];
  @override
  SenseMacPermissions read() => state;
  @override
  Future<void> open(SenseMacPermission permission) async => opened.add(permission);
  @override
  Future<String> restartAgent() async => '';
}

class _FakeAv implements SenseMacAvSystem {
  _FakeAv(this.state);
  SenseMacAv state;
  final asked = <String>[];
  @override
  SenseMacAv read() => state;
  @override
  Future<void> open(String kind, String? s) async => asked.add('$kind:$s');
}

void main() {
  group('the dot (prototype p14MacLv)', () {
    test('nothing missing: no dot', () {
      expect(senseMacDotLevel(SenseHomeRole.host, _all, _granted), isNull);
      expect(senseMacDotLevel(SenseHomeRole.both, _all, _granted), isNull);
    });

    test('Ekran Kaydı or Erişilebilirlik missing: red; the rest: orange', () {
      expect(
          senseMacDotLevel(SenseHomeRole.host,
              const SenseMacPermissions(accessibility: true, inputMonitoring: true), _granted),
          SenseLevel.hot);
      expect(
          senseMacDotLevel(SenseHomeRole.host,
              const SenseMacPermissions(screenRecording: true, inputMonitoring: true), _granted),
          SenseLevel.hot);
      expect(senseMacDotLevel(SenseHomeRole.host, _all, const SenseMacAv(camera: 'denied', microphone: 'granted')),
          SenseLevel.warn);
      expect(
          senseMacDotLevel(SenseHomeRole.host, _all, const SenseMacAv(camera: 'granted', microphone: 'undetermined')),
          SenseLevel.warn);
      expect(
          senseMacDotLevel(SenseHomeRole.host,
              const SenseMacPermissions(screenRecording: true, accessibility: true), _granted),
          SenseLevel.warn,
          reason: 'Giriş İzleme only costs the keyboard shortcuts');
    });

    test('a Controller needs only Giriş İzleme from the system list', () {
      expect(senseMacDotLevel(SenseHomeRole.controller, const SenseMacPermissions(inputMonitoring: true), _granted),
          isNull);
      expect(senseMacDotLevel(SenseHomeRole.controller, const SenseMacPermissions(), _granted), SenseLevel.warn);
    });

    test('an answer that cannot be read is no warning', () {
      expect(senseMacDotLevel(SenseHomeRole.host, _all, SenseMacAv.unknown), isNull);
      expect(SenseMacAv.parse('{"error":"not_ready"}'), isNull);
      expect(SenseMacAv.parse('garbage'), isNull);
      expect(SenseMacAv.parse('granted'), 'granted');
      expect(SenseMacAv.parse('{"state":"denied"}'), 'denied');
      expect(SenseMacAv.parse('restricted'), 'restricted');
    });

    test('the worse dot wins', () {
      expect(senseWorseDot(null, SenseLevel.warn), SenseLevel.warn);
      expect(senseWorseDot(SenseLevel.hot, SenseLevel.warn), SenseLevel.hot);
      expect(senseWorseDot(SenseLevel.warn, SenseLevel.hot), SenseLevel.hot);
      expect(senseWorseDot(null, null), isNull);
    });
  });

  group('rows and summary', () {
    test('Host + Controller: the three system permissions, camera, microphone', () {
      final rows = senseMacRows(SenseHomeRole.both, _all, _granted, onSystem: (_) {}, onAv: (_, __) {});
      expect(rows.map((r) => r.id), ['screen', 'accessibility', 'input', 'camera', 'microphone']);
      expect(rows.every((r) => r.granted), isTrue);
    });

    test('Controller: Giriş İzleme, camera, microphone; the give buttons call the right side', () {
      final system = <SenseMacPermission>[];
      final av = <String>[];
      final rows = senseMacRows(SenseHomeRole.controller, const SenseMacPermissions(),
          const SenseMacAv(camera: 'undetermined', microphone: 'granted'),
          onSystem: system.add, onAv: (k, s) => av.add('$k:$s'));
      expect(rows.map((r) => r.id), ['input', 'camera', 'microphone']);
      expect(rows.map((r) => r.granted), [false, false, true]);
      rows[0].onGive();
      rows[1].onGive();
      expect(system, [SenseMacPermission.inputMonitoring]);
      expect(av, ['camera:undetermined']);
    });

    test('summary words', () {
      expect(senseMacSummary(SenseLevel.hot), 'eksik izin var');
      expect(senseMacSummary(SenseLevel.warn), 'isteğe bağlı eksik');
      expect(senseMacSummary(null), 'hepsi verildi');
    });
  });

  group('the category in Ayarlar', () {
    Future<void> pump(WidgetTester tester, {required bool mac, _FakeSystem? system, _FakeAv? av}) async {
      await pumpSense(
          tester,
          SizedBox(
            width: 1180,
            height: 1400,
            child: SenseSettingsView(
              backend: _Backend(),
              initialOpen: SenseSettingsCategory.mac,
              isWindowsHost: false,
              mac: mac,
              macSystem: system ?? _FakeSystem(_all),
              macAv: av ?? _FakeAv(_granted),
              roleBackend: _Role(),
            ),
          ),
          size: const Size(1180, 1400),
          center: false);
      await tester.pumpAndSettle();
    }

    testWidgets('not a Mac: no category', (tester) async {
      await pump(tester, mac: false);
      expect(find.byKey(const Key('sense-acc-mac')), findsNothing);
    });

    testWidgets('a Mac with everything given: category says "hepsi verildi"', (tester) async {
      await pump(tester, mac: true);
      expect(find.byKey(const Key('sense-acc-mac')), findsOneWidget);
      expect(find.text(SenseSettingsStrings.macAllGranted), findsOneWidget);
      expect(find.byKey(const Key('sense-set-mac-camera-state')), findsOneWidget);
      expect(find.byKey(const Key('sense-set-mac-camera-give')), findsNothing);
    });

    testWidgets('a missing permission shows "Gerekli" and its button asks for it', (tester) async {
      final system = _FakeSystem(const SenseMacPermissions(accessibility: true, inputMonitoring: true));
      final av = _FakeAv(const SenseMacAv(camera: 'undetermined', microphone: 'granted'));
      await pump(tester, mac: true, system: system, av: av);
      expect(find.text(SenseSettingsStrings.macMissing), findsOneWidget);
      // Sürüm 15 (#197): a system permission offers "Düzelt" (opens the same pane) instead of "İzni ver".
      await tester.tap(find.byKey(const Key('sense-set-mac-screen-fix')));
      await tester.pump();
      expect(system.opened, [SenseMacPermission.screenRecording]);
      await tester.tap(find.byKey(const Key('sense-set-mac-camera-give')));
      await tester.pump();
      expect(av.asked, ['camera:undetermined']);
    });
  });

  // Sürüm 14 (UY14 follow-up): images of the two new faces, made by the golden workflow on Linux.
  group('golden images', () {
    Future<void> shot(WidgetTester tester, String name, String open,
        {SenseLevel? dot, _FakeSystem? system, _FakeAv? av, _Backend? backend}) async {
      await pumpSense(
          tester,
          RepaintBoundary(
            key: const Key('golden'),
            child: SizedBox(
              width: 1180,
              height: 720,
              child: SenseControllerShellView(
                role: SenseHomeRole.both,
                nav: SenseControllerNav.settings,
                onNav: (_) {},
                signedIn: true,
                name: 'Halil',
                email: 'halil@example.com',
                computerCount: 8,
                version: 4,
                settingsLevel: dot,
                child: SenseSettingsView(
                  backend: backend ?? _Backend(),
                  initialOpen: open,
                  isWindowsHost: false,
                  mac: true,
                  macSystem: system ?? _FakeSystem(_all),
                  macAv: av ?? _FakeAv(_granted),
                  roleBackend: _Role(),
                ),
              ),
            ),
          ),
          size: const Size(1180, 720),
          center: false);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await expectLater(find.byKey(const Key('golden')), matchesGoldenFile(goldenPath(name)));
    }

    testWidgets('Mac permission dot next to Ayarlar, macOS izinleri open', (tester) async {
      await shot(tester, 'settings_mac_dot', SenseSettingsCategory.mac,
          dot: SenseLevel.hot,
          system: _FakeSystem(const SenseMacPermissions(accessibility: true, inputMonitoring: true)),
          av: _FakeAv(const SenseMacAv(camera: 'undetermined', microphone: 'granted')));
    }, skip: goldenSkip('settings_mac_dot'), tags: const ['golden']);

    testWidgets('Kısayol tuşları open, default keys', (tester) async {
      await shot(tester, 'settings_keys_open', SenseSettingsCategory.keys, backend: _KeysBackend());
    }, skip: goldenSkip('settings_keys_open'), tags: const ['golden']);
  });
}

/// The four default keys assigned, like a computer that was never touched.
class _KeysBackend extends _Backend {
  @override
  List<Map<String, dynamic>> bindings() => senseResetKeys(const []);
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
