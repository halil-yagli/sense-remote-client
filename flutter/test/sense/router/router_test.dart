// Sense Remote (A2c): main entry and routing — role → home screen, opening
// screen at start / after an update / after a role change (YH T8), only dark
// theme (T1) and the "Sense Remote" window name (T2).

import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/utils/multi_window_manager.dart' show WindowType;
import 'package:flutter_hbb/sense/router.dart';
import 'package:flutter_hbb/sense/screens/controller/login/login_controller.dart' show kSenseLoginRememberMe;
import 'package:flutter_hbb/sense/screens/controller/sense_home_strings.dart';
import 'package:flutter_hbb/sense/screens/splash/sense_splash.dart';
import 'package:flutter_hbb/sense/screens/unconfigured/sense_unconfigured_page.dart';
import 'package:flutter_hbb/sense/strings/common.dart';
import 'package:flutter_hbb/sense/tokens/sense_tokens.dart';
import 'package:flutter_test/flutter_test.dart';

Widget _app(Widget child) => MaterialApp(home: child);

/// One breath, then the fade out.
Future<void> _waitSplashOut(WidgetTester tester) async {
  final total = SenseMotion.breatheFast.duration +
      SenseMotion.layerFade.duration +
      const Duration(milliseconds: 200);
  const step = Duration(milliseconds: 50);
  for (var t = Duration.zero; t < total; t += step) {
    await tester.pump(step);
  }
}

void main() {
  // The bound screen listens to the window; tests draw the pure page.
  final savedUnconfigured = senseUnconfiguredBuilder;
  setUp(() => senseUnconfiguredBuilder =
      (reason) => SenseUnconfiguredPage(reason: reason, onStartSetup: () {}));
  tearDown(() {
    senseClearEntries();
    senseSplashRequest.value = null;
    senseUnconfiguredBuilder = savedUnconfigured;
  });

  group('role → home screen', () {
    test('Host → hostHome; Controller and Host + Controller → controllerHome',
        () {
      expect(senseHomeEntryFor(SenseHomeRole.host), SenseEntry.hostHome);
      expect(senseHomeEntryFor(SenseHomeRole.controller),
          SenseEntry.controllerHome);
      expect(senseHomeEntryFor(SenseHomeRole.both), SenseEntry.controllerHome);
      expect(senseHomeEntryFor(SenseHomeRole.none), isNull);
    });

    // Sürüm 14 (#190, YH K8): inverted. A missing entry (or no role) used to fall back to the
    // stock RustDesk pages; now it is the locked "kurulmamış" screen (fail closed).
    testWidgets('missing entry: the "kurulmamış" screen, never the stock pages',
        (tester) async {
      for (final role in SenseHomeRole.values) {
        await tester.pumpWidget(_app(senseHomeFor(role)));
        expect(find.byType(SenseUnconfiguredPage), findsOneWidget, reason: '$role');
      }
    });

    testWidgets('no role: the "kurulmamış" screen with "Rol kaydı yok" (SR-ROL-00)',
        (tester) async {
      senseRegisterScreens();
      await tester.pumpWidget(_app(senseHomeFor(SenseHomeRole.none)));
      final page = tester.widget<SenseUnconfiguredPage>(find.byType(SenseUnconfiguredPage));
      expect(page.reason, SenseUnconfiguredReason.noRole);
    });

    testWidgets('native state wins over a role read from the hard settings', (tester) async {
      senseRegisterEntry(SenseEntry.hostHome, () => const Text('host'));
      await tester.pumpWidget(_app(senseHomeFor(SenseHomeRole.host,
          unconfigured: SenseUnconfiguredReason.unreadable)));
      expect(find.text('host'), findsNothing);
      expect(tester.widget<SenseUnconfiguredPage>(find.byType(SenseUnconfiguredPage)).reason,
          SenseUnconfiguredReason.unreadable);
    });

    test('state reading: native first, then the role; fail closed', () {
      SenseUnconfiguredReason? f(SenseHomeRole role, String json) =>
          senseUnconfiguredReasonFor(role: role, stateJson: json);
      // The placeholder of the bridge before GUV-Ç: the role decides.
      expect(f(SenseHomeRole.host, '{"error":"not_ready"}'), isNull);
      expect(f(SenseHomeRole.none, '{"error":"not_ready"}'), SenseUnconfiguredReason.noRole);
      expect(f(SenseHomeRole.none, ''), SenseUnconfiguredReason.noRole);
      expect(f(SenseHomeRole.both, '{"unconfigured":false}'), isNull);
      expect(f(SenseHomeRole.host, '{"unconfigured":true,"reason":"no_role"}'),
          SenseUnconfiguredReason.noRole);
      expect(f(SenseHomeRole.host, '{"unconfigured":true,"reason":"role_unreadable"}'),
          SenseUnconfiguredReason.unreadable);
      // GUV-Ç sends no "role_invalid"; any other reason is locked as unreadable.
      expect(f(SenseHomeRole.controller, '{"unconfigured":true,"reason":"role_invalid"}'),
          SenseUnconfiguredReason.unreadable);
      // GUV-Ç shape with the role; a waiting computer is not locked.
      expect(f(SenseHomeRole.host, '{"unconfigured":true,"reason":"no_role","role":""}'),
          SenseUnconfiguredReason.noRole);
      expect(f(SenseHomeRole.host, '{"unconfigured":false,"reason":"no_envelope","role":"host"}'),
          isNull);
      // Unknown reason: locked anyway.
      expect(f(SenseHomeRole.host, '{"unconfigured":true,"reason":"something_new"}'),
          SenseUnconfiguredReason.unreadable);
      expect(f(SenseHomeRole.host, 'not json'), isNull);
    });

    test('K-1: links open a connection only for a signed-in Controller', () {
      for (final role in SenseHomeRole.values) {
        expect(senseMayOpenConnection(role: role, signedIn: false), isFalse, reason: '$role');
      }
      expect(senseMayOpenConnection(role: SenseHomeRole.controller, signedIn: true), isTrue);
      expect(senseMayOpenConnection(role: SenseHomeRole.both, signedIn: true), isTrue);
      expect(senseMayOpenConnection(role: SenseHomeRole.host, signedIn: true), isFalse);
      expect(senseMayOpenConnection(role: SenseHomeRole.none, signedIn: true), isFalse);
    });

    // Security review (2026-12-07): the K-1 gate reads the option the Sense sign-in really
    // writes. Bug it catches: a gate on an option no sign-in writes refuses every link of a
    // signed-in Controller.
    test('K-1: links read the Sense sign-in option ("access_token")', () {
      expect(kSenseSignInOption, 'access_token');
      expect(kSenseLoginRememberMe, isTrue, reason: 'the Controller sign-in must keep the token');
      final opts = <String, String>{};
      bool allowed(SenseHomeRole r) => senseLinkAllowed(role: () => r, option: (k) => opts[k] ?? '');
      expect(allowed(SenseHomeRole.controller), isFalse);
      opts[kSenseSignInOption] = 'set-by-sign-in';
      expect(allowed(SenseHomeRole.controller), isTrue);
      expect(allowed(SenseHomeRole.both), isTrue);
      expect(allowed(SenseHomeRole.host), isFalse);
      opts[kSenseSignInOption] = ''; // signed out
      expect(allowed(SenseHomeRole.controller), isFalse);
      // A read error refuses.
      expect(
          senseLinkAllowed(role: () => throw StateError('x'), option: (_) => 'set'), isFalse);
      expect(
          senseLinkAllowed(
              role: () => SenseHomeRole.controller, option: (_) => throw StateError('x')),
          isFalse);
    });

    testWidgets('registered entry is used for its role only', (tester) async {
      senseRegisterEntry(SenseEntry.hostHome, () => const Text('host'));
      senseRegisterEntry(
          SenseEntry.controllerHome, () => const Text('controller'));
      Widget home(SenseHomeRole r) => _app(senseHomeFor(r));

      await tester.pumpWidget(home(SenseHomeRole.host));
      expect(find.text('host'), findsOneWidget);
      await tester.pumpWidget(home(SenseHomeRole.controller));
      expect(find.text('controller'), findsOneWidget);
      await tester.pumpWidget(home(SenseHomeRole.both));
      expect(find.text('controller'), findsOneWidget);
      await tester.pumpWidget(home(SenseHomeRole.none));
      expect(find.byType(SenseUnconfiguredPage), findsOneWidget);
      expect(find.text('host'), findsNothing);
      expect(find.text('controller'), findsNothing);
    });

    test('senseRegisterScreens registers the four B screens (B3)', () {
      senseRegisterScreens();
      for (final e in SenseEntry.values) {
        expect(senseEntry(e), isNotNull, reason: e.name);
      }
      senseClearEntries();
    });
  });

  group('opening screen (T8)', () {
    testWidgets('at start: "Sense Remote açılıyor", one breath, then gone',
        (tester) async {
      await tester.pumpWidget(_app(const SenseSplashGate(
          animate: false, child: Text('home'))));
      expect(find.byType(SenseSplash), findsOneWidget);
      expect(find.text(SenseCommonStrings.splashOpening), findsOneWidget);
      expect(find.text('home'), findsOneWidget); // built underneath

      await tester.pump(SenseMotion.breatheFast.duration -
          const Duration(milliseconds: 100));
      expect(find.byType(SenseSplash), findsOneWidget);
      await _waitSplashOut(tester);
      expect(find.byType(SenseSplash), findsNothing);
    });

    testWidgets('the window under the splash takes no clicks', (tester) async {
      var taps = 0;
      await tester.pumpWidget(_app(SenseSplashGate(
          animate: false,
          child: Center(
              child: GestureDetector(
                  onTap: () => taps++, child: const Text('home'))))));
      await tester.tap(find.text('home'), warnIfMissed: false);
      expect(taps, 0);
      await _waitSplashOut(tester);
      await tester.tap(find.text('home'));
      expect(taps, 1);
    });

    testWidgets('after an update: "Sürüm N kuruluyor · ..."', (tester) async {
      await tester.pumpWidget(_app(const SenseSplashGate(
          animate: false, updatingToVersion: 5, child: SizedBox())));
      expect(find.text(SenseCommonStrings.splashUpdating(5)), findsOneWidget);
      await _waitSplashOut(tester);
    });

    testWidgets('no splash at start when not asked', (tester) async {
      await tester.pumpWidget(_app(const SenseSplashGate(
          animate: false, showAtStart: false, child: SizedBox())));
      expect(find.byType(SenseSplash), findsNothing);
    });

    testWidgets('role change: senseShowSplash with a message', (tester) async {
      await tester.pumpWidget(_app(const SenseSplashGate(
          animate: false, showAtStart: false, child: SizedBox())));
      senseShowSplash(message: SenseCommonStrings.splashRoleChange);
      await tester.pump();
      expect(find.text('Rol uygulanıyor · Sense Remote yeni rolle açılıyor'),
          findsOneWidget);
      await _waitSplashOut(tester);
      expect(find.byType(SenseSplash), findsNothing);
      expect(senseSplashRequest.value, isNull);
    });

    test('message wins over the update text; empty message is ignored', () {
      expect(SenseSplash.textFor(5, message: 'x'), 'x');
      expect(SenseSplash.textFor(null, message: ''),
          SenseCommonStrings.splashOpening);
      expect(SenseSplash.textFor(5), SenseCommonStrings.splashUpdating(5));
    });

    test('"right after an update" is an installed result within two minutes',
        () {
      const now = 1795000000;
      int? f({bool installed = true, int? to = 5, int? at = now}) =>
          senseJustUpdatedTo(
              installed: installed, to: to, atSeconds: at, nowSeconds: now);
      expect(f(), 5);
      expect(f(at: now - 120), 5);
      expect(f(at: now + 30), 5); // stamped when the new version is healthy
      expect(f(at: now - 121), isNull);
      expect(f(installed: false), isNull);
      expect(f(to: null), isNull);
      expect(f(at: null), isNull);
    });
  });

  group('role change → reopen (D3b)', () {
    testWidgets('splash with the role text, then the app starts again once',
        (tester) async {
      final saved = senseReopenApp;
      var reopened = 0;
      senseReopenApp = () async => reopened++;
      addTearDown(() => senseReopenApp = saved);
      await tester.pumpWidget(_app(SenseSplashGate(
          showAtStart: false, animate: false, child: const Text('ana'))));
      senseRoleChangeReopen();
      await tester.pump();
      expect(senseSplashRequest.value?.message,
          SenseCommonStrings.splashRoleChange);
      expect(find.byKey(const Key('sense-splash-gate')), findsOneWidget);
      expect(reopened, 0);
      await tester.pump(SenseMotion.breatheFast.duration);
      expect(reopened, 1);
      await _waitSplashOut(tester);
      expect(reopened, 1);
    });
  });

  group('only dark theme (T1)', () {
    testWidgets('dark also when the system is light; no theme choice',
        (tester) async {
      tester.platformDispatcher.platformBrightnessTestValue = Brightness.light;
      addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
      expect(MyTheme.getThemeModePreference(), ThemeMode.dark);
      expect(MyTheme.currentThemeMode(), ThemeMode.dark);
    });
  });

  group('window name (T2)', () {
    test('"Sense Remote" with a space, never "SenseRemote"', () {
      final name = getWindowName(overrideType: WindowType.Main);
      expect(name, 'Sense Remote');
      for (final t in WindowType.values) {
        expect(getWindowName(overrideType: t), contains('Sense Remote'));
        expect(getWindowName(overrideType: t), isNot(contains('SenseRemote')));
      }
    });
  });
}
