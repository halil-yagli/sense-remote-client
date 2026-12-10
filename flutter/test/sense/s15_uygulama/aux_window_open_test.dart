// Sense Remote (Sürüm 15, #200, #201): the Sense side windows (terminal, files, TCP tunnel)
// open without a Flutter error and their page gets the window's height; the windows that draw
// RustDesk's own tab bar (main window, remote screen, camera) keep drawing it without an error.
//
// The bug: the Sense side windows draw their own bar and pass `showTabBar: false` to RustDesk's
// `DesktopTab`. Its tab bar `Obx` then short-circuited before reading any observable, GetX threw
// "improper use of a GetX" on every build, and in a release build the error box took the whole
// height of the window's column: the terminal had no size (the Host's "Yetkin yok" card was not
// seen) and the remote file list, though read, was not on screen. The camera window passes
// `showTabBar: true` and was not affected.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common.dart' show MyTheme;
import 'package:flutter_hbb/desktop/widgets/tabbar_widget.dart';
import 'package:flutter_hbb/generated_bridge.dart';
import 'package:flutter_hbb/main.dart' show kWindowId;
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/sense/screens/session/layers/connect_cards.dart';
import 'package:flutter_hbb/sense/strings/connect.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:visibility_detector/visibility_detector.dart';

/// What RustDesk's tab bar asks the bridge while it is drawn.
class _Binding extends Fake implements RustdeskImpl {
  @override
  bool isIncomingOnly({dynamic hint}) => false;

  @override
  int getDoubleClickTime({dynamic hint}) => 500;

  @override
  String translate({required String name, required String locale, dynamic hint}) => name;
}

/// The page of the one tab: says the height it got.
class _Page extends StatelessWidget {
  const _Page(this.onHeight);

  final ValueChanged<double> onHeight;

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, c) {
        onHeight(c.maxHeight);
        return const SizedBox.expand(key: Key('aux-page'));
      });
}

void main() {
  // `DesktopTab` asks its window whether it is maximized 500 ms after it starts.
  const multiWindow = ['mixin.one/flutter_multi_window', 'mixin.one/flutter_multi_window_channel'];
  setUp(() {
    kWindowId = 1;
    platformFFI.setBindingForTesting(_Binding());
    VisibilityDetectorController.instance.updateInterval = Duration.zero;
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    for (final name in multiWindow) {
      messenger.setMockMethodCallHandler(MethodChannel(name), (call) async => false);
    }
    messenger.setMockMethodCallHandler(const MethodChannel('window_manager'), (call) async => false);
  });
  tearDown(() {
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    for (final name in [...multiWindow, 'window_manager']) {
      messenger.setMockMethodCallHandler(MethodChannel(name), null);
    }
  });

  /// Draws one `DesktopTab` with one tab at 1280×720 and returns the page height and the
  /// Flutter errors of the build.
  Future<(double?, List<String>)> open(WidgetTester tester, DesktopTabType type, {required bool showTabBar}) async {
    await tester.binding.setSurfaceSize(const Size(1280, 720));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final errors = <String>[];
    final before = FlutterError.onError;
    FlutterError.onError = (d) => errors.add(d.exceptionAsString());
    addTearDown(() => FlutterError.onError = before);

    double? height;
    final controller = DesktopTabController(tabType: type);
    controller.add(TabInfo(key: 'peer_1', label: 'peer', page: _Page((h) => height = h)));
    await tester.pumpWidget(MaterialApp(
      theme: MyTheme.darkTheme,
      home: Scaffold(
        body: DesktopTab(
          controller: controller,
          showTabBar: showTabBar,
          showLogo: false,
          labelGetter: (key) => RxString(key),
        ),
      ),
    ));
    await tester.pump(const Duration(milliseconds: 600));
    FlutterError.onError = before;
    final thrown = tester.takeException();
    if (thrown != null) errors.add('$thrown');
    expect(find.byType(ErrorWidget), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 600));
    return (height, errors);
  }

  group('no permission card', () {
    test('a computer\'s own permission is named as on the panel', () {
      for (final (kind, permission) in const [
        (SenseConnectKind.terminal, 'Terminal'),
        (SenseConnectKind.tunnel, 'Tünel'),
        (SenseConnectKind.file, 'Dosya aktarımı'),
        (SenseConnectKind.camera, 'Kamera'),
      ]) {
        final body = senseNoPermissionBody(kind, 'Slayer', policy: true);
        expect(body, contains('"$permission" izni kapalı'), reason: kind.name);
        expect(body, contains('"$permission" iznini açtır'), reason: kind.name);
        expect(body, startsWith('Slayer için'), reason: kind.name);
      }
    });

    test('the screen and "Incoming only" keep the general text', () {
      expect(senseNoPermissionBody(SenseConnectKind.screen, 'Slayer', policy: true),
          SenseConnectStrings.noPermissionBody);
      expect(senseNoPermissionBody(SenseConnectKind.terminal, 'Slayer', policy: false),
          SenseConnectStrings.noPermissionBody);
    });

    test('only "No permission of …" is the computer\'s permission', () {
      expect(senseNoPermissionIsPolicy('No permission of terminal'), isTrue);
      expect(senseNoPermissionIsPolicy('No permission of IP tunneling'), isTrue);
      expect(senseNoPermissionIsPolicy('No permission of file transfer'), isTrue);
      expect(senseNoPermissionIsPolicy('Incoming only mode'), isFalse);
    });
  });

  // The Sense frames (terminal_window.dart, aux_tab_window.dart) draw their own bar.
  for (final type in const [
    DesktopTabType.terminal,
    DesktopTabType.fileTransfer,
    DesktopTabType.portForward,
  ]) {
    testWidgets('${type.name} (Sense frame): opens without a Flutter error, the page has the height',
        (tester) async {
      final (height, errors) = await open(tester, type, showTabBar: false);
      expect(errors, isEmpty);
      expect(height, isNotNull);
      expect(height!, greaterThan(600));
    });
  }

  // Working windows that keep RustDesk's tab bar: unchanged.
  for (final type in const [
    DesktopTabType.main,
    DesktopTabType.remoteScreen,
    DesktopTabType.viewCamera,
  ]) {
    testWidgets('${type.name} (tab bar): draws its tab bar without a Flutter error', (tester) async {
      final (height, errors) = await open(tester, type, showTabBar: true);
      expect(errors, isEmpty);
      expect(height, isNotNull);
      // The tab bar takes its row; the page gets the rest.
      expect(height!, greaterThan(600));
      expect(height, lessThan(720));
    });
  }
}
