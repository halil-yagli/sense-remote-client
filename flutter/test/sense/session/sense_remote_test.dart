// Sense Remote: connection window parts (sense_remote_*.dart,
// sense/screens/session/data/sense_peer_status.dart) — display map, ghost toggle,
// panel peer-status parsing.

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_hbb/sense/screens/session/data/sense_peer_status.dart';
import 'package:flutter_hbb/common/widgets/toolbar.dart' show TToggleMenu;
import 'package:flutter_hbb/consts.dart' show kAllDisplayValue;
import 'package:flutter_hbb/sense/screens/session/sense_remote_map.dart';
import 'package:flutter_hbb/sense/screens/session/sense_remote_strings.dart';
import 'package:flutter_hbb/sense/screens/session/sense_remote_window.dart';
import 'package:flutter_test/flutter_test.dart';

// Prototype arrangement: 4K main, portrait LED input on the left, 4K above.
const protoDisplays = [
  SenseMapDisplay(index: 0, x: 0, y: 0, width: 3840, height: 2160, primary: true),
  SenseMapDisplay(index: 1, x: -1080, y: 240, width: 1080, height: 1920),
  SenseMapDisplay(index: 2, x: 0, y: -2160, width: 3840, height: 2160),
];

// Panel answer in the shape of packages/shared ClientPeerStatus (§3.3).
// Addresses are documentation ranges (RFC 5737 / 3849), not real devices.
Map<String, Object?> fullStatusJson() => {
      'online': true,
      'last_seen_at': 1000,
      'app_version': 2,
      'role': 'host',
      'health': {
        'at': 990,
        'cpu_pct': 34,
        'gpu_temp_c': 81,
        'mem_used_mb': 18432,
        'mem_total_mb': 32768,
        'disks': [
          {'mount': 'C:', 'used_pct': 72}
        ],
        'uptime_s': 6 * 86400 + 4 * 3600 + 120,
      },
      'displays': [
        {
          'index': 0,
          'name': 'LG 27UN880',
          'x': 0,
          'y': 0,
          'width': 3840,
          'height': 2160,
          'scale': 1.5,
          'refresh_hz': 59.94,
          'connection': 'displayport',
          'bit_depth': 10,
          'color_format': 'rgb',
          'hdr': true,
        },
        {
          'index': 1,
          'x': -1080,
          'y': 240,
          'width': 1080,
          'height': 1920,
          'refresh_hz': 50,
          'connection': 'hdmi',
          'bit_depth': 8,
          'color_format': 'ycbcr422',
          'hdr': false,
        },
        {'index': 2, 'x': 0, 'y': -2160, 'width': 3840, 'height': 2160, 'connection': 'displayport'},
      ],
      // Deliberately out of order: Wi-Fi first; ethernet must come first.
      'network': [
        {'name': 'Wi-Fi', 'kind': 'wifi', 'ipv4': ['192.0.2.30']},
        {'name': 'Ethernet', 'kind': 'ethernet', 'ipv4': ['192.0.2.10']},
        {'name': 'Ethernet 2', 'kind': 'ethernet', 'ipv4': ['198.51.100.7', '198.51.100.8']},
        {'name': 'vEthernet', 'kind': 'other', 'ipv4': [], 'ipv6': ['2001:db8::1']},
      ],
      'envelope': {'state': 'none'},
    };

SensePeerStatus fullStatus() => SensePeerStatus.fromJson(fullStatusJson())!;

void main() {
  group('peer-status parsing', () {
    test('full answer', () {
      final s = fullStatus();
      expect(s.online, isTrue);
      expect(s.appVersion, 2);
      expect(s.health!.cpuPct, 34);
      expect(s.health!.disks.single.mount, 'C:');
      expect(s.displays.length, 3);
      expect(s.display(0)!.refreshHz, 59.94);
      expect(s.display(1)!.colorFormat, 'ycbcr422');
      expect(s.display(7), isNull);
    });

    test('network: ethernet first, order inside a kind kept', () {
      final names = fullStatus().network.map((n) => n.name).toList();
      expect(names, ['Ethernet', 'Ethernet 2', 'Wi-Fi', 'vEthernet']);
    });

    test('missing optional parts stay missing (nothing invented)', () {
      final s = SensePeerStatus.fromJson({
        'online': false,
        'last_seen_at': null,
        'app_version': null,
        'role': null,
        'health': null,
        'displays': [],
        'network': [],
        'envelope': {'state': 'none'},
      })!;
      expect(s.health, isNull);
      expect(s.appVersion, isNull);
      expect(s.displays, isEmpty);
      expect(s.network, isEmpty);
    });

    test('unexpected field types are dropped, not guessed', () {
      final s = SensePeerStatus.fromJson({
        'online': true,
        'app_version': 'iki',
        'displays': [
          {'index': 'x'},
          {'index': 0, 'refresh_hz': '60'},
        ],
      })!;
      expect(s.appVersion, isNull);
      expect(s.displays.single.index, 0);
      expect(s.displays.single.refreshHz, isNull);
      expect(SensePeerStatus.fromJson({'displays': []}), isNull);
    });

    test('HTTP answers', () {
      expect(senseParsePeerStatusResponse(200, jsonEncode(fullStatusJson())).status,
          isNotNull);
      final nf = senseParsePeerStatusResponse(404, '{"error":"not_found"}');
      expect(nf.error, SensePeerStatusError.notFound);
      expect(nf.noPanelInfo, isTrue);
      expect(senseParsePeerStatusResponse(401, '').error,
          SensePeerStatusError.unauthorized);
      final f = senseParsePeerStatusResponse(500, '');
      expect(f.error, SensePeerStatusError.failed);
      expect(f.noPanelInfo, isFalse);
      expect(senseParsePeerStatusResponse(429, '').error,
          SensePeerStatusError.failed);
      expect(senseParsePeerStatusResponse(200, 'not json').error,
          SensePeerStatusError.failed);
    });

    test('client: no key → no request', () async {
      var calls = 0;
      final c = SensePeerStatusClient(
        apiServer: () async => 'https://panel.example.test',
        accessToken: () => '',
        get: (url, headers) async {
          calls++;
          return (statusCode: 200, body: '{}');
        },
      );
      expect((await c.fetch('123456789')).error, SensePeerStatusError.noKey);
      expect(calls, 0);
    });

    test('client: URL, bare id and Bearer header', () async {
      Uri? seen;
      Map<String, String>? seenHeaders;
      final c = SensePeerStatusClient(
        apiServer: () async => 'https://panel.example.test/',
        accessToken: () => 'test-key',
        get: (url, headers) async {
          seen = url;
          seenHeaders = headers;
          return (statusCode: 200, body: jsonEncode(fullStatusJson()));
        },
      );
      final r = await c.fetch('123456789@relay.example.test');
      expect(r.status, isNotNull);
      expect(seen.toString(),
          'https://panel.example.test/api/sense/peer-status?id=123456789');
      expect(seenHeaders, {'Authorization': 'Bearer test-key'});
    });

    test('client: transport error → failed', () async {
      final c = SensePeerStatusClient(
        apiServer: () async => 'https://panel.example.test',
        accessToken: () => 'test-key',
        get: (url, headers) async => throw Exception('offline'),
      );
      expect((await c.fetch('1')).error, SensePeerStatusError.failed);
    });

    testWidgets('client: a request that never answers ends as failed (P3, B8)', (tester) async {
      final c = SensePeerStatusClient(
        apiServer: () async => 'https://panel.example.test',
        accessToken: () => 'test-key',
        get: (url, headers) => Completer<({int statusCode, String body})>().future,
      );
      SensePeerStatusResult? r;
      c.fetch('1').then((v) => r = v);
      await tester.pump(kSensePeerStatusTimeout + const Duration(seconds: 1));
      expect(r?.error, SensePeerStatusError.failed);
    });
  });

  group('formatting', () {
    test('numbers and units', () {
      expect(senseFormatHz(59.94), '59,94 Hz');
      expect(senseFormatHz(60), '60 Hz');
      expect(senseFormatHz(143.856), '143,86 Hz');
      expect(senseFormatPct(33.6), '%34');
      expect(senseFormatMemory(18432, 32768), '18/32 GB');
      expect(senseFormatMemory(18842, 32768), '18,4/32 GB');
      expect(senseFormatUptime(6 * 86400 + 4 * 3600 + 120), '6 gün 4 sa');
      expect(senseFormatUptime(3 * 3600 + 12 * 60), '3 sa 12 dk');
      expect(senseFormatUptime(30), "1 dk'dan az");
      expect(senseFormatAgo(12), '12 sn önce');
      expect(senseFormatAgo(3 * 86400), '3 gün önce');
    });
  });

  group('display map', () {
    test('layout keeps the real arrangement and fits the box', () {
      const box = Size(110, 28);
      final r = senseMapLayout(protoDisplays, box);
      for (final rect in r) {
        expect(rect.left, greaterThanOrEqualTo(0));
        expect(rect.top, greaterThanOrEqualTo(0));
        expect(rect.right, lessThanOrEqualTo(box.width));
        expect(rect.bottom, lessThanOrEqualTo(box.height));
      }
      // Display 2 (portrait) is left of display 1, display 3 above it.
      expect(r[1].right, lessThanOrEqualTo(r[0].left + 0.01));
      expect(r[2].bottom, lessThanOrEqualTo(r[0].top + 0.01));
      expect(r[1].height, greaterThan(r[1].width));
      expect((r[0].width - r[2].width).abs(), lessThan(0.01));
    });

    testWidgets('click a display, then Tümü', (tester) async {
      final picks = <int>[];
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: Center(
            child: SenseRemoteMapBar(
                displays: protoDisplays, current: 0, onPick: picks.add),
          ),
        ),
      ));
      await tester.tap(find.byKey(const ValueKey('sense-remote-map-1')));
      await tester.tap(find.byKey(const ValueKey('sense-remote-all')));
      expect(picks, [1, kAllDisplayValue]);
      expect(find.text('Tümü'), findsOneWidget);
    });

    testWidgets('no Tümü for one display or without multi-display support',
        (tester) async {
      Future<void> pump(List<SenseMapDisplay> d, bool allowAll) =>
          tester.pumpWidget(MaterialApp(
            home: Scaffold(
              body: SenseRemoteMapBar(
                  displays: d, current: 0, onPick: (_) {}, allowAll: allowAll),
            ),
          ));
      await pump(protoDisplays.take(1).toList(), true);
      expect(find.text('Tümü'), findsNothing);
      await pump(protoDisplays, false);
      expect(find.text('Tümü'), findsNothing);
    });

    test('titles', () {
      expect(senseDisplayTitle(protoDisplays[0]), 'Ekran 1 · ana');
      expect(senseDisplayTitle(protoDisplays[1]), 'Ekran 2');
    });
  });

  group('ghost mode toggle', () {
    TToggleMenu menu(bool value, List<bool?> log, {bool enabled = true}) =>
        TToggleMenu(
            child: const Text('x'),
            value: value,
            onChanged: enabled ? log.add : null);

    test('no privacy mode offered → disabled', () {
      expect(senseGhostToggle([], false), isNull);
    });

    test('karar #95: ghost mode starts on once per session; the next session starts on again', () {
      var turned = 0;
      void toggle() => turned++;
      final first = SenseAutoGhost();
      expect(first.run(ready: true, on: false, available: true, needsDisplay1: false, toggle: toggle), isTrue);
      expect(turned, 1);
      // The user switches it off inside the session: it is not switched on again.
      expect(first.run(ready: true, on: false, available: true, needsDisplay1: false, toggle: toggle), isFalse);
      expect(turned, 1);
      // The next session starts on again (nothing was kept).
      final second = SenseAutoGhost();
      expect(second.run(ready: true, on: false, available: true, needsDisplay1: false, toggle: toggle), isTrue);
      expect(turned, 2);
    });

    test('S21: "Yeniden bağlan" is a new start: ghost mode comes on again; a reconnect after a drop is not', () {
      var turned = 0;
      final g = SenseAutoGhost();
      bool image(int start) => g.run(
          start: start, ready: true, on: false, available: true, needsDisplay1: false, toggle: () => turned++);
      expect(image(0), isTrue);
      expect(image(0), isFalse, reason: 'the same session after a drop');
      expect(image(1), isTrue, reason: 'started again by the user');
      expect(image(1), isFalse);
      expect(turned, 2);
    });

    test('karar #95: where ghost mode cannot be used nothing happens, no error', () {
      var turned = 0;
      void toggle() => turned++;
      bool go({bool ready = true, bool on = false, bool available = true, bool d1 = false, VoidCallback? t}) =>
          SenseAutoGhost().run(
              ready: ready, on: on, available: available, needsDisplay1: d1, toggle: t ?? toggle);
      expect(go(available: false), isFalse);
      expect(go(d1: true), isFalse);
      expect(go(ready: false), isFalse);
      expect(go(on: true), isFalse);
      expect(SenseAutoGhost().run(ready: true, on: false, available: true, needsDisplay1: false, toggle: null),
          isFalse);
      expect(turned, 0);
    });

    test('senseGhostToggle: nothing offered, nothing to call', () {
      expect(senseGhostToggle([], false), isNull);
      expect(senseGhostToggle([menu(false, [], enabled: false)], false), isNull);
    });

    test('off → turns the first available one on', () {
      final a = <bool?>[];
      final b = <bool?>[];
      senseGhostToggle([menu(false, a, enabled: false), menu(false, b)], false)!();
      expect(a, isEmpty);
      expect(b, [true]);
    });

    test('on → turns the active one off', () {
      final a = <bool?>[];
      final b = <bool?>[];
      senseGhostToggle([menu(false, a), menu(true, b)], true)!();
      expect(a, isEmpty);
      expect(b, [false]);
    });
  });

  test('every text key is Turkish and present', () {
    for (final k in ['all', 'info', 'status', 'chat', 'ghost', 'not_reported']) {
      expect(senseRemoteText(k), isNot(k));
    }
    expect(kSenseRemoteText.values.join(' ').toLowerCase(), isNot(contains('rustdesk')));
  });
}
