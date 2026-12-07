// Sense Remote (Sürüm 14, GÖR-AR): golden images of the video call, to compare with the
// approved P14 prototype (Calisma/prototip/SENSE-REMOTE_PROTOTIP.html, "Görüntülü görüşme"
// şeridi; onay 2026-12-07) — c09 shows the old layout (video in the chat) and is replaced
// by these. Window sizes 1280×720 and 1366×768 (T9). The remote screen / desktop is the
// glow scene; a still stands in for the camera pictures. No screen sharing (#195).

import 'package:flutter/material.dart';
import 'package:flutter_hbb/models/server_model.dart';
import 'package:flutter_hbb/sense/sense.dart';
import 'package:flutter_hbb/sense/screens/host_live/data/overlay.dart';
import 'package:flutter_hbb/sense/screens/host_live/sense_cm_call.dart';
import 'package:flutter_hbb/sense/screens/host_live/sense_cm_geometry.dart';
import 'package:flutter_hbb/sense/screens/host_live/sense_cm_page.dart';
import 'package:flutter_hbb/sense/screens/session/chat_icon/chat_layer.dart';
import 'package:flutter_hbb/sense/screens/shared/call/call_card.dart';
import 'package:flutter_hbb/sense/screens/shared/call/call_flow.dart';
import 'package:flutter_hbb/sense/screens/shared/call/call_hub.dart';
import 'package:flutter_hbb/sense/screens/shared/call/call_strip.dart';
import 'package:flutter_hbb/sense/screens/shared/call/call_tiles.dart';
import 'package:flutter_hbb/sense/screens/shared/call/data/cam_state.dart';
import 'package:flutter_hbb/sense/screens/shared/call/data/tile_place.dart';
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

void main() {
  for (final e in sizes.entries) {
    final name = 'controller_call_${e.key}';
    testWidgets('O11 Controller: tiles top left, strip, chat with the hint ($name)', (tester) async {
      setWindow(tester, e.value);
      final hub = activeHub(FakeCamSource());
      hub.chat.open();
      await tester.pumpWidget(stage(e.value, [
        Positioned.fill(
          child: SenseChatLayer(
            controller: hub.chat,
            computerName: 'Giriş Salonu PC-2',
            animate: false,
            callHub: hub,
            callTop: SenseSizes.sessionToolbarHeight,
            callPicture: stillPicture,
          ),
        ),
      ]));
      await settle(tester);
      expect(tester.takeException(), isNull);
      await expectLater(find.byKey(const Key('golden')), matchesGoldenFile(goldenFile(name)));
      await finish(tester, [hub]);
    }, skip: goldenSkip(name), tags: const ['golden']);
  }

  for (final e in sizes.entries) {
    final name = 'host_call_${e.key}';
    testWidgets('H4 Host: card with the tiles beside it, "Kameran açık", icon ring ($name)', (tester) async {
      setWindow(tester, e.value);
      final hub = activeHub(FakeCamSource(), key: 'cm-1');
      final panel = senseCmPanelSizeFor(call: true);
      final card = SenseHostCard(
        client: halil(),
        chat: hub.chat,
        whoLine: senseHostWhoLine(halil(), const Duration(minutes: 14)),
        callHub: hub,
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
      await tester.pumpWidget(stage(e.value, [
        Positioned(
          right: kSenseCmMargin,
          bottom: kSenseCmMargin,
          width: panel.width,
          height: panel.height.clamp(0, e.value.height - 2 * kSenseCmMargin).toDouble(),
          child: SenseCmCallBeside(hub: hub, card: card, columnLeft: true, picture: stillPicture),
        ),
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

  testWidgets('G-B4: every tile state and strip status', (tester) async {
    const name = 'tile_states';
    const size = Size(1280, 720);
    setWindow(tester, size);
    final states = <(String, FakeCamSource)>[
      ('Kamera açık', FakeCamSource(me: 'on', peer: 'on')),
      ('Karşı taraf kapalı', FakeCamSource(me: 'on', peer: 'off', peerMic: 'off')),
      ('Kamera yok', FakeCamSource(me: 'none', peer: 'none')),
      ('İzin yok', FakeCamSource(me: 'denied', peer: 'denied')),
      ('Kullanımda', FakeCamSource(me: 'busy', peer: 'busy')),
      ('Yetki yok', FakeCamSource(me: 'blocked', peer: 'blocked')),
      ('Kötü bağlantı', FakeCamSource(me: 'on', peer: 'paused')),
      ('Eski sürüm', FakeCamSource(me: 'off', peer: 'off', peerSupported: false)),
      ('Hayalet mod (Host)', FakeCamSource(me: 'on', peer: 'on', peerGhost: true)),
    ];
    final hubs = <SenseCallHub>[];
    final cells = <Widget>[];
    for (var i = 0; i < states.length; i++) {
      final (label, src) = states[i];
      final hub = SenseCallHub(
          key: 'g$i',
          source: src,
          chat: makeController(call: FakeCall(canMute: true)),
          stateEvery: const Duration(hours: 1),
          pictures: false);
      // Not started by the hub: each cell shows its state as the core says it.
      src.cams = const [];
      hub.chat.setPhase(SenseCallPhase.active);
      hubs.add(hub);
      final s = hub.state;
      cells.add(SizedBox(
        width: 400,
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
          Text(label, style: SenseTextStyles.hint),
          const SizedBox(height: 4),
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              SenseCallTile(
                size: SenseCallTileSize.large,
                large: true,
                name: SenseChatLabels.controller.peer,
                muted: !s.peerMic,
                look: senseTileLook(s, own: false),
                picture: senseTileLook(s, own: false).picture ? stillPicture(false) : null,
              ),
              const SizedBox(height: SenseCallTileSize.stripGap),
              SenseCallStrip(hub: hub, elapsed: const Duration(minutes: 1, seconds: 35), onEnd: () {}),
            ]),
            const SizedBox(width: SenseSizes.callTileGap),
            SenseCallTile(
              size: SenseCallTileSize.small,
              large: false,
              name: 'Sen',
              muted: false,
              look: senseTileLook(s, own: true),
              picture: senseTileLook(s, own: true).picture ? stillPicture(true) : null,
            ),
          ]),
        ]),
      ));
    }
    await tester.pumpWidget(stage(size, [
      Positioned.fill(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Wrap(spacing: 20, runSpacing: 12, children: cells),
        ),
      ),
    ]));
    await settle(tester);
    expect(tester.takeException(), isNull);
    await expectLater(find.byKey(const Key('golden')), matchesGoldenFile(goldenFile(name)));
    await finish(tester, hubs);
  }, skip: goldenSkip('tile_states'), tags: const ['golden']);

  testWidgets('G-A1 G-A2: ringing cards — calling, incoming (video / voice), no answer, declined', (tester) async {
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

  testWidgets('O11: smallest size ("–")', (tester) async {
    const name = 'controller_mini';
    const size = Size(1280, 720);
    setWindow(tester, size);
    final hub = activeHub(FakeCamSource());
    hub.toggleMini();
    await tester.pumpWidget(stage(size, [
      Positioned.fill(
        child: SenseCallTiles(
          hub: hub,
          peerName: SenseChatLabels.controller.peer,
          top: SenseSizes.sessionToolbarHeight,
          island: true,
          picture: stillPicture,
        ),
      ),
    ]));
    await settle(tester);
    expect(tester.takeException(), isNull);
    await expectLater(find.byKey(const Key('golden')), matchesGoldenFile(goldenFile(name)));
    await finish(tester, [hub]);
  }, skip: goldenSkip('controller_mini'), tags: const ['golden']);
}
