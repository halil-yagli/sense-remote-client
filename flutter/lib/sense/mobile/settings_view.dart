// Sense Remote: the iPhone app's settings (prototype `ipSettings`). Only what works is here:
// Face ID waits for native code (#198).
import 'package:flutter/material.dart';

import '../sense.dart';
import '../strings/mobile.dart';
import 'mobile_ui.dart';

class SenseMobileSettings extends StatefulWidget {
  const SenseMobileSettings({
    super.key,
    required this.account,
    required this.version,
    required this.ghostStart,
    required this.onGhostStart,
    required this.direct,
    required this.onDirect,
    required this.onLicenses,
    required this.onSource,
    required this.onSignOut,
  });

  final String account;
  final int? version;
  final bool ghostStart;
  final ValueChanged<bool> onGhostStart;

  /// A tap on the picture clicks there (instead of the touch pad).
  final bool direct;
  final ValueChanged<bool> onDirect;
  final VoidCallback onLicenses;
  final VoidCallback onSource;
  final Future<void> Function() onSignOut;

  @override
  State<SenseMobileSettings> createState() => _SenseMobileSettingsState();
}

class _SenseMobileSettingsState extends State<SenseMobileSettings> {
  bool _ask = false;
  bool _leaving = false;

  Future<void> _signOut() async {
    setState(() => _leaving = true);
    try {
      await widget.onSignOut();
    } finally {
      if (mounted) setState(() => _leaving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final account = <Widget>[
      _head(SenseMobileStrings.account),
      SenseMobileCard(children: [SenseMobileRow(title: widget.account)]),
    ];
    final remote = <Widget>[
      _head(SenseMobileStrings.remote),
      SenseMobileCard(children: [
        SenseMobileSwitchRow(
          title: SenseMobileStrings.ghostStart,
          sub: SenseMobileStrings.ghostSub,
          value: widget.ghostStart,
          onChanged: widget.onGhostStart,
        ),
        SenseMobileRow(
          key: const Key('sense-m-touch'),
          title: SenseMobileStrings.touch,
          value: widget.direct ? SenseMobileStrings.touchDirect : SenseMobileStrings.pad,
          onTap: () => widget.onDirect(!widget.direct),
        ),
      ]),
    ];
    final about = <Widget>[
      _head(SenseMobileStrings.about),
      SenseMobileCard(children: [
        SenseMobileRow(title: SenseMobileStrings.version, value: widget.version?.toString() ?? SenseMobileStrings.unknown),
        SenseMobileRow(
            title: SenseMobileStrings.licenses, value: SenseMobileStrings.openLink, onTap: widget.onLicenses),
        SenseMobileRow(title: SenseMobileStrings.source, value: SenseMobileStrings.openLink, onTap: widget.onSource),
      ]),
    ];
    final leave = <Widget>[
      const SizedBox(height: 22),
      // Leaving is asked in place (T7), not in a window.
      if (!_ask)
        SenseMobileButton(
          key: const Key('sense-m-signout'),
          label: SenseMobileStrings.signOut,
          kind: SenseMobileButtonKind.dangerText,
          onTap: () => setState(() => _ask = true),
        )
      else ...[
        Text(SenseMobileStrings.signOutQuestion,
            textAlign: TextAlign.center, style: senseMobileText(SenseMobileSize.body, weight: SenseFontWeight.medium)),
        const SizedBox(height: 10),
        Row(children: [
          Expanded(
            child: SenseMobileButton(
                label: SenseMobileStrings.giveUp, onTap: _leaving ? null : () => setState(() => _ask = false)),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: SenseMobileButton(
              key: const Key('sense-m-signout-go'),
              label: SenseMobileStrings.signOut,
              kind: SenseMobileButtonKind.danger,
              onTap: _leaving ? null : _signOut,
            ),
          ),
        ]),
      ],
    ];
    Widget column(List<Widget> children) =>
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children));
    return ListView(
      padding: const EdgeInsets.fromLTRB(SenseMobileSize.page, 10, SenseMobileSize.page, 24),
      children: [
        Semantics(
          header: true,
          child: Text(SenseMobileStrings.settings,
              style: senseMobileText(SenseMobileSize.h1, weight: SenseFontWeight.bold, height: 1.2)),
        ),
        if (senseMobileOnSide(context))
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            column([...account, ...about]),
            const SizedBox(width: SenseMobileSize.gap),
            column([...remote, ...leave]),
          ])
        else ...[...account, ...remote, ...about, ...leave],
      ],
    );
  }

  static Widget _head(String text) => Padding(
        padding: const EdgeInsets.fromLTRB(2, 22, 2, 8),
        child: Semantics(
          header: true,
          child: Text(text, style: senseMobileText(SenseMobileSize.group, weight: SenseFontWeight.bold)),
        ),
      );
}
