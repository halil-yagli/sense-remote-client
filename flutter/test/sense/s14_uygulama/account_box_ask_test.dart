// Sürüm 14 UY14 (7b, #64): the tray's "Çıkış yap" with an open connection opens the account box on its question.
import 'package:flutter/material.dart';
import 'package:flutter_hbb/sense/screens/controller/shell/account_box.dart';
import 'package:flutter_hbb/sense/strings/controller.dart';
import 'package:flutter_test/flutter_test.dart';

import '../controller_list/support.dart';

void main() {
  testWidgets('the box is closed until the tray asks; then it shows the question and the connection note',
      (tester) async {
    var signedOut = 0;
    setWindow(tester, const Size(400, 600));
    await tester.pumpWidget(app(Align(
      alignment: Alignment.bottomLeft,
      child: SizedBox(
        width: 212,
        child: SenseAccountBox(
          name: 'Halil',
          email: 'h@example.com',
          onSignOut: () => signedOut++,
          openConnections: () async => 1,
        ),
      ),
    )));
    expect(find.byKey(const Key('sense-account-box')), findsNothing);
    senseSignOutAsk.value++;
    await tester.pump();
    await tester.pump();
    expect(find.byKey(const Key('sense-account-box')), findsOneWidget);
    expect(find.text(SenseControllerStrings.signOutQuestionBusy), findsOneWidget);
    expect(signedOut, 0, reason: 'asking signs nobody out');
    await tester.tap(find.text(SenseControllerStrings.signOut).last);
    await tester.pump();
    expect(signedOut, 1);
  });
}
