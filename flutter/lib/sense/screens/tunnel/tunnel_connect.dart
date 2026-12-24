// Sense Remote (Sürüm 12, #164, ST 7): the connecting cards of the TCP tunnel window.
import 'dart:async' show scheduleMicrotask;

import '../session/layers/connect_cards.dart';
/// Sense Remote (Sürüm 12, #164): the connecting cards of the tunnel window. RustDesk opens
/// the connection only when a program uses a tunnel, so no "Bağlanılıyor" card at start or on
/// reconnect; password, 2-step code and error cards still come when a connection is tried.
class SenseTunnelConnectHost implements SenseConnectHost {
  SenseTunnelConnectHost(this.inner, {this.id});

  final SenseConnectHost inner;

  /// The window's computer (tab key): its card controller is found with it (B-2).
  final String? id;

  @override
  String get peerName => inner.peerName;

  @override
  bool get connected => inner.connected;

  @override
  bool get layerOwnsScreen => true;

  @override
  int get step => inner.step;

  @override
  bool get trustAvailable => inner.trustAvailable;

  @override
  Future<bool> remembered() => inner.remembered();

  /// Sürüm 13 (B-2): "Yeniden dene" (by hand or automatic) turns the card to "Bağlanılıyor",
  /// but RustDesk's reconnect does nothing for a tunnel (it connects again when a program uses
  /// the tunnel): no answer would ever take that card down and the rule list stayed covered.
  /// Right after, the card is put away with the card's own "x" ([SenseConnectController.putAway],
  /// #177); the next error still gets its card.
  @override
  void retry() {
    inner.retry();
    final peer = id;
    if (peer == null) return;
    scheduleMicrotask(() {
      final c = SenseConnectCards.find(peer);
      if (c != null && c.card == SenseConnectCard.connecting) c.putAway(why: 'tunnel_retry');
    });
  }

  @override
  Future<bool> renewAccess() => inner.renewAccess();

  @override
  void retryViaRelay() => inner.retryViaRelay();

  @override
  void selectWindowsSession(String sid) => inner.selectWindowsSession(sid);

  @override
  void login(String password, bool remember) => inner.login(password, remember);

  @override
  void send2fa(String code, bool trust) => inner.send2fa(code, trust);

  // Sense Remote (Sürüm 12, KQ): busy / offline card details from the panel.
  @override
  Future<SensePanelInfo?> panelInfo() => inner.panelInfo();

  @override
  void close() => inner.close();
}
