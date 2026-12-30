// Sense Remote: one computer on the iPhone — its state and "Bağlan" (prototype `ipDetail`).
import 'package:flutter/material.dart';

import '../screens/controller/data/peers.dart';
import '../sense.dart';
import '../strings/controller.dart';
import '../strings/mobile.dart';
import 'computers_view.dart' show senseMobileWorstLine;
import 'mobile_sheet.dart';
import 'mobile_ui.dart';

class SenseMobileComputerSheet extends StatelessWidget {
  const SenseMobileComputerSheet({
    super.key,
    required this.computer,
    required this.project,
    required this.health,
    required this.canConnect,
    this.gone = false,
    required this.ghostStart,
    required this.onGhostStart,
    required this.onConnect,
    required this.onRelay,
    required this.onClose,
  });

  final SenseComputer computer;
  final String project;
  final SenseHealthCache health;
  final bool canConnect;

  /// It left the list while the sheet was open.
  final bool gone;
  final bool ghostStart;
  final ValueChanged<bool> onGhostStart;
  final VoidCallback onConnect;

  /// Over the relay server, for when the direct way hangs.
  final VoidCallback onRelay;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final c = computer;
    final h = health.of(c.id);
    final displays = c.displayCount ?? 0;
    final sub = [project, c.location, if (displays > 0) SenseMobileStrings.screens(displays)]
        .where((s) => s.isNotEmpty)
        .join(' · ');
    // On its side the sheet is low: what connects stays in sight.
    final side = senseMobileOnSide(context);
    return SenseMobileSheet(
      title: c.name,
      sub: sub,
      onClose: onClose,
      footer: side ? _connect(c, side: true) : null,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        _status(c, h),
        const SizedBox(height: 12),
        if (c.online && h != null && h.lines.isNotEmpty) ...[
          SenseMobileCard(children: [
            for (final l in h.lines)
              SenseMobileRow(
                title: l.label,
                value: l.value ?? SenseCommonStrings.unreadable,
                valueColor: switch (l.level) {
                  SenseLevel.hot => SenseColors.dangerText,
                  SenseLevel.warn => SenseColors.warn,
                  _ => SenseColors.textMuted,
                },
              ),
          ]),
          const SizedBox(height: 12),
        ],
        if (_open) ...[
          SenseMobileCard(children: [
            SenseMobileSwitchRow(
              key: const Key('sense-m-ghost-start'),
              title: SenseMobileStrings.ghostStart,
              sub: SenseMobileStrings.ghostSub,
              value: ghostStart,
              onChanged: onGhostStart,
            ),
          ]),
          const SizedBox(height: 12),
        ],
        if (!side) _connect(c),
      ]),
    );
  }

  bool get _open => computer.online && !computer.busy && canConnect && !gone;

  Widget _connect(SenseComputer c, {bool side = false}) {
    final connect = SenseMobileButton(
      key: const Key('sense-m-connect'),
      label: c.busy
          ? SenseMobileStrings.busy
          : c.online
              ? SenseMobileStrings.connect
              : SenseMobileStrings.tryAnyway,
      kind: c.online ? SenseMobileButtonKind.primary : SenseMobileButtonKind.normal,
      height: side ? 48 : SenseMobileSize.button,
      onTap: c.busy || gone || !canConnect ? null : onConnect,
    );
    final relay = SenseMobileButton(
        key: const Key('sense-m-connect-relay'),
        label: SenseControllerStrings.openRelay,
        height: 48,
        size: side ? SenseMobileSize.action : SenseMobileSize.body,
        onTap: onRelay);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
      if (gone || !canConnect) ...[
        Text(gone ? SenseMobileStrings.gone : SenseMobileStrings.noRight,
            textAlign: TextAlign.center,
            style: senseMobileText(SenseMobileSize.small, color: SenseColors.warn)),
        const SizedBox(height: 10),
      ],
      if (side && _open)
        Row(children: [Expanded(child: connect), const SizedBox(width: 10), Expanded(child: relay)])
      else ...[
        connect,
        if (_open) ...[const SizedBox(height: 10), relay],
      ],
    ]);
  }

  Widget _status(SenseComputer c, SenseComputerHealth? h) {
    if (!c.online) {
      final ago = senseAgoFrom(c.lastSeenAt ?? h?.lastSeenAt, health.now());
      return SenseMobileStatusBox(
          title: SenseMobileStrings.offTitle,
          text: ago == null ? SenseMobileStrings.offTextUnknown : SenseMobileStrings.offText(ago));
    }
    if (c.busy) {
      final who = c.busyBy ?? '';
      return SenseMobileStatusBox(
          title: SenseMobileStrings.busy,
          text: who.isEmpty ? SenseMobileStrings.busyTextUnknown : SenseMobileStrings.busyText(who),
          level: SenseLevel.warn);
    }
    final level = h?.level ?? SenseLevel.unknown;
    if (level == SenseLevel.unknown) {
      return const SenseMobileStatusBox(title: SenseMobileStrings.noData, text: SenseMobileStrings.noDataText);
    }
    final ago = senseAgoFrom(h!.at ?? h.lastSeenAt, health.now());
    if (level == SenseLevel.ok) {
      return SenseMobileStatusBox(
          title: SenseMobileStrings.healthy,
          text: ago == null ? '' : SenseMobileStrings.lastData(ago),
          level: level);
    }
    return SenseMobileStatusBox(
        title: SenseMobileStrings.attention,
        text: senseMobileWorstLine(h)?.$1 ?? (ago == null ? '' : SenseMobileStrings.lastData(ago)),
        level: level);
  }
}
