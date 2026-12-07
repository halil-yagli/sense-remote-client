import 'package:flutter/material.dart';
import 'package:flutter_gpu_texture_renderer/flutter_gpu_texture_renderer.dart';
import 'package:flutter_hbb/common/shared_state.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:get/get.dart';

import '../../common.dart';
import 'package:flutter_hbb/sense/diag_log.dart' show senseUiEvent;
import './platform_model.dart';

import 'package:texture_rgba_renderer/texture_rgba_renderer.dart'
    if (dart.library.html) 'package:flutter_hbb/web/texture_rgba_renderer.dart';

// Sense Remote (Sürüm 14, SB-D; Calisma/inceleme/2026-12-06_siyah-ilk-ekran-kok-neden.md
// KN-2, Ç-3): texture life cycle.
// - A texture destroyed while its asynchronous creation is still running is never bound to
//   the core afterwards: the late `.then` closes it instead ("zombie texture": the core kept
//   writing into a closed texture of a display that was no longer shown).
// - Removing a display keeps its control object, only the ids go to -1: the `Texture` widget
//   listens to the same `RxInt`, and the GPU / pixel choice of the display is kept.
// - The core keeps one pointer per (session, display, kind). A texture clears that pointer only
//   when it is still the one bound there, so a page that is going away never clears the newer
//   page's binding (tree churn, quick 0 → c → 0 display switches).
// The platform calls go through [SenseTextureBackend] so the life cycle is unit-tested.

/// The platform side of the textures (plugins + core binding). Tests replace it.
abstract class SenseTextureBackend {
  int nextRgbaKey();
  Future<int> createRgba(int key);
  Future<int> rgbaPtr(int key);
  Future<void> closeRgba(int key);

  /// Binds [ptr] as the pixel buffer texture of [display] in the core; 0 clears it.
  void bindRgba(SessionID sessionId, int display, int ptr);

  bool get gpuSupported;
  Future<int?> createGpu();
  Future<int?> gpuOutput(int id);
  Future<void> closeGpu(int id);

  /// Binds [output] as the GPU texture of [display] in the core; 0 clears it.
  void bindGpu(SessionID sessionId, int display, int output);
}

class _PlatformTextureBackend implements SenseTextureBackend {
  final _rgba = TextureRgbaRenderer();
  final _gpu = FlutterGpuTextureRenderer();
  bool? _gpuSupported;

  @override
  int nextRgbaKey() => bind.getNextTextureKey();
  @override
  Future<int> createRgba(int key) => _rgba.createTexture(key);
  @override
  Future<int> rgbaPtr(int key) => _rgba.getTexturePtr(key);
  @override
  Future<void> closeRgba(int key) async {
    await _rgba.closeTexture(key);
  }

  @override
  void bindRgba(SessionID sessionId, int display, int ptr) =>
      platformFFI.registerPixelbufferTexture(sessionId, display, ptr);

  @override
  bool get gpuSupported => _gpuSupported ??= bind.mainHasGpuTextureRender();
  @override
  Future<int?> createGpu() => _gpu.registerTexture();
  @override
  Future<int?> gpuOutput(int id) => _gpu.output(id);
  @override
  Future<void> closeGpu(int id) async {
    await _gpu.unregisterTexture(id);
  }

  @override
  void bindGpu(SessionID sessionId, int display, int output) =>
      platformFFI.registerGpuTexture(sessionId, display, output);
}

/// One texture of one display: pixel buffer ([gpu] false) or GPU output ([gpu] true).
class _RenderTexture {
  _RenderTexture(this._model, this.display, this._sessionId, {required this.gpu});

  final TextureModel _model;
  final int display;
  final SessionID _sessionId;
  final bool gpu;

  int _key = -1; // pixel buffer: the renderer key; GPU: the texture id
  int? _id; // the id the `Texture` widget shows
  bool _creating = false;
  bool _cancelled = false;
  bool _destroying = false;
  bool _closed = false;

  String get _kind => gpu ? 'gpu' : 'piksel';
  SenseTextureBackend get _b => _model._backend;

  void _event(String what) => senseUiEvent('texture',
      {'ekran': display, 'tur': _kind, 'id': _id ?? -1, 'olay': what});

  /// Creates the texture and binds it to the core. Completes once it is bound, failed or
  /// abandoned (destroyed before it was ready).
  Future<void> create() async {
    if (gpu && !_b.gpuSupported) return;
    _creating = true;
    try {
      if (gpu) {
        final id = await _b.createGpu();
        if (id == null) {
          _fail();
          return;
        }
        _key = id;
        _id = id;
        if (_cancelled) return await _abandon();
        _model._showId(display, id, gpu: true);
        final output = await _b.gpuOutput(id);
        if (_cancelled) return await _abandon();
        if (output != null) _model._bind(this, _sessionId, display, output);
      } else {
        _key = _b.nextRgbaKey();
        final id = await _b.createRgba(_key);
        if (id == -1) {
          _fail();
          return;
        }
        _id = id;
        if (_cancelled) return await _abandon();
        _model._showId(display, id, gpu: false);
        final ptr = await _b.rgbaPtr(_key);
        if (_cancelled) return await _abandon();
        _model._bind(this, _sessionId, display, ptr);
      }
      _creating = false;
      _event('kuruldu');
      debugPrint('create $_kind texture: display:$display, textureId:$_id');
    } catch (e) {
      debugPrint('Failed to create $_kind texture: $e');
      _fail();
    }
  }

  void _fail() {
    _creating = false;
    _closed = true;
  }

  /// Destroyed before it was ready: never bind it, hide it, close it.
  Future<void> _abandon() async {
    _creating = false;
    _closed = true;
    final id = _id;
    if (id != null) _model._hideIfShowing(display, id, gpu: gpu);
    _event('iptal');
    if (_key != -1) {
      final key = _key;
      _key = -1;
      await (gpu ? _b.closeGpu(key) : _b.closeRgba(key));
    }
  }

  /// Unbinds (when [unregister] and this texture is still the one bound) and closes. A texture
  /// still being created is only marked: its creation closes it when it returns.
  Future<void> destroy(bool unregister) async {
    if (_closed || _destroying) return;
    if (_creating) {
      _cancelled = true;
      return;
    }
    if (_key == -1) return;
    _destroying = true;
    if (!unregister) {
      _model._forget(this, _sessionId, display);
    } else if (_model._unbind(this, _sessionId, display)) {
      // must stop texture render, render unregistered texture cause crash;
      // sleep for a while to avoid the texture is used after it's unregistered.
      await Future.delayed(const Duration(milliseconds: 100));
    }
    final key = _key;
    _key = -1;
    await (gpu ? _b.closeGpu(key) : _b.closeRgba(key));
    _closed = true;
    _destroying = false;
    _event('silindi');
    debugPrint('destroy $_kind texture: display:$display, textureId:$_id');
  }
}

class _Control {
  RxInt textureID = (-1).obs;

  int _rgbaTextureId = -1;
  int get rgbaTextureId => _rgbaTextureId;
  int _gpuTextureId = -1;
  int get gpuTextureId => _gpuTextureId;
  bool _isGpuTexture = false;
  bool get isGpuTexture => _isGpuTexture;

  setTextureType({bool gpuTexture = false}) {
    _isGpuTexture = gpuTexture;
    textureID.value = _isGpuTexture ? gpuTextureId : rgbaTextureId;
  }

  setRgbaTextureId(int id) {
    _rgbaTextureId = id;
    textureID.value = _isGpuTexture ? gpuTextureId : rgbaTextureId;
  }

  setGpuTextureId(int id) {
    _gpuTextureId = id;
    textureID.value = _isGpuTexture ? gpuTextureId : rgbaTextureId;
  }
}

class TextureModel {
  final WeakReference<FFI> parent;
  final Map<int, _Control> _control = {};
  final Map<int, _RenderTexture> _pixelbufferRenderTextures = {};
  final Map<int, _RenderTexture> _gpuRenderTextures = {};
  final Set<int> _rebinding = {};

  TextureModel(this.parent);

  /// Tests put a fake platform here.
  @visibleForTesting
  static SenseTextureBackend? debugBackend;
  static SenseTextureBackend? _platformBackend;
  SenseTextureBackend get _backend =>
      debugBackend ?? (_platformBackend ??= _PlatformTextureBackend());

  /// Which texture is bound in the core for each (session, display, kind), in this window.
  static final Map<String, _RenderTexture> _bound = {};

  @visibleForTesting
  static void debugReset() => _bound.clear();

  static String _boundKey(SessionID sessionId, int display, bool gpu) =>
      '$sessionId|$display|${gpu ? 'gpu' : 'rgba'}';

  void _bind(_RenderTexture t, SessionID sessionId, int display, int ptr) {
    if (t.gpu) {
      _backend.bindGpu(sessionId, display, ptr);
    } else {
      _backend.bindRgba(sessionId, display, ptr);
    }
    final key = _boundKey(sessionId, display, t.gpu);
    if (ptr != 0) {
      _bound[key] = t;
    } else if (identical(_bound[key], t)) {
      _bound.remove(key);
    }
  }

  /// Clears the core's pointer only if [t] is still the texture bound there.
  bool _unbind(_RenderTexture t, SessionID sessionId, int display) {
    final key = _boundKey(sessionId, display, t.gpu);
    if (!identical(_bound[key], t)) return false;
    _bind(t, sessionId, display, 0);
    return true;
  }

  /// Closed without unbinding (tab moved to a new window): only drop the bookkeeping.
  void _forget(_RenderTexture t, SessionID sessionId, int display) {
    final key = _boundKey(sessionId, display, t.gpu);
    if (identical(_bound[key], t)) _bound.remove(key);
  }

  void _showId(int display, int id, {required bool gpu}) =>
      gpu ? setGpuTextureId(display: display, id: id) : setRgbaTextureId(display: display, id: id);

  void _hideIfShowing(int display, int id, {required bool gpu}) {
    final ctl = _control[display];
    if (ctl == null) return;
    if (gpu && ctl.gpuTextureId == id) ctl.setGpuTextureId(-1);
    if (!gpu && ctl.rgbaTextureId == id) ctl.setRgbaTextureId(-1);
  }

  setTextureType({required int display, required bool gpuTexture}) {
    debugPrint("setTextureType: display=$display, isGpuTexture=$gpuTexture");
    ensureControl(display);
    _control[display]?.setTextureType(gpuTexture: gpuTexture);
    senseUiEvent('texture', {
      'ekran': display,
      'tur': gpuTexture ? 'gpu' : 'piksel',
      'id': _control[display]?.textureID.value ?? -1,
      'olay': 'secildi'
    });
    // For versions that do not support multiple displays, the display parameter is always 0, need set type of current display
    final ffi = parent.target;
    if (ffi == null) return;
    if (!ffi.ffiModel.pi.isSupportMultiDisplay) {
      final currentDisplay = CurrentDisplayState.find(ffi.id).value;
      if (currentDisplay != display) {
        debugPrint(
            "setTextureType: currentDisplay=$currentDisplay, isGpuTexture=$gpuTexture");
        ensureControl(currentDisplay);
        _control[currentDisplay]?.setTextureType(gpuTexture: gpuTexture);
      }
    }
  }

  setRgbaTextureId({required int display, required int id}) {
    ensureControl(display);
    _control[display]?.setRgbaTextureId(id);
  }

  setGpuTextureId({required int display, required int id}) {
    ensureControl(display);
    _control[display]?.setGpuTextureId(id);
  }

  RxInt getTextureId(int display) {
    ensureControl(display);
    return _control[display]!.textureID;
  }

  bool isGpuTexture(int display) => _control[display]?.isGpuTexture ?? false;

  updateCurrentDisplay(int curDisplay) {
    if (isWeb) return;
    final ffi = parent.target;
    if (ffi == null) return;
    final pi = ffi.ffiModel.pi;
    applyCurrentDisplay(curDisplay,
        sessionId: ffi.sessionId,
        displayCount: curDisplay == kAllDisplayValue
            ? pi.getCurDisplays().length
            : pi.displays.length);
  }

  /// [updateCurrentDisplay] without the FFI lookups. [displayCount]: the displays to keep
  /// for "all displays", otherwise the displays whose textures are removed.
  @visibleForTesting
  void applyCurrentDisplay(int curDisplay,
      {required SessionID sessionId, required int displayCount}) {
    if (curDisplay == kAllDisplayValue) {
      for (var i = 0; i < displayCount; i++) {
        _tryCreateTexture(i, sessionId);
      }
    } else {
      _tryCreateTexture(curDisplay, sessionId);
      for (var i = 0; i < displayCount; i++) {
        if (i != curDisplay) {
          _tryRemoveTexture(i);
        }
      }
    }
  }

  List<Future<void>> _tryCreateTexture(int idx, SessionID sessionId) {
    final created = <Future<void>>[];
    if (!_pixelbufferRenderTextures.containsKey(idx)) {
      final t = _RenderTexture(this, idx, sessionId, gpu: false);
      _pixelbufferRenderTextures[idx] = t;
      created.add(t.create());
    }
    if (!_gpuRenderTextures.containsKey(idx)) {
      final t = _RenderTexture(this, idx, sessionId, gpu: true);
      _gpuRenderTextures[idx] = t;
      created.add(t.create());
    }
    return created;
  }

  /// Destroys the textures of [idx]; its control stays (ids -1) for the widget that listens.
  List<Future<void>> _tryRemoveTexture(int idx) {
    final ctl = _control[idx];
    ctl?.setRgbaTextureId(-1);
    ctl?.setGpuTextureId(-1);
    final destroyed = <Future<void>>[];
    final p = _pixelbufferRenderTextures.remove(idx);
    if (p != null) destroyed.add(p.destroy(true));
    final g = _gpuRenderTextures.remove(idx);
    if (g != null) destroyed.add(g.destroy(true));
    return destroyed;
  }

  /// Sense Remote (Ç-4): drop and make again the textures of [display] (the first image did
  /// not come, or the core asked). Completes when the new textures are bound; the caller then
  /// asks for a fresh frame. One rebind per display at a time.
  Future<void> rebind(int display) async {
    if (isWeb) return;
    final ffi = parent.target;
    if (ffi == null) return;
    final displays = display == kAllDisplayValue
        ? List<int>.generate(ffi.ffiModel.pi.getCurDisplays().length, (i) => i)
        : [display];
    await rebindDisplays(displays, sessionId: ffi.sessionId);
  }

  @visibleForTesting
  Future<void> rebindDisplays(List<int> displays,
      {required SessionID sessionId}) async {
    for (final d in displays) {
      if (!_rebinding.add(d)) continue;
      try {
        await Future.wait(_tryRemoveTexture(d));
        await Future.wait(_tryCreateTexture(d, sessionId));
      } finally {
        _rebinding.remove(d);
      }
    }
  }

  /// [treeChurn]: the page is only rebuilt by the tree; its textures are unbound too (the new
  /// page binds its own, see the class note). A tab moved to a new window keeps the binding.
  onRemotePageDispose(bool closeSession, {bool treeChurn = false}) async {
    final ffi = parent.target;
    if (ffi == null) return;
    await _destroyAll(closeSession || treeChurn);
  }

  onViewCameraPageDispose(bool closeSession) async {
    final ffi = parent.target;
    if (ffi == null) return;
    await _destroyAll(closeSession);
  }

  Future<void> _destroyAll(bool unregister) async {
    for (final texture in _pixelbufferRenderTextures.values.toList()) {
      await texture.destroy(unregister);
    }
    for (final texture in _gpuRenderTextures.values.toList()) {
      await texture.destroy(unregister);
    }
  }

  ensureControl(int display) {
    var ctl = _control[display];
    if (ctl == null) {
      ctl = _Control();
      _control[display] = ctl;
    }
  }
}
