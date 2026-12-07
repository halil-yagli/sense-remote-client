// Sense Remote (Sürüm 14, GÖR-AR): helpers for the video call tests. The camera side is a
// fake of the ÇK-0 / GÖR-B functions (`session_sense_cam_*`, `cm_sense_cam_*`); goldens
// draw a still in place of the camera picture. Goldens live in test/goldens/call/ and are
// made on CI (sense-golden.yml); until an image exists its test is skipped.

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_hbb/sense/screens/shared/call/call_hub.dart';
import 'package:flutter_hbb/sense/screens/shared/call/data/cam_source.dart';
import 'package:flutter_hbb/sense/screens/shared/chat/chat_controller.dart';
import 'package:flutter_hbb/sense/tokens/sense_tokens.dart';
import 'package:flutter_test/flutter_test.dart';

import '../chat/support.dart';

export '../chat/support.dart' show FakeCall, app, makeController, setWindow, at;

const String kGoldenDir = 'test/goldens/call';

String goldenFile(String name) => '../../goldens/call/$name.png';

bool goldenSkip(String name) => !autoUpdateGoldenFiles && !File('$kGoldenDir/$name.png').existsSync();

/// The core's camera side, as a fake. [me] / [peer] etc. make the `state` answer;
/// `available: false` answers "not_ready" (no GÖR-B body yet).
class FakeCamSource implements SenseCamSource {
  FakeCamSource({
    this.available = true,
    this.me = 'off',
    this.peer = 'on',
    this.peerMic = 'on',
    this.peerSupported = true,
    this.peerGhost = false,
    this.cams = const ['Logitech C920', 'Dahili kamera'],
    this.startResult = '',
    this.place = '',
  });

  bool available;
  String me;
  String peer;
  String peerMic;
  bool peerSupported;
  bool peerGhost;
  List<String> cams;
  String startResult;
  String place;

  final List<String> starts = [];
  int stops = 0;
  final List<bool> mics = [];
  int settings = 0;
  final List<String> takes = [];

  @override
  String state() => available
      ? jsonEncode({
          'me': me,
          'peer': peer,
          'peer_mic': peerMic,
          'peer_supported': peerSupported,
          if (peerGhost) 'peer_ghost': true,
        })
      : '{"error":"not_ready"}';

  @override
  Uint8List take(String who) {
    takes.add(who);
    return Uint8List(16 * 9 * 4);
  }

  @override
  Future<String> cameras() async => jsonEncode({
        'cameras': [
          for (var i = 0; i < cams.length; i++) {'id': 'cam${i + 1}', 'name': cams[i], 'desc': ''},
        ],
        'error': '',
      });

  @override
  Future<String> start(String deviceId) async {
    starts.add(deviceId);
    if (startResult.isEmpty) me = 'on';
    return startResult;
  }

  @override
  Future<String> stop() async {
    stops++;
    me = 'off';
    return '';
  }

  @override
  Future<String> setMic(bool on) async {
    mics.add(on);
    return '';
  }

  @override
  Future<String> openSettings() async {
    settings++;
    return '';
  }

  @override
  String readPlace() => place;

  @override
  void writePlace(String value) => place = value;
}

/// A hub in an accepted call. Timers are long: tests call [SenseCallHub.refresh].
SenseCallHub activeHub(FakeCamSource src, {SenseChatController? chat, FakeCall? call, String key = 's1'}) {
  final c = chat ?? makeController(call: call ?? FakeCall(canMute: true));
  final hub = SenseCallHub(
    key: key,
    source: src,
    chat: c,
    stateEvery: const Duration(hours: 1),
    pictures: false,
  );
  c.setPhase(SenseCallPhase.active);
  return hub;
}

/// Stands in for a camera picture in goldens: dark glow with a head-and-shoulders shape.
class StillPicture extends StatelessWidget {
  const StillPicture({super.key, this.own = false});

  final bool own;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: own
              ? const [SenseColors.raised, SenseColors.glowStart]
              : const [SenseColors.glowStart, SenseColors.glowEnd],
        ),
      ),
      child: LayoutBuilder(builder: (context, c) {
        final h = c.maxHeight;
        return Stack(children: [
          Positioned(
            left: c.maxWidth / 2 - h * 0.14,
            top: h * 0.22,
            child: Container(
              width: h * 0.28,
              height: h * 0.28,
              decoration: const BoxDecoration(shape: BoxShape.circle, color: SenseColors.lineStrong),
            ),
          ),
          Positioned(
            left: c.maxWidth / 2 - h * 0.3,
            top: h * 0.56,
            child: Container(
              width: h * 0.6,
              height: h * 0.5,
              decoration: BoxDecoration(
                color: SenseColors.lineStrong,
                borderRadius: BorderRadius.vertical(top: Radius.circular(h * 0.3)),
              ),
            ),
          ),
        ]);
      }),
    );
  }
}

Widget? stillPicture(bool own) => StillPicture(own: own);
