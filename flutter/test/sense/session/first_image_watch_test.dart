// Sense Remote (Sürüm 14, SB-D; siyah ilk ekran Ç-4): the first image watch. Without it a dark
// first connection on a still screen stayed dark until the user switched displays (#112, #189).
import 'package:flutter_hbb/sense/screens/session/data/screen_still.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('no image: a fresh frame at 1.5 s, the texture again at 4 s', (tester) async {
    final steps = <String>[];
    final watch = SenseFirstImageWatch(
        isWaiting: () => true, onStep: (step, ms) => steps.add('$step@$ms'));
    watch.start();

    await tester.pump(const Duration(milliseconds: 1499));
    expect(steps, isEmpty);
    await tester.pump(const Duration(milliseconds: 1));
    expect(steps, ['$kSenseDrawWatchRefresh@$kSenseFirstImageRefreshMs']);
    await tester.pump(const Duration(milliseconds: 2500));
    expect(steps, [
      '$kSenseDrawWatchRefresh@$kSenseFirstImageRefreshMs',
      '$kSenseDrawWatchRebind@$kSenseFirstImageRebindMs',
    ]);
    expect(watch.active, isFalse);
  });

  testWidgets('the image came: no step at all', (tester) async {
    var waiting = true;
    final steps = <String>[];
    final watch = SenseFirstImageWatch(
        isWaiting: () => waiting, onStep: (step, ms) => steps.add(step));
    watch.start();
    await tester.pump(const Duration(milliseconds: 800));
    waiting = false;
    await tester.pump(const Duration(seconds: 5));
    expect(steps, isEmpty);
    expect(watch.active, isFalse);
  });

  testWidgets('the image came after the fresh frame: no texture rebuild', (tester) async {
    var waiting = true;
    final steps = <String>[];
    final watch = SenseFirstImageWatch(
        isWaiting: () => waiting, onStep: (step, ms) => steps.add(step));
    watch.start();
    await tester.pump(const Duration(milliseconds: 1600));
    waiting = false;
    await tester.pump(const Duration(seconds: 5));
    expect(steps, [kSenseDrawWatchRefresh]);
  });

  testWidgets('a new display info starts the watch again; cancel stops it', (tester) async {
    final steps = <String>[];
    final watch = SenseFirstImageWatch(
        isWaiting: () => true, onStep: (step, ms) => steps.add(step));
    watch.start();
    await tester.pump(const Duration(milliseconds: 1000));
    watch.start(); // reconnect: a new display info
    await tester.pump(const Duration(milliseconds: 1000));
    expect(steps, isEmpty);
    await tester.pump(const Duration(milliseconds: 500));
    expect(steps, [kSenseDrawWatchRefresh]);
    watch.cancel();
    await tester.pump(const Duration(seconds: 5));
    expect(steps, [kSenseDrawWatchRefresh]);
  });
}
