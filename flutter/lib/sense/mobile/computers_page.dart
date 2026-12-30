// Sense Remote: binds the iPhone's list to the app — the panel's lists (group model), health,
// the person's rights and the session page. Same rules as the desktop list
// (screens/controller/computers/computers_page.dart); the app being in front takes the place
// of the visible window.
import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../common.dart' show gFFI;
import '../../models/platform_model.dart' show bind;
import '../screens/controller/data/grants.dart';
import '../screens/controller/data/peers.dart';
import '../screens/session/sense_remote_window.dart' show kSenseGhostStartKey, senseGhostStartWanted;
import '../sense.dart';
import '../strings/controller.dart';
import '../strings/mobile.dart';
import 'computer_sheet.dart';
import 'computers_view.dart';
import 'one_at_a_time.dart';
import 'session/session_page.dart';

/// "Hayalet modla başla": the same choice as the desktop settings switch.
void senseMobileSetGhostStart(bool on) => bind.mainSetUserDefaultOption(key: kSenseGhostStartKey, value: on ? 'Y' : 'N');

class SenseMobileComputersPage extends StatefulWidget {
  const SenseMobileComputersPage({super.key, required this.account, required this.onSheet});

  final String account;

  /// The open sheet covers the whole screen, the tab bar too: the home page shows it.
  final ValueChanged<Widget?> onSheet;

  @override
  State<SenseMobileComputersPage> createState() => _SenseMobileComputersPageState();
}

class _SenseMobileComputersPageState extends State<SenseMobileComputersPage> with WidgetsBindingObserver {
  static const SensePeersBridge _backend = SensePeersBridge();
  final SenseHealthCache _health = SenseHealthCache(_backend);
  final SenseGrantsWatch _grants = SenseGrantsWatch(const SenseGrantsBridge());
  final SenseListBackoff _backoff = SenseListBackoff();
  Timer? _tick;
  final SenseOneAtATime _refreshes = SenseOneAtATime();
  bool _front = true;
  DateTime? _lastPullAt;
  String? _etag;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _grants
      ..addListener(_changed)
      ..start();
    gFFI.groupModel.pull(force: false);
    _lastPullAt = DateTime.now();
    _queryOnlines();
    _tick = Timer.periodic(kSenseListEvery, (_) => unawaited(_refresh()));
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _tick?.cancel();
    _grants
      ..removeListener(_changed)
      ..dispose();
    _health.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final front = state == AppLifecycleState.resumed;
    if (front == _front) return;
    _front = front;
    unawaited(bind.mainSenseUiVisible(visible: front));
    if (front) unawaited(_refresh(force: true));
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  void _queryOnlines() {
    final ids = gFFI.groupModel.peers.map((p) => p.id).toList();
    if (ids.isNotEmpty) bind.queryOnlines(ids: ids);
  }

  Future<void> _refresh({bool force = false}) => _refreshes.run(() => _load(force), again: force);

  Future<void> _load(bool force) async {
    if (!mounted || !_front) return;
    final now = DateTime.now();
    _queryOnlines();
    final due = _backoff.due(now, anyOnline: gFFI.groupModel.peers.any((p) => p.online));
    if (force) _backoff.reset();
    if (!due && !force) return;
    final r = await senseFetchRev(force ? null : _etag);
    if (!mounted) return;
    _backoff.looked(now, answered: r.status != 0);
    if (r.status == 0) gFFI.groupModel.senseMarkPull(ok: false, startedAt: now, now: DateTime.now());
    if (force || senseNeedsPull(r, knownEtag: _etag, lastPullAt: _lastPullAt, now: now)) {
      final before = gFFI.groupModel.senseLastOkAt;
      await gFFI.groupModel.pull(force: true, quiet: true);
      _lastPullAt = DateTime.now();
      // The revision counts only after a good pull, so a failed one is tried again.
      if (gFFI.groupModel.senseLastOkAt != before && r.status == 200 && r.etag != null) _etag = r.etag;
    }
  }

  List<String> _groupOrder() {
    try {
      final v = jsonDecode(_backend.readLocal(senseGroupOrderKey(widget.account)));
      return v is List ? v.whereType<String>().toList() : const [];
    } catch (_) {
      return const [];
    }
  }

  bool get _canConnect => !_grants.settled || _grants.grants.can(SensePerm.connect);

  void _open(List<SenseProject> projects, String id) {
    FocusManager.instance.primaryFocus?.unfocus();
    for (final p in projects) {
      for (final c in p.computers) {
        if (c.id != id) continue;
        _health.want([id], first: true);
        widget.onSheet(_Sheet(
          computer: c,
          project: p.name,
          current: () => _find(id),
          health: _health,
          grants: _grants,
          canConnect: () => _canConnect,
          onConnect: () => _connect(c),
          onRelay: () => _connect(c, relay: true),
          onClose: () => widget.onSheet(null),
        ));
        return;
      }
    }
  }

  SenseComputer? _find(String id) {
    for (final c in senseUnique(_projects())) {
      if (c.id == id) return c;
    }
    return null;
  }

  void _connect(SenseComputer c, {bool relay = false}) {
    // Asked again here: the list may have changed while the sheet was open.
    final now = _find(c.id);
    if (now == null) {
      SenseToast.show(context, SenseMobileStrings.gone);
      return;
    }
    if (now.busy) {
      SenseToast.show(context, SenseControllerStrings.busyNow);
      return;
    }
    if (!_canConnect) {
      SenseToast.show(context, SenseControllerStrings.rightRevoked);
      return;
    }
    widget.onSheet(null);
    unawaited(senseOpenMobileSession(context, id: c.id, name: c.name, relay: relay));
  }

  List<SenseProject> _projects() {
    final group = gFFI.groupModel;
    return senseApplyOrder(
      senseProjectsFrom(
        projectNames: group.deviceGroups.map((g) => g.name).toList(),
        peers: group.peers.toList(),
        order: group.senseOrder,
      ),
      _groupOrder(),
      (p) => p.key,
    );
  }

  @override
  Widget build(BuildContext context) {
    final group = gFFI.groupModel;
    return Obx(() {
      // Read here, so the list follows them.
      group.deviceGroups.length;
      group.peers.length;
      final loading = group.groupLoading.value || !group.initialized;
      final error = group.groupLoadError.value;
      final stale = group.senseStale.value;
      return AnimatedBuilder(
        animation: group.peersModel,
        builder: (context, _) {
          final projects = _projects();
          final computers = senseUnique(projects);
          _health.seed(computers);
          final ids = [
            for (final c in computers)
              if (c.online) c.id,
          ];
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && _front) _health.want(ids);
          });
          return SenseMobileComputers(
            projects: projects,
            state: error.isNotEmpty || (stale && projects.isEmpty)
                ? SenseMobileListState.error
                : loading && projects.isEmpty
                    ? SenseMobileListState.loading
                    : SenseMobileListState.ready,
            stale: stale,
            grantsMissing: _grants.settled && !_grants.grants.ok,
            health: _health,
            onOpen: (id) => _open(projects, id),
            onRefresh: () => _refresh(force: true),
          );
        },
      );
    });
  }
}

/// The sheet with its own live values (health, rights, ghost start).
class _Sheet extends StatefulWidget {
  const _Sheet({
    required this.computer,
    required this.project,
    required this.current,
    required this.health,
    required this.grants,
    required this.canConnect,
    required this.onConnect,
    required this.onRelay,
    required this.onClose,
  });

  final SenseComputer computer;
  final String project;

  /// The computer as the list has it now; null when it left the list.
  final SenseComputer? Function() current;
  final SenseHealthCache health;
  final SenseGrantsWatch grants;
  final bool Function() canConnect;
  final VoidCallback onConnect;
  final VoidCallback onRelay;
  final VoidCallback onClose;

  @override
  State<_Sheet> createState() => _SheetState();
}

class _SheetState extends State<_Sheet> {
  late bool _ghost = senseGhostStartWanted();

  @override
  Widget build(BuildContext context) => Obx(() {
        // Read here, so the sheet follows the list.
        gFFI.groupModel.peers.length;
        gFFI.groupModel.deviceGroups.length;
        return AnimatedBuilder(
          animation: Listenable.merge([widget.health, widget.grants, gFFI.groupModel.peersModel]),
          builder: (context, _) {
            final now = widget.current();
            return SenseMobileComputerSheet(
              computer: now ?? widget.computer,
              project: widget.project,
              health: widget.health,
              canConnect: widget.canConnect(),
              gone: now == null,
              ghostStart: _ghost,
              onGhostStart: (v) {
                senseMobileSetGhostStart(v);
                setState(() => _ghost = v);
              },
              onConnect: widget.onConnect,
              onRelay: widget.onRelay,
              onClose: widget.onClose,
            );
          },
        );
      });
}
