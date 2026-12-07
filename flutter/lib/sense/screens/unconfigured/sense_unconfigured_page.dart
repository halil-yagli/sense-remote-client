// Sense Remote (Sürüm 14, #190; YH K8, G1): "Bu bilgisayar kurulmamış" — the only screen of the
// main window when this computer has no Sense role, or its role can not be read, or the stored
// role is not valid. Prototype SENSE-REMOTE_PROTOTIP.html, Uygulama › "Sürüm 14 · P14" ›
// "Kurulmamış ekranı" (`p14Unconf`, `.p14lock`; approved 2026-12-07).
//
// The gate fails closed: no stock RustDesk page, no ID, no password, no "connect by ID", no
// settings. One button: Kurulumu başlat (the setup wizard, `--install`). Built only from the
// component library; colours, type and motion come from the tokens.

import 'dart:convert';
import 'dart:io' show exit;

import 'package:flutter/material.dart';
import 'package:window_manager/window_manager.dart';

import '../../../models/platform_model.dart';
import '../../sense.dart';
import '../../strings/install.dart';
import '../controller/sense_home_strings.dart' show SenseHomeRole;

String _t(String key, [Map<String, String> args = const {}]) => senseInstallText(key, args);

/// Why the app is locked (prototype "Neden": Rol yok / Okunamadı / Bozuk).
enum SenseUnconfiguredReason {
  /// No role stored: Sense Remote was never installed here (SR-ROL-00).
  noRole('SR-ROL-00', 'unconf-no-role'),

  /// The role record exists but could not be read (SR-ROL-02).
  unreadable('SR-ROL-02', 'unconf-unread'),

  /// The role record was read but is not a valid role (SR-ROL-03).
  invalid('SR-ROL-03', 'unconf-bad');

  const SenseUnconfiguredReason(this.code, this.textKey);

  /// Error code shown under the button.
  final String code;
  final String textKey;
}

/// Pure: the reason from `main_sense_unconfigured_state` (GUV-Ç, Rust, `conn_policy`):
/// `{"unconfigured": true, "reason": "no_role" | "role_unreadable", "role": ""}`.
/// `{"unconfigured": false, …}`, the placeholder `{"error": "not_ready"}` and anything that does
/// not parse give `null` (the Dart role reading decides, see [senseUnconfiguredReasonFor]).
/// `unconfigured: true` with any other reason (also `role_invalid`, which the core does not send)
/// is locked as [SenseUnconfiguredReason.unreadable] (fail closed). [SenseUnconfiguredReason.invalid]
/// stays for the prototype's "Bozuk" until the core tells a broken record apart.
SenseUnconfiguredReason? senseUnconfiguredFromJson(String json) {
  Object? value;
  try {
    value = jsonDecode(json);
  } catch (_) {
    return null;
  }
  if (value is! Map || value['unconfigured'] != true) return null;
  switch (value['reason']) {
    case 'no_role':
      return SenseUnconfiguredReason.noRole;
    default:
      return SenseUnconfiguredReason.unreadable;
  }
}

/// Pure: whether (and why) the main window shows the "kurulmamış" screen. The native state wins;
/// otherwise a computer without a role (Dart reading of the hard settings) is not installed.
SenseUnconfiguredReason? senseUnconfiguredReasonFor(
    {required SenseHomeRole role, String stateJson = ''}) {
  final native = senseUnconfiguredFromJson(stateJson);
  if (native != null) return native;
  return role == SenseHomeRole.none ? SenseUnconfiguredReason.noRole : null;
}

/// Prototype window `.awin.narrow` (400 × 520) and the page sizes (`.amain`, `.p14lock`).
abstract final class _U {
  static const Size window = Size(400, 520);
  static const double titleBar = 36;
  static const double titlePadH = 12;
  static const double titleGap = 9;
  static const double macTrafficLights = 64;
  static const double closeWidth = 40;
  static const double padTop = 14;
  static const double padH = 14;
  static const double padBottom = 16;
  static const double gap = 12;
  static const double lock = 64;
  static const double lockRadius = 16;
  static const double lockMarkWidth = 30;
  static const double lockMarkHeight = 27;
  static const double lockMarkOpacity = 0.55;
  static const double dot = 20;
  static const double dotRing = 3;
  static const double dotOffset = -6;
  static const double leadHeight = 1.55;
}

/// Window size of the "kurulmamış" screen (prototype `.awin.narrow`).
Size get kSenseUnconfiguredWindowSize => _U.window;

/// The screen itself; pure (all platform calls come in as callbacks), so it runs in widget and
/// golden tests.
class SenseUnconfiguredPage extends StatelessWidget {
  const SenseUnconfiguredPage({
    super.key,
    required this.reason,
    required this.onStartSetup,
    this.onClose,
    this.onDragStart,
    this.mac = false,
  });

  final SenseUnconfiguredReason reason;

  /// "Kurulumu başlat": opens the setup wizard.
  final VoidCallback onStartSetup;

  /// Windows close button; null hides it (macOS keeps its own window buttons).
  final VoidCallback? onClose;
  final VoidCallback? onDragStart;
  final bool mac;

  @override
  Widget build(BuildContext context) => Theme(
        data: senseTheme(),
        child: DefaultTextStyle(
          style: SenseTextStyles.body,
          child: Material(
            color: SenseColors.bg,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _titleBar(),
                Expanded(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(
                        _U.padH, _U.padTop, _U.padH, _U.padBottom),
                    child: _body(),
                  ),
                ),
              ],
            ),
          ),
        ),
      );

  Widget _titleBar() => Container(
        height: _U.titleBar,
        decoration: const BoxDecoration(
          border: Border(bottom: BorderSide(color: SenseColors.line)),
        ),
        child: Row(children: [
          SizedBox(width: mac ? _U.macTrafficLights : _U.titlePadH),
          Expanded(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onPanStart: (_) => onDragStart?.call(),
              child: Row(children: [
                const SenseMark(width: 17, height: 15),
                const SizedBox(width: _U.titleGap),
                Text.rich(
                  const TextSpan(children: [
                    TextSpan(text: 'Sense', style: TextStyle(fontWeight: SenseFontWeight.bold)),
                    TextSpan(text: ' Remote'),
                  ]),
                  maxLines: 1,
                  style: SenseTextStyles.of(
                      size: SenseFontSize.bodySmall, color: SenseColors.textSecondary),
                ),
                const SizedBox(width: _U.titleGap),
                Text(_t('unconf-title-suffix'),
                    style: SenseTextStyles.of(
                        size: SenseFontSize.hintLarge, color: SenseColors.textMuted)),
              ]),
            ),
          ),
          if (onClose != null)
            SenseInteractive(
              key: const Key('sense-unconfigured-close'),
              onTap: onClose,
              tooltip: _t('close'),
              semanticLabel: _t('close'),
              builder: (_, s) => Container(
                width: _U.closeWidth,
                height: _U.titleBar,
                color: s.hovered ? SenseColors.hover : null,
                alignment: Alignment.center,
                child: const Icon(Icons.close,
                    size: SenseFontSize.categoryTitle, color: SenseColors.textMuted),
              ),
            ),
        ]),
      );

  Widget _body() => Column(
        key: const Key('sense-unconfigured'),
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _lock(),
          const SizedBox(height: _U.gap),
          Text.rich(
            TextSpan(children: [
              TextSpan(
                  text: _t('unconf-title-a'),
                  style: const TextStyle(fontWeight: SenseFontWeight.thin)),
              TextSpan(
                  text: _t('unconf-title-b'),
                  style: const TextStyle(fontWeight: SenseFontWeight.bold)),
            ]),
            style: SenseTextStyles.of(size: SenseFontSize.setupTitle),
          ),
          const SizedBox(height: _U.gap),
          Text(_t('unconf-lead'),
              style: SenseTextStyles.of(color: SenseColors.textMuted, height: _U.leadHeight)),
          const SizedBox(height: _U.gap),
          SizedBox(
            width: double.infinity,
            child: KeyedSubtree(
              key: Key('sense-unconfigured-${reason.name}'),
              child: SenseStatusBox(
                level: SenseLevel.hot,
                title: _t(reason.textKey),
                children: [
                  Text('${_t('${reason.textKey}-hint')} ${_t('unconf-closed')}',
                      style: SenseTextStyles.of(
                          size: SenseFontSize.hint, color: SenseColors.textMuted, height: 1.5)),
                ],
              ),
            ),
          ),
          const SizedBox(height: _U.gap),
          SenseButton(
            key: const Key('sense-unconfigured-start'),
            label: _t('unconf-start'),
            kind: SenseButtonKind.primary,
            onPressed: onStartSetup,
          ),
          const SizedBox(height: _U.gap),
          Text(_t('unconf-code', {'code': reason.code}),
              key: const Key('sense-unconfigured-code'),
              style: SenseTextStyles.of(
                  size: SenseFontSize.hintSmall, color: SenseColors.textDim, height: 1.5)),
        ],
      );

  /// `.p14lock`: the faded mark in a square, a red dot at the bottom right.
  Widget _lock() => SizedBox(
        width: _U.lock,
        height: _U.lock,
        child: Stack(clipBehavior: Clip.none, children: [
          Container(
            decoration: BoxDecoration(
              color: SenseColors.surface,
              border: Border.all(color: SenseColors.line),
              borderRadius: BorderRadius.circular(_U.lockRadius),
            ),
            alignment: Alignment.center,
            child: const Opacity(
              opacity: _U.lockMarkOpacity,
              child: SenseMark(width: _U.lockMarkWidth, height: _U.lockMarkHeight),
            ),
          ),
          Positioned(
            right: _U.dotOffset,
            bottom: _U.dotOffset,
            child: Container(
              width: _U.dot,
              height: _U.dot,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: SenseColors.hot,
                border: Border.all(color: SenseColors.bg, width: _U.dotRing),
              ),
            ),
          ),
        ]),
      );
}

/// The screen bound to the app: "Kurulumu başlat" runs the setup wizard (`--install`, this
/// process ends), the close button and the window close quit (no tray, no background work for a
/// computer that is not installed).
class SenseUnconfiguredScreen extends StatefulWidget {
  const SenseUnconfiguredScreen({super.key, required this.reason, this.mac = false});

  final SenseUnconfiguredReason reason;
  final bool mac;

  @override
  State<SenseUnconfiguredScreen> createState() => _SenseUnconfiguredScreenState();
}

class _SenseUnconfiguredScreenState extends State<SenseUnconfiguredScreen> with WindowListener {
  @override
  void initState() {
    super.initState();
    windowManager.addListener(this);
  }

  @override
  void dispose() {
    windowManager.removeListener(this);
    super.dispose();
  }

  /// The main window prevents closing (main.dart); here closing quits.
  @override
  void onWindowClose() => exit(0);

  @override
  Widget build(BuildContext context) => SenseUnconfiguredPage(
        reason: widget.reason,
        mac: widget.mac,
        onStartSetup: () => bind.mainGotoInstall(),
        onClose: widget.mac ? null : () => exit(0),
        onDragStart: () => windowManager.startDragging(),
      );
}

/// Sizes the main window for this screen (first frame, before it shows) and centres it.
Future<void> senseSizeUnconfiguredWindow() async {
  try {
    await windowManager.setMinimumSize(kSenseUnconfiguredWindowSize);
    await windowManager.setSize(kSenseUnconfiguredWindowSize);
    await windowManager.center();
  } catch (_) {}
}
