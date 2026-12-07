// Sense Remote: the layers on screen (YH O13 c11/c12, O14 n07, O15 n08): every button,
// the in-place second step, colours by limit, and golden images.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_hbb/sense/sense.dart';
import 'package:flutter_hbb/sense/screens/session/bar/sense_session_frame.dart';
import 'package:flutter_hbb/sense/screens/session/data/session_state.dart' as bar show SenseBarPopup, SenseLinkSample, SenseLinkPath;
import 'package:flutter_hbb/sense/screens/session/data/frame_rate.dart';
import 'package:flutter_hbb/sense/screens/session/popups/note/note_state.dart';
import 'package:flutter_hbb/sense/screens/session/popups/status/status_strings.dart';
import 'package:flutter_hbb/sense/screens/session/layers/data/session_hub.dart';
import 'package:flutter_hbb/sense/screens/session/layers/layer_controller.dart';
import 'package:flutter_hbb/sense/screens/session/layers/layer_spec.dart';
import 'package:flutter_hbb/sense/screens/session/layers/layer_strings.dart';
import 'package:flutter_hbb/sense/screens/session/layers/layer_views.dart';
import 'package:flutter_hbb/sense/screens/session/layers/link_machine.dart';
import 'package:flutter_hbb/sense/screens/session/layers/session_end.dart';
import 'package:flutter_hbb/sense/screens/session/layers/session_layers.dart';
import 'package:flutter_test/flutter_test.dart';

import '../session_bar/fake_backend.dart' show FakeBackend, FakePopups;
import 'support.dart';

const String _goldenDir = 'test/goldens/session_layers';
String _golden(String name) => '../../goldens/session_layers/$name.png';
bool _skip(String name) => !autoUpdateGoldenFiles && !File('$_goldenDir/$name.png').existsSync();

/// The connection window behind the layers (G10): the real session bar
/// (`SenseSessionFrame` with the test backend), the glow "remote screen" and an
/// open Bilgisayar durumu popup drawn with the real popup frame and status box.
class _FakeWindow extends StatelessWidget {
  const _FakeWindow({this.link, this.popupOpen = true});

  /// What the bar's logo / status area shows (null = the healthy default).
  final bar.SenseLinkSample? link;

  /// Bilgisayar durumu open behind the layer (closed when the logo area opens a card).
  final bool popupOpen;

  @override
  Widget build(BuildContext context) {
    final popups = FakePopups()
      ..statusLevel = SenseLevel.ok
      ..infoLevel = null;
    if (popupOpen) popups.open.add(bar.SenseBarPopup.status);
    return SenseSessionFrame(
      backend: link == null ? FakeBackend() : FakeBackend(link: link!),
      popups: popups,
      child: Stack(children: [
        const Positioned.fill(child: SenseGlowScene(style: SenseGlowStyle.scene)),
        if (popupOpen)
        Positioned(
          top: 10,
          right: 10,
          width: SenseSizes.popupWidthMedium,
          child: SensePopupShell(
            title: 'Bilgisayar durumu',
            subtitle: 'Canlı · 8 sn önce',
            animateIn: false,
            onClose: () {},
            onMinimizedChanged: (_) {},
            body: const SenseStatusBox(level: SenseLevel.ok, title: SenseStatusStrings.allOk),
          ),
        ),
      ]),
    );
  }
}

Future<void> _pump(WidgetTester tester, Widget layer,
    {bar.SenseLinkSample? link, bool popupOpen = true, Size size = const Size(1280, 720)}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: senseTheme(),
    darkTheme: senseTheme(),
    themeMode: kSenseThemeMode,
    builder: (context, w) => MediaQuery(
      data: MediaQuery.of(context).copyWith(disableAnimations: true),
      child: w!,
    ),
    home: Scaffold(
      body: RepaintBoundary(
        key: const Key('golden'),
        child: Stack(children: [
          Positioned.fill(child: _FakeWindow(link: link, popupOpen: popupOpen)),
          Positioned.fill(child: layer),
        ]),
      ),
    ),
  ));
  await tester.pump();
}

const _weak = SenseLinkView(
  phase: SenseLinkPhase.weak,
  sample: SenseLinkSample(rttMs: 272, lossPct: 5.1, fps: 8),
);

const _lost = SenseLinkView(
  phase: SenseLinkPhase.lost,
  sample: SenseLinkSample(fps: 0),
  stall: Duration(seconds: 9),
  retries: 3,
);

const _summary = SenseSessionSummary(
  reason: SenseEndReason.hostEnded,
  duration: Duration(minutes: 42),
  messages: 3,
  files: 1,
  idleLimit: Duration(minutes: 30),
);

Color? _valueColor(WidgetTester tester, String text) =>
    tester.widget<Text>(find.text(text)).style?.color;

void main() {
  group('O13 weak (c11)', () {
    testWidgets('texts, tiles coloured by limit, estimated loss, limits line', (tester) async {
      await _pump(tester, SenseLinkLayer(view: _weak, onEnd: () {}));
      expect(find.text('Bağlantı zayıf'), findsOneWidget);
      expect(find.text('Bağlantı bir süredir zayıf; tepkiler gecikiyor.'), findsOneWidget);
      expect(find.text('272 ms'), findsOneWidget);
      expect(find.text('%5,1'), findsOneWidget);
      expect(find.text('8 fps'), findsOneWidget);
      expect(find.text('tahmini kayıp'), findsOneWidget, reason: '#69: loss is not measured');
      expect(_valueColor(tester, '272 ms'), SenseColors.warn);
      expect(_valueColor(tester, '%5,1'), SenseColors.dangerText);
      expect(_valueColor(tester, '8 fps'), SenseColors.warn);
      expect(
          find.text(
              'Çalışılabilir bağlantı: gecikme 150 ms altı · kayıp %2 altı · 15 fps üstü'),
          findsOneWidget);
      expect(find.text('Daha iyi yol aranıyor (doğrudan / aktarma)…'), findsOneWidget);
    });

    testWidgets('4 px blur, 62 % brightness', (tester) async {
      await _pump(tester, SenseLinkLayer(view: _weak, onEnd: () {}));
      final veil = tester.widget<SenseLayerVeil>(find.byType(SenseLayerVeil));
      expect(veil.blur, 4);
      expect(veil.brightness, 0.62);
    });

    testWidgets('"Bağlantıyı bitir" asks in place, Vazgeç goes back, Bitir ends', (tester) async {
      var ended = 0;
      await _pump(tester, SenseLinkLayer(view: _weak, onEnd: () => ended++));
      await tester.tap(find.byKey(const Key('sense-layer-end')));
      await tester.pump();
      expect(find.text('Bağlantı bitirilsin mi?'), findsOneWidget);
      expect(ended, 0);
      await tester.tap(find.byKey(const Key('sense-confirm-cancel')));
      await tester.pump();
      expect(find.byKey(const Key('sense-layer-end')), findsOneWidget);
      await tester.tap(find.byKey(const Key('sense-layer-end')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('sense-confirm-ok')));
      await tester.pump();
      expect(ended, 1);
    });

    testWidgets('unknown loss says okunamadı, not a number', (tester) async {
      await _pump(
          tester,
          SenseLinkLayer(
              view: const SenseLinkView(
                  phase: SenseLinkPhase.weak, sample: SenseLinkSample(rttMs: 200, fps: 30)),
              onEnd: () {}));
      expect(find.text('okunamadı'), findsOneWidget);
    });

    testWidgets('recovering line', (tester) async {
      await _pump(
          tester,
          SenseLinkLayer(
              view: const SenseLinkView(
                  phase: SenseLinkPhase.weak,
                  sample: SenseLinkSample(rttMs: 20, lossPct: 0, fps: 60),
                  recoveringIn: 2),
              onEnd: () {}));
      expect(find.text('Bağlantı toparlandı · 2 sn iyi kalırsa kapanır'), findsOneWidget);
    });

    testWidgets('x on the weak and the lost card calls onMinimize (#180)', (tester) async {
      var n = 0;
      await _pump(tester, SenseLinkLayer(view: _weak, onEnd: () {}, onMinimize: () => n++));
      await tester.tap(find.byKey(const Key('sense-layer-minimize')));
      expect(n, 1);
      await _pump(tester, SenseLinkLayer(view: _lost, onEnd: () {}, onMinimize: () => n++));
      await tester.tap(find.byKey(const Key('sense-layer-minimize')));
      expect(n, 2);
    });

    testWidgets('golden c11', (tester) async {
      await _pump(tester, SenseLinkLayer(view: _weak, onEnd: () {}, onMinimize: () {}));
      await expectLater(find.byKey(const Key('golden')), matchesGoldenFile(_golden('o13_weak_c11')));
    }, skip: _skip('o13_weak_c11'), tags: ['golden']);

    testWidgets('golden: card shrunk into the logo area (warning colour kept)', (tester) async {
      await _pump(
        tester,
        const SizedBox.shrink(),
        link: bar.SenseLinkSample(
            path: bar.SenseLinkPath.direct, fps: 3, rttMs: 20, wavy: true, onRestoreLayer: () {}),
      );
      expect(find.textContaining('Dalgalı'), findsOneWidget);
      await expectLater(
          find.byKey(const Key('golden')), matchesGoldenFile(_golden('o13_weak_minimized')));
    }, skip: _skip('o13_weak_minimized'), tags: ['golden']);
  });
  // Sürüm 10 (#110); Sürüm 14 (#186, OT-W): the connection card opened from the logo area —
  // in the middle, over the weak layer's blur (prototype `.p14lov`), as the O13 cards.
  group('O13 good-link card (#110, #186)', () {
    const good = SenseLinkView(
      phase: SenseLinkPhase.normal,
      sample: SenseLinkSample(rttMs: 18, lossPct: 0.2, fps: 60),
    );

    String rowValue(WidgetTester tester, Key key) {
      final texts = tester.widgetList<Text>(find.descendant(of: find.byKey(key), matching: find.byType(Text)));
      return texts.last.data!;
    }

    testWidgets('lines: logo, title, path, three value boxes, Yol, Sunucu, limits, hint', (tester) async {
      await _pump(tester, SenseLinkInfoLayer(view: good, direct: true, onClose: () {}), popupOpen: false);
      final card = find.byKey(const Key('sense-layer-info'));
      expect(find.text('Bağlantı iyi'), findsOneWidget);
      expect(find.text('Doğrudan bağlantı (aktarma yok)'), findsOneWidget);
      expect(find.descendant(of: card, matching: find.byType(SenseMark)), findsOneWidget);
      expect(find.descendant(of: card, matching: find.byType(SenseStatTile)), findsNWidgets(3));
      expect(find.text('18 ms'), findsOneWidget);
      expect(find.text('%0,2'), findsOneWidget);
      expect(find.text('Yol'), findsOneWidget);
      expect(find.text('Doğrudan'), findsOneWidget);
      expect(find.text('Sunucu'), findsOneWidget);
      expect(find.textContaining('Çalışılabilir bağlantı'), findsOneWidget);
      expect(find.text('Kapatılan uyarılar logodaki noktaya basınca geri gelir.'), findsOneWidget);
      expect(find.byKey(const Key('sense-layer-end')), findsNothing, reason: 'a good link has no Bitir');
    });

    testWidgets('in the middle of the window, over a 4 px blur at 62 % brightness', (tester) async {
      await _pump(tester, SenseLinkInfoLayer(view: good, direct: true, onClose: () {}), popupOpen: false);
      final veil = tester.widget<SenseLayerVeil>(find.byKey(const Key('sense-layer-info-veil')));
      expect(veil.blur, SenseLayerLook.weakBlur);
      expect(veil.brightness, SenseLayerLook.weakBrightness);
      final r = tester.getRect(find.byKey(const Key('sense-layer-info')));
      final area = tester.getRect(find.byKey(const Key('sense-layer-info-barrier')));
      expect(r.center.dx, closeTo(area.center.dx, 1));
      expect(r.center.dy, closeTo(area.center.dy, 1));
    });

    testWidgets('Sunucu row (#144): only the place (the delay has its box); empty name gives a dash', (tester) async {
      const k = Key('sense-layer-info-server');
      await _pump(
          tester, SenseLinkInfoLayer(view: good, direct: true, serverName: 'Türkiye (İstanbul)', onClose: () {}),
          popupOpen: false);
      expect(rowValue(tester, k), 'Türkiye (İstanbul)');
      await _pump(tester, SenseLinkInfoLayer(view: good, direct: false, serverName: 'Almanya', onClose: () {}),
          popupOpen: false);
      expect(rowValue(tester, k), 'Almanya');
      expect(find.text('Aktarma'), findsOneWidget);
      await _pump(tester, SenseLinkInfoLayer(view: good, direct: true, serverName: '', onClose: () {}),
          popupOpen: false);
      expect(rowValue(tester, k), '—');
      await _pump(tester, SenseLinkInfoLayer(view: good, direct: true, onClose: () {}), popupOpen: false);
      expect(rowValue(tester, k), '—');
    });

    testWidgets('frame line (#152/#154) is kept', (tester) async {
      await _pump(
          tester,
          SenseLinkInfoLayer(
              view: good,
              direct: true,
              frame: const SenseFrameInfo(drawnFps: 60, remoteHz: 60),
              onClose: () {}),
          popupOpen: false);
      // Sürüm 14 (#186): a row like Yol and Sunucu.
      expect(rowValue(tester, const Key('sense-layer-info-frames')), '60 fps · karşı ekran 60 Hz');
      expect(find.text('Kare hızı'), findsOneWidget);
    });

    testWidgets('relay, unknown type, not measured and "Dalgalı" wording', (tester) async {
      await _pump(tester, SenseLinkInfoLayer(view: good, direct: false, onClose: () {}), popupOpen: false);
      expect(find.text('Aktarma sunucusu üzerinden'), findsOneWidget);
      await _pump(
          tester,
          SenseLinkInfoLayer(
              view: const SenseLinkView(phase: SenseLinkPhase.normal, sample: SenseLinkSample(rttMs: 272, fps: 8), wavy: true),
              direct: null,
              onClose: () {}),
          popupOpen: false);
      expect(find.text('Bağlantı türü ölçülüyor'), findsOneWidget);
      expect(find.text('Bağlantı dalgalı'), findsOneWidget);
      expect(_valueColor(tester, '272 ms'), SenseColors.warn);
    });

    testWidgets('a click beside the card closes it; a click on it does not', (tester) async {
      var closed = 0;
      await _pump(tester, SenseLinkInfoLayer(view: good, direct: true, onClose: () => closed++), popupOpen: false);
      await tester.tap(find.text('Bağlantı iyi'));
      expect(closed, 0);
      await tester.tapAt(const Offset(40, 680));
      expect(closed, 1);
    });

    for (final size in const [Size(1280, 720), Size(1366, 768)]) {
      final name = 'o13_good_card_${size.width.toInt()}';
      testWidgets('golden: connection card in the middle at ${size.width.toInt()}', (tester) async {
        await _pump(
            tester,
            SenseLinkInfoLayer(
                view: good,
                direct: true,
                serverName: 'Türkiye (İstanbul)',
                frame: const SenseFrameInfo(drawnFps: 60, remoteHz: 60),
                onClose: () {}),
            link: const bar.SenseLinkSample(path: bar.SenseLinkPath.direct, fps: 60, rttMs: 18),
            popupOpen: false,
            size: size);
        await expectLater(find.byKey(const Key('golden')), matchesGoldenFile(_golden(name)));
      }, skip: _skip(name), tags: ['golden']);
    }
  });
  group('O13 lost (c12)', () {
    testWidgets('texts, all red, 6 px blur, 45 % brightness', (tester) async {
      await _pump(tester, SenseLinkLayer(view: _lost, onEnd: () {}));
      expect(find.text('Bağlantı kesildi'), findsOneWidget);
      expect(find.text('Son görüntü 9 sn önce geldi. Uzak bilgisayar çalışıyor olabilir.'),
          findsOneWidget);
      expect(find.text('—'), findsOneWidget);
      expect(find.text('%100'), findsOneWidget);
      expect(find.text('0 fps'), findsOneWidget);
      expect(_valueColor(tester, '0 fps'), SenseColors.dangerText);
      expect(find.text('Yeniden bağlanılıyor · 3. deneme · 21 sn sonra oturum kapanır'),
          findsOneWidget);
      final veil = tester.widget<SenseLayerVeil>(find.byType(SenseLayerVeil));
      expect(veil.blur, 6);
      expect(veil.brightness, 0.45);
    });

    testWidgets('golden c12', (tester) async {
      await _pump(tester, SenseLinkLayer(view: _lost, onEnd: () {}));
      await expectLater(find.byKey(const Key('golden')), matchesGoldenFile(_golden('o13_lost_c12')));
    }, skip: _skip('o13_lost_c12'), tags: ['golden']);
  });

  // Sürüm 11 (#121): logged in, no picture: a Turkish card instead of a black screen.
  group('#121 waiting for the picture', () {
    testWidgets('relay: title, path, status line, end button', (tester) async {

      await _pump(tester, SenseWaitingImageLayer(direct: false, onEnd: () {}));
      expect(find.text('Görüntü bekleniyor'), findsOneWidget);
      expect(find.text('Aktarma sunucusu üzerinden; yavaş olabilir'), findsOneWidget);
      expect(find.text('Uzak bilgisayardan ilk görüntü isteniyor…'), findsOneWidget);
      expect(find.byKey(const Key('sense-waiting-end')), findsOneWidget);
    });

    testWidgets('direct and unknown path', (tester) async {
      await _pump(tester, SenseWaitingImageLayer(direct: true, onEnd: () {}));
      expect(find.text('Doğrudan bağlantı'), findsOneWidget);
      await _pump(tester, SenseWaitingImageLayer(direct: null, onEnd: () {}));
      expect(find.text('Bağlantı türü ölçülüyor'), findsOneWidget);
    });

    testWidgets('lost card with no attempt yet says so without a count', (tester) async {
      await _pump(
          tester,
          SenseLinkLayer(
              view: const SenseLinkView(
                  phase: SenseLinkPhase.lost,
                  sample: SenseLinkSample(fps: 0),
                  stall: Duration(seconds: 2),
                  lostFor: Duration(seconds: 1)),
              onEnd: () {}));
      expect(find.text('Yeniden bağlanılıyor · 29 sn sonra oturum kapanır'), findsOneWidget);
    });
  });

  group('O14 ended (n07)', () {
    Widget card({SenseReconnectState r = SenseReconnectState.idle, VoidCallback? close,
            VoidCallback? again, SenseSessionSummary s = _summary,
            SenseNoteStatus note = SenseNoteStatus.none, bool noteOpen = false,
            VoidCallback? addNote, ValueChanged<String>? saveNote}) =>
        SenseEndedLayer(
          summary: s,
          backHomeIn: 5,
          reconnect: r,
          onClose: close ?? () {},
          onReconnect: again ?? () {},
          note: note,
          noteOpen: noteOpen,
          onAddNote: addNote ?? () {},
          onSaveNote: saveNote ?? (_) {},
        );

    testWidgets('reason, duration, chat summary, countdown', (tester) async {
      await _pump(tester, card());
      expect(find.text('Bağlantı sona erdi'), findsOneWidget);
      expect(find.text('Sahadaki kişi bağlantıyı bitirdi'), findsOneWidget);
      expect(find.text('42 dk'), findsOneWidget);
      expect(find.text('süre'), findsOneWidget);
      expect(find.text('3 mesaj · 1 dosya'), findsOneWidget);
      expect(find.text('sohbet silindi'), findsOneWidget);
      expect(find.text('5 sn sonra ana ekrana dönülüyor'), findsOneWidget);
    });

    testWidgets('each of the three reasons', (tester) async {
      for (final r in SenseEndReason.values) {
        final s = SenseSessionSummary(
            reason: r, duration: Duration.zero, messages: 0, files: 0, idleLimit: const Duration(minutes: 30));
        await _pump(tester, card(s: s));
        expect(find.text(s.reasonText), findsOneWidget);
      }
    });

    testWidgets('Kapat and Yeniden bağlan', (tester) async {
      var closed = 0, again = 0;
      await _pump(tester, card(close: () => closed++, again: () => again++));
      await tester.tap(find.byKey(const Key('sense-ended-close')));
      await tester.tap(find.byKey(const Key('sense-ended-reconnect')));
      expect(closed, 1);
      expect(again, 1);
    });

    testWidgets('connecting: Bağlanıyor…, Yeniden bağlan faded', (tester) async {
      var again = 0;
      await _pump(tester, card(r: SenseReconnectState.connecting, again: () => again++));
      expect(find.text('Bağlanıyor…'), findsOneWidget);
      await tester.tap(find.byKey(const Key('sense-ended-reconnect')));
      expect(again, 0);
    });

    testWidgets('busy computer: Meşgul', (tester) async {
      await _pump(tester, card(r: SenseReconnectState.busy));
      expect(find.text('Meşgul · 5 sn sonra ana ekrana dönülüyor'), findsOneWidget);
    });

    testWidgets('golden n07', (tester) async {
      await _pump(tester, card(), popupOpen: false); // FO-B11: O14 closes every popup
      await expectLater(find.byKey(const Key('golden')), matchesGoldenFile(_golden('o14_ended_n07')));
    }, skip: _skip('o14_ended_n07'), tags: ['golden']);

    // Sürüm 12 (FO-A4, FO-A11): the note row of the ended card (prototype `endSim`).
    const self = SenseSessionSummary(
      reason: SenseEndReason.self,
      duration: Duration(minutes: 42),
      messages: 3,
      files: 1,
      idleLimit: Duration(minutes: 30),
    );

    testWidgets('"Not ekle" under the tiles, before the countdown', (tester) async {
      var add = 0;
      await _pump(tester, card(addNote: () => add++), popupOpen: false);
      final button = find.byKey(const Key('sense-ended-add-note'));
      expect(find.text('Not ekle'), findsOneWidget);
      expect(tester.getTopLeft(button).dy, greaterThan(tester.getBottomLeft(find.text('sohbet silindi')).dy));
      expect(tester.getTopLeft(button).dy, lessThan(tester.getTopLeft(find.text('5 sn sonra ana ekrana dönülüyor')).dy));
      await tester.tap(button);
      expect(add, 1);
    });

    testWidgets('field open: Kaydet / Enter send the text, the count says it waits', (tester) async {
      final saved = <String>[];
      await _pump(tester, card(noteOpen: true, saveNote: saved.add), popupOpen: false);
      expect(find.text('Not yazılırken ana ekrana dönülmez'), findsOneWidget);
      expect(find.text('5 sn sonra ana ekrana dönülüyor'), findsNothing);
      expect(find.text('Bu oturumda ne yaptın?'), findsOneWidget);
      await tester.enterText(find.byKey(const Key('sense-ended-note-field')), 'Sürücü güncellendi');
      await tester.tap(find.byKey(const Key('sense-ended-note-save')));
      expect(saved, ['Sürücü güncellendi']);
      await tester.testTextInput.receiveAction(TextInputAction.done);
      expect(saved, hasLength(2));
    });

    testWidgets('a saved note says so; after "Notsuz bitir" and for a busy computer no row', (tester) async {
      await _pump(tester, card(note: SenseNoteStatus.saved), popupOpen: false);
      expect(find.text('Oturum notu kaydedildi · denetim kaydına yazıldı'), findsOneWidget);
      expect(find.text('Not ekle'), findsNothing);
      await _pump(tester, card(s: self, note: SenseNoteStatus.skipped), popupOpen: false);
      expect(find.text('Not ekle'), findsNothing);
      const busy = SenseSessionSummary(
          reason: SenseEndReason.busy, duration: Duration.zero, messages: 0, files: 0, idleLimit: Duration(minutes: 30));
      await _pump(tester, card(s: busy), popupOpen: false);
      expect(find.text('Not ekle'), findsNothing);
      await _pump(tester, SenseEndedLayer(summary: _summary, backHomeIn: 5, reconnect: SenseReconnectState.idle,
          onClose: () {}, onReconnect: () {}), popupOpen: false);
      expect(find.text('Not ekle'), findsNothing, reason: 'no sender: nothing to offer');
    });

    testWidgets('"Bağlantıyı sen bitirdin": the same card with that reason', (tester) async {
      await _pump(tester, card(s: self), popupOpen: false);
      expect(find.text('Bağlantı sona erdi'), findsOneWidget);
      expect(find.text('Bağlantıyı sen bitirdin'), findsOneWidget);
      expect(find.text('42 dk'), findsOneWidget);
      expect(find.text('3 mesaj · 1 dosya'), findsOneWidget);
    });

    testWidgets('golden: "Bağlantıyı sen bitirdin" with the saved note', (tester) async {
      await _pump(tester, card(s: self, note: SenseNoteStatus.saved), popupOpen: false);
      await expectLater(find.byKey(const Key('golden')), matchesGoldenFile(_golden('o14_ended_self')));
    }, skip: _skip('o14_ended_self'), tags: ['golden']);

    testWidgets('golden: note field open on the ended card', (tester) async {
      await _pump(tester, card(noteOpen: true), popupOpen: false);
      await expectLater(find.byKey(const Key('golden')), matchesGoldenFile(_golden('o14_ended_note')));
    }, skip: _skip('o14_ended_note'), tags: ['golden']);
  });

  group('O15 idle strip (n08)', () {
    testWidgets('34 px, left aligned, countdown, Devam et', (tester) async {
      var go = 0;
      await _pump(
          tester,
          Stack(children: [
            Positioned(
              top: SenseSizes.sessionToolbarHeight,
              left: 0,
              right: 0,
              child: SenseIdleStrip(secondsLeft: 55, onContinue: () => go++),
            ),
          ]));
      final box = tester.getRect(find.byKey(const Key('sense-idle-strip')));
      expect(box.height, SenseLayerLook.idleHeight);
      expect(box.top, SenseSizes.sessionToolbarHeight);
      expect(box.width, 1280);
      expect(find.textContaining('Bağlantı hareketsiz · 55 sn içinde kesilecek', findRichText: true),
          findsOneWidget);
      final text = tester.getRect(find.textContaining('Bağlantı hareketsiz', findRichText: true));
      expect(text.left, lessThan(1280 / 3), reason: 'left, not under the island');
      await tester.tap(find.byKey(const Key('sense-idle-continue')));
      expect(go, 1);
    });

    testWidgets('golden n08', (tester) async {
      await _pump(
          tester,
          Stack(children: [
            Positioned(
              top: SenseSizes.sessionToolbarHeight,
              left: 0,
              right: 0,
              child: SenseIdleStrip(secondsLeft: 55, onContinue: () {}),
            ),
          ]));
      await expectLater(find.byKey(const Key('golden')), matchesGoldenFile(_golden('o15_idle_n08')));
    }, skip: _skip('o15_idle_n08'), tags: ['golden']);
  });

  group('all layers together (controller)', () {
    late FakeClock clock;
    late FakeHost host;
    late SenseLayerController c;

    setUp(() {
      clock = FakeClock();
      host = FakeHost(clock)..healthy();
      c = SenseLayerController(
        host: host,
        idleLimit: const Duration(minutes: 30),
        clock: () => clock.mono,
        wall: () => clock.wall,
        autoStart: false,
      );
    });

    tearDown(() => c.dispose());

    Future<void> seconds(WidgetTester tester, int n, [void Function()? each]) async {
      for (var i = 0; i < n; i++) {
        clock.advance(const Duration(seconds: 1));
        each?.call();
        c.tick();
      }
      await tester.pump();
    }

    testWidgets('nothing up: no layer, clicks pass through', (tester) async {
      var taps = 0;
      await _pump(
          tester,
          Stack(children: [
            Positioned.fill(child: GestureDetector(onTap: () => taps++)),
            Positioned.fill(child: SenseSessionLayers(id: 'p1', controller: c, listenToInput: false)),
          ]));
      expect(find.byType(SenseLayerVeil), findsNothing);
      await tester.tapAt(const Offset(400, 400));
      expect(taps, 1);
    });

    testWidgets('weak layer comes and goes with the "Bağlantı düzeldi" toast', (tester) async {
      await _pump(tester, SenseSessionLayers(id: 'p1', controller: c, listenToInput: false));
      await seconds(tester, 16, host.weakFps);
      expect(find.text(SenseLayerStrings.weakTitle), findsOneWidget);
      await seconds(tester, 4, host.healthy);
      expect(find.text(SenseLayerStrings.weakTitle), findsNothing);
      expect(find.text('Bağlantı düzeldi'), findsOneWidget);
      await tester.pump(const Duration(seconds: 2));
    });

    testWidgets('x shrinks the weak card; the logo area opens it again', (tester) async {
      await _pump(tester, SenseSessionLayers(id: 'p1', controller: c, listenToInput: false));
      await seconds(tester, 16, host.weakFps);
      expect(find.byKey(const Key('sense-layer-minimize')), findsOneWidget);
      await tester.tap(find.byKey(const Key('sense-layer-minimize')));
      await tester.pump();
      expect(c.minimized, isTrue);
      expect(find.text(SenseLayerStrings.weakTitle), findsNothing);
      expect(find.byKey(const Key('sense-layer-minimize')), findsNothing);
      await seconds(tester, 40, host.weakFps);
      expect(find.text(SenseLayerStrings.weakTitle), findsNothing, reason: 'does not reopen itself');
      c.restoreCard(); // what the bar's logo area calls
      await tester.pump();
      expect(find.text(SenseLayerStrings.weakTitle), findsOneWidget);
    });

    testWidgets('#110: logo area on a good link opens the info card; a click beside closes it', (tester) async {
      await _pump(tester, SenseSessionLayers(id: 'p1', controller: c, listenToInput: false), popupOpen: false);
      await seconds(tester, 3, host.healthy);
      expect(find.byType(SenseLayerVeil), findsNothing);
      c.openCard(); // what the bar's logo area calls
      await tester.pump();
      expect(find.text(SenseLayerStrings.goodTitle), findsOneWidget);
      // Sürüm 14 (#186): the values are tiles of the card in the middle.
      expect(find.text('20 ms'), findsOneWidget);
      await tester.tapAt(const Offset(640, 700));
      await tester.pump();
      expect(c.infoOpen, isFalse);
      expect(find.byType(SenseLayerVeil), findsNothing);
    });

    // Sürüm 12 (#150): on the device the logo showed the forbidden cursor. remote_page.dart
    // rebuilds its body in another wrapper when the first picture comes, so the layer is
    // mounted anew with the same controller; the old dispose used to drop the registration
    // and the bar never found the card again.
    testWidgets('#150: after the layer is remounted the logo still opens the card (good link)', (tester) async {
      void link() => host.raw = SenseLinkRaw(
            delay: '3',
            fps: '60',
            lossEst: 0,
            lastFrameMs: 10,
            lastFrameAt: clock.wall,
            probeAt: clock.wall,
            serverName: 'Almanya',
          );
      link();
      final backend = FakeBackend(
        link: bar.SenseLinkSample(
          path: bar.SenseLinkPath.direct,
          fps: 0,
          rttMs: 3,
          lastFrameMs: 9000,
          wavy: false,
          recentFps: 120,
          remoteHz: 144,
          onRestoreLayer: () => SenseLayerController.find('p1')?.openCard(),
        ),
      )..ready = false; // values still being measured: the card opens anyway
      Widget window({required bool wrapped}) {
        final layer = SenseSessionLayers(id: 'p1', controller: c, listenToInput: false);
        return MaterialApp(
          theme: senseTheme(),
          home: Scaffold(
            body: Stack(children: [
              Positioned.fill(
                child: SenseSessionFrame(backend: backend, popups: FakePopups(), child: const SizedBox.expand()),
              ),
              Positioned.fill(child: wrapped ? Padding(padding: EdgeInsets.zero, child: layer) : layer),
            ]),
          ),
        );
      }

      tester.view.physicalSize = const Size(1600, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(window(wrapped: false));
      await seconds(tester, 3, link);
      SenseFrameCap.of('p1').value = const SenseFrameInfo(drawnFps: 58, recentFps: 120, reachableFps: 120, remoteHz: 144);
      // The first picture arrives: remote_page puts its body in BlockableOverlay.
      await tester.pumpWidget(window(wrapped: true));
      expect(SenseLayerController.find('p1'), same(c), reason: 'the remount keeps the registration');

      final area = find.byKey(const ValueKey('sense-bar-link'));
      final detector = tester.widget<FocusableActionDetector>(
          find.descendant(of: area, matching: find.byType(FocusableActionDetector)));
      expect(detector.enabled, isTrue);
      expect(detector.mouseCursor, SystemMouseCursors.click, reason: 'no forbidden cursor');
      final line = tester.widget<Text>(find.byKey(const ValueKey('sense-bar-link-text')));
      expect(line.data, '120 fps · 3 ms');

      await tester.tap(area);
      await tester.pump();
      expect(c.infoOpen, isTrue);
      expect(find.text(SenseLayerStrings.goodTitle), findsOneWidget);
      expect(find.byKey(const Key('sense-layer-info-server')), findsOneWidget);
      expect(find.text('58 fps · karşı ekran 144 Hz'), findsOneWidget, reason: 'moving picture: drawn rate');
      SenseFrameCap.remove('p1');

      await tester.pumpWidget(const SizedBox());
      expect(SenseLayerController.find('p1'), isNull, reason: 'gone with the last layer widget');
    });

    testWidgets('lost card keeps showing and has an x (#180)', (tester) async {
      await _pump(tester, SenseSessionLayers(id: 'p1', controller: c, listenToInput: false));
      await seconds(tester, 1, host.healthy);
      await seconds(tester, 10);
      expect(SenseSessionHub.onMessage('p1', 'restarting-show', 'Connecting...', 'Connection in progress.'), isTrue);
      await tester.pump();
      expect(find.text(SenseLayerStrings.lostTitle), findsOneWidget);
      expect(find.byKey(const Key('sense-layer-minimize')), findsOneWidget);
    });

    testWidgets('a Host message reaches the card through the hub', (tester) async {
      await _pump(tester, SenseSessionLayers(id: 'p1', controller: c, listenToInput: false));
      expect(SenseSessionHub.onMessage('p1', 'error', 'Connection Error', 'Closed manually by the peer'),
          isTrue);
      await tester.pump();
      expect(find.text('Bağlantı sona erdi'), findsOneWidget);
      expect(SenseSessionHub.onMessage('other', 'error', 'Connection Error', 'Timeout'), isFalse);
    });

    testWidgets('idle strip, Devam et resets', (tester) async {
      await _pump(tester, SenseSessionLayers(id: 'p1', controller: c, listenToInput: false));
      await seconds(tester, 29 * 60, host.healthy);
      expect(find.byKey(const Key('sense-idle-strip')), findsOneWidget);
      await tester.tap(find.byKey(const Key('sense-idle-continue')));
      await tester.pump();
      expect(find.byKey(const Key('sense-idle-strip')), findsNothing);
      expect(host.calls, contains('keepAlive'));
    });

    testWidgets('window input counts as activity', (tester) async {
      await _pump(tester, SenseSessionLayers(id: 'p1', controller: c));
      await seconds(tester, 29 * 60 + 5, host.healthy);
      expect(find.byKey(const Key('sense-idle-strip')), findsOneWidget);
      await tester.tapAt(const Offset(600, 600));
      await tester.pump();
      expect(find.byKey(const Key('sense-idle-strip')), findsNothing);
    });

    testWidgets('the top bar can read "Dalgalı"', (tester) async {
      await _pump(tester, SenseSessionLayers(id: 'p1', controller: c, listenToInput: false));
      expect(SenseLayerController.find('p1'), same(c));
      await seconds(tester, 2, host.slow);
      expect(SenseLayerController.find('p1')!.wavy.value, isTrue);
    });
  });
}
