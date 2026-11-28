// Sense Remote (Sürüm 13, #166 review O-1): a quick new connection to the same computer while
// the old page still goes away (hidden window) must close the old session: the page object,
// not the tab key, says "only rebuilt".
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_hbb/sense/screens/shared/page_churn.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const oldPage = SizedBox(key: ValueKey('peer-1'));
  const newPage = SizedBox(key: ValueKey('peer-1'), width: 1);

  test('the tab still holds this very page: tree churn, the session stays', () {
    expect(senseIsTreeChurn(explicitClose: null, tabPages: const [oldPage], page: oldPage), isTrue);
  });

  test('a new page under the same key: not churn, the old session closes', () {
    expect(senseIsTreeChurn(explicitClose: null, tabPages: const [newPage], page: oldPage), isFalse);
    expect(senseIsTreeChurn(explicitClose: null, tabPages: const [], page: oldPage), isFalse);
  });

  test('closed on purpose (stock mark): never churn', () {
    expect(senseIsTreeChurn(explicitClose: true, tabPages: const [oldPage], page: oldPage), isFalse);
    expect(senseIsTreeChurn(explicitClose: false, tabPages: const [oldPage], page: oldPage), isFalse);
  });

  test('mounted pages are counted: an old page leaving does not hide the new one', () {
    final m = SenseMountedPages()
      ..add('peer-1')
      ..add('peer-1');
    m.remove('peer-1');
    expect(m.contains('peer-1'), isTrue);
    m.remove('peer-1');
    expect(m.contains('peer-1'), isFalse);
  });

  test('remote_page.dart uses the page object and leaves a newer page\'s records alone', () {
    final src = File('lib/desktop/pages/remote_page.dart').readAsStringSync();
    expect(src, contains('senseIsTreeChurn('));
    expect(src, contains('page: widget'));
    expect(src, isNot(contains('t.key == widget.id')));
    expect(src, contains('SenseOwnedGet.put<FFI>(widget.id, _ffi)'));
    expect(src, contains('SenseOwnedGet.delete<FFI>(widget.id, _ffi)'));
    expect(src, contains('if (!_mountedRemotePages.contains(widget.id)) {'));
  });
}
