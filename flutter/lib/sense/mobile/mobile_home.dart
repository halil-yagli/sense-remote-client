// Sense Remote: first screen of the iPhone app (Controller only, #198): sign-in, then the two
// tabs. main.dart opens it on iOS only; desktop and Android keep their own home.
import 'dart:async' show unawaited;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show SystemUiOverlayStyle;
import 'package:get/get.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../common.dart' show gFFI;
import '../../consts.dart' show kOptionTouchMode;
import '../../models/platform_model.dart' show bind;
import '../components/sense_version_chip.dart' show senseAppVersion;
import '../screens/controller/sense_home_strings.dart' show kSenseLicenseUrl, kSenseSourceUrl;
import '../screens/controller/shell/account_box.dart' show SenseAccountBridge;
import '../screens/session/sense_remote_window.dart' show senseGhostStartWanted;
import '../sense.dart';
import '../strings/mobile.dart';
import 'computers_page.dart';
import 'login_view.dart';
import 'mobile_sheet.dart';
import 'mobile_ui.dart';
import 'session/session_page.dart' show senseMobileSigningOut;
import 'settings_view.dart';

/// Signing out on the phone also forgets the computers' passwords in its Keychain
/// (`FORGET_COMPUTERS` in `sense_secrets.rs`). A sign-in that only expired keeps them.
/// Again at the end: a connection that was just being made may have stored one meanwhile; no new
/// one opens until it is over.
Future<void> senseMobileSignOut(Future<void> Function() signOut) async {
  senseMobileSigningOut = true;
  try {
    await _forgetComputerPasswords();
    await signOut();
  } finally {
    senseMobileSigningOut = false;
    await _forgetComputerPasswords();
  }
}

Future<void> _forgetComputerPasswords() =>
    bind.mainSetLocalOption(key: 'sense-forget-computer-passwords', value: 'Y');

/// Whose passwords this phone keeps: another person's sign-in (the one before may only have
/// expired) starts without them.
@visibleForTesting
const String kSensePasswordsOfKey = 'sense-computer-passwords-of';

@visibleForTesting
Future<void> senseMobilePasswordsOf(String account) async {
  if (account.isEmpty || bind.mainGetLocalOption(key: kSensePasswordsOfKey) == account) return;
  await _forgetComputerPasswords();
  await bind.mainSetLocalOption(key: kSensePasswordsOfKey, value: account);
}

class SenseMobileHome extends StatefulWidget {
  const SenseMobileHome({super.key});

  @override
  State<SenseMobileHome> createState() => _SenseMobileHomeState();
}

class _SenseMobileHomeState extends State<SenseMobileHome> {
  late final List<Worker> _lists;

  @override
  void initState() {
    super.initState();
    final group = gFFI.groupModel;
    _lists = [ever(group.peers, _dropLate), ever(group.deviceGroups, _dropLate)];
  }

  /// A list the panel sent before the sign-out may arrive after it: nothing of it stays.
  void _dropLate(List<Object?> list) {
    if (list.isNotEmpty && !gFFI.userModel.isLogin) gFFI.groupModel.reset();
  }

  @override
  void dispose() {
    for (final w in _lists) {
      w.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnnotatedRegion<SystemUiOverlayStyle>(
        value: SystemUiOverlayStyle.light,
        child: Scaffold(
          backgroundColor: SenseColors.bg,
          resizeToAvoidBottomInset: false,
          body: SenseToastHost(
            child: Obx(() {
              final user = gFFI.userModel.userName.value;
              if (user.isEmpty) return const SenseMobileLogin();
              // Another person's sign-in starts with fresh lists.
              return _SignedIn(key: ValueKey(user), account: user);
            }),
          ),
        ),
      );
}

class _SignedIn extends StatefulWidget {
  const _SignedIn({super.key, required this.account});

  final String account;

  @override
  State<_SignedIn> createState() => _SignedInState();
}

class _SignedInState extends State<_SignedIn> {
  int _tab = 0;
  Widget? _sheet;
  late bool _ghost = senseGhostStartWanted();
  late bool _direct = bind.mainGetLocalOption(key: kOptionTouchMode) == 'Y';

  @override
  void initState() {
    super.initState();
    unawaited(senseMobilePasswordsOf(widget.account));
  }

  Future<void> _link(String url) async {
    var ok = false;
    try {
      ok = await launchUrl(Uri.parse(url), mode: LaunchMode.inAppBrowserView);
    } catch (_) {}
    if (!ok && mounted) SenseToast.show(context, SenseMobileStrings.linkFailed);
  }

  void _select(int tab) => setState(() {
        _tab = tab;
        // The switches may have been changed in a computer's sheet or in a session.
        _ghost = senseGhostStartWanted();
        _direct = bind.mainGetLocalOption(key: kOptionTouchMode) == 'Y';
      });

  @override
  Widget build(BuildContext context) => SenseMobileSheetHost(
        sheet: _sheet,
        onClose: () => setState(() => _sheet = null),
        page: SenseMobileTabs(
          selected: _tab,
          onSelect: _select,
          children: [
            SenseMobileComputersPage(account: widget.account, onSheet: (w) => setState(() => _sheet = w)),
            SenseMobileSettings(
              account: gFFI.userModel.displayNameOrUserName,
              version: senseAppVersion(),
              ghostStart: _ghost,
              onGhostStart: (v) {
                senseMobileSetGhostStart(v);
                setState(() => _ghost = v);
              },
              direct: _direct,
              onDirect: (v) {
                bind.mainSetLocalOption(key: kOptionTouchMode, value: v ? 'Y' : 'N');
                setState(() => _direct = v);
              },
              onLicenses: () => _link(kSenseLicenseUrl),
              onSource: () => _link(kSenseSourceUrl),
              onSignOut: () => senseMobileSignOut(const SenseAccountBridge().signOut),
            ),
          ],
        ),
      );
}

/// Page with the two tabs at the bottom (prototype `.ip-tabs`).
class SenseMobileTabs extends StatelessWidget {
  const SenseMobileTabs({super.key, required this.selected, required this.onSelect, required this.children});

  final int selected;
  final ValueChanged<int> onSelect;
  final List<Widget> children;

  static const List<String> _labels = [SenseMobileStrings.computers, SenseMobileStrings.settings];

  @override
  Widget build(BuildContext context) => Column(children: [
        Expanded(
          child: SafeArea(bottom: false, child: IndexedStack(index: selected, sizing: StackFit.expand, children: children)),
        ),
        DecoratedBox(
          decoration: const BoxDecoration(
            color: SenseColors.bg,
            border: Border(top: BorderSide(color: SenseColors.line)),
          ),
          child: SafeArea(
            top: false,
            child: SizedBox(
              // On its side the phone is low: the list needs the height.
              height: senseMobileOnSide(context) ? SenseMobileSize.touch : SenseMobileSize.tabBar,
              child: Row(children: [
                for (var i = 0; i < _labels.length; i++)
                  Expanded(
                    child: SenseInteractive(
                      key: Key('sense-m-tab-$i'),
                      onTap: () => onSelect(i),
                      selected: i == selected,
                      builder: (context, s) => Center(
                        child: Text(_labels[i],
                            style: senseMobileText(SenseMobileSize.action,
                                weight: i == selected ? SenseFontWeight.bold : SenseFontWeight.medium,
                                color: i == selected ? SenseColors.text : SenseColors.textMuted)),
                      ),
                    ),
                  ),
              ]),
            ),
          ),
        ),
      ]);
}
