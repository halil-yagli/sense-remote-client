// Sense Remote: the iPhone app comes back from the background (#198). iOS stopped it and its
// connection; the session reconnects instead of ending. Fake session and clock.
import 'package:flutter_hbb/sense/screens/session/layers/layer_controller.dart';
import 'package:flutter_hbb/sense/screens/session/layers/link_machine.dart';
import 'package:flutter_hbb/sense/screens/session/layers/session_end.dart';
import 'package:flutter_test/flutter_test.dart';

import '../session_layers/support.dart';

void main() {
  late FakeClock clock;
  late FakeHost host;
  late SenseLayerController c;

  void seconds(int n, [void Function()? each]) {
    for (var i = 0; i < n; i++) {
      clock.advance(const Duration(seconds: 1));
      each?.call();
      c.tick();
    }
  }

  setUp(() {
    clock = FakeClock();
    host = FakeHost(clock)..healthy();
    c = SenseLayerController(host: host, clock: () => clock.mono, wall: () => clock.wall, autoStart: false);
    seconds(3, host.healthy);
  });

  tearDown(() => c.dispose());

  int retries() => host.calls.where((x) => x == 'retry').length;

  for (final away in const [Duration(seconds: 20), Duration(seconds: 60), Duration(minutes: 10)]) {
    test('back after ${away.inSeconds} s: reconnects and goes on', () {
      c.appPaused();
      clock.advance(away);
      c.tick(); // a timer may fire before iOS says that the app is back
      expect(c.ended, isNull);
      c.appResumed();
      expect(c.ended, isNull);
      expect(c.link.phase, SenseLinkPhase.lost);
      expect(c.afterAway, isTrue, reason: 'the cover says that iOS stopped the connection');
      seconds(1);
      expect(retries(), 1);
      seconds(5);
      expect(retries(), greaterThan(1));
      expect(c.afterAway, isTrue);
      seconds(4, host.healthy);
      expect(c.link.phase, SenseLinkPhase.normal);
      expect(c.afterAway, isFalse);
      expect(c.ended, isNull);
    });
  }

  test('nothing answers: the attempts get the whole window, then it ends', () {
    c.appPaused();
    clock.advance(const Duration(minutes: 10));
    c.appResumed();
    seconds(29);
    expect(c.ended, isNull);
    expect(retries(), greaterThanOrEqualTo(4));
    seconds(1);
    expect(c.ended!.reason, SenseEndReason.peerGone);
  });

  test('already lost when the app was left: the window starts over', () {
    seconds(14);
    expect(c.link.phase, SenseLinkPhase.lost);
    c.appPaused();
    clock.advance(const Duration(seconds: 60));
    c.appResumed();
    final before = retries();
    seconds(20);
    expect(c.ended, isNull);
    expect(retries(), greaterThan(before));
  });

  test('a short look away: nothing shows', () {
    c.appPaused();
    clock.advance(const Duration(seconds: 3));
    c.appResumed();
    expect(c.link.layerUp, isFalse);
    seconds(5, host.healthy);
    expect(retries(), 0);
    expect(c.afterAway, isFalse);
  });

  test('the error of the cut connection comes before "resumed": still reconnects', () {
    c.appPaused();
    clock.advance(const Duration(seconds: 60));
    expect(c.onMessage('restarting-show', '', ''), isTrue);
    expect(c.ended, isNull);
    c.appResumed();
    seconds(1);
    expect(c.ended, isNull);
    expect(retries(), 1);
  });

  test('without the phone notice (desktop) the rule is the old one', () {
    clock.advance(const Duration(seconds: 60));
    c.tick();
    expect(c.ended!.reason, SenseEndReason.peerGone);
    expect(retries(), 0);
    expect(c.afterAway, isFalse);
  });
}
