// Sense Remote (Sürüm 13, B-3, B-4, B-5, B-7, B-8, B-9, B-10): state kept per computer id that
// must belong to one session (or one page), and the focus given back after a question or menu.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_hbb/desktop/pages/terminal_connection_manager.dart' show senseTerminalMayAddTab, senseTerminalOrphan;
import 'package:flutter_hbb/desktop/widgets/tabbar_widget.dart' show senseSamePages, senseTabPageSlot;
import 'package:flutter_hbb/sense/components/focus_return.dart';
import 'package:flutter_hbb/sense/screens/controller/computers/computers_page.dart' show senseConnectingAfter;
import 'package:flutter_hbb/sense/screens/session/bar/session_popups.dart' show senseForgetSessionState;
import 'package:flutter_hbb/sense/screens/session/data/frame_rate.dart';
import 'package:flutter_hbb/sense/screens/session/record_notice.dart';
import 'package:flutter_test/flutter_test.dart';

String _read(String path) => File(path).readAsStringSync().replaceAll('\r\n', '\n');

/// A tab page: counts its States (a new State = a new connection).
class _Page extends StatefulWidget {
  const _Page({super.key, required this.log});
  final List<String> log;

  @override
  State<_Page> createState() => _PageState();
}

class _PageState extends State<_Page> {
  @override
  void initState() {
    super.initState();
    widget.log.add('init');
  }

  @override
  void dispose() {
    widget.log.add('dispose');
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => const SizedBox.expand();
}

void main() {
  group('B-3 tab pages of a hidden window', () {
    Widget pages(List<Widget> children) => MaterialApp(home: PageView(children: children));

    testWidgets('a tab closed and opened again for the same computer gets a new page State', (tester) async {
      final log = <String>[];
      final first = _Page(key: const ValueKey('peer'), log: log);
      await tester.pumpWidget(pages([senseTabPageSlot(first)]));
      expect(log, ['init']);
      // Same page object: same child, State kept (no second init).
      await tester.pumpWidget(pages([senseTabPageSlot(first)]));
      expect(log, ['init']);
      // Closed and opened again before a frame: a new page with the same ValueKey(id).
      final second = _Page(key: const ValueKey('peer'), log: log);
      await tester.pumpWidget(pages([senseTabPageSlot(second)]));
      expect(log, ['init', 'init', 'dispose'], reason: 'new State (new connection), then the old one goes');
    });

    testWidgets('control: without the slot the old State is reused (the bug)', (tester) async {
      final log = <String>[];
      await tester.pumpWidget(pages([_Page(key: const ValueKey('peer'), log: log)]));
      await tester.pumpWidget(pages([_Page(key: const ValueKey('peer'), log: log)]));
      expect(log, ['init']);
    });

    test('the list is reused only with the very same pages', () {
      final a = senseTabPageSlot(const SizedBox(key: ValueKey('a')));
      final b = senseTabPageSlot(const SizedBox(key: ValueKey('b')));
      expect(senseSamePages([a], [a]), isTrue);
      expect(senseSamePages([a], [b]), isFalse);
      expect(senseSamePages([a], [a, b]), isFalse);
    });

    test('DesktopTab compares the pages before reusing its list', () {
      final src = _read('lib/desktop/widgets/tabbar_widget.dart');
      expect(src, contains('senseSamePages(_tabWidgets, pages)'));
      expect(src, contains('state.value.tabs.map((v) => senseTabPageSlot(v.page))'));
    });
  });

  group('B-4 terminal tabs', () {
    test('no new tab on a connection still at its card', () {
      expect(senseTerminalMayAddTab(hasConnection: false, connected: false), isTrue);
      expect(senseTerminalMayAddTab(hasConnection: true, connected: true), isTrue);
      expect(senseTerminalMayAddTab(hasConnection: true, connected: false), isFalse);
    });

    test('başarısız deneme → Kapat → yeniden aç: a connection no tab holds is not shared', () {
      expect(senseTerminalOrphan(hasConnection: true, hasTab: false), isTrue);
      expect(senseTerminalOrphan(hasConnection: true, hasTab: true), isFalse);
      expect(senseTerminalOrphan(hasConnection: false, hasTab: false), isFalse);
      final src = _read('lib/desktop/pages/terminal_tab_page.dart');
      final pending = src.substring(src.indexOf('bool _senseFocusPending(String peerId) {'));
      expect(pending.indexOf('TerminalConnectionManager.forgetOrphan(peerId)'),
          lessThan(pending.indexOf('senseTerminalMayAddTab(')));
      // The old pages release only their own (forgotten) connection.
      expect(_read('lib/desktop/pages/terminal_page.dart'),
          contains('TerminalConnectionManager.releaseConnection(widget.id, ffi: _ffi)'));
    });

    test('the window shows the waiting tab instead; the admin reopen never falls back silently', () {
      final src = _read('lib/desktop/pages/terminal_tab_page.dart');
      final handler = src.substring(src.indexOf('if (call.method == kWindowEventNewTerminal)'));
      expect(handler.indexOf('_senseFocusPending(id)'), lessThan(handler.indexOf('tabController.add(')));
      expect(src, contains('if (terminalId == null && _senseFocusPending(peerId)) return;'));
      expect(src, contains('showToast(SenseTerminalStrings.adminReopenBusy'));
      expect(src, contains('senseAdmin: !stockAdmin && !oldStays'));
    });

    test('the page cleans up first, only its own card controller', () {
      final src = _read('lib/desktop/pages/terminal_page.dart');
      final dispose = src.substring(src.indexOf('  void dispose() {'));
      expect(dispose.indexOf('SenseConnectCards.remove(widget.id, session: _ffi)'),
          lessThan(dispose.indexOf('_tabStateSubscription?.cancel()')));
    });
  });

  group('B-1 / B-11 side window pages clean up first, only their own records', () {
    for (final f in ['file_manager_page', 'port_forward_page']) {
      test(f, () {
        final src = _read('lib/desktop/pages/$f.dart');
        final dispose = src.substring(src.indexOf('  void dispose() {'));
        final close = dispose.indexOf('SenseConnectCards.remove(widget.id, session: _ffi)');
        expect(close, isNonNegative);
        expect(close, lessThan(dispose.indexOf('_ffi.close()') < 0 ? dispose.length : dispose.indexOf('_ffi.close()')));
        expect(src, contains('SenseOwnedGet.put<FFI>('));
        expect(src, contains('SenseOwnedGet.delete<FFI>('));
        expect(src, isNot(contains('Get.delete<FFI>(tag:')));
      });
    }
  });

  group('B-5 session popups belong to one session', () {
    test('a new session (FFI) of the same computer gets a new holder; late removes are by holder', () {
      final popups = _read('lib/sense/screens/session/bar/session_popups.dart');
      expect(popups, contains('static final SenseOwnerRegistry<FFI> _session'));
      expect(popups, contains('if (cur != null && (ffi.closed || _session.owns(peerId, ffi))) return cur;'));
      expect(popups, contains('if (cur == null || (holder != null && !identical(cur, holder))) return;'));
      final window = _read('lib/sense/screens/session/sense_remote_window.dart');
      expect(window, contains('if (live != null && !live.ffi.closed) return;'));
      expect(window, contains('senseForgetSessionState(id);'));
      final host = _read('lib/sense/screens/session/bar/sense_session_host.dart');
      expect(host, contains('if (old != null && !identical(old.ffi, ffi) && !ffi.closed)'));
    });
  });

  group('B-7 / B-8 recording state and frame limit do not carry over', () {
    test('forget clears the values, the notifiers stay for their listeners', () {
      final rec = SenseRecordNotice.statusOf('r1');
      rec.value = const SenseRecordStatus('failed', reason: 'disk');
      final cap = SenseFrameCap.of('r1');
      cap.value = const SenseFrameInfo(drawnFps: 30, reachableFps: 60, remoteHz: 60);
      var heard = 0;
      rec.addListener(() => heard++);
      senseForgetSessionState('r1');
      expect(SenseRecordNotice.statusOf('r1'), same(rec));
      expect(rec.value, isNull);
      expect(heard, 1, reason: 'the bar hears the change');
      expect(SenseFrameCap.of('r1'), same(cap));
      expect(cap.value.reachableFps, isNull);
      expect(cap.value.drawnFps, isNull);
    });

    test('forget of an unknown computer does nothing', () {
      senseForgetSessionState('never-seen');
      expect(SenseRecordNotice.statusOf('never-seen').value, isNull);
    });
  });

  group('B-10 "Bağlanıyor" of the computers list', () {
    test('only the computer\'s own answer ends it', () {
      expect(senseConnectingAfter('A', 'A'), isNull);
      expect(senseConnectingAfter('B', 'A'), 'B', reason: 'A answered late; B still connecting');
      expect(senseConnectingAfter(null, 'A'), isNull);
    });
  });

  group('B-9 focus comes back', () {
    testWidgets('after the in-place question closes, the terminal has the keys again', (tester) async {
      final terminal = FocusNode(debugLabel: 'terminal');
      final layer = FocusNode(debugLabel: 'layer');
      addTearDown(terminal.dispose);
      addTearDown(layer.dispose);
      var asking = false;
      late StateSetter set;
      await tester.pumpWidget(MaterialApp(
        home: StatefulBuilder(builder: (context, setState) {
          set = setState;
          return Column(children: [
            Focus(focusNode: terminal, child: const SizedBox(width: 10, height: 10)),
            // The layer that takes the focus (Vazgeç of the question, the menu, the note field).
            if (asking)
              SenseFocusReturn(child: Focus(focusNode: layer, child: const SizedBox(width: 10, height: 10))),
          ]);
        }),
      ));
      // The terminal had the focus first; the layer opened over it and took the focus.
      terminal.requestFocus();
      await tester.pump();
      set(() => asking = true);
      await tester.pump();
      layer.requestFocus();
      await tester.pump();
      expect(terminal.hasPrimaryFocus, isFalse, reason: 'the layer took the focus');
      set(() => asking = false);
      await tester.pump();
      await tester.pump();
      expect(terminal.hasPrimaryFocus, isTrue);
    });

    testWidgets('a node the person focused meanwhile keeps it', (tester) async {
      final terminal = FocusNode(debugLabel: 'terminal');
      final other = FocusNode(debugLabel: 'other');
      final layer = FocusNode(debugLabel: 'layer');
      addTearDown(layer.dispose);
      addTearDown(terminal.dispose);
      addTearDown(other.dispose);
      var open = false;
      late StateSetter set;
      await tester.pumpWidget(MaterialApp(
        home: StatefulBuilder(builder: (context, setState) {
          set = setState;
          return Column(children: [
            Focus(focusNode: terminal, child: const SizedBox(width: 10, height: 10)),
            Focus(focusNode: other, child: const SizedBox(width: 10, height: 10)),
            if (open) SenseFocusReturn(child: Focus(focusNode: layer, child: const SizedBox(width: 10, height: 10))),
          ]);
        }),
      ));
      terminal.requestFocus();
      await tester.pump();
      set(() => open = true);
      await tester.pump();
      layer.requestFocus();
      await tester.pump();
      other.requestFocus();
      await tester.pump();
      set(() => open = false);
      await tester.pump();
      await tester.pump();
      expect(other.hasPrimaryFocus, isTrue);
    });

    test('the question, the side window menu and the note popup give the focus back', () {
      expect(_read('lib/sense/components/inline_confirm.dart'), contains('return SenseFocusReturn('));
      expect(_read('lib/sense/screens/shared/aux_window/aux_menu.dart'), contains('return SenseFocusReturn('));
      expect(_read('lib/sense/screens/session/popups/note/note_popup.dart'), contains('return SenseFocusReturn('));
    });
  });
}
