// Sense Remote (Sürüm 14, #190; GUV-Ç `unconfigured_state`): an installed computer whose
// connections wait — "Panel onayı bekleniyor" (no envelope yet), signed out, grants expired —
// shows the reason above the page in the status box (same card family as the "kurulmamış"
// screen, other text). Bug it catches: a new Host without the panel's envelope refused every
// connection with nothing on its screen saying why.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_hbb/sense/screens/unconfigured/sense_role_wait.dart';

bool _missing(String name) =>
    !autoUpdateGoldenFiles && !File('test/goldens/unconfigured/$name.png').existsSync();

Widget _app(Widget child) => MaterialApp(
    debugShowCheckedModeBanner: false,
    home: Material(color: Colors.black, child: Align(alignment: Alignment.topLeft, child: child)));

void main() {
  test('reading the GUV-Ç state', () {
    String? f(String json) => senseRoleWaitFromJson(json);
    expect(f('{"unconfigured":false,"reason":"no_envelope","role":"host"}'), 'no_envelope');
    expect(f('{"unconfigured":false,"reason":"grants_expired","role":"both"}'), 'grants_expired');
    expect(f('{"unconfigured":false,"reason":"signed_out","role":"controller"}'), 'signed_out');
    expect(f('{"unconfigured":false,"reason":"","role":"host"}'), isNull);
    // Locked computers are the "kurulmamış" screen's, not a wait.
    expect(f('{"unconfigured":true,"reason":"no_role","role":""}'), isNull);
    expect(f('{"unconfigured":false,"reason":"not_controller","role":"host"}'), isNull);
    expect(f('{"error":"not_ready"}'), isNull);
    expect(f('nope'), isNull);
  });

  test('every waiting code of GUV-Ç has its own text; unknown ones show the code', () {
    final general = senseRoleWaitText('something_new');
    expect(general.$2, contains('something_new'));
    for (final code in [
      'no_envelope',
      'envelope_unreadable',
      'signed_out',
      'grants_expired',
      'grants_invalid',
      'no_permission',
    ]) {
      expect(senseRoleWaitText(code).$1, isNot(general.$1), reason: code);
    }
    expect(senseRoleWaitText('no_envelope').$1, 'Panel onayı bekleniyor');
  });

  testWidgets('watch: shows the box, hides a reason, goes when nothing waits', (tester) async {
    var state = '{"unconfigured":false,"reason":"no_envelope","role":"host"}';
    final saved = senseRoleWaitReader;
    senseRoleWaitReader = () async => state;
    addTearDown(() => senseRoleWaitReader = saved);

    await tester.pumpWidget(_app(SenseRoleWaitWatch(builder: (_, box) => box ?? const Text('none'))));
    await tester.pump();
    expect(find.text('Panel onayı bekleniyor'), findsOneWidget);

    state = '{"unconfigured":false,"reason":"","role":"host"}';
    await tester.pump(kSenseRoleWaitInterval);
    await tester.pump();
    expect(find.text('none'), findsOneWidget);

    state = '{"unconfigured":false,"reason":"signed_out","role":"controller"}';
    await tester.pumpWidget(_app(SenseRoleWaitWatch(
        key: const Key('w2'), hide: const {'signed_out'}, builder: (_, box) => box ?? const Text('none'))));
    await tester.pump();
    expect(find.text('none'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  test('strip and box together', () {
    expect(senseStripWithWait(null, null), isNull);
    const a = Text('a'), b = Text('b');
    expect(senseStripWithWait(a, null), same(a));
    expect(senseStripWithWait(null, b), same(b));
    expect(senseStripWithWait(a, b), isA<Column>());
  });

  testWidgets('golden s14_role_wait_no_envelope', (tester) async {
    tester.view.physicalSize = const Size(640, 160);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(_app(const SizedBox(
        key: Key('golden'),
        width: 640,
        child: Padding(padding: EdgeInsets.all(16), child: SenseRoleWaitBox(reason: 'no_envelope')))));
    await tester.pump();
    await expectLater(
        find.byKey(const Key('golden')), matchesGoldenFile('../../goldens/unconfigured/s14_role_wait_no_envelope.png'));
  }, skip: _missing('s14_role_wait_no_envelope'), tags: const ['golden']);
}
