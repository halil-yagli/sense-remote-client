// Sense Remote: the bar of the camera window (YH O6 / O22 "Kamerayı görüntüle"). The same 46 px
// black bar as the session (O1): Sense mark, computer name and a status line. Sürüm 14 (KG,
// O22): the camera choice, "Görüntü al" and "Ekrana dön" moved to the bar under the picture
// (sense_camera_controls.dart, prototype `.cbar`); the picture stays between the two bars and
// neither covers it. Pure widget: the window glue (sense_camera_frame.dart) gives the values.
import 'dart:convert';

import 'package:flutter/material.dart';

import '../../components/sense_dismiss.dart' show SenseDismissLogo;
import '../../components/sense_mark.dart';
import '../../strings/session.dart';
import '../../tokens/sense_tokens.dart';
import '../../tokens/theme.dart';

typedef _S = SenseSessionStrings;

/// Why the camera picture is not there (prototype P14CS). [denied]: the other computer's
/// system camera permission is off (GÖR-B `cam_denied`; not in P14CS, words from P14M `perm`).
enum SenseCameraProblem { none, noAuth, noCamera, busy, denied }

/// What the core says about a "Kamerayı görüntüle" session (GÖR-B, PR #182:
/// `session_sense_cam_state` → `{"view": true, "cam": "on" | "off" | "none" | "denied" | "busy"
/// | "blocked", "fps": n}`). [problem] null = the picture is there (or not known yet).
@immutable
class SenseCameraView {
  const SenseCameraView({this.problem, this.fps = 0});

  final SenseCameraProblem? problem;

  /// Pictures per second of the Host camera (0 = not known yet).
  final int fps;

  /// Anything else (no session yet, a call answer, broken text) = null: the bars keep what
  /// the camera list says.
  static SenseCameraView? parse(String raw) {
    try {
      final d = jsonDecode(raw);
      if (d is! Map || d['view'] != true) return null;
      final fps = d['fps'];
      return SenseCameraView(
        problem: switch (d['cam']) {
          'none' => SenseCameraProblem.noCamera,
          'denied' => SenseCameraProblem.denied,
          'busy' => SenseCameraProblem.busy,
          'blocked' => SenseCameraProblem.noAuth,
          _ => null,
        },
        fps: fps is int && fps > 0 ? fps : 0,
      );
    } catch (_) {
      return null;
    }
  }

  @override
  bool operator ==(Object other) => other is SenseCameraView && other.problem == problem && other.fps == fps;

  @override
  int get hashCode => Object.hash(problem, fps);
}

/// What the camera bars show.
@immutable
class SenseCameraBarState {
  const SenseCameraBarState({
    required this.name,
    this.ready = false,
    this.cameras = 0,
    this.current = 0,
    this.relay,
    this.names,
    this.width = 0,
    this.height = 0,
    this.fps = 0,
    this.problem,
  });

  final String name;

  /// The computer answered (camera list known).
  final bool ready;
  final int cameras;
  final int current;

  /// True relay, false direct, null not known yet.
  final bool? relay;

  /// Device names of the cameras (index = camera), as the computer sends them
  /// (`make_displays_msg` `name`, GÖR-B); null or an empty entry = "Kamera N".
  final List<String>? names;

  /// Picture size of the current camera (0 = not known).
  final int width, height;

  /// Pictures per second of the current camera (GÖR-B; 0 = not known).
  final int fps;

  /// Set by the core when it knows why there is no picture (permission off, camera in use);
  /// null = derived from the camera list.
  final SenseCameraProblem? problem;

  /// The label of camera [i]: its device name or "Kamera N".
  String cameraLabel(int i) {
    final n = (names != null && i >= 0 && i < names!.length) ? names![i].trim() : '';
    return n.isNotEmpty ? n : _S.cameraN(i + 1);
  }

  /// What stands over the picture instead of it.
  SenseCameraProblem get shownProblem =>
      problem ?? (ready && cameras <= 0 ? SenseCameraProblem.noCamera : SenseCameraProblem.none);

  /// "1280×720", null while not known.
  String? get resolution => width > 0 && height > 0 ? '$width×$height' : null;

  /// The chip at the top right (prototype `.cchip`, `CAMS[i][1]`): "1280×720 · 30 fps",
  /// "1280×720", "30 fps"; null while neither is known.
  String? get sizeChip {
    final parts = [if (resolution != null) resolution!, if (fps > 0) _S.cameraFps(fps)];
    return parts.isEmpty ? null : parts.join(' · ');
  }

  /// "Kamera 1 · Doğrudan", "Kamera bağlanıyor…", "Kamera bulunamadı".
  String get line {
    // Y4: with the permission off the line must not say "bağlanıyor" under "yetkisi kapalı".
    if (problem == SenseCameraProblem.noAuth) return cameraLabel(current);
    if (!ready) return _S.cameraConnecting;
    if (cameras <= 0) return _S.cameraNone;
    final path = relay == null ? null : (relay! ? _S.relay : _S.direct);
    final cam = cameraLabel(current);
    return path == null ? cam : '$cam · $path';
  }

  /// Camera choice only with more than one camera.
  bool get showChoice => ready && cameras > 1;
}

class SenseCameraBar extends StatelessWidget {
  const SenseCameraBar({
    super.key,
    required this.state,
    this.onDragStart,
    this.onDoubleTap,
    this.scope,
  });

  /// Sürüm 13 (#180): the connection whose cards fly into this logo.
  final String? scope;

  final SenseCameraBarState state;
  final VoidCallback? onDragStart;
  final VoidCallback? onDoubleTap;

  @override
  Widget build(BuildContext context) {
    final s = state;
    final left = Container(
      padding: const EdgeInsets.symmetric(horizontal: 14),
      decoration: const BoxDecoration(border: Border(right: BorderSide(color: SenseColors.line))),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        // Sürüm 13 (#180): the camera window's cards fly into this logo.
        SenseDismissLogo(scope: scope, child: const SenseMark(width: 26, height: 24)),
        const SizedBox(width: 10),
        Flexible(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(s.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: SenseTextStyles.of(weight: SenseFontWeight.bold, height: 1.2)),
            Text(s.line,
                key: const ValueKey('sense-camera-line'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: SenseTextStyles.of(size: SenseFontSize.hintSmall, color: SenseColors.textMuted, height: 1.2)),
          ]),
        ),
      ]),
    );
    void pan(DragStartDetails _) => onDragStart?.call();
    // Sürüm 14 (7a, K183): the window moves / maximises only from the empty bar (the drag
    // area lies under the content). The name block is no button: it moves the window too
    // (no double click there, so the logo is not held back).
    return Container(
      key: const ValueKey('sense-camera-bar'),
      height: SenseSizes.sessionToolbarHeight,
      decoration: const BoxDecoration(
        color: SenseColors.bg,
        border: Border(bottom: BorderSide(color: SenseColors.line)),
      ),
      child: Stack(children: [
        Positioned.fill(
          child: GestureDetector(
            key: const ValueKey('sense-camera-drag'),
            behavior: HitTestBehavior.opaque,
            onPanStart: onDragStart == null ? null : pan,
            onDoubleTap: onDoubleTap,
          ),
        ),
        Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          // Left block at most 360 px; the rest of the bar drags the window.
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 360),
            child: GestureDetector(onPanStart: onDragStart == null ? null : pan, child: left),
          ),
          const Expanded(child: SizedBox.shrink()),
        ]),
      ]),
    );
  }
}
