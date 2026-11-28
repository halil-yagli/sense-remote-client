// Sense Remote: the connection layers of a RustDesk connection window. remote_page.dart
// places [SenseConnectionLayers] last in its stack (over the top bar and the popups)
// and calls [SenseConnectionLayers.remove] when the page closes.
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/widgets.dart';

import '../../../../models/model.dart';
import '../../../../models/platform_model.dart';
import '../popups/note/note_state.dart' show SenseSessionNotes;
import 'data/idle_policy.dart';
import 'data/session_bridge.dart';
import 'layer_controller.dart';
import 'session_layers.dart';

class SenseConnectionLayers extends StatelessWidget {
  const SenseConnectionLayers({super.key, required this.id, required this.ffi});

  final String id;
  final FFI ffi;

  static final Map<String, SenseLayerController> _byId = {};

  // Sürüm 13 (#177 B5, B-6): the session (FFI) each controller reads now.
  static final Map<String, Object> _sessionOf = {};

  /// One controller per connection tab; it lives as long as the page (a rebuild or a
  /// reconnect keeps the timers and the ended card). Sürüm 13 (B5, B-6): a page built again
  /// with a new FFI (tree churn) rebinds the controller to it, so the readings, "Bağlantıyı
  /// bitir" and the session note go to the live session, not the closed one.
  static SenseLayerController controllerFor(String id, FFI ffi) {
    // Sürüm 12 (U167): the Host's own idle value when the panel cannot be read.
    SenseHostIdle hostIdle() => SenseIdlePolicy.parseHost(bind.sessionSenseIdlePolicy(sessionId: ffi.sessionId));
    return bindSession(
      id,
      ffi,
      host: () => SenseFfiLayerHost(id, ffi),
      loadIdle: (c) => SenseIdlePolicy.load(id, c, hostIdle: hostIdle),
      // Sürüm 12 (FO-A4): the session note goes out the stock way (`session_send_note`).
      sendNote: (note) => bind.sessionSendNote(sessionId: ffi.sessionId, note: note),
    );
  }

  /// [controllerFor] without the RustDesk session (tests): [session] is the owner object (the
  /// FFI). The same session gives the same controller untouched; a new session keeps the
  /// controller and binds its host, idle reload and note sender to the new one.
  @visibleForTesting
  static SenseLayerController bindSession(
    String id,
    Object session, {
    required SenseLayerHost Function() host,
    required void Function(SenseLayerController c) loadIdle,
    required void Function(String note) sendNote,
    bool autoStart = true,
  }) {
    final old = _byId[id];
    if (old != null && identical(_sessionOf[id], session)) return old;
    final SenseLayerController c;
    if (old == null) {
      c = SenseLayerController(host: host(), autoStart: autoStart);
      loadIdle(c);
    } else {
      c = old..host = host();
    }
    _byId[id] = c;
    _sessionOf[id] = session;
    // Sürüm 11 (O5): the limit may have changed in the panel while the link was down.
    c.onReconnected = () => loadIdle(c);
    SenseSessionNotes.setSender(id, sendNote);
    return c;
  }

  /// The page closed. Sürüm 13 (B-1): with [session], only when that session still owns the
  /// controller (an old page that goes away late leaves the new page's controller alone).
  static void remove(String id, {Object? session}) {
    if (session != null && !identical(_sessionOf[id], session)) return;
    _sessionOf.remove(id);
    _byId.remove(id)?.dispose();
    SenseSessionNotes.forget(id);
  }

  @override
  Widget build(BuildContext context) =>
      SenseSessionLayers(id: id, controller: controllerFor(id, ffi));
}
