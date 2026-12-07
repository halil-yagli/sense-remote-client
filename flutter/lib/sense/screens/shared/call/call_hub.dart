// Sense Remote: one connection's video call on the screen side (YH O11, H4 Sürüm 14,
// S5, G8, R1). Follows the chat's call phase; only while a call is accepted it reads the
// core's camera state and pictures and keeps the tiles' place. No call = no timer, no
// picture, no camera (R1 "arama yokken sıfır maliyet").
//
// The camera of this side is turned on by its owner only (G8): accepting / starting a
// video call is that consent, so the first camera starts then; the Kamera button turns
// it off and on. Pictures live in memory only (never written, never logged).

import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart' show Offset;

import '../chat/chat_controller.dart';
import 'data/cam_source.dart';
import 'data/cam_state.dart';
import 'data/tile_place.dart';

/// Hubs alive now, by connection key (Controller: session id; Host: `cm-<conn id>`).
/// One hub owns a connection's camera: a second window of the same session does not
/// draw tiles (G-C1: yalnız ana oturum penceresinde).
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
  }) {
    owner = SenseCallRegistry._claim(key, this);
    _place = SenseTilePlace.decode(_safe(source.readPlace, ''));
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

  /// This hub draws the tiles (the first one of the connection).
  late final bool owner;

  SenseCamState _state = SenseCamState.none;
  SenseTilePlace _place = const SenseTilePlace();
  List<SenseCamDevice> _cams = const [];
  String _camId = '';
  bool _hidden = false;
  bool _micOn = true;
  bool _running = false;
  bool _disposed = false;
  bool _decoding = false;
  Timer? _stateTimer;
  Timer? _frameTimer;
  ui.Image? _peerImage;
  ui.Image? _meImage;

  SenseCamState get state => _state;
  SenseTilePlace get place => _place;
  List<SenseCamDevice> get cameras => _cams;
  String get cameraId => _camId;

  /// "×" hid the tiles (the call goes on). Never while this side's camera is on.
  bool get hidden => _hidden && senseTilesHideable(_state);
  bool get micOn => _micOn;

  /// A call is accepted and this hub follows it.
  bool get running => _running;

  /// The tiles are drawn: an accepted call the core can do video in, by the owner.
  bool get showTiles => owner && _running && _state.video && !hidden;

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

  void _begin() {
    _running = true;
    _hidden = false;
    _micOn = true;
    refresh();
    if (!owner) return;
    _stateTimer = Timer.periodic(stateEvery, (_) => refresh());
    if (pictures) _frameTimer = Timer.periodic(frameEvery, (_) => _readPictures());
    unawaited(_firstCamera());
  }

  Future<void> _firstCamera() async {
    await loadCameras();
    if (!_running || _disposed) return;
    final s = _state;
    if (!s.videoCall || s.me != SenseCamStatus.off || _cams.isEmpty) return;
    await chooseCamera(_camId.isNotEmpty ? _camId : _cams.first.id);
  }

  void _finish() {
    _running = false;
    _stateTimer?.cancel();
    _frameTimer?.cancel();
    _stateTimer = null;
    _frameTimer = null;
    // #193 / G-A3: the call is over, the camera goes off with it.
    if (owner && _state.me == SenseCamStatus.on) unawaited(_safeAsync(source.stop));
    _dropImages();
    _hidden = false;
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

  void _readPictures() {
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
    var left = 0;
    for (final (me, bytes, known) in wants) {
      final size = senseRgbaSize(bytes.length, known);
      if (size == null) continue;
      left++;
      ui.decodeImageFromPixels(bytes, size.w, size.h, ui.PixelFormat.rgba8888, (img) {
        if (_disposed || !_running) {
          img.dispose();
        } else {
          _replace(me: me, image: img);
          _changed();
        }
        if (--left == 0) _decoding = false;
      });
    }
    if (left == 0) _decoding = false;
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
    final r = await _safeAsync(() => source.start(id));
    if (r.isEmpty) _hidden = false;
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

  /// "×": the tiles go, the call goes on. Not while the camera is on (G-B5).
  void hide() {
    if (!senseTilesHideable(_state)) return;
    _hidden = true;
    _changed();
  }

  /// "Kutuları göster" in the chat.
  void show() {
    if (!_hidden) return;
    _hidden = false;
    _changed();
  }

  void toggleMini() => _save(_place.copyWith(mini: !_place.mini));

  void moveTo({Offset? large, Offset? small}) => _save(_place.copyWith(large: large, small: small));

  void _save(SenseTilePlace p) {
    _place = p;
    try {
      source.writePlace(p.encode());
    } catch (_) {}
    _changed();
  }

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    chat.removeListener(_onChat);
    if (_running) {
      _running = false;
      _stateTimer?.cancel();
      _frameTimer?.cancel();
      if (owner && _state.me == SenseCamStatus.on) unawaited(_safeAsync(source.stop));
    }
    _disposed = true;
    _dropImages();
    SenseCallRegistry._release(key, this);
    super.dispose();
  }
}
