// Sense Remote (Sürüm 15, inceleme 2026-12-10 Bulgu 2): a picture that fails to decode must not
// stop the pictures. Before, `ui.decodeImageFromPixels` never called back on a failure, the hub's
// `_decoding` stayed set and neither "Sen" nor the other side was drawn again in that window.

import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_hbb/sense/diag_log.dart';
import 'package:flutter_hbb/sense/screens/shared/call/call_hub.dart';
import 'package:flutter_hbb/sense/screens/shared/chat/chat_controller.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support.dart';

void main() {
  setUp(SenseCallRegistry.reset);
  tearDown(() {
    senseDiagEventTestSink = null;
    senseDiagTestSink = null;
  });

  testWidgets('a failed picture is skipped, the next one is drawn; the error is recorded once',
      (tester) async {
    final events = <(String, String, Map<String, Object?>)>[];
    senseDiagEventTestSink = (c, k, f) => events.add((c, k, f));
    senseDiagTestSink = (_, __) {};

    final good = (await tester.runAsync(() => createTestImage(width: 16, height: 9)))!;
    var calls = 0;
    Future<ui.Image> decode(Uint8List rgba, int w, int h) async {
      calls++;
      if (calls <= 2) throw Exception('Image upload failed');
      return good.clone();
    }

    final src = FakeCamSource(me: 'on', peer: 'on');
    final c = makeController(call: FakeCall(canMute: true));
    final hub = SenseCallHub(
      key: 'decode',
      source: src,
      chat: c,
      stateEvery: const Duration(hours: 1),
      frameEvery: const Duration(hours: 1),
      decode: decode,
    );
    c.setPhase(SenseCallPhase.active);
    hub.refresh();

    // Round 1: both pictures fail.
    await tester.runAsync(hub.readPicturesNow);
    expect(hub.meImage, isNull);
    expect(hub.peerImage, isNull);

    // Round 2: the hub tries again (it did not stay "decoding") and draws both.
    await tester.runAsync(hub.readPicturesNow);
    expect(calls, 4, reason: 'the second round decoded again');
    expect(hub.meImage, isNotNull);
    expect(hub.peerImage, isNotNull);

    final errors = events.where((e) => e.$2 == 'call_picture_error').toList();
    expect(errors, hasLength(1), reason: 'written once per window, not per picture');
    expect(errors.single.$1, 'ui');

    c.setPhase(SenseCallPhase.idle);
    hub.dispose();
    good.dispose();
  });

  testWidgets('the pictures come back in the next call of the same window', (tester) async {
    final good = (await tester.runAsync(() => createTestImage(width: 16, height: 9)))!;
    final src = FakeCamSource(me: 'on', peer: 'off');
    final c = makeController(call: FakeCall(canMute: true));
    final hub = SenseCallHub(
      key: 'decode2',
      source: src,
      chat: c,
      stateEvery: const Duration(hours: 1),
      frameEvery: const Duration(hours: 1),
      decode: (rgba, w, h) async => good.clone(),
    );
    c.setPhase(SenseCallPhase.active);
    hub.refresh();
    await tester.runAsync(hub.readPicturesNow);
    expect(hub.meImage, isNotNull);

    c.setPhase(SenseCallPhase.idle);
    expect(hub.meImage, isNull);
    c.setPhase(SenseCallPhase.active);
    src.me = 'on'; // the camera of the new call (the hub's own first start is async)
    hub.refresh();
    await tester.runAsync(hub.readPicturesNow);
    expect(hub.meImage, isNotNull);

    c.setPhase(SenseCallPhase.idle);
    hub.dispose();
    good.dispose();
  });
}
