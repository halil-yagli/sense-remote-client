// Sürüm 21: admin rights belong to one connection. After a reconnect the terminal must not keep
// saying "Yönetici", must say that the rights are gone, and must not ask for them by itself.
import 'package:flutter/widgets.dart';
import 'package:flutter_hbb/common.dart' show OverlayDialogManager;
import 'package:flutter_hbb/generated_bridge.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/models/terminal_model.dart';
import 'package:flutter_hbb/sense/screens/terminal/terminal_admin.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:uuid/uuid.dart';

class _Dialogs extends Fake implements OverlayDialogManager {
  @override
  void dismissAll() {}
}

class _FakeFFI extends Fake implements FFI {
  _FakeFFI(this.id);
  @override
  String id;
  @override
  final UuidValue sessionId = Uuid().v4obj();
  @override
  final OverlayDialogManager dialogManager = _Dialogs();
  @override
  final Map<int, TerminalModel> terminalModels = {};
}

class _Bind extends Fake implements RustdeskImpl {
  int opens = 0;
  final options = <String, String>{};

  @override
  Future<void> sessionOpenTerminal(
      {required UuidValue sessionId,
      required int terminalId,
      required int rows,
      required int cols,
      dynamic hint}) async {
    opens++;
  }

  @override
  Future<void> sessionPeerOption(
      {required UuidValue sessionId, required String name, required String value, dynamic hint}) async {
    options[name] = value;
  }
}

void main() {
  late _Bind bridge;
  setUp(() => platformFFI.setBindingForTesting(bridge = _Bind()));

  TerminalModel add(_FakeFFI ffi, int id) => ffi.terminalModels[id] = TerminalModel(ffi, id);
  void opened(TerminalModel m) => m.handleTerminalResponse(
      {'type': 'opened', 'terminal_id': m.terminalId, 'success': true, 'message': '', 'service_id': 'svc'});
  String textOf(TerminalModel m) => m.terminal.buffer.getText();

  testWidgets('reconnect: badge off, every terminal says so, the ticket is not asked again', (tester) async {
    await tester.pumpWidget(const SizedBox());
    final ffi = _FakeFFI('s21-admin');
    final a = add(ffi, 1), b = add(ffi, 2);
    var asked = 0;
    a.senseBeforeOpen = () async {
      asked++;
      SenseTermAdminEvents.setGranted(ffi.id, true); // the controller does this on the Host's yes
      return true;
    };
    a.onReady();
    await tester.pump();
    opened(a);
    opened(b);
    await tester.pump();
    expect(SenseTermAdminEvents.isGranted(ffi.id), isTrue);
    expect(textOf(a), isNot(contains(TerminalModel.senseAdminLostText)));
    expect(bridge.options, {'terminal-service-id': ''},
        reason: 'the next connection must not name the admin service');

    // The transport came back: RustDesk calls onReady of every terminal again.
    final before = bridge.opens;
    a.onReady();
    b.onReady();
    await tester.pump();
    expect(SenseTermAdminEvents.isGranted(ffi.id), isFalse);
    for (final m in [a, b]) {
      expect(TerminalModel.senseAdminLostText.allMatches(textOf(m)), hasLength(1));
    }
    expect(asked, 1);
    expect(bridge.opens, before + 2);
    a.dispose();
    b.dispose();
  });

  testWidgets('a normal terminal: nothing is written and its service id is kept', (tester) async {
    await tester.pumpWidget(const SizedBox());
    final ffi = _FakeFFI('s21-normal');
    final m = add(ffi, 1);
    m.onReady();
    opened(m);
    await tester.pump();
    m.onReady();
    await tester.pump();
    expect(textOf(m), isNot(contains(TerminalModel.senseAdminLostText)));
    expect(bridge.options, isEmpty);
    m.dispose();
  });
}
