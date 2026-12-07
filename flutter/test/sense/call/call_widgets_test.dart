// Sense Remote (Sürüm 14, GÖR-AR): the video call on screen — tiles over the remote
// screen (O11), the strip, the ringing card (G-A1 G-A2), the chat line, the Host's
// "Kameran açık" (G-D2) and the camera ring on the icons (H3).

import 'package:flutter/material.dart';
import 'package:flutter_hbb/sense/screens/host_live/sense_cm_widgets.dart';
import 'package:flutter_hbb/sense/screens/session/chat_icon/chat_icon.dart';
import 'package:flutter_hbb/sense/screens/session/chat_icon/chat_layer.dart';
import 'package:flutter_hbb/sense/screens/shared/call/call_card.dart';
import 'package:flutter_hbb/sense/screens/shared/call/call_flow.dart';
import 'package:flutter_hbb/sense/screens/shared/call/call_hub.dart';
import 'package:flutter_hbb/sense/screens/shared/call/call_tiles.dart';
import 'package:flutter_hbb/sense/screens/shared/call/cam_indicator.dart';
import 'package:flutter_hbb/sense/screens/shared/call/data/tile_place.dart';
import 'package:flutter_hbb/sense/screens/shared/chat/chat_controller.dart';
import 'package:flutter_hbb/sense/strings/call.dart';
import 'package:flutter_hbb/sense/tokens/sense_tokens.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support.dart';

const area = Size(1280, 720);

Widget layer(SenseCallHub hub, {SenseCallFlow? flow}) => app(
      SizedBox.fromSize(
        size: area,
        child: Overlay(initialEntries: [
          OverlayEntry(
            builder: (_) => SenseChatLayer(
              controller: hub.chat,
              computerName: 'PC',
              animate: false,
              callHub: hub,
              callFlow: flow,
              callTop: SenseSizes.sessionToolbarHeight,
              callPicture: stillPicture,
            ),
          ),
        ]),
      ),
      still: true,
    );

Future<void> done(WidgetTester tester, List<ChangeNotifier> things) async {
  await tester.pumpWidget(const SizedBox());
  for (final t in things) {
    t.dispose();
  }
  SenseCallRegistry.reset();
}

void main() {
  testWidgets('tiles over the remote screen, top left under the bar, strip under the large one', (tester) async {
    setWindow(tester, area);
    final src = FakeCamSource();
    final hub = activeHub(src);
    await tester.pumpWidget(layer(hub));
    await tester.pump();
    await tester.pump();
    expect(find.byKey(const Key('sense-call-tiles')), findsOneWidget);
    final peer = tester.getTopLeft(find.byKey(const Key('sense-call-tile-peer')));
    expect(peer, Offset(SenseCallTileSize.start.dx, SenseSizes.sessionToolbarHeight + SenseCallTileSize.start.dy));
    expect(tester.getSize(find.byKey(const Key('sense-call-tile-peer'))), SenseCallTileSize.large);
    expect(tester.getSize(find.byKey(const Key('sense-call-tile-me'))), SenseCallTileSize.small);
    expect(find.byKey(const Key('sense-call-strip')), findsOneWidget);
    expect(find.byKey(const Key('sense-call-cam')), findsOneWidget);
    expect(find.byKey(const Key('sense-call-mic')), findsOneWidget);
    expect(find.text(SenseCallStrings.end), findsOneWidget);
    expect(tester.takeException(), isNull);
    await done(tester, [hub]);
  });

  testWidgets('dragging keeps the tile inside the window and remembers it', (tester) async {
    setWindow(tester, area);
    final src = FakeCamSource();
    final hub = activeHub(src);
    await tester.pumpWidget(layer(hub));
    await tester.pump();
    await tester.drag(find.byKey(const Key('sense-call-tile-me')), const Offset(5000, 5000));
    await tester.pump();
    final r = tester.getRect(find.byKey(const Key('sense-call-tile-me')));
    expect(r.right, lessThanOrEqualTo(area.width - SenseCallTileSize.edge + 0.01));
    expect(r.bottom, lessThanOrEqualTo(area.height - SenseCallTileSize.edge + 0.01));
    expect(SenseTilePlace.decode(src.place).small, isNotNull);
    await tester.drag(find.byKey(const Key('sense-call-tile-me')), const Offset(-9000, -9000));
    await tester.pump();
    expect(tester.getTopLeft(find.byKey(const Key('sense-call-tile-me'))).dy,
        greaterThanOrEqualTo(SenseSizes.sessionToolbarHeight));
    await done(tester, [hub]);
  });

  testWidgets('G-B5: × faded while the camera is on; with it off the tiles hide and come back', (tester) async {
    setWindow(tester, area);
    final src = FakeCamSource();
    final hub = activeHub(src);
    hub.chat.open();
    await tester.pumpWidget(layer(hub));
    await tester.pump();
    await tester.pump();
    await tester.tap(find.byKey(const Key('sense-call-hide')), warnIfMissed: false);
    await tester.pump();
    expect(find.byKey(const Key('sense-call-tiles')), findsOneWidget);
    await hub.stopCamera();
    await tester.pump();
    await tester.tap(find.byKey(const Key('sense-call-hide')), warnIfMissed: false);
    await tester.pump();
    expect(find.byKey(const Key('sense-call-tiles')), findsNothing);
    expect(find.byKey(const Key('sense-call-show')), findsOneWidget);
    await tester.tap(find.byKey(const Key('sense-call-show')));
    await tester.pump();
    expect(find.byKey(const Key('sense-call-tiles')), findsOneWidget);
    await done(tester, [hub]);
  });

  testWidgets('G-B4 strip: blocked faded "yetki yok", older side "yalnız sesli" without Kamera', (tester) async {
    setWindow(tester, area);
    final src = FakeCamSource(me: 'blocked');
    final hub = activeHub(src);
    await tester.pumpWidget(layer(hub));
    await tester.pump();
    expect(find.text(SenseCallStrings.stBlocked), findsOneWidget);
    await tester.tap(find.byKey(const Key('sense-call-cam')), warnIfMissed: false);
    await tester.pump();
    expect(src.starts, isEmpty);
    src
      ..me = 'off'
      ..peerSupported = false;
    hub.refresh();
    await tester.pump();
    expect(find.byKey(const Key('sense-call-cam')), findsNothing);
    expect(find.text(SenseCallStrings.stVoiceOnly), findsOneWidget);
    expect(find.text(SenseCallStrings.old), findsOneWidget);
    await done(tester, [hub]);
  });

  testWidgets('G-B3: the other side\'s microphone off → red "sessiz" by its name', (tester) async {
    setWindow(tester, area);
    final src = FakeCamSource(peerMic: 'off');
    final hub = activeHub(src);
    await tester.pumpWidget(layer(hub));
    await tester.pump();
    expect(find.byKey(const Key('sense-call-name-muted')), findsOneWidget);
    await done(tester, [hub]);
  });

  testWidgets('no GÖR-B body yet: no tiles, the voice call row as before', (tester) async {
    setWindow(tester, area);
    final hub = activeHub(FakeCamSource(available: false));
    hub.chat.open();
    await tester.pumpWidget(layer(hub));
    await tester.pump();
    expect(find.byKey(const Key('sense-call-tiles')), findsNothing);
    expect(find.byKey(const Key('sense-call-hint')), findsNothing);
    expect(find.byKey(const Key('sense-mic-button')), findsOneWidget);
    await done(tester, [hub]);
  });

  testWidgets('call ends: tiles go, the camera is off, the icon has no camera ring', (tester) async {
    setWindow(tester, area);
    final src = FakeCamSource();
    final hub = activeHub(src);
    await tester.pumpWidget(layer(hub));
    await tester.pump();
    await tester.pump();
    expect(find.byKey(const Key('sense-chat-icon-cam-ring')), findsOneWidget);
    await tester.tap(find.byKey(const Key('sense-call-strip-end')));
    await tester.pump();
    expect(find.byKey(const Key('sense-call-tiles')), findsNothing);
    expect(src.stops, 1);
    expect(find.byKey(const Key('sense-chat-icon-cam-ring')), findsNothing);
    await done(tester, [hub]);
  });

  testWidgets('ringing card: "görüntülü arıyor" with Reddet / Kabul et; "sesli" for an older side', (tester) async {
    setWindow(tester, area);
    final src = FakeCamSource();
    final c = makeController(call: FakeCall());
    final hub = SenseCallHub(key: 'r', source: src, chat: c, pictures: false);
    final flow = SenseCallFlow(chat: c);
    await tester.pumpWidget(layer(hub, flow: flow));
    c.setPhase(SenseCallPhase.incoming);
    await tester.pump();
    expect(find.text('Sahadaki kişi görüntülü arıyor'), findsWidgets);
    expect(find.byKey(const Key('sense-call-card-accept')), findsOneWidget);
    src.peerSupported = false;
    c.setPhase(SenseCallPhase.idle);
    c.setPhase(SenseCallPhase.incoming);
    await tester.pump();
    expect(find.text('Sahadaki kişi sesli arıyor'), findsWidgets);
    await tester.tap(find.byKey(const Key('sense-call-card-reject')));
    await tester.pump();
    expect(c.phase, SenseCallPhase.idle);
    expect(find.byKey(const Key('sense-call-card-none')), findsOneWidget);
    await done(tester, [flow, hub]);
  });

  testWidgets('caller: "aranıyor…" + İptal; İptal ends without "reddedildi"', (tester) async {
    setWindow(tester, area);
    final c = makeController(call: FakeCall());
    final hub = SenseCallHub(key: 'r', source: FakeCamSource(), chat: c, pictures: false);
    final flow = SenseCallFlow(chat: c);
    await tester.pumpWidget(layer(hub, flow: flow));
    c.startCall();
    await tester.pump();
    expect(find.text(SenseCallStrings.calling('Sahadaki kişi')), findsOneWidget);
    await tester.tap(find.byKey(const Key('sense-call-card-cancel')));
    await tester.pump();
    expect(find.byKey(const Key('sense-call-card-declined')), findsNothing);
    await done(tester, [flow, hub]);
  });

  testWidgets('G-D2: Host "Kameran açık" pill and row while the camera is on; Kamerayı kapat', (tester) async {
    setWindow(tester, area);
    final src = FakeCamSource();
    final hub = activeHub(src, key: 'cm-1');
    await tester.pumpWidget(app(Column(children: [SenseCamOnPill(hub: hub), SenseHostCamRow(hub: hub)]), still: true));
    await tester.pump();
    await tester.pump();
    expect(find.byKey(const Key('sense-cam-on-pill')), findsOneWidget);
    expect(find.text(SenseCallStrings.camOnHost), findsNWidgets(2));
    await tester.tap(find.byKey(const Key('sense-host-cam-off')));
    await tester.pump();
    expect(find.byKey(const Key('sense-cam-on-pill')), findsNothing);
    expect(find.text(SenseCallStrings.camOffHost), findsOneWidget);
    src.me = 'blocked';
    hub.refresh();
    await tester.pump();
    expect(find.text(SenseCallStrings.blockedHost), findsOneWidget);
    await done(tester, [hub]);
  });

  testWidgets('H3: camera ring on the icons only while the camera is on', (tester) async {
    await tester.pumpWidget(app(Row(children: [
      SenseChatIcon(onTap: () {}, onDrag: (_) {}, camOn: true),
      SenseHostIcon(onTap: () {}, camOn: true),
      SenseHostIcon(onTap: () {}),
    ]), still: true));
    expect(find.byKey(const Key('sense-chat-icon-cam-ring')), findsOneWidget);
    expect(find.byKey(const Key('sense-host-icon-cam-ring')), findsOneWidget);
  });

  testWidgets('the card is not a popup: it does not close the chat (T7)', (tester) async {
    setWindow(tester, area);
    final c = makeController(call: FakeCall());
    final hub = SenseCallHub(key: 'r', source: FakeCamSource(), chat: c, pictures: false);
    final flow = SenseCallFlow(chat: c);
    c.open();
    await tester.pumpWidget(layer(hub, flow: flow));
    c.startCall();
    await tester.pump();
    expect(find.byType(SenseCallCard), findsOneWidget);
    expect(find.byKey(const Key('sense-chat-popup')), findsOneWidget);
    await done(tester, [flow, hub]);
  });
}
