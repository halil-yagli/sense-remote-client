// Sense Remote (Sürüm 14, KG): D13-3 (a camera window closed and opened again quickly keeps the
// new page's FFI record) and D13-5 (a tunnel's error card stays until the user acts).
import 'package:flutter_hbb/sense/diag_log.dart';
import 'package:flutter_hbb/sense/screens/session/layers/connect_cards.dart';
import 'package:flutter_hbb/sense/screens/shared/side_records.dart';
import 'package:flutter_hbb/sense/screens/tunnel/tunnel_connect.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';

import '../connect_cards/support.dart';

/// Stands in for a page's FFI.
class _Session {
  _Session(this.name);
  final String name;
}

const _id = '123456789';

void main() {
  group('D13-3: camera page records belong to the page\'s own session', () {
    late SenseSideRecords<_Session> records;

    setUp(() {
      records = SenseSideRecords<_Session>();
      Get.reset();
    });
    tearDown(Get.reset);

    test('the new page is up before the old one finishes closing: its record and shared state stay', () {
      final oldS = _Session('old'), newS = _Session('new');
      records.enter(_id, oldS);
      // Quick close and open: the new page mounts while the old one is still in its awaits.
      records.enter(_id, newS);
      records.unmount(_id); // first line of the old page's dispose
      final dropShared = records.release(_id, oldS); // after the old page's awaits
      expect(SenseSideRecords.recordOf<_Session>(_id), same(newS), reason: 'old dispose must not delete it');
      expect(dropShared, isFalse, reason: 'the newer page still needs the shared state');
      records.unmount(_id);
      expect(records.release(_id, newS), isTrue);
      expect(SenseSideRecords.recordOf<_Session>(_id), isNull);
    });

    test('plain close: the record goes and the shared state may go', () {
      final s = _Session('a');
      records.enter(_id, s);
      records.unmount(_id);
      expect(records.release(_id, s), isTrue);
      expect(SenseSideRecords.recordOf<_Session>(_id), isNull);
    });

    test('quick close and open, ten times: every round the live page keeps its record', () {
      var live = _Session('0');
      records.enter(_id, live);
      for (var i = 1; i <= 10; i++) {
        final old = live;
        live = _Session('$i');
        records.enter(_id, live);
        records.unmount(_id);
        expect(records.release(_id, old), isFalse, reason: 'round $i');
        expect(SenseSideRecords.recordOf<_Session>(_id), same(live), reason: 'round $i');
      }
      records.unmount(_id);
      expect(records.release(_id, live), isTrue);
      expect(SenseSideRecords.recordOf<_Session>(_id), isNull);
    });
  });

  group('D13-5: a tunnel\'s error card stays', () {
    late List<(String, String, Map<String, Object?>)> events;

    setUp(() {
      events = [];
      senseDiagEventTestSink = (c, k, f) => events.add((c, k, f));
    });
    tearDown(() => senseDiagEventTestSink = null);

    test('no automatic retry: the card stays after the old ~1 s and shows no countdown', () {
      final inner = FakeConnectHost();
      final c = SenseConnectController(
          host: SenseTunnelConnectHost(inner, id: _id), kind: SenseConnectKind.tunnel, autoStart: false);
      addTearDown(c.dispose);
      expect(c.onMessage('error', 'Connection Error', 'Timeout', true), isTrue);
      expect(c.card, SenseConnectCard.timeout);
      expect(c.retryIn, isNull);
      for (var i = 0; i < 10; i++) {
        c.tick();
      }
      expect(c.card, SenseConnectCard.timeout, reason: 'the card waits for the user');
      expect(inner.calls, isEmpty);
      expect(events.where((e) => e.$2 == 'card_hide'), isEmpty);
    });

    test('the same message in a screen window still counts down and retries (unchanged)', () {
      final host = FakeConnectHost();
      final c = SenseConnectController(host: host, autoStart: false);
      addTearDown(c.dispose);
      c.onMessage('error', 'Connection Error', 'Timeout', true);
      expect(c.retryIn, 1);
      c.tick();
      expect(host.calls, ['retry']);
    });

    testWidgets('"Yeniden dene" pressed by the user puts the card away with its own reason', (tester) async {
      final inner = FakeConnectHost();
      await pumpCard(
          tester,
          SenseConnectCards.attach(_id,
              kind: SenseConnectKind.tunnel, host: SenseTunnelConnectHost(inner, id: _id)));
      addTearDown(() => SenseConnectCards.remove(_id));
      final c = SenseConnectCards.find(_id)!;
      c.onMessage('error', 'Connection Error', 'Timeout', true);
      expect(c.card, SenseConnectCard.timeout);
      c.retryNow();
      await tester.pump();
      expect(c.card, isNull);
      final hide = events.firstWhere((e) => e.$2 == 'card_hide').$3;
      expect(hide['why'], 'tunnel_retry');
      expect(hide['win'], 'tunnel');
    });
  });
}
