// Sürüm 21: a list from the cache that could never be refreshed is told to be old as well.
import 'package:flutter_hbb/models/group_model.dart';
import 'package:flutter_hbb/models/model.dart' show FFI;
import 'package:flutter_test/flutter_test.dart';

class _FakeFFI extends Fake implements FFI {}

void main() {
  final start = DateTime(2026, 12, 22, 9);
  DateTime at(int s) => start.add(Duration(seconds: s));
  final ffi = _FakeFFI();

  void fail(GroupModel g, int s) => g.senseMarkPull(ok: false, startedAt: at(s), now: at(s + 1));

  test('panel unreachable since the start: stale after the usual wait, not at once', () {
    final g = GroupModel(WeakReference<FFI>(ffi));
    fail(g, 0);
    expect(g.senseLastOkAt, isNull);
    expect(g.senseStale.value, isFalse);
    fail(g, 50);
    expect(g.senseStale.value, isFalse);
    fail(g, 65);
    expect(g.senseStale.value, isTrue);
    g.senseMarkPull(ok: true, startedAt: at(80), now: at(81));
    expect(g.senseStale.value, isFalse);
  });

  test('after a good refresh the age counts from it', () {
    final g = GroupModel(WeakReference<FFI>(ffi));
    fail(g, 0);
    g.senseMarkPull(ok: true, startedAt: at(100), now: at(100));
    fail(g, 150);
    expect(g.senseStale.value, isFalse);
    fail(g, 161);
    expect(g.senseStale.value, isTrue);
  });
}
