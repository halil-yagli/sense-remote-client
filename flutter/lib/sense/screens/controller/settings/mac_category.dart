// Sense Remote (Sürüm 14, E5; prototype `p14MacHTML`): "macOS izinleri" in the Controller settings.
// One row per permission with its state ("Verildi" green / "Gerekli" orange) and, while it is missing,
// a button that asks for it or opens its pane of System Settings. Mounted on macOS only.
//
// Sürüm 15 (S15-2, #197; prototype `#mac-eski-izin`): after an update of the unsigned app macOS can
// keep a system permission for the old code; System Settings shows the switch on, the app reads
// "no". A missing system permission therefore says so, offers "Düzelt" (opens the pane and the
// three steps inside the row; no extra window, the one-popup rule holds) and "Yeniden denetle"
// (reads the permission again at once through the same bridge). Camera and microphone keep
// "İzni ver" (their own prompt).
import 'package:flutter/widgets.dart';

import '../../../sense.dart';
import '../../../strings/settings.dart';
import '../../host/mac_dot.dart';
import '../../host/sense_home_mac.dart';
import '../sense_home_strings.dart' show SenseHomeRole;

/// One row of the category. [onRecheck] reads the permission again at once (the parent's rows then
/// carry the new answer); null = a permission with its own prompt (camera, microphone): only
/// "İzni ver".
typedef SenseMacRow = ({
  String id,
  String label,
  String description,
  bool granted,
  VoidCallback onGive,
  VoidCallback? onRecheck,
});

/// Pure: the rows for [role] in the order they are needed, from the system state.
List<SenseMacRow> senseMacRows(
  SenseHomeRole role,
  SenseMacPermissions p,
  SenseMacAv av, {
  required void Function(SenseMacPermission) onSystem,
  required void Function(String kind, String? state) onAv,
  void Function(SenseMacPermission)? onRecheck,
}) {
  String describe(SenseMacPermission m) => switch (m) {
        SenseMacPermission.screenRecording => SenseSettingsStrings.macScreen,
        SenseMacPermission.accessibility => SenseSettingsStrings.macAccessibility,
        SenseMacPermission.inputMonitoring => SenseSettingsStrings.macInput,
      };
  return [
    for (final m in senseMacNeeded(role))
      (
        id: m.textKey,
        label: m.label,
        description: describe(m),
        granted: p.granted(m),
        onGive: () => onSystem(m),
        onRecheck: onRecheck == null ? null : () => onRecheck(m),
      ),
    (
      id: 'camera',
      label: SenseSettingsStrings.macCameraLabel,
      description: SenseSettingsStrings.macCamera,
      granted: !av.cameraMissing,
      onGive: () => onAv('camera', av.camera),
      onRecheck: null,
    ),
    (
      id: 'microphone',
      label: SenseSettingsStrings.macMicrophoneLabel,
      description: SenseSettingsStrings.macMicrophone,
      granted: !av.microphoneMissing,
      onGive: () => onAv('microphone', av.microphone),
      onRecheck: null,
    ),
  ];
}

/// Pure: the category summary on the right of its header.
String senseMacSummary(SenseLevel? level) => switch (level) {
      SenseLevel.hot => SenseSettingsStrings.macMissing,
      SenseLevel.warn => SenseSettingsStrings.macOptionalMissing,
      _ => SenseSettingsStrings.macAllGranted,
    };

/// What the user did on a row since the page opened (kept only while it is open).
enum SenseMacFixStep {
  /// "Düzelt" pressed: the steps are open.
  guide,

  /// "Yeniden denetle" pressed.
  checked,
}

/// What a system permission row shows (prototype states).
enum SenseMacFixView {
  /// Granted, nothing done here: "Verildi".
  granted,

  /// "Gerekli" + the reason + Düzelt / Yeniden denetle.
  missing,

  /// "Gerekli" + the reason + the three steps.
  guide,

  /// "Hâlâ eksik" + why + the steps again.
  still,

  /// "Verildi" + "Düzeldi · izin şimdi geçerli."
  fixed,
}

/// Pure: the face of a row from the system state and what the user did.
SenseMacFixView senseMacFixView(bool granted, SenseMacFixStep? step) {
  if (granted) return step == null ? SenseMacFixView.granted : SenseMacFixView.fixed;
  return switch (step) {
    null => SenseMacFixView.missing,
    SenseMacFixStep.guide => SenseMacFixView.guide,
    SenseMacFixStep.checked => SenseMacFixView.still,
  };
}

class SenseMacCategoryBody extends StatefulWidget {
  const SenseMacCategoryBody({super.key, required this.rows, required this.steps});

  final List<SenseMacRow> rows;

  /// Row id → what the user did. Kept by the page: the category box is rebuilt from scratch when
  /// its level changes (red stripe on / off), and "Düzeldi" must survive that.
  final Map<String, SenseMacFixStep> steps;

  @override
  State<SenseMacCategoryBody> createState() => _SenseMacCategoryBodyState();
}

class _SenseMacCategoryBodyState extends State<SenseMacCategoryBody> {
  Map<String, SenseMacFixStep> get _steps => widget.steps;

  void _fix(SenseMacRow row) {
    row.onGive();
    setState(() => _steps[row.id] = SenseMacFixStep.guide);
  }

  void _recheck(SenseMacRow row) {
    try {
      row.onRecheck!();
    } catch (_) {
      // Unreadable: stays missing.
    }
    if (!mounted) return;
    // The parent read the state again as well, so its next rows carry the same answer.
    setState(() => _steps[row.id] = SenseMacFixStep.checked);
  }

  void _close(SenseMacRow row) => setState(() => _steps.remove(row.id));

  @override
  Widget build(BuildContext context) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final row in widget.rows) _row(row),
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(SenseSettingsStrings.macHint,
                style: SenseTextStyles.of(size: SenseFontSize.hint, color: SenseColors.textMuted)),
          ),
        ],
      );

  Widget _row(SenseMacRow row) {
    final id = row.id;
    if (row.onRecheck == null) return _plainRow(row);
    final view = senseMacFixView(row.granted, _steps[id]);
    final granted = view == SenseMacFixView.granted || view == SenseMacFixView.fixed;
    final stateText = granted
        ? SenseSettingsStrings.macGranted
        : view == SenseMacFixView.still
            ? SenseSettingsStrings.macStill
            : SenseSettingsStrings.macNeeded;
    final why = switch (view) {
      SenseMacFixView.granted => null,
      SenseMacFixView.fixed => SenseSettingsStrings.macFixed,
      SenseMacFixView.still => SenseSettingsStrings.macStillWhy,
      _ => SenseSettingsStrings.macStaleWhy,
    };
    final guide = view == SenseMacFixView.guide || view == SenseMacFixView.still;
    return SenseSettingRow(
      key: Key('sense-set-mac-$id'),
      label: row.label,
      description: row.description,
      last: false,
      control: Row(mainAxisSize: MainAxisSize.min, children: [
        Text(stateText,
            key: Key('sense-set-mac-$id-state'),
            style: SenseTextStyles.of(
                size: SenseFontSize.hintLarge, color: granted ? SenseColors.ok : SenseColors.warn)),
        if (view == SenseMacFixView.missing) ...[
          const SizedBox(width: SenseUi.iconGap),
          SenseButton(
            key: Key('sense-set-mac-$id-fix'),
            label: SenseSettingsStrings.macFix,
            kind: SenseButtonKind.primary,
            size: SenseButtonSize.small,
            onPressed: () => _fix(row),
          ),
          const SizedBox(width: SenseUi.iconGap),
          SenseButton(
            key: Key('sense-set-mac-$id-recheck'),
            label: SenseSettingsStrings.macRecheck,
            size: SenseButtonSize.small,
            onPressed: () => _recheck(row),
          ),
        ],
      ]),
      below: why == null && !guide
          ? null
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (why != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(why,
                        key: Key('sense-set-mac-$id-why'),
                        style: SenseTextStyles.of(
                            size: SenseFontSize.hint,
                            height: 1.5,
                            color: granted ? SenseColors.ok : SenseColors.warn)),
                  ),
                if (guide)
                  SenseMacStepCard(
                    key: Key('sense-set-mac-$id-guide-${view.name}'),
                    id: id,
                    again: view == SenseMacFixView.still,
                    screen: id == SenseMacPermission.screenRecording.textKey,
                    onRecheck: () => _recheck(row),
                    onReopen: row.onGive,
                    onClose: () => _close(row),
                  ),
              ],
            ),
    );
  }

  Widget _plainRow(SenseMacRow row) => SenseSettingRow(
        key: Key('sense-set-mac-${row.id}'),
        label: row.label,
        description: row.description,
        last: false,
        control: Row(mainAxisSize: MainAxisSize.min, children: [
          Text(row.granted ? SenseSettingsStrings.macGranted : SenseSettingsStrings.macNeeded,
              key: Key('sense-set-mac-${row.id}-state'),
              style: SenseTextStyles.of(
                  size: SenseFontSize.hintLarge, color: row.granted ? SenseColors.ok : SenseColors.warn)),
          if (!row.granted) ...[
            const SizedBox(width: SenseUi.iconGap),
            SenseButton(
              key: Key('sense-set-mac-${row.id}-give'),
              label: SenseSettingsStrings.macGive,
              kind: SenseButtonKind.primary,
              size: SenseButtonSize.small,
              onPressed: row.onGive,
            ),
          ],
        ]),
      );
}

/// The three steps inside the row (prototype `.meguide`). Slides in over 0,18 s; still when the
/// system asks for less motion.
class SenseMacStepCard extends StatelessWidget {
  const SenseMacStepCard({
    super.key,
    required this.id,
    required this.again,
    required this.screen,
    required this.onRecheck,
    required this.onReopen,
    required this.onClose,
  });

  final String id;

  /// After a recheck that still read "no": other title and tip.
  final bool again;

  /// Screen Recording: macOS reads it at the next start (step 3).
  final bool screen;
  final VoidCallback onRecheck;
  final VoidCallback onReopen;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final still = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    const motion = SenseMotion.toolbarHide;
    final card = Semantics(
      container: true,
      label: SenseSettingsStrings.macGuideLabel,
      child: Container(
        margin: const EdgeInsets.only(top: 4, bottom: 2),
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
        decoration: BoxDecoration(
          color: SenseColors.surface,
          border: Border.all(color: SenseColors.line),
          borderRadius: BorderRadius.circular(SenseRadii.categoryLarge),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text.rich(
              TextSpan(children: [
                TextSpan(
                    text: again ? SenseSettingsStrings.macGuideTitleAgain : SenseSettingsStrings.macGuideTitle,
                    style: SenseTextStyles.of(size: SenseFontSize.hintLarge, weight: SenseFontWeight.bold)),
                TextSpan(
                    text: ' ${SenseSettingsStrings.macGuideOpen}',
                    style: SenseTextStyles.of(size: SenseFontSize.hintLarge, color: SenseColors.textMuted)),
              ]),
            ),
            const SizedBox(height: 7),
            for (final (i, step) in [
              SenseSettingsStrings.macStep1,
              SenseSettingsStrings.macStep2,
              SenseSettingsStrings.macStep3(screen),
            ].indexed)
              _Step(number: i + 1, text: step),
            const SizedBox(height: 8),
            Row(children: [
              SenseButton(
                key: Key('sense-set-mac-$id-guide-recheck'),
                label: SenseSettingsStrings.macRecheck,
                kind: SenseButtonKind.primary,
                size: SenseButtonSize.small,
                onPressed: onRecheck,
              ),
              const SizedBox(width: 8),
              SenseButton(
                key: Key('sense-set-mac-$id-guide-reopen'),
                label: SenseSettingsStrings.macReopen,
                size: SenseButtonSize.small,
                onPressed: onReopen,
              ),
              const Spacer(),
              SenseButton(
                key: Key('sense-set-mac-$id-guide-close'),
                label: SenseSettingsStrings.macGuideClose,
                size: SenseButtonSize.small,
                onPressed: onClose,
              ),
            ]),
            const SizedBox(height: 6),
            Text(again ? SenseSettingsStrings.macGuideTipAgain : SenseSettingsStrings.macGuideTip,
                style: SenseTextStyles.of(size: SenseFontSize.hintSmall, height: 1.5, color: SenseColors.textDim)),
          ],
        ),
      ),
    );
    if (still) return card;
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: motion.duration,
      curve: motion.curve,
      child: card,
      builder: (context, t, child) => Opacity(
        opacity: t,
        child: Transform.translate(offset: Offset(0, -SenseUi.stepCardOffset * (1 - t)), child: child),
      ),
    );
  }
}

class _Step extends StatelessWidget {
  const _Step({required this.number, required this.text});

  final int number;
  final String text;

  static final _mark = RegExp(r'\*\*([^*]+)\*\*|\[([^\]]+)\]');

  @override
  Widget build(BuildContext context) {
    final base = SenseTextStyles.of(size: SenseFontSize.bodySmall, height: 1.5);
    final spans = <InlineSpan>[];
    var at = 0;
    for (final m in _mark.allMatches(text)) {
      if (m.start > at) spans.add(TextSpan(text: text.substring(at, m.start)));
      if (m.group(1) != null) {
        spans.add(TextSpan(text: m.group(1), style: base.copyWith(fontWeight: SenseFontWeight.bold)));
      } else {
        spans.add(WidgetSpan(
          alignment: PlaceholderAlignment.middle,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 6),
            decoration: BoxDecoration(
              color: SenseColors.bg,
              border: Border.all(color: SenseColors.line),
              borderRadius: BorderRadius.circular(SenseUi.keyCapRadius),
            ),
            child: Text(m.group(2)!,
                style: SenseTextStyles.of(size: SenseFontSize.hint, weight: SenseFontWeight.bold)),
          ),
        ));
      }
      at = m.end;
    }
    if (at < text.length) spans.add(TextSpan(text: text.substring(at)));
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Container(
          width: SenseUi.stepNumber,
          height: SenseUi.stepNumber,
          margin: const EdgeInsets.only(top: 1, right: 9),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: SenseColors.bg,
            shape: BoxShape.circle,
            border: Border.all(color: SenseColors.line),
          ),
          child: Text('$number',
              style: SenseTextStyles.of(size: SenseFontSize.hintSmall, weight: SenseFontWeight.bold)),
        ),
        Expanded(child: Text.rich(TextSpan(style: base, children: spans))),
      ]),
    );
  }
}
