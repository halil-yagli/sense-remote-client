// Sense Remote (Sürüm 14, SB-D): texture life cycle of the remote page — the Dart side of the
// "first connection stays dark" fix (Calisma/inceleme/2026-12-06_siyah-ilk-ekran-kok-neden.md,
// KN-2 / Ç-3 / Ç-4). Each test is a bug that must not come back (#189).
import 'dart:async';

import 'package:flutter_hbb/models/desktop_render_texture.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/sense/diag_log.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:uuid/uuid.dart';

final _session = UuidValue('00000000-0000-4000-8000-0000000000aa');

class _FakePi implements PeerInfo {
  @override
  bool get isSupportMultiDisplay => true;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeFfiModel implements FfiModel {
  final _pi = _FakePi();

  @override
  PeerInfo get pi => _pi;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeFFI implements FFI {
  @override
  String id = 'test-peer';

  @override
  UuidValue get sessionId => _session;

  final _model = _FakeFfiModel();

  @override
  FfiModel get ffiModel => _model;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Platform fake. With [manual] the creations wait until the test completes them.
class _FakeBackend implements SenseTextureBackend {
  bool manual = false;
  int _nextKey = 100;
  int _nextGpu = 500;
  final rgbaCreates = <int, Completer<int>>{};
  final gpuCreates = <Completer<int?>>[];
  final binds = <String>[];
  final closed = <String>[];

  @override
  int nextRgbaKey() => _nextKey++;

  @override
  Future<int> createRgba(int key) {
    if (!manual) return Future.value(key + 1000);
    final c = Completer<int>();
    rgbaCreates[key] = c;
    return c.future;
  }

  @override
  Future<int> rgbaPtr(int key) async => key * 10;

  @override
  Future<void> closeRgba(int key) async => closed.add('rgba $key');

  @override
  void bindRgba(UuidValue sessionId, int display, int ptr) =>
      binds.add('rgba d$display $ptr');

  @override
  bool get gpuSupported => true;

  @override
  Future<int?> createGpu() {
    if (!manual) return Future.value(_nextGpu++);
    final c = Completer<int?>();
    gpuCreates.add(c);
    return c.future;
  }

  @override
  Future<int?> gpuOutput(int id) async => id * 10;

  @override
  Future<void> closeGpu(int id) async => closed.add('gpu $id');

  @override
  void bindGpu(UuidValue sessionId, int display, int output) =>
      binds.add('gpu d$display $output');
}

/// Lets every pending microtask / short timer run.
Future<void> _settle() => Future.delayed(const Duration(milliseconds: 150));

void main() {
  late _FakeBackend backend;
  late List<Map<String, Object?>> textureEvents;
  final ffis = <_FakeFFI>[]; // keep the weak references alive

  TextureModel newModel() {
    final ffi = _FakeFFI();
    ffis.add(ffi);
    return TextureModel(WeakReference<FFI>(ffi));
  }

  setUp(() {
    backend = _FakeBackend();
    TextureModel.debugBackend = backend;
    TextureModel.debugReset();
    textureEvents = [];
    senseDiagTestSink = (_, __) {};
    senseDiagEventTestSink = (category, kind, fields) {
      if (kind == 'texture') textureEvents.add(fields);
    };
  });

  tearDown(() {
    TextureModel.debugBackend = null;
    TextureModel.debugReset();
    senseDiagTestSink = null;
    senseDiagEventTestSink = null;
    ffis.clear();
  });

  test('a pixel texture removed before its creation returned is never bound (zombie, KN-2)',
      () async {
    backend.manual = true;
    final model = newModel();
    model.applyCurrentDisplay(0, sessionId: _session, displayCount: 2);
    // The Host's display info says display 1: display 0 goes while it is still being made.
    model.applyCurrentDisplay(1, sessionId: _session, displayCount: 2);

    final key0 = backend.rgbaCreates.keys.first;
    backend.rgbaCreates[key0]!.complete(7);
    await _settle();

    expect(backend.binds.where((b) => b.startsWith('rgba d0 ') && !b.endsWith(' 0')), isEmpty);
    expect(backend.closed, contains('rgba $key0'));
    expect(model.getTextureId(0).value, -1);
    expect(textureEvents.any((e) => e['ekran'] == 0 && e['olay'] == 'iptal'), isTrue);
  });

  test('a GPU texture removed before registerTexture returned is closed, not bound', () async {
    backend.manual = true;
    final model = newModel();
    model.applyCurrentDisplay(0, sessionId: _session, displayCount: 2);
    model.applyCurrentDisplay(1, sessionId: _session, displayCount: 2);

    backend.gpuCreates.first.complete(42);
    await _settle();

    expect(backend.binds.where((b) => b.startsWith('gpu d0 ')), isEmpty);
    expect(backend.closed, contains('gpu 42'));
  });

  test('the shown display binds both textures once they are made', () async {
    final model = newModel();
    model.applyCurrentDisplay(1, sessionId: _session, displayCount: 2);
    await _settle();

    expect(backend.binds, containsAll(<Matcher>[startsWith('rgba d1 '), startsWith('gpu d1 ')]));
    expect(backend.binds.where((b) => b.endsWith(' 0')), isEmpty);
    expect(model.getTextureId(1).value, isNot(-1));
    expect(textureEvents.where((e) => e['olay'] == 'kuruldu').length, 2);
  });

  test('removing a display keeps its RxInt and its GPU choice; ids go to -1', () async {
    final model = newModel();
    model.applyCurrentDisplay(0, sessionId: _session, displayCount: 2);
    await _settle();
    model.setTextureType(display: 0, gpuTexture: true);
    final rx = model.getTextureId(0);
    expect(rx.value, isNot(-1));

    model.applyCurrentDisplay(1, sessionId: _session, displayCount: 2);
    await _settle();

    expect(identical(model.getTextureId(0), rx), isTrue);
    expect(rx.value, -1);
    expect(model.isGpuTexture(0), isTrue);
    // Its pointers were cleared in the core.
    expect(backend.binds, containsAll(<String>['rgba d0 0', 'gpu d0 0']));
  });

  test('tree churn unbinds the old page, but never over the new page\'s binding', () async {
    final oldPage = newModel();
    oldPage.applyCurrentDisplay(0, sessionId: _session, displayCount: 1);
    await _settle();
    final newPage = newModel();
    newPage.applyCurrentDisplay(0, sessionId: _session, displayCount: 1);
    await _settle();
    backend.binds.clear();

    await oldPage.onRemotePageDispose(false, treeChurn: true);

    expect(backend.binds, isEmpty, reason: 'the new page is bound now');
    expect(backend.closed.length, 2, reason: 'the old textures are still closed');
  });

  test('tree churn before the new page bound clears the old pointer (no write into a closed '
      'texture)', () async {
    final oldPage = newModel();
    oldPage.applyCurrentDisplay(0, sessionId: _session, displayCount: 1);
    await _settle();
    backend.binds.clear();

    await oldPage.onRemotePageDispose(false, treeChurn: true);

    expect(backend.binds, containsAll(<String>['rgba d0 0', 'gpu d0 0']));
  });

  test('a tab moved to a new window keeps the binding (stock behaviour)', () async {
    final page = newModel();
    page.applyCurrentDisplay(0, sessionId: _session, displayCount: 1);
    await _settle();
    backend.binds.clear();

    await page.onRemotePageDispose(false);

    expect(backend.binds, isEmpty);
    expect(backend.closed.length, 2);
  });

  test('rebind drops and binds the display again; completes once bound (Ç-4)', () async {
    final model = newModel();
    model.applyCurrentDisplay(0, sessionId: _session, displayCount: 1);
    await _settle();
    final before = model.getTextureId(0).value;
    backend.binds.clear();

    await model.rebindDisplays([0], sessionId: _session);

    expect(backend.binds.take(2), containsAll(<String>['rgba d0 0', 'gpu d0 0']));
    expect(backend.binds.skip(2), containsAll(<Matcher>[startsWith('rgba d0 '), startsWith('gpu d0 ')]));
    expect(backend.binds.skip(2).where((b) => b.endsWith(' 0')), isEmpty);
    expect(model.getTextureId(0).value, isNot(-1));
    expect(model.getTextureId(0).value, isNot(before));
  });

  test('two rebinds of the same display at once run only one', () async {
    final model = newModel();
    model.applyCurrentDisplay(0, sessionId: _session, displayCount: 1);
    await _settle();
    backend.binds.clear();

    await Future.wait([
      model.rebindDisplays([0], sessionId: _session),
      model.rebindDisplays([0], sessionId: _session),
    ]);

    expect(backend.binds.where((b) => b == 'rgba d0 0').length, 1);
  });
}
