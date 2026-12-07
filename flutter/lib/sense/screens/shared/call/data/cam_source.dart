// Sense Remote: the camera side of a call (YH O11, S5; ÇK-0 imzaları, GÖR-B gövdesi).
// Controller: `session_sense_cam_*` of the session; Host card: `cm_sense_cam_*` of the
// connection. Every function answers "" when done, a code otherwise ("not_ready" until
// GÖR-B fills the body). Pictures stay in memory (G8: never written, never logged).

import 'dart:typed_data';

import '../../../../../common.dart' show SessionID;
import '../../../../../models/platform_model.dart';

abstract class SenseCamSource {
  /// The core's answer (JSON, see [SenseCamState.parse]). Cheap, synchronous.
  String state();

  /// Latest RGBA picture of `me` or `peer`; empty when there is none.
  Uint8List take(String who);

  /// `{"cameras": [...]}` of this computer.
  Future<String> cameras();

  /// Turns this side's camera on with [deviceId], or switches to it.
  Future<String> start(String deviceId);
  Future<String> stop();

  /// Tells the other side (`state.mic`, G-B3). The microphone itself is the voice
  /// call's ([SenseChatCall.setMuted]).
  Future<String> setMic(bool on);

  /// Windows `ms-settings:privacy-webcam`, macOS Gizlilik → Kamera.
  Future<String> openSettings();

  /// Where the tiles were left on this computer (local option, JSON).
  String readPlace();
  void writePlace(String value);
}

/// Local options: the Controller and the Host remember their tiles separately.
const String kSenseCallPlaceController = 'sense-call-tiles';
const String kSenseCallPlaceHost = 'sense-call-tiles-host';

class SenseSessionCamSource implements SenseCamSource {
  SenseSessionCamSource({required this.sessionId});

  final SessionID sessionId;

  @override
  String state() => bind.sessionSenseCamState(sessionId: sessionId);

  @override
  Uint8List take(String who) => bind.sessionSenseCamTake(sessionId: sessionId, who: who);

  @override
  Future<String> cameras() => bind.mainSenseCameras();

  @override
  Future<String> start(String deviceId) =>
      bind.sessionSenseCamStart(sessionId: sessionId, deviceId: deviceId);

  @override
  Future<String> stop() => bind.sessionSenseCamStop(sessionId: sessionId);

  @override
  Future<String> setMic(bool on) => bind.sessionSenseMicSet(sessionId: sessionId, on: on);

  @override
  Future<String> openSettings() => bind.mainSenseOpenCameraSettings();

  @override
  String readPlace() => bind.mainGetLocalOption(key: kSenseCallPlaceController);

  @override
  void writePlace(String value) =>
      bind.mainSetLocalOption(key: kSenseCallPlaceController, value: value);
}

class SenseHostCamSource implements SenseCamSource {
  SenseHostCamSource({required this.connId});

  /// The CM connection id (Client.id).
  final int connId;

  @override
  String state() => bind.cmSenseCamState(connId: connId);

  @override
  Uint8List take(String who) => bind.cmSenseCamTake(connId: connId, who: who);

  @override
  Future<String> cameras() => bind.mainSenseCameras();

  @override
  Future<String> start(String deviceId) => bind.cmSenseCamStart(connId: connId, deviceId: deviceId);

  @override
  Future<String> stop() => bind.cmSenseCamStop(connId: connId);

  @override
  Future<String> setMic(bool on) => bind.cmSenseMicSet(connId: connId, on: on);

  @override
  Future<String> openSettings() => bind.mainSenseOpenCameraSettings();

  @override
  String readPlace() => bind.mainGetLocalOption(key: kSenseCallPlaceHost);

  @override
  void writePlace(String value) => bind.mainSetLocalOption(key: kSenseCallPlaceHost, value: value);
}
