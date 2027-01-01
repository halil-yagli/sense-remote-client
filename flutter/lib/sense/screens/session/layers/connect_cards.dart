// Sense Remote (Sürüm 12, #164, U164, ST 1–3): the connecting cards. The whole life of a
// connection before the session layers take over is drawn in the Sense card family
// (prototype `cstSim`, `.cstov .nc`: same card as O13/O14, in the middle of the window):
//   Bağlanılıyor (3 steps) · Karşı tarafın onayı · Meşgul · Çevrimdışı · Parola gerekiyor ·
//   Parola yanlış · 2 adımlı kod · İzin reddedildi · Yetkin yok · Zaman aşımı · Ağ hatası.
// Sürüm 14 (GUV-Ç K-1, G2): "sense_refused {"neden": …}" — the Host's policy (no panel proof,
// no envelope, not installed) or this Controller's own gate (signed out, grants expired, no
// "connect") — is the same card with a Turkish reason ([senseRefusedReasonOf]).
// "Görüntü bekleniyor", "Kesildi · yeniden bağlanılıyor" and "Bağlantı sona erdi" stay the
// session layers' cards (layer_views.dart); this layer steps aside once they are up.
//
// The cards work before `pi.isSet` (they are mounted with the page) and in every window
// kind: remote screen, files, terminal, tunnel, camera ([SenseConnectCards.attach]).
// RustDesk's stock box is only the fallback for a message no card knows; each such box is
// recorded as `ui/dialog` ([SenseConnectCards.noteStockDialog]; target: none) and each card
// as `ui/card`.
import 'dart:async';
import 'dart:convert' show jsonDecode;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import '../../../../common.dart' show isMobile, translate;
import '../../../components/sense_dialog.dart';
import '../../../diag_log.dart' show senseUiEvent;
import '../../../sense.dart';
import '../../../strings/connect.dart';
import 'data/session_hub.dart';
import 'layer_controller.dart' show SenseLayerController;
import 'layer_spec.dart';
import '../../tunnel/tunnel_connect.dart' show SenseTunnelConnectHost;
import 'data/owner_registry.dart';
import 'data/session_bridge.dart' show SenseFfiConnectHost;
import 'layer_strings.dart';
import 'layer_views.dart' show SenseLayerCard, SenseLayerVeil;
import 'session_end.dart';

/// What the window connects for.
enum SenseConnectKind { screen, file, terminal, tunnel, camera }

/// The cards (#164).
enum SenseConnectCard {
  connecting,
  waitingAccept,
  busy,
  offline,
  notFound,
  password,
  passwordWrong,
  otp,
  otpWrong,
  denied,
  noPermission,
  timeout,
  network,
  failed,
  refused,

  /// S21 (IA-5): the direct way opened and carried nothing: "Aktarmayla bağlan" is offered.
  relay,

  /// S21 (IA-1): an error no card knows, or one with only its own sentence.
  error,

  /// S21 (IA-1): the encryption or identity check failed; read word for word, never retried alone.
  security,

  /// S21 (IA-2): more than one Windows session at the Host: which one?
  sessions,
}

/// Reads a RustDesk message box that arrives while connecting (`msgbox`: type, title, text).
/// Null = no card for it (the stock box stays, recorded as `ui/dialog`).
/// Texts: `client.rs` `handle_login_error`, `LOGIN_ERROR_MAP`, `on_establish_connection_error`,
/// `server/connection.rs` `send_login_error`, `io_loop.rs` timeouts, S8 `sense_busy`.
SenseConnectCard? senseConnectCardOf(String type, String title, String text) {
  switch (type) {
    case 'input-password':
      return SenseConnectCard.password;
    case 're-input-password':
      return SenseConnectCard.passwordWrong;
    case 'input-2fa':
      return title == 'Wrong 2FA Code' ? SenseConnectCard.otpWrong : SenseConnectCard.otp;
    case 'wait-remote-accept-nook':
      return SenseConnectCard.waitingAccept;
    // Before the text: its "deadline" / "reset" would make it an ordinary timeout.
    case 'relay-hint':
    case 'relay-hint2':
      return SenseConnectCard.relay;
  }
  final t = text.toLowerCase();
  if (t.contains('sense_busy')) return SenseConnectCard.busy;
  if (t.contains(kSenseRefused)) return SenseConnectCard.refused;
  final error = type == 'error' || title == 'Connection Error' || title == 'Login Error';
  if (!error) return null;
  // A security warning keeps RustDesk's own box (it must be read word for word).
  if (t.contains('mismatch') || type.contains('insecure')) return null;
  if (t.contains('remote desktop is offline') || t == 'offline') return SenseConnectCard.offline;
  if (t.contains('id does not exist') || t.contains('not exist')) return SenseConnectCard.notFound;
  if (t.contains('no permission') || t.contains('incoming only') || t.contains('incoming-only')) {
    return SenseConnectCard.noPermission;
  }
  if (t.contains('connection not allowed') ||
      t.contains('blocked by the peer') ||
      t.contains('closed manually by the peer') ||
      t.contains('main window is not open')) {
    return SenseConnectCard.denied;
  }
  if (t.contains('timeout') || t.contains('timed out') || t.contains('deadline')) {
    return SenseConnectCard.timeout;
  }
  if (t.contains('failed to connect') ||
      t.contains('rendezvous') ||
      t.contains('resolve') ||
      t.contains('unreachable') ||
      t.contains('no route') ||
      t.contains('dns')) {
    return SenseConnectCard.network;
  }
  if (t.contains('reset') || t.contains('broken pipe') || t.contains('aborted') || t.contains('closed')) {
    return SenseConnectCard.failed;
  }
  return null;
}

/// S21 (IA-1): an error message that ends or stops a connection attempt (not a notice inside a
/// running session: those are `custom-…`, `elevation-error`).
bool senseConnectIsError(String type, String title) =>
    type == 'error' ||
    (!type.startsWith('restarting') && (title == 'Connection Error' || title == 'Login Error'));

/// S21 (IA-1): the encryption or identity check of the connection failed.
bool senseConnectIsSecurity(String type, String text) {
  final t = text.toLowerCase();
  return type.contains('insecure') || t.contains('mismatch') || t.contains('encrypted');
}

/// S21: messages that steer RustDesk's own flow; they ask or say nothing the user must see.
bool _isControl(String type, String title, String text) =>
    type == 'success' ||
    type == 'connecting' ||
    type.startsWith('restarting') ||
    title == 'Privacy mode' ||
    text.contains('waiting for image');

/// S21 (IA-2): the Host's Windows sessions (`set_multiple_windows_session`: JSON list of
/// `{sid, name}`). Unreadable entries are left out.
List<({String sid, String name})> senseWindowsSessionsFrom(Object? raw) {
  try {
    final list = raw is String ? jsonDecode(raw) : raw;
    return [
      for (final e in list as List)
        if (e is Map && e['sid'] != null) (sid: '${e['sid']}', name: '${e['name'] ?? e['sid']}'),
    ];
  } catch (_) {
    return const [];
  }
}

/// Sürüm 12: since when the computer is in use, from the Host's busy answer
/// (`sense_busy {"since":<unix s>}`, `src/sense/single_conn.rs`). Null for the plain
/// `sense_busy` of an older Host or an unreadable tail. The Host sends no name (karar #173:
/// the answer goes out before the password check); "who" comes from the panel.
int? senseBusySinceOf(String text) {
  final at = text.indexOf('sense_busy');
  if (at < 0) return null;
  final open = text.indexOf('{', at);
  if (open < 0) return null;
  try {
    final v = jsonDecode(text.substring(open));
    if (v is! Map) return null;
    final since = v['since'];
    return since is int && since > 0 ? since : null;
  } catch (_) {
    return null;
  }
}

/// Sürüm 14 (GUV-Ç `conn_policy::REFUSED`): the refusal tag of the Host's login error and of this
/// Controller's `session_add_sync` answer.
const String kSenseRefused = 'sense_refused';

/// Sürüm 15 (#200, #201): the Host refused this kind of window by its own permission
/// ("No permission of terminal / file transfer / IP tunneling / viewing camera"); "Incoming only"
/// is this app's role, not a permission.
bool senseNoPermissionIsPolicy(String text) => text.toLowerCase().contains('no permission');

/// Body of the "Yetkin yok" card: with [policy], the remote computer's permission of [kind] by
/// its panel name; otherwise (screen, "Incoming only") the general text.
String senseNoPermissionBody(SenseConnectKind kind, String name, {required bool policy}) {
  if (!policy) return SenseConnectStrings.noPermissionBody;
  final permission = switch (kind) {
    SenseConnectKind.terminal => SenseConnectStrings.permTerminal,
    SenseConnectKind.tunnel => SenseConnectStrings.permTunnel,
    SenseConnectKind.file => SenseConnectStrings.permFile,
    SenseConnectKind.camera => SenseConnectStrings.permCamera,
    SenseConnectKind.screen => null,
  };
  return permission == null
      ? SenseConnectStrings.noPermissionBody
      : SenseConnectStrings.noPermissionPolicyBody(name, permission);
}

/// Sürüm 14: who refused and why. [local] = this Controller's own gate (`session_add_sync`
/// answered "Failed to add session with id …, sense_refused {…}"); otherwise the Host's login
/// error. The code is `""` when the tail does not parse (the general text is shown).
({String code, bool local}) senseRefusedReasonOf(String text) {
  final local = text.contains('Failed to add session');
  final at = text.indexOf(kSenseRefused);
  if (at < 0) return (code: '', local: local);
  final open = text.indexOf('{', at);
  if (open < 0) return (code: '', local: local);
  try {
    final v = jsonDecode(text.substring(open));
    final code = v is Map ? v['neden'] : null;
    return (code: code is String ? code : '', local: local);
  } catch (_) {
    return (code: '', local: local);
  }
}

/// Sürüm 12: what the panel knows about the computer (peer-status) for the busy and offline
/// cards.
class SensePanelInfo {
  const SensePanelInfo({this.lastSeenAt, this.wakeable, this.busyBy});

  /// Last heartbeat, Unix s.
  final int? lastSeenAt;

  /// The panel can wake it (null = not said).
  final bool? wakeable;

  /// Display name of the Sense employee connected to it (panel `busy_by`, karar #173).
  final String? busyBy;
}

/// Name of a card in the record (`ui/card kind=…`).
String senseConnectCardName(SenseConnectCard c) => switch (c) {
      SenseConnectCard.connecting => 'connecting',
      SenseConnectCard.waitingAccept => 'wait_accept',
      SenseConnectCard.busy => 'busy',
      SenseConnectCard.offline => 'offline',
      SenseConnectCard.notFound => 'not_found',
      SenseConnectCard.password => 'password',
      SenseConnectCard.passwordWrong => 'wrong_password',
      SenseConnectCard.otp => 'otp',
      SenseConnectCard.otpWrong => 'wrong_otp',
      SenseConnectCard.denied => 'denied',
      SenseConnectCard.noPermission => 'no_permission',
      SenseConnectCard.timeout => 'timeout',
      SenseConnectCard.network => 'network',
      SenseConnectCard.failed => 'failed',
      SenseConnectCard.refused => 'refused',
      SenseConnectCard.relay => 'relay',
      SenseConnectCard.error => 'error',
      SenseConnectCard.security => 'security',
      SenseConnectCard.sessions => 'sessions',
    };

/// What the cards need from the RustDesk session (data/session_bridge.dart; tests: a fake).
abstract class SenseConnectHost {
  /// Name of the computer for the card text.
  String get peerName;

  /// The session is up and its own layers took over: from now on only the password and
  /// 2-step code cards are taken (a reconnect may ask again).
  bool get connected;

  /// The session layers already show a card (ended / lost): no "Bağlanılıyor" over them.
  bool get layerOwnsScreen;

  /// 0 Bilgisayar aranıyor · 1 Bağlantı kuruluyor · 2 Görüntü bekleniyor (real signals).
  int get step;

  /// "Bu bilgisayara güven" is offered for the 2-step code (stock trusted devices).
  bool get trustAvailable;

  /// The stock "Parolayı hatırla" value of this computer (K5; off unless chosen before).
  Future<bool> remembered();

  void login(String password, bool remember);
  void send2fa(String code, bool trust);

  /// Connect again in this window.
  void retry();

  /// S22: the Host says this person's proof is outdated: fetch a new one from the panel. True =
  /// the person may still connect (trying again makes sense).
  Future<bool> renewAccess();

  /// S21 (IA-5): connect again through the relay server.
  void retryViaRelay();

  /// S21 (IA-2): the Windows session the user chose.
  void selectWindowsSession(String sid);

  /// Sürüm 12: the panel's view of the computer (who is connected, last seen, wake) for the
  /// busy and offline cards. Null when the panel has nothing (no sign-in, not a Sense computer
  /// the employee may see, network error).
  Future<SensePanelInfo?> panelInfo();

  /// Close this connection window.
  void close();
}

class SenseConnectController extends ChangeNotifier {
  SenseConnectController(
      {required this.host, this.kind = SenseConnectKind.screen, bool autoStart = true, DateTime Function()? now})
      : now = now ?? DateTime.now {
    if (autoStart) _run();
  }

  /// The session the cards read. Sürüm 13 (#177 B4): the page hands its current bridge on every
  /// build ([SenseConnectCards.controllerFor]), so a controller never keeps a closed session.
  SenseConnectHost host;
  final SenseConnectKind kind;

  /// Clock for "12 dk'dır" and "son görülme" (tests: fixed).
  final DateTime Function() now;

  /// Sürüm 12: since when the computer is in use (busy card, Unix s); null = the Host did not say.
  int? busySince;

  /// Sürüm 14: the refusal code and side of the "refused" card.
  ({String code, bool local})? refused;

  // S22: the one automatic try with a renewed proof was used; a session that came up or
  // "Yeniden dene" gives it back.
  bool _renewed = false;

  // S22: a later message or "Yeniden dene" makes an answer still on its way count for nothing.
  int _renewSerial = 0;

  /// Longest wait for the panel before the "refused" card shows (the core's request ends at 12 s).
  static const Duration renewWait = Duration(seconds: 15);

  /// Sürüm 15 (#200, #201): the "no permission" card came from the remote computer's own
  /// permission ("No permission of …"), not from "Incoming only".
  bool policyOff = false;

  /// S22: that permission was switched off while the session was open: "Yeniden dene" is offered
  /// (it may be switched on again), never tried alone.
  bool policyClosed = false;

  /// S21 (IA-1): the message of the "error" and "security" cards, as the core sent it.
  String message = '';

  /// S22: the "error" / "security" card came while the picture was up (camera window, which has no
  /// session layers): "Bağlantı kesildi", not "Bağlanılamadı".
  bool dropped = false;

  /// S21 (IA-5): `relay-hint2` (nothing was received at all): the relay is the first choice.
  bool relayFirst = false;

  /// S21 (IA-2): the "sessions" card.
  List<({String sid, String name})> sessions = const [];
  int chosenSession = 0;

  /// Sürüm 12: the panel's answer (busy and offline cards); null until it answered.
  SensePanelInfo? panel;

  SenseConnectCard? _card;
  int _step = 0;
  bool _loginSent = false;
  int? _retryIn;
  int _backoff = 1;
  bool remember = false;
  bool _rememberChosen = false;
  bool trust = false;
  Timer? _timer;
  bool _disposed = false;

  // Sürüm 13 (#177): how many mounted layer widgets run the tick. The window mounts the layer
  // anew when its body is rebuilt (peer info, first picture); the new widget starts before the
  // old one stops, so the tick stops only when the last one left.
  int _holds = 0;

  // Sürüm 13 (#177): the window says its picture is flowing ([setFlowing]); the safety timer then
  // takes a "Bağlanılıyor" card down even if the tick does not run.
  bool _flowing = false;
  Timer? _safety;

  // Sürüm 13 (#177, #180): "×" / Esc flew the card into the window's logo. The card stays (a dot
  // on the logo, a click there brings it back); "Bağlanılıyor" and the Host's accept stay there
  // through RustDesk's own retries, a card that needs an answer comes out again.
  bool _hidden = false;

  /// Sürüm 13 (#180): the connection id whose logo the card flies to ([SenseDismissStack]).
  String? scope;

  // #166 review O-3: the kind the user closed; the same kind again stays in the logo.
  SenseConnectCard? _closedCard;

  // #166 review K-1: a waiting card set while the old session still read as connected.
  bool _staleConnected = false;

  // S21: a waiting card set while the old picture still counted as flowing (connecting again):
  // the safety waits until the window saw the picture stop once.
  bool _staleFlow = false;

  // Sürüm 13 (#177): ticks left while "Yeniden dene" stays disabled after a press.
  int _retryHold = 0;

  // Sürüm 13 (#177): how long the card has been up (`ui/card_hide ms`).
  final Stopwatch _shown = Stopwatch();

  // Sürüm 13 (#177): which controller wrote a record event (`ctl`), to tell an old controller
  // from a new one in the diagnosis.
  static int _serials = 0;
  final int serial = ++_serials;

  /// RustDesk's stock retry starts at 1 s and doubles; the card keeps it, at most this long.
  static const int maxBackoff = 64;

  SenseConnectCard? get card => _card;
  int get step => _step < 1 && _loginSent ? 1 : _step;

  /// Seconds until RustDesk's automatic retry (null = none planned).
  int? get retryIn => _retryIn;

  /// One layer widget left the tree. The one-second tick stops when the last one left
  /// (Sürüm 13, #177: a widget mounted anew starts before the old one stops).
  void stop() {
    if (_holds > 0) _holds--;
    if (_holds > 0) return;
    _timer?.cancel();
    _timer = null;
  }

  /// One layer widget was mounted: the tick runs.
  void start() {
    if (_disposed) return;
    _holds++;
    _run();
  }

  /// Mounted layer widgets running the tick (tests, diagnosis).
  int get holders => _holds;

  /// The tick is running.
  bool get ticking => _timer != null;

  void _run() {
    if (_disposed) return;
    _timer ??= Timer.periodic(SenseLinkTiming.tick, (_) => tick());
    _askRemembered();
  }

  /// The stored choice, until the person makes one. Asked again when the password card opens: on
  /// the phone the session does not exist yet when the controller starts.
  void _askRemembered() {
    host.remembered().then((v) {
      if (_disposed || _rememberChosen) return;
      remember = v;
      _notify();
    }).catchError((_) {});
  }

  /// One second: steps from the session, the automatic retry, and stepping aside when up.
  void tick() {
    if (_disposed) return;
    _step = host.step;
    if (_retryHold > 0) _retryHold--;
    final c = _card;
    if (!host.connected) _staleConnected = false;
    if (_waiting(c) && host.connected && !_staleConnected) {
      _set(null, why: 'connected');
      _loginSent = false;
      _renewed = false;
      _backoff = 1;
      return;
    }
    final r = _retryIn;
    if (r != null) {
      if (r <= 1) {
        _retryIn = null;
        retryNow(auto: true);
        return;
      }
      _retryIn = r - 1;
    }
    _notify();
  }

  /// "Bağlanılıyor" (page start, RustDesk's reconnect).
  void showConnecting() {
    if (host.layerOwnsScreen) return;
    _retryIn = null;
    _set(SenseConnectCard.connecting);
  }

  /// A RustDesk message box of this session. True = a card took it (no stock box).
  bool onMessage(String type, String title, String text, bool hasRetry) {
    if (_disposed) return false;
    var card = senseConnectCardOf(type, title, text);
    // A tunnel is connected by the program that uses it; there is nothing to retry here.
    if (card == SenseConnectCard.relay && kind == SenseConnectKind.tunnel) card = SenseConnectCard.timeout;
    // S22: the camera window has no lost / ended card of its own: a connection that drops there is
    // said on the card, not in RustDesk's box over the frozen picture.
    dropped = kind == SenseConnectKind.camera &&
        host.connected &&
        senseConnectIsError(type, title) &&
        !text.contains('sense_ended_here');
    // These two speak of a connection that was never made.
    if (dropped && (card == SenseConnectCard.denied || card == SenseConnectCard.failed)) card = null;
    if (card == null) {
      // S21 (IA-1): while a card covers the window, RustDesk's box would open under it.
      final layer = _layer;
      final layerWaits = layer != null && layer.waitingImage;
      final covered = dropped || layerWaits || (_card != null && !host.connected);
      if (!covered || text.contains('sense_ended_here')) return false;
      if (!senseConnectIsError(type, title)) {
        if (_isControl(type, title, text)) return false;
        // A question or a notice: the waiting card goes into the logo, the box is seen.
        if (_waiting(_card)) dismiss();
        if (layerWaits) layer.hideWaiting();
        return false;
      }
      message = text;
      card = senseConnectIsSecurity(type, text) ? SenseConnectCard.security : SenseConnectCard.error;
      _showError(card, hasRetry);
      return true;
    }
    final loginCard = card == SenseConnectCard.password ||
        card == SenseConnectCard.passwordWrong ||
        card == SenseConnectCard.otp ||
        card == SenseConnectCard.otpWrong ||
        card == SenseConnectCard.waitingAccept;
    // S22: the Host also refuses in the middle of an open session (the panel changed what the
    // person may do): the same card, not RustDesk's box with the raw text.
    final isRefused = card == SenseConnectCard.refused;
    // S22: so does a permission of the computer switched off meanwhile (files, terminal, camera;
    // Hosts since Sürüm 21 close with the login's text).
    final isPolicyClose = card == SenseConnectCard.noPermission &&
        title == 'Connection Error' &&
        text.startsWith('No permission of ');
    if (host.connected && !loginCard && !dropped && !isRefused && !isPolicyClose) return false;
    // S21: the lost / ended card gives its place to the question: one card at a time. S22: after
    // a refusal the session layers must not connect again by themselves either.
    if (loginCard || isRefused) _layer?.yieldToConnectCard(refused: isRefused);
    if (card == SenseConnectCard.password || card == SenseConnectCard.passwordWrong) _askRemembered();
    _loginSent = false;
    relayFirst = type == 'relay-hint2';
    busySince = card == SenseConnectCard.busy ? senseBusySinceOf(text) : null;
    refused = isRefused ? senseRefusedReasonOf(text) : null;
    _renewSerial++;
    policyOff = card == SenseConnectCard.noPermission && senseNoPermissionIsPolicy(text);
    policyClosed = isPolicyClose;
    if (card == SenseConnectCard.busy || card == SenseConnectCard.offline) _loadPanel();
    // Sürüm 14 (KG, D13-5): RustDesk connects a tunnel again only when a program uses it, so an
    // automatic "yeniden deneniyor" would take the error card down after ~1 s for nothing
    // (`card_hide why=user`). A tunnel's error card stays until the user acts on it.
    final retryable = hasRetry &&
        kind != SenseConnectKind.tunnel &&
        (card == SenseConnectCard.timeout ||
            card == SenseConnectCard.network ||
            card == SenseConnectCard.failed ||
            card == SenseConnectCard.offline);
    if (retryable) {
      _retryIn = _backoff;
      _backoff = _backoff * 2 > maxBackoff ? maxBackoff : _backoff * 2;
    } else {
      _retryIn = null;
      _backoff = 1;
    }
    if (isRefused && _renewAccess(closedSession: title == 'Connection Error')) return true;
    _set(card);
    return true;
  }

  /// S22: the Host refused an outdated proof (`actor_invalid`): the panel changed the person's
  /// access and this computer may not have the new proof yet. A refused login fetches it and
  /// tries once more under "Bağlanılıyor" (true = no card yet). A session the Host closed only
  /// fetches it: connecting again is the user's decision.
  bool _renewAccess({required bool closedSession}) {
    final r = refused;
    if (r == null || r.local || r.code != 'actor_invalid') return false;
    // A tunnel connects again only when a program uses it.
    if (closedSession || kind == SenseConnectKind.tunnel) {
      _renewed = false;
      host.renewAccess().catchError((_) => false);
      return false;
    }
    if (_renewed) return false;
    _renewed = true;
    final serial = _renewSerial;
    _set(SenseConnectCard.connecting);
    host.renewAccess().timeout(renewWait, onTimeout: () => false).catchError((_) => false).then((may) {
      if (_disposed || serial != _renewSerial) return;
      if (may) {
        host.retry();
      } else {
        _set(SenseConnectCard.refused);
      }
    });
    return true;
  }

  /// S21 (IA-1): the "error" / "security" card. RustDesk's own retry stays (with the count), but
  /// a security refusal is never retried alone.
  void _showError(SenseConnectCard card, bool hasRetry) {
    _loginSent = false;
    if (hasRetry && card == SenseConnectCard.error && kind != SenseConnectKind.tunnel) {
      _retryIn = _backoff;
      _backoff = _backoff * 2 > maxBackoff ? maxBackoff : _backoff * 2;
    } else {
      _retryIn = null;
      _backoff = 1;
    }
    _set(card);
  }

  /// S21 (IA-2): the Host has more than one Windows session and sends no picture until one is
  /// chosen. False = nothing to choose from.
  bool askSessions(List<({String sid, String name})> list) {
    if (_disposed || list.isEmpty) return false;
    sessions = list;
    chosenSession = 0;
    _retryIn = null;
    _layer?.yieldToConnectCard();
    _set(SenseConnectCard.sessions);
    return true;
  }

  void chooseSession(int i) {
    chosenSession = i;
    _notify();
  }

  void submitSession() {
    if (_card != SenseConnectCard.sessions) return;
    host.selectWindowsSession(sessions[chosenSession].sid);
    _set(SenseConnectCard.connecting);
  }

  /// The session layers of the same window (remote screen only).
  SenseLayerController? get _layer {
    final id = scope;
    return id == null ? null : SenseLayerController.find(id);
  }

  void _loadPanel() {
    host.panelInfo().then((info) {
      if (_disposed || info == null) return;
      panel = info;
      _notify();
    }).catchError((_) {});
  }

  void submitPassword(String password) {
    final p = password.trim();
    if (p.isEmpty) return;
    host.login(p, remember);
    _loginSent = true;
    _set(SenseConnectCard.connecting);
  }

  void submitCode(String code) {
    final c = code.replaceAll(' ', '').trim();
    if (c.isEmpty) return;
    host.send2fa(c, trust);
    _loginSent = true;
    _set(SenseConnectCard.connecting);
  }

  /// Sürüm 13 (#177 B6): "Yeniden dene" is disabled while a try is on its way (pressed again
  /// 100 ms later it started the core's round again).
  bool get retrying => _retryHold > 0;

  void retryNow({bool auto = false, bool relay = false}) {
    if (!auto && retrying) return;
    if (!auto) _backoff = 1;
    if (!auto) _renewed = false;
    _renewSerial++;
    _retryIn = null;
    if (!auto) _retryHold = SenseLinkTiming.retryLockTicks;
    // A press shows the card again; RustDesk's own retry leaves a closed card in the logo.
    if (!auto) _unhide();
    relay ? host.retryViaRelay() : host.retry();
    _set(SenseConnectCard.connecting);
  }

  /// Sürüm 13 (#177, #180): every card has an "×" ([dismiss]); it flies the card into the logo
  /// and leaves the connection as it is.
  bool get dismissible => _card != null;

  /// The card sits in the logo ([dismiss]).
  bool get hidden => _hidden && _card != null;

  /// Dot colour of a closed card: red for an error, orange otherwise (prototype `data-lvl`).
  static SenseDismissLevel levelOf(SenseConnectCard c) => switch (c) {
        SenseConnectCard.passwordWrong ||
        SenseConnectCard.otpWrong ||
        SenseConnectCard.denied ||
        SenseConnectCard.noPermission ||
        SenseConnectCard.timeout ||
        SenseConnectCard.network ||
        SenseConnectCard.failed ||
        SenseConnectCard.refused ||
        SenseConnectCard.error ||
        SenseConnectCard.security =>
          SenseDismissLevel.err,
        _ => SenseDismissLevel.warn,
      };

  /// "×" / Esc: the card flies into the logo (`ui/card_dismiss`). Nothing is closed or cancelled.
  void dismiss() {
    final c = _card;
    if (c == null || _hidden) return;
    _hidden = true;
    _closedCard = c;
    final id = scope;
    if (id != null) SenseDismissStack.of(id).dismiss(senseConnectCardName(c), levelOf(c), restore);
    _notify();
  }

  /// The card goes away for good (no dot): the tunnel's "Bağlanılıyor" after its retry, which
  /// RustDesk does not reconnect (`ui/card_hide why=user`).
  void putAway({String why = 'user'}) {
    if (_card == null) return;
    _retryIn = null;
    _set(null, why: why);
  }

  /// A click on the logo: the card comes back (reverse flight).
  void restore() {
    if (!_hidden) return;
    _hidden = false;
    _closedCard = null;
    _notify();
  }

  void _unhide() {
    if (!_hidden) return;
    _hidden = false;
    _closedCard = null;
    final c = _card, id = scope;
    if (c != null && id != null) SenseDismissStack.find(id)?.clear(senseConnectCardName(c));
  }

  /// Sürüm 13 (#177): the window's picture is flowing (peer info and the first picture came).
  /// Not tied to the tick: a "Bağlanılıyor" card still up [SenseLinkTiming.cardStuck] later
  /// goes away and `ui/card_stuck` is written.
  void setFlowing(bool flowing) {
    if (_disposed || flowing == _flowing) return;
    _flowing = flowing;
    // The picture stopped: the next "flowing" is the new session's (K-1).
    if (!flowing) _staleConnected = _staleFlow = false;
    _armSafety();
  }

  bool get flowing => _flowing;

  static bool _waiting(SenseConnectCard? c) =>
      c == SenseConnectCard.connecting || c == SenseConnectCard.waitingAccept;

  void _armSafety() {
    if (_safety != null && _flowing && _waiting(_card)) return;
    _safety?.cancel();
    _safety = null;
    if (_disposed || !_flowing || !_waiting(_card)) return;
    _safety = Timer(SenseLinkTiming.cardStuck, () {
      _safety = null;
      final c = _card;
      // K-1: only when the picture really flows (not the old session's flag while reconnecting).
      if (_disposed || !_flowing || !_waiting(c) || _staleConnected || _staleFlow) return;
      senseUiEvent('card_stuck', {
        'kind': senseConnectCardName(c!),
        'ms': _shown.elapsedMilliseconds,
        'step': _step,
        'ticking': _timer != null,
        'holders': _holds,
        'win': kind.name,
        'ctl': serial,
      });
      _loginSent = false;
      _backoff = 1;
      _retryIn = null;
      _set(null, why: 'stuck');
    });
  }

  void close() {
    _retryIn = null;
    _timer?.cancel();
    _timer = null;
    _safety?.cancel();
    _safety = null;
    host.close();
  }

  void setRemember(bool v) {
    remember = v;
    _rememberChosen = true;
    _notify();
  }

  void setTrust(bool v) {
    trust = v;
    _notify();
  }

  void _set(SenseConnectCard? c, {String why = 'other'}) {
    final was = _card;
    // Sürüm 13 (#180): a closed card. Gone → its dot goes. Replaced by "Bağlanılıyor" (RustDesk's
    // own retry) or by the same kind the user closed (the retry failed the same way, #166 review
    // O-3) → it stays in the logo, only the dot follows. Any other kind (a password or code
    // asked, the Host's accept, another error) comes out.
    if (_hidden && c != was) {
      final stack = scope == null ? null : SenseDismissStack.find(scope!);
      if (was != null) stack?.clear(senseConnectCardName(was));
      if (c != null && (c == SenseConnectCard.connecting || c == _closedCard)) {
        stack?.retag(senseConnectCardName(c), levelOf(c), restore);
      } else {
        _hidden = false;
        _closedCard = null;
      }
    }
    if (c == null) _closedCard = null;
    // #166 review K-1: "Kabul bekleniyor" while reconnecting comes with the old session still
    // marked connected: it is not taken down for that (nor by the safety) until the session was
    // seen down once or the picture really flows again.
    if (c != was) _staleConnected = c == SenseConnectCard.waitingAccept && host.connected;
    // S21: "Bağlanılıyor" over the old, frozen picture: that picture must not take it down (2 s).
    if (!_waiting(c)) {
      _staleFlow = false;
    } else if (!_waiting(was)) {
      _staleFlow = _flowing;
    }
    _card = c;
    _layer?.connectCardUp = c != null && !_waiting(c);
    if (c != null && c != was) {
      senseUiEvent('card', {'kind': senseConnectCardName(c), 'win': kind.name, 'ctl': serial});
      _shown
        ..reset()
        ..start();
    } else if (c == null && was != null) {
      // Sürüm 13 (#177 B8): the card went away, how long it was up and why.
      senseUiEvent('card_hide', {
        'kind': senseConnectCardName(was),
        'ms': _shown.elapsedMilliseconds,
        'why': why,
        'win': kind.name,
        'ctl': serial,
      });
      _shown.stop();
    }
    _armSafety();
    _notify();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    _safety?.cancel();
    super.dispose();
  }
}

/// The layer of one connection window. [attach] gives the widget a page puts last in its
/// stack; it takes no clicks while no card is up.
abstract final class SenseConnectCards {
  static final Map<String, SenseConnectController> _byId = {};

  // Sürüm 13 (#177 B4, B-1): the session (FFI) each controller belongs to. A new session under
  // the same id gets a new controller; an old page that goes away late removes only its own.
  static final SenseOwnerRegistry<Object> _session = SenseOwnerRegistry();

  /// Stock RustDesk boxes shown since start (target 0; `ui/dialog`).
  static int stockDialogs = 0;

  /// §2.5: the card layer for [id] (tab key = peer id). [host] is the session's bridge
  /// (data/session_bridge.dart `SenseFfiConnectHost`). The controller lives until [remove].
  ///
  /// Sürüm 13 (#177): [session] is the page's own session object (its FFI); [flowing] is true
  /// once its picture flows (peer info + first picture), for the card's safety.
  static Widget attach(String id,
          {required SenseConnectKind kind,
          required SenseConnectHost host,
          Object? session,
          bool flowing = false,
          Key? key}) =>
      SenseConnectLayer(
          key: key, id: id, controller: controllerFor(id, kind: kind, host: host, session: session), flowing: flowing);

  /// The controller of [id]. The layer widget runs the tick while it is mounted (no timer
  /// outlives the page). Sürüm 13 (#177 B4): the controller always reads the [host] of the
  /// latest build; a different [session] (a new FFI under the same id while the old page has not
  /// gone yet) gets a new controller instead of the old one.
  static SenseConnectController controllerFor(String id,
      {required SenseConnectKind kind, required SenseConnectHost host, Object? session}) {
    final owner = session ?? _sessionOf(host);
    final old = _byId[id];
    if (old != null && !old._disposed && (owner == null || _session.owns(id, owner) || _session[id] == null)) {
      old.host = host;
      old.scope ??= id;
      if (owner != null) _session.put(id, owner);
      return old;
    }
    // The old controller (another session) is left to its own page: that page stops its tick
    // and removes only what it owns ([remove] with its session).
    final c = SenseConnectController(host: host, kind: kind, autoStart: false)
      ..scope = id
      ..showConnecting();
    _byId[id] = c;
    if (owner != null) {
      _session.put(id, owner);
    } else {
      _session.drop(id);
    }
    return c;
  }

  /// The FFI of a bridge, when the bridge says it (pages that do not pass `session`).
  static Object? _sessionOf(SenseConnectHost host) => switch (host) {
        SenseFfiConnectHost h => h.ffi,
        SenseTunnelConnectHost(inner: SenseFfiConnectHost h) => h.ffi,
        _ => null,
      };

  static SenseConnectController? find(String id) => _byId[id];

  /// The page closed. Sürüm 13 (#177 B-1): with [session], only when that session still owns
  /// the controller (an old page whose clean-up runs late leaves the new page's card alone).
  static void remove(String id, {Object? session}) {
    if (session != null && _session[id] != null && !_session.owns(id, session)) return;
    _session.drop(id);
    final c = _byId.remove(id);
    // Sürüm 13 (#180): a card closed into the logo goes with its page (no dot left behind).
    final card = c?.card;
    if (c != null && c.hidden && card != null) SenseDismissStack.find(id)?.clear(senseConnectCardName(card));
    c?.dispose();
  }

  /// A stock RustDesk box is about to show instead of a Sense card: counted and recorded.
  static void noteStockDialog(String type, {String? title}) {
    stockDialogs++;
    final kind = type.isEmpty ? (title ?? 'unknown') : type;
    senseUiEvent('dialog', {'kind': kind.replaceAll(RegExp(r'[^A-Za-z0-9_.\-]'), '_')});
  }
}

class SenseConnectLayer extends StatefulWidget {
  const SenseConnectLayer({super.key, required this.id, required this.controller, this.flowing = false});

  final String id;
  final SenseConnectController controller;

  /// Sürüm 13 (#177): the window's picture flows ([SenseConnectController.setFlowing]).
  final bool flowing;

  @override
  State<SenseConnectLayer> createState() => _SenseConnectLayerState();
}

class _SenseConnectLayerState extends State<SenseConnectLayer> {
  SenseConnectController get _c => widget.controller;

  @override
  void initState() {
    super.initState();
    _c.scope ??= widget.id;
    _c.addListener(_changed);
    _c.start();
    SenseSessionHub.registerConnect(widget.id, _c.onMessage, onConnecting: _c.showConnecting);
    _c.setFlowing(widget.flowing);
  }

  @override
  void didUpdateWidget(SenseConnectLayer old) {
    super.didUpdateWidget(old);
    if (!identical(old.controller, widget.controller)) {
      old.controller.removeListener(_changed);
      old.controller.stop();
      SenseSessionHub.unregisterConnect(old.id, old.controller.onMessage);
      _c.scope ??= widget.id;
      _c.addListener(_changed);
      _c.start();
      SenseSessionHub.registerConnect(widget.id, _c.onMessage, onConnecting: _c.showConnecting);
    }
    _c.setFlowing(widget.flowing);
  }

  @override
  void dispose() {
    _c.removeListener(_changed);
    _c.stop();
    SenseSessionHub.unregisterConnect(widget.id, _c.onMessage);
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final card = _c.card;
    if (card == null) return const SizedBox.shrink();
    // Sürüm 13 (#180): "×" / Esc fly the card into the window's logo; a click there brings it back.
    return SenseFlyToLogo(
      key: const ValueKey('sense-connect-flight'),
      scope: _c.scope ?? widget.id,
      hidden: _c.hidden,
      onEscape: _c.dismiss,
      builder: (context, s, to) => SenseConnectCardView(
          key: ValueKey('sense-connect-${senseConnectCardName(card)}'), controller: _c, shrink: s, shrinkTo: to),
    );
  }
}

/// Sizes of the card (prototype `.cstov`).
abstract final class SenseConnectLook {
  /// `.cstov .nc{width:380px}`; the inside is the width less the card's side padding.
  static const double cardWidth = 380;
  static double get innerWidth => cardWidth - 2 * SenseLayerLook.cardPadSide;

  /// `.csteps` gap 6, margin 8 0 2, 13 px marks.
  static const double stepGap = 6;
  static const double stepMark = 13;
  static const double buttonsTop = 8;
  static const double buttonGap = 8;
}

/// One card on its veil. Stateful for the field.
class SenseConnectCardView extends StatefulWidget {
  const SenseConnectCardView(
      {super.key, required this.controller, this.appear = 1, this.shrink = 0, this.shrinkTo = Offset.zero});

  final SenseConnectController controller;
  final double appear;

  /// Sürüm 13 (#180): 0..1 while the card flies into the logo at [shrinkTo].
  final double shrink;
  final Offset shrinkTo;

  @override
  State<SenseConnectCardView> createState() => _SenseConnectCardViewState();
}

class _SenseConnectCardViewState extends State<SenseConnectCardView> {
  final TextEditingController _field = TextEditingController();

  SenseConnectController get _c => widget.controller;

  @override
  void dispose() {
    _field.dispose();
    super.dispose();
  }

  String _offlineBody() {
    final seen = _c.panel?.lastSeenAt;
    if (seen == null || seen <= 0) return SenseConnectStrings.offlineBody;
    final at = DateTime.fromMillisecondsSinceEpoch(seen * 1000);
    return SenseConnectStrings.offlineBodySeen(SenseConnectStrings.seenAt(at, _c.now()));
  }

  /// RustDesk's own translation of a core message; the message itself where there is none.
  static String _stockText(String text) {
    try {
      return translate(text);
    } catch (_) {
      return text;
    }
  }

  /// S22: why a running camera connection went away; the same words as the ended card.
  static String? _droppedBody(String text) => switch (senseClassifyMessage('error', '', text)) {
        SenseMessageKind.hostEnded => SenseLayerStrings.reasonHost,
        SenseMessageKind.peerGone => SenseLayerStrings.reasonGone,
        _ => null,
      };

  void _submitPassword() {
    _c.submitPassword(_field.text);
    _field.clear();
  }

  void _submitCode() {
    _c.submitCode(_field.text);
    _field.clear();
  }

  @override
  Widget build(BuildContext context) {
    final card = _c.card!;
    final name = _c.host.peerName;
    final children = <Widget>[];
    Widget title(String t, Color color) => Text(t,
        textAlign: TextAlign.center,
        style: SenseTextStyles.of(size: SenseLayerLook.titleSize, weight: SenseFontWeight.bold, color: color));
    Widget sub(String t) => Text(t,
        textAlign: TextAlign.center,
        style: SenseTextStyles.of(size: SenseFontSize.hintLarge, color: SenseColors.textMuted, height: 1.5));
    Widget hint(String t) => Text(t,
        textAlign: TextAlign.center,
        style: SenseTextStyles.of(size: SenseFontSize.hintSmall, color: SenseColors.textDim));
    Widget errLine(String t) => Align(
          alignment: Alignment.centerLeft,
          child: Text(t, style: SenseTextStyles.of(size: SenseFontSize.hintLarge, color: SenseColors.dangerText)),
        );
    SenseButton btn(String key, String label, VoidCallback? f, {bool primary = false}) => SenseButton(
        key: Key('sense-connect-$key'),
        label: label,
        onPressed: f,
        kind: primary ? SenseButtonKind.primary : SenseButtonKind.normal);
    final close = btn('close', SenseConnectStrings.close, _c.close);
    // Sürüm 13 (#177 B6): disabled while a try is on its way.
    final retry = btn('retry', SenseConnectStrings.retry, _c.retrying ? null : _c.retryNow, primary: true);
    List<Widget> buttons = const [];
    final what = switch (_c.kind) {
      SenseConnectKind.screen => name,
      SenseConnectKind.file => '${SenseConnectStrings.kindFile} · $name',
      SenseConnectKind.terminal => '${SenseConnectStrings.kindTerminal} · $name',
      SenseConnectKind.tunnel => '${SenseConnectStrings.kindTunnel} · $name',
      SenseConnectKind.camera => '${SenseConnectStrings.kindCamera} · $name',
    };

    switch (card) {
      case SenseConnectCard.connecting:
      case SenseConnectCard.waitingAccept:
        children
          ..add(title(SenseConnectStrings.connectingTitle, SenseColors.text))
          ..add(sub(what))
          ..add(_Steps(step: _c.step, accept: card == SenseConnectCard.waitingAccept));
        buttons = [btn('cancel', SenseConnectStrings.cancel, _c.close)];
      case SenseConnectCard.busy:
        final since = _c.busySince;
        final held = since == null ? null : _c.now().millisecondsSinceEpoch ~/ 1000 - since;
        final minutes = held == null ? null : (held < 0 ? 0 : held) ~/ 60;
        children
          ..add(title(SenseConnectStrings.busyTitle, SenseColors.warn))
          ..add(sub(SenseConnectStrings.busyBodyDetail(name, by: _c.panel?.busyBy, minutes: minutes)))
          ..add(hint(SenseConnectStrings.busyHint));
        buttons = [btn('later', SenseConnectStrings.later, _c.close), retry];
      case SenseConnectCard.offline:
      case SenseConnectCard.notFound:
        children
          ..add(title(SenseConnectStrings.offlineTitle, SenseColors.warn))
          ..add(sub(card == SenseConnectCard.offline ? _offlineBody() : SenseConnectStrings.notFoundBody));
        buttons = [close, retry];
      case SenseConnectCard.password:
      case SenseConnectCard.passwordWrong:
        final wrongPw = card == SenseConnectCard.passwordWrong;
        children
          ..add(title(wrongPw ? SenseConnectStrings.passwordWrongTitle : SenseConnectStrings.passwordTitle,
              wrongPw ? SenseColors.dangerText : SenseColors.text))
          ..add(sub(wrongPw ? SenseConnectStrings.passwordWrongBody(name) : SenseConnectStrings.passwordBody(name)))
          ..add(SenseDialogField(
              key: const Key('sense-connect-field'),
              controller: _field,
              hint: SenseConnectStrings.passwordHint,
              obscure: true,
              autofocus: true,
              error: wrongPw,
              onSubmitted: (_) => _submitPassword()));
        if (wrongPw) children.add(errLine(SenseConnectStrings.passwordWrongLine));
        children.add(Align(
          alignment: Alignment.centerLeft,
          child: SenseDialogCheck(
              key: const Key('sense-connect-remember'),
              label: isMobile ? SenseConnectStrings.rememberPasswordPhone : SenseConnectStrings.rememberPassword,
              value: _c.remember,
              onChanged: _c.setRemember),
        ));
        buttons = [
          btn('give-up', SenseConnectStrings.giveUp, _c.close),
          btn('connect', SenseConnectStrings.connect, _submitPassword, primary: true),
        ];
      case SenseConnectCard.otp:
      case SenseConnectCard.otpWrong:
        final wrongCode = card == SenseConnectCard.otpWrong;
        children
          ..add(title(SenseConnectStrings.otpTitle, wrongCode ? SenseColors.dangerText : SenseColors.text))
          ..add(sub(SenseConnectStrings.otpBody))
          ..add(SenseDialogField(
              key: const Key('sense-connect-field'),
              controller: _field,
              hint: SenseConnectStrings.otpHint,
              autofocus: true,
              error: wrongCode,
              maxLength: 7,
              keyboardType: TextInputType.number,
              onSubmitted: (_) => _submitCode()));
        if (wrongCode) children.add(errLine(SenseConnectStrings.otpWrongLine));
        if (_c.host.trustAvailable) {
          children.add(Align(
            alignment: Alignment.centerLeft,
            child: SenseDialogCheck(
                key: const Key('sense-connect-trust'),
                label: SenseConnectStrings.trustDevice,
                value: _c.trust,
                onChanged: _c.setTrust),
          ));
        }
        buttons = [
          btn('give-up', SenseConnectStrings.giveUp, _c.close),
          btn('verify', SenseConnectStrings.verify, _submitCode, primary: true),
        ];
      case SenseConnectCard.denied:
        children
          ..add(title(SenseConnectStrings.deniedTitle, SenseColors.dangerText))
          ..add(sub(SenseConnectStrings.deniedBody));
        buttons = [close, retry];
      case SenseConnectCard.noPermission:
        children
          ..add(title(SenseConnectStrings.noPermissionTitle, SenseColors.dangerText))
          ..add(sub(senseNoPermissionBody(_c.kind, name, policy: _c.policyOff)));
        buttons = [close, if (_c.policyClosed) retry];
      case SenseConnectCard.timeout:
        children
          ..add(title(SenseConnectStrings.timeoutTitle, SenseColors.dangerText))
          ..add(sub(SenseConnectStrings.timeoutBody(name)));
        buttons = [close, retry];
      case SenseConnectCard.network:
        children
          ..add(title(SenseConnectStrings.networkTitle, SenseColors.dangerText))
          ..add(sub(SenseConnectStrings.networkBody));
        buttons = [close, retry];
      case SenseConnectCard.failed:
        children
          ..add(title(SenseConnectStrings.failedTitle, SenseColors.dangerText))
          ..add(sub(SenseConnectStrings.failedBody));
        buttons = [close, retry];
      case SenseConnectCard.refused:
        // Sürüm 14: retrying does not help until the panel or the sign-in changed; only Kapat.
        // S22: an outdated proof is renewed, so there it does.
        final r = _c.refused ?? (code: '', local: false);
        final (head, body) = SenseConnectStrings.refused(r.code, local: r.local, name: name);
        children
          ..add(title(head, SenseColors.dangerText))
          ..add(sub(body));
        if (r.code.isNotEmpty) children.add(hint(SenseConnectStrings.refusedCode(r.code)));
        buttons = [close, if (!r.local && r.code == 'actor_invalid') retry];
      case SenseConnectCard.relay:
        final relayFirst = _c.relayFirst;
        VoidCallback? go(bool relay) => _c.retrying ? null : () => _c.retryNow(relay: relay);
        children
          ..add(title(SenseConnectStrings.failedTitle, SenseColors.warn))
          ..add(sub(SenseConnectStrings.relayBody));
        buttons = [
          close,
          btn('retry', SenseConnectStrings.retry, go(false), primary: !relayFirst),
          btn('relay', SenseConnectStrings.viaRelay, go(true), primary: relayFirst),
        ];
      case SenseConnectCard.error:
        children
          ..add(title(_c.dropped ? SenseLayerStrings.lostTitle : SenseConnectStrings.failedTitle, SenseColors.dangerText))
          ..add(sub((_c.dropped ? _droppedBody(_c.message) : null) ??
              SenseConnectStrings.errorBody(_c.message) ??
              _stockText(_c.message)));
        buttons = [close, retry];
      case SenseConnectCard.security:
        children
          ..add(title(SenseConnectStrings.securityTitle, SenseColors.dangerText))
          ..add(sub(_stockText(_c.message)));
        buttons = [close];
      case SenseConnectCard.sessions:
        children
          ..add(title(SenseConnectStrings.sessionsTitle, SenseColors.text))
          ..add(sub(SenseConnectStrings.sessionsBody))
          ..add(SenseDialogChoices(
              labels: [for (final s in _c.sessions) s.name],
              selected: _c.chosenSession,
              onSelected: _c.chooseSession));
        buttons = [
          btn('cancel', SenseConnectStrings.cancel, _c.close),
          btn('connect', SenseConnectStrings.connect, _c.submitSession, primary: true),
        ];
    }
    final retryIn = _c.retryIn;
    if (retryIn != null) children.add(hint(SenseConnectStrings.retryIn(retryIn)));

    final breathe = card == SenseConnectCard.connecting || card == SenseConnectCard.waitingAccept;
    const mark = Padding(
      padding: EdgeInsets.only(bottom: SenseLayerLook.logoGap),
      child: SenseMark(width: SenseLayerLook.logoWidth, height: SenseLayerLook.logoHeight),
    );
    return SenseLayerVeil(
      blur: SenseLayerLook.weakBlur,
      brightness: SenseLayerLook.weakBrightness,
      appear: widget.appear,
      shrink: widget.shrink,
      shrinkTo: widget.shrinkTo,
      // Sürüm 13 (#177, #180): "×" on every card flies it into the logo; the connection stays.
      child: SenseLayerCard(
          onClose: _c.dismissible ? _c.dismiss : null,
          children: [
        breathe ? SenseBreathe(spec: SenseMotion.breathe, child: mark) : mark,
        SizedBox(
          width: SenseConnectLook.innerWidth,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (var i = 0; i < children.length; i++) ...[
                if (i > 0) const SizedBox(height: SenseLayerLook.cardGap),
                children[i],
              ],
              Padding(
                padding: const EdgeInsets.only(top: SenseConnectLook.buttonsTop),
                child: Wrap(
                  alignment: WrapAlignment.center,
                  spacing: SenseConnectLook.buttonGap,
                  runSpacing: SenseConnectLook.buttonGap,
                  children: buttons,
                ),
              ),
            ],
          ),
        ),
      ]),
    );
  }
}

/// The three steps of "Bağlanılıyor" (`.csteps`): done ✓ green, current spinner white, next dot.
class _Steps extends StatelessWidget {
  const _Steps({required this.step, required this.accept});

  final int step;

  /// The second step waits for the person at the Host.
  final bool accept;

  @override
  Widget build(BuildContext context) {
    final labels = [
      SenseConnectStrings.stepFind,
      accept ? SenseConnectStrings.stepAccept : SenseConnectStrings.stepLink,
      SenseConnectStrings.stepImage,
    ];
    final int current = accept && step < 1 ? 1 : (step < 0 ? 0 : (step > 2 ? 2 : step));
    return Padding(
      padding: const EdgeInsets.only(top: 2, bottom: 2),
      child: Align(
        alignment: Alignment.centerLeft,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            for (var i = 0; i < labels.length; i++) ...[
              if (i > 0) const SizedBox(height: SenseConnectLook.stepGap),
              Row(mainAxisSize: MainAxisSize.min, children: [
                SizedBox(
                  width: SenseConnectLook.stepMark,
                  height: SenseConnectLook.stepMark,
                  child: Center(
                    child: i < current
                        ? const SenseGlyph(SenseGlyphKind.check, size: SenseFontSize.hint, color: SenseColors.ok)
                        : i == current
                            ? const SenseSpinner(size: SenseConnectLook.stepMark - 2)
                            : Text('·', style: SenseTextStyles.of(size: SenseFontSize.hint, color: SenseColors.textDim)),
                  ),
                ),
                const SizedBox(width: 8),
                Text(labels[i],
                    key: Key('sense-connect-step-$i'),
                    style: SenseTextStyles.of(
                        size: SenseFontSize.bodySmall,
                        color: i < current
                            ? SenseColors.ok
                            : i == current
                                ? SenseColors.text
                                : SenseColors.textDim)),
              ]),
            ],
          ],
        ),
      ),
    );
  }
}
