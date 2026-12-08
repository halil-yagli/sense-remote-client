// Sense Remote (Sürüm 14 GÖR-AR, Sürüm 15 #196 A): the video call on screen — the stage
// inside the chat (O11; no free, dragged camera window), one button row, ⤢ 440 ↔ 640, the
// call card at the icon ("–", another popup), the ringing in the stage or the top card
// (G-A1 G-A2), the Host card with the stage and "Kameran açık" (G-D2), the camera ring on
// the icons (H3).

import 'package:flutter/material.dart';
import 'package:flutter_hbb/models/server_model.dart';
import 'package:flutter_hbb/sense/sense.dart';
import 'package:flutter_hbb/sense/screens/host_live/sense_cm_panel.dart';
import 'package:flutter_hbb/sense/screens/host_live/sense_cm_widgets.dart';
import 'package:flutter_hbb/sense/screens/session/chat_icon/chat_icon.dart';
import 'package:flutter_hbb/sense/screens/session/chat_icon/chat_layer.dart';
import 'package:flutter_hbb/sense/screens/shared/call/call_card.dart';
import 'package:flutter_hbb/sense/screens/shared/call/call_flow.dart';
import 'package:flutter_hbb/sense/screens/shared/call/call_hub.dart';
import 'package:flutter_hbb/sense/screens/shared/call/call_stage.dart';
import 'package:flutter_hbb/sense/screens/shared/call/cam_indicator.dart';
import 'package:flutter_hbb/sense/screens/shared/chat/chat_controller.dart';
import 'package:flutter_hbb/sense/strings/call.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support.dart';

const area = Size(1280, 720);

Widget layer(SenseCallHub hub, {SenseCallFlow? flow, SensePopupController? popups}) => app(
      SizedBox.fromSize(
        size: area,
        child: Overlay(initialEntries: [
          OverlayEntry(
            builder: (_) => SenseChatLayer(
              controller: hub.chat,
              computerName: 'PC',
              animate: false,
              popups: popups,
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

Future<void> settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump();
}

Client halil() => Client(1, true, false, false, 'Halil Y.', '123456789', true, false, false)..file = true;

Widget hostCard(SenseCallHub hub, {SenseCallFlow? flow, ValueChanged<bool>? onAnswer}) => app(
      Align(
        alignment: Alignment.topLeft,
        child: SizedBox(
        width: SenseSizes.popupWidth,
        height: 680,
        child: Overlay(initialEntries: [
          OverlayEntry(
            builder: (_) => SenseHostCard(
              client: halil(),
              chat: hub.chat,
              whoLine: 'Halil Y. · 14 dk',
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
                onAnswerCall: onAnswer ?? (_) {},
              ),
            ),
          ),
        ]),
      ),
      ),
      still: true,
    );

void main() {
  // A failed test must not leave its hub owning the key for the next one.
  tearDown(SenseCallRegistry.reset);

  testWidgets('#196 A: the stage is in the chat — other side large, "Sen" 120×68, one button row', (tester) async {
    setWindow(tester, area);
    final hub = activeHub(FakeCamSource());
    hub.chat.open();
    await tester.pumpWidget(layer(hub));
    await settle(tester);
    final popup = tester.getRect(find.byKey(const Key('sense-chat-popup')));
    expect(popup.width, SenseSizes.popupWidth);
    final stage = tester.getRect(find.byKey(const Key('sense-call-stage')));
    expect(popup.contains(stage.topLeft) && popup.contains(stage.bottomRight), isTrue, reason: 'inside the chat');
    expect(stage.width / stage.height, closeTo(16 / 9, 0.01));
    expect(tester.getSize(find.byKey(const Key('sense-call-view-me'))).width,
        closeTo(SenseCallStageSize.self.width - 2, 0.01));
    final me = tester.getRect(find.byKey(const Key('sense-call-view-me')));
    expect(me.right, lessThan(stage.right));
    expect(me.bottom, lessThan(stage.bottom));
    expect(find.byKey(const Key('sense-call-strip')), findsOneWidget);
    expect(find.byKey(const Key('sense-call-cam')), findsOneWidget);
    expect(find.byKey(const Key('sense-call-mic')), findsOneWidget);
    expect(find.text(SenseCallStrings.endCall), findsOneWidget);
    expect(find.byKey(const Key('sense-call-live')), findsOneWidget);
    // Buttons in one place only: no call row, no wide Mikrofon button.
    expect(find.byKey(const Key('sense-call-end')), findsNothing);
    expect(find.byKey(const Key('sense-mic-button')), findsNothing);
    // No hide / mini / drag tools on the pictures (G-B5).
    expect(find.byKey(const Key('sense-call-hide')), findsNothing);
    expect(find.byKey(const Key('sense-call-mini')), findsNothing);
    expect(tester.takeException(), isNull);
    await done(tester, [hub]);
  });

  testWidgets('⤢ makes the chat 640 px and back; the stage grows with it', (tester) async {
    setWindow(tester, area);
    final hub = activeHub(FakeCamSource());
    hub.chat.open();
    await tester.pumpWidget(layer(hub));
    await settle(tester);
    final small = tester.getSize(find.byKey(const Key('sense-call-stage')));
    await tester.tap(find.byKey(const Key('sense-chat-wide')));
    await settle(tester);
    expect(tester.getSize(find.byKey(const Key('sense-chat-popup'))).width, SenseCallStageSize.wideChat);
    expect(tester.getSize(find.byKey(const Key('sense-call-stage'))).width, greaterThan(small.width));
    expect(tester.takeException(), isNull);
    await tester.tap(find.byKey(const Key('sense-chat-wide')));
    await settle(tester);
    expect(tester.getSize(find.byKey(const Key('sense-chat-popup'))).width, SenseSizes.popupWidth);
    await done(tester, [hub]);
  });

  testWidgets('⤢ never makes the chat wider than the area', (tester) async {
    const narrow = Size(600, 720);
    setWindow(tester, narrow);
    final hub = activeHub(FakeCamSource());
    hub.chat.open();
    hub.toggleWide();
    await tester.pumpWidget(app(
      SizedBox.fromSize(
        size: narrow,
        child: Overlay(initialEntries: [
          OverlayEntry(
            builder: (_) => SenseChatLayer(
              controller: hub.chat,
              computerName: 'PC',
              animate: false,
              callHub: hub,
              callPicture: stillPicture,
            ),
          ),
        ]),
      ),
      still: true,
    ));
    await settle(tester);
    expect(tester.getSize(find.byKey(const Key('sense-chat-popup'))).width,
        lessThanOrEqualTo(narrow.width - 2 * SenseChatLayerSize.popupEdge));
    expect(tester.takeException(), isNull);
    await done(tester, [hub]);
  });

  testWidgets('"–" makes the chat the call card at the icon\'s corner; its header opens the chat', (tester) async {
    setWindow(tester, area);
    final hub = activeHub(FakeCamSource());
    hub.chat.open();
    await tester.pumpWidget(layer(hub));
    await settle(tester);
    await tester.tap(find.byKey(const Key('sense-chat-minimize')));
    await settle(tester);
    expect(find.byKey(const Key('sense-chat-popup')), findsNothing);
    expect(find.byKey(const Key('sense-chat-icon')), findsNothing);
    final card = tester.getRect(find.byKey(const Key('sense-call-mini')));
    expect(card.width, SenseCallStageSize.miniWidth);
    expect(card.right, closeTo(area.width - SenseChatLayerSize.iconInset, 0.01));
    expect(card.bottom, closeTo(area.height - SenseChatLayerSize.iconInset, 0.01));
    expect(tester.getSize(find.byKey(const Key('sense-call-view-me'))).width,
        closeTo(SenseCallStageSize.selfMini.width - 2, 0.01));
    expect(find.text(SenseCallStrings.end), findsOneWidget);
    // Not dragged: a drag on the card does not move it.
    await tester.drag(find.byKey(const Key('sense-call-mini')), const Offset(-300, -200));
    await settle(tester);
    expect(tester.getRect(find.byKey(const Key('sense-call-mini'))), card);
    await tester.tap(find.byKey(const Key('sense-call-mini-head')));
    await settle(tester);
    expect(find.byKey(const Key('sense-chat-popup')), findsOneWidget);
    expect(find.byKey(const Key('sense-call-mini')), findsNothing);
    expect(tester.takeException(), isNull);
    await done(tester, [hub]);
  });

  testWidgets('one popup (T7, the exception): another popup makes the chat the call card, not the icon', (tester) async {
    setWindow(tester, area);
    final hub = activeHub(FakeCamSource());
    final popups = SensePopupController();
    hub.chat.open();
    await tester.pumpWidget(layer(hub, popups: popups));
    await settle(tester);
    popups.open('status', (_) => const SizedBox());
    await settle(tester);
    expect(hub.chat.isOpen, isFalse);
    expect(find.byKey(const Key('sense-call-mini')), findsOneWidget);
    expect(hub.running, isTrue, reason: 'the call and the pictures go on');
    await done(tester, [hub, popups]);
  });

  testWidgets('voice call card stays the icon: no video → "–" gives the icon', (tester) async {
    setWindow(tester, area);
    final hub = activeHub(FakeCamSource(available: false));
    hub.chat.open();
    await tester.pumpWidget(layer(hub));
    await settle(tester);
    expect(find.byKey(const Key('sense-call-stage')), findsNothing);
    expect(find.byKey(const Key('sense-mic-button')), findsOneWidget, reason: 'the voice call row as before');
    expect(find.byKey(const Key('sense-call-end')), findsOneWidget);
    expect(find.byKey(const Key('sense-chat-wide')), findsNothing);
    await tester.tap(find.byKey(const Key('sense-chat-minimize')));
    await settle(tester);
    expect(find.byKey(const Key('sense-chat-icon')), findsOneWidget);
    expect(find.byKey(const Key('sense-call-mini')), findsNothing);
    await done(tester, [hub]);
  });

  testWidgets('G-B4 row: blocked faded "yetki yok", older side "yalnız sesli" without Kamera', (tester) async {
    setWindow(tester, area);
    final src = FakeCamSource(me: 'blocked');
    final hub = activeHub(src);
    hub.chat.open();
    await tester.pumpWidget(layer(hub));
    await settle(tester);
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

  testWidgets('no camera permission: the line under the row opens the system setting', (tester) async {
    setWindow(tester, area);
    final src = FakeCamSource(me: 'denied');
    final hub = activeHub(src);
    hub.chat.open();
    await tester.pumpWidget(layer(hub));
    await settle(tester);
    expect(find.byKey(const Key('sense-call-warn')), findsOneWidget);
    await tester.tap(find.byKey(const Key('sense-call-warn-settings')));
    await tester.pump();
    expect(src.settings, 1);
    await done(tester, [hub]);
  });

  testWidgets('G-B3: the other side\'s microphone off → red "sessiz" by its name', (tester) async {
    setWindow(tester, area);
    final hub = activeHub(FakeCamSource(peerMic: 'off'));
    hub.chat.open();
    await tester.pumpWidget(layer(hub));
    await settle(tester);
    expect(find.byKey(const Key('sense-call-name-muted')), findsOneWidget);
    await done(tester, [hub]);
  });

  testWidgets('call ends from the row: the stage goes, the camera is off, no camera ring', (tester) async {
    setWindow(tester, area);
    final src = FakeCamSource();
    final hub = activeHub(src);
    await tester.pumpWidget(layer(hub));
    await settle(tester);
    // Chat closed during a video call: the call card, its camera ring is on the card's "Sen".
    expect(find.byKey(const Key('sense-call-mini')), findsOneWidget);
    await tester.tap(find.byKey(const Key('sense-call-strip-end')));
    await settle(tester);
    expect(find.byKey(const Key('sense-call-mini')), findsNothing);
    expect(src.stops, 1);
    expect(find.byKey(const Key('sense-chat-icon')), findsOneWidget);
    expect(find.byKey(const Key('sense-chat-icon-cam-ring')), findsNothing);
    await done(tester, [hub]);
  });

  testWidgets('incoming video call opens the chat and rings in its stage; an older side: "sesli" card', (tester) async {
    setWindow(tester, area);
    final src = FakeCamSource();
    final c = makeController(call: FakeCall());
    final hub = SenseCallHub(key: 'r', source: src, chat: c, pictures: false);
    final flow = SenseCallFlow(chat: c);
    await tester.pumpWidget(layer(hub, flow: flow));
    c.setPhase(SenseCallPhase.incoming);
    await settle(tester);
    expect(c.isOpen, isTrue, reason: '#73: an incoming call opens the chat');
    expect(find.byKey(const Key('sense-call-stage-ring')), findsOneWidget);
    expect(find.text('Sahadaki kişi görüntülü arıyor'), findsOneWidget);
    expect(find.byKey(const Key('sense-call-card-incoming')), findsNothing, reason: 'not twice');
    src.peerSupported = false;
    c.setPhase(SenseCallPhase.idle);
    c.setPhase(SenseCallPhase.incoming);
    await settle(tester);
    expect(find.byKey(const Key('sense-call-stage-ring')), findsNothing);
    expect(find.text('Sahadaki kişi sesli arıyor'), findsWidgets);
    await tester.tap(find.byKey(const Key('sense-call-card-reject')));
    await tester.pump();
    expect(c.phase, SenseCallPhase.idle);
    expect(find.byKey(const Key('sense-call-card-none')), findsOneWidget);
    await done(tester, [flow, hub]);
  });

  testWidgets('ringing, chat open: in the stage with Reddet / Kabul et; no top card; no camera before Kabul et', (tester) async {
    setWindow(tester, area);
    final src = FakeCamSource();
    final c = makeController(call: FakeCall());
    final hub = SenseCallHub(key: 'r', source: src, chat: c, pictures: false, stateEvery: const Duration(hours: 1));
    final flow = SenseCallFlow(chat: c);
    c.open();
    await tester.pumpWidget(layer(hub, flow: flow));
    c.setPhase(SenseCallPhase.incoming);
    await settle(tester);
    expect(find.byKey(const Key('sense-call-stage-ring')), findsOneWidget);
    expect(find.text('Sahadaki kişi görüntülü arıyor'), findsOneWidget);
    expect(find.byKey(const Key('sense-call-card-incoming')), findsNothing);
    expect(find.byKey(const Key('sense-chat-wide')), findsNothing);
    expect(src.starts, isEmpty);
    await tester.tap(find.byKey(const Key('sense-call-ring-accept')));
    await settle(tester);
    expect(c.phase, SenseCallPhase.calling, reason: 'answered; the core says when it runs');
    c.setPhase(SenseCallPhase.active);
    await settle(tester);
    await settle(tester);
    expect(find.byKey(const Key('sense-call-stage')), findsOneWidget);
    await done(tester, [flow, hub]);
  });

  testWidgets('caller with the chat open: "aranıyor…" + İptal in the stage; İptal ends without "reddedildi"', (tester) async {
    setWindow(tester, area);
    final c = makeController(call: FakeCall());
    final hub = SenseCallHub(key: 'r', source: FakeCamSource(), chat: c, pictures: false);
    final flow = SenseCallFlow(chat: c);
    c.open();
    await tester.pumpWidget(layer(hub, flow: flow));
    c.startCall();
    await settle(tester);
    expect(find.text(SenseCallStrings.calling('Sahadaki kişi')), findsOneWidget);
    expect(find.byType(SenseCallCard), findsOneWidget);
    expect(find.byKey(const Key('sense-call-card-calling')), findsNothing);
    expect(find.byKey(const Key('sense-chat-popup')), findsOneWidget, reason: 'the card is not a popup (T7)');
    await tester.tap(find.byKey(const Key('sense-call-ring-cancel')));
    await tester.pump();
    expect(c.phase, SenseCallPhase.idle);
    expect(find.byKey(const Key('sense-call-card-declined')), findsNothing);
    await done(tester, [flow, hub]);
  });

  testWidgets('H4 #196 A: the Host card holds the stage; "Kameran açık" row and Kamerayı kapat (G-D2)', (tester) async {
    setWindow(tester, area);
    final src = FakeCamSource();
    final hub = activeHub(src, key: 'cm-1');
    await tester.pumpWidget(hostCard(hub));
    await settle(tester);
    final card = tester.getRect(find.byKey(const Key('sense-host-card')));
    expect(card.width, SenseSizes.popupWidth, reason: 'the window does not grow');
    final stage = tester.getRect(find.byKey(const Key('sense-call-stage')));
    expect(card.contains(stage.topLeft) && card.contains(stage.bottomRight), isTrue);
    expect(find.byKey(const Key('sense-call-strip')), findsOneWidget);
    expect(find.byKey(const Key('sense-call-end')), findsNothing);
    expect(find.text(SenseCallStrings.camOnHost), findsOneWidget);
    expect(find.byKey(const Key('sense-chat-wide')), findsNothing, reason: 'no ⤢ on the Host');
    expect(find.text('Sense Department'), findsWidgets, reason: 'the other side\'s name on the stage');
    await tester.tap(find.byKey(const Key('sense-host-cam-off')));
    await settle(tester);
    expect(find.text(SenseCallStrings.camOffHost), findsOneWidget);
    expect(find.byKey(const Key('sense-call-view-me')), findsOneWidget, reason: '"Sen" stays, with the logo');
    src.me = 'blocked';
    hub.refresh();
    await tester.pump();
    expect(find.text(SenseCallStrings.blockedHost), findsOneWidget);
    expect(tester.takeException(), isNull);
    await done(tester, [hub]);
  });

  testWidgets('H4 #196 A: the Host is called — the ringing in the card\'s stage, Kabul et answers', (tester) async {
    setWindow(tester, area);
    final src = FakeCamSource();
    final c = makeController(call: FakeCall());
    final hub = SenseCallHub(key: 'cm-2', source: src, chat: c, pictures: false);
    final answers = <bool>[];
    await tester.pumpWidget(hostCard(hub, onAnswer: answers.add));
    c.setPhase(SenseCallPhase.incoming);
    await settle(tester);
    expect(find.byKey(const Key('sense-call-stage-ring')), findsOneWidget);
    expect(find.byKey(const Key('sense-host-incoming')), findsNothing);
    await tester.tap(find.byKey(const Key('sense-call-ring-accept')));
    expect(answers, [true]);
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

  testWidgets('G-D2: the Host row only during a video call', (tester) async {
    final src = FakeCamSource(available: false);
    final hub = activeHub(src, key: 'cm-3');
    await tester.pumpWidget(app(SenseHostCamRow(hub: hub), still: true));
    await tester.pump();
    expect(find.byKey(const Key('sense-host-cam-row')), findsNothing);
    await done(tester, [hub]);
  });
}
