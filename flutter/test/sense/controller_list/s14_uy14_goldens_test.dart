// Sense Remote (Sürüm 14, UY14 follow-up): golden images of the faces that had none, compared by
// eye with the prototype ("Liste güncellenemiyor" box, "Bu yerde bilgisayar yok."), and the
// contrast of the count on the selected place chip (WCAG AA, 4.5:1).
import 'package:flutter/material.dart';
import 'package:flutter_hbb/sense/screens/controller/computers/computers_view.dart';
import 'package:flutter_hbb/sense/screens/controller/computers/project_group.dart';
import 'package:flutter_hbb/sense/screens/controller/sense_home_strings.dart' show SenseHomeRole;
import 'package:flutter_hbb/sense/screens/controller/shell/controller_shell.dart';
import 'package:flutter_hbb/sense/tokens/sense_tokens.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support.dart';

Widget _window(Widget page) => RepaintBoundary(
      key: const Key('golden'),
      child: SizedBox(
        width: 1180,
        height: 720,
        child: SenseControllerShellView(
          role: SenseHomeRole.controller,
          nav: SenseControllerNav.computers,
          onNav: (_) {},
          signedIn: true,
          name: 'Halil',
          email: 'halil@example.com',
          computerCount: 8,
          version: 4,
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(22, 18, 22, 24),
            child: page,
          ),
        ),
      ),
    );

double _contrast(Color a, Color b) {
  final la = a.computeLuminance(), lb = b.computeLuminance();
  final hi = la > lb ? la : lb, lo = la > lb ? lb : la;
  return (hi + 0.05) / (lo + 0.05);
}

/// Colour of the span whose text is [text] inside [rich].
Color? _spanColor(RichText rich, String text) {
  Color? found;
  rich.text.visitChildren((s) {
    if (s is TextSpan && s.text == text) found = s.style?.color;
    return true;
  });
  return found;
}

void main() {
  testWidgets('selected place chip: the count is readable on white (AA 4.5:1)', (tester) async {
    setWindow(tester, const Size(1180, 720));
    await tester.pumpWidget(app(Align(
        alignment: Alignment.topLeft,
        child: _window(SenseComputersView(
            projects: exampleProjects(), now: kNow, health: exampleHealth(), onConnect: (_) {}, onRetry: () {})))));
    await tester.pump();
    expect(tester.takeException(), isNull);
    final all = find.descendant(
        of: find.byKey(const Key('sense-loc-all-prj_muze')), matching: find.byType(RichText));
    final color = _spanColor(tester.widget<RichText>(all.first), ' 5');
    expect(color, isNotNull, reason: 'the count span of the selected "Tümü" chip');
    final onWhite = Color.alphaBlend(color!, SenseColors.text);
    expect(_contrast(onWhite, SenseColors.text), greaterThanOrEqualTo(4.5));
  });

  testWidgets('list stale: "Liste güncellenemiyor" box', (tester) async {
    setWindow(tester, const Size(1180, 720));
    await tester.pumpWidget(app(Align(
        alignment: Alignment.topLeft,
        child: _window(SenseComputersView(
            projects: exampleProjects(),
            stale: true,
            now: kNow,
            health: exampleHealth(),
            onConnect: (_) {},
            onRetry: () {})))));
    await tester.pump();
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.byKey(const Key('sense-list-stale')), findsOneWidget);
    await expectLater(find.byKey(const Key('golden')), matchesGoldenFile(goldenFile('list_stale')));
  }, skip: goldenSkip('list_stale'), tags: const ['golden']);

  testWidgets('chosen place without a computer: "Bu yerde bilgisayar yok."', (tester) async {
    setWindow(tester, const Size(1180, 720));
    final project = exampleProjects().first;
    await tester.pumpWidget(app(Align(
        alignment: Alignment.topLeft,
        child: _window(SenseProjectGroup(
          project: project,
          open: true,
          onToggle: () {},
          shown: const [],
          tile: (c, {dropMark = false, ghost = false}) => const SizedBox.shrink(),
        )))));
    await tester.pump();
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.byKey(Key('sense-group-empty-${project.key}')), findsOneWidget);
    await expectLater(find.byKey(const Key('golden')), matchesGoldenFile(goldenFile('list_no_place')));
  }, skip: goldenSkip('list_no_place'), tags: const ['golden']);
}
