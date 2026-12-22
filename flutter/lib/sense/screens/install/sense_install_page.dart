// Sense Remote: the install page of the setup file (`SenseRemote-Kurulum-<n>.exe`, YH K1–K7).
// Connects the Sense setup wizard to the native side (data/install_bridge.dart); the wizard
// itself is pure UI. No dialogs: the only windows are the UAC prompt / macOS password.

import 'dart:async' show TimeoutException, unawaited;
import 'dart:convert';
import 'dart:io' show exit, Process;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart' show isMacOS; // Sense Remote (Mac M3)
import 'package:flutter_hbb/common/sense_theme.dart' show senseRoleInstalled; // Sense Remote (U7)
import 'package:flutter_hbb/sense/screens/controller/sense_home_strings.dart' show senseVersionFrom, kSenseVersionDefine, kSenseVersionOption; // Sense Remote
import 'package:flutter_hbb/sense/diag_log.dart' show senseUiEvent; // Sense Remote (Sürüm 21)
import 'package:flutter_hbb/sense/screens/install/data/install_bridge.dart';
import 'package:flutter_hbb/sense/screens/install/sense_install_wizard.dart';
import 'package:flutter_hbb/sense/sense.dart' show SenseColors, senseTheme;
import 'package:flutter_hbb/sense/window/sense_window_scale.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:path/path.dart' as p;
import 'package:window_manager/window_manager.dart';
import 'package:window_size/window_size.dart' as window_size;

class SenseInstallPage extends StatefulWidget {
  const SenseInstallPage({super.key});

  @override
  State<SenseInstallPage> createState() => _SenseInstallPageState();
}

class _SenseInstallPageState extends State<SenseInstallPage>
    with WindowListener {
  late final Map<String, dynamic> _options =
      jsonDecode(bind.installInstallOptions()) as Map<String, dynamic>;
  final _backend = SenseInstallBridge(isMac: isMacOS);

  // Sense Remote (update plan §8, U7): read once before the wizard is shown; `null` = the
  // normal wizard.
  bool _upgradeRead = false;
  SenseUpgrade? _upgrade;

  // Sense Remote (Mac M3; Sürüm 14 #190 also Windows): the window close (macOS close button,
  // Windows Alt+F4 / taskbar "Kapat") is handled here: after installing and registering it leaves
  // through `finish` like the wizard's own buttons (a Host drops the sign-in, K-KAYIT-b); before
  // installing the app quits; never in the middle of a step and never while an installed computer
  // is not registered yet (no unregistered install, YH K5).
  @override
  void initState() {
    super.initState();
    unawaited(_readUpgrade());
    // Sense Remote (YH K1, B6, S7 #89): the window size is set by [senseInstallSizeWindow]
    // from runInstallPage, before the window is shown (it used to race with the first 800 × 600).
    windowManager.addListener(this);
    windowManager.setPreventClose(true);
  }

  @override
  void dispose() {
    windowManager.removeListener(this);
    super.dispose();
  }

  @override
  void onWindowClose() {
    switch (senseInstallCloseAction(
        working: _backend.working,
        installed: _backend.installed,
        registered: _backend.registered,
        upgrade: _upgrade != null)) {
      case SenseInstallClose.ignore:
        return;
      case SenseInstallClose.finish:
        _backend.finish(false);
      case SenseInstallClose.quit:
        exit(0);
    }
  }

  /// Sense Remote (U7): a computer with a Sense role gets the upgrade screen (or the "already
  /// installed" note) instead of the sign-in and registration of a new installation.
  Future<void> _readUpgrade() async {
    // Sense Remote: never longer than kSenseUpgradeReadTimeout; a read that hangs or fails
    // opens the wizard instead of leaving the black frame for ever.
    final upgrade = await senseReadUpgradeOrNull(() => senseUpgradeOf(
          role: senseInstallRoleSignals(),
          current: int.tryParse(_senseVersion()) ?? 0,
          run: () => _backend.busy(() => bind.installSenseUpgradeInPlace()),
          onReregister: _reregister,
        ));
    if (!mounted) return;
    setState(() {
      _upgrade = upgrade;
      _upgradeRead = true;
    });
    // Sense Remote (Sürüm 21): after the frame that shows the screen, so a frame that was never
    // drawn is not reported.
    WidgetsBinding.instance.addPostFrameCallback((_) => senseReportInstallRoute(upgrade));
  }

  /// Sense Remote (Sürüm 21, KG-1): "Panele yeniden kaydet": the normal wizard from its start.
  void _reregister() => setState(() => _upgrade = null);

  Future<String?> _pickPath(String current) async {
    final dir =
        await FilePicker.platform.getDirectoryPath(initialDirectory: current);
    if (dir == null) return null;
    return p.join(dir, await bind.mainGetAppName());
  }

  @override
  Widget build(BuildContext context) {
    // Sense Remote (U7): a short black frame until the installed version was read.
    if (!_upgradeRead) {
      return const ColoredBox(color: SenseColors.bg, child: SizedBox.expand());
    }
    return Theme(
      data: senseTheme(),
      child: Scaffold(
        backgroundColor: SenseColors.bg,
        body: SenseInstallWizard(
          key: ValueKey(_upgrade != null), // a new wizard state after "Panele yeniden kaydet"
          initialPath: bind.installInstallPath(),
          initialStartMenu: _options['STARTMENUSHORTCUTS'] != '0',
          initialDesktopIcon: _options['DESKTOPSHORTCUTS'] != '0',
          initialPrinter: _options['PRINTER'] == '1',
          backend: _backend,
          onPickPath: _pickPath,
          // Sense Remote (Mac M3, #190): with the close prevented this arrives in `onWindowClose`.
          onClose: () => windowManager.close(),
          mac: isMacOS,
          onDragStart: () => windowManager.startDragging(),
          // Sense Remote: version number of this setup file (#19 built-in option, T3-11).
          version: _senseVersion(),
          upgrade: _upgrade, // Sense Remote (U7)
        ),
      ),
    );
  }
}

/// Sense Remote (Sürüm 21): which screen the setup page opened: `wizard` (new installation),
/// `upgrade`, or `current` (this version or a newer one is installed).
String senseInstallRoute(SenseUpgrade? upgrade) {
  switch (upgrade?.mode) {
    case SenseUpgradeMode.upgrade:
      return 'upgrade';
    case SenseUpgradeMode.current:
      return 'current';
    case SenseUpgradeMode.none:
    case null:
      return 'wizard';
  }
}

/// Sense Remote (Sürüm 21): `ui/install_route` in the event record. The first-install smoke test
/// (tools/smoke/ilk-kurulum-dumani.*) reads it: name, field and values are its contract.
void senseReportInstallRoute(SenseUpgrade? upgrade) =>
    senseUiEvent('install_route', {'route': senseInstallRoute(upgrade)});

/// What the window close does on the setup page (Sürüm 14 #190, YH K5).
enum SenseInstallClose { ignore, finish, quit }

/// Pure: [working] = a step runs (precheck, install, registration, upgrade) → nothing; installed
/// but not registered → nothing (the wizard keeps "Yeniden dene"); installed and registered →
/// `finish`; nothing installed (or the upgrade page) → quit.
SenseInstallClose senseInstallCloseAction(
    {required bool working,
    required bool installed,
    required bool registered,
    bool upgrade = false}) {
  if (working) return SenseInstallClose.ignore;
  if (installed) {
    return registered || upgrade ? SenseInstallClose.finish : SenseInstallClose.ignore;
  }
  return SenseInstallClose.quit;
}

/// Sense Remote: the Sense version of this build (`sense-version` built-in option, then the
/// `SENSE_VERSION` define); empty when the build has none.
String _senseVersion() {
  final n = senseVersionFrom(
          bind.mainGetBuildinOption(key: kSenseVersionOption)) ??
      senseVersionFrom(kSenseVersionDefine);
  return n == null ? '' : '$n';
}

/// Sense Remote: how long the setup page waits for the upgrade check before it shows the wizard.
const Duration kSenseUpgradeReadTimeout = Duration(seconds: 10);

/// Sense Remote: [read] with a time limit; `null` (the normal wizard) when it fails or takes
/// longer than [timeout], so the setup window never stays on its black frame.
Future<SenseUpgrade?> senseReadUpgradeOrNull(Future<SenseUpgrade?> Function() read,
    {Duration timeout = kSenseUpgradeReadTimeout}) async {
  try {
    return await read().timeout(timeout);
  } on TimeoutException {
    debugPrint('Sense Remote: upgrade check timed out, wizard shown');
    return null;
  } catch (_) {
    return null;
  }
}

/// Sense Remote (update plan §8, U7): the upgrade for a computer that already has a role.
/// Windows compares the installed version (HKLM `Version`) with this setup file; macOS offers
/// the move when the app bundle is not root's (it was just dragged over the old one).
Future<SenseUpgrade?> senseUpgradeOf({
  required SenseInstallRoleSignals role,
  required int current,
  required Future<String> Function() run,
  VoidCallback? onReregister,
}) async {
  // Sense Remote (Sürüm 20): the role from the core, never from the locks.
  if (!senseInstallRoleInstalled(role)) return null;
  // Not readable = nothing said about the registration; the upgrade screen stays as it is.
  final reason = await _readReason()
      .timeout(const Duration(seconds: 3))
      .catchError((Object _) => '');
  if (isMacOS) {
    // Sürüm 21 (KG-1): never registered -> the wizard (it also finishes the move).
    if (senseNeverRegistered(reason: reason, registeredLately: _registeredLately())) return null;
    if (!senseMacOffersUpgrade(
        role: role,
        current: current,
        needsMove: current > 0 && await senseMacNeedsMove())) {
      return null;
    }
    return SenseUpgrade(
        mode: SenseUpgradeMode.upgrade,
        installed: 0,
        current: current,
        host: role.host,
        controller: role.controller,
        run: run,
        onReregister: onReregister);
  }
  final installed = await bind.mainSenseInstalledVersion();
  final mode = senseInstallUpgradeMode(
      role: role, installed: installed, current: current);
  if (mode == SenseUpgradeMode.none) return null;
  return SenseUpgrade(
      mode: mode,
      installed: installed,
      current: current,
      host: role.host,
      controller: role.controller,
      run: run,
      onReregister: senseOffersReregister(
              mac: false, installed: installed, current: current, reason: reason)
          ? onReregister
          : null);
}

/// Sense Remote (Sürüm 20): the role signals of this computer; the installed role is the core's
/// (`main_sense_role_installed`), the locks only say which sides it has.
SenseInstallRoleSignals senseInstallRoleSignals() => SenseInstallRoleSignals(
    coreRole: senseRoleInstalled(),
    incomingOnly: bind.isIncomingOnly(),
    outgoingOnly: bind.isOutgoingOnly(),
    settingsDisabled: bind.isDisableSettings());

/// Sense Remote (Mac M3, U7): macOS start-up entry of the install flow. `true` when the setup
/// page opens instead of the main window: no installed role (root-owned state file; Windows gets
/// there with `--install` from the setup exe), or the new app was dragged over version 2 and the
/// setup page shows "Geçişi tamamla" (bundle to root, service restarted, permissions).
/// Sürüm 21: also when the registration was never finished (KG-1).
Future<bool> senseInstallBoot() => senseInstallBootFrom(
    roleInstalled: bind.mainSenseRoleInstalled,
    reason: _readReason,
    needsMove: senseMacNeedsMove,
    registeredLately: _registeredLately);

/// [senseInstallBoot] with its readers. Sense Remote (Sürüm 21, KG-7): it runs in `main()` before any
/// window, so a reader that fails or hangs opens the main window (which locks itself without a
/// usable role) instead of leaving the app without one.
Future<bool> senseInstallBootFrom({
  required bool Function() roleInstalled,
  required Future<String> Function() reason,
  required Future<bool> Function() needsMove,
  required bool Function() registeredLately,
  Duration timeout = kSenseUpgradeReadTimeout,
}) async {
  Future<bool> read() async {
    final installed = roleInstalled();
    return senseMacBootOpensSetup(
        roleInstalled: installed,
        reason: await reason(),
        needsMove: installed && await needsMove(),
        registeredLately: registeredLately());
  }

  try {
    return await read().timeout(timeout);
  } catch (err) {
    debugPrint('Sense Remote: start-up check failed, main window shown: $err');
    return false;
  }
}

Future<String> _readReason() async =>
    senseInstallReason(await bind.mainSenseUnconfiguredState());

bool _registeredLately() => senseRegisteredLately(
    bind.mainGetLocalOption(key: 'sense-registered-at'),
    DateTime.now().millisecondsSinceEpoch ~/ 1000);

/// Sense Remote (U7, macOS): the paths root executes are not all root's and write-protected,
/// so the new app was copied over the old one and the move is not finished yet. Same paths as
/// `root_executed_paths` (src/sense/identity/mac_script.rs). Any failure: `false`.
Future<bool> senseMacNeedsMove() async {
  try {
    final name = await bind.mainGetAppName();
    final app = '/Applications/$name.app';
    final paths = [
      app,
      '$app/Contents',
      '$app/Contents/MacOS',
      '$app/Contents/MacOS/service',
      '$app/Contents/MacOS/$name',
    ];
    final result =
        await Process.run('/usr/bin/stat', ['-f', '%u %Lp', ...paths]);
    if (result.exitCode != 0) return false;
    return !senseMacBundleTrusted('${result.stdout}', paths.length);
  } catch (_) {
    return false;
  }
}


/// Sense Remote (B6, S7 #89): size from the visible screen, then the minimum, then the centre.
/// Called once from `runInstallPage`, after the first 800 × 600 and before the window shows, so
/// no later call can bring the first size back. The size is checked after it was set: a window
/// that crosses to a monitor with another scale gets resized by the system (see
/// `sense_window_scale.dart`).
Future<void> senseInstallSizeWindow() async {
  Size? visible;
  try {
    final screen = await window_size.getCurrentScreen();
    if (screen != null) {
      visible = senseLogicalVisible(screen.visibleFrame, screen.scaleFactor);
    }
  } catch (_) {}
  final f = senseInstallWindowFor(visible);
  try {
    await windowManager.setMinimumSize(f.min);
    await windowManager.setSize(f.size);
    await windowManager.center();
    for (var i = 0; i < kSenseBoundsRetries; i++) {
      final win = await window_size.getWindowInfo();
      final scale = win.scaleFactor;
      final want = senseScaledSize(f.size, scale);
      if (senseBoundsMatch(Rect.fromLTWH(0, 0, want.width, want.height),
          Rect.fromLTWH(0, 0, win.frame.width, win.frame.height))) {
        break;
      }
      await windowManager.setSize(f.size);
      await windowManager.center();
    }
  } catch (_) {}
}
