// Sürüm 14 UY14: online rule (#188), refresh decisions (#188, #191), per-project place filter (#176).
import 'package:flutter_hbb/common/hbbs/hbbs.dart';
import 'package:flutter_hbb/models/group_model.dart' show senseIsStale, senseOnlinesFresh, senseUserRetrySeconds;
import 'package:flutter_hbb/models/peer_model.dart';
import 'package:flutter_hbb/sense/screens/controller/data/peers.dart';
import 'package:flutter_test/flutter_test.dart';

import '../controller_list/support.dart';

void main() {
  group('online: panel or connection server (#188)', () {
    test('the rule', () {
      expect(senseOnlineOf(true, false), isTrue);
      expect(senseOnlineOf(false, true), isTrue, reason: 'the connection server says open -> Bağlan');
      expect(senseOnlineOf(null, true), isTrue);
      expect(senseOnlineOf(false, false), isFalse);
      expect(senseOnlineOf(null, false), isFalse);
    });

    test('panel says closed, connection server says open: the computer is online', () {
      final p = PeerPayload.fromJson({
        'id': '9',
        'info': {'device_name': 'Kiosk'},
        'sense': {'device_id': 'dev_9', 'online': false, 'projects': []},
      });
      final peer = PeerPayload.toPeer(p)..online = true;
      final order = SensePanelOrder.build([], [p])!;
      expect(senseComputerOf(peer, order).online, isTrue);
      peer.online = false;
      expect(senseComputerOf(peer, order).online, isFalse);
    });

    test('busy stays the panel\'s and needs an online computer', () {
      final p = PeerPayload.fromJson({
        'id': '9',
        'info': {},
        'sense': {'device_id': 'dev_9', 'online': false, 'projects': [], 'busy': {'by': 'Halil'}},
      });
      final peer = PeerPayload.toPeer(p)..online = false;
      expect(senseComputerOf(peer, SensePanelOrder.build([], [p])!).busyBy, isNull);
      peer.online = true;
      expect(senseComputerOf(peer, SensePanelOrder.build([], [p])!).busyBy, 'Halil');
    });
  });

  group('list refresh (#188, #191)', () {
    final now = DateTime(2026, 12, 7, 12, 0, 0);
    test('the beat is 10 s, a full pull is due every minute', () {
      expect(kSenseListEvery, const Duration(seconds: 10));
      expect(kSenseFullPullEvery, const Duration(seconds: 60));
    });

    test('304 and the same revision pull nothing; a changed revision pulls', () {
      final recent = now.subtract(const Duration(seconds: 12));
      expect(senseNeedsPull(const SenseRevResult(304), knownEtag: '"1"', lastPullAt: recent, now: now), isFalse);
      expect(senseNeedsPull(const SenseRevResult(200, '"1"'), knownEtag: '"1"', lastPullAt: recent, now: now), isFalse);
      expect(senseNeedsPull(const SenseRevResult(200, '"2"'), knownEtag: '"1"', lastPullAt: recent, now: now), isTrue);
      expect(senseNeedsPull(const SenseRevResult(200), knownEtag: '"1"', lastPullAt: recent, now: now), isTrue);
    });

    test('no answer or an old panel: an ordinary pull; never pulled: pull', () {
      final recent = now.subtract(const Duration(seconds: 12));
      // S21 (OT-3): no answer at all: the full pull would fail too (it was three more requests).
      expect(senseNeedsPull(const SenseRevResult(0), knownEtag: '"1"', lastPullAt: recent, now: now), isFalse);
      expect(senseNeedsPull(const SenseRevResult(0), knownEtag: null, lastPullAt: null, now: now), isFalse);
      expect(senseNeedsPull(const SenseRevResult(404), knownEtag: '"1"', lastPullAt: recent, now: now), isTrue);
      expect(senseNeedsPull(const SenseRevResult(304), knownEtag: null, lastPullAt: null, now: now), isTrue);
    });

    // S21 (OT-3): it asked every 10 s for as long as there was no network.
    test('no answer: 10, 20, 40, 60, 60 s until an answer, the front or the network comes back', () {
      final b = SenseListBackoff();
      var t = now;
      final looks = <int>[];
      void run(int beats, {bool online = false}) {
        for (var i = 0; i < beats; i++) {
          t = t.add(kSenseListEvery);
          if (!b.due(t, anyOnline: online)) continue;
          looks.add(t.difference(now).inSeconds);
          b.looked(t, answered: false);
        }
      }

      run(20);
      expect(looks, [10, 20, 40, 80, 140, 200]);
      looks.clear();
      b.reset(); // the window came to the front
      run(2);
      expect(looks, [210, 220]);
      run(3);
      looks.clear();
      run(1, online: true); // a computer is seen again: the network is back
      expect(looks, [260]);
      b.looked(t, answered: true);
      expect(b.due(t.add(kSenseListEvery), anyOnline: true), isTrue);
    });

    test('a minute without a full pull pulls even on 304 (health values are not in the revision)', () {
      final old = now.subtract(const Duration(seconds: 61));
      expect(senseNeedsPull(const SenseRevResult(304), knownEtag: '"1"', lastPullAt: old, now: now), isTrue);
    });

    test('online answers older than 40 s are not carried over', () {
      expect(senseOnlinesFresh(null, now), isFalse);
      expect(senseOnlinesFresh(now.subtract(const Duration(seconds: 39)), now), isTrue);
      expect(senseOnlinesFresh(now.subtract(const Duration(seconds: 41)), now), isFalse);
    });

    test('stale after 60 s without a good refresh; never refreshed is not stale yet', () {
      expect(senseIsStale(null, now), isFalse);
      expect(senseIsStale(now.subtract(const Duration(seconds: 59)), now), isFalse);
      expect(senseIsStale(now.subtract(const Duration(seconds: 61)), now), isTrue);
    });

    test('the user refresh is retried with a growing wait', () {
      expect([for (var i = 0; i < 6; i++) senseUserRetrySeconds(i)], [30, 60, 120, 300, 300, 300]);
      expect(senseUserRetrySeconds(-1), 30);
    });
  });

  group('place filter inside each project (#176)', () {
    final a = SenseProject(id: 'a', name: 'A', computers: [
      pc('1', 'A1', location: 'Lobi'),
      pc('2', 'A2', location: 'Hol'),
      pc('3', 'A3', location: 'Lobi'),
      pc('5', 'A5'),
    ]);
    final b = SenseProject(id: 'b', name: 'B', computers: [pc('4', 'B1', location: 'Lobi')]);

    test('places of one project, with its own counts, sorted', () {
      expect(senseLocationsIn(a), [(name: 'Hol', count: 1), (name: 'Lobi', count: 2)]);
      expect(senseLocationsIn(b), [(name: 'Lobi', count: 1)], reason: 'same name in another project is its own list');
    });

    test('the choice is valid only while the project still has that place', () {
      expect(senseValidLocation(a, {'a': 'Lobi'}), 'Lobi');
      expect(senseValidLocation(a, {'b': 'Lobi'}), isNull);
      expect(senseValidLocation(a, {'a': 'Kubbe'}), isNull);
      expect(senseValidLocation(a, {'a': ''}), isNull);
    });

    test('filter by project: one project narrowed, the other untouched', () {
      final f = senseFilter([a, b], projectLocations: {'a': 'Hol'});
      expect(f.map((p) => p.computers.map((c) => c.id).toList()), [
        ['2'],
        ['4'],
      ]);
      final g = senseFilter([a, b], projectLocations: {'b': 'Lobi'});
      expect(g.first.computers.length, 4);
    });

    test('the saved choice is read back; garbage is no filter', () {
      expect(senseReadLocations('{"a":"Lobi","b":3,"c":""}'), {'a': 'Lobi'});
      expect(senseReadLocations(''), isEmpty);
      expect(senseReadLocations('[1]'), isEmpty);
      expect(senseReadLocations('not json'), isEmpty);
      expect(senseLocationFilterKey('Halil@X.com'), 'sense-loc-filter-halil@x.com');
    });
  });
}
