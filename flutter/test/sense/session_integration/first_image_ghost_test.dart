// Sense Remote (S19, black first picture): with "start in ghost mode" the ghost is turned on
// at the very first image, so the privacy-mode toggle time is inside its 3 s when the page first
// shows the picture. The stock page then kept the waiting phase's BlockableOverlayState, whose
// GlobalKey moved the waiting `emptyOverlay()` (a transparent box) up as the body: the picture,
// the connecting cards and the session layers were never in the tree, a black page until a
// display or resolution change rebuilt it. The real RemotePage with a fake bridge (no device).
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show MethodChannel, StandardMessageCodec;
import 'package:flutter_hbb/common.dart' as common show isTest;
import 'package:flutter_hbb/common.dart' show MyTheme, SessionID;
import 'package:flutter_hbb/common/widgets/toolbar.dart' show togglePrivacyModeTime;
import 'package:flutter_hbb/desktop/pages/remote_page.dart' show RemotePage;
import 'package:flutter_hbb/desktop/widgets/remote_toolbar.dart' show ToolbarState;
import 'package:flutter_hbb/desktop/widgets/tabbar_widget.dart';
import 'package:flutter_hbb/generated_bridge.dart';
import 'package:flutter_hbb/models/model.dart' show FFI;
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/sense/screens/session/bar/sense_session_host.dart';
import 'package:flutter_hbb/sense/screens/session/bar/session_popups.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';

import 'bind_defaults.g.dart';

class _FakeBind extends Fake implements RustdeskImpl {
  @override
  Future<void> sessionClose({required SessionID sessionId, dynamic hint}) async {}

  @override
  String translate({required String name, required String locale, dynamic hint}) => name;

  @override
  Stream<EventToUI> sessionStart({required SessionID sessionId, required String id, dynamic hint}) =>
      const Stream<EventToUI>.empty();

  @override
  dynamic noSuchMethod(Invocation invocation) {
    final name = invocation.memberName.toString().split('"')[1];
    if (name == 'mainGetConnectStatus') return Future<String>.value('{"status_num":0}');
    final make = kBindDefaults[name];
    if (make == null) throw UnimplementedError('fake bridge: $name');
    return make();
  }
}

/// The page view of DesktopTab, as in remote_chain_test.dart.
class _Pages extends StatelessWidget {
  const _Pages(this.controller);
  final DesktopTabController controller;

  @override
  Widget build(BuildContext context) {
    final state = controller.state;
    return Obx(() => PageView(
          controller: state.value.pageController,
          physics: const NeverScrollableScrollPhysics(),
          children: state.value.tabs.map((v) => v.page).toList(),
        ));
  }
}

const _cards = ValueKey('sense-connect-cards');
const _layers = ValueKey('sense-session-layers');

void main() {
  Future<DesktopTabController> mountOne(WidgetTester tester, String id) async {
    platformFFI.setBindingForTesting(_FakeBind());
    common.isTest = true;
    addTearDown(() => common.isTest = false);
    final oldToggle = togglePrivacyModeTime;
    addTearDown(() => togglePrivacyModeTime = oldToggle);
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('texture_rgba_renderer'), (call) async => null);
    addTearDown(() => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('texture_rgba_renderer'), null));
    // The picture keeps the screen awake (WakelockManager): answer the plugin's channel.
    const wakelock = 'dev.flutter.pigeon.wakelock_plus_platform_interface.WakelockPlusApi.toggle';
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMessageHandler(
        wakelock, (_) async => const StandardMessageCodec().encodeMessage(<Object?>[null]));
    addTearDown(() => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMessageHandler(wakelock, null));
    final controller = DesktopTabController(tabType: DesktopTabType.remoteScreen);
    controller.add(TabInfo(
      key: id,
      label: id,
      page: RemotePage(
        key: ValueKey(id),
        id: id,
        toolbarState: ToolbarState(),
        tabController: controller,
      ),
    ));
    await tester.pumpWidget(MaterialApp(
      theme: MyTheme.darkTheme,
      home: Scaffold(
        body: SenseSessionTabFrame(controller: controller, child: _Pages(controller)),
      ),
    ));
    await tester.pump(const Duration(milliseconds: 100));
    return controller;
  }

  Future<void> close(WidgetTester tester, DesktopTabController controller, String id) async {
    controller.clear();
    await tester.pump(const Duration(milliseconds: 50));
    SenseSessionPopups.remove(id);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
    // The orphan grace (10 s) and the idle policy load (5 retries, 30 s apart, no panel in the
    // test) leave timers: let them run out.
    await tester.pump(const Duration(seconds: 200));
  }

  /// Peer info came, the picture not yet: the waiting phase with its `emptyOverlay()`.
  Future<FFI> waitingPhase(WidgetTester tester, String id) async {
    final ffi = Get.find<FFI>(tag: id);
    ffi.ffiModel.pi.isSet.value = true;
    await tester.pump(const Duration(milliseconds: 100));
    expect(ffi.ffiModel.waitForFirstImage.value, isTrue);
    expect(find.byKey(_cards), findsOneWidget, reason: 'cards while waiting for the picture');
    return ffi;
  }

  /// The first image arrives through the model's own path (`onEvent2UIRgba`); [ghost]: privacy
  /// mode toggled the moment `waitForFirstImage` turns false, as the `ever` worker of
  /// `_autoGhostOnImage` does ("start in ghost mode"), before the page builds again.
  Future<void> firstImage(WidgetTester tester, FFI ffi, {required bool ghost}) async {
    final worker = ever<bool>(ffi.ffiModel.waitForFirstImage, (waiting) {
      if (!waiting && ghost) togglePrivacyModeTime = DateTime.now();
    });
    await tester.runAsync(() => ffi.onEvent2UIRgba());
    worker.dispose();
    expect(ffi.ffiModel.waitForFirstImage.value, isFalse);
    if (ghost) {
      expect(DateTime.now().difference(togglePrivacyModeTime), lessThan(const Duration(seconds: 3)),
          reason: 'the page builds inside the 3 s of the ghost toggle');
    }
    await tester.pump(const Duration(milliseconds: 100));
  }

  void expectBodyShown(String step) {
    expect(find.byKey(_cards), findsOneWidget,
        reason: '$step: the body (picture, cards) must be in the tree, not the waiting overlay');
    expect(find.byKey(_layers), findsOneWidget, reason: '$step: session layers in the tree');
  }

  testWidgets('ghost on at the first picture: the body is shown (S19 black first picture)',
      (tester) async {
    const id = 'peerG';
    final controller = await mountOne(tester, id);
    final ffi = await waitingPhase(tester, id);
    await firstImage(tester, ffi, ghost: true);
    expectBodyShown('first picture');

    // Reconnect: waiting again, then the picture with the ghost turned on again.
    ffi.ffiModel.waitForFirstImage.value = true;
    await tester.pump(const Duration(milliseconds: 100));
    await firstImage(tester, ffi, ghost: true);
    expectBodyShown('after reconnecting');

    expect(tester.takeException(), isNull);
    await close(tester, controller, id);
  });

  testWidgets('no ghost at the first picture: the body is shown (stock path)', (tester) async {
    const id = 'peerN';
    final controller = await mountOne(tester, id);
    final ffi = await waitingPhase(tester, id);
    await firstImage(tester, ffi, ghost: false);
    expectBodyShown('first picture');
    expect(tester.takeException(), isNull);
    await close(tester, controller, id);
  });
}
