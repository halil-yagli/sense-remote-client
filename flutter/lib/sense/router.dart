// Sense Remote (A2c): main entry and routing.
//
// - Role → home screen (role from `senseHomeRoleFrom`). Each B/C screen is
//   registered in [senseRegisterScreens] with one line (see [SenseEntry]).
// - Sürüm 14 (#190, YH K8, G1): no role, an unreadable role or an invalid role
//   opens only the locked "Bu bilgisayar kurulmamış" screen. The stock RustDesk
//   pages are never a fallback any more (fail closed); a missing entry is
//   locked too.
// - Opening screen (YH T8): [SenseSplashGate] wraps the main window. It shows
//   [SenseSplash] at start, after an update ("Sürüm N kuruluyor · Sense Remote
//   yeniden açılıyor") and whenever [senseShowSplash] is called (e.g. after a
//   role change, `SenseCommonStrings.splashRoleChange`).
//
// Only dark theme (T1), only Turkish (T2). main.dart is not touched by B or C.
import 'dart:async';
import 'dart:io' show Platform, exit;

import 'package:flutter/widgets.dart';

import '../models/platform_model.dart';

import 'screens/controller/about/sense_about_page.dart' show senseAboutScreen;
import 'screens/controller/sense_home_strings.dart' show SenseHomeRole;
import 'screens/controller/settings/sense_settings_page.dart' show senseControllerSettingsScreen;
import 'screens/controller/shell/controller_shell.dart' show senseControllerScreen;
import 'screens/host/shell/host_shell.dart' show senseHostScreen;
import 'screens/splash/sense_splash.dart';
import 'screens/unconfigured/sense_unconfigured_page.dart';
import 'strings/common.dart';
import 'tokens/sense_tokens.dart';

// Sense Remote (D3f): main.dart starts the macOS app menu's channel with one line.
export 'platform/sense_mac_menu.dart' show senseListenMacMenu;
// Sense Remote (Sürüm 14, #190): main.dart reads the "kurulmamış" state once at start.
export 'screens/unconfigured/sense_unconfigured_page.dart'
    show SenseUnconfiguredReason, senseUnconfiguredReasonFor, senseSizeUnconfiguredWindow;

/// Entry points the B/C screens provide. Expected functions (by name):
/// - [hostHome]: `Widget senseHostScreen()` — B2, `screens/host/` (H1, H2).
/// - [controllerHome]: `Widget senseControllerScreen()` — B3,
///   `screens/controller/shell/` (C1 sign-in → C2 Bilgisayarlar; Host +
///   Controller opens here too, B2's Host card lives inside it).
/// - [controllerSettings]: `Widget senseControllerSettingsScreen()` — B4,
///   `screens/controller/settings/` (C3; never from a Host).
/// - [about]: `Widget senseAboutScreen()` — B4, `screens/controller/about/`
///   (C4; Host reaches only this, H1 risk).
enum SenseEntry { hostHome, controllerHome, controllerSettings, about }

typedef SenseEntryBuilder = Widget Function();

final Map<SenseEntry, SenseEntryBuilder> _entries = {};

/// Registers (or replaces) the builder of [entry].
void senseRegisterEntry(SenseEntry entry, SenseEntryBuilder builder) =>
    _entries[entry] = builder;

/// Registers the B/C entries; main.dart calls it once before the first frame.
/// B/C add their line here when their screen lands, e.g.
/// `senseRegisterEntry(SenseEntry.hostHome, senseHostScreen);`
void senseRegisterScreens() {
  senseRegisterEntry(SenseEntry.hostHome, senseHostScreen);
  senseRegisterEntry(SenseEntry.controllerHome, senseControllerScreen);
  senseRegisterEntry(SenseEntry.controllerSettings, senseControllerSettingsScreen);
  senseRegisterEntry(SenseEntry.about, senseAboutScreen);
}

/// Removes every registered entry (tests).
@visibleForTesting
void senseClearEntries() => _entries.clear();

/// The registered builder of [entry], or null while it is missing.
SenseEntryBuilder? senseEntry(SenseEntry entry) => _entries[entry];

/// Pure: which entry is the home screen of [role]; null = no Sense home
/// (not installed).
SenseEntry? senseHomeEntryFor(SenseHomeRole role) {
  switch (role) {
    case SenseHomeRole.host:
      return SenseEntry.hostHome;
    case SenseHomeRole.controller:
    case SenseHomeRole.both:
      return SenseEntry.controllerHome;
    case SenseHomeRole.none:
      return null;
  }
}

/// Builds the "kurulmamış" screen (tests replace it to avoid window calls).
@visibleForTesting
Widget Function(SenseUnconfiguredReason reason) senseUnconfiguredBuilder =
    (reason) => SenseUnconfiguredScreen(reason: reason, mac: Platform.isMacOS);

/// Home screen of [role]: the registered B/C entry. Sürüm 14 (#190): when
/// [unconfigured] is set (native state, `main_sense_unconfigured_state`), when
/// there is no role, or when the role's entry is missing, the locked
/// "kurulmamış" screen — never the stock RustDesk pages.
Widget senseHomeFor(SenseHomeRole role, {SenseUnconfiguredReason? unconfigured}) {
  final reason = unconfigured ??
      (role == SenseHomeRole.none ? SenseUnconfiguredReason.noRole : null);
  if (reason != null) return senseUnconfiguredBuilder(reason);
  final entry = senseHomeEntryFor(role);
  final builder = entry == null ? null : _entries[entry];
  return builder != null
      ? builder()
      : senseUnconfiguredBuilder(SenseUnconfiguredReason.unreadable);
}

/// Sürüm 14 (K-1 "Tamamen kaldır", #190; YH G4, C1): a connection window may be
/// opened from a link or the command line (`--connect`, `senseremote://`) only
/// by a Controller (or Host + Controller) signed in with a Sense account.
bool senseMayOpenConnection({required SenseHomeRole role, required bool signedIn}) =>
    signedIn && (role == SenseHomeRole.controller || role == SenseHomeRole.both);

/// Sürüm 14 (K-1): the local option that holds the Sense sign-in. Both Sense sign-ins write it:
/// the Controller's "Google ile giriş yap" (`mainAccountAuth(rememberMe: true)` →
/// `hbbs_http/account.rs` `LocalConfig::set_option("access_token", …)`) and the setup wizard
/// (`sense::enroll::save_sign_in`); signing out empties it (`UserModel.reset`). The value never
/// leaves the core's options; only whether it is empty is read here.
const String kSenseSignInOption = 'access_token';

/// Sürüm 14 (K-1): [senseMayOpenConnection] read from this computer ([role] from the hard
/// settings, [option] = the local options). Any read error refuses (fail closed).
bool senseLinkAllowed(
    {required SenseHomeRole Function() role, required String Function(String key) option}) {
  try {
    return senseMayOpenConnection(role: role(), signedIn: option(kSenseSignInOption).isNotEmpty);
  } catch (_) {
    return false;
  }
}

/// What the opening screen shows.
@immutable
class SenseSplashRequest {
  const SenseSplashRequest({this.updatingToVersion, this.message});
  final int? updatingToVersion;
  final String? message;
}

/// Sense Remote (D3f): the open shell shows its Hakkında page whenever this
/// changes (macOS app menu "Sense Remote Hakkında", `sense_mac_menu.dart`).
final ValueNotifier<int> senseAboutRequest = ValueNotifier<int>(0);

/// Asks the open shell (Host or Controller) for its Hakkında page.
void senseShowAbout() => senseAboutRequest.value++;

/// The splash currently asked for; null = none.
final ValueNotifier<SenseSplashRequest?> senseSplashRequest =
    ValueNotifier<SenseSplashRequest?>(null);

/// Shows the opening screen over the main window (one breath, then fades).
/// [message] e.g. `SenseCommonStrings.splashRoleChange`; [updatingToVersion]
/// shows the update text.
void senseShowSplash({String? message, int? updatingToVersion}) =>
    senseSplashRequest.value = SenseSplashRequest(
        message: message, updatingToVersion: updatingToVersion);

/// Sense Remote (D3b): the service stored the new role. The opening screen
/// covers the window for one breath ("Rol uygulanıyor · Sense Remote yeni
/// rolle açılıyor"), then the app starts again so the new role's shell opens
/// (the home screen is chosen once, at start).
void senseRoleChangeReopen() {
  senseShowSplash(message: SenseCommonStrings.splashRoleChange);
  Timer(SenseMotion.breatheFast.duration, () => senseReopenApp());
}

/// Starts the app again and ends this process; when the helper can not be
/// started the window stays (the role is applied at the next start). Tests
/// replace it.
@visibleForTesting
Future<void> Function() senseReopenApp = _reopenApp;

Future<void> _reopenApp() async {
  final error = await bind.mainSenseRoleReopen();
  if (error.isEmpty) exit(0);
}

/// Pure: the version just installed when the app opens right after an update
/// (`main_sense_update_status` `last_result`: state installed, [atSeconds]
/// within two minutes of [nowSeconds] either way — the updater stamps it when
/// the new version is healthy, about when the window opens); null otherwise.
int? senseJustUpdatedTo(
    {required bool installed,
    required int? to,
    required int? atSeconds,
    required int nowSeconds}) {
  if (!installed || to == null || atSeconds == null) return null;
  return (nowSeconds - atSeconds).abs() <= kSenseJustUpdatedWindowSeconds
      ? to
      : null;
}

/// How long after an update the start counts as "right after" (seconds).
const int kSenseJustUpdatedWindowSeconds = 2 * Duration.secondsPerMinute;

/// Wraps the main window: [SenseSplash] on top while a splash is asked for.
/// It stays one breath ([SenseMotion.breatheFast]) and fades out over
/// [SenseMotion.layerFade].
class SenseSplashGate extends StatefulWidget {
  const SenseSplashGate(
      {super.key,
      required this.child,
      this.showAtStart = true,
      this.updatingToVersion,
      this.animate = true});

  final Widget child;

  /// Opening screen at start (T8).
  final bool showAtStart;

  /// Set when the app opens right after an update.
  final int? updatingToVersion;

  /// False: no breathing/fade (still frames for tests).
  final bool animate;

  @override
  State<SenseSplashGate> createState() => _SenseSplashGateState();
}

class _SenseSplashGateState extends State<SenseSplashGate>
    with SingleTickerProviderStateMixin {
  late final AnimationController _out;
  Timer? _hold;
  SenseSplashRequest? _shown;
  int _serial = 0;

  @override
  void initState() {
    super.initState();
    _out = AnimationController(
        vsync: this, duration: SenseMotion.layerFade.duration)
      ..addStatusListener(_onFade);
    senseSplashRequest.addListener(_onRequest);
    if (widget.showAtStart || widget.updatingToVersion != null) {
      _show(SenseSplashRequest(updatingToVersion: widget.updatingToVersion));
    }
  }

  void _onRequest() {
    final r = senseSplashRequest.value;
    if (r != null) _show(r);
  }

  void _show(SenseSplashRequest r) {
    _hold?.cancel();
    _out.value = 0;
    setState(() {
      _serial++;
      _shown = r;
    });
    _hold = Timer(SenseMotion.breatheFast.duration, () {
      if (mounted) _out.forward();
    });
  }

  void _onFade(AnimationStatus status) {
    if (status != AnimationStatus.completed || !mounted) return;
    final r = _shown;
    setState(() => _shown = null);
    if (r != null && identical(senseSplashRequest.value, r)) {
      senseSplashRequest.value = null;
    }
  }

  @override
  void dispose() {
    _hold?.cancel();
    senseSplashRequest.removeListener(_onRequest);
    _out.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final shown = _shown;
    return Stack(
      textDirection: TextDirection.ltr,
      fit: StackFit.expand,
      children: [
        widget.child,
        if (shown != null)
          FadeTransition(
            key: const Key('sense-splash-gate'),
            opacity: ReverseAnimation(_out),
            // The window under it is not usable while the splash is up.
            child: AbsorbPointer(
                child: SenseSplash(
              key: ValueKey(_serial),
              updatingToVersion: shown.updatingToVersion,
              message: shown.message,
              animate: widget.animate,
            )),
          ),
      ],
    );
  }
}
