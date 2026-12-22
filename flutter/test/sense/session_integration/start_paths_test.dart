// Sense Remote (S21): every way a session starts ends the same: the peer info comes, the page waits
// with its card, the first picture comes, the card goes, the core knows the picture size.
//   first connection · "Yeniden bağlan" (ended card) · silent retry after a drop ·
//   RustDesk's own restart round · through the relay · a second tab beside a live one.
// On a reconnect the page kept the old connection's flags: "waiting" was set only after an await
// (a picture that came meanwhile was lost for the page, black until the 4 s safety net), the size
// was not sent (the rect is the same) and the old body was drawn a second time inside the new one.
// The real RemotePage and models with a fake bridge and fake textures (no device).
import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show MethodChannel, StandardMessageCodec;
import 'package:flutter_hbb/common.dart' as common show isTest;
import 'package:flutter_hbb/common.dart' show MyTheme, SessionID;
import 'package:flutter_hbb/desktop/pages/remote_page.dart' show RemotePage;
import 'package:flutter_hbb/desktop/widgets/remote_toolbar.dart' show ToolbarState;
import 'package:flutter_hbb/desktop/widgets/tabbar_widget.dart';
import 'package:flutter_hbb/generated_bridge.dart';
import 'package:flutter_hbb/models/desktop_render_texture.dart';
import 'package:flutter_hbb/models/model.dart' show FFI;
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/sense/components/button.dart' show SenseButton;
import 'package:flutter_hbb/sense/screens/session/bar/sense_session_host.dart';
import 'package:flutter_hbb/sense/screens/session/lists/ffi_backend.dart' show SenseFfiSessionBackend;
import 'package:flutter_hbb/sense/screens/session/bar/session_popups.dart';
import 'package:flutter_hbb/sense/screens/session/layers/connect_cards.dart';
import 'package:flutter_hbb/sense/screens/session/layers/data/session_bridge.dart';
import 'package:flutter_hbb/sense/screens/session/layers/layer_controller.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';

import 'bind_defaults.g.dart';

class _FakeBind extends Fake implements RustdeskImpl {
  final sizes = <String>[];
  final reconnects = <bool>[];
  final ended = <String>[];

  @override
  Future<void> sessionSenseEndAll({required SessionID sessionId, dynamic hint}) async {
    ended.add(sessionId.toString());
  }

  @override
  Future<void> sessionClose({required SessionID sessionId, dynamic hint}) async {}

  @override
  Future<void> sessionReconnect(
      {required SessionID sessionId, required bool forceRelay, dynamic hint}) async {
    reconnects.add(forceRelay);
  }

  @override
  Future<void> sessionSetSize(
      {required SessionID sessionId,
      required int display,
      required int width,
      required int height,
      dynamic hint}) async {
    sizes.add('$display:${width}x$height');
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

Map<String, dynamic> _peerInfo() => {
      'name': 'peer_info',
      'username': 'user',
      'hostname': 'host',
      'platform': 'Windows',
      'sas_enabled': 'false',
      'displays': jsonEncode([
        {'x': 0, 'y': 0, 'width': 1920, 'height': 1080, 'cursor_embedded': 0}
      ]),
      'version': '1.4.3',
      'features': '{}',
      'current_display': '0',
      'resolutions': '[]',
      'platform_additions': '',
    };

void main() {
  late _FakeBind fake;

  TabInfo tab(DesktopTabController c, String id) => TabInfo(
        key: id,
        label: id,
        page: RemotePage(key: ValueKey(id), id: id, toolbarState: ToolbarState(), tabController: c),
      );

  Future<DesktopTabController> mountOne(WidgetTester tester, String id) async {
    fake = _FakeBind();
    SenseFfiSessionBackend.tabClosed(at: DateTime(2020)); // the tab the test before closed
    platformFFI.setBindingForTesting(fake);
    TextureModel.debugBackend = _FakeTextures();
    addTearDown(() => TextureModel.debugBackend = null);
    common.isTest = true;
    addTearDown(() => common.isTest = false);
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(const MethodChannel('texture_rgba_renderer'), (call) async => null);
    addTearDown(() => messenger.setMockMethodCallHandler(const MethodChannel('texture_rgba_renderer'), null));
    const wakelock = 'dev.flutter.pigeon.wakelock_plus_platform_interface.WakelockPlusApi.toggle';
    messenger.setMockMessageHandler(
        wakelock, (_) async => const StandardMessageCodec().encodeMessage(<Object?>[null]));
    addTearDown(() => messenger.setMockMessageHandler(wakelock, null));
    final controller = DesktopTabController(tabType: DesktopTabType.remoteScreen);
    controller.onRemoved = (_, __) {};
    Get.put<DesktopTabController>(controller); // closeConnection(id) finds the window's tabs here
    addTearDown(() => Get.delete<DesktopTabController>());
    controller.add(tab(controller, id));
    await tester.pumpWidget(MaterialApp(
      theme: MyTheme.darkTheme,
      home: Scaffold(body: SenseSessionTabFrame(controller: controller, child: _Pages(controller))),
    ));
    await tester.pump(const Duration(milliseconds: 100));
    return controller;
  }

  Future<void> close(WidgetTester tester, DesktopTabController controller, List<String> ids) async {
    controller.clear();
    await tester.pump(const Duration(milliseconds: 50));
    for (final id in ids) {
      SenseSessionPopups.remove(id);
    }
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
    await tester.pump(const Duration(seconds: 200));
  }

  /// The peer info of a new connection. What the core sends next is handled at once, so the page
  /// must be waiting before the handler gives way for the first time.
  Future<void> peerInfo(WidgetTester tester, FFI ffi, String step) async {
    fake.sizes.clear();
    unawaited(Future.sync(() => ffi.ffiModel.handlePeerInfo(_peerInfo(), ffi.id, false)));
    expect(ffi.ffiModel.waitForFirstImage.value, isTrue, reason: '$step: waiting, without an await before it');
    expect(ffi.ffiModel.pi.isSet.value, isTrue, reason: '$step: peer info set, without an await before it');
    expect(ffi.ffiModel.senseReconnecting, isFalse, reason: step);
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byKey(_cards), findsOneWidget, reason: '$step: one body while waiting');
    expect(find.byKey(_layers), findsOneWidget, reason: '$step: one body while waiting');
  }

  Future<void> image(WidgetTester tester, FFI ffi, String step) async {
    await tester.runAsync(() => ffi.onEvent2UIRgba());
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 1100));
    expect(ffi.ffiModel.waitForFirstImage.value, isFalse, reason: '$step: the picture came');
    expect(SenseConnectCards.find(ffi.id)?.card, isNull, reason: '$step: the card goes with the picture');
    expect(find.byKey(_cards), findsOneWidget, reason: '$step: the body is shown');
    expect(find.byKey(_layers), findsOneWidget, reason: '$step: the body is shown');
    expect(fake.sizes, contains('0:1920x1080'), reason: '$step: the core knows the picture size');
  }

  /// First connection up to the picture.
  Future<FFI> live(WidgetTester tester, String id) async {
    final ffi = Get.find<FFI>(tag: id);
    expect(SenseConnectCards.find(id)?.card, SenseConnectCard.connecting);
    await peerInfo(tester, ffi, 'first connection');
    expect(SenseConnectCards.find(id)?.card, SenseConnectCard.connecting,
        reason: '"Bağlanılıyor" stays until the picture');
    await image(tester, ffi, 'first connection');
    return ffi;
  }

  testWidgets('first connection', (tester) async {
    final c = await mountOne(tester, 'pathA');
    final ffi = await live(tester, 'pathA');
    expect(ffi.ffiModel.senseStartSerial, 0);
    expect(tester.takeException(), isNull);
    await close(tester, c, ['pathA']);
  });

  testWidgets('"Yeniden bağlan" on the ended card: a new start, picture and size again', (tester) async {
    final c = await mountOne(tester, 'pathB');
    final ffi = await live(tester, 'pathB');
    final layers = SenseLayerController.find('pathB')!;
    expect(layers.onMessage('error', 'Connection Error', 'Closed manually by the peer'), isTrue);
    layers.reconnectEnded();
    expect(fake.reconnects, [false]);
    expect(ffi.ffiModel.senseStartSerial, 1, reason: '"start in ghost mode" applies again');
    expect(ffi.ffiModel.senseReconnecting, isTrue);
    await tester.pump(const Duration(milliseconds: 1100));
    await peerInfo(tester, ffi, 'reconnect by hand');
    // The delay answers come before the picture: the ended card does not leave a black screen.
    ffi.qualityMonitorModel.data.probeAt = DateTime.now().add(const Duration(seconds: 1));
    layers.tick();
    expect(layers.ended, isNotNull, reason: 'the card stays up until the picture');
    await image(tester, ffi, 'reconnect by hand');
    expect(layers.ended, isNull, reason: 'the ended card goes with the picture');
    expect(tester.takeException(), isNull);
    await close(tester, c, ['pathB']);
  });

  testWidgets('silent retry after a drop', (tester) async {
    final c = await mountOne(tester, 'pathC');
    final ffi = await live(tester, 'pathC');
    SenseFfiLayerHost('pathC', ffi).retry();
    expect(fake.reconnects, [false]);
    expect(ffi.ffiModel.senseStartSerial, 0, reason: 'the same session: ghost mode as it was');
    await tester.pump(const Duration(milliseconds: 1100));
    await peerInfo(tester, ffi, 'after a drop');
    await image(tester, ffi, 'after a drop');
    expect(tester.takeException(), isNull);
    await close(tester, c, ['pathC']);
  });

  testWidgets('reconnect with the "Bağlanılıyor" card, direct and through the relay', (tester) async {
    final c = await mountOne(tester, 'pathD');
    final ffi = await live(tester, 'pathD');
    for (final relay in [false, true]) {
      fake.reconnects.clear();
      ffi.ffiModel.reconnect(ffi.dialogManager, ffi.sessionId, relay);
      expect(fake.reconnects, [relay]);
      await tester.pump(const Duration(milliseconds: 1100));
      await tester.pump(const Duration(milliseconds: 1100));
      expect(SenseConnectCards.find('pathD')?.card, SenseConnectCard.connecting,
          reason: 'relay=$relay: not taken down by the old connection\'s picture');
      await peerInfo(tester, ffi, 'relay=$relay');
      await image(tester, ffi, 'relay=$relay');
    }
    expect(tester.takeException(), isNull);
    await close(tester, c, ['pathD']);
  });

  testWidgets('a picture right after the peer info is not lost', (tester) async {
    final c = await mountOne(tester, 'pathE');
    final ffi = await live(tester, 'pathE');
    SenseFfiLayerHost('pathE', ffi).retry();
    await tester.runAsync(() async {
      final info = Future.sync(() => ffi.ffiModel.handlePeerInfo(_peerInfo(), ffi.id, false));
      final first = ffi.onEvent2UIRgba();
      await info;
      await first;
    });
    await tester.pump(const Duration(milliseconds: 100));
    expect(ffi.ffiModel.waitForFirstImage.value, isFalse,
        reason: 'the late "waiting" must not hide a picture that is already there');
    expect(find.byKey(_layers), findsOneWidget);
    expect(tester.takeException(), isNull);
    await close(tester, c, ['pathE']);
  });

  testWidgets('"Bitir" on a connecting tab ends only that one, a quick second press too (O4)', (tester) async {
    final c = await mountOne(tester, 'pathH');
    final first = await live(tester, 'pathH');
    final stray = <Object>[];
    await runZonedGuarded(() async {
      c.add(tab(c, 'pathI'));
      for (var i = 0; i < 4; i++) {
        await tester.pump(const Duration(milliseconds: 150));
      }
    }, (e, st) {
      if (!e.toString().contains('_overlayState is null')) stray.add(e);
    });
    final pending = Get.find<FFI>(tag: 'pathI');
    expect(pending.ffiModel.pi.isSet.value, isFalse, reason: 'still connecting');
    final end = find.byKey(const ValueKey('sense-bar-end'));
    // The card covers the page, not the bar's button: pressed through its callback.
    void press() => tester.widget<SenseButton>(end).onPressed!();
    press();
    await tester.pump(const Duration(milliseconds: 50));
    expect(fake.ended, [pending.sessionId.toString()], reason: 'the live session is not ended');
    expect(c.state.value.tabs.map((t) => t.key), ['pathH']);
    press();
    await tester.pump(const Duration(milliseconds: 50));
    expect(fake.ended, [pending.sessionId.toString()], reason: 'the next press was for the closed tab');
    expect(SenseLayerController.find('pathH')?.ended, isNull);
    expect(first.closed, isFalse);
    expect(stray, isEmpty);
    expect(tester.takeException(), isNull);
    await close(tester, c, ['pathH', 'pathI']);
  });

  testWidgets('a second tab beside a live session', (tester) async {
    final c = await mountOne(tester, 'pathF');
    final first = await live(tester, 'pathF');
    // A page built after the window exists asks for its "connecting" dialog before the fake window
    // has an overlay for it (remote_chain_test.dart); not what is tested here.
    final stray = <Object>[];
    await runZonedGuarded(() async {
      c.add(tab(c, 'pathG'));
      for (var i = 0; i < 4; i++) {
        await tester.pump(const Duration(milliseconds: 150));
      }
    }, (e, st) {
      if (!e.toString().contains('_overlayState is null')) stray.add(e);
    });
    final second = await live(tester, 'pathG');
    expect(second.ffiModel.waitForFirstImage.value, isFalse);
    expect(first.ffiModel.waitForFirstImage.value, isFalse, reason: 'the live session is not touched');
    expect(fake.reconnects, isEmpty);
    expect(stray, isEmpty);
    expect(tester.takeException(), isNull);
    await close(tester, c, ['pathF', 'pathG']);
  });
}
