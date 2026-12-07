// Sense Remote: the Host's own camera is never a secret (YH H3 Sürüm 14, G-D2; workshop
// CLAUDE.md: bağlantı penceresi gizlenmez). While it is on: the red pill "Kameran açık ·
// Sense Department seni görüyor" (prototype `.p14ind`, cannot be hidden) and, in the Host
// card, the row "Kameran açık" with "Kamerayı kapat" (`.hcam`). The icon's camera ring is
// in [SenseHostIcon].

import 'package:flutter/material.dart';

import '../../../sense.dart';
import '../../../strings/call.dart';
import 'call_hub.dart';
import 'data/cam_state.dart';

abstract final class SenseCamIndicatorSize {
  static const EdgeInsets pillPadding = EdgeInsets.symmetric(horizontal: 14, vertical: 6);
  static const double dot = 9;
  static const double gap = 8;
  static const double frameOpacity = 0.55;
  static const double fillOpacity = 0.95;
}

/// The Host's camera is on (picture goes to the Controller).
bool senseHostCamOn(SenseCallHub hub) => hub.running && hub.state.video && hub.state.me == SenseCamStatus.on;

/// `.p14ind`: red frame, blinking red dot. Not pressable, no ×.
class SenseCamOnPill extends StatelessWidget {
  const SenseCamOnPill({super.key, required this.hub});

  final SenseCallHub hub;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: hub,
      builder: (context, _) {
        if (!senseHostCamOn(hub)) return const SizedBox.shrink();
        final tail = '${SenseCallStrings.seesYou}${hub.micOn ? ' · ${SenseCallStrings.micAlsoOn}' : ''}';
        return Semantics(
          container: true,
          liveRegion: true,
          label: '${SenseCallStrings.camOnHost} · $tail',
          child: IgnorePointer(
            child: Container(
              key: const Key('sense-cam-on-pill'),
              padding: SenseCamIndicatorSize.pillPadding,
              decoration: BoxDecoration(
                color: SenseColors.surface.withOpacity(SenseCamIndicatorSize.fillOpacity),
                border: Border.all(color: SenseColors.hot.withOpacity(SenseCamIndicatorSize.frameOpacity)),
                borderRadius: BorderRadius.circular(SenseRadii.categoryLarge),
              ),
              child: ExcludeSemantics(
                // Two lines: the column beside the Host card is one tile wide, the
                // sentence must be read whole (G-D2), never cut.
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  const SenseStatusDot(color: SenseColors.hot, size: SenseCamIndicatorSize.dot, blinking: true),
                  const SizedBox(width: SenseCamIndicatorSize.gap),
                  Flexible(
                    child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(SenseCallStrings.camOnHost,
                          style: SenseTextStyles.of(size: SenseFontSize.bodySmall, weight: SenseFontWeight.bold)),
                      Text(tail,
                          style: SenseTextStyles.of(size: SenseFontSize.hint, color: SenseColors.textMuted)),
                    ]),
                  ),
                ]),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// `.hcam`: inside the green "bağlı" box of the Host card during a video call.
class SenseHostCamRow extends StatelessWidget {
  const SenseHostCamRow({super.key, required this.hub});

  final SenseCallHub hub;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: hub,
      builder: (context, _) {
        if (!hub.running || !hub.state.video) return const SizedBox.shrink();
        final on = senseHostCamOn(hub);
        final s = hub.state;
        final line = on
            ? SenseCallStrings.seesYou
            : s.me == SenseCamStatus.blocked
                ? SenseCallStrings.blockedHost
                : s.me == SenseCamStatus.off
                    ? SenseCallStrings.notSeen
                    : (senseTileLook(s, own: true).title ?? SenseCallStrings.notSeen);
        return Container(
          key: const Key('sense-host-cam-row'),
          margin: const EdgeInsets.only(top: 8),
          padding: const EdgeInsets.only(top: 8),
          decoration: const BoxDecoration(border: Border(top: BorderSide(color: SenseColors.line))),
          child: Row(children: [
            SenseStatusDot(color: on ? SenseColors.hot : SenseColors.lineStrong, size: SenseCamIndicatorSize.dot, blinking: on),
            const SizedBox(width: 9),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                Text(on ? SenseCallStrings.camOnHost : SenseCallStrings.camOffHost,
                    key: const Key('sense-host-cam-title'),
                    style: SenseTextStyles.of(size: SenseFontSize.hintLarge, weight: SenseFontWeight.bold)),
                Text(line, style: SenseTextStyles.of(size: SenseFontSize.hintSmall, color: SenseColors.textMuted)),
              ]),
            ),
            if (on)
              SenseButton(
                key: const Key('sense-host-cam-off'),
                label: SenseCallStrings.turnOff,
                size: SenseButtonSize.small,
                onPressed: hub.stopCamera,
              ),
          ]),
        );
      },
    );
  }
}
