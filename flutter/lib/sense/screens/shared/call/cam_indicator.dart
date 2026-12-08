// Sense Remote: the Host's own camera is never a secret (YH H3 Sürüm 14, G-D2; workshop
// CLAUDE.md: bağlantı penceresi gizlenmez). While it is on, the Host card carries the row
// "Kameran açık · Sense Department seni görüyor" with "Kamerayı kapat" (`.hcam`,
// `.ks-camon`; Sürüm 15 #196: the pill beside the card is gone with the tiles' column —
// the row is in the card above the stage and cannot be hidden). The icon's camera ring is
// in [SenseHostIcon].

import 'package:flutter/material.dart';

import '../../../sense.dart';
import '../../../strings/call.dart';
import 'call_hub.dart';
import 'data/cam_state.dart';

abstract final class SenseCamIndicatorSize {
  static const double dot = 9;
}

/// The Host's camera is on (picture goes to the Controller).
bool senseHostCamOn(SenseCallHub hub) => hub.running && hub.state.video && hub.state.me == SenseCamStatus.on;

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
