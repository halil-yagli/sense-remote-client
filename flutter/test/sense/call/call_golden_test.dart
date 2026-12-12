// Sense Remote (Sürüm 14 GÖR-AR, Sürüm 15 #196 A): golden images of the video call, to
// compare with the approved prototype (Calisma/prototip/SENSE-REMOTE_PROTOTIP.html
// `#kamera-sohbet`, seçenek A "Sahne üstte", onay 2026-12-08) and with
// Calisma/dokuman/img/c09.png, h05.png (the pictures inside the chat). Window sizes
// 1280×720 and 1366×768 (T9). The remote screen / desktop is the glow scene; a still
// stands in for the camera pictures. No free camera window, no screen sharing (#195).

import 'package:flutter/material.dart';
import 'package:flutter_hbb/models/server_model.dart';
import 'package:flutter_hbb/sense/sense.dart';
import 'package:flutter_hbb/sense/screens/host_live/data/overlay.dart';
import 'package:flutter_hbb/sense/screens/host_live/sense_cm_geometry.dart';
import 'package:flutter_hbb/sense/screens/host_live/sense_cm_page.dart';
import 'package:flutter_hbb/sense/screens/session/chat_icon/chat_layer.dart';
import 'package:flutter_hbb/sense/screens/shared/call/call_card.dart';
import 'package:flutter_hbb/sense/screens/shared/call/call_flow.dart';
import 'package:flutter_hbb/sense/screens/shared/call/call_hub.dart';
import 'package:flutter_hbb/sense/screens/shared/call/call_stage.dart';
import 'package:flutter_hbb/sense/screens/shared/call/call_strip.dart';
import 'package:flutter_hbb/sense/screens/shared/chat/chat_controller.dart';
import 'package:flutter_hbb/sense/strings/chat.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support.dart';

const sizes = {'1280': Size(1280, 720), '1366': Size(1366, 768)};

Widget stage(Size size, List<Widget> children) => app(
      RepaintBoundary(
        key: const Key('golden'),
        child: SizedBox.fromSize(
          size: size,
          child: Overlay(initialEntries: [
            OverlayEntry(
              builder: (_) => Stack(children: [
                const Positioned.fill(child: SenseGlowScene(style: SenseGlowStyle.scene)),
                ...children,
              ]),
            ),
          ]),
        ),
      ),
      still: true,
    );

Future<void> settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}

Future<void> finish(WidgetTester tester, List<ChangeNotifier> things) async {
  await tester.pumpWidget(const SizedBox());
  for (final t in things) {
    t.dispose();
  }
  SenseCallRegistry.reset();
}

Client halil() => Client(1, true, false, false, 'Halil Y.', '123456789', true, false, false)..file = true;

/// The Controller window below its session bar: the chat layer over the remote screen.
Widget controller(Size size, SenseCallHub hub, {SenseCallFlow? flow}) => stage(size, [
      Positioned.fill(
        top: SenseSizes.sessionToolbarHeight,
        child: SenseChatLayer(
          controller: hub.chat,
          computerName: 'Giriş Salonu PC-2',
          animate: false,
          callHub: hub,
          callFlow: flow,
          callTop: 0,
          callPicture: stillPicture,
        ),
      ),
    ]);

SenseHostCard hostCard(SenseCallHub hub, {SenseCallFlow? flow}) => SenseHostCard(
      client: halil(),
      chat: hub.chat,
      whoLine: senseHostWhoLine(halil(), const Duration(minutes: 14)),
      callHub: hub,
      callFlow: flow,
      callPicture: stillPicture,
      animateIn: false,
      actions: SenseHostCardActions(
        onMinimize: () {},
        onEnd: () {},
        onAccept: () {},
        onReject: () {},
        onCloseEnded: () {},
        onAnswerCall: (_) {},
      ),
    );

void main() {
  for (final e in sizes.entries) {
    final name = 'controller_call_${e.key}';
    testWidgets('#196 A Controller: the stage in the chat, "Sen" at its corner, one row ($name)', (tester) async {
      setWindow(tester, e.value);
      final hub = activeHub(FakeCamSource());
      hub.chat.open();
      await tester.pumpWidget(controller(e.value, hub));
      await settle(tester);
      expect(tester.takeException(), isNull);
      await expectLater(find.byKey(const Key('golden')), matchesGoldenFile(goldenFile(name)));
      await finish(tester, [hub]);
    }, skip: goldenSkip(name), tags: const ['golden']);
  }

  testWidgets('#196 A Controller: ⤢ — the chat 640 px (controller_wide_1280)', (tester) async {
    const name = 'controller_wide_1280';
    final size = sizes['1280']!;
    setWindow(tester, size);
    final hub = activeHub(FakeCamSource());
    hub.chat.open();
    hub.toggleWide();
    await tester.pumpWidget(controller(size, hub));
    await settle(tester);
    expect(tester.takeException(), isNull);
    await expectLater(find.byKey(const Key('golden')), matchesGoldenFile(goldenFile(name)));
    await finish(tester, [hub]);
  }, skip: goldenSkip('controller_wide_1280'), tags: const ['golden']);

  testWidgets('#196 A Controller: "–" — the call card at the icon\'s corner (controller_mini)', (tester) async {
    const name = 'controller_mini';
    final size = sizes['1280']!;
    setWindow(tester, size);
    final hub = activeHub(FakeCamSource());
    hub.chat.receiveText('Kabloyu gösterebilir misin?');
    hub.chat.receiveText('Ekran 2 bağlı.');
    await tester.pumpWidget(controller(size, hub));
    await settle(tester);
    expect(tester.takeException(), isNull);
    await expectLater(find.byKey(const Key('golden')), matchesGoldenFile(goldenFile(name)));
    await finish(tester, [hub]);
  }, skip: goldenSkip('controller_mini'), tags: const ['golden']);

  for (final e in sizes.entries) {
    final name = 'host_call_${e.key}';
    testWidgets('#196 A Host: the stage inside the card, "Kameran açık"; the window does not grow ($name)',
        (tester) async {
      setWindow(tester, e.value);
      final hub = activeHub(FakeCamSource(), key: 'cm-1');
      await tester.pumpWidget(stage(e.value, [
        Positioned(
          right: kSenseCmMargin,
          bottom: kSenseCmMargin,
          width: kSenseCmPanelSize.width,
          height: kSenseCmPanelSize.height.clamp(0, e.value.height - 2 * kSenseCmMargin).toDouble(),
          child: hostCard(hub),
        ),
        // The icon when the card goes back to it: the red camera ring stays (H3).
        Positioned(
          left: kSenseCmMargin,
          bottom: kSenseCmMargin,
          child: SenseHostIcon(onTap: () {}, inCall: true, camOn: true),
        ),
      ]));
      await settle(tester);
      expect(tester.takeException(), isNull);
      await expectLater(find.byKey(const Key('golden')), matchesGoldenFile(goldenFile(name)));
      await finish(tester, [hub]);
    }, skip: goldenSkip(name), tags: const ['golden']);
  }

  testWidgets('#196 A: ringing in the stage — Controller calls, Host is called (stage_ring)', (tester) async {
    const name = 'stage_ring';
    final size = sizes['1366']!;
    setWindow(tester, size);
    final cc = makeController(call: FakeCall());
    final ch = makeController(call: FakeCall());
    final caller = SenseCallHub(key: 'r1', source: FakeCamSource(), chat: cc, pictures: false);
    final called = SenseCallHub(key: 'r2', source: FakeCamSource(), chat: ch, pictures: false);
    final fc = SenseCallFlow(chat: cc);
    final fh = SenseCallFlow(chat: ch);
    cc.open();
    cc.startCall();
    ch.setPhase(SenseCallPhase.incoming);
    await tester.pumpWidget(stage(size, [
      Positioned.fill(
        top: SenseSizes.sessionToolbarHeight,
        right: kSenseCmPanelSize.width + 2 * kSenseCmMargin,
        child: SenseChatLayer(
          controller: cc,
          computerName: 'Giriş Salonu PC-2',
          animate: false,
          callHub: caller,
          callFlow: fc,
          callPicture: stillPicture,
        ),
      ),
      Positioned(
        right: kSenseCmMargin,
        bottom: kSenseCmMargin,
        width: kSenseCmPanelSize.width,
        height: kSenseCmPanelSize.height.clamp(0, size.height - 2 * kSenseCmMargin).toDouble(),
        child: hostCard(called, flow: fh),
      ),
    ]));
    await tester.pump(const Duration(seconds: 6));
    await settle(tester);
    expect(tester.takeException(), isNull);
    await expectLater(find.byKey(const Key('golden')), matchesGoldenFile(goldenFile(name)));
    await finish(tester, [fc, fh, caller, called]);
  }, skip: goldenSkip('stage_ring'), tags: const ['golden']);

  testWidgets('G-B4: every stage state and row status', (tester) async {
    const name = 'tile_states';
    // Sürüm 16: a fourth row for "Kötü bağlantı (sen)".
    const size = Size(1366, 1010);
    setWindow(tester, size);
    final states = <(String, FakeCamSource)>[
      ('Kamera açık', FakeCamSource(me: 'on', peer: 'on')),
      ('Karşı taraf kapalı', FakeCamSource(me: 'on', peer: 'off', peerMic: 'off')),
      ('Kamera yok', FakeCamSource(me: 'none', peer: 'none')),
      ('İzin yok', FakeCamSource(me: 'denied', peer: 'denied')),
      ('Kullanımda', FakeCamSource(me: 'busy', peer: 'busy')),
      ('Yetki yok', FakeCamSource(me: 'blocked', peer: 'blocked')),
      ('Kötü bağlantı', FakeCamSource(me: 'on', peer: 'paused')),
      // Sürüm 16 (#205): own camera held for the link.
      ('Kötü bağlantı (sen)', FakeCamSource(me: 'on', mePaused: true, peer: 'on')),
      ('Eski sürüm', FakeCamSource(me: 'off', peer: 'off', peerSupported: false)),
      ('Hayalet mod (Host)', FakeCamSource(me: 'on', peer: 'on', peerGhost: true)),
    ];
    final hubs = <SenseCallHub>[];
    final cells = <Widget>[];
    for (var i = 0; i < states.length; i++) {
      final (label, src) = states[i];
      // Not started by the hub: each cell shows its state as the core says it.
      src.cams = const [];
      final hub = SenseCallHub(
          key: 'g$i',
          source: src,
          chat: makeController(call: FakeCall(canMute: true)),
          stateEvery: const Duration(hours: 1),
          pictures: false);
      hub.chat.setPhase(SenseCallPhase.active);
      hubs.add(hub);
      cells.add(SizedBox(
        width: 416,
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
          Text(label, style: SenseTextStyles.hint),
          const SizedBox(height: 4),
          SizedBox(
            height: 160,
            child: Center(
              child: AspectRatio(
                aspectRatio: 16 / 9,
                child: SenseCallStage(hub: hub, peerName: SenseChatLabels.controller.peer, picture: stillPicture),
              ),
            ),
          ),
          const SizedBox(height: 6),
          SenseCallStrip(hub: hub, elapsed: const Duration(minutes: 1, seconds: 35), onEnd: () {}),
        ]),
      ));
    }
    await tester.pumpWidget(stage(size, [
      Positioned.fill(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Wrap(spacing: 20, runSpacing: 14, children: cells),
        ),
      ),
    ]));
    await settle(tester);
    expect(tester.takeException(), isNull);
    // Sürüm 16 (#205): only the held own camera has the line.
    expect(find.byKey(const Key('sense-call-me-paused')), findsOneWidget);
    await expectLater(find.byKey(const Key('golden')), matchesGoldenFile(goldenFile(name)));
    await finish(tester, hubs);
  }, skip: goldenSkip('tile_states'), tags: const ['golden']);

  testWidgets('G-A1 G-A2: ringing cards (chat closed) — calling, incoming (video / voice), no answer, declined',
      (tester) async {
    const name = 'ring_cards';
    const size = Size(1280, 720);
    setWindow(tester, size);
    final calling = makeController(call: FakeCall());
    final incoming = makeController(call: FakeCall());
    final voice = makeController(call: FakeCall());
    final noAnswer = makeController(call: FakeCall());
    final declined = makeController(call: FakeCall());
    final flows = [
      SenseCallFlow(chat: calling),
      SenseCallFlow(chat: incoming),
      SenseCallFlow(chat: voice),
      SenseCallFlow(chat: noAnswer, timeout: Duration.zero),
      SenseCallFlow(chat: declined),
    ];
    calling.setPhase(SenseCallPhase.calling);
    incoming.setPhase(SenseCallPhase.incoming);
    voice.setPhase(SenseCallPhase.incoming);
    noAnswer.setPhase(SenseCallPhase.calling);
    declined.setPhase(SenseCallPhase.calling);
    declined.setPhase(SenseCallPhase.idle);
    await tester.pumpWidget(stage(size, [
      Positioned.fill(
        child: Padding(
          padding: const EdgeInsets.only(top: 20),
          child: Column(children: [
            for (var i = 0; i < flows.length; i++) ...[
              SenseCallCard(flow: flows[i], peerName: SenseChatLabels.controller.peer, video: i != 2),
              const SizedBox(height: 14),
            ],
          ]),
        ),
      ),
    ]));
    await tester.pump(const Duration(seconds: 1));
    await settle(tester);
    expect(tester.takeException(), isNull);
    await expectLater(find.byKey(const Key('golden')), matchesGoldenFile(goldenFile(name)));
    await tester.pumpWidget(const SizedBox());
    for (final f in flows) {
      f.dispose();
    }
  }, skip: goldenSkip('ring_cards'), tags: const ['golden']);
}
