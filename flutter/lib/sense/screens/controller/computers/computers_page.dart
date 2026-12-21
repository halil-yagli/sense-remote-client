// Sense Remote: binds "Bilgisayarlar" (YH C2) to the app: the device group
// model (panel lists with the `sense` extension), peer-status for the LEDs,
// the person's order (panel for tiles, this computer for the groups) and the
// connection window. The view itself is [SenseComputersView].
import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:window_manager/window_manager.dart';

import '../../../../common.dart' show connect, gFFI;
import '../../../../models/group_model.dart' show senseIsStale;
import '../../../../models/platform_model.dart' show bind;
import '../../../diag_log.dart';
import '../../../sense.dart';
import '../../../strings/controller.dart';
import '../data/grants.dart';
import '../data/peers.dart';
import 'computers_view.dart';
import 'tile_more.dart';

class SenseComputersPage extends StatefulWidget {
  const SenseComputersPage({
    super.key,
    required this.account,
    required this.grants,
    this.backend = const SensePeersBridge(),
    this.windowVisible = senseMainWindowVisible,
    this.revCheck = senseFetchRev,
  });

  /// E-mail of the signed-in person (keys the group order on this computer).
  final String account;
  final SenseGrantsWatch grants;
  final SensePeersBackend backend;

  /// Sürüm 14 (#191): false while the main window is hidden or minimized (no polling then).
  final Future<bool> Function() windowVisible;

  /// Sürüm 14 (#188): `GET /api/devices/rev` (tests give a fake).
  final Future<SenseRevResult> Function(String? etag) revCheck;

  @override
  State<SenseComputersPage> createState() => _SenseComputersPageState();
}

class _SenseComputersPageState extends State<SenseComputersPage> with WindowListener, WidgetsBindingObserver {
  late final SenseHealthCache _health = SenseHealthCache(widget.backend);
  Timer? _tickTimer;
  Timer? _connectTimer;
  bool _refreshing = false;
  final SenseListBackoff _backoff = SenseListBackoff();
  DateTime? _lastRefreshAt;
  DateTime? _lastPullAt;
  String? _etag;
  Map<String, String> _locations = const {};
  String? _connecting;

  /// Tile order the person just set, shown until the panel list has it.
  final Map<String, List<String>> _tileOrder = {};
  List<String> _groupOrder = const [];

  @override
  void initState() {
    super.initState();
    _groupOrder = _readGroupOrder();
    _locations = senseReadLocations(widget.backend.readLocal(senseLocationFilterKey(widget.account)));
    gFFI.groupModel.pull(force: false);
    _queryOnlines();
    _lastPullAt = DateTime.now();
    // Sürüm 14 (#188, #191): one beat every 10 s asks the panel only "did the list change?" (ETag /
    // 304) and the connection server who is online; the full list is pulled when the answer says
    // it changed (and at least once a minute). Nothing runs while the window is hidden or
    // minimized; coming back to the front refreshes at once.
    _tickTimer = Timer.periodic(kSenseListEvery, (_) => unawaited(_refresh()));
    windowManager.addListener(this);
    WidgetsBinding.instance.addObserver(this);
    widget.grants.addListener(_changed);
  }

  @override
  void dispose() {
    _tickTimer?.cancel();
    _connectTimer?.cancel();
    windowManager.removeListener(this);
    WidgetsBinding.instance.removeObserver(this);
    widget.grants.removeListener(_changed);
    _health.dispose();
    super.dispose();
  }

  @override
  void onWindowFocus() => unawaited(_refresh(front: true));

  @override
  void onWindowRestore() => unawaited(_refresh(front: true));

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) unawaited(_refresh(front: true));
  }

  /// One look at the panel and the connection server. [front]: the window just came to the front
  /// (or the computer woke up): the list is pulled now, at most once every 2 s.
  Future<void> _refresh({bool front = false, bool force = false}) async {
    if (front) unawaited(bind.mainSenseUiVisible(visible: true)); // wakes the grants poll at once
    if (_refreshing || !mounted) return;
    final now = DateTime.now();
    if (front && _lastRefreshAt != null && now.difference(_lastRefreshAt!) < const Duration(seconds: 2)) return;
    _refreshing = true;
    _lastRefreshAt = now;
    try {
      // Sürüm 14 (B4): the Rust grants poll follows the window too (slow while hidden).
      final visible = force || front || await widget.windowVisible();
      unawaited(bind.mainSenseUiVisible(visible: visible));
      if (!visible) return; // hidden or minimized: no polling
      if (!mounted) return;
      _queryOnlines();
      // S21 (OT-3): no answer from the panel → look less often until something changes.
      final due = _backoff.due(now, anyOnline: gFFI.groupModel.peers.any((p) => p.online));
      if (front || force) _backoff.reset();
      if (!due && !front && !force) return;
      // A fresh look (front / forced) asks without the known revision, so the answer carries it.
      final r = await widget.revCheck(front || force ? null : _etag);
      if (!mounted) return;
      _backoff.looked(now, answered: r.status != 0);
      // Without a pull the "list is old" line still comes on time.
      if (r.status == 0 && senseIsStale(gFFI.groupModel.senseLastOkAt, DateTime.now())) {
        gFFI.groupModel.senseStale.value = true;
      }
      if (force || (front && r.status != 0) || senseNeedsPull(r, knownEtag: _etag, lastPullAt: _lastPullAt, now: now)) {
        final before = gFFI.groupModel.senseLastOkAt;
        await gFFI.groupModel.pull(force: true, quiet: true);
        _lastPullAt = DateTime.now();
        // The revision is remembered only after a good pull, so a failed one is tried again.
        if (gFFI.groupModel.senseLastOkAt != before && r.status == 200 && r.etag != null) _etag = r.etag;
      }
    } finally {
      _refreshing = false;
    }
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  void _queryOnlines() {
    final ids = gFFI.groupModel.peers.map((p) => p.id).toList();
    if (ids.isNotEmpty) bind.queryOnlines(ids: ids);
  }

  List<String> _readGroupOrder() {
    try {
      final v = jsonDecode(widget.backend.readLocal(senseGroupOrderKey(widget.account)));
      return v is List ? v.whereType<String>().toList() : const [];
    } catch (_) {
      return const [];
    }
  }

  Future<void> _saveGroupOrder(List<String> keys) async {
    setState(() => _groupOrder = keys);
    try {
      await widget.backend.writeLocal(senseGroupOrderKey(widget.account), jsonEncode(keys));
      if (mounted) SenseToast.show(context, SenseControllerStrings.orderSaved);
    } catch (_) {
      if (mounted) SenseToast.show(context, SenseControllerStrings.orderFailed);
    }
  }

  /// Sürüm 14 (#176): the place chosen in each project is kept on this computer for the person.
  Future<void> _saveLocations(Map<String, String> chosen) async {
    _locations = chosen;
    try {
      await widget.backend.writeLocal(senseLocationFilterKey(widget.account), jsonEncode(chosen));
    } catch (_) {
      // Not being able to keep the choice is no reason to disturb the list.
    }
  }

  Future<void> _saveTileOrder(SenseProject p, List<String> ids) async {
    final before = _tileOrder[p.key];
    setState(() => _tileOrder[p.key] = ids);
    final byId = {for (final c in p.computers) c.id: c.deviceId};
    final deviceIds = [for (final id in ids) byId[id] ?? ''];
    // Only panel projects can keep a personal order ("Projesiz" has no id).
    final ok = p.id.isNotEmpty &&
        !deviceIds.contains('') &&
        await widget.backend.saveOrder(p.id, deviceIds);
    if (!mounted) return;
    if (!ok) {
      setState(() {
        if (before == null) {
          _tileOrder.remove(p.key);
        } else {
          _tileOrder[p.key] = before;
        }
      });
      SenseToast.show(context, SenseControllerStrings.orderFailed);
      return;
    }
    // The panel now sends the new sort keys; keep ours until then.
    unawaited(gFFI.groupModel.pull(force: true, quiet: true));
  }

  void _connect(List<SenseProject> projects, String id, [SenseConnectKind kind = SenseConnectKind.screen]) {
    final found = senseUnique(projects).where((c) => c.id == id).toList();
    final c = found.isEmpty ? null : found.first;
    // A busy computer cannot be connected to (kabul C2): one person at a time.
    if (c != null && c.busy) {
      SenseToast.show(context, SenseControllerStrings.busyNow); // B16
      return;
    }
    // #149: only a settled answer can say "Bağlanma yetkin kaldırıldı" (not the first failed read).
    if (!widget.grants.grants.can(SensePerm.connect) && widget.grants.settled) {
      SenseToast.show(context, SenseControllerStrings.rightRevoked);
      return;
    }
    // R6: the other ways need their own grant, also checked here (not only hidden).
    if (!senseKindAllowed(kind, widget.grants.grants)) {
      SenseToast.show(context, SenseControllerStrings.rightRevoked);
      return;
    }
    // P3 (B7): the "Bağlanıyor" state ends when the window call returns (or fails, with a
    // note); the timer is only a safety net. A second click meanwhile is ignored.
    if (_connecting == id) return;
    senseUiButton('connect.${kind.name}', where: 'controller.computers'); // the kind only, no id
    _connectTimer?.cancel();
    setState(() => _connecting = id);
    _connectTimer = Timer(kSenseConnectSafety, () => _endConnecting(id));
    unawaited(_open(id, kind));
  }

  Future<void> _open(String id, SenseConnectKind kind) async {
    final ok = await senseOpenConnection(() => connect(
          context,
          id,
          isFileTransfer: kind == SenseConnectKind.fileTransfer,
          isTerminal: kind == SenseConnectKind.terminal,
          isTcpTunneling: kind == SenseConnectKind.tcpTunnel,
          // FU-A1 / FU-A2: this one connection goes over the relay server.
          forceRelay: kind == SenseConnectKind.relay,
        ));
    if (!mounted) return;
    // Sürüm 13 (B-10): a late answer for another computer leaves this one's state alone.
    if (_connecting == id) _connectTimer?.cancel();
    _endConnecting(id);
    if (!ok) SenseToast.show(context, SenseControllerStrings.connectFailed);
  }

  void _endConnecting(String id) {
    if (!mounted) return;
    final next = senseConnectingAfter(_connecting, id);
    if (next != _connecting) setState(() => _connecting = next);
  }

  List<SenseProject> _ordered(List<SenseProject> projects) {
    final tiles = [
      for (final p in projects)
        _tileOrder[p.key] == null
            ? p
            : p.withComputers(senseApplyOrder(p.computers, _tileOrder[p.key]!, (c) => c.id)),
    ];
    return senseApplyOrder(tiles, _groupOrder, (p) => p.key);
  }

  @override
  Widget build(BuildContext context) {
    final group = gFFI.groupModel;
    return Obx(() {
      final names = group.deviceGroups.map((g) => g.name).toList();
      final peers = group.peers.toList();
      final loading = group.groupLoading.value || !group.initialized;
      final error = group.groupLoadError.value;
      final stale = group.senseStale.value;
      return AnimatedBuilder(
        animation: group.peersModel,
        builder: (context, _) {
          final projects = _ordered(senseProjectsFrom(projectNames: names, peers: peers, order: group.senseOrder));
          final g = widget.grants;
          final state = error.isNotEmpty || (stale && projects.isEmpty)
              ? SenseListState.error
              : (loading && projects.isEmpty ? SenseListState.loading : SenseListState.ready);
          return SenseComputersView(
            projects: projects,
            state: state,
            now: _health.now(),
            health: _health,
            connectingId: _connecting,
            // #149: nothing is locked or warned until the answer is settled (3 reads).
            canConnect: !g.settled || g.grants.can(SensePerm.connect),
            grantsMissing: g.settled && !g.grants.ok,
            stale: stale,
            initialLocations: _locations,
            onLocations: _saveLocations,
            onConnect: (id) => _connect(projects, id),
            onConnectRelay: (id) => _connect(projects, id, SenseConnectKind.relay),
            canFileTransfer: g.settled && senseKindAllowed(SenseConnectKind.fileTransfer, g.grants),
            canTerminalTunnel: g.settled && senseKindAllowed(SenseConnectKind.terminal, g.grants),
            canRelay: !g.settled || g.grants.can(SensePerm.connect),
            onConnectKind: (id, kind) => _connect(projects, id, kind),
            onRetry: () => unawaited(_refresh(force: true)),
            onTileOrder: _saveTileOrder,
            onGroupOrder: _saveGroupOrder,
          );
        },
      );
    });
  }
}

/// Longest the "Bağlanıyor" state of a tile lasts if the window call never returns (B7).
const Duration kSenseConnectSafety = Duration(seconds: 30);

/// Runs [open]; `false` when it throws (B7: the person is told instead of a silent end).
Future<bool> senseOpenConnection(Future<void> Function() open) async {
  try {
    await open();
    return true;
  } catch (_) {
    return false;
  }
}

/// R6: whether the grants allow opening a computer in [kind] (the screen needs
/// only the connect right, checked by the caller).
bool senseKindAllowed(SenseConnectKind kind, SenseGrants g) => switch (kind) {
      SenseConnectKind.screen || SenseConnectKind.relay => true,
      SenseConnectKind.fileTransfer => g.can(SensePerm.fileTransfer),
      SenseConnectKind.terminal || SenseConnectKind.tcpTunnel => g.can(SensePerm.terminalTunnel),
    };

/// Sürüm 13 (B-10): the "Bağlanıyor" computer after the window call for [finished] returned.
/// Only that computer's own answer ends it; another computer's late answer does not.
String? senseConnectingAfter(String? connecting, String finished) =>
    connecting == finished ? null : connecting;

/// Sürüm 14 (#191): false while the main window is hidden (closed to the tray) or minimized.
/// Anything unreadable counts as visible (the list then simply keeps its beat).
Future<bool> senseMainWindowVisible() async {
  try {
    if (!await windowManager.isVisible()) return false;
    if (await windowManager.isMinimized()) return false;
    return true;
  } catch (_) {
    return true;
  }
}
