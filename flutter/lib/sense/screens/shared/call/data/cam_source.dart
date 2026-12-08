// Sense Remote: the camera side of a call (YH O11, S5; ÇK-0 imzaları, GÖR-B gövdesi).
// Controller: `session_sense_cam_*` of the session; Host card: `cm_sense_cam_*` of the
// connection. Every function answers "" when done, a code otherwise (GÖR-B, PR #182).
// Pictures stay in memory (G8: never written, never logged).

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

  // Sürüm 14 (GÖR-B): no microphone call here. The voice call's mute
  // ([SenseChatCall.setMuted] → `session_sense_call_set_muted`) also tells the other side
  // (`state.mic`, G-B3); `*_sense_mic_set` stay in the core only for older callers.

  /// Windows `ms-settings:privacy-webcam`, macOS Gizlilik → Kamera.
  Future<String> openSettings();
}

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
  Future<String> openSettings() => bind.mainSenseOpenCameraSettings();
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
  Future<String> openSettings() => bind.mainSenseOpenCameraSettings();
}
