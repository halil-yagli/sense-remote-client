// Sense Remote: one connection's video call on the screen side (YH O11, H4 Sürüm 14,
// S5, G8, R1; Sürüm 15 #196: the pictures live inside the chat). Follows the chat's call
// phase; only while a call is accepted it reads the core's camera state and pictures. No
// call = no timer, no picture, no camera (R1 "arama yokken sıfır maliyet").
//
// The camera of this side is turned on by its owner only (G8): accepting / starting a
// video call is that consent, so the first camera starts then; the Kamera button turns
// it off and on. Pictures live in memory only (never written, never logged).

import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';

import '../../../diag_log.dart' show senseUiEvent;
import '../chat/chat_controller.dart';
import 'data/cam_source.dart';
import 'data/cam_state.dart';

/// Turns one tightly packed RGBA picture into an image. Throws (or fails the future) when the
/// engine cannot make it.
typedef SenseRgbaDecoder = Future<ui.Image> Function(Uint8List rgba, int width, int height);

/// The default [SenseRgbaDecoder]. Unlike `ui.decodeImageFromPixels` (whose callback never runs
/// when decoding fails), a failure here reaches the caller.
Future<ui.Image> senseDecodeRgba(Uint8List rgba, int width, int height) async {
  final buffer = await ui.ImmutableBuffer.fromUint8List(rgba);
  ui.ImageDescriptor? descriptor;
  ui.Codec? codec;
  try {
    descriptor = ui.ImageDescriptor.raw(buffer,
        width: width, height: height, pixelFormat: ui.PixelFormat.rgba8888);
    codec = await descriptor.instantiateCodec();
    final frame = await codec.getNextFrame();
    return frame.image;
  } finally {
    codec?.dispose();
    descriptor?.dispose();
    buffer.dispose();
  }
}

/// Hubs alive now, by connection key (Controller: session id; Host: `cm-<conn id>`).
/// One hub owns a connection's camera: a second window of the same session does not
/// draw the pictures (G-C1: yalnız ana oturum penceresinde).
abstract final class SenseCallRegistry {
  static final Map<String, SenseCallHub> _hubs = {};

  static SenseCallHub? of(String key) => _hubs[key];

  /// G-C2: a video call runs on [key] ("Kamerayı görüntüle" is grey).
  static bool videoOn(String key) {
    final h = _hubs[key];
    return h != null && h.running && h.state.video;
  }

  static bool _claim(String key, SenseCallHub hub) {
    final cur = _hubs[key];
    if (cur != null && cur != hub) return false;
    _hubs[key] = hub;
    return true;
  }

  static void _release(String key, SenseCallHub hub) {
    if (_hubs[key] == hub) _hubs.remove(key);
  }

  @visibleForTesting
  static void reset() => _hubs.clear();
}

class SenseCallHub extends ChangeNotifier {
  SenseCallHub({
    required this.key,
    required this.source,
    required this.chat,
    this.stateEvery = const Duration(milliseconds: 250),
    this.frameEvery = const Duration(milliseconds: 66),
    this.pictures = true,
    @visibleForTesting SenseRgbaDecoder? decode,
  }) : _decode = decode ?? senseDecodeRgba {
    owner = SenseCallRegistry._claim(key, this);
    chat.addListener(_onChat);
    _onChat();
  }

  final String key;
  final SenseCamSource source;
  final SenseChatController chat;

  /// How often the core's state is read during a call (G-B3/G-B4 changes).
  final Duration stateEvery;

  /// Picture rate (≈15 fps, the camera profile's top rate).
  final Duration frameEvery;

  /// Reads pictures (tests and goldens turn it off).
  final bool pictures;

  final SenseRgbaDecoder _decode;

  /// A failed decoding was written to the event record (once per hub: a broken stream would
  /// otherwise write fifteen lines a second).
  bool _decodeErrorLogged = false;

  /// This hub draws the pictures (the first one of the connection).
  late final bool owner;

  SenseCamState _state = SenseCamState.none;
  List<SenseCamDevice> _cams = const [];
  String _camId = '';
  bool _wide = false;
  bool _micOn = true;
  bool _running = false;
  bool _disposed = false;
  bool _decoding = false;
  Timer? _stateTimer;
  Timer? _frameTimer;
  ui.Image? _peerImage;
  ui.Image? _meImage;

  SenseCamState get state => _state;
  List<SenseCamDevice> get cameras => _cams;
  String get cameraId => _camId;

  /// Sürüm 15 (#196 A): ⤢ widened the chat (440 → 640 px) for a larger picture. In
  /// memory, for this call only.
  bool get wide => _wide;
  bool get micOn => _micOn;

  /// A call is accepted and this hub follows it.
  bool get running => _running;

  /// The pictures are drawn in the chat: an accepted call the core can do video in, by
  /// the owner (G-C1). "Sen" is never hidden while they show (G-B5).
  bool get showVideo => owner && _running && _state.video;

  /// The ringing is drawn in the chat's stage: a video call (G-A1) not answered yet.
  bool get ringVideo =>
      owner &&
      !_running &&
      (chat.phase == SenseCallPhase.calling || chat.phase == SenseCallPhase.incoming) &&
      _state.videoCall;

  ui.Image? get peerImage => _peerImage;
  ui.Image? get meImage => _meImage;

  static T _safe<T>(T Function() f, T fallback) {
    try {
      return f();
    } catch (_) {
      return fallback;
    }
  }

  // ---- phase ----

  void _onChat() {
    final active = chat.phase == SenseCallPhase.active;
    if (active && !_running) {
      _begin();
    } else if (!active && _running) {
      _finish();
    } else if (!active && chat.phase != SenseCallPhase.idle) {
      // Ringing: read once, for "görüntülü / sesli arıyor" (G-A1).
      refresh();
    }
  }

  /// Sürüm 19: which accepted call this is; a first-camera wait of an earlier call stops.
  int _callGen = 0;

  void _begin() {
    _callGen++;
    _running = true;
    _decoding = false;
    _wide = false;
    _micOn = true;
    refresh();
    if (!owner) return;
    _stateTimer = Timer.periodic(stateEvery, (_) => refresh());
    if (pictures) _frameTimer = Timer.periodic(frameEvery, (_) => unawaited(_readPictures()));
    unawaited(_firstCamera());
  }

  /// Sürüm 19 (kamera): how long the first camera waits for the core to know the call.
  static const Duration firstCameraWait = Duration(seconds: 3);
  static const Duration _firstCameraStep = Duration(milliseconds: 100);

  /// Sürüm 19: the state is read again until the core knows the call (or [firstCameraWait]
  /// passed). Before, it was read once at the start: on a Mac the camera list comes back at
  /// once (Windows opens every camera first), so a call the core had not registered yet was
  /// taken for "no video" and the camera never started.
  Future<void> _firstCamera() async {
    final gen = _callGen;
    bool current() => _running && !_disposed && gen == _callGen;
    await loadCameras();
    // Counted steps, not the clock: a clock change cannot stretch or cut the wait.
    final steps = firstCameraWait.inMilliseconds ~/ _firstCameraStep.inMilliseconds;
    var known = false;
    for (var i = 0; current() && i <= steps; i++) {
      refresh();
      known = _state.available;
      if (known || i == steps || !await _waitStep()) break;
    }
    // Past the wait the camera stays off (the Kamera button still works).
    if (!current() || !known) return;
    final s = _state;
    if (!s.videoCall || s.me != SenseCamStatus.off || _cams.isEmpty) return;
    await chooseCamera(_camId.isNotEmpty ? _camId : _cams.first.id);
  }

  Timer? _stepTimer;
  Completer<bool>? _step;

  /// One [_firstCameraStep]; false when the call ended or the hub went meanwhile (the timer
  /// is cancelled then, so no timer outlives the hub).
  Future<bool> _waitStep() {
    final done = Completer<bool>();
    _step = done;
    _stepTimer = Timer(_firstCameraStep, () {
      _stepTimer = null;
      _step = null;
      done.complete(true);
    });
    return done.future;
  }

  void _cancelStep() {
    _stepTimer?.cancel();
    _stepTimer = null;
    final s = _step;
    _step = null;
    if (s != null && !s.isCompleted) s.complete(false);
  }

  void _finish() {
    _cancelStep();
    _running = false;
    _stateTimer?.cancel();
    _frameTimer?.cancel();
    _stateTimer = null;
    _frameTimer = null;
    // #193 / G-A3: the call is over, the camera goes off with it.
    if (owner && senseOwnCamOpen(_state.me)) unawaited(_safeAsync(source.stop));
    _dropImages();
    _wide = false;
    refresh();
    _changed();
  }

  static Future<String> _safeAsync(Future<String> Function() f) async {
    try {
      return await f();
    } catch (_) {
      return 'error';
    }
  }

  /// Reads the core's state now.
  void refresh() {
    final next = SenseCamState.parse(_safe(source.state, ''));
    if (next == _state) return;
    _state = next;
    if (next.me != SenseCamStatus.on) _replace(me: true, image: null);
    if (next.peer != SenseCamStatus.on || next.peerGhost) _replace(me: false, image: null);
    _changed();
  }

  // ---- pictures ----

  /// One round of [frameEvery] now (tests).
  @visibleForTesting
  Future<void> readPicturesNow() => _readPictures();

  /// Sürüm 15 (inceleme 2026-12-10, Bulgu 2): `_decoding` is cleared whatever happens. Before,
  /// `ui.decodeImageFromPixels` never called back on a failure, so one failed picture left
  /// `_decoding` set and no picture of either side was drawn again in this window.
  Future<void> _readPictures() async {
    if (_decoding || !_running || _disposed) return;
    final wants = <(bool, Uint8List, SenseFrameSize?)>[];
    if (_state.peer == SenseCamStatus.on && !_state.peerGhost) {
      wants.add((false, _safe(() => source.take('peer'), Uint8List(0)), _state.peerSize));
    }
    if (_state.me == SenseCamStatus.on) {
      wants.add((true, _safe(() => source.take('me'), Uint8List(0)), _state.meSize));
    }
    if (wants.isEmpty) return;
    _decoding = true;
    try {
      await Future.wait([
        for (final (me, bytes, known) in wants)
          if (senseRgbaSize(bytes.length, known) case final size?) _decodeOne(me, bytes, size),
      ]);
    } finally {
      _decoding = false;
    }
  }

  Future<void> _decodeOne(bool me, Uint8List bytes, SenseFrameSize size) async {
    final ui.Image img;
    try {
      img = await _decode(bytes, size.w, size.h);
    } catch (e) {
      // The picture is skipped; the next one is tried again. Never the picture itself.
      if (!_decodeErrorLogged) {
        _decodeErrorLogged = true;
        senseUiEvent('call_picture_error', {'who': me ? 'me' : 'peer', 'hata': '$e'});
      }
      return;
    }
    if (_disposed || !_running) {
      img.dispose();
      return;
    }
    _replace(me: me, image: img);
    _changed();
  }

  void _replace({required bool me, required ui.Image? image}) {
    final old = me ? _meImage : _peerImage;
    if (identical(old, image)) return;
    if (me) {
      _meImage = image;
    } else {
      _peerImage = image;
    }
    old?.dispose();
  }

  void _dropImages() {
    _replace(me: true, image: null);
    _replace(me: false, image: null);
  }

  // ---- actions ----

  Future<void> loadCameras() async {
    final list = senseParseCameras(await _safeAsync(source.cameras));
    if (_disposed) return;
    _cams = list;
    if (_camId.isNotEmpty && !list.any((c) => c.id == _camId)) _camId = '';
    _changed();
  }

  /// Camera from the list (switch ≤1,5 sn is the core's, G-B2).
  Future<void> chooseCamera(String id) async {
    if (!owner || !_running) return;
    _camId = id;
    await _safeAsync(() => source.start(id));
    refresh();
    _changed();
  }

  /// "Kamerayı kapat".
  Future<void> stopCamera() async {
    if (!owner) return;
    await _safeAsync(source.stop);
    refresh();
    _changed();
  }

  /// The Kamera button: off ↔ on; without permission it opens the system setting.
  Future<void> toggleCamera() async {
    final look = senseCamButtonLook(_state);
    if (!look.shown || !look.enabled) return;
    if (look.opensSettings) {
      await _safeAsync(source.openSettings);
      return;
    }
    if (look.on) return stopCamera();
    if (_cams.isEmpty) await loadCameras();
    if (_cams.isEmpty) {
      refresh();
      return;
    }
    await chooseCamera(_camId.isNotEmpty ? _camId : _cams.first.id);
  }

  /// The Mikrofon button: the voice call's microphone + the other side is told.
  Future<bool> setMic(bool on) async {
    bool ok;
    try {
      ok = await chat.call.setMuted(!on);
    } catch (_) {
      ok = false;
    }
    if (!ok || _disposed) return ok;
    // Sürüm 14 (GÖR-B): the core tells the other side with the mute itself (`state.mic`);
    // no second call.
    _micOn = on;
    _changed();
    return true;
  }

  /// ⤢ (#196 A): the chat 440 ↔ 640 px.
  void toggleWide() {
    _wide = !_wide;
    _changed();
  }

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    chat.removeListener(_onChat);
    _cancelStep();
    if (_running) {
      _running = false;
      _stateTimer?.cancel();
      _frameTimer?.cancel();
      if (owner && senseOwnCamOpen(_state.me)) unawaited(_safeAsync(source.stop));
    }
    _disposed = true;
    _dropImages();
    SenseCallRegistry._release(key, this);
    super.dispose();
  }
}
