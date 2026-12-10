// Sense Remote (Sürüm 15, #200, #201): a side window (terminal, files, TCP tunnel, camera)
// opens without a Flutter error and its page gets the window's height.
//
// The bug: the Sense side windows draw their own bar and pass `showTabBar: false` to RustDesk's
// `DesktopTab`. Its tab bar `Obx` then short-circuited before reading any observable, GetX threw
// "improper use of a GetX" on every build, and in a release build the error box took the whole
// height of the window's column: the terminal had no size (no prompt, no typing, the "Yetkin
// yok" card invisible) and the remote file list, though read, was not on screen.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/desktop/widgets/tabbar_widget.dart';
import 'package:flutter_hbb/main.dart' show kWindowId;
import 'package:flutter_hbb/sense/screens/session/layers/connect_cards.dart' show SenseConnectKind;
import 'package:flutter_hbb/sense/strings/connect.dart';
import 'package:flutter_test/flutter_test.dart';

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

  test('a refused terminal says the computer\'s terminal permission is off', () {
    expect(SenseConnectStrings.noPermissionBodyOf(SenseConnectKind.terminal.name), contains('terminal izni kapalı'));
    expect(SenseConnectStrings.noPermissionBodyOf(SenseConnectKind.file.name), contains('dosya aktarımı izni kapalı'));
    expect(SenseConnectStrings.noPermissionBodyOf(SenseConnectKind.screen.name), SenseConnectStrings.noPermissionBody);
  });

  for (final type in const [
    DesktopTabType.terminal,
    DesktopTabType.fileTransfer,
    DesktopTabType.portForward,
    DesktopTabType.viewCamera,
  ]) {
    testWidgets('${type.name}: the window opens without a Flutter error, the page has the height',
        (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 720));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final errors = <FlutterErrorDetails>[];
      final before = FlutterError.onError;
      FlutterError.onError = errors.add;
      addTearDown(() => FlutterError.onError = before);

      double? height;
      final controller = DesktopTabController(tabType: type);
      controller.add(TabInfo(key: 'peer_1', label: 'peer', page: _Page((h) => height = h)));

      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: DesktopTab(
            controller: controller,
            // As the Sense frames (terminal_window.dart, aux_tab_window.dart) build it.
            showTabBar: false,
            labelGetter: DesktopTab.tablabelGetter,
          ),
        ),
      ));
      await tester.pump(const Duration(milliseconds: 600));

      FlutterError.onError = before;
      expect(errors.map((e) => e.exceptionAsString()).toList(), isEmpty);
      expect(tester.takeException(), isNull);
      expect(find.byType(ErrorWidget), findsNothing);
      // The page gets (nearly) the whole window: no error box above it.
      expect(height, isNotNull);
      expect(height!, greaterThan(600));

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 600));
    });
  }
}
