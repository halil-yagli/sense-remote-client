// Sense Remote (Q3): the list of locked goldens (LOCKED.txt) must stay usable. The CI gate
// (.github/scripts/sense-locked-golden-gate.sh) reads this file with `grep -E`; a typo would
// silently lock nothing. This test checks the format and that every pattern still matches an
// existing golden image (an empty pattern means the screen was renamed without the lock).
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Repository-relative path with forward slashes.
String _rel(String path) {
  final p = path.replaceAll(r'\', '/');
  final i = p.indexOf('flutter/test/');
  if (i >= 0) return p.substring(i);
  // The test runs inside flutter/, so listed paths are relative to it ("test/goldens/…").
  return p.startsWith('test/') ? 'flutter/$p' : p;
}

void main() {
  final manifest = File('test/golden_locked/LOCKED.txt');

  List<(String, String)> entries() {
    final out = <(String, String)>[];
    for (final raw in manifest.readAsLinesSync()) {
      final line = raw.trim();
      if (line.isEmpty || line.startsWith('#')) continue;
      final bar = line.indexOf('|');
      expect(bar, greaterThan(0), reason: 'Satır "ad | ifade" biçiminde olmalı: $line');
      out.add((line.substring(0, bar).trim(), line.substring(bar + 1).trim()));
    }
    return out;
  }

  test('kilit listesi var ve en az bir satır içeriyor', () {
    expect(manifest.existsSync(), isTrue);
    expect(entries(), isNotEmpty);
  });

  test('her satırın ifadesi geçerli ve depo köküne göre (^flutter/test/…)', () {
    for (final (name, pattern) in entries()) {
      expect(pattern, startsWith('^flutter/test/'), reason: '$name: ifade ^flutter/test/ ile başlamalı');
      expect(() => RegExp(pattern), returnsNormally, reason: '$name: geçersiz ifade');
    }
  });

  test('her ekran satırı var olan en az bir golden görüntüsünü kilitliyor', () {
    final files = Directory('test/goldens')
        .listSync(recursive: true)
        .whereType<File>()
        .map((f) => _rel(f.path))
        .where((p) => p.endsWith('.png'))
        .toList();
    for (final (name, pattern) in entries()) {
      // The folder of the locked images itself may be empty until the first approved copy.
      if (pattern.startsWith('^flutter/test/golden_locked/')) continue;
      final re = RegExp(pattern);
      expect(files.any(re.hasMatch), isTrue, reason: '$name: "$pattern" hiçbir golden görüntüsüne uymuyor');
    }
  });
}
