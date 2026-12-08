// Sense Remote (Sürüm 14, TS14, H7): the Host window's 13 permission rows against the PANEL's rows
// (shared vector `uyum-matrisi-v1.json`, same bytes as the panel repo's
// `packages/shared/test-vectors/`). "Panel = uygulama": same rows, same order, same names.
//
// The option keys and their order are the contract; the labels are what a person reads in both
// places. No golden here: the rows' look is covered by the Host window goldens.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_hbb/sense/screens/host/data/permissions.dart';
import 'package:flutter_test/flutter_test.dart';

List<Map<String, dynamic>> _panelRows() {
  // `flutter test` runs in `flutter/`; the vector lives in `src/sense/testdata/`.
  final file = File('../src/sense/testdata/uyum-matrisi-v1.json');
  final json = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
  return (json['permission_rows'] as List).cast<Map<String, dynamic>>();
}

void main() {
  test('the app shows the panel\'s 13 permissions, option for option, in the panel\'s order', () {
    final panel = _panelRows();
    expect(kSenseHostPermissions.length, panel.length);
    expect(
      kSenseHostPermissions.map((p) => p.key).toList(),
      panel.map((r) => r['option'] as String).toList(),
    );
  });

  test('H7: every row has the same name in the app as in the panel', () {
    final panel = _panelRows();
    final diff = <String>[];
    for (var i = 0; i < panel.length; i++) {
      final app = kSenseHostPermissions[i].label;
      final theirs = panel[i]['label'] as String;
      // The panel names are Title case ("Klavye ve fare"); compare as written, not folded:
      // a different word order is a different name for the person.
      if (app != theirs) diff.add('${panel[i]['option']}: app "$app" != panel "$theirs"');
    }
    expect(diff, isEmpty, reason: 'rows named differently:\n${diff.join('\n')}');
  });

  test('only the wallpaper row decodes "on only when Y"; the others are on unless N', () {
    for (final p in kSenseHostPermissions) {
      final wallpaper = p.key == 'allow-remove-wallpaper';
      expect(p.onlyY, wallpaper, reason: p.key);
      expect(senseHostPermissionOn(p, ''), wallpaper ? isFalse : isTrue, reason: p.key);
      expect(senseHostPermissionOn(p, 'N'), isFalse, reason: p.key);
      expect(senseHostPermissionOn(p, 'Y'), isTrue, reason: p.key);
    }
  });
}
