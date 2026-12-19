// Sense Remote (S19, black first picture): when the remote page shows its body with a fresh
// BlockableOverlayState. The widget behaviour: first_image_ghost_test.dart.
import 'package:flutter_hbb/desktop/pages/remote_page.dart' show senseRefreshBodyOverlay;
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('senseRefreshBodyOverlay', () {
    test('first picture: always a fresh state, also right after a ghost toggle', () {
      expect(senseRefreshBodyOverlay(firstShown: true, sincePrivacyToggle: Duration.zero), isTrue);
      expect(
          senseRefreshBodyOverlay(
              firstShown: true, sincePrivacyToggle: const Duration(milliseconds: 3000)),
          isTrue);
    });
    test('picture already shown: the stock 3 s rule', () {
      expect(senseRefreshBodyOverlay(firstShown: false, sincePrivacyToggle: Duration.zero), isFalse);
      expect(
          senseRefreshBodyOverlay(
              firstShown: false, sincePrivacyToggle: const Duration(milliseconds: 3000)),
          isFalse);
      expect(
          senseRefreshBodyOverlay(
              firstShown: false, sincePrivacyToggle: const Duration(milliseconds: 3001)),
          isTrue);
    });
  });
}
