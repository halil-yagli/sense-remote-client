// Sense Remote (#177, denetim s13-tarama-A): KANITLAYICI testler — v12 koduyla başarısızdı;
// Sürüm 13 düzeltmesiyle (data/owner_registry.dart sayaçları, controllerFor host bağlama) geçer. remote_page.dart (ve view_camera_page.dart) gövdesini iki kez yeniden
// kurar: peer info gelince kartların önüne SenseConnectionLayers eklenir (Stack sırası kayar),
// ilk görüntü gelince gövde BlockableOverlay'e sarılır. İkisinde de SenseConnectLayer aynı
// denetleyiciyle YENİ öğe olarak takılır; yeni initState `start()` (`_timer ??=` eski
// zamanlayıcıyı tutar) + registerConnect yapar, kare sonunda eski dispose `stop()` +
// unregisterConnect çalışır: zamanlayıcı ve hub kaydı gider, "Bağlanılıyor" kartı donar.
import 'package:flutter/material.dart';
import 'package:flutter_hbb/sense/diag_log.dart';
import 'package:flutter_hbb/sense/sense.dart';
import 'package:flutter_hbb/sense/screens/session/layers/connect_cards.dart';
import 'package:flutter_hbb/sense/screens/session/layers/data/session_hub.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support.dart';

enum _Shape { plain, siblingBefore, wrapped }

Widget _window(String id, FakeConnectHost host, _Shape shape) {
  final cards = SenseConnectCards.attach(id, kind: SenseConnectKind.screen, host: host);
  return MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: senseTheme(),
    builder: (context, w) => MediaQuery(
      data: MediaQuery.of(context).copyWith(disableAnimations: true),
      child: w!,
    ),
    home: Scaffold(
      body: switch (shape) {
        // Bağlanırken: [görüntü, kartlar].
        _Shape.plain => Stack(children: [
            const Positioned.fill(child: SizedBox.expand()),
            Positioned.fill(child: cards),
          ]),
        // pi.isSet: [görüntü, SenseConnectionLayers, kartlar] (remote_page.dart:860–869).
        _Shape.siblingBefore => Stack(children: [
            const Positioned.fill(child: SizedBox.expand()),
            const Positioned.fill(child: SizedBox.expand(key: Key('layers'))),
            Positioned.fill(child: cards),
          ]),
        // İlk görüntü: gövde BlockableOverlay içinde (remote_page.dart:885–897).
        _Shape.wrapped => Padding(
            padding: EdgeInsets.zero,
            child: Stack(children: [
              const Positioned.fill(child: SizedBox.expand()),
              Positioned.fill(child: cards),
            ]),
          ),
      },
    ),
  );
}

Future<void> _seconds(WidgetTester tester, int n) async {
  for (var i = 0; i < n; i++) {
    await tester.pump(const Duration(seconds: 1));
  }
}

void main() {
  setUp(() => senseDiagEventTestSink = (_, __, ___) {});
  tearDown(() => senseDiagEventTestSink = null);

  // Kontrol: gövde yeniden kurulmazsa (bugünkü birim testlerinin durumu) kart kalkar — GEÇER.
  for (final shape in [_Shape.plain, _Shape.siblingBefore, _Shape.wrapped]) {
    testWidgets('#177: gövde yeniden kurulunca ($shape) bağlantı gelince "Bağlanılıyor" kalkar',
        (tester) async {
      final id = 'p177-${shape.name}';
      addTearDown(() => SenseConnectCards.remove(id));
      final host = FakeConnectHost();
      await tester.pumpWidget(_window(id, host, _Shape.plain));
      await tester.pump();
      expect(find.byKey(const ValueKey('sense-connect-connecting')), findsOneWidget);

      // Peer info / ilk görüntü 1 sn'den önce gelir (cihazda: 5 ms + ilk kare 209 ms).
      host
        ..step = 2
        ..connected = true;
      await tester.pumpWidget(_window(id, host, shape));
      await _seconds(tester, 3);

      expect(find.byKey(const ValueKey('sense-connect-connecting')), findsNothing,
          reason: 'bağlantı kuruldu; kart 1 sn içinde kalkmalı (cihazda kalmadı: #177)');
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets('#177: yeniden takılan kart katmanı hub kaydını korur (parola kartı yine gelir)', (tester) async {
    const id = 'p177-hub';
    addTearDown(() => SenseConnectCards.remove(id));
    final host = FakeConnectHost();
    await tester.pumpWidget(_window(id, host, _Shape.plain));
    await tester.pumpWidget(_window(id, host, _Shape.wrapped));
    await tester.pump();
    expect(SenseSessionHub.onMessage(id, 'input-password', 'Password Required', ''), isTrue,
        reason: 'eski dispose unregisterConnect ile yeni kaydı silmemeli');
    await tester.pumpWidget(const SizedBox());
  });

  test('#177: aynı kimliğe yeni oturum (yeni FFI) eski denetleyiciyi/host\'u devralmaz', () {
    const id = 'p177-stale';
    addTearDown(() => SenseConnectCards.remove(id));
    final oldHost = FakeConnectHost();
    final newHost = FakeConnectHost()..connected = true;
    SenseConnectCards.controllerFor(id, kind: SenseConnectKind.screen, host: oldHost);
    // Eski sayfanın remove(id)'si henüz çalışmadı (async dispose / treeChurn / orphan).
    final c = SenseConnectCards.controllerFor(id, kind: SenseConnectKind.screen, host: newHost);
    expect(c.host, same(newHost), reason: 'putIfAbsent yeni host\'u yok sayıyor');
  });

  test('#177-B: oturum katmanı yeniden takılınca hub kaydı kalır (aynı sahip, eski dispose)', () {
    // session_layers.dart:75/87 — aynı SenseLayerController'ın onMessage'ı: yeni initState
    // register, sonra eski dispose unregister (tear-off `==`) → kayıt silinir.
    bool handler(String type, String title, String text) => true;
    final owner = handler;
    SenseSessionHub.register('p177-layers', owner); // eski widget
    SenseSessionHub.register('p177-layers', owner); // yeni widget (ilk görüntü sarmalı)
    SenseSessionHub.unregister('p177-layers', owner); // eski widget'ın dispose'u
    expect(SenseSessionHub.onMessage('p177-layers', 'restarting', 'Connection Error', 'x'), isTrue,
        reason: 'kopma/bitme mesajı Sense katmanına ulaşmalı, stok kutuya düşmemeli');
  });
}
