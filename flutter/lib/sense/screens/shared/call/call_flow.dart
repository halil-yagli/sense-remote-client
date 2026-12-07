// Sense Remote: ringing of a call (YH O11 G-A1…G-A4, V3; prototype P14 `p14Dial`,
// `p14CardInfo`). Follows the chat's call phase:
//  - calling 30 sn without an answer → the call is ended here, "Cevap yok" card and one
//    line in the chat (V3);
//  - calling → idle that this side did not end → "Arama reddedildi" card;
//  - incoming → idle that this side did not answer → "Cevapsız arama" line;
//  - active → idle → "Görüşme bitti · 01:35" line.
// Lines live in the chat's memory and go with it (#56). [onIncoming] rings and notifies
// (G-A4, zil yerelde: `sense.call-ring` yok).

import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../../strings/call.dart';
import '../chat/chat_controller.dart';
import 'data/cam_state.dart';

enum SenseRingOutcome { none, noAnswer, declined }

class SenseCallFlow extends ChangeNotifier {
  SenseCallFlow({
    required this.chat,
    this.onIncoming,
    this.timeout = const Duration(seconds: 30),
    this.noAnswerHold = const Duration(seconds: 9),
    this.declinedHold = const Duration(seconds: 4),
  }) {
    _phase = chat.phase;
    chat.addListener(_onChat);
    if (_ringing) _startRing();
  }

  final SenseChatController chat;

  /// An incoming call began (ring + notification).
  final VoidCallback? onIncoming;

  /// G-A2: 30 sn.
  final Duration timeout;

  /// How long the "Cevap yok" / "Arama reddedildi" cards stay (prototype 9 / 4 sn).
  final Duration noAnswerHold;
  final Duration declinedHold;

  late SenseCallPhase _phase;
  DateTime? _ringStart;
  DateTime? _activeSince;
  SenseRingOutcome _outcome = SenseRingOutcome.none;
  Timer? _tick;
  Timer? _clear;
  bool _disposed = false;

  SenseCallPhase get phase => chat.phase;
  SenseRingOutcome get outcome => _outcome;

  /// Seconds left of the 30 (the card's bar and "· 24 sn").
  int get secondsLeft {
    final s = _ringStart;
    if (s == null) return timeout.inSeconds;
    final left = timeout - chat.now().difference(s);
    return left.isNegative ? 0 : (left.inMilliseconds / 1000).ceil();
  }

  double get fractionLeft => timeout.inSeconds == 0 ? 0 : secondsLeft / timeout.inSeconds;

  bool get _ringing => _phase == SenseCallPhase.calling || _phase == SenseCallPhase.incoming;

  void _onChat() {
    final next = chat.phase;
    if (next == _phase) {
      return;
    }
    final prev = _phase;
    _phase = next;
    final clock = _clock(chat.now());
    if (next == SenseCallPhase.idle) {
      _stopRing();
      if (prev == SenseCallPhase.calling && !chat.endedHere) {
        _show(SenseRingOutcome.declined, declinedHold);
      } else if (prev == SenseCallPhase.incoming && !chat.endedHere) {
        chat.addNote(SenseCallStrings.noteMissed(clock));
      } else if (prev == SenseCallPhase.active) {
        final since = _activeSince;
        if (since != null) chat.addNote(SenseCallStrings.noteEnded(senseCallMmss(chat.now().difference(since))));
      }
      _activeSince = null;
    } else if (next == SenseCallPhase.active) {
      _stopRing();
      _outcome = SenseRingOutcome.none;
      _activeSince = chat.now();
    } else if (_ringing) {
      _outcome = SenseRingOutcome.none;
      _startRing();
      if (next == SenseCallPhase.incoming) onIncoming?.call();
    }
    _changed();
  }

  void _startRing() {
    _ringStart = chat.now();
    _tick?.cancel();
    _tick = Timer.periodic(const Duration(seconds: 1), (_) => _onTick());
  }

  void _stopRing() {
    _tick?.cancel();
    _tick = null;
    _ringStart = null;
  }

  void _onTick() {
    if (_phase == SenseCallPhase.calling && secondsLeft <= 0) {
      // V3: nobody answered — ended here, one line in the chat.
      chat.addNote(SenseCallStrings.noteNoAnswer(_clock(chat.now())));
      _phase = SenseCallPhase.idle;
      _stopRing();
      _show(SenseRingOutcome.noAnswer, noAnswerHold);
      unawaited(chat.endCall());
      return;
    }
    _changed();
  }

  void _show(SenseRingOutcome o, Duration hold) {
    _outcome = o;
    _clear?.cancel();
    _clear = Timer(hold, close);
    _changed();
  }

  /// "Kapat" of the card.
  void close() {
    _clear?.cancel();
    _clear = null;
    if (_outcome == SenseRingOutcome.none) return;
    _outcome = SenseRingOutcome.none;
    _changed();
  }

  /// "Tekrar ara".
  Future<void> again() async {
    close();
    await chat.startCall();
  }

  static String _clock(DateTime t) =>
      '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    chat.removeListener(_onChat);
    _tick?.cancel();
    _clear?.cancel();
    super.dispose();
  }
}
