// Sense Remote (C2, YH O8): the "Bilgisayar durumu" content comes from the
// panel's peer-status; a value the computer did not send is "okunamadı" (null),
// never guessed. Colours follow T6 and a category takes its worst value.
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_hbb/sense/screens/session/data/peer_status.dart';
import 'package:flutter_hbb/sense/screens/session/data/health.dart';
import 'package:flutter_hbb/sense/screens/session/popups/status/status_format.dart';
import 'package:flutter_hbb/sense/screens/session/popups/status/status_model.dart';
import 'package:flutter_hbb/sense/tokens/sense_tokens.dart';

import 'fixtures.dart';

SenseStatusCategory cat(SenseStatusView v, String id) => v.categories.firstWhere((c) => c.id == id);

Iterable<SenseStatusRow> flat(List<SenseStatusRow> rows) sync* {
  for (final r in rows) {
    yield r;
    if (r is SenseStatusCard) yield* flat(r.rows);
  }
}

SenseStatusLine line(List<SenseStatusRow> rows, String label) =>
    flat(rows).whereType<SenseStatusLine>().firstWhere((l) => l.label == label);

SenseStatusMeter meter(List<SenseStatusRow> rows, String label) =>
    flat(rows).whereType<SenseStatusMeter>().firstWhere((m) => m.label == label);

void main() {
  group('parse', () {
    test('health_v2 and inventory are read from the same body', () {
      final f = parseFull(fullJson());
      expect(f.status.online, isTrue);
      expect(f.health!.cpuMhz, 4050);
      expect(f.health!.topProcesses, hasLength(3));
      expect(f.inventory!.cpu!.model, contains('i7-12700'));
      expect(f.inventory!.physicalDisks!.first.mounts, ['C:']);
      expect(f.inventory!.network!.last.connected, isFalse);
    });

    test('out-of-range and badly shaped values are dropped, not clamped', () {
      final j = fullJson();
      final h = j['health']! as Map<String, Object?>;
      h['cpu_temp_c'] = 400;
      h['gpu_temp_c'] = 0; // "no sensor"
      h['cpu_pct'] = 'yüksek';
      final inv = j['inventory']! as Map<String, Object?>;
      (inv['network']! as List).add({'name': 'X', 'mac': 'not-a-mac'});
      final f = parseFull(j);
      expect(f.health!.cpuTempC, isNull);
      expect(f.health!.gpuTempC, isNull);
      expect(f.health!.cpuPct, isNull);
      expect(f.inventory!.network!.last.mac, isNull);
    });

    test('an invalid answer is null', () {
      expect(SensePeerStatusFull.parse('{"x":1}'), isNull);
      expect(SensePeerStatusFull.parse('nope'), isNull);
    });
  });

  group('view of the example computer (img c06, s01–s06)', () {
    final v = senseBuildStatusView(parseFull(fullJson()));

    test('eight categories in the locked order', () {
      expect(v.categories.map((c) => c.title), [
        'İşlemci', 'Ekran kartı', 'Bellek', 'Depolama', 'Ağ', 'Ekranlar', 'Bileşenler', 'Yazılım ve sürücüler',
      ]);
    });

    test('summaries', () {
      expect(cat(v, 'cpu').summary, 'i7-12700 · %23 · 58 °C');
      expect(cat(v, 'gpu').summary, 'RTX 4070 · %71 · 84 °C');
      expect(cat(v, 'memory').summary, '14,1 / 32 GB · %44');
      expect(cat(v, 'storage').summary, 'C: %62 · D: %96');
      expect(cat(v, 'network').summary, '3 bağdaştırıcı · 192.168.10.42');
      expect(cat(v, 'displays').summary, '3 ekran · 2× 4K + 1× 1080p');
      expect(cat(v, 'components').summary, 'PRIME B660M-A D4 · BIOS 2611');
      expect(cat(v, 'software').summary, 'Windows 11 Pro 24H2 · Sense Remote 3');
    });

    test('levels: GPU 84 °C orange, D: %96 red, overall "Dikkat gerekiyor"', () {
      expect(cat(v, 'cpu').level, SenseLevel.ok);
      expect(cat(v, 'gpu').level, SenseLevel.warn);
      expect(cat(v, 'storage').level, SenseLevel.hot);
      expect(v.level, SenseLevel.hot);
      expect(v.title, 'Dikkat gerekiyor');
      expect(v.alerts.map((c) => c.title), ['Ekran kartı', 'Depolama']);
    });

    test('overall box: six meters with % · °C', () {
      expect(v.meters.map((m) => m.label), ['İşlemci', 'Ekran kartı', 'Bellek', 'Disk C:', 'Disk D:', 'Ağ']);
      expect(v.meters.map((m) => m.text),
          ['%23 · 58 °C', '%71 · 84 °C', '14,1 / 32 GB', '%62 · 41 °C', '%96', '↓ 12 · ↑ 3 Mbit/s']);
      expect(v.meters[1].valueLevel, SenseLevel.warn);
      expect(v.meters[1].barLevel, SenseLevel.ok);
      expect(v.meters[4].barLevel, SenseLevel.hot);
    });

    test('İşlemci rows', () {
      final rows = cat(v, 'cpu').rows;
      expect(meter(rows, 'Kullanım').text, '%23');
      expect(line(rows, 'Sıcaklık').value, '58 °C');
      expect(line(rows, 'Model').value, '12th Gen Intel(R) Core(TM) i7-12700');
      expect(line(rows, 'Çekirdek / iş parçacığı').value, '12 / 20');
      expect(line(rows, 'Temel / anlık hız').value, '2,10 / 4,05 GHz');
      expect(line(rows, 'TouchDesigner.exe').value, '%14');
    });

    test('Ekran kartı: one card per GPU, integrated tagged, Kopyala text', () {
      final cards = cat(v, 'gpu').rows.whereType<SenseStatusCard>().toList();
      expect(cards.map((c) => c.title), ['NVIDIA GeForce RTX 4070', 'Intel UHD Graphics 770']);
      expect(cards[1].tags, ['tümleşik']);
      expect(cards[0].level, SenseLevel.warn);
      expect(meter(cards[0].rows, 'Video belleği').text, '5,8 / 12 GB');
      expect(line(cards[0].rows, 'Güç').value, '148 W');
      expect(line(cards[0].rows, 'Sürücü tarihi').value, '05.12.2025');
      expect(cards[0].copyText, contains('Sürücü sürümü: 31.0.15.6636'));
      // Integrated: no own temperature, fan or power rows.
      expect(flat(cards[1].rows).whereType<SenseStatusLine>().map((l) => l.label), ['Sürücü sürümü', 'Sürücü tarihi']);
    });

    test('Bellek: modules and free slots', () {
      final rows = cat(v, 'memory').rows;
      expect(line(rows, 'Kullanılabilir').value, '17,9 GB');
      expect(line(rows, 'Sayfa dosyası').value, '2,1 / 8 GB');
      expect(line(rows, 'Yuva A2').value, '16 GB DDR4-3200 · Kingston KF432C16BB/16');
      expect(line(rows, 'Boş yuva').value, '2 / 4');
    });

    test('Depolama: disk cards, unread temperature and total written (not in fixture) stay "okunamadı"', () {
      final cards = cat(v, 'storage').rows.whereType<SenseStatusCard>().toList();
      expect(cards.map((c) => c.title), ['Samsung SSD 980 PRO 1TB', 'WDC WD20EZBX 2TB']);
      expect(cards.map((c) => c.tags), [['NVMe'], ['SATA HDD']]);
      expect(meter(cards[0].rows, 'C: Sistem').text, '577 / 931 GB');
      expect(meter(cards[1].rows, 'D: İçerik').text, '1,75 / 1,82 TB');
      expect(line(cards[0].rows, 'Sağlık').value, 'İyi · kalan ömür %96');
      expect(line(cards[0].rows, 'Anlık okuma / yazma').value, '24 / 3 MB/s');
      expect(line(cards[1].rows, 'Sıcaklık').value, isNull);
      expect(line(cards[0].rows, 'Toplam yazılan').value, isNull);
      expect(cards[1].level, SenseLevel.hot);
    });

    test('Depolama: Toplam yazılan / Açılıştan beri yazılan / okunamadı', () {
      final win = SenseHealthPhysicalDisk.fromJson({'id': '0', 'written_gb': 18450.3});
      expect(senseWrittenLine(win).label, 'Toplam yazılan');
      expect(senseWrittenLine(win).value, '18,5 TB');
      final small = SenseHealthPhysicalDisk.fromJson({'id': '0', 'written_gb': 640.2});
      expect(senseWrittenLine(small).value, '640 GB');
      // macOS: only the since-boot counter; its own label, never "Toplam yazılan".
      final mac = SenseHealthPhysicalDisk.fromJson({'id': 'disk0', 'written_boot_gb': 12.5});
      expect(senseWrittenLine(mac).label, 'Açılıştan beri yazılan');
      expect(senseWrittenLine(mac).value, '13 GB');
      // The lifetime value wins when both exist.
      final both = SenseHealthPhysicalDisk.fromJson({'id': '0', 'written_gb': 100, 'written_boot_gb': 5});
      expect(senseWrittenLine(both).label, 'Toplam yazılan');
      // Unread / out of range: "okunamadı".
      expect(senseWrittenLine(null).value, isNull);
      expect(senseWrittenLine(SenseHealthPhysicalDisk.fromJson({'id': '1', 'written_gb': -4})).value, isNull);
    });

    test('Ağ: wired first, STATİK / DHCP tags, unplugged adapter short', () {
      final cards = cat(v, 'network').rows.whereType<SenseStatusCard>().toList();
      expect(cards.map((c) => c.title), ['Ethernet', 'Ethernet 2', 'Wi-Fi']);
      expect(cards.map((c) => c.tags), [['bağlı'], ['kablo takılı değil'], ['bağlı']]);
      final eth = cards[0].rows;
      expect(line(eth, 'IPv4').value, '192.168.10.42 /24');
      expect(line(eth, 'IPv4').tag, 'STATİK');
      expect(line(eth, 'IPv4').tagStrong, isTrue);
      expect(line(eth, 'IPv4 (ek)').value, '10.0.0.5 /8');
      expect(line(eth, 'DNS').value, '192.168.10.1 · 1.1.1.1');
      expect(line(eth, 'Hız').value, '1 Gbit/s');
      expect(meter(eth, 'Anlık trafik').text, '↓ 12 · ↑ 3 Mbit/s');
      expect(meter(eth, 'Anlık trafik').traffic!.down, '12');
      expect(meter(eth, 'Anlık trafik').traffic!.up, '3');
      expect(flat(cards[1].rows).whereType<SenseStatusLine>().map((l) => l.label), ['Kart', 'MAC']);
      expect(line(cards[2].rows, 'IPv4').tag, 'DHCP');
      expect(line(cards[2].rows, 'Ağ adı').value, 'Ornek-Personel · 5 GHz · sinyal %78');
      expect(cat(v, 'network').rows.last, isA<SenseStatusNote>());
    });

    test('Ekranlar, Bileşenler, Yazılım', () {
      expect(line(cat(v, 'displays').rows, '1 · Ana').value, 'Samsung QM55B · 3840×2160 · 60 Hz · HDMI · %150');
      final comp = cat(v, 'components').rows;
      expect(line(comp, 'BIOS').value, '2611 · 24.10.2025');
      expect(line(comp, 'USB aygıtları').value, 'Logitech K400, Elo Touch 2201L, Stream Deck MK.2');
      // macOS-only field on a Windows computer: no row at all (Sürüm 11, #124).
      expect(flat(comp).whereType<SenseStatusLine>().where((l) => l.label == 'Elektrik kesilince'), isEmpty);
      final soft = cat(v, 'software').rows;
      expect(line(soft, 'Açık kalma').value, '3 gün 4 sa');
      expect(line(soft, 'Son güncelleme').value, '12.11.2026');
      expect(line(soft, 'Ekran kartı').value, 'NVIDIA 566.36');
      expect(soft.whereType<SenseStatusLine>().where((l) => l.label == 'Sürüm').last.value, '3 (rol: Host)');
      expect(line(soft, 'Hizmet').value, 'Çalışıyor');
    });
  });

  // Sürüm 10 (#117): the RTX 4090 of a Host with an AMD iGPU was listed twice, one card with values
  // and one entirely "okunamadı" (a second DXGI entry of the same card, or a name spelled with a
  // different case / spacing in the inventory). One card per GPU.
  group('one card per graphics card (#117)', () {
    Map<String, Object?> withGpus(List<Map<String, Object?>> live, List<Map<String, Object?>>? inv) {
      final json = fullJson();
      (json['health'] as Map<String, Object?>)['gpus'] = live;
      if (inv == null) {
        json.remove('inventory');
      } else {
        (json['inventory'] as Map<String, Object?>)['gpus'] = inv;
      }
      return json;
    }

    const rtx = {'name': 'NVIDIA GeForce RTX 4090', 'util_pct': 12, 'vram_used_mb': 2100, 'vram_total_mb': 24564,
      'temp_c': 41, 'fan_pct': 30, 'power_w': 60};
    const ghost = {'name': 'NVIDIA GeForce RTX 4090', 'vram_total_mb': 24564};
    const amd = {'name': 'AMD Radeon(TM) Graphics', 'util_pct': 1, 'vram_total_mb': 512};

    List<SenseStatusCard> cards(Map<String, Object?> json) =>
        cat(senseBuildStatusView(parseFull(json)), 'gpu').rows.whereType<SenseStatusCard>().toList();

    test('a value-less twin of a live card is dropped (no inventory)', () {
      final c = cards(withGpus([ghost, rtx, amd], null));
      expect(c.map((x) => x.title), ['NVIDIA GeForce RTX 4090', 'AMD Radeon(TM) Graphics']);
      expect(line(c[0].rows, 'Sıcaklık').value, '41 °C');
    });

    test('the inventory card takes the live entry with values, whatever the case / spacing', () {
      final c = cards(withGpus([ghost, rtx, amd], [
        {'name': 'NVIDIA  GeForce RTX 4090 ', 'integrated': false, 'driver_version': '32.0.15.9144',
          'driver_date': '2025-12-02'},
        {'name': 'amd radeon(tm) graphics', 'driver_version': '32.0.13034.7001'},
      ]));
      expect(c, hasLength(2));
      expect(line(c[0].rows, 'Sürücü sürümü').value, '32.0.15.9144');
      expect(line(c[0].rows, 'Sıcaklık').value, '41 °C');
      expect(meter(c[1].rows, 'Kullanım').text, '%1');
      expect(line(c[1].rows, 'Sürücü sürümü').value, '32.0.13034.7001');
    });

    test('two real cards of one model (both with values) stay two', () {
      final second = Map<String, Object?>.of(rtx)..['util_pct'] = 80;
      expect(cards(withGpus([rtx, second], null)), hasLength(2));
    });
  });

  group('every field is real data or "okunamadı" (O8 acceptance)', () {
    test('an older computer without inventory shows "okunamadı", nothing invented', () {
      final v = senseBuildStatusView(parseFull(v1Json()));
      final cpu = cat(v, 'cpu').rows;
      expect(meter(cpu, 'Kullanım').text, '%12');
      expect(line(cpu, 'Model').value, isNull);
      expect(line(cpu, 'Temel / anlık hız').value, isNull);
      expect(cpu.whereType<SenseStatusUnreadable>(), hasLength(1)); // processes
      expect(line(cat(v, 'memory').rows, 'Boş yuva').value, isNull);
      expect(cat(v, 'network').rows.single, isA<SenseStatusUnreadable>());
      expect(cat(v, 'components').level, SenseLevel.unknown);
      // Volume without an inventory disk still shown, from health.
      expect(meter(cat(v, 'storage').rows, 'C:').text, '190 / 476 GB');
    });

    test('S22: no health values at all: "Ölçüm gelmedi", not "Her şey normal"', () {
      final v = senseBuildStatusView(parseFull(v1Json()..['health'] = null));
      expect((v.level, v.title), (SenseLevel.unknown, 'Ölçüm gelmedi'));
      expect(senseBuildStatusView(parseFull(v1Json())).title, 'Her şey normal');
    });

    test('without inventory, every inventory line is "okunamadı"', () {
      final v = senseBuildStatusView(parseFull(v1Json()));
      for (final id in ['components', 'software']) {
        for (final l in flat(cat(v, id).rows).whereType<SenseStatusLine>()) {
          if (['Açık kalma', 'Sürüm', 'Hizmet'].contains(l.label)) continue;
          expect(l.value, isNull, reason: '$id / ${l.label}');
        }
      }
    });
  });

  // Sürüm 11 (#119, #124): "okunamadı" only where a value should have come. A value the
  // computer's system has no notion of is not drawn; one its hardware never gives says so.
  group('platform: hidden, not reported, unreadable (#124)', () {
    Iterable<String> labels(List<SenseStatusRow> rows) => flat(rows).whereType<SenseStatusLine>().map((l) => l.label);

    // A Mac Host as Sürüm 11 sends it (shapes from the Rust parsers' samples).
    Map<String, Object?> macJson() {
      final j = fullJson();
      j['platform'] = 'macos-arm64';
      j['network'] = [
        {'name': 'Wi-Fi', 'kind': 'wifi', 'ipv4': ['192.168.1.20/24'], 'up': true},
      ];
      j['health'] = {
        'at': 1795000000, 'cpu_pct': 9, 'cpu_temp_c': 48, 'mem_used_mb': 9000, 'mem_total_mb': 16384,
        'mem_available_mb': 6200, 'swap_used_mb': 1024, 'swap_total_mb': 2048, 'uptime_s': 3600,
        'disks': [{'mount': '/', 'used_pct': 40, 'total_gb': 460}],
        'gpus': [{'name': 'Apple M2', 'util_pct': 12, 'vram_used_mb': 261, 'vram_total_mb': 16384}],
        'physical_disks': [{'id': 'disk0', 'read_bps': 1000, 'write_bps': 2000, 'written_boot_gb': 12.5}],
        'wifi': {'name': 'en1', 'band': '5 GHz', 'signal_pct': 84},
      };
      j['inventory'] = {
        'at': 1795000000,
        'cpu': {'model': 'Apple M2', 'cores': 8, 'threads': 8},
        'gpus': [{'name': 'Apple M2', 'integrated': true}],
        'memory': {'total_mb': 16384, 'modules': [{'size_mb': 16384, 'kind': 'LPDDR5', 'manufacturer': 'Hynix'}]},
        'physical_disks': [{'id': 'disk0', 'model': 'APPLE SSD AP0512Z', 'bus': 'nvme', 'media': 'ssd',
          'size_gb': 465.9, 'firmware': '387.100.', 'health': 'ok'}],
        'network': [
          {'name': 'Wi-Fi', 'device': 'en1', 'kind': 'wifi', 'connected': true, 'speed_mbps': 866, 'dhcp': true},
        ],
        'board': {'manufacturer': 'Apple', 'product': 'Mac mini (Mac14,3)'},
        'bios': {'vendor': 'Apple', 'version': '10151.121.1'},
        'serial': 'ORNEK00MAC',
        'audio': ['Mac mini Speakers'],
        'usb': ['Magic Keyboard'],
        'power_restore': true,
        'os': {'name': 'macOS', 'version': '14.5', 'build': '23F79', 'last_update': '2024-05-20'},
      };
      return j;
    }

    test('platform from the panel, else from the inventory', () {
      expect(senseStatusPlatform(parseFull(macJson())), SenseStatusPlatform.mac);
      expect(senseStatusPlatform(parseFull(fullJson())), SenseStatusPlatform.windows);
      final noPlatform = macJson()..remove('platform');
      expect(senseStatusPlatform(parseFull(noPlatform)), SenseStatusPlatform.mac, reason: 'board maker Apple');
      expect(senseStatusPlatform(parseFull(v1Json())), SenseStatusPlatform.unknown);
      final winPanel = v1Json()..['platform'] = 'windows-x64';
      expect(senseStatusPlatform(parseFull(winPanel)), SenseStatusPlatform.windows);
    });

    test('Mac: rows macOS has no notion of are not drawn', () {
      final v = senseBuildStatusView(parseFull(macJson()));
      expect(labels(cat(v, 'cpu').rows), isNot(contains('Temel / anlık hız')));
      final gpu = cat(v, 'gpu').rows.whereType<SenseStatusCard>().single;
      expect(labels(gpu.rows), isNot(anyOf(contains('Sürücü sürümü'), contains('Sıcaklık'), contains('Fan'))));
      expect(meter(gpu.rows, 'Paylaşılan bellek').text, isNotNull);
      final mem = cat(v, 'memory').rows;
      expect(labels(mem), isNot(contains('Boş yuva')));
      expect(line(mem, 'Birleşik bellek').value, '16 GB LPDDR5 · Hynix');
      expect(line(mem, 'Kullanılabilir').value, isNotNull);
      final disk = cat(v, 'storage').rows.whereType<SenseStatusCard>().first;
      expect(disk.title, 'APPLE SSD AP0512Z');
      expect(labels(disk.rows), isNot(contains('Sıcaklık')));
      expect(line(disk.rows, 'Açılıştan beri yazılan').value, '13 GB');
      final net = cat(v, 'network').rows.whereType<SenseStatusCard>().single;
      expect(labels(net.rows), isNot(anyOf(contains('Kart'), contains('Sürücü sürümü'))));
      expect(line(net.rows, 'Ağ adı').value, '5 GHz · sinyal %84');
      expect(line(net.rows, 'Hız').value, '866 Mbit/s');
      final comp = cat(v, 'components').rows;
      expect(labels(comp), isNot(contains('Güç planı')));
      expect(line(comp, 'Elektrik kesilince').value, isNotNull);
      final soft = cat(v, 'software').rows;
      expect(labels(soft), isNot(contains('Yonga seti')));
      expect(line(soft, 'Son güncelleme').value, '20.05.2024');
      // Nothing left that macOS cannot give: every remaining line has a value.
      for (final id in ['cpu', 'gpu', 'memory', 'storage', 'components']) {
        for (final l in flat(cat(v, id).rows).whereType<SenseStatusLine>()) {
          expect(l.value, isNotNull, reason: '$id / ${l.label}');
        }
      }
    });

    test('Windows: the same missing values stay "okunamadı"', () {
      final j = fullJson();
      final inv = j['inventory']! as Map<String, Object?>;
      (inv['cpu']! as Map<String, Object?>).remove('base_mhz');
      (j['health']! as Map<String, Object?>).remove('cpu_mhz');
      final v = senseBuildStatusView(parseFull(j));
      final speed = line(cat(v, 'cpu').rows, 'Temel / anlık hız');
      expect(speed.value, isNull);
      expect(speed.shownValue, 'okunamadı');
      expect(labels(cat(v, 'memory').rows), contains('Boş yuva'));
      expect(labels(cat(v, 'components').rows), contains('Güç planı'));
    });

    test('a value the hardware never gives: "bu bilgisayar bildirmiyor"', () {
      final j = fullJson();
      (j['health']! as Map<String, Object?>)['gpus'] = [
        {'name': 'AMD Radeon RX 7800 XT', 'util_pct': 30, 'vram_used_mb': 4000, 'vram_total_mb': 16368},
        {'name': 'NVIDIA GeForce RTX 4060 Laptop GPU', 'util_pct': 5, 'temp_c': 52},
      ];
      final inv = j['inventory']! as Map<String, Object?>;
      inv['gpus'] = [
        {'name': 'AMD Radeon RX 7800 XT', 'integrated': false},
        {'name': 'NVIDIA GeForce RTX 4060 Laptop GPU', 'integrated': false},
      ];
      inv.remove('serial');
      final v = senseBuildStatusView(parseFull(j));
      final cards = cat(v, 'gpu').rows.whereType<SenseStatusCard>().toList();
      final amd = line(cards[0].rows, 'Sıcaklık');
      expect(amd.value, isNull);
      expect(amd.shownValue, 'bu bilgisayar bildirmiyor');
      expect(amd.copyText, 'Sıcaklık: bu bilgisayar bildirmiyor');
      expect(line(cards[1].rows, 'Sıcaklık').value, '52 °C');
      expect(line(cards[1].rows, 'Fan').shownValue, 'bu bilgisayar bildirmiyor');
      // Firmware read, no serial in it.
      expect(line(cat(v, 'components').rows, 'Seri no').shownValue, 'bu bilgisayar bildirmiyor');
      // Without an inventory nothing is claimed: "okunamadı".
      final old = senseBuildStatusView(parseFull(v1Json()));
      expect(line(cat(old, 'components').rows, 'Seri no').shownValue, 'okunamadı');
    });

    test('Windows Host without an inventory disk list: temperature and written still shown (#119)', () {
      final j = fullJson();
      (j['inventory']! as Map<String, Object?>).remove('physical_disks');
      final h = j['health']! as Map<String, Object?>;
      h['disks'] = [{'mount': 'C:', 'used_pct': 62, 'total_gb': 931}];
      h['physical_disks'] = [{'id': '0', 'read_bps': 24000000, 'write_bps': 3000000, 'temp_c': 41, 'written_gb': 18450.3}];
      final v = senseBuildStatusView(parseFull(j));
      final card = cat(v, 'storage').rows.whereType<SenseStatusCard>().single;
      expect(card.title, 'Fiziksel disk 0');
      expect(meter(card.rows, 'C:').text, isNotNull);
      expect(line(card.rows, 'Sıcaklık').value, '41 °C');
      expect(line(card.rows, 'Toplam yazılan').value, '18,5 TB');
      expect(line(card.rows, 'Anlık okuma / yazma').value, '24 / 3 MB/s');
      // The overview takes the single disk's temperature for its volume.
      expect(v.meters.firstWhere((m) => m.label.startsWith('Disk')).text, contains('41 °C'));
    });

    test('two live disks without an inventory list: one card each, volumes apart', () {
      final j = fullJson();
      (j['inventory']! as Map<String, Object?>).remove('physical_disks');
      final v = senseBuildStatusView(parseFull(j));
      final titles = cat(v, 'storage').rows.whereType<SenseStatusCard>().map((c) => c.title).toList();
      expect(titles, containsAllInOrder(['Fiziksel disk 0', 'Fiziksel disk 1']));
      expect(titles.where((t) => t.startsWith('Disk ')), isNotEmpty);
    });
  });

  group('format', () {
    test('Turkish numbers', () {
      expect(senseNum(14.099), '14,1');
      expect(senseNum(32), '32');
      expect(senseNum(1840, digits: 0), '1.840');
      expect(senseGhz(2100), '2,10');
      expect(sensePct(0.2), '%0,2');
      expect(sensePct(96), '%96');
      expect(senseUptime(274000), '3 gün 4 sa');
      expect(senseAgo(const Duration(seconds: 8)), '8 sn önce');
      expect(senseAgo(const Duration(minutes: 3)), '3 dk önce');
      expect(senseLinkSpeed(866), '866 Mbit/s');
      expect(senseShortCpu('AMD Ryzen 7 5800X 8-Core Processor'), 'Ryzen 7 5800X');
      expect(senseShortCpu('Apple M2 Pro'), 'M2 Pro');
    });
  });
}
