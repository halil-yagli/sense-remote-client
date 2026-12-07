// Sense Remote (Sürüm 14, KG, O22): what sits around the camera picture, as in the prototype
// ("Kamerayı görüntüle", `.cchip`, `.cbar`, P14CS states): the chips on the picture, the bar
// under it (camera choice, hint, Görüntü al, Ekrana dön) and the notice that stands in for the
// picture when there is none (permission off, no camera, camera in use). Pure widgets.
import 'package:flutter/material.dart';

import '../../components/button.dart';
import '../../components/segment.dart';
import '../../components/sense_mark.dart';
import '../../strings/camera.dart';
import '../../strings/session.dart';
import '../../tokens/sense_tokens.dart';
import '../../tokens/theme.dart';
import 'sense_camera_bar.dart';

/// Pill on the picture (`.cchip`): a dark glass pill with an optional green dot.
class SenseCameraChip extends StatelessWidget {
  const SenseCameraChip({super.key, required this.label, this.dot = false});

  final String label;
  final bool dot;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
      decoration: BoxDecoration(
        color: SenseColors.bg.withOpacity(0.68),
        border: Border.all(color: SenseColors.line),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        if (dot) ...[
          Container(
            width: 7,
            height: 7,
            decoration: const BoxDecoration(color: SenseColors.ok, shape: BoxShape.circle),
          ),
          const SizedBox(width: 8),
        ],
        Flexible(
          child: Text(label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: SenseTextStyles.of(size: SenseFontSize.hintLarge, color: SenseColors.textSecondary)),
        ),
      ]),
    );
  }
}

/// The two chips over the picture: which camera (left) and its picture size and rate (right).
class SenseCameraChips extends StatelessWidget {
  const SenseCameraChips({super.key, required this.state});

  final SenseCameraBarState state;

  @override
  Widget build(BuildContext context) {
    final res = state.sizeChip;
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 0),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Expanded(
          child: Align(
            alignment: Alignment.centerLeft,
            child: SenseCameraChip(
              key: const ValueKey('sense-camera-chip-name'),
              label: SenseCameraStrings.viewChip(state.cameraLabel(state.current)),
              dot: true,
            ),
          ),
        ),
        const SizedBox(width: 10),
        if (res != null) SenseCameraChip(key: const ValueKey('sense-camera-chip-size'), label: res),
      ]),
    );
  }
}

/// The bar under the picture (`.cbar`): camera choice (more than one camera), hint, Görüntü al,
/// Ekrana dön.
class SenseCameraControls extends StatelessWidget {
  const SenseCameraControls({
    super.key,
    required this.state,
    required this.onPick,
    required this.onTake,
    required this.onBack,
  });

  final SenseCameraBarState state;
  final ValueChanged<int>? onPick;

  /// Null = no picture to take yet (button faded).
  final VoidCallback? onTake;
  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) {
    final s = state;
    return Container(
      key: const ValueKey('sense-camera-controls'),
      height: SenseSizes.sessionToolbarHeight,
      padding: const EdgeInsets.symmetric(horizontal: 14),
      decoration: const BoxDecoration(
        color: SenseColors.bg,
        border: Border(top: BorderSide(color: SenseColors.line)),
      ),
      child: Row(children: [
        if (s.showChoice) ...[
          Flexible(
            flex: 0,
            child: ConstrainedBox(
              key: const ValueKey('sense-camera-choice'),
              constraints: const BoxConstraints(maxWidth: 520),
              // The segment fills any height it is given; IntrinsicHeight keeps it at the
              // height of a normal button instead of the whole bar.
              child: IntrinsicHeight(
                child: SenseSegment<int>(
                  expand: false,
                  semanticLabel: SenseSessionStrings.cameraWindow,
                  options: [
                    for (var i = 0; i < s.cameras; i++) SenseSegmentOption(value: i, label: s.cameraLabel(i)),
                  ],
                  value: s.current,
                  onChanged: onPick,
                ),
              ),
            ),
          ),
          const SizedBox(width: 10),
        ],
        Expanded(
          child: Text(
              s.shownProblem == SenseCameraProblem.noAuth ? SenseCameraStrings.hintNoAuth : SenseCameraStrings.hint,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: SenseTextStyles.of(size: SenseFontSize.hint, color: SenseColors.textMuted)),
        ),
        const SizedBox(width: 10),
        SenseButton(
          key: const ValueKey('sense-camera-take'),
          label: SenseCameraStrings.takePicture,
          tooltip: SenseCameraStrings.takePictureTooltip,
          size: SenseButtonSize.small,
          onPressed: onTake,
        ),
        const SizedBox(width: 8),
        SenseButton(
          key: const ValueKey('sense-camera-back'),
          label: SenseCameraStrings.backToScreen,
          tooltip: SenseCameraStrings.backToScreenTooltip,
          size: SenseButtonSize.small,
          kind: SenseButtonKind.primary,
          onPressed: onBack,
        ),
      ]),
    );
  }
}

/// Stands in for the picture when there is none (prototype `.p14cst`): mark, title, one
/// sentence, "Yeniden dene" and "Ekrana dön".
class SenseCameraNotice extends StatelessWidget {
  const SenseCameraNotice({super.key, required this.problem, required this.onRetry, required this.onBack});

  final SenseCameraProblem problem;
  final VoidCallback? onRetry;
  final VoidCallback onBack;

  static (String, String) textOf(SenseCameraProblem p) => switch (p) {
        SenseCameraProblem.noAuth => (SenseCameraStrings.noAuthTitle, SenseCameraStrings.noAuthBody),
        SenseCameraProblem.noCamera => (SenseCameraStrings.noCameraTitle, SenseCameraStrings.noCameraBody),
        SenseCameraProblem.busy => (SenseCameraStrings.busyTitle, SenseCameraStrings.busyBody),
        SenseCameraProblem.denied => (SenseCameraStrings.deniedTitle, SenseCameraStrings.deniedBody),
        SenseCameraProblem.none => ('', ''),
      };

  @override
  Widget build(BuildContext context) {
    final (title, body) = textOf(problem);
    return Container(
      key: const ValueKey('sense-camera-notice'),
      alignment: Alignment.center,
      padding: const EdgeInsets.all(20),
      decoration: const BoxDecoration(
        gradient: RadialGradient(
          center: Alignment(0, -0.2),
          radius: 1.0,
          colors: [SenseColors.raised, SenseColors.bg],
          stops: [0.0, 0.7],
        ),
      ),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        const Opacity(opacity: 0.85, child: SenseMark(width: 44, height: 40)),
        const SizedBox(height: 8),
        Text(title,
            textAlign: TextAlign.center,
            style: SenseTextStyles.of(size: SenseFontSize.categoryTitle + 1, weight: SenseFontWeight.bold)),
        const SizedBox(height: 8),
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Text(body,
              textAlign: TextAlign.center,
              style: SenseTextStyles.of(size: SenseFontSize.bodySmall, color: SenseColors.textMuted, height: 1.5)),
        ),
        const SizedBox(height: 14),
        Row(mainAxisSize: MainAxisSize.min, children: [
          if (onRetry != null) ...[
            SenseButton(
              key: const ValueKey('sense-camera-notice-retry'),
              label: SenseCameraStrings.retry,
              size: SenseButtonSize.small,
              onPressed: onRetry,
            ),
            const SizedBox(width: 6),
          ],
          SenseButton(
            key: const ValueKey('sense-camera-notice-back'),
            label: SenseCameraStrings.backToScreen,
            size: SenseButtonSize.small,
            kind: SenseButtonKind.primary,
            onPressed: onBack,
          ),
        ]),
      ]),
    );
  }
}
