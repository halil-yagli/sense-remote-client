// Sense Remote (Sürüm 14, #190; YH K8, G1): "Bu bilgisayar kurulmamış". Behaviour and golden
// images, 400 × 520 like the prototype window (`.awin.narrow`, P14 "Kurulmamış ekranı", reasons
// Rol yok / Okunamadı / Bozuk). The images are compared with the prototype by eye before they are
// accepted (İnşa planı §5); until the golden job made them, the image tests are skipped.

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_hbb/sense/screens/unconfigured/sense_unconfigured_page.dart';
import 'package:flutter_hbb/sense/strings/install.dart';

String t(String key, [Map<String, String> args = const {}]) => senseInstallText(key, args);

Future<void> pumpPage(WidgetTester tester, SenseUnconfiguredReason reason,
    {VoidCallback? onStart, VoidCallback? onClose, bool mac = false}) async {
  tester.view.physicalSize = kSenseUnconfiguredWindowSize;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(
    debugShowCheckedModeBanner: false,
    home: SenseUnconfiguredPage(
      key: const Key('golden'),
      reason: reason,
      mac: mac,
      onStartSetup: onStart ?? () {},
      onClose: mac ? null : (onClose ?? () {}),
    ),
  ));
  await tester.pump(const Duration(milliseconds: 50));
}

bool _missing(String name) =>
    !autoUpdateGoldenFiles && !File('test/goldens/unconfigured/$name.png').existsSync();

void main() {
  testWidgets('prototype text and one button only', (tester) async {
    var started = 0;
    await pumpPage(tester, SenseUnconfiguredReason.noRole, onStart: () => started++);
    expect(find.text(t('unconf-title-suffix')), findsOneWidget);
    expect(find.text('Bu bilgisayar kurulmamış'), findsOneWidget);
    expect(find.text(t('unconf-lead')), findsOneWidget);
    expect(find.text('Rol kaydı yok'), findsOneWidget);
    expect(
        find.text('Bu bilgisayarda Sense Remote henüz kurulmamış. '
            'Gelen bağlantı kabul edilmez; “kimlikle bağlan” yoktur.'),
        findsOneWidget);
    expect(find.text('Hata kodu SR-ROL-00 · yalnızca kurulum sihirbazı açılabilir.'),
        findsOneWidget);
    // Nothing else to press: no ID, no password, no connect box, no settings.
    expect(find.byType(TextField), findsNothing);
    await tester.tap(find.byKey(const Key('sense-unconfigured-start')));
    expect(started, 1);
  });

  testWidgets('reasons: unreadable SR-ROL-02, invalid SR-ROL-03', (tester) async {
    await pumpPage(tester, SenseUnconfiguredReason.unreadable);
    expect(find.text('Rol okunamadı'), findsOneWidget);
    expect(find.textContaining('SR-ROL-02'), findsOneWidget);
    await pumpPage(tester, SenseUnconfiguredReason.invalid);
    expect(find.text('Rol kaydı bozuk'), findsOneWidget);
    expect(find.textContaining('SR-ROL-03'), findsOneWidget);
  });

  testWidgets('Windows: own close button; macOS: none (traffic lights)', (tester) async {
    var closed = 0;
    await pumpPage(tester, SenseUnconfiguredReason.noRole, onClose: () => closed++);
    await tester.tap(find.byKey(const Key('sense-unconfigured-close')));
    expect(closed, 1);
    await pumpPage(tester, SenseUnconfiguredReason.noRole, mac: true);
    expect(find.byKey(const Key('sense-unconfigured-close')), findsNothing);
  });

  testWidgets('no overflow at the window size', (tester) async {
    for (final r in SenseUnconfiguredReason.values) {
      await pumpPage(tester, r);
      expect(tester.takeException(), isNull, reason: r.name);
    }
  });

  for (final (reason, name) in [
    (SenseUnconfiguredReason.noRole, 's14_unconfigured_no_role'),
    (SenseUnconfiguredReason.unreadable, 's14_unconfigured_unreadable'),
    (SenseUnconfiguredReason.invalid, 's14_unconfigured_invalid'),
  ]) {
    testWidgets('golden $name', (tester) async {
      await pumpPage(tester, reason);
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
      await tester.pump(const Duration(milliseconds: 50));
      await expectLater(find.byKey(const Key('golden')),
          matchesGoldenFile('../../goldens/unconfigured/$name.png'));
    }, skip: _missing(name), tags: const ['golden']);
  }
}
