// Sense Remote: the frame rate the session shows (karar #152).
//
// Shown rate = frames really drawn on the Controller: the frames the decoder handed to the
// renderer (RustDesk's per-display count) capped by this screen's refresh rate (a 144 Hz
// Host on a 120 Hz Controller shows 120). Flutter's frame timings are not used: a frame that
// only updates the remote picture's texture is redrawn with `DrawLastLayerTrees`, which does
// not report timings, so they count the window's own UI frames only (Sürüm 22 showed ~4 fps
// for a picture that moved at 13-30). RustDesk sends a frame
// only when the picture changed, so a still screen measures 0 on a healthy link; then the
// last rate measured while the picture moved is shown (last [kSenseRecentFpsWindow]), and
// before any movement the reachable rate (Host refresh rate capped by the session's frame
// limit) with the hint "henüz ölçülmedi".
import 'dart:math' as math;
import 'dart:ui' show PlatformDispatcher;

import 'package:flutter/foundation.dart';

import '../../../../consts.dart' show kRemoteImageQualityCustom;

/// The Host's frame cap when the viewer sent none (RustDesk `video_qos::FPS`).
const int kSenseDefaultFpsCap = 30;

/// How long a rate measured while the picture moved stands in for a still screen.
const Duration kSenseRecentFpsWindow = Duration(seconds: 60);

/// Sürüm 12 (U168c): what a Controller asks for on a direct connection with a stock quality
/// (`src/sense/fps_policy.rs` `DIRECT_FPS_CAP`).
const int kSenseDirectFpsCap = 60;

/// The session's frame limit, the core's rule (`fps_policy::controller_fps_ceiling`): under
/// "Özel kalite" the person's own frame rate (5–120, else the default 30); with a stock quality
/// 60 on a direct connection, 30 relayed. The Host then caps it by its refresh rate
/// ([senseReachableFps]).
int senseSessionFpsCap({String? imageQuality, int? customFps, bool direct = false}) {
  if (imageQuality == kRemoteImageQualityCustom) {
    return customFps != null && customFps >= 5 && customFps <= 120 ? customFps : kSenseDefaultFpsCap;
  }
  return direct ? kSenseDirectFpsCap : kSenseDefaultFpsCap;
}

/// The smaller of the Host display's refresh rate (when known) and the session's cap.
int senseReachableFps({double? refreshHz, required int cap}) {
  final hz = refreshHz?.round();
  return hz == null || hz <= 0 ? cap : math.min(hz, cap);
}

/// Frames drawn this second: the decoded count, capped by this screen's refresh rate when
/// that is known (the screen can show no more frames than it refreshes).
int senseDrawnFps({required int decoded, double? screenHz}) {
  final hz = screenHz == null || !screenHz.isFinite ? 0 : screenHz.round();
  return hz <= 0 ? decoded : math.min(decoded, hz);
}

/// The fastest refresh rate of the screens showing this engine's windows (null = unknown).
double? senseScreenHz() {
  try {
    double? best;
    for (final view in PlatformDispatcher.instance.views) {
      final hz = view.display.refreshRate;
      if (hz.isFinite && hz > 0 && (best == null || hz > best)) best = hz;
    }
    return best;
  } catch (_) {
    return null; // the embedder has not reported a display yet
  }
}

/// Remembers the rates measured while the picture moved. Pure Dart; time is passed in.
class SenseFrameMeter {
  final List<({Duration at, int fps})> _moving = [];

  /// One reading per second; [still] = the screen was not changing (no movement to count).
  void add({required Duration at, required int fps, required bool still}) {
    _moving.removeWhere((e) => at - e.at > kSenseRecentFpsWindow);
    if (!still && fps > 0) _moving.add((at: at, fps: fps));
  }

  /// The best rate measured while the picture moved in the last [kSenseRecentFpsWindow]
  /// (the tail of a movement is slow; the best second is what the picture flows at).
  int? recent(Duration now) {
    int? best;
    for (final e in _moving) {
      if (now - e.at > kSenseRecentFpsWindow) continue;
      if (best == null || e.fps > best) best = e.fps;
    }
    return best;
  }
}

/// What the bar's backend measured for one connection; the connection card reads it.
@immutable
class SenseFrameInfo {
  const SenseFrameInfo({this.drawnFps, this.recentFps, this.reachableFps, this.remoteHz});

  /// Frames drawn in the last second (moving picture).
  final int? drawnFps;

  /// Best rate measured while the picture moved lately (null = not measured yet).
  final int? recentFps;

  /// Host refresh rate capped by the session's frame limit.
  final int? reachableFps;

  /// The watched Host display's refresh rate (Hz), when known.
  final int? remoteHz;
}

/// One value per connection (peer id).
class SenseFrameCap {
  SenseFrameCap._();

  static final Map<String, ValueNotifier<SenseFrameInfo>> _byId = {};

  static ValueNotifier<SenseFrameInfo> of(String id) =>
      _byId.putIfAbsent(id, () => ValueNotifier(const SenseFrameInfo()));

  static void remove(String id) => _byId.remove(id)?.dispose();

  /// Sürüm 13 (B-8): the session ended: the next one does not show its frame limit.
  static void reset(String id) => _byId[id]?.value = const SenseFrameInfo();
}
