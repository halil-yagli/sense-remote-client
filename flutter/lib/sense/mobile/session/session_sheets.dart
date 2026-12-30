// Sense Remote: the session's own sheets on the iPhone — Ekranlar, Sohbet, Bağlantı
// (prototype `ipScr`, `ipChat`, `sh('info')`); Görüntü and Eylemler are in session_lists.dart.
import 'package:flutter/material.dart';

import '../../screens/session/layers/layer_strings.dart';
import '../../screens/session/sense_remote_map.dart' show SenseMapDisplay, senseMapLayout;
import '../../screens/shared/chat/chat_controller.dart';
import '../../screens/shared/chat/chat_entry.dart';
import '../../sense.dart';
import '../../strings/mobile.dart';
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
  /// Closer to the end than this still counts as reading the last message.
  static const double _nearEnd = 24;

  final TextEditingController _text = TextEditingController();
  final ScrollController _scroll = ScrollController();

  /// The last message is in sight and stays there; false once the person scrolled up.
  bool _follow = true;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(() => _follow = _scroll.position.extentAfter <= _nearEnd);
  }

  /// A new message, the keyboard or a turn of the phone changed what fits.
  bool _onMetrics(ScrollMetricsNotification n) {
    if (!_scroll.hasClients) return false;
    if (_scroll.position.extentAfter <= 0) {
      _follow = true;
    } else if (_follow) {
      _scroll.jumpTo(_scroll.position.maxScrollExtent);
    }
    return false;
  }

  @override
  void dispose() {
    _text.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _send() {
    _follow = true;
    if (!widget.chat.send(_text.text)) return;
    setState(_text.clear);
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
        animation: widget.chat,
        builder: (context, _) {
          final rows = [for (final e in widget.chat.entries) if (_row(e) case final row?) row];
          return NotificationListener<ScrollMetricsNotification>(
            onNotification: _onMetrics,
            child: _sheet(rows),
          );
        },
      );

  /// On its side the keyboard leaves room for little more than the last message.
  bool get _low => senseMobileOnSide(context) && MediaQuery.of(context).viewInsets.bottom > 0;

  Widget _sheet(List<Widget> rows) => SenseMobileSheet(
        title: SenseMobileStrings.chat,
        sub: _low ? null : SenseMobileStrings.chatWith(widget.name),
        onClose: widget.onClose,
        scroll: _scroll,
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
          ...rows,
          if (rows.isEmpty || !_low)
            Text(SenseMobileStrings.chatGone,
                style: senseMobileText(SenseMobileSize.small, color: SenseColors.textMuted)),
          const SizedBox(height: 4),
        ]),
      );

  Widget? _row(SenseChatEntry e) => switch (e) {
        SenseChatText() => _bubble(e, e.text),
        SenseChatFileEntry() => switch (widget.chat.job(e.jobId)) {
            final job? => _bubble(e, job.savedName, file: _fileLine(job)),
            null => null,
          },
        SenseChatNote() => null,
      };

  static String _fileLine(SenseFileJob j) => switch (j.state) {
        SenseFileState.ok when !j.mine => SenseMobileStrings.fileArrived,
        SenseFileState.err when !j.mine => SenseMobileStrings.fileFailed,
        _ => senseFileLine(j),
      };

  Widget _bubble(SenseChatEntry e, String text, {String? file}) => Align(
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
            Text(text,
                style: senseMobileText(SenseMobileSize.body,
                    weight: file == null ? SenseFontWeight.regular : SenseFontWeight.medium,
                    color: e.mine ? SenseColors.bg : SenseColors.text,
                    height: 1.35)),
            if (file != null)
              Text(file,
                  style: senseMobileText(SenseMobileSize.small,
                      color: e.mine ? SenseColors.textOnLightDim : SenseColors.textSecondary, height: 1.35)),
            Text(e.mine ? SenseMobileStrings.me : SenseMobileStrings.them,
                style: senseMobileText(SenseMobileSize.tiny,
                    color: e.mine ? SenseColors.textOnLightDim : SenseColors.textMuted)),
          ]),
        ),
      );
}

/// The connection itself: how good it is and what was measured.
class SenseMobileInfoSheet extends StatelessWidget {
  const SenseMobileInfoSheet({
    super.key,
    required this.name,
    required this.weak,
    required this.direct,
    required this.ms,
    required this.fps,
    required this.onClose,
  });

  final String name;
  final bool weak;

  /// Null = not known yet.
  final bool? direct;
  final int? ms;
  final int? fps;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final measured = ms != null || fps != null;
    return SenseMobileSheet(
      title: SenseMobileStrings.link,
      sub: name,
      onClose: onClose,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        SenseMobileStatusBox(
          title: weak
              ? SenseMobileStrings.weak
              : measured
                  ? SenseMobileStrings.linkGood
                  : SenseMobileStrings.statsNone,
          text: [
            if (direct != null) direct! ? SenseMobileStrings.linkDirect : SenseMobileStrings.linkRelay,
            if (ms != null) SenseLayerStrings.ms(ms!),
          ].join(', '),
          level: weak
              ? SenseLevel.warn
              : measured
                  ? SenseLevel.ok
                  : SenseLevel.unknown,
        ),
        const SizedBox(height: 12),
        SenseMobileCard(children: [
          SenseMobileRow(
              title: SenseMobileStrings.path,
              value: switch (direct) {
                true => SenseLayerStrings.rowPathDirect,
                false => SenseLayerStrings.rowPathRelay,
                null => SenseMobileStrings.unknown,
              }),
          SenseMobileRow(
              title: SenseMobileStrings.latency,
              value: ms == null ? SenseMobileStrings.unknown : SenseLayerStrings.ms(ms!)),
          SenseMobileRow(
              title: SenseMobileStrings.rate,
              value: fps == null ? SenseMobileStrings.unknown : SenseLayerStrings.fps(fps!)),
        ]),
      ]),
    );
  }
}
