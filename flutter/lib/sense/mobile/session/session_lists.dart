// Sense Remote: "Görüntü" and "Eylemler" on the iPhone (prototype `sh('view')`, `sh('act')`).
// The rows come from the desktop's lists (screens/session/lists): name, right, question and toast
// are theirs; here are only the choice of rows, their place and how a phone draws them.
import 'dart:async';

import 'package:flutter/material.dart';

import '../../diag_log.dart' show senseUiButton, senseUiSetting;
import '../../screens/session/lists/backend.dart';
import '../../screens/session/lists/favorites/catalog.dart' show SenseFavKeys, SenseFavPane;
import '../../screens/session/lists/favorites/favorites_model.dart';
import '../../screens/session/lists/list_model.dart';
import '../../screens/session/lists/list_specs.dart';
import '../../sense.dart';
import '../../strings/favorites.dart';
import '../../strings/mobile.dart';
import '../../strings/note.dart';
import '../../strings/session.dart';
import '../mobile_sheet.dart';
import '../mobile_ui.dart';

const String _where = 'mobile';

/// Rows of the desktop lists the phone has, in the order of the prototype.
const List<String> kSenseMobileViewRows = ['display.refresh', 'display.mute'];
const List<String> kSenseMobileActionRows = [
  'actions.ctrlAltDel',
  'actions.lock',
  'actions.typeClipboard',
  'actions.blockInput',
  _note,
  'actions.lockAfterEnd',
];
const String _note = 'actions.note';

/// The entries of [spec] with these [ids]; one the connection does not have is left out.
List<SenseListEntry> senseMobileEntries(SenseListSpec spec, List<String> ids) {
  final byId = {for (final e in spec.allEntries) e.id: e};
  return [for (final id in ids) if (byId[id] case final e?) e];
}

/// The person's shortcuts the phone can run: not the ones that need a pane of their own (ping,
/// window list), nor the two that stand in "Eylemler" right below.
List<SenseFavItem> senseMobileFavorites(SenseFavoritesModel? m) => m == null || !m.inputAllowed
    ? const []
    : [
        for (final f in m.mine)
          if (!f.pending &&
              f.available &&
              (f.pane == SenseFavPane.none || f.pane == SenseFavPane.ip) &&
              f.keys != SenseFavKeys.ctrlAltDel &&
              f.keys != SenseFavKeys.lockScreen)
            f,
      ];

/// A row that runs something; with a [question] it asks in place first (T7).
class SenseMobileAskRow extends StatefulWidget {
  const SenseMobileAskRow({
    super.key,
    required this.id,
    required this.title,
    this.sub,
    this.question,
    this.detail,
    this.go,
    this.danger = false,
    required this.onGo,
  });

  final String id;
  final String title;
  final String? sub;
  final String? question;
  final String? detail;
  final String? go;

  /// It cannot be taken back.
  final bool danger;
  final VoidCallback onGo;

  @override
  State<SenseMobileAskRow> createState() => _SenseMobileAskRowState();
}

class _SenseMobileAskRowState extends State<SenseMobileAskRow> {
  bool _asking = false;

  @override
  Widget build(BuildContext context) {
    final question = widget.question;
    if (question == null || !_asking) {
      return SenseMobileRow(
        key: Key('sense-m-${widget.id}'),
        title: widget.title,
        titleColor: widget.danger ? SenseColors.dangerText : SenseColors.text,
        sub: widget.sub,
        onTap: question == null ? widget.onGo : () => setState(() => _asking = true),
      );
    }
    final detail = widget.detail;
    return Padding(
      padding: const EdgeInsets.all(14),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text(question, style: senseMobileText(SenseMobileSize.body, weight: SenseFontWeight.medium)),
        if (detail != null && detail.isNotEmpty)
          Text(detail, style: senseMobileText(SenseMobileSize.small, color: SenseColors.textMuted, height: 1.4)),
        const SizedBox(height: 10),
        Row(children: [
          Expanded(
            child: SenseMobileButton(
              label: SenseMobileStrings.giveUp,
              height: SenseMobileSize.touch,
              size: SenseMobileSize.body,
              onTap: () => setState(() => _asking = false),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: SenseMobileButton(
              key: Key('sense-m-${widget.id}-go'),
              label: widget.go ?? widget.title,
              kind: widget.danger ? SenseMobileButtonKind.danger : SenseMobileButtonKind.primary,
              height: SenseMobileSize.touch,
              size: SenseMobileSize.body,
              onTap: () {
                setState(() => _asking = false);
                widget.onGo();
              },
            ),
          ),
        ]),
      ]),
    );
  }
}

/// One entry of a desktop list as a phone row (the rules of session_list.dart). [done] runs after
/// something was done once: the sheet closes. A switch leaves it open.
class SenseMobileEntry extends StatelessWidget {
  const SenseMobileEntry({super.key, required this.entry, required this.notify, required this.done});

  final SenseListEntry entry;
  final ValueChanged<String> notify;
  final VoidCallback done;

  @override
  Widget build(BuildContext context) {
    final e = entry;
    if (e is SenseToggleEntry) return _switch(e);
    if (e is! SenseActionEntry) return const SizedBox.shrink();
    if (e.noRights || e.disabled) {
      return Opacity(
          opacity: .45, child: SenseMobileRow(key: Key('sense-m-${e.id}'), title: e.label, sub: _sub(e)));
    }
    return SenseMobileAskRow(
      id: e.id,
      title: e.label,
      sub: _sub(e),
      question: e.confirmQuestion,
      detail: e.confirmDetail,
      go: e.confirmLabel,
      danger: e.confirmQuestion != null && !e.confirmPrimary,
      onGo: () => _run(e),
    );
  }

  static String? _sub(SenseListEntry e) => e.noRights ? SenseSessionStrings.noRights : e.shownHint;

  void _run(SenseActionEntry e) {
    senseUiButton(e.id, where: _where);
    final after = e.toastAfterTap;
    if (after != null) {
      unawaited(after().then(notify, onError: (Object _) => notify(SenseMobileStrings.actionFailed)));
    } else {
      e.onTap!();
      notify(e.toast ?? e.label);
    }
    done();
  }

  Widget _switch(SenseToggleEntry e) {
    final change = e.noRights ? null : e.onChanged;
    return SenseMobileSwitchRow(
      key: Key('sense-m-${e.id}'),
      title: e.label,
      sub: _sub(e),
      value: e.value,
      onChanged: change == null
          ? null
          : (v) {
              senseUiSetting(e.id, e.value, v, where: _where);
              change(v);
              // The computer may refuse this one; its answer moves the switch.
              if (e.id != 'actions.blockInput') {
                notify('${e.label} · ${v ? SenseSessionStrings.on : SenseSessionStrings.off}');
              }
            },
    );
  }
}

class SenseMobileViewSheet extends StatelessWidget {
  const SenseMobileViewSheet({
    super.key,
    required this.name,
    required this.backend,
    required this.direct,
    required this.onDirect,
    required this.notify,
    required this.onClose,
  });

  final String name;
  final SenseSessionBackend backend;
  final bool direct;

  /// Null = this computer has only one way.
  final ValueChanged<bool>? onDirect;
  final ValueChanged<String> notify;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
        animation: backend,
        builder: (context, _) {
          final display = senseDisplayList(backend);
          final rows = senseMobileEntries(display, kSenseMobileViewRows);
          final viewOnly = senseMobileEntries(senseKeyboardList(backend), const ['keyboard.viewOnly']);
          Widget entry(SenseListEntry e) =>
              SenseMobileEntry(key: ValueKey(e.id), entry: e, notify: notify, done: onClose);
          return SenseMobileSheet(
            title: SenseSessionStrings.display,
            sub: name,
            onClose: onClose,
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              for (final e in senseMobileEntries(display, const ['display.quality']).whereType<SenseChoiceEntry>()) ...[
                Text(e.label, style: senseMobileText(SenseMobileSize.small, color: SenseColors.textMuted)),
                const SizedBox(height: 6),
                SenseMobileSegment(
                  options: {for (final o in e.options) o.value: o.label},
                  value: e.value,
                  onChanged: e.onChanged == null || e.noRights
                      ? null
                      : (v) {
                          senseUiSetting(e.id, e.value, v, where: _where);
                          e.onChanged!(v);
                          notify('${e.label} · ${e.options.firstWhere((o) => o.value == v).label}');
                        },
                ),
                const SizedBox(height: 12),
              ],
              if (rows.isNotEmpty) ...[
                SenseMobileCard(children: [for (final e in rows) entry(e)]),
                const SizedBox(height: 12),
              ],
              if (onDirect != null || viewOnly.isNotEmpty)
                SenseMobileCard(children: [
                  if (onDirect != null)
                    SenseMobileRow(
                      key: const Key('sense-m-direct'),
                      title: SenseMobileStrings.touch,
                      value: direct ? SenseMobileStrings.touchDirect : SenseMobileStrings.pad,
                      onTap: () => onDirect!(!direct),
                    ),
                  for (final e in viewOnly) entry(e),
                ]),
            ]),
          );
        },
      );
}

class SenseMobileActionsSheet extends StatefulWidget {
  const SenseMobileActionsSheet({
    super.key,
    required this.name,
    required this.backend,
    required this.ghostOn,
    required this.ghostNote,
    required this.onGhost,
    this.note = '',
    required this.onNote,
    required this.notify,
    required this.onClose,
  });

  final String name;
  final SenseSessionBackend backend;
  final bool ghostOn;

  /// Why ghost mode did not change, or cannot be used here.
  final String? ghostNote;

  /// Null = not available on this connection.
  final ValueChanged<bool>? onGhost;

  /// The note saved last on this connection.
  final String note;

  /// False = the note could not be sent (it is empty).
  final bool Function(String text) onNote;
  final ValueChanged<String> notify;
  final VoidCallback onClose;

  @override
  State<SenseMobileActionsSheet> createState() => _SenseMobileActionsSheetState();
}

class _SenseMobileActionsSheetState extends State<SenseMobileActionsSheet> {
  static const int _noteMax = 1000;

  late final TextEditingController _text = TextEditingController(text: widget.note);
  final FocusNode _keys = FocusNode();
  bool _noting = false;
  bool _ipOpen = false;
  int _ipAsked = 0;
  SenseFavIpInfo? _ip;

  @override
  void initState() {
    super.initState();
    final m = widget.backend.favorites;
    if (m == null) return;
    m.onNotice = widget.notify;
    if (!m.loaded && !m.loading) unawaited(m.load());
  }

  @override
  void dispose() {
    _text.dispose();
    _keys.dispose();
    super.dispose();
  }

  void _openNote() {
    setState(() => _noting = true);
    // The remote screen may hold the focus: autofocus would not take it.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _keys.requestFocus();
    });
  }

  void _saveNote() {
    final sent = widget.onNote(_text.text);
    widget.notify(sent ? SenseNoteStrings.savedToast : SenseNoteStrings.emptyToast);
    if (sent) widget.onClose();
  }

  /// "IP bilgisi": what the panel knows at once, then the computer's own answer.
  Future<void> _toggleIp(SenseFavoritesModel m, String id) async {
    setState(() {
      _ipOpen = !_ipOpen;
      _ip = m.ipInfo?.call();
    });
    if (!_ipOpen) return;
    final asked = ++_ipAsked;
    final now = await m.hostIpInfo(id);
    if (mounted && asked == _ipAsked && now != null) setState(() => _ip = now);
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
        animation: Listenable.merge([widget.backend, widget.backend.favorites]),
        builder: (context, _) {
          final spec = senseActionsList(widget.backend);
          final m = widget.backend.favorites;
          final favorites = senseMobileFavorites(m);
          final rows = senseMobileEntries(spec, kSenseMobileActionRows);
          final restart = senseMobileEntries(spec, const ['actions.restart']);
          return SenseMobileSheet(
            title: SenseSessionStrings.actions,
            sub: widget.name,
            onClose: widget.onClose,
            footer: _noting ? _noteField() : null,
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              SenseMobileCard(children: [
                SenseMobileSwitchRow(
                  key: const Key('sense-m-ghost'),
                  title: SenseMobileStrings.ghost,
                  sub: widget.ghostNote ?? SenseMobileStrings.ghostSub,
                  value: widget.ghostOn,
                  onChanged: widget.onGhost,
                ),
              ]),
              if (favorites.isNotEmpty) ...[
                _head(SenseFavoritesStrings.title),
                SenseMobileCard(children: [for (final f in favorites) ..._favorite(m!, f)]),
                _head(SenseSessionStrings.actions),
              ] else
                const SizedBox(height: 12),
              if (rows.isNotEmpty) SenseMobileCard(children: [for (final e in rows) _entry(e)]),
              if (restart.isNotEmpty) ...[
                const SizedBox(height: 12),
                SenseMobileCard(children: [for (final e in restart) _entry(e)]),
              ],
            ]),
          );
        },
      );

  static Widget _head(String text) => Padding(
        padding: const EdgeInsets.fromLTRB(2, 16, 2, 8),
        child: Semantics(
          header: true,
          child: Text(text, style: senseMobileText(SenseMobileSize.group, weight: SenseFontWeight.bold)),
        ),
      );

  Widget _entry(SenseListEntry e) => e.id == _note
      ? SenseMobileRow(key: const Key('sense-m-$_note'), title: e.label, onTap: _openNote)
      : SenseMobileEntry(key: ValueKey(e.id), entry: e, notify: widget.notify, done: widget.onClose);

  List<Widget> _favorite(SenseFavoritesModel m, SenseFavItem f) {
    if (f.pane == SenseFavPane.ip) {
      final ip = _ip;
      return [
        SenseMobileRow(
            key: Key('sense-m-fav-${f.id}'), title: f.name, sub: f.description, onTap: () => _toggleIp(m, f.id)),
        if (_ipOpen && (ip == null || ip.empty)) const SenseMobileRow(title: SenseFavoritesStrings.ipUnknown),
        if (_ipOpen && ip != null && !ip.empty) ...[
          SenseMobileRow(title: SenseFavoritesStrings.ipAddress, value: ip.ip ?? SenseMobileStrings.unknown),
          SenseMobileRow(title: SenseFavoritesStrings.ipGateway, value: _join(ip.gateway)),
          SenseMobileRow(title: SenseFavoritesStrings.ipDns, value: _join(ip.dns)),
        ],
      ];
    }
    return [
      SenseMobileAskRow(
        key: ValueKey(f.id),
        id: 'fav-${f.id}',
        title: f.name,
        sub: f.description,
        question: f.ask?.question,
        detail: f.ask?.detail,
        go: f.ask?.ok,
        danger: f.ask?.danger ?? false,
        onGo: () {
          senseUiButton('fav.${f.id}', where: _where);
          unawaited(m.run(f.id)); // it says itself what happened
          widget.onClose();
        },
      ),
    ];
  }

  static String _join(List<String> v) => v.isEmpty ? SenseMobileStrings.unknown : v.join(', ');

  Widget _noteField() => SenseMobileField(
        key: const Key('sense-m-note-field'),
        controller: _text,
        focusNode: _keys,
        hint: SenseNoteStrings.endPlaceholder,
        maxLength: _noteMax,
        onSubmitted: (_) => _saveNote(),
        trailing: SenseInteractive(
          key: const Key('sense-m-note-save'),
          onTap: _saveNote,
          builder: (context, s) => Container(
            height: SenseMobileSize.touch,
            alignment: Alignment.center,
            padding: const EdgeInsets.symmetric(horizontal: 14),
            child: Text(SenseNoteStrings.endSave,
                style: senseMobileText(SenseMobileSize.body, weight: SenseFontWeight.bold)),
          ),
        ),
      );
}
