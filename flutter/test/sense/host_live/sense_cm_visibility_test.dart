// Sense Remote (Sürüm 14, #193; YH H3, H8): the Host-side icon shows only for an authorized
// connection. Bug: the connection manager started on the login request, before the password
// check; the icon appeared (opacity 1, about 0.5 s) and could take the focus for every wrong
// password attempt of anyone who knew the ID (bostayken-gorunurluk madde 2).
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_hbb/sense/screens/host_live/sense_cm_window.dart'
    show senseCmMayShow, senseCmNoActivateStyle, kSenseWsExNoActivate;

typedef C = ({bool authorized, bool disconnected});

void main() {
  group('senseCmMayShow', () {
    test('no connection: hidden', () {
      expect(senseCmMayShow(const <C>[], canAccept: true), isFalse);
      expect(senseCmMayShow(const <C>[], canAccept: false), isFalse);
    });

    test('password mode: a login being checked shows nothing (wrong password attempts)', () {
      const checking = <C>[(authorized: false, disconnected: false)];
      expect(senseCmMayShow(checking, canAccept: false), isFalse);
      const refused = <C>[(authorized: false, disconnected: true)];
      expect(senseCmMayShow(refused, canAccept: false), isFalse);
      expect(senseCmMayShow(refused, canAccept: true), isFalse);
    });

    test('authorized connection: shown, also after it ended ("Bağlantı sona erdi")', () {
      expect(
          senseCmMayShow(const <C>[(authorized: true, disconnected: false)], canAccept: false),
          isTrue);
      expect(
          senseCmMayShow(const <C>[(authorized: true, disconnected: true)], canAccept: false),
          isTrue);
      expect(
          senseCmMayShow(const <C>[
            (authorized: false, disconnected: true),
            (authorized: true, disconnected: false),
          ], canAccept: false),
          isTrue);
    });

    test('click approve mode: a waiting login shows (the user must see "Kabul et")', () {
      expect(
          senseCmMayShow(const <C>[(authorized: false, disconnected: false)], canAccept: true),
          isTrue);
    });
  });

  test('WS_EX_NOACTIVATE is added and removed without touching other bits', () {
    const other = 0x00000008 | 0x00000080; // WS_EX_TOPMOST | WS_EX_TOOLWINDOW
    expect(senseCmNoActivateStyle(other, true), other | kSenseWsExNoActivate);
    expect(senseCmNoActivateStyle(other | kSenseWsExNoActivate, false), other);
    expect(senseCmNoActivateStyle(other, false), other);
  });
}
