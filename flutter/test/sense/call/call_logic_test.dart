// Sense Remote (Sürüm 14, GÖR-AR): the video call's rules without a screen — the core's
// answer, what each view and button shows (G-B4), the hub (⤢ of the chat, #196 A)
// (camera on with the call, off with its end: #193, G-A3, R1), ringing (G-A2, V3) and
// "Kamerayı görüntüle" during a call (G-C2).

import 'dart:io';

import 'package:flutter_hbb/sense/screens/session/lists/rules.dart';
import 'package:flutter_hbb/sense/screens/shared/call/call_flow.dart';
import 'package:flutter_hbb/sense/screens/shared/call/call_hub.dart';
import 'package:flutter_hbb/sense/screens/shared/call/data/cam_state.dart';
import 'package:flutter_hbb/sense/screens/shared/chat/chat_controller.dart';
import 'package:flutter_hbb/sense/screens/shared/chat/chat_entry.dart';
import 'package:flutter_hbb/sense/strings/call.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support.dart';

Future<void> settle() => Future<void>.delayed(Duration.zero);

void main() {
  tearDown(SenseCallRegistry.reset);

  group('core answer (session_sense_cam_state)', () {
    test('"not_ready" and broken text are voice only, never an exception', () {
      for (final raw in ['{"error":"not_ready"}', '', 'x', '[]', '{"me":1}']) {
        final s = SenseCamState.parse(raw);
        if (raw == '{"me":1}') {
          expect(s.available, isTrue);
          expect(s.me, SenseCamStatus.off);
        } else {
          expect(s.available, isFalse, reason: raw);
          expect(s.video, isFalse);
        }
      }
    });

    test('every status of §4.3 is read; peer mic, version and ghost', () {
      for (final v in ['on', 'off', 'none', 'denied', 'busy', 'blocked', 'paused']) {
        expect(SenseCamState.parse('{"me":"$v","peer":"$v"}').me.name, v);
      }
      final s = SenseCamState.parse(
          '{"me":"on","peer":"on","peer_mic":"off","peer_supported":true,"peer_ghost":true,"w":640,"h":360}');
      expect(s.peerMic, isFalse);
      expect(s.videoCall, isTrue);
      expect(s.peerGhost, isTrue);
      expect(s.peerSize, (w: 640, h: 360));
      final old = SenseCamState.parse('{"me":"off","peer":"off","peer_supported":false}');
      expect(old.peerOld, isTrue);
      expect(old.videoCall, isFalse);
    });

    test('the GÖR-B answer (PR #182): peer_ghost and me_w/me_h, peer_w/peer_h', () {
      // Exactly what `StateView::to_json` writes (src/sense/video_call/link.rs).
      final s = SenseCamState.parse('{"me":"on","peer":"on","peer_mic":"on","peer_supported":true,'
          '"peer_ghost":false,"me_w":640,"me_h":480,"peer_w":480,"peer_h":270}');
      expect(s.available, isTrue);
      expect(s.peerGhost, isFalse);
      expect(s.meSize, (w: 640, h: 480));
      expect(s.peerSize, (w: 480, h: 270));
      // A 4:3 picture is drawn at the size the core gives, not guessed as 16:9.
      expect(senseRgbaSize(640 * 480 * 4, s.meSize), (w: 640, h: 480));
      // Host card in ghost mode: the Controller's picture is not shown, the sound goes on.
      final g = SenseCamState.parse('{"me":"off","peer":"on","peer_mic":"on","peer_supported":true,"peer_ghost":true}');
      expect(senseTileLook(g, own: false).picture, isFalse);
      expect(g.meSize, isNull);
      // Outside a call, and a "Kamerayı görüntüle" session, are no call: no tiles.
      expect(SenseCamState.parse('{"error":"no_call"}'), SenseCamState.none);
      expect(SenseCamState.parse('{"error":"no_session"}'), SenseCamState.none);
      expect(SenseCamState.parse('{"view":true,"cam":"on","fps":30}'), SenseCamState.none);
    });

    test('RGBA size: known size, else 16:9 from the bytes, else not drawn', () {
      expect(senseRgbaSize(640 * 360 * 4), (w: 640, h: 360));
      expect(senseRgbaSize(320 * 180 * 4), (w: 320, h: 180));
      expect(senseRgbaSize(480 * 270 * 4), (w: 480, h: 270));
      expect(senseRgbaSize(640 * 480 * 4, (w: 640, h: 480)), (w: 640, h: 480));
      expect(senseRgbaSize(640 * 480 * 4), isNull);
      expect(senseRgbaSize(0), isNull);
      expect(senseRgbaSize(7), isNull);
    });

    test('camera list: names stay, broken items dropped', () {
      final l = senseParseCameras('{"cameras":[{"id":"a","name":"C920"},{"id":""},{"name":"x"},{"id":"b"}]}');
      expect(l.map((c) => c.id), ['a', 'b']);
      expect(l.last.name, SenseCallStrings.defaultCam);
      expect(senseParseCameras('nope'), isEmpty);
    });
  });

  group('G-B4 looks', () {
    SenseCamState st(String me, String peer, {bool supported = true}) =>
        SenseCamState.parse('{"me":"$me","peer":"$peer","peer_supported":$supported}');

    test('each state has its own tile text', () {
      expect(senseTileLook(st('on', 'on'), own: false).picture, isTrue);
      expect(senseTileLook(st('on', 'none'), own: false).title, SenseCallStrings.noCam);
      expect(senseTileLook(st('denied', 'on'), own: true).title, SenseCallStrings.denied);
      expect(senseTileLook(st('busy', 'on'), own: true).title, SenseCallStrings.busy);
      expect(senseTileLook(st('blocked', 'on'), own: true).title, SenseCallStrings.blocked);
      expect(senseTileLook(st('on', 'paused'), own: false).title, SenseCallStrings.paused);
      expect(senseTileLook(st('on', 'paused'), own: false).line, SenseCallStrings.pausedLine);
      // Sürüm 16 (#205): own camera held for the link says the picture is not sent.
      expect(senseTileLook(st('paused', 'on'), own: true).title, SenseCallStrings.paused);
      expect(senseTileLook(st('paused', 'on'), own: true).line, 'Bağlantı zayıf · görüntün gönderilmiyor');
      expect(senseTileLook(st('on', 'off'), own: false).title, SenseCallStrings.camOff);
      expect(senseTileLook(st('off', 'off', supported: false), own: false).title, SenseCallStrings.old);
      expect(senseTileLook(SenseCamState.parse('{"me":"on","peer":"on","peer_supported":true,"peer_ghost":true}'),
              own: false)
          .title,
          SenseCallStrings.ghostPeer);
    });

    test('Sürüm 16 (#205): the core\'s held own camera (me: on + me_paused) is read', () {
      // Exactly as `StateView::to_json` writes it (src/sense/video_call/link.rs).
      final held = SenseCamState.parse(
          '{"me":"on","peer":"on","peer_mic":"on","peer_supported":true,"peer_ghost":false,"me_paused":true}');
      expect(held.me, SenseCamStatus.on);
      expect(held.mePaused, isTrue);
      expect(held.meHeld, isTrue);
      // The preview goes on; the button stays on.
      expect(senseTileLook(held, own: true).picture, isTrue);
      expect(senseCamButtonLook(held).on, isTrue);
      // Field absent = not held; the answer changes when it comes or goes.
      final free = SenseCamState.parse(
          '{"me":"on","peer":"on","peer_mic":"on","peer_supported":true,"peer_ghost":false}');
      expect(free.mePaused, isFalse);
      expect(free.meHeld, isFalse);
      expect(free == held, isFalse);
    });

    test('Kamera button: off/on, blocked faded, denied opens settings, old side hidden', () {
      expect(senseCamButtonLook(st('on', 'on')).on, isTrue);
      // Sürüm 16 (#205): held for the link, the camera is still open: the press turns it off.
      expect(senseCamButtonLook(st('paused', 'on')).on, isTrue);
      expect(senseCamButtonLook(st('paused', 'on')).status, isNull);
      final blocked = senseCamButtonLook(st('blocked', 'on'));
      expect(blocked.enabled, isFalse);
      expect(blocked.status, SenseCallStrings.stBlocked);
      final denied = senseCamButtonLook(st('denied', 'on'));
      expect(denied.opensSettings, isTrue);
      expect(denied.status, SenseCallStrings.stDenied);
      expect(senseCamButtonLook(st('busy', 'on')).status, SenseCallStrings.stBusy);
      final old = senseCamButtonLook(st('off', 'off', supported: false));
      expect(old.shown, isFalse);
      expect(old.status, SenseCallStrings.stVoiceOnly);
    });
  });

  group('hub', () {
    test('accepted video call: the first camera starts (owner\'s consent, G8)', () async {
      final src = FakeCamSource();
      final hub = activeHub(src);
      await settle();
      await settle();
      expect(src.starts, ['cam1']);
      expect(hub.state.me, SenseCamStatus.on);
      expect(hub.showVideo, isTrue);
      expect(SenseCallRegistry.videoOn('s1'), isTrue);
      hub.dispose();
    });

    test('no GÖR-B body yet ("not_ready"): no tiles, no camera — the voice call as before', () async {
      final src = FakeCamSource(available: false);
      final hub = activeHub(src);
      await settle();
      expect(hub.showVideo, isFalse);
      expect(src.starts, isEmpty);
      expect(SenseCallRegistry.videoOn('s1'), isFalse);
      hub.dispose();
    });

    test('Sürüm 19: the core knows the call a moment after the screen (Mac) — the camera still starts',
        () async {
      // The camera list answers at once (macOS); the core registers the call a little later.
      final src = FakeCamSource(available: false);
      final hub = activeHub(src);
      await settle();
      await settle();
      expect(src.starts, isEmpty);
      src.available = true;
      await Future<void>.delayed(const Duration(milliseconds: 250));
      expect(src.starts, ['cam1']);
      expect(hub.state.me, SenseCamStatus.on);
      hub.dispose();
    });

    test('Sürüm 19: a core that never knows the call — no camera after the wait', () async {
      final src = FakeCamSource(available: false);
      final hub = activeHub(src);
      await Future<void>.delayed(SenseCallHub.firstCameraWait + const Duration(milliseconds: 300));
      src.available = true;
      await Future<void>.delayed(const Duration(milliseconds: 250));
      expect(src.starts, isEmpty);
      hub.dispose();
    });

    test('Sürüm 19: a call ended while waiting does not start the next call\'s camera twice', () async {
      final src = FakeCamSource(available: false);
      final hub = activeHub(src);
      await settle();
      await hub.chat.endCall();
      hub.chat.setPhase(SenseCallPhase.active);
      await settle();
      src.available = true;
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(src.starts, ['cam1']);
      hub.dispose();
    });

    test('older other side, blocked or no permission: the camera is not started', () async {
      for (final src in [
        FakeCamSource(peerSupported: false),
        FakeCamSource(me: 'blocked'),
        FakeCamSource(me: 'denied'),
        FakeCamSource(cams: const []),
      ]) {
        final hub = activeHub(src);
        await settle();
        await settle();
        expect(src.starts, isEmpty);
        hub.dispose();
        SenseCallRegistry.reset();
      }
    });

    test('#193 / G-A3: the call ends → the camera goes off; no timers left (R1)', () async {
      final src = FakeCamSource();
      final hub = activeHub(src);
      await settle();
      await settle();
      await hub.chat.endCall();
      expect(src.stops, 1);
      expect(hub.running, isFalse);
      expect(hub.showVideo, isFalse);
      hub.dispose();
    });

    test('Sürüm 16 (#205): a camera held for the link also goes off with the call', () async {
      final src = FakeCamSource();
      final hub = activeHub(src);
      await settle();
      await settle();
      src.me = 'paused';
      hub.refresh();
      expect(hub.state.me, SenseCamStatus.paused);
      await hub.chat.endCall();
      expect(src.stops, 1);
      hub.dispose();
    });

    test('closing the window during a call turns the camera off', () async {
      final src = FakeCamSource();
      final hub = activeHub(src);
      await settle();
      await settle();
      hub.dispose();
      expect(src.stops, 1);
    });

    test('#196 A: "Sen" stays while the camera is on or off; ⤢ is for this call only', () async {
      final src = FakeCamSource();
      final hub = activeHub(src);
      await settle();
      await settle();
      expect(hub.showVideo, isTrue);
      await hub.stopCamera();
      expect(hub.showVideo, isTrue, reason: 'the stage stays; there is no hide any more');
      expect(hub.wide, isFalse);
      hub.toggleWide();
      expect(hub.wide, isTrue);
      await hub.chat.endCall();
      expect(hub.wide, isFalse, reason: 'the next call starts at 440 px');
      hub.dispose();
    });

    test('#196 A: a video call rings in the stage; an older side or no GÖR-B body does not', () async {
      final src = FakeCamSource();
      final c = makeController(call: FakeCall());
      final hub = SenseCallHub(key: 'r', source: src, chat: c, pictures: false);
      expect(hub.ringVideo, isFalse);
      c.setPhase(SenseCallPhase.incoming);
      expect(hub.ringVideo, isTrue);
      expect(src.starts, isEmpty, reason: 'G8: no camera before Kabul et');
      c.setPhase(SenseCallPhase.idle);
      src.peerSupported = false;
      c.setPhase(SenseCallPhase.calling);
      expect(hub.ringVideo, isFalse);
      hub.dispose();
    });

    test('microphone: the call\'s mute + the other side is told (G-B3)', () async {
      final call = FakeCall(canMute: true);
      final src = FakeCamSource();
      final hub = activeHub(src, call: call);
      expect(await hub.setMic(false), isTrue);
      expect(call.mutes, [true]);
      await settle();
      // Sürüm 14 (GÖR-B): one call; the core tells the other side with the mute. The
      // camera source has no microphone call any more (SenseCamSource.setMic is gone).
      expect(call.mutes, [true]);
      expect(hub.micOn, isFalse);
      hub.dispose();
    });

    test('Kamera with no permission opens the system setting', () async {
      final src = FakeCamSource(me: 'denied');
      final hub = activeHub(src);
      await settle();
      await hub.toggleCamera();
      expect(src.settings, 1);
      expect(src.starts, isEmpty);
      hub.dispose();
    });

    test('a second window of the same session does not own the camera (G-C1)', () async {
      final src = FakeCamSource();
      final c = makeController(call: FakeCall(canMute: true));
      final a = activeHub(src, chat: c);
      final b = SenseCallHub(key: 's1', source: src, chat: c, stateEvery: const Duration(hours: 1), pictures: false);
      await settle();
      await settle();
      expect(a.owner, isTrue);
      expect(b.owner, isFalse);
      expect(b.showVideo, isFalse);
      expect(src.starts, ['cam1']);
      b.dispose();
      a.dispose();
    });

  });

  group('ringing (G-A2, V3)', () {
    testWidgets('30 sn without an answer: ended here, "Cevap yok" card and one chat line', (tester) async {
      final clock = Clock();
      final call = FakeCall();
      final c = makeController(call: call, now: clock.now);
      final flow = SenseCallFlow(chat: c);
      c.startCall();
      expect(flow.secondsLeft, 30);
      await clock.run(tester, const Duration(seconds: 31));
      expect(flow.outcome, SenseRingOutcome.noAnswer);
      expect(c.phase, SenseCallPhase.idle);
      expect(call.ends, 1);
      final notes = c.entries.whereType<SenseChatNote>().map((e) => e.text).toList();
      expect(notes.single, startsWith('Cevap yok · '));
      await clock.run(tester, const Duration(seconds: 10));
      expect(flow.outcome, SenseRingOutcome.none);
      flow.dispose();
    });

    testWidgets('the other side declines → "Arama reddedildi"; our İptal does not', (tester) async {
      final clock = Clock();
      final c = makeController(now: clock.now);
      final flow = SenseCallFlow(chat: c);
      c.setPhase(SenseCallPhase.calling);
      c.setPhase(SenseCallPhase.idle);
      expect(flow.outcome, SenseRingOutcome.declined);
      flow.close();
      c.startCall();
      c.endCall();
      expect(flow.outcome, SenseRingOutcome.none);
      flow.dispose();
    });

    testWidgets('incoming that ends unanswered → "Cevapsız arama"; Reddet → nothing; ring once', (tester) async {
      final clock = Clock();
      var rings = 0;
      final c = makeController(now: clock.now);
      final flow = SenseCallFlow(chat: c, onIncoming: () => rings++);
      c.setPhase(SenseCallPhase.incoming);
      expect(rings, 1);
      c.setPhase(SenseCallPhase.idle);
      expect(c.entries.whereType<SenseChatNote>().single.text, startsWith('Cevapsız arama · '));
      c.setPhase(SenseCallPhase.incoming);
      c.endCall();
      expect(c.entries.whereType<SenseChatNote>(), hasLength(1));
      // Host "Reddet" goes through the connection manager.
      c.setPhase(SenseCallPhase.incoming);
      c.noteEndedHere();
      c.setPhase(SenseCallPhase.idle);
      expect(c.entries.whereType<SenseChatNote>(), hasLength(1));
      expect(rings, 3);
      flow.dispose();
    });

    testWidgets('a call that ran → "Görüşme bitti · 01:35"', (tester) async {
      final clock = Clock();
      final c = makeController(now: clock.now);
      final flow = SenseCallFlow(chat: c);
      c.setPhase(SenseCallPhase.active);
      clock.t = clock.t.add(const Duration(seconds: 95));
      c.setPhase(SenseCallPhase.idle);
      expect(c.entries.whereType<SenseChatNote>().single.text, SenseCallStrings.noteEnded('01:35'));
      flow.dispose();
    });
  });

  test('G-C2: "Kamerayı görüntüle" grey during a video call', () {
    const f = SensePeerFacts(viewCameraSupported: true);
    expect(SenseRules.viewCamera(f), isTrue);
    expect(SenseRules.viewCameraInCall(f), isFalse);
    expect(SenseRules.viewCameraInCall(const SensePeerFacts(viewCameraSupported: true, videoCallOn: true)), isTrue);
  });

  test('#195: no screen sharing words anywhere in the app', () {
    final bad = RegExp(r'ekran(ı|ini)?\s+paylaş', caseSensitive: false);
    final hits = <String>[];
    for (final f in Directory('lib/sense').listSync(recursive: true).whereType<File>()) {
      if (!f.path.endsWith('.dart')) continue;
      if (bad.hasMatch(f.readAsStringSync())) hits.add(f.path);
    }
    expect(hits, isEmpty);
  });
}

/// A clock the chat reads, moved together with the test's timers.
class Clock {
  DateTime t = DateTime(2026, 12, 7, 14, 2);
  DateTime now() => t;

  Future<void> run(WidgetTester tester, Duration d) async {
    for (var i = 0; i < d.inSeconds; i++) {
      t = t.add(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
    }
  }
}
