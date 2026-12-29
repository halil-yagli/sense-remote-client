// Sense Remote: the session's three sheets on the iPhone — Ekranlar, Sohbet, Diğer
// (prototype `ipScr`, `ipChat`, `ipMore`).
import 'package:flutter/material.dart';

import '../../screens/session/sense_remote_map.dart' show SenseMapDisplay, senseMapLayout;
import '../../screens/shared/chat/chat_controller.dart';
import '../../screens/shared/chat/chat_entry.dart';
import '../../sense.dart';
import '../../strings/mobile.dart';
import '../../strings/session.dart';
import '../mobile_sheet.dart';
import '../mobile_ui.dart';

/// "2 · Ana salon" / "1 · Ana ekran" / "Ekran 3".
String senseMobileScreenTitle(SenseMapDisplay d, String name, {bool long = false}) {
  final n = long ? SenseMobileStrings.screen(d.index + 1) : '${d.index + 1}';
  if (name.trim().isNotEmpty) return '$n · ${name.trim()}';
  if (d.primary) return '$n · ${SenseMobileStrings.primary}';
  return SenseMobileStrings.screen(d.index + 1);
}

class SenseMobileScreensSheet extends StatelessWidget {
  const SenseMobileScreensSheet({
    super.key,
    required this.displays,
    required this.names,
    required this.current,
    required this.locked,
    required this.onPick,
    required this.onClose,
  });

  final List<SenseMapDisplay> displays;

  /// Name of each display, empty when the computer did not send one.
  final List<String> names;
  final int current;

  /// Ghost mode holds the screen: another one cannot be opened.
  final bool locked;
  final ValueChanged<int> onPick;
  final VoidCallback onClose;

  static const double _mapHeight = 150;

  @override
  Widget build(BuildContext context) => SenseMobileSheet(
        title: SenseMobileStrings.screensAction,
        sub: SenseMobileStrings.screensSub(displays.length),
        onClose: onClose,
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          LayoutBuilder(builder: (context, box) {
            final rects = senseMapLayout(displays, Size(box.maxWidth, _mapHeight), pad: 14, gap: 2);
            return Container(
              height: _mapHeight,
              decoration: BoxDecoration(
                color: SenseColors.bg,
                borderRadius: BorderRadius.circular(SenseMobileSize.controlRadius),
              ),
              child: Stack(children: [
                for (var i = 0; i < displays.length; i++)
                  Positioned.fromRect(rect: rects[i], child: _mapCell(displays[i])),
              ]),
            );
          }),
          const SizedBox(height: 12),
          if (locked) ...[
            Text(SenseMobileStrings.screensLocked,
                style: senseMobileText(SenseMobileSize.small, color: SenseColors.warn, height: 1.4)),
            const SizedBox(height: 12),
          ],
          SenseMobileCard(children: [
            for (var i = 0; i < displays.length; i++)
              SenseMobileRow(
                key: Key('sense-m-screen-$i'),
                title: senseMobileScreenTitle(displays[i], i < names.length ? names[i] : ''),
                value: displays[i].index == current ? SenseMobileStrings.open : null,
                valueColor: SenseColors.text,
                selected: displays[i].index == current,
                onTap: locked && displays[i].index != current ? null : () => onPick(displays[i].index),
              ),
          ]),
        ]),
      );

  Widget _mapCell(SenseMapDisplay d) {
    final on = d.index == current;
    return ExcludeSemantics(
      // The rows below say the same to VoiceOver.
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: locked && !on ? null : () => onPick(d.index),
        child: Container(
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: on ? SenseColors.text : SenseColors.raised,
            borderRadius: BorderRadius.circular(6),
            border: Border.all(color: on ? SenseColors.text : SenseColors.lineStrong),
          ),
          child: Text('${d.index + 1}',
              style: senseMobileText(SenseMobileSize.group,
                  weight: SenseFontWeight.bold, color: on ? SenseColors.bg : SenseColors.textSecondary)),
        ),
      ),
    );
  }
}

class SenseMobileChatSheet extends StatefulWidget {
  const SenseMobileChatSheet({super.key, required this.name, required this.chat, required this.onClose});

  final String name;
  final SenseChatController chat;
  final VoidCallback onClose;

  @override
  State<SenseMobileChatSheet> createState() => _SenseMobileChatSheetState();
}

class _SenseMobileChatSheetState extends State<SenseMobileChatSheet> {
  final TextEditingController _text = TextEditingController();

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  void _send() {
    if (!widget.chat.send(_text.text)) return;
    setState(_text.clear);
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
        animation: widget.chat,
        builder: (context, _) {
          final rows = widget.chat.entries.whereType<SenseChatText>().toList();
          return SenseMobileSheet(
            title: SenseMobileStrings.chat,
            sub: SenseMobileStrings.chatWith(widget.name),
            onClose: widget.onClose,
            footer: SenseMobileField(
              key: const Key('sense-m-chat-field'),
              controller: _text,
              hint: SenseMobileStrings.chatHint,
              action: TextInputAction.send,
              onChanged: (_) => setState(() {}),
              onSubmitted: (_) => _send(),
              trailing: SenseInteractive(
                key: const Key('sense-m-chat-send'),
                onTap: _text.text.trim().isEmpty ? null : _send,
                builder: (context, s) => Container(
                  height: SenseMobileSize.touch,
                  alignment: Alignment.center,
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  child: Text(SenseMobileStrings.send,
                      style: senseMobileText(SenseMobileSize.body,
                          weight: SenseFontWeight.bold,
                          color: s.enabled ? SenseColors.text : SenseColors.textDim)),
                ),
              ),
            ),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              if (rows.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 22),
                  child: Text(SenseMobileStrings.chatEmpty,
                      textAlign: TextAlign.center,
                      style: senseMobileText(SenseMobileSize.action, color: SenseColors.textMuted)),
                ),
              for (final e in rows) _bubble(e),
              Text(SenseMobileStrings.chatGone,
                  style: senseMobileText(SenseMobileSize.small, color: SenseColors.textMuted)),
              const SizedBox(height: 4),
            ]),
          );
        },
      );

  Widget _bubble(SenseChatText e) => Align(
        alignment: e.mine ? Alignment.centerRight : Alignment.centerLeft,
        child: Container(
          margin: const EdgeInsets.only(bottom: 12),
          padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 9),
          constraints: const BoxConstraints(maxWidth: 280),
          decoration: BoxDecoration(
            color: e.mine ? SenseColors.text : SenseColors.raised,
            borderRadius: BorderRadius.circular(SenseMobileSize.controlRadius),
          ),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            Text(e.text,
                style: senseMobileText(SenseMobileSize.body,
                    color: e.mine ? SenseColors.bg : SenseColors.text, height: 1.35)),
            Text(e.mine ? SenseMobileStrings.me : SenseMobileStrings.them,
                style: senseMobileText(SenseMobileSize.tiny,
                    color: e.mine ? SenseColors.textOnLightDim : SenseColors.textMuted)),
          ]),
        ),
      );
}

class SenseMobileMoreSheet extends StatefulWidget {
  const SenseMobileMoreSheet({
    super.key,
    required this.name,
    required this.ghostOn,
    required this.ghostNote,
    required this.onGhost,
    required this.direct,
    required this.onDirect,
    required this.onCtrlAltDel,
    required this.onLock,
    required this.path,
    required this.latency,
    required this.rate,
    required this.onClose,
  });

  final String name;
  final bool ghostOn;

  /// Why ghost mode did not change, or cannot be used here.
  final String? ghostNote;

  /// Null = not available on this connection.
  final ValueChanged<bool>? onGhost;
  final bool direct;

  /// Null = this computer has only one way.
  final ValueChanged<bool>? onDirect;
  final VoidCallback? onCtrlAltDel;
  final VoidCallback? onLock;
  final String path;
  final String latency;
  final String rate;
  final VoidCallback onClose;

  @override
  State<SenseMobileMoreSheet> createState() => _SenseMobileMoreSheetState();
}

class _SenseMobileMoreSheetState extends State<SenseMobileMoreSheet> {
  bool _askLock = false;

  @override
  Widget build(BuildContext context) => SenseMobileSheet(
        title: SenseMobileStrings.more,
        sub: widget.name,
        onClose: widget.onClose,
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          SenseMobileCard(children: [
            SenseMobileSwitchRow(
              key: const Key('sense-m-ghost'),
              title: SenseMobileStrings.ghost,
              sub: widget.ghostNote ?? SenseMobileStrings.ghostSub,
              value: widget.ghostOn,
              onChanged: widget.onGhost,
            ),
            if (widget.onDirect != null)
              SenseMobileRow(
                key: const Key('sense-m-direct'),
                title: SenseMobileStrings.touch,
                value: widget.direct ? SenseMobileStrings.touchDirect : SenseMobileStrings.pad,
                onTap: () => widget.onDirect!(!widget.direct),
              ),
          ]),
          const SizedBox(height: 12),
          if (widget.onCtrlAltDel != null || widget.onLock != null) ...[
            SenseMobileCard(children: [
              if (widget.onCtrlAltDel != null)
                SenseMobileRow(title: SenseMobileStrings.sendCtrlAltDel, onTap: widget.onCtrlAltDel),
              if (widget.onLock != null)
                _askLock
                    ? _lockQuestion()
                    : SenseMobileRow(
                        key: const Key('sense-m-lock'),
                        title: SenseMobileStrings.lock,
                        onTap: () => setState(() => _askLock = true)),
            ]),
            const SizedBox(height: 12),
          ],
          SenseMobileCard(children: [
            SenseMobileRow(title: SenseMobileStrings.path, value: widget.path),
            SenseMobileRow(title: SenseMobileStrings.latency, value: widget.latency),
            SenseMobileRow(title: SenseMobileStrings.rate, value: widget.rate),
          ]),
        ]),
      );

  /// Second step in place (T7): the person on site then needs their password.
  Widget _lockQuestion() => Padding(
        padding: const EdgeInsets.all(14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(SenseSessionStrings.lockConfirm, style: senseMobileText(SenseMobileSize.body, weight: SenseFontWeight.medium)),
          Text(SenseSessionStrings.lockConfirmDetail,
              style: senseMobileText(SenseMobileSize.small, color: SenseColors.textMuted, height: 1.4)),
          const SizedBox(height: 10),
          Row(children: [
            Expanded(
              child: SenseMobileButton(
                label: SenseMobileStrings.giveUp,
                height: SenseMobileSize.touch,
                size: SenseMobileSize.body,
                onTap: () => setState(() => _askLock = false),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: SenseMobileButton(
                key: const Key('sense-m-lock-go'),
                label: SenseSessionStrings.lockGo,
                kind: SenseMobileButtonKind.danger,
                height: SenseMobileSize.touch,
                size: SenseMobileSize.body,
                onTap: () {
                  setState(() => _askLock = false);
                  widget.onLock?.call();
                },
              ),
            ),
          ]),
        ]),
      );
}
