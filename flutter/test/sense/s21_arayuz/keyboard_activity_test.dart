// Sürüm 21: typing keeps the connection open. With the key grab on, a window only sees the
// release of a key (the press never reaches it), so the release has to count as activity.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/sense/sense.dart';
import 'package:flutter_hbb/sense/screens/session/layers/layer_controller.dart';
import 'package:flutter_hbb/sense/screens/session/layers/session_layers.dart';
import 'package:flutter_test/flutter_test.dart';

import '../session_layers/support.dart' show FakeClock, FakeHost;

/// What the framework hands to [RawKeyboard] listeners for a release whose press was swallowed
/// ([HardwareKeyboard] gets nothing: the engine drops it).
void _releaseOnly() {
  // ignore: deprecated_member_use
  RawKeyboard.instance.handleRawKeyEvent(const RawKeyUpEvent(
    // ignore: deprecated_member_use
    data: RawKeyEventDataWindows(keyCode: 65, scanCode: 30),
  ));
}

void main() {
  late FakeClock clock;
  late FakeHost host;
  late SenseLayerController c;

  Future<void> mount(WidgetTester tester) async {
    clock = FakeClock();
    host = FakeHost(clock);
    c = SenseLayerController(
      host: host,
      idleLimit: const Duration(minutes: 2),
      clock: () => clock.mono,
      wall: () => clock.wall,
      autoStart: false,
    );
    await tester.pumpWidget(MaterialApp(
      theme: senseTheme(),
      home: Scaffold(body: Stack(children: [Positioned.fill(child: SenseSessionLayers(id: 's21-keys', controller: c))])),
    ));
  }

  void seconds(int n) {
    for (var i = 0; i < n; i++) {
      clock.advance(const Duration(seconds: 1));
      host.healthy();
      c.tick();
    }
  }

  testWidgets('a key release alone takes the idle warning away and is shared', (tester) async {
    await mount(tester);
    seconds(90);
    expect(c.idle.warning, isTrue);
    _releaseOnly();
    expect(c.idle.warning, isFalse);
    expect(host.shared, 1);
    await tester.pumpWidget(const SizedBox());
    c.dispose();
  });

  testWidgets('typing without the mouse for longer than the limit does not end the session', (tester) async {
    await mount(tester);
    for (var i = 0; i < 20; i++) {
      seconds(30);
      _releaseOnly();
    }
    expect(c.ended, isNull);
    seconds(125);
    expect(c.ended, isNotNull, reason: 'really idle: it still ends');
    await tester.pumpWidget(const SizedBox());
    c.dispose();
  });

  testWidgets('the window is gone: its key listener is gone too', (tester) async {
    await mount(tester);
    await tester.pumpWidget(const SizedBox());
    _releaseOnly();
    expect(host.shared, 0);
    c.dispose();
  });
}
