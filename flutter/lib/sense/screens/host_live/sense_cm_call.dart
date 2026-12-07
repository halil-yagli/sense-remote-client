// Sense Remote: the video call beside the Host card (YH H4 Sürüm 14, G-D1 G-D2, V2;
// prototype P14 Host görünümü). During a video call the card's window is wider
// ([kSenseCmPanelSize] + [kSenseCmCallColumn]); the column on the side away from the
// icon's corner holds the red "Kameran açık" pill (cannot be hidden) and the movable
// tiles (the Host's own camera small, the Controller large). The CM window is left out
// of screen capture (#109): the Controller does not see them.
//
// Öneri uygulandı (2026-12-07): when the card goes back to the icon the tiles go with it
// (the icon window keeps its logo-shaped click region, #4); the icon then carries the red
// camera ring while the camera is on (H3), and the call goes on.

import 'package:flutter/material.dart';

import '../../sense.dart';
import '../../strings/chat.dart';
import '../shared/call/call_hub.dart';
import '../shared/call/call_tiles.dart';
import '../shared/call/cam_indicator.dart';
import 'sense_cm_geometry.dart';

/// The column is wanted: this hub draws tiles now.
bool senseCmCallColumnWanted(SenseCallHub hub) => hub.owner && hub.running && hub.state.video;

class SenseCmCallBeside extends StatelessWidget {
  const SenseCmCallBeside({
    super.key,
    required this.hub,
    required this.card,
    required this.columnLeft,
    this.picture,
  });

  final SenseCallHub hub;
  final Widget card;

  /// The icon sits in a right corner: the column is left of the card.
  final bool columnLeft;
  final SenseCallPicture? picture;

  /// Pill height (up to three lines with "mikrofon açık") + gap: the tiles start below the pill.
  static const double pillReserve = 60;

  @override
  Widget build(BuildContext context) {
    final column = SizedBox(
      key: const Key('sense-cm-call-column'),
      width: kSenseCmCallColumn,
      child: Stack(children: [
        Positioned.fill(
          child: SenseCallTiles(
            hub: hub,
            peerName: SenseChatLabels.host.peer,
            top: pillReserve,
            picture: picture,
          ),
        ),
        Positioned(
          left: SenseSizes.callTileGap,
          right: SenseSizes.callTileGap,
          top: SenseSizes.callTileGap,
          child: Center(child: SenseCamOnPill(hub: hub)),
        ),
      ]),
    );
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: columnLeft ? [column, Expanded(child: card)] : [Expanded(child: card), column],
    );
  }
}
