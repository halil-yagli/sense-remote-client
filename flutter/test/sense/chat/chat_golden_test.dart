// Sense Remote (C3): golden images of the chat, to compare with
// Calisma/dokuman/img/c08.png, c09.png (Sürüm 15 #196 A: the video call inside the chat —
// stage, one button row, Mikrofon list open; the Host's incoming video call rings in the
// stage, #73), s08.png and n09.png. The remote screen is drawn as the glow scene so
// the popup sits on the same background as in the prototype.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_hbb/sense/components/components_b.dart';
import 'package:flutter_hbb/sense/screens/session/chat_icon/chat_layer.dart';
import 'package:flutter_hbb/sense/screens/shared/call/call_flow.dart';
import 'package:flutter_hbb/sense/screens/shared/call/call_hub.dart';
import 'package:flutter_hbb/sense/screens/shared/chat/chat_controller.dart';
import 'package:flutter_hbb/sense/screens/shared/chat/chat_entry.dart';

import '../call/support.dart' show FakeCamSource, stillPicture;
import 'support.dart';

const stage = Size(1600, 900);

/// Stands in for the system file chooser, so the composer shows its ataç (c08).
Future<List<String>> _noFiles() async => const <String>[];

/// The golden boundary holds its own Overlay, so lists that open in an
/// overlay (the Mikrofon list) are in the image too.
Widget scene(SenseChatController c, {ValueNotifier<bool>? focused, SenseCallHub? hub, SenseCallFlow? flow}) => app(
      RepaintBoundary(
        key: const Key('golden'),
        child: SizedBox.fromSize(
          size: stage,
          child: Overlay(initialEntries: [
            OverlayEntry(builder: (_) => _stage(c, focused, hub, flow)),
          ]),
        ),
      ),
      still: true,
    );

Widget _stage(SenseChatController c, ValueNotifier<bool>? focused, SenseCallHub? hub, SenseCallFlow? flow) =>
    Stack(children: [
    const Positioned.fill(child: SenseGlowScene(style: SenseGlowStyle.scene)),
    Positioned.fill(
      child: SenseChatLayer(
        controller: c,
        computerName: 'Giriş Salonu PC-2',
        windowFocused: focused,
        pickFiles: _noFiles,
        animate: false,
        callHub: hub,
        callFlow: flow,
        callPicture: stillPicture,
      ),
    ),
  ]);

/// A video call hub on [c] (Sürüm 15 #196): pictures are stills, no timers.
SenseCallHub videoHub(SenseChatController c) => SenseCallHub(
    key: 'c09', source: FakeCamSource(), chat: c, pictures: false, stateEvery: const Duration(hours: 1));

void main() {
  testWidgets('c08: chat with messages and files', (tester) async {
    setWindow(tester, stage);
    final c = c08Controller();
    c.open();
    await tester.pumpWidget(scene(c));
    await tester.pump(const Duration(milliseconds: 400));
    await expectLater(find.byKey(const Key('golden')), matchesGoldenFile(goldenFile('c08_chat')));
  }, skip: goldenSkip('c08_chat'), tags: const ['golden']);

  testWidgets('c09: video call in the chat (#196 A) with the Mikrofon list open', (tester) async {
    setWindow(tester, stage);
    final c = c08Controller(call: FakeCall(levelValue: 0.46, canMute: true));
    final hub = videoHub(c);
    c.open();
    await tester.pumpWidget(scene(c, hub: hub));
    c.setPhase(SenseCallPhase.active);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.byKey(const Key('sense-call-mic-menu')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await expectLater(find.byKey(const Key('golden')), matchesGoldenFile(goldenFile('c09_call')));
    await tester.pumpWidget(const SizedBox());
    hub.dispose();
    SenseCallRegistry.reset();
  }, skip: goldenSkip('c09_call'), tags: const ['golden']);

  testWidgets('c09b: the Host calls — "görüntülü arıyor" in the stage · Reddet / Kabul et (#73, #196 A)', (tester) async {
    setWindow(tester, stage);
    final c = c08Controller(call: FakeCall());
    final hub = videoHub(c);
    final flow = SenseCallFlow(chat: c);
    c.open();
    await tester.pumpWidget(scene(c, hub: hub, flow: flow));
    c.setPhase(SenseCallPhase.incoming);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await expectLater(
        find.byKey(const Key('golden')), matchesGoldenFile(goldenFile('c09_incoming')));
    await tester.pumpWidget(const SizedBox());
    flow.dispose();
    hub.dispose();
    SenseCallRegistry.reset();
  }, skip: goldenSkip('c09_incoming'), tags: const ['golden']);

    testWidgets('s08: two files coming in', (tester) async {
    setWindow(tester, stage);
    final c = c08Controller();
    c.applyJobs([
      job('p1', 'kalibrasyon_ekran2.png', SenseFileDir.out,
          done: 2400000, total: 2400000, state: SenseFileState.ok),
      job('v1', 'takilma_ekran2.mp4', SenseFileDir.incoming, done: 111000000, total: 184000000),
      job('z1', 'sistem_log_2211.zip', SenseFileDir.incoming, done: 24100000, total: 46000000),
    ]);
    c.open();
    await tester.pumpWidget(scene(c));
    await tester.pump(const Duration(milliseconds: 400));
    await expectLater(find.byKey(const Key('golden')), matchesGoldenFile(goldenFile('s08_files')));
  }, skip: goldenSkip('s08_files'), tags: const ['golden']);

  testWidgets('n09: icon with unread count and the new-message card', (tester) async {
    setWindow(tester, stage);
    final focused = ValueNotifier(false);
    final c = makeController();
    await tester.pumpWidget(scene(c, focused: focused));
    c.receiveText('Az önce yeniden başlattım.');
    c.receiveText("Ekran 2'de görüntü yine kaydı, bakabilir misiniz?");
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await expectLater(find.byKey(const Key('golden')), matchesGoldenFile(goldenFile('n09_notice')));
    await tester.pump(const Duration(seconds: 7));
  }, skip: goldenSkip('n09_notice'), tags: const ['golden']);

  testWidgets('chat at 1280 × 720 (T9): fits, no overflow', (tester) async {
    setWindow(tester, const Size(1280, 720));
    final c = c08Controller();
    c.setPhase(SenseCallPhase.active);
    c.open();
    await tester.pumpWidget(app(SizedBox.fromSize(
      size: const Size(1280, 720),
      child: SenseChatLayer(controller: c, computerName: 'PC', animate: false),
    ), still: true));
    await tester.pump(const Duration(milliseconds: 400));
    expect(tester.takeException(), isNull);
    final p = tester.getRect(find.byKey(const Key('sense-chat-popup')));
    expect(p.top, greaterThanOrEqualTo(0));
  });
}
