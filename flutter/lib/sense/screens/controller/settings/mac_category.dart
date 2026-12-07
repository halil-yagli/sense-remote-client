// Sense Remote (Sürüm 14, E5; prototype `p14MacHTML`): "macOS izinleri" in the Controller settings.
// One row per permission with its state ("Verildi" green / "Gerekli" orange) and, while it is missing,
// a button that asks for it or opens its pane of System Settings. Mounted on macOS only.
import 'package:flutter/widgets.dart';

import '../../../sense.dart';
import '../../../strings/settings.dart';
import '../../host/mac_dot.dart';
import '../../host/sense_home_mac.dart';
import '../sense_home_strings.dart' show SenseHomeRole;

/// One row of the category.
typedef SenseMacRow = ({
  String id,
  String label,
  String description,
  bool granted,
  VoidCallback onGive,
});

/// Pure: the rows for [role] in the order they are needed, from the system state.
List<SenseMacRow> senseMacRows(
  SenseHomeRole role,
  SenseMacPermissions p,
  SenseMacAv av, {
  required void Function(SenseMacPermission) onSystem,
  required void Function(String kind, String? state) onAv,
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
      ),
    (
      id: 'camera',
      label: SenseSettingsStrings.macCameraLabel,
      description: SenseSettingsStrings.macCamera,
      granted: !av.cameraMissing,
      onGive: () => onAv('camera', av.camera),
    ),
    (
      id: 'microphone',
      label: SenseSettingsStrings.macMicrophoneLabel,
      description: SenseSettingsStrings.macMicrophone,
      granted: !av.microphoneMissing,
      onGive: () => onAv('microphone', av.microphone),
    ),
  ];
}

/// Pure: the category summary on the right of its header.
String senseMacSummary(SenseLevel? level) => switch (level) {
      SenseLevel.hot => SenseSettingsStrings.macMissing,
      SenseLevel.warn => SenseSettingsStrings.macOptionalMissing,
      _ => SenseSettingsStrings.macAllGranted,
    };

class SenseMacCategoryBody extends StatelessWidget {
  const SenseMacCategoryBody({super.key, required this.rows});

  final List<SenseMacRow> rows;

  @override
  Widget build(BuildContext context) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < rows.length; i++)
            SenseSettingRow(
              key: Key('sense-set-mac-${rows[i].id}'),
              label: rows[i].label,
              description: rows[i].description,
              last: false,
              control: Row(mainAxisSize: MainAxisSize.min, children: [
                Text(rows[i].granted ? SenseSettingsStrings.macGranted : SenseSettingsStrings.macNeeded,
                    key: Key('sense-set-mac-${rows[i].id}-state'),
                    style: SenseTextStyles.of(
                        size: SenseFontSize.hintLarge,
                        color: rows[i].granted ? SenseColors.ok : SenseColors.warn)),
                if (!rows[i].granted) ...[
                  const SizedBox(width: SenseUi.iconGap),
                  SenseButton(
                    key: Key('sense-set-mac-${rows[i].id}-give'),
                    label: SenseSettingsStrings.macGive,
                    kind: SenseButtonKind.primary,
                    size: SenseButtonSize.small,
                    onPressed: rows[i].onGive,
                  ),
                ],
              ]),
            ),
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(SenseSettingsStrings.macHint,
                style: SenseTextStyles.of(size: SenseFontSize.hint, color: SenseColors.textMuted)),
          ),
        ],
      );
}
