// Sense Remote: the ringing card at the top centre (prototype P14 `.p14ring`; YH O11
// G-A1 G-A2): the caller sees "… aranıyor" with the 30 sn bar and İptal; the other side
// "… görüntülü arıyor" (or "sesli", G-A1) with Reddet / Kabul et; afterwards "Cevap yok"
// (Kapat / Tekrar ara) or "Arama reddedildi" (Kapat), orange. One card, not a popup: the
// one-popup rule (T7) is not touched.

import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../sense.dart';
import '../../../strings/call.dart';
import '../chat/chat_controller.dart';
import 'call_flow.dart';

abstract final class SenseCallCardSize {
  static const double minWidth = 370;
  static const double maxWidthShare = 0.92;
  static const EdgeInsets padding = EdgeInsets.symmetric(horizontal: 14, vertical: 12);
  static const double logoWidth = 30;
  static const double logoHeight = 27;
  static const double gap = 12;
  static const double bar = 3;
  static const double barGap = 10;
  static const double buttonGap = 6;
  static const double frameOpacity = 0.4;
  static const double warnFrameOpacity = 0.55;
  static const double fillOpacity = 0.97;
  static const double shadowOpacity = 0.7;
}

class SenseCallCard extends StatelessWidget {
  const SenseCallCard({
    super.key,
    required this.flow,
    required this.peerName,
    required this.video,
    this.ringInChat = false,
  });

  final SenseCallFlow flow;

  /// "Sahadaki kişi" (Controller) / "Sense Department" (Host).
  final String peerName;

  /// The call carries video (both sides v14 and the core ready, G-A1).
  final bool video;

  /// Sürüm 15 (#196 A): the open chat shows this ringing in its stage; the card then only
  /// shows what follows ("Cevap yok", "Arama reddedildi").
  final bool ringInChat;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: flow,
      builder: (context, _) {
        final c = _content();
        if (c == null) return const SizedBox.shrink(key: Key('sense-call-card-none'));
        final width = MediaQuery.maybeSizeOf(context)?.width ?? SenseCallCardSize.minWidth;
        return Semantics(
          container: true,
          liveRegion: true,
          label: c.title,
          child: SizedBox(
            width: math.min(SenseCallCardSize.minWidth, width * SenseCallCardSize.maxWidthShare),
            child: Container(
                key: Key('sense-call-card-${c.kind}'),
                padding: SenseCallCardSize.padding,
                decoration: BoxDecoration(
                  color: SenseColors.surface.withOpacity(SenseCallCardSize.fillOpacity),
                  border: Border.all(
                    color: c.warn
                        ? SenseColors.warn.withOpacity(SenseCallCardSize.warnFrameOpacity)
                        : SenseColors.ok.withOpacity(SenseCallCardSize.frameOpacity),
                  ),
                  borderRadius: BorderRadius.circular(SenseRadii.popup + 2),
                  boxShadow: [
                    BoxShadow(
                      color: SenseColors.bg.withOpacity(SenseCallCardSize.shadowOpacity),
                      offset: const Offset(0, 18),
                      blurRadius: 50,
                    ),
                  ],
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(children: [
                      const SenseBreathe(
                        child: SenseMark(
                            width: SenseCallCardSize.logoWidth, height: SenseCallCardSize.logoHeight),
                      ),
                      const SizedBox(width: SenseCallCardSize.gap),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(c.title,
                                key: const Key('sense-call-card-title'),
                                style: SenseTextStyles.of(
                                    size: SenseFontSize.categoryTitle, weight: SenseFontWeight.bold)),
                            Text(c.line,
                                key: const Key('sense-call-card-line'),
                                style: SenseTextStyles.of(size: SenseFontSize.hint, color: SenseColors.textMuted)),
                          ],
                        ),
                      ),
                    ]),
                    if (c.bar) ...[
                      const SizedBox(height: SenseCallCardSize.barGap),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(SenseCallCardSize.bar),
                        child: Container(
                          height: SenseCallCardSize.bar,
                          color: SenseColors.raised,
                          alignment: Alignment.centerLeft,
                          child: FractionallySizedBox(
                            key: const Key('sense-call-card-bar'),
                            widthFactor: flow.fractionLeft.clamp(0.0, 1.0),
                            heightFactor: 1,
                            child: const ColoredBox(color: SenseColors.ok),
                          ),
                        ),
                      ),
                    ],
                    const SizedBox(height: SenseCallCardSize.barGap),
                    Row(mainAxisAlignment: MainAxisAlignment.end, children: [
                      for (var i = 0; i < c.buttons.length; i++) ...[
                        if (i > 0) const SizedBox(width: SenseCallCardSize.buttonGap),
                        c.buttons[i],
                      ],
                    ]),
                  ],
                ),
              ),
          ),
        );
      },
    );
  }

  _CardContent? _content() {
    final kind = video ? SenseCallStrings.video : SenseCallStrings.voice;
    final chat = flow.chat;
    switch (flow.outcome) {
      case SenseRingOutcome.noAnswer:
        return _CardContent(
          kind: 'noanswer',
          title: SenseCallStrings.noAnswer,
          line: SenseCallStrings.noAnswerLine(peerName),
          warn: true,
          buttons: [
            SenseButton(key: const Key('sense-call-card-close'), label: SenseCallStrings.close, onPressed: flow.close),
            SenseButton(
                key: const Key('sense-call-card-again'),
                label: SenseCallStrings.again,
                kind: SenseButtonKind.on,
                onPressed: flow.again),
          ],
        );
      case SenseRingOutcome.declined:
        return _CardContent(
          kind: 'declined',
          title: SenseCallStrings.declined,
          line: SenseCallStrings.declinedLine(peerName),
          warn: true,
          buttons: [
            SenseButton(key: const Key('sense-call-card-close'), label: SenseCallStrings.close, onPressed: flow.close),
          ],
        );
      case SenseRingOutcome.none:
        break;
    }
    if (ringInChat) return null;
    switch (flow.phase) {
      case SenseCallPhase.calling:
        return _CardContent(
          kind: 'calling',
          title: SenseCallStrings.calling(peerName),
          line: SenseCallStrings.callingLine(kind, flow.secondsLeft),
          bar: true,
          buttons: [
            SenseButton(key: const Key('sense-call-card-cancel'), label: SenseCallStrings.cancel, onPressed: chat.endCall),
          ],
        );
      case SenseCallPhase.incoming:
        return _CardContent(
          kind: 'incoming',
          title: SenseCallStrings.incoming(peerName, kind),
          line: SenseCallStrings.incomingLine(video: video, seconds: flow.secondsLeft),
          bar: true,
          buttons: [
            SenseButton(key: const Key('sense-call-card-reject'), label: SenseCallStrings.reject, onPressed: chat.endCall),
            SenseButton(
                key: const Key('sense-call-card-accept'),
                label: SenseCallStrings.accept,
                kind: SenseButtonKind.on,
                onPressed: chat.startCall),
          ],
        );
      case SenseCallPhase.idle:
      case SenseCallPhase.active:
        return null;
    }
  }
}

class _CardContent {
  const _CardContent({
    required this.kind,
    required this.title,
    required this.line,
    required this.buttons,
    this.warn = false,
    this.bar = false,
  });

  final String kind;
  final String title;
  final String line;
  final List<Widget> buttons;
  final bool warn;
  final bool bar;
}
