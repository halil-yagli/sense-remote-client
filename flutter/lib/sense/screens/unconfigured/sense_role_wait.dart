// Sense Remote (Sürüm 14, #190; GUV-Ç `conn_policy::unconfigured_state`): the computer is
// installed, but connections wait — `{"unconfigured": false, "reason": "no_envelope" | …}`.
// Host: "Panel onayı bekleniyor" until the panel's signed envelope arrived (G2). Controller:
// signed out, grants expired / unreadable, no "connect" permission (K-1). Shown above the page in
// the same status box as the "kurulmamış" card (prototype P14 layout; other text, no new screen).

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';

import '../../../models/platform_model.dart';
import '../../sense.dart';
import '../../strings/install.dart';

String _t(String key, [Map<String, String> args = const {}]) => senseInstallText(key, args);

/// Pure: the waiting reason of an installed computer, or null (nothing waits, the computer is
/// locked instead, the bridge is not ready, the text does not parse). `not_controller` (a Host
/// asked for the Controller gate) is not a wait.
String? senseRoleWaitFromJson(String json) {
  Object? value;
  try {
    value = jsonDecode(json);
  } catch (_) {
    return null;
  }
  if (value is! Map || value['unconfigured'] != false) return null;
  final reason = value['reason'];
  if (reason is! String || reason.isEmpty) return null;
  if (reason == 'not_controller' || reason == 'no_role' || reason == 'role_unreadable') return null;
  return reason;
}

/// Title and text of a waiting reason; an unknown code gets the general text with the code.
(String, String) senseRoleWaitText(String reason) {
  final key = 'wait-$reason';
  if (kSenseInstallTr.containsKey(key)) return (_t(key), _t('$key-hint'));
  return (_t('wait-other'), _t('wait-other-hint', {'code': reason}));
}

/// Pure view: the status box (warn level, like the update strip).
class SenseRoleWaitBox extends StatelessWidget {
  const SenseRoleWaitBox({super.key, required this.reason});

  final String reason;

  @override
  Widget build(BuildContext context) {
    final (title, hint) = senseRoleWaitText(reason);
    return SenseStatusBox(
      key: const Key('sense-role-wait'),
      level: SenseLevel.warn,
      title: title,
      children: [
        Text(hint,
            style: SenseTextStyles.of(size: SenseFontSize.hint, color: SenseColors.textMuted, height: 1.5)),
      ],
    );
  }
}

/// Reads `main_sense_unconfigured_state` (tests: a fake).
@visibleForTesting
Future<String> Function() senseRoleWaitReader = () => bind.mainSenseUnconfiguredState();

/// How often the state is read again (a local read in the core: role file, envelope seq,
/// grants already in memory; no network).
const Duration kSenseRoleWaitInterval = Duration(seconds: 30);

/// Binds the box: reads the state on start and every [kSenseRoleWaitInterval]; nothing while
/// nothing waits. [hide] leaves a reason out (the Controller's sign-in page already says
/// "giriş yap").
class SenseRoleWaitWatch extends StatefulWidget {
  const SenseRoleWaitWatch({super.key, required this.builder, this.hide = const {}});

  /// The box, or null when nothing waits.
  final Widget Function(BuildContext context, Widget? box) builder;
  final Set<String> hide;

  @override
  State<SenseRoleWaitWatch> createState() => _SenseRoleWaitWatchState();
}

class _SenseRoleWaitWatchState extends State<SenseRoleWaitWatch> {
  String? _reason;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _read();
    _timer = Timer.periodic(kSenseRoleWaitInterval, (_) => _read());
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _read() async {
    String? reason;
    try {
      reason = senseRoleWaitFromJson(await senseRoleWaitReader());
    } catch (_) {
      reason = null;
    }
    if (!mounted || reason == _reason) return;
    setState(() => _reason = reason);
  }

  @override
  Widget build(BuildContext context) {
    final r = _reason;
    final box = r == null || widget.hide.contains(r) ? null : SenseRoleWaitBox(reason: r);
    return widget.builder(context, box);
  }
}

/// The update strip and the waiting box above the page (either may be missing).
Widget? senseStripWithWait(Widget? strip, Widget? wait) {
  if (wait == null) return strip;
  if (strip == null) return wait;
  return Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [strip, const SizedBox(height: SenseUi.rowPadV), wait],
  );
}
