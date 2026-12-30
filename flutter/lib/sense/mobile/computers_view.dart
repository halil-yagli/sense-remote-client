// Sense Remote: the iPhone app's computer list (prototype `ipList`): search, filter, groups by
// project, pull to refresh. Pure: data in, callbacks out; bound in computers_page.dart.
import 'package:flutter/material.dart';

import '../screens/controller/data/peers.dart';
import '../sense.dart';
import '../strings/controller.dart';
import '../strings/mobile.dart';
import 'mobile_ui.dart';

enum SenseMobileListState { loading, error, ready }

enum _Filter { all, online, attention }

/// Level of a computer's LED: a closed computer has none.
SenseLevel senseMobileLevel(SenseComputer c, SenseHealthCache health) =>
    c.online ? (health.of(c.id)?.level ?? SenseLevel.unknown) : SenseLevel.unknown;

class SenseMobileComputers extends StatefulWidget {
  const SenseMobileComputers({
    super.key,
    required this.projects,
    required this.state,
    required this.health,
    required this.onOpen,
    required this.onRefresh,
    this.stale = false,
    this.grantsMissing = false,
  });

  final List<SenseProject> projects;
  final SenseMobileListState state;
  final SenseHealthCache health;
  final ValueChanged<String> onOpen;
  final Future<void> Function() onRefresh;

  /// The panel has not answered for a while: the list is the last known one.
  final bool stale;
  final bool grantsMissing;

  @override
  State<SenseMobileComputers> createState() => _SenseMobileComputersState();
}

class _SenseMobileComputersState extends State<SenseMobileComputers> {
  final TextEditingController _query = TextEditingController();
  _Filter _filter = _Filter.all;
  bool _retrying = false;

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  Future<void> _retry() async {
    if (_retrying) return;
    setState(() => _retrying = true);
    try {
      await widget.onRefresh();
    } finally {
      if (mounted) setState(() => _retrying = false);
    }
  }

  List<SenseProject> _shown() {
    final found = senseFilter(widget.projects, query: _query.text);
    if (_filter == _Filter.all) return found;
    bool keep(SenseComputer c) {
      if (_filter == _Filter.online) return c.online;
      final l = senseMobileLevel(c, widget.health);
      return l == SenseLevel.warn || l == SenseLevel.hot;
    }

    final out = <SenseProject>[];
    for (final p in found) {
      final list = p.computers.where(keep).toList();
      if (list.isNotEmpty) out.add(p.withComputers(list));
    }
    return out;
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(animation: widget.health, builder: (context, _) => _list(context));

  Widget _list(BuildContext context) {
    final all = senseUnique(widget.projects);
    final counts = senseCountsOf(widget.projects, widget.health.levels);
    final attention = all.where((c) {
      final l = senseMobileLevel(c, widget.health);
      return l == SenseLevel.warn || l == SenseLevel.hot;
    }).length;
    final trouble = widget.state == SenseMobileListState.error || widget.stale;
    final shown = _shown();
    final side = senseMobileOnSide(context);
    final sub = trouble
        ? (all.isEmpty ? null : SenseMobileStrings.lastKnown)
        : widget.state == SenseMobileListState.loading
            ? SenseMobileStrings.loading
            : all.isEmpty
                ? null
                : SenseMobileStrings.onlineOf(counts.online, counts.total);
    return RefreshIndicator(
      onRefresh: widget.onRefresh,
      color: SenseColors.text,
      backgroundColor: SenseColors.raised,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        padding: const EdgeInsets.fromLTRB(SenseMobileSize.page, 10, SenseMobileSize.page, 24),
        children: [
          _top(sub, search: all.isNotEmpty, side: side),
          SizedBox(height: all.isEmpty ? 16 : 12),
          if (all.isNotEmpty) ...[
            _chips(counts.total, counts.online, attention),
            const SizedBox(height: 4),
          ],
          if (trouble) _error(),
          if (widget.grantsMissing && !trouble) ...[
            const SizedBox(height: 12),
            Text(SenseMobileStrings.grantsMissing,
                style: senseMobileText(SenseMobileSize.small, color: SenseColors.warn, height: 1.4)),
          ],
          if (widget.state == SenseMobileListState.loading && all.isEmpty && !trouble)
            const Padding(padding: EdgeInsets.only(top: 80), child: Center(child: SenseSpinner(size: 26)))
          else if (all.isEmpty && !trouble)
            _empty(SenseMobileStrings.emptyTitle, SenseMobileStrings.emptyText)
          else if (shown.isEmpty && all.isNotEmpty)
            _empty(SenseMobileStrings.noMatchTitle, SenseMobileStrings.noMatchText),
          for (final p in shown) ..._group(p, side),
        ],
      ),
    );
  }

  /// Title and search: under each other, on its side beside each other. The same widgets in both,
  /// so turning the phone keeps the search field and its keyboard.
  Widget _top(String? sub, {required bool search, required bool side}) => LayoutBuilder(
        builder: (context, box) {
          final width = side ? (box.maxWidth - SenseMobileSize.gap) / 2 : box.maxWidth;
          return Wrap(
            spacing: SenseMobileSize.gap,
            runSpacing: 16,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              SizedBox(
                width: width,
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Semantics(
                    header: true,
                    child: Text(SenseMobileStrings.computers,
                        style: senseMobileText(SenseMobileSize.h1, weight: SenseFontWeight.bold, height: 1.2)),
                  ),
                  if (sub != null) Text(sub, style: senseMobileText(SenseMobileSize.small, color: SenseColors.textMuted)),
                ]),
              ),
              if (search) SizedBox(width: width, child: _search()),
            ],
          );
        },
      );

  Widget _search() => SenseMobileField(
        key: const Key('sense-m-search'),
        controller: _query,
        hint: SenseMobileStrings.searchHint,
        action: TextInputAction.search,
        onChanged: (_) => setState(() {}),
        leading: const SizedBox(
          width: 42,
          child: Center(child: CustomPaint(size: Size.square(16), painter: _LensPainter())),
        ),
        trailing: _query.text.isEmpty
            ? null
            : SenseMobileClose(
                label: SenseMobileStrings.clear,
                onTap: () => setState(_query.clear),
              ),
      );

  Widget _chips(int total, int online, int attention) => SizedBox(
        height: SenseMobileSize.touch,
        child: ListView(
          scrollDirection: Axis.horizontal,
          clipBehavior: Clip.none,
          children: [
            _chip(_Filter.all, SenseMobileStrings.filterAll(total)),
            const SizedBox(width: 8),
            _chip(_Filter.online, SenseMobileStrings.filterOnline(online)),
            const SizedBox(width: 8),
            _chip(_Filter.attention, SenseMobileStrings.filterAttention(attention)),
          ],
        ),
      );

  Widget _chip(_Filter f, String label) {
    final on = _filter == f;
    return SenseInteractive(
      key: Key('sense-m-filter-${f.name}'),
      onTap: () => setState(() => _filter = f),
      selected: on,
      builder: (context, s) => Container(
        height: SenseMobileSize.touch,
        alignment: Alignment.center,
        padding: const EdgeInsets.symmetric(horizontal: 14),
        decoration: BoxDecoration(
          color: on ? SenseColors.text : (s.pressed ? SenseColors.hover : SenseColors.bg),
          borderRadius: BorderRadius.circular(SenseMobileSize.touch / 2),
          border: Border.all(color: on ? SenseColors.text : SenseColors.line),
        ),
        child: Text(label,
            style: senseMobileText(SenseMobileSize.action,
                weight: SenseFontWeight.medium, color: on ? SenseColors.bg : SenseColors.textSecondary)),
      ),
    );
  }

  Widget _error() => Padding(
        padding: const EdgeInsets.only(top: 12),
        child: Container(
          key: const Key('sense-m-list-error'),
          padding: const EdgeInsets.all(15),
          decoration: BoxDecoration(
            color: SenseColors.surface,
            borderRadius: BorderRadius.circular(SenseMobileSize.cardRadius),
            border: Border.all(color: SenseColors.warn),
          ),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text(SenseMobileStrings.errorTitle,
                style: senseMobileText(SenseMobileSize.body, weight: SenseFontWeight.bold)),
            const SizedBox(height: 2),
            Text(SenseMobileStrings.errorText,
                style: senseMobileText(SenseMobileSize.small, color: SenseColors.textMuted, height: 1.4)),
            const SizedBox(height: 12),
            SenseMobileButton(
              key: const Key('sense-m-list-retry'),
              label: SenseMobileStrings.retry,
              height: SenseMobileSize.touch,
              size: SenseMobileSize.body,
              onTap: _retrying ? null : _retry,
            ),
          ]),
        ),
      );

  Widget _empty(String title, String text) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 64, 16, 0),
        child: Column(children: [
          Text(title,
              textAlign: TextAlign.center,
              style: senseMobileText(SenseMobileSize.group, weight: SenseFontWeight.bold)),
          const SizedBox(height: 6),
          Text(text,
              textAlign: TextAlign.center,
              style: senseMobileText(SenseMobileSize.action, color: SenseColors.textMuted, height: 1.45)),
        ]),
      );

  List<Widget> _group(SenseProject p, bool side) => [
        Padding(
          padding: const EdgeInsets.fromLTRB(2, 20, 2, 8),
          child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
            Expanded(
              child: Text(p.orphan ? SenseControllerStrings.noProject : p.name,
                  overflow: TextOverflow.ellipsis,
                  style: senseMobileText(SenseMobileSize.group, weight: SenseFontWeight.bold)),
            ),
            const SizedBox(width: 10),
            Text(SenseMobileStrings.onlineCount(p.online),
                style: senseMobileText(SenseMobileSize.small, color: SenseColors.textMuted)),
          ]),
        ),
        if (side)
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Expanded(child: _column(p, 0)),
            const SizedBox(width: SenseMobileSize.gap),
            Expanded(child: _column(p, 1)),
          ])
        else
          SenseMobileCard(children: [for (final c in p.computers) _row(c)]),
      ];

  /// Every second computer, so the order reads from left to right.
  Widget _column(SenseProject p, int first) => p.computers.length <= first
      ? const SizedBox.shrink()
      : SenseMobileCard(children: [for (var i = first; i < p.computers.length; i += 2) _row(p.computers[i])]);

  Widget _row(SenseComputer c) {
    final level = senseMobileLevel(c, widget.health);
    final (sub, color) = senseMobileSubline(c, widget.health);
    return SenseInteractive(
      key: Key('sense-m-pc-${c.id}'),
      onTap: () => widget.onOpen(c.id),
      builder: (context, s) => Container(
        constraints: const BoxConstraints(minHeight: SenseMobileSize.row),
        color: s.pressed ? SenseColors.hover : null,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        child: Row(children: [
          SizedBox(width: 52, child: _Displays(count: c.displayCount ?? 0, dim: !c.online)),
          const SizedBox(width: 13),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(c.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: senseMobileText(SenseMobileSize.body,
                      weight: SenseFontWeight.medium,
                      color: c.online ? SenseColors.text : SenseColors.textMuted)),
              if (sub.isNotEmpty)
                Text(sub,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: senseMobileText(SenseMobileSize.small, color: color)),
            ]),
          ),
          const SizedBox(width: 13),
          SenseLed(level: level, size: 11),
        ]),
      ),
    );
  }
}

/// The line under a computer's name: what matters most now, else its place.
(String, Color) senseMobileSubline(SenseComputer c, SenseHealthCache health) {
  if (!c.online) {
    final ago = senseAgoFrom(c.lastSeenAt, health.now());
    return (ago == null ? SenseMobileStrings.off : SenseMobileStrings.offSeen(ago), SenseColors.textMuted);
  }
  if (c.busy) {
    final who = c.busyBy ?? '';
    return (who.isEmpty ? SenseMobileStrings.busy : SenseMobileStrings.busyBy(who), SenseColors.textMuted);
  }
  final bad = senseMobileWorstLine(health.of(c.id));
  if (bad != null) return (bad.$1, bad.$2 == SenseLevel.hot ? SenseColors.dangerText : SenseColors.warn);
  return (c.location, SenseColors.textMuted);
}

/// "Disk D: %96": the worst health line, null when nothing is orange or red.
(String, SenseLevel)? senseMobileWorstLine(SenseComputerHealth? h) {
  if (h == null) return null;
  for (final level in const [SenseLevel.hot, SenseLevel.warn]) {
    for (final l in h.lines) {
      if (l.level != level || l.value == null) continue;
      return ('${l.label.trim()} ${l.value}', level);
    }
  }
  return null;
}

/// One small screen per display, at most three (the sheet says the number).
class _Displays extends StatelessWidget {
  const _Displays({required this.count, required this.dim});

  final int count;
  final bool dim;

  @override
  Widget build(BuildContext context) => Row(mainAxisAlignment: MainAxisAlignment.center, children: [
        for (var i = 0; i < count.clamp(0, 3); i++)
          Container(
            width: 14,
            height: 10,
            margin: EdgeInsets.only(left: i == 0 ? 0 : 3),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(2),
              border: Border.all(color: dim ? SenseColors.lineStrong : SenseColors.textMuted, width: 1.5),
            ),
          ),
      ]);
}

class _LensPainter extends CustomPainter {
  const _LensPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()
      ..color = SenseColors.textMuted
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.6
      ..strokeCap = StrokeCap.round;
    canvas.drawCircle(Offset(size.width * .42, size.height * .42), size.width * .34, p);
    canvas.drawLine(size.center(Offset(size.width * .18, size.height * .18)), size.bottomRight(const Offset(-1, -1)), p);
  }

  @override
  bool shouldRepaint(_LensPainter old) => false;
}
