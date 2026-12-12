// Sense Remote: what the video call shows (YH O11 G-B3 G-B4 G-B5, G8; prototype P14
// `p14TileHTML`, `p14Strip`). Pure: the core's answer (`session_sense_cam_state` /
// `cm_sense_cam_state`, ÇK-0 imzaları, GÖR-B gövdesi) in, the look of each tile and
// button out. Covered by unit tests without a connection.

import 'dart:convert';
import 'dart:math' as math;

import '../../../../strings/call.dart';

/// Camera of one side. `paused` = held for the link (poor connection, G-G1).
enum SenseCamStatus { on, off, none, denied, busy, blocked, paused }

SenseCamStatus senseCamStatusOf(Object? v) => switch (v) {
      'on' => SenseCamStatus.on,
      'none' => SenseCamStatus.none,
      'denied' => SenseCamStatus.denied,
      'busy' => SenseCamStatus.busy,
      'blocked' => SenseCamStatus.blocked,
      'paused' => SenseCamStatus.paused,
      _ => SenseCamStatus.off,
    };

/// Sürüm 16 (#205): this side's camera is open — on, or held for the link (`paused`: the
/// light is on, nothing is sent). The Kamera button reads it as on and the end of the
/// call closes it.
bool senseOwnCamOpen(SenseCamStatus me) => me == SenseCamStatus.on || me == SenseCamStatus.paused;

/// One picture size (RGBA, tightly packed).
typedef SenseFrameSize = ({int w, int h});

class SenseCamState {
  const SenseCamState({
    this.available = false,
    this.me = SenseCamStatus.off,
    this.peer = SenseCamStatus.off,
    this.peerMic = true,
    this.peerSupported = false,
    this.peerGhost = false,
    this.mePaused = false,
    this.meSize,
    this.peerSize,
  });

  /// The core answers (GÖR-B). False while it says "not_ready" or anything broken:
  /// the call stays the voice call it was before Sürüm 14 (no tiles, no camera).
  final bool available;
  final SenseCamStatus me;
  final SenseCamStatus peer;

  /// The other side's microphone (`state.mic`, G-B3): off = red "sessiz" by its name.
  final bool peerMic;

  /// The other side can do video (v14 ↔ v14). False = older side: voice only, no
  /// Kamera button (G-E5).
  final bool peerSupported;

  /// Host side only: the Controller's ghost mode is on, its picture is not shown
  /// (G-C3); the sound goes on.
  final bool peerGhost;

  /// Sürüm 16 (#205): this side's camera is held by the link — the core says
  /// `me: "on"` + `me_paused: true` (previewed here, nothing sent).
  final bool mePaused;

  /// Own camera open but nothing sent: the stage shows "görüntün gönderilmiyor".
  /// `me: "paused"` is read the same way.
  bool get meHeld => mePaused || me == SenseCamStatus.paused;

  /// Picture sizes when the core gives them (`w`/`h`); else read from the bytes.
  final SenseFrameSize? meSize;
  final SenseFrameSize? peerSize;

  static const SenseCamState none = SenseCamState();

  /// Video tiles are shown (the call itself may be voice only on the other side).
  bool get video => available;

  /// The other side is an older version: "yalnız sesli".
  bool get peerOld => available && !peerSupported;

  /// "görüntülü arıyor" / "sesli arıyor" (G-A1).
  bool get videoCall => available && peerSupported;

  /// Broken or "not_ready" input gives [none], never an exception.
  factory SenseCamState.parse(String raw) {
    try {
      final d = jsonDecode(raw);
      if (d is! Map || d.containsKey('error') || !d.containsKey('me')) return none;
      return SenseCamState(
        available: true,
        me: senseCamStatusOf(d['me']),
        peer: senseCamStatusOf(d['peer']),
        peerMic: d['peer_mic'] != 'off',
        peerSupported: d['peer_supported'] == true,
        peerGhost: d['peer_ghost'] == true,
        mePaused: d['me_paused'] == true,
        meSize: _size(d['me_w'], d['me_h']),
        peerSize: _size(d['peer_w'] ?? d['w'], d['peer_h'] ?? d['h']),
      );
    } catch (_) {
      return none;
    }
  }

  static SenseFrameSize? _size(Object? w, Object? h) =>
      w is int && h is int && w > 0 && h > 0 ? (w: w, h: h) : null;

  @override
  bool operator ==(Object other) =>
      other is SenseCamState &&
      other.available == available &&
      other.me == me &&
      other.peer == peer &&
      other.peerMic == peerMic &&
      other.peerSupported == peerSupported &&
      other.peerGhost == peerGhost &&
      other.mePaused == mePaused &&
      other.meSize == meSize &&
      other.peerSize == peerSize;

  @override
  int get hashCode =>
      Object.hash(available, me, peer, peerMic, peerSupported, peerGhost, mePaused, meSize, peerSize);
}

/// Size of an RGBA picture of [length] bytes: [known] when it matches, else 16:9 (the
/// camera profiles are 640×360, 480×270, 320×180), else null (not drawn).
SenseFrameSize? senseRgbaSize(int length, [SenseFrameSize? known]) {
  if (length <= 0 || length % 4 != 0) return null;
  final px = length ~/ 4;
  if (known != null && known.w * known.h == px) return known;
  // w = 16k, h = 9k → px = 144 k².
  if (px % 144 == 0) {
    final k = math.sqrt(px / 144).round();
    if (144 * k * k == px) return (w: 16 * k, h: 9 * k);
  }
  return null;
}

/// What one tile shows: the picture, or the Sense logo with a title and a line.
class SenseTileLook {
  const SenseTileLook.picture()
      : picture = true,
        title = null,
        line = null;
  const SenseTileLook.note(this.title, [this.line]) : picture = false;

  final bool picture;
  final String? title;
  final String? line;
}

/// Tile of [own] (this side, "Sen") or of the other side.
SenseTileLook senseTileLook(SenseCamState s, {required bool own}) {
  if (!own && s.peerOld) return const SenseTileLook.note(SenseCallStrings.old, SenseCallStrings.oldLine);
  if (!own && s.peerGhost) {
    return const SenseTileLook.note(SenseCallStrings.ghostPeer, SenseCallStrings.ghostPeerLine);
  }
  return switch (own ? s.me : s.peer) {
    SenseCamStatus.on => const SenseTileLook.picture(),
    SenseCamStatus.off => const SenseTileLook.note(SenseCallStrings.camOff),
    SenseCamStatus.none => const SenseTileLook.note(SenseCallStrings.noCam, SenseCallStrings.noCamLine),
    SenseCamStatus.denied => const SenseTileLook.note(SenseCallStrings.denied, SenseCallStrings.deniedLine),
    SenseCamStatus.busy => const SenseTileLook.note(SenseCallStrings.busy, SenseCallStrings.busyLine),
    SenseCamStatus.blocked => const SenseTileLook.note(SenseCallStrings.blocked, SenseCallStrings.blockedLine),
    // Sürüm 16 (#205): own camera held for the link says that the picture is not sent.
    SenseCamStatus.paused => SenseTileLook.note(
        SenseCallStrings.paused, own ? SenseCallStrings.pausedOwnLine : SenseCallStrings.pausedLine),
  };
}

/// Kamera button of the strip. [shown] false: older other side (G-E5, "yalnız sesli").
class SenseCamButtonLook {
  const SenseCamButtonLook({
    required this.shown,
    required this.on,
    required this.enabled,
    required this.opensSettings,
    required this.status,
  });

  final bool shown;
  final bool on;

  /// Blocked by the panel (G-E1): drawn faded, does nothing.
  final bool enabled;

  /// No camera permission: the press opens the system setting (G-B4).
  final bool opensSettings;

  /// Small text after the buttons ("izin yok", "yetki yok", "kullanımda", "yalnız sesli").
  final String? status;
}

SenseCamButtonLook senseCamButtonLook(SenseCamState s) {
  if (s.peerOld) {
    return const SenseCamButtonLook(
        shown: false, on: false, enabled: false, opensSettings: false, status: SenseCallStrings.stVoiceOnly);
  }
  return SenseCamButtonLook(
    shown: true,
    on: senseOwnCamOpen(s.me),
    enabled: s.me != SenseCamStatus.blocked,
    opensSettings: s.me == SenseCamStatus.denied,
    status: switch (s.me) {
      SenseCamStatus.denied => SenseCallStrings.stDenied,
      SenseCamStatus.blocked => SenseCallStrings.stBlocked,
      SenseCamStatus.busy => SenseCallStrings.stBusy,
      _ => null,
    },
  );
}

/// A camera of this computer (`main_sense_cameras`). The name stays on this computer.
class SenseCamDevice {
  const SenseCamDevice({required this.id, required this.name, this.desc = ''});
  final String id;
  final String name;
  final String desc;
}

/// `{"cameras": [{"id", "name", "desc"}], "error": ""}`; broken input = empty list.
List<SenseCamDevice> senseParseCameras(String raw) {
  try {
    final d = jsonDecode(raw);
    final list = d is Map ? d['cameras'] : null;
    if (list is! List) return const [];
    return [
      for (final c in list)
        if (c is Map && c['id'] is String && (c['id'] as String).isNotEmpty)
          SenseCamDevice(
            id: c['id'] as String,
            name: c['name'] is String && (c['name'] as String).isNotEmpty
                ? c['name'] as String
                : SenseCallStrings.defaultCam,
            desc: c['desc'] is String ? c['desc'] as String : '',
          ),
    ];
  } catch (_) {
    return const [];
  }
}

/// "01:35" of a call.
String senseCallMmss(Duration d) {
  final s = d.inSeconds < 0 ? 0 : d.inSeconds;
  return '${(s ~/ 60).toString().padLeft(2, '0')}:${(s % 60).toString().padLeft(2, '0')}';
}
