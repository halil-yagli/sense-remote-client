// Sense Remote (Sürüm 14, OT-W): the session window — window buttons (O1, #184 #185), the
// macOS traffic light room, the extra screen window, the drag area under the bar (7a, K183),
// the connection area and the logo dot (#186, K-2), D13-2, Esc reaching the lists (K185),
// the session shortcuts (O20, K186), the list fixes (K188 K190), E9 and the quiet start (#193).
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_hbb/common.dart' show SessionID;
import 'package:flutter_hbb/common/widgets/keyboard_shortcuts/shortcut_constants.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/models/shortcut_model.dart';
import 'package:flutter_hbb/sense/components/sense_dismiss.dart';
import 'package:flutter_hbb/sense/components/window_buttons.dart';
import 'package:flutter_hbb/sense/platform/quiet_start.dart';
import 'package:flutter_hbb/sense/screens/session/bar/sense_session_bar.dart';
import 'package:flutter_hbb/sense/screens/session/bar/sense_session_frame.dart';
import 'package:flutter_hbb/sense/screens/session/bar/sense_session_host.dart';
import 'package:flutter_hbb/sense/screens/session/data/grants.dart';
import 'package:flutter_hbb/sense/screens/session/data/session_state.dart';
import 'package:flutter_hbb/sense/screens/session/layers/layer_strings.dart';
import 'package:flutter_hbb/sense/screens/session/lists/list_model.dart';
import 'package:flutter_hbb/sense/screens/session/lists/list_specs.dart';
import 'package:flutter_hbb/sense/screens/session/lists/rules.dart' show SensePeerFacts;
import 'package:flutter_hbb/sense/screens/session/session_shortcuts.dart';
import 'package:flutter_hbb/sense/strings/session.dart';
import 'package:flutter_hbb/sense/tokens/sense_tokens.dart';
import 'package:uuid/uuid.dart';

import '../session_bar/fake_backend.dart';
import '../session_bar/harness.dart' show FakeRemoteScreen, drain, setWindow;

const String _dir = 'test/goldens/session_bar';
String _golden(String name) => '../../goldens/session_bar/$name.png';
bool _skip(String name) => !autoUpdateGoldenFiles && !File('$_dir/$name.png').existsSync();

Finder _key(String k) => find.byKey(ValueKey(k));
Finder _menu(SenseBarMenu m) => _key('sense-bar-menu-${m.name}');
Finder _list(SenseBarMenu m) => _key('sense-list-${m.name}');

class _Calls {
  int min = 0, max = 0, close = 0, drag = 0, dbl = 0;
}

SenseWindowButtons _buttons(_Calls c, {bool maximized = false, bool extra = false}) => SenseWindowButtons(
      labels: SenseWindowButtonLabels(
        minimize: SenseSessionStrings.winMinimize,
        maximize: SenseSessionStrings.winMaximize,
        restore: SenseSessionStrings.winRestore,
        close: extra ? SenseSessionStrings.winCloseExtra : SenseSessionStrings.winCloseMain,
      ),
      maximized: maximized,
      onMinimize: () => c.min++,
      onToggleMaximize: () => c.max++,
      onClose: () => c.close++,
    );

Widget _app(FakeBackend b, _Calls c,
    {SenseBarWindow? window, Widget? remote, bool still = false, bool noBackend = false}) {
  return MaterialApp(
    debugShowCheckedModeBanner: false,
    builder: still
        ? (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(disableAnimations: true),
              child: child!,
            )
        : null,
    home: Scaffold(
      backgroundColor: SenseColors.bg,
      body: RepaintBoundary(
        key: const Key('golden'),
        child: SenseSessionFrame(
          backend: noBackend ? null : b,
          popups: noBackend ? null : FakePopups(),
          onDragStart: () => c.drag++,
          onDoubleTap: () => c.dbl++,
          window: window ?? SenseBarWindow(buttons: _buttons(c)),
          child: remote ?? const FakeRemoteScreen(),
        ),
      ),
    ),
  );
}

class _Session extends Fake implements FFI {
  @override
  bool closed = false;
  @override
  final String id = 'otw-peer';
  @override
  final SessionID sessionId = const Uuid().v4obj();
  @override
  late ShortcutModel shortcutModel;
}

void main() {
  tearDown(SenseDismissStack.resetAll);

  group('O1 window buttons (#184 #185)', () {
    testWidgets('– ▢ × at the right end, 46 px wide, the full bar height; each calls its own', (tester) async {
      setWindow(tester, const Size(1600, 900));
      final c = _Calls();
      await tester.pumpWidget(_app(FakeBackend(), c));
      final close = tester.getRect(_key('sense-window-close'));
      expect(close.right, 1600);
      expect(close.width, kSenseWindowButtonWidth);
      expect(close.top, 0);
      expect(close.height, greaterThanOrEqualTo(SenseSizes.sessionToolbarHeight - 2));
      expect(tester.getRect(_key('sense-bar-end')).right, lessThanOrEqualTo(tester.getRect(_key('sense-window-buttons')).left));
      await tester.tap(_key('sense-window-minimize'));
      await tester.tap(_key('sense-window-maximize'));
      await tester.tap(_key('sense-window-close'));
      await tester.pump(kDoubleTapTimeout);
      expect([c.min, c.max, c.close, c.dbl, c.drag], [1, 1, 1, 0, 0]);
      await drain(tester);
    });

    testWidgets('the ▢ glyph follows the window; × says what it closes', (tester) async {
      final c = _Calls();
      await tester.pumpWidget(MaterialApp(
          home: Align(alignment: Alignment.topRight, child: SizedBox(height: 46, child: _buttons(c, maximized: true)))));
      final glyphs = tester
          .widgetList<CustomPaint>(find.descendant(of: _key('sense-window-buttons'), matching: find.byType(CustomPaint)))
          .map((p) => p.painter)
          .whereType<SenseWindowGlyphPainter>()
          .map((p) => p.glyph)
          .toList();
      expect(glyphs, [SenseWindowGlyph.minimize, SenseWindowGlyph.restore, SenseWindowGlyph.close]);
      expect(find.bySemanticsLabel(SenseSessionStrings.winRestore), findsOneWidget);
      expect(find.bySemanticsLabel(SenseSessionStrings.winCloseMain), findsOneWidget);
    });

    test('senseBarWindowFor: Windows / Mac / full screen / tab strip / extra screen', () {
      SenseBarWindow w({bool mac = false, bool fs = false, bool strip = false, bool extra = false}) =>
          senseBarWindowFor(mac: mac, fullscreen: fs, tabStrip: strip, maximized: false, extraScreen: extra);
      expect(w().buttons, isNotNull);
      expect(w().leadingInset, 0);
      expect(w().buttons!.labels.close, SenseSessionStrings.winCloseMain);
      expect(w(extra: true).buttons!.labels.close, SenseSessionStrings.winCloseExtra);
      expect(w(extra: true).extraScreen, isTrue);
      expect(w(fs: true).buttons, isNull, reason: 'full screen: no window buttons');
      expect(w(strip: true).buttons, isNull, reason: 'the tab strip has its own');
      expect(w(mac: true).buttons, isNull, reason: 'macOS draws its traffic lights');
      expect(w(mac: true).leadingInset, SenseSizes.sessionMacTrafficInset);
      expect(w(mac: true, fs: true).leadingInset, 0);
      expect(w(mac: true, strip: true).leadingInset, 0);
    });

    test('senseIsExtraScreenWindow: a screen of the connection, not a moved tab', () {
      expect(senseIsExtraScreenWindow(tabWindowId: 3, display: 1, hasSessionId: false), isTrue);
      expect(senseIsExtraScreenWindow(tabWindowId: 3, display: 1, hasSessionId: true), isFalse);
      expect(senseIsExtraScreenWindow(tabWindowId: null, display: 1, hasSessionId: false), isFalse);
      expect(senseIsExtraScreenWindow(tabWindowId: 3, display: null, hasSessionId: false), isFalse);
    });

    testWidgets('extra screen window: no Bitir, × closes only this window', (tester) async {
      setWindow(tester, const Size(1600, 900));
      final c = _Calls();
      await tester.pumpWidget(
          _app(FakeBackend(), c, window: SenseBarWindow(extraScreen: true, screen: 2, buttons: _buttons(c, extra: true))));
      expect(_key('sense-bar-end'), findsNothing);
      expect(find.text('Bitir'), findsNothing);
      expect(find.text('Giriş Salonu PC-2 · Ekran 2'), findsOneWidget, reason: 'prototype: "PC-2 · Ekran 2"');
      expect(find.bySemanticsLabel(SenseSessionStrings.winCloseExtra), findsOneWidget);
      await drain(tester);
    });

    testWidgets('macOS: 78 px free on the left; the centre gap stays in the middle', (tester) async {
      for (final size in const [Size(1280, 720), Size(1366, 768), Size(1600, 900)]) {
        setWindow(tester, size);
        final c = _Calls();
        await tester.pumpWidget(
            _app(FakeBackend(), c, window: const SenseBarWindow(leadingInset: SenseSizes.sessionMacTrafficInset)));
        expect(tester.getRect(_key('sense-bar-link')).left, greaterThanOrEqualTo(SenseSizes.sessionMacTrafficInset));
        expect(_key('sense-window-buttons'), findsNothing);
        final mid = size.width / 2;
        expect(tester.getTopRight(_menu(SenseBarMenu.favorites)).dx, closeTo(mid - 20, 1), reason: '$size');
        expect(tester.getTopLeft(_key('sense-bar-popup-status')).dx, closeTo(mid + 20, 1), reason: '$size');
        expect(tester.takeException(), isNull);
        await drain(tester);
      }
    });

    testWidgets('T9 T2: the lists keep their text size at 1280, 1366 and 1600 (star below 1500)', (tester) async {
      for (final mac in const [false, true]) {
        for (final size in const [Size(1280, 720), Size(1366, 768), Size(1440, 900), Size(1600, 900)]) {
          setWindow(tester, size);
          final c = _Calls();
          await tester.pumpWidget(_app(FakeBackend()..recordingOn = true, c,
              window: mac
                  ? const SenseBarWindow(leadingInset: SenseSizes.sessionMacTrafficInset)
                  : SenseBarWindow(buttons: _buttons(c))));
          // Drawn width equals laid-out width: no scale-down anywhere above the list buttons.
          final box = tester.renderObject<RenderBox>(_menu(SenseBarMenu.screens));
          final drawn = box.localToGlobal(Offset(box.size.width, 0)).dx - box.localToGlobal(Offset.zero).dx;
          expect(drawn, closeTo(box.size.width, 0.01), reason: 'mac=$mac $size');
          expect(_key('sense-fav-star'), size.width < 1500 ? findsOneWidget : findsNothing, reason: '$size');
          expect(tester.takeException(), isNull);
          await drain(tester);
        }
      }
    });

    testWidgets('no session yet: the empty bar still has the buttons and moves the window', (tester) async {
      setWindow(tester, const Size(1280, 720));
      final c = _Calls();
      await tester.pumpWidget(_app(FakeBackend(), c, noBackend: true));
      expect(_key('sense-bar-empty'), findsOneWidget);
      await tester.tap(_key('sense-window-close'));
      await tester.dragFrom(const Offset(400, 20), const Offset(60, 0));
      await tester.pump(kDoubleTapTimeout);
      expect(c.close, 1);
      expect(c.drag, 1);
    });
  });

  group('7a K183: the drag area is under the buttons', () {
    testWidgets('a 3 px mouse slip on a list button still opens it; the window does not move', (tester) async {
      setWindow(tester, const Size(1600, 900));
      final c = _Calls();
      await tester.pumpWidget(_app(FakeBackend(), c));
      final g = await tester.startGesture(tester.getCenter(_menu(SenseBarMenu.screens)), kind: PointerDeviceKind.mouse);
      await g.moveBy(const Offset(3, 1));
      await g.up();
      await tester.pump();
      expect(_list(SenseBarMenu.screens), findsOneWidget);
      expect(c.drag, 0);
      await drain(tester);
    });

    testWidgets('a quick double press on a button never maximises; on the empty bar it does', (tester) async {
      setWindow(tester, const Size(1600, 900));
      final c = _Calls();
      await tester.pumpWidget(_app(FakeBackend(), c));
      await tester.tap(_key('sense-bar-popup-status'));
      await tester.pump(const Duration(milliseconds: 60));
      await tester.tap(_key('sense-bar-popup-status'));
      await tester.pump(kDoubleTapTimeout);
      expect(c.dbl, 0);
      // The free middle of the bar (the island hangs under it).
      final gap = Offset((tester.getTopRight(_menu(SenseBarMenu.favorites)).dx +
              tester.getTopLeft(_key('sense-bar-popup-status')).dx) /
          2, 10);
      await tester.tapAt(gap);
      await tester.pump(const Duration(milliseconds: 60));
      await tester.tapAt(gap);
      await tester.pump(kDoubleTapTimeout);
      expect(c.dbl, 1);
      await tester.dragFrom(gap, const Offset(80, 0));
      expect(c.drag, 1);
      await drain(tester);
    });
  });

  group('#186 K-2: connection area and the logo dot', () {
    testWidgets('logo, name and line open the card; only the dot brings closed cards back', (tester) async {
      setWindow(tester, const Size(1600, 900));
      var cards = 0;
      var restored = 0;
      final b = FakeBackend(link: SenseLinkSample(fps: 60, rttMs: 18, onRestoreLayer: () => cards++));
      await tester.pumpWidget(_app(b, _Calls()));
      await tester.tap(_key('sense-dismiss-logo'));
      await tester.tap(find.text('Giriş Salonu PC-2'));
      await tester.pump();
      expect(cards, 2);
      expect(_key('sense-dismiss-dot-tap'), findsNothing, reason: 'no closed card: no dot');

      SenseDismissStack.of(b.peerId).dismiss('weak', SenseDismissLevel.warn, () => restored++);
      await tester.pump();
      expect(_key('sense-dismiss-dot'), findsOneWidget);
      await tester.tap(_key('sense-dismiss-dot-tap'));
      await tester.pump();
      expect(restored, 1);
      expect(cards, 2, reason: 'the dot does not open the connection card');
      expect(_key('sense-dismiss-dot'), findsNothing);
      // The logo itself still opens the card.
      await tester.tap(_key('sense-dismiss-logo'));
      await tester.pump();
      expect(cards, 3);
      await drain(tester);
    });

    test('D13-2: forget() clears the dot of a scope without recording a restore', () {
      var restored = 0;
      final s = SenseDismissStack.of('otw-a')..dismiss('lost', SenseDismissLevel.err, () => restored++);
      SenseDismissStack.of('otw-b').dismiss('weak', SenseDismissLevel.warn, () {});
      SenseDismissStack.forget('otw-a');
      expect(s.dot, isNull);
      expect(restored, 0);
      expect(SenseDismissStack.find('otw-b')!.dot, SenseDismissLevel.warn, reason: 'other connections keep theirs');
      SenseDismissStack.forget('never-used');
    });
  });

  testWidgets('K185: Esc closes an open list even when the remote view had the focus', (tester) async {
    setWindow(tester, const Size(1600, 900));
    final remote = FocusNode(debugLabel: 'remote');
    addTearDown(remote.dispose);
    var remoteKeys = 0;
    await tester.pumpWidget(_app(
      FakeBackend(),
      _Calls(),
      remote: Focus(
        focusNode: remote,
        onKeyEvent: (_, __) {
          remoteKeys++;
          return KeyEventResult.handled;
        },
        child: const FakeRemoteScreen(),
      ),
    ));
    remote.requestFocus();
    await tester.pump();
    await tester.tap(_menu(SenseBarMenu.keyboard));
    await tester.pump();
    await tester.pump();
    expect(_list(SenseBarMenu.keyboard), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 400));
    expect(_list(SenseBarMenu.keyboard), findsNothing);
    expect(remoteKeys, 0, reason: 'Esc does not reach the remote computer');
    await drain(tester);
  });

  group('O20 K186: session shortcuts take the Sense way', () {
    late _Session ffi;
    setUp(() {
      ffi = _Session();
      ffi.shortcutModel = ShortcutModel(WeakReference(ffi));
    });
    tearDown(() => SenseSessionShortcuts.unbind(ffi));

    test('bound handlers win over the stock ones, also when the stock ones come later', () async {
      var stockClose = 0, stockChat = 0, end = 0, chat = 0;
      ffi.shortcutModel.register(kShortcutActionCloseTab, () => stockClose++);
      ffi.shortcutModel.register(kShortcutActionToggleChat, () => stockChat++);
      SenseSessionShortcuts.bind(ffi, end: () => end++, chat: () => chat++);
      ffi.shortcutModel.onTriggered(kShortcutActionCloseTab);
      ffi.shortcutModel.onTriggered(kShortcutActionToggleChat);
      await pumpEventQueue();
      expect([end, chat, stockClose, stockChat], [1, 1, 0, 0]);
      // RustDesk registers again when the first image arrives; remote_page applies after it.
      ffi.shortcutModel.register(kShortcutActionCloseTab, () => stockClose++);
      SenseSessionShortcuts.apply(ffi);
      ffi.shortcutModel.onTriggered(kShortcutActionCloseTab);
      await pumpEventQueue();
      expect([end, stockClose], [2, 0]);
    });

    test('without a bound backend the stock handlers stay', () async {
      var stock = 0;
      ffi.shortcutModel.register(kShortcutActionCloseTab, () => stock++);
      SenseSessionShortcuts.apply(ffi);
      expect(SenseSessionShortcuts.targetsOf(ffi), isNull);
      ffi.shortcutModel.onTriggered(kShortcutActionCloseTab);
      await pumpEventQueue();
      expect(stock, 1);
    });
  });

  group('7a list fixes (K188 K190)', () {
    Map<String, SenseListEntry> entries(FakeBackend b) => {
          for (final m in SenseBarMenu.values)
            for (final e in senseBuildList(m, b).allEntries) e.id: e,
        };

    test('"Panodaki metni yaz": the toast says what really happened', () async {
      final b = FakeBackend();
      final e = entries(b)['actions.typeClipboard'] as SenseActionEntry;
      expect(await e.toastAfterTap!(), SenseSessionStrings.typed);
      b.clipboardHasText = false;
      expect(await e.toastAfterTap!(), SenseSessionStrings.clipboardEmpty);
      expect(SenseSessionStrings.clipboardEmpty, 'Panoda metin yok');
      final ro = FakeBackend(
          facts: const SensePeerFacts(
        displaysCount: 3,
        viewOnly: true,
        localMultiScreens: true,
        rustDeskIdd: true,
        resolutionsCount: 3,
        codecFormat: 'VP9',
        elevationOffered: true,
        viewCameraSupported: true,
        localWindows: true,
      ))
        ..viewOnly = true;
      final locked = entries(ro)['actions.typeClipboard'] as SenseActionEntry;
      expect(locked.onTap, isNull);
      expect(locked.toastAfterTap, isNull);
      expect(locked.why, isNotNull);
    });

    test('"Uzak imleci göster" names "Uzak imleci izle" as the lock', () {
      final b = FakeBackend()..showRemoteCursorLocked = true;
      final e = entries(b)['mouse.showRemote'] as SenseToggleEntry;
      expect(e.why, SenseSessionStrings.whyFollowCursor);
      expect(e.onChanged, isNull);
    });

    test('"Yalnız izle" without the control right: on stays on, with the reason', () {
      final b = FakeBackend(grants: const SenseSessionGrants(SenseGrantsState.ok, {SenseGrant.connect}))
        ..viewOnly = true;
      final e = entries(b)['keyboard.viewOnly'] as SenseToggleEntry;
      expect(e.onChanged, isNull);
      expect(e.why, SenseSessionStrings.whyNoControl);
    });
  });

  test('SB-R #172: the ghost note when another connection has ghost mode on', () {
    expect(SenseSessionStrings.ghostNote('on_by_other'), 'Hayalet mod başka bir bağlantıda açık');
  });

  test('E9: the bar line names an attempt only once one was made', () {
    expect(SenseLayerStrings.barReconnecting(0), 'Kesildi · Yeniden bağlanılıyor…');
    expect(SenseLayerStrings.barReconnecting(2), 'Kesildi · Yeniden bağlanılıyor (2. deneme)');
  });

  test('#193 quiet start: a minimized or marked window does not take the focus', () {
    expect(senseMayTakeFocus(minimized: false), isTrue);
    expect(senseMayTakeFocus(minimized: true), isFalse);
    expect(senseMayTakeFocus(minimized: false, markerAge: const Duration(seconds: 5)), isFalse);
    expect(senseMayTakeFocus(minimized: false, markerAge: kSenseBackgroundMarkerTtl), isTrue);
    expect(senseMayTakeFocus(minimized: false, markerAge: const Duration(seconds: -3)), isTrue);
  });

  group('goldens: the bar with the window buttons (T9)', () {
    for (final size in const [Size(1280, 720), Size(1366, 768)]) {
      final w = size.width.toInt();
      final name = 'bar_win_$w';
      testWidgets('golden: $name', (tester) async {
        setWindow(tester, size);
        await tester.pumpWidget(_app(FakeBackend(), _Calls(), still: true));
        await expectLater(find.byKey(const Key('golden')), matchesGoldenFile(_golden(name)));
        await drain(tester);
      }, skip: _skip(name), tags: ['golden']);

      final mac = 'bar_mac_$w';
      testWidgets('golden: $mac', (tester) async {
        setWindow(tester, size);
        await tester.pumpWidget(_app(FakeBackend(), _Calls(),
            still: true, window: const SenseBarWindow(leadingInset: SenseSizes.sessionMacTrafficInset)));
        await expectLater(find.byKey(const Key('golden')), matchesGoldenFile(_golden(mac)));
        await drain(tester);
      }, skip: _skip(mac), tags: ['golden']);

      final extra = 'bar_extra_$w';
      testWidgets('golden: $extra', (tester) async {
        setWindow(tester, size);
        final c = _Calls();
        await tester.pumpWidget(_app(FakeBackend(), c,
            still: true, window: SenseBarWindow(extraScreen: true, screen: 2, buttons: _buttons(c, extra: true))));
        await expectLater(find.byKey(const Key('golden')), matchesGoldenFile(_golden(extra)));
        await drain(tester);
      }, skip: _skip(extra), tags: ['golden']);
    }
  });
}
