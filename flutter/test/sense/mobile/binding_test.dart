// Sense Remote: the iPhone pages that bind the views to the app (#198), with a fake bridge and
// no device: the session page, the picture's place, the list page and the sign-out.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show MethodChannel, StandardMessageCodec, SystemChannels;
import 'package:flutter_hbb/common.dart' as common;
import 'package:flutter_hbb/common.dart' show SessionID, gFFI;
import 'package:flutter_hbb/common/hbbs/hbbs.dart' show DeviceGroupPayload;
import 'package:flutter_hbb/consts.dart' show kRemoteViewStyleAdaptive;
import 'package:flutter_hbb/desktop/widgets/remote_toolbar.dart' show ToolbarState;
import 'package:flutter_hbb/generated_bridge.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/models/peer_model.dart' show Peer;
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/models/state_model.dart' show stateGlobal;
import 'package:flutter_hbb/sense/mobile/mobile_home.dart';
import 'package:flutter_hbb/sense/mobile/mobile_ui.dart';
import 'package:flutter_hbb/sense/mobile/session/session_canvas.dart';
import 'package:flutter_hbb/sense/mobile/session/session_lists.dart';
import 'package:flutter_hbb/sense/mobile/session/session_page.dart';
import 'package:flutter_hbb/sense/screens/session/layers/data/session_hub.dart';
import 'package:flutter_hbb/sense/screens/session/layers/layer_controller.dart';
import 'package:flutter_hbb/sense/screens/session/lists/ffi_backend.dart' show SenseFfiSessionBackend;
import 'package:flutter_hbb/sense/sense.dart';
import 'package:flutter_hbb/sense/strings/mobile.dart';
import 'package:flutter_hbb/sense/strings/session.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import '../session_integration/bind_defaults.g.dart';
import 'support.dart';

class _FakeBind extends Fake implements RustdeskImpl {
  final log = <String>[];

  @override
  Future<void> sessionClose({required SessionID sessionId, dynamic hint}) async => log.add('close');

  @override
  String translate({required String name, required String locale, dynamic hint}) => name;

  @override
  Stream<EventToUI> sessionStart({required SessionID sessionId, required String id, dynamic hint}) {
    log.add('start:$id');
    return const Stream<EventToUI>.empty();
  }

  @override
  Future<String> mainHandleRelayId({required String id, dynamic hint}) async => id;

  @override
  Future<String?> sessionGetViewStyle({required SessionID sessionId, dynamic hint}) async => kRemoteViewStyleAdaptive;

  bool kept = false;

  @override
  Future<bool?> sessionGetRemember({required SessionID sessionId, dynamic hint}) async => kept;

  @override
  Future<void> mainSetLocalOption({required String key, required String value, dynamic hint}) async {
    options[key] = value;
    log.add('$key=$value');
  }

  final Map<String, String> options = {};

  @override
  String mainGetLocalOption({required String key, dynamic hint}) => options[key] ?? '';

  // The test sets the lists itself.
  @override
  bool isDisableGroupPanel({dynamic hint}) => true;

  @override
  dynamic noSuchMethod(Invocation invocation) {
    final name = invocation.memberName.toString().split('"')[1];
    if (name == 'mainGetConnectStatus') return Future<String>.value('{"status_num":0}');
    if (name == 'sessionAddSync' && invocation.namedArguments[#forceRelay] == true) log.add('relay');
    if (name == 'sessionLogin') log.add('login:remember=${invocation.namedArguments[#remember]}');
    if (name.toLowerCase() == 'sessionsend2fa') {
      log.add('2fa:trust=${invocation.namedArguments[#trustThisDevice]}');
      return Future<void>.value();
    }
    final make = kBindDefaults[name];
    if (make == null) throw UnimplementedError('fake bridge: $name');
    return make();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final bridge = _FakeBind();
  final wasMobile = common.isMobile;

  setUpAll(() async {
    common.isTest = true;
    common.isMobile = true;
    platformFFI.setBindingForTesting(bridge);
    await common.initGlobalFFI();
  });
  tearDownAll(() {
    common.isTest = false;
    common.isMobile = wasMobile;
  });

  setUp(() {
    bridge.log.clear();
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    for (final name in ['flutter_keyboard_visibility', 'texture_rgba_renderer']) {
      messenger.setMockMethodCallHandler(MethodChannel(name), (_) async => null);
    }
    // Answered at once: an unanswered call never ends in the fake clock.
    messenger.setMockMethodCallHandler(SystemChannels.platform, (_) async => null);
    messenger.setMockMessageHandler('dev.flutter.pigeon.wakelock_plus_platform_interface.WakelockPlusApi.toggle',
        (_) async => const StandardMessageCodec().encodeMessage(<Object?>[null]));
  });

  final nav = GlobalKey<NavigatorState>();

  Future<void> pumpApp(WidgetTester tester, Widget home) async {
    tester.view.physicalSize = const Size(393, 852);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: gFFI.ffiModel),
        ChangeNotifierProvider.value(value: gFFI.imageModel),
        ChangeNotifierProvider.value(value: gFFI.cursorModel),
        ChangeNotifierProvider.value(value: gFFI.canvasModel),
      ],
      child: MaterialApp(navigatorKey: nav, theme: senseTheme(), home: home),
    ));
    await tester.pump();
  }

  /// Lets the retries of the idle policy, the health queue and the like run out.
  Future<void> settle(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 200));
  }

  group('session page', () {
    testWidgets('background and return reach the connection; a held key is let go', (tester) async {
      await pumpApp(tester, const SizedBox());
      nav.currentState!.push(MaterialPageRoute<void>(
          builder: (_) => const SenseMobileSessionPage(id: 'peerA', name: 'Örnek PC')));
      await tester.pump(const Duration(seconds: 1));
      final layer = SenseLayerController.find('peerA')!;
      expect(layer.afterAway, isFalse);
      gFFI.inputModel.ctrl = true;
      final binding = tester.binding;
      for (final s in [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused]) {
        binding.handleAppLifecycleStateChanged(s);
      }
      expect(gFFI.inputModel.ctrl, isFalse);
      expect(layer.afterAway, isTrue);
      for (final s in [AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed]) {
        binding.handleAppLifecycleStateChanged(s);
      }
      await tester.pump(const Duration(seconds: 1));
      expect(layer.ended, isNull);
      nav.currentState!.pop();
      await tester.pump(const Duration(seconds: 1));
      await settle(tester);
    });

    testWidgets('closing lets go of everything', (tester) async {
      // ignore: invalid_use_of_protected_member
      bool heard() => gFFI.ffiModel.hasListeners;
      await tester.pumpWidget(const SizedBox());
      final before = heard();
      await pumpApp(tester, const SizedBox());
      nav.currentState!.push(MaterialPageRoute<void>(
          builder: (_) => const SenseMobileSessionPage(id: 'peerB', name: 'Örnek PC')));
      await tester.pump(const Duration(seconds: 1));
      expect(SenseSessionHub.hasConnect('peerB'), isTrue);
      expect(SenseSessionHub.hasLayers('peerB'), isTrue);
      nav.currentState!.pop();
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      await tester.pump();
      expect(SenseSessionHub.hasConnect('peerB'), isFalse);
      expect(SenseSessionHub.hasLayers('peerB'), isFalse);
      expect(SenseLayerController.find('peerB'), isNull);
      expect(gFFI.canvasModel.senseViewRect, isNull);
      expect(bridge.log, contains('close'));
      await settle(tester);
      expect(heard(), before);
    });

    testWidgets('a computer opened while the last page slides out waits for it', (tester) async {
      await pumpApp(tester, const SizedBox());
      senseOpenMobileSession(nav.currentContext!, id: 'peerC', name: 'Örnek PC');
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(seconds: 1)); // the page has slid in
      expect(bridge.log, ['start:peerC']);
      nav.currentState!.pop();
      await tester.pump();
      senseOpenMobileSession(nav.currentContext!, id: 'peerD', name: 'Örnek PC');
      await tester.pump(const Duration(milliseconds: 50));
      expect(bridge.log, isNot(contains('start:peerD')));
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
      final start = bridge.log.indexOf('start:peerD');
      expect(start, greaterThan(bridge.log.indexOf('close')));
      expect(bridge.log.sublist(start), isNot(contains('close')));
      nav.currentState!.pop();
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
      await settle(tester);
    });

    testWidgets('over the relay when asked for', (tester) async {
      await pumpApp(tester, const SizedBox());
      senseOpenMobileSession(nav.currentContext!, id: 'peerF', name: 'Örnek PC', relay: true);
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(bridge.log, ['relay', 'start:peerF']);
      nav.currentState!.pop();
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
      await settle(tester);
    });

    testWidgets('the desktop lists work over the session of the phone', (tester) async {
      final bar = stateGlobal.senseBarHeight.value;
      final b = SenseFfiSessionBackend(
          ffi: gFFI, toolbarState: ToolbarState(), contextOf: () => nav.currentContext!, phone: true);
      await pumpApp(
          tester,
          SenseMobileViewSheet(
              name: 'Örnek PC', backend: b, direct: false, onDirect: null, notify: (_) {}, onClose: () {}));
      expect(find.text(SenseSessionStrings.refresh), findsOneWidget);
      await pumpApp(
          tester,
          SenseMobileActionsSheet(
              name: 'Örnek PC',
              backend: b,
              ghostOn: false,
              ghostNote: null,
              onGhost: null,
              onNote: (_) => false,
              notify: (_) {},
              onClose: () {}));
      expect(find.text(SenseSessionStrings.note), findsOneWidget);
      expect(stateGlobal.senseBarHeight.value, bar, reason: 'no desktop bar over the picture');
      await tester.pumpWidget(const SizedBox());
      b.dispose();
    });

    test('the person decides about the password, the phone is never trusted', () async {
      final host = SensePhoneConnectHost('peerE', gFFI);
      host.login('örnek-parola', true);
      host.login('örnek-parola', false);
      host.send2fa('123456', true);
      expect(bridge.log, ['login:remember=true', 'login:remember=false', '2fa:trust=false']);
      expect(host.trustAvailable, isFalse);
      bridge.kept = true;
      addTearDown(() => bridge.kept = false);
      expect(await host.remembered(), isTrue);
    });

    test('signing out forgets the passwords, before and after', () async {
      const forget = 'sense-forget-computer-passwords=Y';
      await senseMobileSignOut(() async => bridge.log.add('out:$senseMobileSigningOut'));
      expect(bridge.log, [forget, 'out:true', forget]);
      expect(senseMobileSigningOut, isFalse);
      bridge.log.clear();
      await expectLater(senseMobileSignOut(() async => throw StateError('x')), throwsStateError);
      expect(bridge.log, [forget, forget]);
      expect(senseMobileSigningOut, isFalse);
    });

    test('another account does not get the passwords of the one before', () async {
      const forget = 'sense-forget-computer-passwords=Y';
      addTearDown(bridge.options.clear);
      await senseMobilePasswordsOf('ayse');
      bridge.log.clear();
      await senseMobilePasswordsOf('ayse');
      await senseMobilePasswordsOf('');
      expect(bridge.log, isEmpty);
      await senseMobilePasswordsOf('mehmet');
      expect(bridge.log, [forget, '$kSensePasswordsOfKey=mehmet']);
    });
  });

  group('picture', () {
    const upright = Rect.fromLTWH(0, 115, 393, 221);
    CanvasModel canvas() => gFFI.canvasModel;

    Future<void> withImage(WidgetTester tester) async {
      await tester.runAsync(() async {
        await gFFI.imageModel.update(await createTestImage(width: 1920, height: 1080));
        await senseMobileFitCanvas(canvas(), upright);
      });
      addTearDown(() {
        gFFI.imageModel.clearImage();
        canvas().senseViewRect = null;
      });
    }

    testWidgets('the canvas has the size of its place, else the stock size', (tester) async {
      tester.view.physicalSize = const Size(393, 852);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      canvas().senseViewRect = null;
      final stock = canvas().getSize();
      canvas().senseViewRect = upright;
      expect(canvas().getSize(), upright.size);
      canvas().senseViewRect = null;
      expect(canvas().getSize(), stock);
      expect(stock, isNot(upright.size));
    });

    testWidgets('a pinch keeps the point under the fingers; on the pad the middle', (tester) async {
      await withImage(tester);
      final c = canvas();
      Offset under(Offset p) => Offset((p.dx - c.x) / c.scale, (p.dy - c.y) / c.scale);
      for (final (finger, local) in [
        (const Offset(100, 165), const Offset(100, 50)),
        (const Offset(200, 600), upright.size.center(Offset.zero)),
      ]) {
        final was = under(local);
        final scale = c.scale;
        c.updateScale(1.3, finger);
        expect(c.scale, greaterThan(scale));
        expect((under(local) - was).distance, lessThan(.01), reason: '$finger');
      }
    });

    testWidgets('the keyboard keeps the zoom and the middle; turning the phone fits again', (tester) async {
      await withImage(tester);
      final c = canvas();
      final fit = c.scale;
      c.updateScale(2, upright.center);
      final zoom = c.scale;
      expect(zoom, greaterThan(fit * 1.5));
      double middle(double h) => (h / 2 - c.y) / c.scale;
      final was = middle(221);
      const small = Rect.fromLTWH(0, 115, 393, 120);
      await tester.runAsync(() => senseMobileFitCanvas(c, small));
      expect(c.scale, zoom);
      expect(middle(120), closeTo(was, .01));
      await tester.runAsync(() => senseMobileFitCanvas(c, upright));
      expect(c.scale, zoom);
      expect(middle(221), closeTo(was, .01));
      const side = Rect.fromLTWH(0, 0, 852, 393);
      await tester.runAsync(() => senseMobileFitCanvas(c, side));
      expect(c.scale, closeTo(c.viewStyle.scale, .0001));
    });

    // The finger's own path (onOneFingerPanStart) is always "touch mode" on a desktop test machine.
    testWidgets('a cursor out of sight comes back into the zoomed picture', (tester) async {
      await withImage(tester);
      final c = canvas();
      final cursor = gFFI.cursorModel;
      c.updateScale(2, upright.center);
      c.update(-250, -120, c.scale); // the cursor at 0,0 is out of sight
      expect(cursor.getVisibleRect().contains(cursor.offset), isFalse);
      const screen = Size(393, 852);
      final middle = c.senseMiddle(screen);
      expect(await cursor.move(middle.dx, middle.dy), isTrue);
      expect(cursor.getVisibleRect().contains(cursor.offset), isTrue);
      c.senseViewRect = null;
      expect(c.senseMiddle(screen), const Offset(196.5, 426), reason: 'stock: the middle of the screen');
    });
  });

  group('home', () {
    Peer pc(String id, String name) =>
        Peer.fromJson({'id': id, 'hostname': name, 'platform': 'Windows', 'device_group_name': 'Örnek Müze'})
          ..online = true;

    void fill() {
      gFFI.groupModel
        ..initialized = true
        ..deviceGroups.value = [DeviceGroupPayload.fromJson({'name': 'Örnek Müze'})]
        ..peers.value = [pc('482913207', 'Media server A'), pc('482913208', 'Galeri kioskı')];
    }

    testWidgets('a computer that leaves the list cannot be connected to', (tester) async {
      gFFI.userModel.userName.value = 'ornek';
      addTearDown(() => gFFI.userModel.userName.value = '');
      fill();
      await pumpApp(tester, const SenseMobileHome());
      await tester.tap(find.byKey(const Key('sense-m-pc-482913207')));
      await tester.pump(const Duration(seconds: 1));
      SenseMobileButton connect() => tester.widget(find.byKey(const Key('sense-m-connect')));
      expect(find.text(SenseMobileStrings.gone), findsNothing);
      gFFI.groupModel.peers.removeAt(0);
      await tester.pump();
      expect(find.text(SenseMobileStrings.gone), findsOneWidget);
      expect(connect().onTap, isNull);
      await settle(tester);
    });

    testWidgets('a list that comes after the sign-out is dropped', (tester) async {
      gFFI.userModel.userName.value = '';
      await gFFI.groupModel.reset();
      await pumpApp(tester, const SenseMobileHome());
      expect(find.byKey(const Key('sense-m-login')), findsOneWidget);
      fill();
      await tester.pump();
      expect(gFFI.groupModel.peers, isEmpty);
      expect(gFFI.groupModel.deviceGroups, isEmpty);
      await settle(tester);
    });
  });
}
