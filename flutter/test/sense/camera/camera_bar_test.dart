// Sense Remote: the camera window (YH O6 / O22 "Kamerayı görüntüle"). Sürüm 14 KG: the top bar
// (computer, status), the chips on the picture, the bar under it (camera choice, Görüntü al,
// Ekrana dön) and the notice that stands in for a missing picture. Golden images live in
// test/goldens/camera/ and are made on CI (sense-golden.yml); until an image exists its test is
// skipped, then the comparison is enforced.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_hbb/sense/screens/camera/sense_camera_bar.dart';
import 'package:flutter_hbb/sense/screens/camera/sense_camera_controls.dart';
import 'package:flutter_hbb/sense/tokens/sense_tokens.dart';

import '../session_bar/harness.dart' show FakeRemoteScreen;

String _golden(String name) => '../../goldens/camera/$name.png';
bool _skip(String name) => !autoUpdateGoldenFiles && !File('test/goldens/camera/$name.png').existsSync();

/// The camera window as the frame builds it: top bar, picture (with chips or the notice),
/// bar under the picture.
Widget _app(
  SenseCameraBarState state, {
  ValueChanged<int>? onPick,
  VoidCallback? onTake,
  VoidCallback? onBack,
  VoidCallback? onRetry,
}) {
  final problem = state.shownProblem;
  final picture = state.ready && problem == SenseCameraProblem.none;
  return MaterialApp(
    debugShowCheckedModeBanner: false,
    home: Scaffold(
      backgroundColor: SenseColors.bg,
      body: RepaintBoundary(
        key: const Key('golden'),
        child: Column(children: [
          SenseCameraBar(state: state),
          Expanded(
            child: Stack(children: [
              const Positioned.fill(child: FakeRemoteScreen()),
              if (picture) Positioned(left: 0, right: 0, top: 0, child: SenseCameraChips(state: state)),
              if (problem != SenseCameraProblem.none)
                Positioned.fill(
                    child: SenseCameraNotice(problem: problem, onRetry: onRetry, onBack: onBack ?? () {})),
            ]),
          ),
          SenseCameraControls(
            state: state,
            onPick: onPick ?? (_) {},
            onTake: picture ? (onTake ?? () {}) : null,
            onBack: onBack ?? () {},
          ),
        ]),
      ),
    ),
  );
}

void _window(WidgetTester t, Size s) {
  t.view.physicalSize = s;
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
}

const _two = SenseCameraBarState(
  name: 'Giriş Salonu PC-2',
  ready: true,
  cameras: 2,
  relay: false,
  names: ['Sergi odası kamerası', 'Dahili kamera'],
  width: 1280,
  height: 720,
);

/// Sürüm 14 (GÖR-B): names as `make_displays_msg` sends them, fps from the core.
const _live = SenseCameraBarState(
  name: 'Giriş Salonu PC-2',
  ready: true,
  cameras: 2,
  relay: false,
  names: ['Logitech C920', 'Integrated Webcam'],
  width: 1280,
  height: 720,
  fps: 30,
);

void main() {
  group('status line', () {
    test('connecting, no camera, one camera with its path', () {
      expect(const SenseCameraBarState(name: 'PC').line, 'Kamera bağlanıyor…');
      expect(const SenseCameraBarState(name: 'PC', ready: true).line, 'Kamera bulunamadı');
      expect(const SenseCameraBarState(name: 'PC', ready: true, cameras: 1).line, 'Kamera 1');
      expect(const SenseCameraBarState(name: 'PC', ready: true, cameras: 2, current: 1, relay: false).line,
          'Kamera 2 · Doğrudan');
      expect(const SenseCameraBarState(name: 'PC', ready: true, cameras: 1, relay: true).line, 'Kamera 1 · Aktarmalı');
    });

    test('camera choice only with more than one camera', () {
      expect(const SenseCameraBarState(name: 'PC', ready: true, cameras: 1).showChoice, isFalse);
      expect(const SenseCameraBarState(name: 'PC', ready: true, cameras: 2).showChoice, isTrue);
      expect(const SenseCameraBarState(name: 'PC', cameras: 2).showChoice, isFalse);
    });

    test('device names when the computer sends them, "Kamera N" otherwise', () {
      expect(_two.cameraLabel(0), 'Sergi odası kamerası');
      expect(_two.line, 'Sergi odası kamerası · Doğrudan');
      const partial = SenseCameraBarState(name: 'PC', ready: true, cameras: 2, names: ['USB kamera', '  ']);
      expect(partial.cameraLabel(0), 'USB kamera');
      expect(partial.cameraLabel(1), 'Kamera 2');
      expect(partial.cameraLabel(5), 'Kamera 6');
      expect(const SenseCameraBarState(name: 'PC', ready: true, cameras: 1).cameraLabel(0), 'Kamera 1');
    });

    test('picture size and the problem over the picture', () {
      expect(_two.resolution, '1280×720');
      expect(const SenseCameraBarState(name: 'PC', ready: true, cameras: 1).resolution, isNull);
      expect(_two.shownProblem, SenseCameraProblem.none);
      expect(const SenseCameraBarState(name: 'PC').shownProblem, SenseCameraProblem.none);
      expect(const SenseCameraBarState(name: 'PC', ready: true).shownProblem, SenseCameraProblem.noCamera);
      expect(const SenseCameraBarState(name: 'PC', problem: SenseCameraProblem.busy).shownProblem,
          SenseCameraProblem.busy);
    });
  });

  testWidgets('top bar is 46 px, names the computer, has no Bitir and never says RustDesk', (tester) async {
    _window(tester, const Size(1280, 720));
    await tester.pumpWidget(_app(_two));
    expect(tester.getSize(find.byKey(const ValueKey('sense-camera-bar'))).height, SenseSizes.sessionToolbarHeight);
    expect(find.text('Giriş Salonu PC-2'), findsOneWidget);
    expect(find.byKey(const ValueKey('sense-camera-end')), findsNothing);
    expect(find.textContaining('RustDesk'), findsNothing);
  });

  testWidgets('bar under the picture: pick a camera by its name, Görüntü al, Ekrana dön (O22)', (tester) async {
    _window(tester, const Size(1280, 720));
    final picked = <int>[];
    var took = 0, back = 0;
    await tester.pumpWidget(_app(_two, onPick: picked.add, onTake: () => took++, onBack: () => back++));
    expect(tester.getSize(find.byKey(const ValueKey('sense-camera-controls'))).height, SenseSizes.sessionToolbarHeight);
    expect(find.text('Dahili kamera'), findsOneWidget);
    await tester.tap(find.text('Dahili kamera'));
    await tester.pump();
    expect(picked, [1]);
    await tester.tap(find.byKey(const ValueKey('sense-camera-take')));
    await tester.pump();
    expect(took, 1);
    await tester.tap(find.byKey(const ValueKey('sense-camera-back')));
    await tester.pump();
    expect(back, 1);
    expect(find.text('Görüntü al'), findsOneWidget);
    expect(find.text('Ekrana dön'), findsOneWidget);
    expect(find.textContaining('kamera yetkisi panelden açık'), findsOneWidget);
    expect(find.textContaining('RustDesk'), findsNothing);
  });

  testWidgets('chips: which camera and the picture size; one camera shows no choice', (tester) async {
    _window(tester, const Size(1280, 720));
    await tester.pumpWidget(_app(_two));
    expect(find.text('Kamera görünümü · Sergi odası kamerası'), findsOneWidget);
    expect(find.text('1280×720'), findsOneWidget);
    await tester.pumpWidget(_app(const SenseCameraBarState(name: 'PC', ready: true, cameras: 1, width: 640, height: 480)));
    expect(find.byKey(const ValueKey('sense-camera-choice')), findsNothing);
    expect(find.text('Kamera görünümü · Kamera 1'), findsOneWidget);
    expect(find.text('640×480'), findsOneWidget);
  });

  testWidgets('Görüntü al is faded while there is no picture; the notice stands in for it', (tester) async {
    _window(tester, const Size(1280, 720));
    var took = 0, back = 0, retried = 0;
    await tester.pumpWidget(_app(const SenseCameraBarState(name: 'PC', ready: true),
        onTake: () => took++, onBack: () => back++, onRetry: () => retried++));
    expect(find.byKey(const ValueKey('sense-camera-notice')), findsOneWidget);
    expect(find.text('Kamera bulunamadı'), findsWidgets);
    expect(find.byKey(const ValueKey('sense-camera-chip-name')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('sense-camera-take')), warnIfMissed: false);
    expect(took, 0);
    await tester.tap(find.byKey(const ValueKey('sense-camera-notice-retry')));
    await tester.tap(find.byKey(const ValueKey('sense-camera-notice-back')));
    expect([retried, back], [1, 1]);
  });

  testWidgets('permission off and camera in use say it in the prototype words', (tester) async {
    _window(tester, const Size(1280, 720));
    await tester.pumpWidget(_app(const SenseCameraBarState(name: 'PC', problem: SenseCameraProblem.noAuth)));
    expect(find.text('Kamera yetkisi kapalı'), findsOneWidget);
    expect(find.textContaining('Panel › Bilgisayar ayrıntısı › Yetkiler › Kamera'), findsOneWidget);
    await tester.pumpWidget(_app(const SenseCameraBarState(name: 'PC', problem: SenseCameraProblem.busy)));
    expect(find.text('Kamera başka uygulamada'), findsOneWidget);
    expect(find.textContaining('O kapanınca otomatik açılır'), findsOneWidget);
    // No retry button without a retry handler.
    expect(find.byKey(const ValueKey('sense-camera-notice-retry')), findsNothing);
  });

  group('GÖR-B answer (PR #182)', () {
    test('view state: denied, busy, none, blocked and fps', () {
      expect(SenseCameraView.parse('{"view":true,"cam":"on","fps":30}'), const SenseCameraView(fps: 30));
      expect(SenseCameraView.parse('{"view":true,"cam":"off","fps":0}'), const SenseCameraView());
      expect(SenseCameraView.parse('{"view":true,"cam":"denied","fps":0}')!.problem, SenseCameraProblem.denied);
      expect(SenseCameraView.parse('{"view":true,"cam":"busy","fps":0}')!.problem, SenseCameraProblem.busy);
      expect(SenseCameraView.parse('{"view":true,"cam":"none","fps":0}')!.problem, SenseCameraProblem.noCamera);
      expect(SenseCameraView.parse('{"view":true,"cam":"blocked","fps":0}')!.problem, SenseCameraProblem.noAuth);
      expect(SenseCameraView.parse('{"view":true,"cam":"on","fps":-3}')!.fps, 0);
      // Not a camera view: the bars keep what the camera list says.
      for (final raw in ['', 'x', '{"error":"no_session"}', '{"error":"no_call"}', '{"me":"on","peer":"on"}']) {
        expect(SenseCameraView.parse(raw), isNull, reason: raw);
      }
    });

    test('size chip carries the fps', () {
      const base = SenseCameraBarState(name: 'PC', ready: true, cameras: 1);
      expect(base.sizeChip, isNull);
      expect(const SenseCameraBarState(name: 'PC', ready: true, cameras: 1, width: 1280, height: 720, fps: 30).sizeChip,
          '1280×720 · 30 fps');
      expect(const SenseCameraBarState(name: 'PC', ready: true, cameras: 1, fps: 15).sizeChip, '15 fps');
      expect(const SenseCameraBarState(name: 'PC', ready: true, cameras: 1, width: 640, height: 480).sizeChip, '640×480');
    });

    test("the core's problem wins over the camera list", () {
      expect(const SenseCameraBarState(name: 'PC', ready: true, cameras: 2, problem: SenseCameraProblem.denied).shownProblem,
          SenseCameraProblem.denied);
    });
  });

  testWidgets('real camera names, fps in the chip (GÖR-B)', (tester) async {
    _window(tester, const Size(1280, 720));
    await tester.pumpWidget(_app(_live));
    expect(find.text('Kamera görünümü · Logitech C920'), findsOneWidget);
    expect(find.text('1280×720 · 30 fps'), findsOneWidget);
    expect(find.text('Integrated Webcam'), findsOneWidget);
    expect(find.text('Logitech C920 · Doğrudan'), findsOneWidget);
  });

  testWidgets('Host camera permission off: "Kamera izni yok"', (tester) async {
    _window(tester, const Size(1280, 720));
    var back = 0;
    await tester.pumpWidget(_app(
        const SenseCameraBarState(name: 'PC', ready: true, cameras: 1, problem: SenseCameraProblem.denied),
        onBack: () => back++));
    expect(find.text('Kamera izni yok'), findsOneWidget);
    expect(find.textContaining('sistem ayarlarından kapalı'), findsOneWidget);
    expect(find.byKey(const ValueKey('sense-camera-chip-name')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('sense-camera-notice-back')));
    expect(back, 1);
  });

  testWidgets('camera view, live with names and fps', (tester) async {
    _window(tester, const Size(1280, 720));
    await tester.pumpWidget(_app(_live));
    await tester.pump();
    await expectLater(find.byKey(const Key('golden')), matchesGoldenFile(_golden('camera_view_live')));
  }, skip: _skip('camera_view_live'), tags: const ['golden']);

  testWidgets('camera view, Host permission off', (tester) async {
    _window(tester, const Size(1280, 720));
    await tester.pumpWidget(_app(
        const SenseCameraBarState(name: 'Giriş Salonu PC-2', ready: true, cameras: 1, problem: SenseCameraProblem.denied),
        onRetry: () {}));
    await tester.pump();
    await expectLater(find.byKey(const Key('golden')), matchesGoldenFile(_golden('camera_view_denied')));
  }, skip: _skip('camera_view_denied'), tags: const ['golden']);

  testWidgets('camera view, camera in use', (tester) async {
    _window(tester, const Size(1280, 720));
    await tester.pumpWidget(_app(
        const SenseCameraBarState(name: 'Giriş Salonu PC-2', ready: true, cameras: 1, problem: SenseCameraProblem.busy),
        onRetry: () {}));
    await tester.pump();
    await expectLater(find.byKey(const Key('golden')), matchesGoldenFile(_golden('camera_view_busy')));
  }, skip: _skip('camera_view_busy'), tags: const ['golden']);

  testWidgets('camera view, two cameras (1280 × 720, T9)', (tester) async {
    _window(tester, const Size(1280, 720));
    await tester.pumpWidget(_app(_two));
    await tester.pump();
    await expectLater(find.byKey(const Key('golden')), matchesGoldenFile(_golden('camera_view_two')));
  }, skip: _skip('camera_view_two'), tags: const ['golden']);

  testWidgets('camera view, connecting', (tester) async {
    _window(tester, const Size(1280, 720));
    await tester.pumpWidget(_app(const SenseCameraBarState(name: 'Giriş Salonu PC-2')));
    await tester.pump();
    await expectLater(find.byKey(const Key('golden')), matchesGoldenFile(_golden('camera_view_connecting')));
  }, skip: _skip('camera_view_connecting'), tags: const ['golden']);

  testWidgets('camera view, no camera', (tester) async {
    _window(tester, const Size(1280, 720));
    await tester.pumpWidget(_app(const SenseCameraBarState(name: 'Giriş Salonu PC-2', ready: true), onRetry: () {}));
    await tester.pump();
    await expectLater(find.byKey(const Key('golden')), matchesGoldenFile(_golden('camera_view_none')));
  }, skip: _skip('camera_view_none'), tags: const ['golden']);

  testWidgets('camera view, permission off', (tester) async {
    _window(tester, const Size(1280, 720));
    await tester.pumpWidget(
        _app(const SenseCameraBarState(name: 'Giriş Salonu PC-2', problem: SenseCameraProblem.noAuth)));
    await tester.pump();
    await expectLater(find.byKey(const Key('golden')), matchesGoldenFile(_golden('camera_view_noauth')));
  }, skip: _skip('camera_view_noauth'), tags: const ['golden']);
}
