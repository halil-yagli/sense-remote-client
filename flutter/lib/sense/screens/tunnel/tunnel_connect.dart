// Sense Remote (Sürüm 12, #164, ST 7): the connecting cards of the TCP tunnel window.
import '../session/layers/connect_cards.dart';
/// Sense Remote (Sürüm 12, #164): the connecting cards of the tunnel window. RustDesk opens
/// the connection only when a program uses a tunnel, so no "Bağlanılıyor" card at start or on
/// reconnect; password, 2-step code and error cards still come when a connection is tried.
class SenseTunnelConnectHost implements SenseConnectHost {
  SenseTunnelConnectHost(this.inner);

  final SenseConnectHost inner;

  @override
  String get peerName => inner.peerName;

  /// Sürüm 13 (B-2): "Yeniden dene" (by hand or automatic) was asked and the card turned to
  /// "Bağlanılıyor". RustDesk's reconnect does nothing for a tunnel (it connects again when a
  /// program uses the tunnel), so no answer comes: the next tick takes the card down and the
  /// rule list is back. Read once, so a later error still reaches its card.
  bool _released = false;

  @override
  bool get connected {
    if (inner.connected) return true;
    if (!_released) return false;
    _released = false;
    return true;
  }

  @override
  bool get layerOwnsScreen => true;

  @override
  int get step => inner.step;

  @override
  bool get trustAvailable => inner.trustAvailable;

  @override
  Future<bool> remembered() => inner.remembered();

  @override
  void retry() {
    inner.retry();
    _released = true;
  }

  @override
  void login(String password, bool remember) {
    _released = false;
    inner.login(password, remember);
  }

  @override
  void send2fa(String code, bool trust) {
    _released = false;
    inner.send2fa(code, trust);
  }

  // Sense Remote (Sürüm 12, KQ): busy / offline card details from the panel.
  @override
  Future<SensePanelInfo?> panelInfo() => inner.panelInfo();

  @override
  void close() => inner.close();
}
