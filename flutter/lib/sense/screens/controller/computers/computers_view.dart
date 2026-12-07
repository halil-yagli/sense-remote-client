// Sense Remote: "Bilgisayarlar" of the Controller (YH C2; prototype `pcsView`;
// images a01, a02, a12). Header (title, "Panel bağlı · 6/8 çevrimiçi", search,
// Kimlikle bağlan in place), number tiles, location filter, project groups
// (one open at a time, the first open; all open while searching or filtering
// by location) and the four states: loading, error, empty, no search result.
//
// Pure view: data and callbacks in, so every state is a widget test / golden.
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/widgets.dart';

import '../../../sense.dart';
import '../../../strings/controller.dart';
import '../data/peers.dart';
import 'computer_tile.dart';
import 'project_group.dart';
import 'tile_more.dart';
import 'widgets.dart';

// Prototype `.amain` gap 10; `.ahead` gap 10, padding 4/0/8; search min 240;
// `.locbar` gap 6, label margin 4; chip 4×11, corner 16.
// TS-3: wide enough for the whole hint ("Bilgisayar, proje, konum ya da kimlik").
const double _kGap = 10, _kHeadBottom = 8, _kSearch = 330, _kLocGap = 6;
const double _kChipPadV = 4, _kChipPadH = 11, _kChipRadius = 16;

enum SenseListState { loading, error, ready }

class SenseComputersView extends StatefulWidget {
  const SenseComputersView({
    super.key,
    required this.projects,
    required this.onConnect,
    required this.now,
    this.state = SenseListState.ready,
    this.health,
    this.connectingId,
    this.canConnect = true,
    this.canFileTransfer = false,
    this.canTerminalTunnel = false,
    this.onConnectKind,
    this.canRelay = false,
    this.onConnectRelay,
    this.grantsMissing = false,
    this.stale = false,
    this.onRetry,
    this.onTileOrder,
    this.onGroupOrder,
    this.initialQuery = '',
    this.initialLocations = const {},
    this.onLocations,
    this.initialIdOpen = false,
    this.ledOpenId,
    this.moreOpenId,
  });

  /// Every group, unfiltered, in the person's order.
  final List<SenseProject> projects;
  final ValueChanged<String> onConnect;

  /// Unix seconds ("8 sn önce").
  final int now;
  final SenseListState state;

  /// Health per computer; null = none known (tests without a cache).
  final SenseHealthCache? health;

  /// The tile that shows "Bağlanıyor…".
  final String? connectingId;

  /// False when the person may not connect (grants): Bağlan is locked.
  final bool canConnect;

  /// R6: the grants that show "Dosya aktarımı" and "Terminal" / "TCP tünel" in
  /// the tile's "⋯" menu; [onConnectKind] opens the computer that way.
  final bool canFileTransfer;
  final bool canTerminalTunnel;
  final void Function(String id, SenseConnectKind kind)? onConnectKind;

  /// FU-A2: "Aktarmayla bağlan" in the tile's "⋯" menu (the connect right; [onConnectKind] opens
  /// it as [SenseConnectKind.relay]).
  final bool canRelay;

  /// FU-A1: Kimlikle bağlan with its check row "Aktarma sunucusu üzerinden bağlan"; null = no
  /// check row (the box connects directly only).
  final ValueChanged<String>? onConnectRelay;

  /// The grants envelope could not be read ("Yetkiler panelden alınamadı").
  final bool grantsMissing;

  /// Sürüm 14 (#188): the list could not be refreshed for a minute (the last list stays shown).
  final bool stale;
  final VoidCallback? onRetry;

  /// New in-group order of a project (ids of all its computers).
  final void Function(SenseProject project, List<String> ids)? onTileOrder;

  /// New order of the groups (project keys).
  final void Function(List<String> keys)? onGroupOrder;

  /// Goldens and tests.
  final String initialQuery;

  /// Sürüm 14 (#176): the place chosen in each project (project key → place), as saved; changes go
  /// to [onLocations] so the page can keep them.
  final Map<String, String> initialLocations;
  final ValueChanged<Map<String, String>>? onLocations;
  final bool initialIdOpen;

  /// Goldens: the LED box of this computer is shown open.
  final String? ledOpenId;

  /// Goldens: the "⋯" menu of this computer is shown open.
  final String? moreOpenId;

  @override
  State<SenseComputersView> createState() => _SenseComputersViewState();
}

class _SenseComputersViewState extends State<SenseComputersView> {
  late final TextEditingController _search = TextEditingController(text: widget.initialQuery);
  late String _query = widget.initialQuery;
  late final Map<String, String> _locations = {...widget.initialLocations};
  late bool _idOpen = widget.initialIdOpen;

  /// The group the person opened (null with [_chosen] = all closed).
  String? _openKey;
  bool _chosen = false;
  List<String> _wanted = const [];

  @override
  void initState() {
    super.initState();
    widget.health?.addListener(_changed);
  }

  @override
  void didUpdateWidget(SenseComputersView old) {
    super.didUpdateWidget(old);
    if (old.health != widget.health) {
      old.health?.removeListener(_changed);
      widget.health?.addListener(_changed);
    }
    // A place that a project no longer has is dropped (the saved choice follows the list).
    var dropped = false;
    for (final p in widget.projects) {
      if (_locations.containsKey(p.key) && senseValidLocation(p, _locations) == null) {
        _locations.remove(p.key);
        dropped = true;
      }
    }
    if (dropped) WidgetsBinding.instance.addPostFrameCallback((_) => widget.onLocations?.call({..._locations}));
  }

  @override
  void dispose() {
    widget.health?.removeListener(_changed);
    _search.dispose();
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  bool _isOpen(SenseProject p, int index) {
    if (_chosen) return p.key == _openKey;
    return index == 0 || _query.trim().isNotEmpty || _locations.containsKey(p.key);
  }

  void _toggle(SenseProject p, int index) => setState(() {
        final open = _isOpen(p, index);
        _chosen = true;
        _openKey = open ? null : p.key;
      });

  void _clearSearch() => setState(() {
        _search.clear();
        _query = '';
      });

  /// Health of the computers on screen (open groups), fetched in order.
  void _want(List<SenseProject> shown, List<bool> open) {
    final ids = [
      for (var i = 0; i < shown.length; i++)
        if (open[i]) ...shown[i].computers.map((c) => c.id),
    ];
    if (listEquals(ids, _wanted)) return;
    _wanted = ids;
    final cache = widget.health;
    if (cache == null || ids.isEmpty) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) cache.want(ids);
    });
  }

  @override
  Widget build(BuildContext context) {
    final all = widget.projects;
    // Sense Remote (D3a, panel #84): LED and "Dikkat isteyen" from the list's health_level.
    widget.health?.seed(senseUnique(all));
    final levels = widget.health?.levels ?? const <String, SenseLevel>{};
    final counts = senseCountsOf(all, levels);
    final ready = widget.state == SenseListState.ready || all.isNotEmpty;
    final children = <Widget>[
      _header(counts, ready),
      if (_idOpen)
        SenseConnectByIdBox(
          onConnect: widget.onConnect,
          onConnectRelay: widget.onConnectRelay,
          enabled: widget.canConnect,
          disabledTip: SenseControllerStrings.noRightTip,
        ),
      if (widget.stale && all.isNotEmpty)
        SenseBox(
          key: const Key('sense-list-stale'),
          title: SenseControllerStrings.staleTitle,
          level: SenseLevel.warn,
          children: [
            const SenseMeta(SenseControllerStrings.staleText),
            const SizedBox(height: SenseUi.rowPadV - 1),
            Align(
              alignment: Alignment.centerLeft,
              child: SenseButton(
                key: const Key('sense-list-stale-retry'),
                label: SenseControllerStrings.retry,
                kind: SenseButtonKind.primary,
                size: SenseButtonSize.small,
                onPressed: widget.onRetry,
              ),
            ),
          ],
        ),
      if (widget.grantsMissing)
        const SenseBox(
          key: Key('sense-grants-missing'),
          title: SenseControllerStrings.grantsMissing,
          level: SenseLevel.warn,
          children: [SenseMeta(SenseControllerStrings.grantsMissingText)],
        ),
      ..._body(all, counts),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var i = 0; i < children.length; i++) ...[
          if (i > 0) const SizedBox(height: _kGap),
          children[i],
        ],
      ],
    );
  }

  List<Widget> _body(List<SenseProject> all, SenseCounts counts) {
    if (all.isEmpty) {
      switch (widget.state) {
        case SenseListState.loading:
          return const [
            SenseBox(
              key: Key('sense-list-loading'),
              title: SenseControllerStrings.loading,
              titleLeading: SenseSpinner(size: 12),
            ),
          ];
        case SenseListState.error:
          return [
            SenseBox(
              key: const Key('sense-list-error'),
              title: SenseControllerStrings.errorTitle,
              level: SenseLevel.hot,
              children: [
                const SenseMeta(SenseControllerStrings.errorText),
                const SizedBox(height: SenseUi.rowPadV - 1),
                Wrap(spacing: SenseUi.iconGap, runSpacing: SenseUi.iconGap, children: [
                  SenseButton(
                    key: const Key('sense-list-retry'),
                    label: SenseControllerStrings.retry,
                    kind: SenseButtonKind.primary,
                    size: SenseButtonSize.small,
                    onPressed: widget.onRetry,
                  ),
                  if (!_idOpen)
                    SenseButton(
                      key: const Key('sense-list-error-id'),
                      label: SenseControllerStrings.connectById,
                      size: SenseButtonSize.small,
                      onPressed: () => setState(() => _idOpen = true),
                    ),
                ]),
              ],
            ),
          ];
        case SenseListState.ready:
          return const [
            SenseBox(
              key: Key('sense-list-empty'),
              title: SenseControllerStrings.emptyTitle,
              children: [SenseMeta(SenseControllerStrings.emptyText)],
            ),
          ];
      }
    }
    // Sürüm 14 (#176): the search narrows the groups; the place chips live inside each group.
    final shown = senseFilter(all, query: _query);
    final out = <Widget>[_tiles(counts)];
    if (shown.isEmpty) {
      _want(const [], const []);
      out.add(SenseBox(
        key: const Key('sense-list-nomatch'),
        title: SenseControllerStrings.noMatch(_query.trim()),
        children: [
          const SizedBox(height: 2),
          Align(
            alignment: Alignment.centerLeft,
            child: SenseButton(
              key: const Key('sense-list-clear'),
              label: SenseControllerStrings.clearSearch,
              size: SenseButtonSize.small,
              onPressed: _clearSearch,
            ),
          ),
        ],
      ));
      return out;
    }
    final open = [for (var i = 0; i < shown.length; i++) _isOpen(shown[i], i)];
    _want(shown, open);
    for (var i = 0; i < shown.length; i++) {
      final p = shown[i];
      final full = all.firstWhere((x) => x.key == p.key, orElse: () => p);
      final place = senseValidLocation(p, _locations);
      out.add(SenseProjectGroup(
        key: ValueKey('sense-pg-${p.key}'),
        project: p,
        shown: place == null ? null : p.computers.where((c) => c.location == place).toList(),
        locationBar: _locationBar(p, place),
        open: open[i],
        onToggle: () => _toggle(p, i),
        level: senseGroupLevel(full, (id) => widget.health?.of(id)),
        tile: (c, {dropMark = false, ghost = false}) => _tile(c, dropMark: dropMark, ghost: ghost),
        onTileDrop: widget.onTileOrder == null ? null : (d, target) => _dropTile(full, d, target),
        onGroupDrop: widget.onGroupOrder == null || shown.length < 2
            ? null
            : (d) => widget.onGroupOrder!(senseMoveTo(all.map((x) => x.key).toList(), d.key, p.key)),
        groupDropAbove: true,
      ));
    }
    return out;
  }

  void _dropTile(SenseProject full, SenseTileDrag d, String target) {
    if (d.projectKey != full.key) {
      SenseToast.show(context, SenseControllerStrings.crossProject);
      return;
    }
    final ids = full.computers.map((c) => c.id).toList();
    final next = senseMoveBefore(ids, d.id, target);
    if (!listEquals(next, ids)) widget.onTileOrder!(full, next);
  }

  Widget _tile(SenseComputer c, {bool dropMark = false, bool ghost = false}) => SenseComputerTile(
        computer: c,
        now: widget.now,
        health: widget.health?.of(c.id),
        connecting: widget.connectingId == c.id,
        canConnect: widget.canConnect,
        onConnect: () => widget.onConnect(c.id),
        moreKinds: widget.onConnectKind == null
            ? const []
            : senseMoreKinds(
                fileTransfer: widget.canFileTransfer,
                terminalTunnel: widget.canTerminalTunnel,
                relay: widget.canRelay),
        onConnectKind: widget.onConnectKind == null ? null : (k) => widget.onConnectKind!(c.id, k),
        onLedHover: widget.health == null ? null : () => widget.health!.want([c.id], first: true),
        dropMark: dropMark,
        ghost: ghost,
        ledOpen: widget.ledOpenId == c.id,
        moreOpen: widget.moreOpenId == c.id,
      );

  Widget _header(SenseCounts counts, bool ready) => Padding(
        padding: const EdgeInsets.only(bottom: _kHeadBottom - _kGap + 4),
        child: Wrap(
          spacing: _kGap,
          runSpacing: _kGap,
          crossAxisAlignment: WrapCrossAlignment.center,
          alignment: WrapAlignment.spaceBetween,
          children: [
            Row(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.center, children: [
              Text(SenseControllerStrings.computers, style: SenseTextStyles.pageTitleBold),
              if (ready && widget.state != SenseListState.error) ...[
                const SizedBox(width: _kGap),
                Text(SenseControllerStrings.panelOnline(counts.online, counts.total),
                    key: const Key('sense-list-live'),
                    style: SenseTextStyles.of(size: SenseFontSize.hint, color: SenseColors.textMuted)),
              ],
            ]),
            Row(mainAxisSize: MainAxisSize.min, children: [
              SizedBox(
                width: _kSearch,
                child: SenseField(
                  key: const Key('sense-list-search'),
                  controller: _search,
                  hint: SenseControllerStrings.searchHint,
                  search: true,
                  onChanged: (v) => setState(() {
                    _query = v;
                    _chosen = false;
                  }),
                ),
              ),
              const SizedBox(width: _kGap),
              SenseButton(
                key: const Key('sense-list-id'),
                label: SenseControllerStrings.connectById,
                size: SenseButtonSize.small,
                onPressed: () => setState(() => _idOpen = !_idOpen),
              ),
            ]),
          ],
        ),
      );

  Widget _tiles(SenseCounts counts) => Container(
        key: const Key('sense-list-counts'),
        padding: const EdgeInsets.symmetric(vertical: SenseUi.rowPadV - 1, horizontal: _kGap),
        decoration: BoxDecoration(
          color: SenseColors.bg,
          border: Border.all(color: SenseColors.line),
          borderRadius: BorderRadius.circular(SenseRadii.categoryLarge),
        ),
        child: SenseStatGrid(children: [
          SenseStatTile(
              key: const Key('sense-count-online'),
              label: SenseControllerStrings.online,
              value: '${counts.online}',
              level: SenseLevel.ok),
          SenseStatTile(
              key: const Key('sense-count-offline'),
              label: SenseControllerStrings.offline,
              value: '${counts.offline}'),
          SenseStatTile(
              key: const Key('sense-count-attention'),
              label: SenseControllerStrings.attention,
              value: '${counts.attention}',
              level: counts.attention > 0 ? counts.attentionLevel : null),
          SenseStatTile(
              key: const Key('sense-count-projects'),
              label: SenseControllerStrings.projects,
              value: '${counts.projects}'),
        ]),
      );

  /// Place chips of one project (prototype `locBarP`): "YER · Tümü N · Ana salon 1 …", the chosen
  /// place white. Null when none of the project's computers has a place.
  Widget? _locationBar(SenseProject p, String? place) {
    final locations = senseLocationsIn(p);
    if (locations.isEmpty) return null;
    void choose(String? name) {
      setState(() {
        if (name == null) {
          _locations.remove(p.key);
        } else {
          _locations[p.key] = name;
        }
      });
      widget.onLocations?.call({..._locations});
    }

    return Wrap(
      key: Key('sense-list-locations-${p.key}'),
      spacing: _kLocGap,
      runSpacing: _kLocGap,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Padding(
          padding: const EdgeInsets.only(right: _kLocGap - 2),
          child: Text(senseUpperTr(SenseControllerStrings.location),
              style: SenseTextStyles.of(
                  size: SenseFontSize.hint, color: SenseColors.textMuted, letterSpacingEm: SenseLetterSpacing.caps)),
        ),
        _LocationChip(
          key: Key('sense-loc-all-${p.key}'),
          label: SenseControllerStrings.all,
          count: p.computers.length,
          selected: place == null,
          onTap: () => choose(null),
        ),
        for (final l in locations)
          _LocationChip(
            key: Key('sense-loc-${p.key}-${l.name}'),
            label: l.name,
            count: l.count,
            selected: place == l.name,
            onTap: () => choose(place == l.name ? null : l.name),
          ),
      ],
    );
  }
}

/// Location chip (`.locbar button`): selected white.
class _LocationChip extends StatelessWidget {
  const _LocationChip({super.key, required this.label, required this.selected, required this.onTap, this.count});

  final String label;
  final int? count;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => SenseInteractive(
        onTap: onTap,
        selected: selected,
        semanticLabel: label,
        builder: (_, s) => SenseFocusRing(
          visible: s.focused,
          radius: _kChipRadius,
          child: Container(
            padding: const EdgeInsets.symmetric(vertical: _kChipPadV, horizontal: _kChipPadH),
            decoration: BoxDecoration(
              color: selected ? SenseColors.text : SenseColors.surface,
              border: Border.all(
                  color: selected ? SenseColors.text : (s.hovered ? SenseColors.lineStrong : SenseColors.line)),
              borderRadius: BorderRadius.circular(_kChipRadius),
            ),
            child: Text.rich(TextSpan(children: [
              TextSpan(
                  text: label,
                  style: SenseTextStyles.of(
                      size: SenseFontSize.hintLarge,
                      weight: SenseFontWeight.medium,
                      color: selected
                          ? SenseColors.bg
                          : (s.hovered ? SenseColors.text : SenseColors.textSecondary))),
              if (count != null)
                TextSpan(
                    text: ' $count',
                    style: SenseTextStyles.of(
                        size: SenseFontSize.hintLarge,
                        // Sürüm 14 (UY14 follow-up, Y3): the prototype colour (#555) on the white selected chip;
                        // the old muted grey was under 4:1, this is 7.5:1 (WCAG AA wants 4.5:1).
                        color: selected ? SenseColors.textOnLightDim : SenseColors.textMuted)),
            ])),
          ),
        ),
      );
}

