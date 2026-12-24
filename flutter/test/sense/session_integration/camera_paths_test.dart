// Sense Remote (S22): the camera window ("Kamerayı görüntüle") from the first picture to a drop and
// back. It has no session layers, so the connecting card carries everything:
//   the old body is not drawn a second time under the card · a connection that drops is said on
//   the card · "Yeniden dene" of the camera notice shows the card · one retry, not two.
// The real ViewCameraPage and models with a fake bridge and fake textures (no device).
import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show MethodChannel, StandardMessageCodec;
import 'package:flutter_hbb/common.dart' as common show isTest;
import 'package:flutter_hbb/common.dart' show MyTheme, SessionID;
import 'package:flutter_hbb/desktop/pages/view_camera_page.dart' show ViewCameraPage;
import 'package:flutter_hbb/desktop/widgets/remote_toolbar.dart' show ToolbarState;
import 'package:flutter_hbb/desktop/widgets/tabbar_widget.dart';
import 'package:flutter_hbb/generated_bridge.dart';
import 'package:flutter_hbb/models/desktop_render_texture.dart';
import 'package:flutter_hbb/models/model.dart' show FFI;
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/sense/screens/camera/sense_camera_frame.dart';
import 'package:flutter_hbb/sense/screens/session/layers/connect_cards.dart';
import 'package:flutter_hbb/sense/screens/session/layers/layer_strings.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';

import 'bind_defaults.g.dart';

class _FakeBind extends Fake implements RustdeskImpl {
  final reconnects = <bool>[];

  /// Answer of `session_sense_cam_state`.
  String cam = '';

  @override
  String sessionSenseCamState({required SessionID sessionId, dynamic hint}) => cam;

  @override
  Future<void> sessionReconnect(
      {required SessionID sessionId, required bool forceRelay, dynamic hint}) async {
    reconnects.add(forceRelay);
  }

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

class _FakeTextures implements SenseTextureBackend {
  int _key = 1;
  @override
  int nextRgbaKey() => _key++;
  @override
  Future<int> createRgba(int key) async => key + 1000;
  @override
  Future<int> rgbaPtr(int key) async => key * 10;
  @override
  Future<void> closeRgba(int key) async {}
  @override
  void bindRgba(SessionID sessionId, int display, int ptr) {}
  @override
  bool get gpuSupported => false;
  @override
  Future<int?> createGpu() async => null;
  @override
  Future<int?> gpuOutput(int id) async => null;
  @override
  Future<void> closeGpu(int id) async {}
  @override
  void bindGpu(SessionID sessionId, int display, int output) {}
}

const _cards = ValueKey('sense-connect-cards');
const _notice = ValueKey('sense-camera-notice');
const _connecting = ValueKey('sense-connect-connecting');

Map<String, dynamic> _peerInfo() => {
      'name': 'peer_info',
      'username': 'user',
      'hostname': 'host',
      'platform': 'Windows',
      'sas_enabled': 'false',
      'displays': jsonEncode([
        {'x': 0, 'y': 0, 'width': 1280, 'height': 720, 'cursor_embedded': 0}
      ]),
      'version': '1.4.3',
      'features': '{}',
      'current_display': '0',
      'resolutions': '[]',
      'platform_additions': '',
    };

void main() {
  late _FakeBind fake;
  late DesktopTabController tabs;

  Future<FFI> mount(WidgetTester tester, String id) async {
    fake = _FakeBind();
    platformFFI.setBindingForTesting(fake);
    TextureModel.debugBackend = _FakeTextures();
    addTearDown(() => TextureModel.debugBackend = null);
    common.isTest = true;
    addTearDown(() => common.isTest = false);
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    for (final name in ['texture_rgba_renderer', 'mixin.one/flutter_multi_window']) {
      messenger.setMockMethodCallHandler(MethodChannel(name), (call) async => null);
      addTearDown(() => messenger.setMockMethodCallHandler(MethodChannel(name), null));
    }
    const wakelock = 'dev.flutter.pigeon.wakelock_plus_platform_interface.WakelockPlusApi.toggle';
    messenger.setMockMessageHandler(
        wakelock, (_) async => const StandardMessageCodec().encodeMessage(<Object?>[null]));
    addTearDown(() => messenger.setMockMessageHandler(wakelock, null));
    tabs = DesktopTabController(tabType: DesktopTabType.viewCamera)..onRemoved = (_, __) {};
    Get.put<DesktopTabController>(tabs);
    addTearDown(() => Get.delete<DesktopTabController>());
    final page = ViewCameraPage(key: ValueKey(id), id: id, toolbarState: ToolbarState(), tabController: tabs);
    tabs.add(TabInfo(key: id, label: id, page: page));
    await tester.pumpWidget(MaterialApp(
      theme: MyTheme.darkTheme,
      home: Scaffold(
        body: SenseCameraTabFrame(
          controller: tabs,
          child: Obx(() => PageView(
                controller: tabs.state.value.pageController,
                physics: const NeverScrollableScrollPhysics(),
                children: tabs.state.value.tabs.map((v) => v.page).toList(),
              )),
        ),
      ),
    ));
    await tester.pump(const Duration(milliseconds: 100));
    return page.ffi;
  }

  Future<void> close(WidgetTester tester) async {
    tabs.clear();
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
    await tester.pump(const Duration(seconds: 200));
  }

  Future<void> peerInfo(WidgetTester tester, FFI ffi) async {
    unawaited(Future.sync(() => ffi.ffiModel.handlePeerInfo(_peerInfo(), ffi.id, false)));
    expect(ffi.ffiModel.waitForFirstImage.value, isTrue);
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byKey(_cards), findsOneWidget, reason: 'one body while waiting, not the old one under it');
  }

  Future<void> image(WidgetTester tester, FFI ffi) async {
    await tester.runAsync(() => ffi.onEvent2UIRgba());
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 1100));
    expect(ffi.ffiModel.waitForFirstImage.value, isFalse);
    expect(SenseConnectCards.find(ffi.id)?.card, isNull, reason: 'the card goes with the picture');
    expect(find.byKey(_cards), findsOneWidget);
  }

  void drop(FFI ffi, {bool hasRetry = false}) => ffi.ffiModel.handleMsgBox({
        'type': 'error',
        'title': 'Connection Error',
        'text': 'Reset by the peer',
        'link': '',
        'hasRetry': hasRetry ? 'true' : '',
      }, ffi.sessionId, ffi.id);

  testWidgets('a drop is said on the card; connected again there is one body', (tester) async {
    final ffi = await mount(tester, 'camA');
    await peerInfo(tester, ffi);
    await image(tester, ffi);
    final stock = SenseConnectCards.stockDialogs;
    drop(ffi, hasRetry: true);
    await tester.pump(const Duration(milliseconds: 50));
    expect(SenseConnectCards.stockDialogs, stock, reason: 'no RustDesk box');
    expect(find.text(SenseLayerStrings.lostTitle), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 1100));
    expect(fake.reconnects, [false], reason: 'RustDesk\'s own retry goes on from the card');
    expect(SenseConnectCards.find('camA')?.card, SenseConnectCard.connecting);
    await peerInfo(tester, ffi);
    await image(tester, ffi);
    expect(tester.takeException(), isNull);
    await close(tester);
  });

  testWidgets('"Yeniden dene" of the notice shows "Bağlanılıyor"; refused again the notice is back',
      (tester) async {
    final ffi = await mount(tester, 'camB');
    fake.cam = '{"view":true,"cam":"denied"}';
    await peerInfo(tester, ffi);
    await tester.pump(const Duration(milliseconds: 1100));
    expect(find.byKey(_notice), findsOneWidget, reason: 'no picture will come: the notice says why');
    await tester.tap(find.byKey(const ValueKey('sense-camera-notice-retry')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(fake.reconnects, [false]);
    expect(find.byKey(_notice), findsNothing);
    expect(find.byKey(_connecting), findsOneWidget);
    // The new try fails before the computer answers: its card is seen too.
    drop(ffi);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.byKey(_notice), findsNothing);
    expect(find.byKey(const Key('sense-connect-retry')), findsOneWidget);
    await peerInfo(tester, ffi);
    SenseConnectCards.find('camB')!.showConnecting();
    await tester.pump(const Duration(milliseconds: 1100));
    expect(find.byKey(_notice), findsOneWidget);
    expect(tester.takeException(), isNull);
    await close(tester);
  });

  testWidgets('"Yeniden dene" before the count ran out: the waiting retry does not connect again',
      (tester) async {
    final ffi = await mount(tester, 'camC');
    await peerInfo(tester, ffi);
    await image(tester, ffi);
    ffi.ffiModel.showMsgBox(ffi.sessionId, 'error', 'Connection Error', 'something', '', true, ffi.dialogManager);
    await tester.pump(const Duration(milliseconds: 50));
    ffi.ffiModel.reconnect(ffi.dialogManager, ffi.sessionId, false);
    await tester.pump(const Duration(seconds: 3));
    expect(fake.reconnects, [false]);
    expect(tester.takeException(), isNull);
    await close(tester);
  });
}
