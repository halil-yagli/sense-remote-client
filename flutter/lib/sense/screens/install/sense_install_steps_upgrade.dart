// Sense Remote: move from an older version (YH K7 "geçiş", i09; update plan 2026-11-21 §8, U7).
//
// Windows: the new setup file finds an older installed version and shows the short
// "Güncelleme" screen; [Güncelle] asks for the administrator and runs the setup file with
// `--sense-upgrade-local` (backup + guard + update, `src/sense/update/manual.rs`). Same or
// newer installed: "Bu bilgisayarda Sürüm N kurulu", nothing is done (no downgrade).
// macOS: the new app was dragged over the old one; "Geçişi tamamla" asks for the administrator
// password (bundle to root, daemon and agent restarted), then the permissions step.
// Neither platform signs in or registers again: the backend's login and enroll are never used.
// Sürüm 21 (KG-1): "Panele yeniden kaydet" leaves this screen for the normal wizard (sign-in,
// permission check, install, registration) when the registration was never finished or the
// computer was removed in the panel.

part of 'sense_install_wizard.dart';

/// What the setup file does on a computer that already has a Sense role.
enum SenseUpgradeMode {
  /// No role installed (or nothing to compare): the normal wizard.
  none,

  /// An older version is installed: the upgrade screen.
  upgrade,

  /// The same or a newer version is installed: only the information, nothing is done.
  current,
}

/// Pure (Windows): `installed` = HKLM `Version` (0 = version 2 or older, which wrote none),
/// `current` = this setup file's version (0 = a build without a Sense version: the normal
/// wizard, as before).
SenseUpgradeMode senseUpgradeMode(
    {required bool roleInstalled,
    required int installed,
    required int current}) {
  if (!roleInstalled || current <= 0) return SenseUpgradeMode.none;
  return installed >= current
      ? SenseUpgradeMode.current
      : SenseUpgradeMode.upgrade;
}

/// Sense Remote (Sürüm 20): what the setup page reads about this computer's role.
/// [coreRole] = the core's installed role (`crate::sense::installed_role()`: Windows HKLM
/// `Role`, macOS the root-owned state file). The three locks are the hard settings at start
/// (`src/sense.rs` `role_settings`); since Sürüm 14 they are on without a role as well (closed
/// default), so they never say whether a role is installed.
class SenseInstallRoleSignals {
  const SenseInstallRoleSignals(
      {required this.coreRole,
      required this.incomingOnly,
      required this.outgoingOnly,
      required this.settingsDisabled});

  final bool coreRole;
  final bool incomingOnly;
  final bool outgoingOnly;
  final bool settingsDisabled;

  /// Host side of the installed role (shown on the upgrade screen).
  bool get host => !outgoingOnly;

  /// Controller side of the installed role (shown on the upgrade screen).
  bool get controller => !incomingOnly;
}

/// Pure: whether the setup page treats this computer as one with an installed Sense role. Only
/// the core answers; the locks are on without a role too (Sürüm 20: they opened the upgrade
/// screen on a computer that never had Sense Remote).
bool senseInstallRoleInstalled(SenseInstallRoleSignals role) => role.coreRole;

/// Pure (Windows): [senseUpgradeMode] for the signals the setup page read.
SenseUpgradeMode senseInstallUpgradeMode(
        {required SenseInstallRoleSignals role,
        required int installed,
        required int current}) =>
    senseUpgradeMode(
        roleInstalled: senseInstallRoleInstalled(role),
        installed: installed,
        current: current);

/// Pure (macOS start-up): on macOS the app itself is the setup file, so the setup page opens
/// instead of the main window when no role is installed (the wizard; Windows gets there with the
/// `--install` argument of the setup exe), when the new app was dragged over an installed one and
/// the move is not finished ([needsMove], "Geçişi tamamla"), or when the registration was never
/// finished (Sürüm 21, KG-1). [reason] = `main_sense_unconfigured_state`: a role that can not be
/// read is not "no role" (KG-4): the main window shows its locked "Rol okunamadı" screen.
bool senseMacBootOpensSetup(
        {required bool roleInstalled,
        required String reason,
        required bool needsMove,
        required bool registeredLately}) =>
    roleInstalled
        ? needsMove || senseNeverRegistered(reason: reason, registeredLately: registeredLately)
        : reason == 'no_role';

/// Pure (Sürüm 21, KG-1, macOS): the registration was never finished. Only the core's stored
/// `no_envelope` says so (no signed panel envelope was ever applied here): it does not depend on the
/// network now, and a computer the panel knows keeps its envelope while offline. An unreadable
/// envelope or a failed read is not it. [registeredLately]: registered a moment ago, the first
/// envelope is still on its way.
bool senseNeverRegistered({required String reason, required bool registeredLately}) =>
    reason == 'no_envelope' && !registeredLately;

/// Pure: the `reason` of `main_sense_unconfigured_state`; '' when it says none or can not be read.
String senseInstallReason(String json) {
  try {
    final value = jsonDecode(json);
    final reason = value is Map ? value['reason'] : null;
    return reason is String ? reason : '';
  } catch (_) {
    return '';
  }
}

/// How long a registration counts as "lately" ([senseRegisteredLately]).
const Duration kSenseRegisteredLately = Duration(hours: 24);

/// Pure: [stored] = local option `sense-registered-at` (Unix seconds, `src/sense/enroll.rs`).
bool senseRegisteredLately(String stored, int nowSeconds) {
  final at = int.tryParse(stored);
  if (at == null) return false;
  final age = nowSeconds - at;
  return age >= 0 && age <= kSenseRegisteredLately.inSeconds;
}

/// Pure (Sürüm 21, KG-1): whether the upgrade screen offers "Panele yeniden kaydet". The person
/// chooses it; nothing is registered without the wizard's sign-in. Windows: only when this setup file
/// is the installed version (an older file would install itself over a newer version) or, before
/// an update, when no envelope was ever applied. macOS: the app is its own setup file.
bool senseOffersReregister(
        {required bool mac,
        required int installed,
        required int current,
        required String reason}) =>
    mac ||
    installed == current ||
    (installed < current && reason == 'no_envelope');

/// Pure (macOS setup page): the upgrade ("Geçişi tamamla") instead of the wizard only on a
/// computer with an installed role whose bundle still has to be moved.
bool senseMacOffersUpgrade(
        {required SenseInstallRoleSignals role,
        required int current,
        required bool needsMove}) =>
    senseInstallRoleInstalled(role) && current > 0 && needsMove;

/// Pure (macOS): output of `stat -f '%u %Lp'` for the paths root executes. Trusted when every
/// one of the `expected` lines is owned by uid 0 and not writable by group or others (the rule
/// of `bundle_file_trusted` in `src/sense/identity/mac_script.rs`). Anything unreadable counts
/// as trusted: the screen is offered only when the move is clearly needed.
bool senseMacBundleTrusted(String statOutput, int expected) {
  final lines = statOutput
      .split('\n')
      .map((line) => line.trim())
      .where((line) => line.isNotEmpty)
      .toList();
  if (lines.length != expected) return true;
  for (final line in lines) {
    final parts = line.split(' ');
    if (parts.length != 2) return true;
    final uid = int.tryParse(parts[0]);
    final mode = int.tryParse(parts[1], radix: 8);
    if (uid == null || mode == null) return true;
    if (uid != 0 || mode & 0x12 != 0) return false; // 0o022
  }
  return true;
}

/// The upgrade the setup page hands to the wizard.
class SenseUpgrade {
  const SenseUpgrade({
    required this.mode,
    required this.installed,
    required this.current,
    required this.host,
    required this.controller,
    required this.run,
    this.onReregister,
  });

  /// [SenseUpgradeMode.upgrade] or [SenseUpgradeMode.current].
  final SenseUpgradeMode mode;

  /// Installed version; 0 = version 2 or older.
  final int installed;

  /// Version of this setup file / app.
  final int current;

  /// The installed role (for the macOS permissions).
  final bool host;
  final bool controller;

  /// `install_sense_upgrade_in_place`: "", `cancelled`, `not_installed`, `not_newer`, `failed`.
  final Future<String> Function() run;

  /// "Panele yeniden kaydet": opens the normal wizard; null = not offered ([senseOffersReregister]).
  final VoidCallback? onReregister;
}

String _fromVersion(SenseUpgrade u) => '${u.installed > 0 ? u.installed : 2}';

extension _SenseInstallUpgradeSteps on _SenseInstallWizardState {
  SenseUpgrade get _upgrade => widget.upgrade!;

  // Not when the installed version turned out to be newer than this setup file.
  bool get _reregisterOffered => _upgrade.onReregister != null && !_upgradeNotNewer;

  Widget _reregisterButton() => _button(
      _t('reregister'), _upgradeRunning ? null : _upgrade.onReregister,
      key: const Key('sense-upgrade-reregister'));

  Future<void> _runUpgrade() async {
    if (_upgradeRunning) return;
    _update(() {
      _upgradeRunning = true;
      _upgradeError = '';
    });
    String code;
    try {
      code = await _upgrade.run();
    } catch (_) {
      code = 'failed';
    }
    if (!mounted) return;
    _update(() {
      _upgradeRunning = false;
      if (code.isEmpty) {
        if (widget.mac) {
          _step = SenseInstallStep.permissions;
        } else {
          _upgradeDone = true;
        }
      } else if (code == 'not_newer') {
        _upgradeNotNewer = true;
      } else {
        _upgradeError = code;
      }
    });
    if (code.isEmpty && widget.mac) _startPermissionPoll();
  }

  (List<Widget>, List<Widget>) _upgradePage() {
    if (_upgradeDone) return _upgradeDonePage();
    final upgrade = _upgrade;
    if (upgrade.mode == SenseUpgradeMode.current || _upgradeNotNewer) {
      final n = '${upgrade.installed}';
      return (
        [
          _header([
            (_t('upgrade-current-title-a', {'n': n}), true),
            (_t('upgrade-current-title-b'), false),
          ], _t('upgrade-current-lead', {'n': n})),
          if (_reregisterOffered) _hint(_t('reregister-hint')),
        ],
        [
          const Spacer(),
          if (_reregisterOffered) _reregisterButton(),
          _button(_t('close'), _close, primary: true, key: const Key('sense-upgrade-close')),
        ],
      );
    }
    final mac = widget.mac;
    final error = _upgradeError;
    final to = '${upgrade.current}';
    return (
      [
        _header([(_t('upgrade-title-a'), false), (_t('upgrade-title-b'), true)],
            _t('upgrade-lead', {'from': _fromVersion(upgrade), 'to': to})),
        _box(
          Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            const SizedBox(height: 8),
            _tiles([
              (_t('upgrade-installed'), _t('upgrade-version', {'n': _fromVersion(upgrade)}), null),
              (_t('upgrade-target'), _t('upgrade-version', {'n': to}), SenseLevel.ok),
              (_t('upgrade-login'), _t('upgrade-login-value'), null),
            ], valueSize: SenseFontSize.categoryTitle),
            const SizedBox(height: 8),
            _hint(_t(mac ? 'upgrade-note-mac' : 'upgrade-note'),
                key: const Key('sense-upgrade-note')),
            if (_reregisterOffered) _hint(_t('reregister-hint')),
          ]),
          key: const Key('sense-upgrade-box'),
        ),
        if (_upgradeRunning) _progress(_t('upgrade-running'), key: const Key('sense-upgrade-running')),
        if (error.isNotEmpty)
          _statusBox(SenseLevel.hot, _t('upgrade-error'), [
            _meta(_t(error == 'cancelled' || error == 'not_installed'
                ? 'upgrade-error-$error'
                : 'upgrade-error-failed'))
          ], key: const Key('sense-upgrade-error')),
      ],
      [
        const Spacer(),
        if (_reregisterOffered) _reregisterButton(),
        _button(_t('close'), _upgradeRunning ? null : _close,
            key: const Key('sense-upgrade-cancel')),
        _button(_t(mac ? 'upgrade-mac-start' : 'upgrade-start'),
            _upgradeRunning ? null : _runUpgrade,
            primary: true, key: const Key('sense-upgrade-start')),
      ],
    );
  }

  (List<Widget>, List<Widget>) _upgradeDonePage() {
    final mac = widget.mac;
    final to = '${_upgrade.current}';
    final lines = [
      _t(mac ? 'upgrade-done-lead-mac' : 'upgrade-done-lead', {'to': to}),
      if (_permissionsSkipped) _t('done-permissions-missing'),
    ];
    return (
      [
        _resultPage(_t(mac ? 'upgrade-done-title-mac' : 'upgrade-done-title'), lines,
            key: const Key('sense-upgrade-done')),
      ],
      [
        const Spacer(),
        // macOS: the wizard runs inside the app, so it leaves through `finish` (a Controller
        // may open the app); Windows: the setup file only closes.
        if (mac && _controller) ...[
          _button(_t('close'), () => widget.backend.finish(false),
              key: const Key('sense-upgrade-finish-close')),
          _button(_t('open-app'), () => widget.backend.finish(true),
              primary: true, key: const Key('sense-upgrade-finish-open')),
        ] else
          _button(_t('close'),
              mac ? () => widget.backend.finish(false) : () => widget.onClose?.call(),
              primary: true, key: const Key('sense-upgrade-finish-close')),
      ],
    );
  }
}
