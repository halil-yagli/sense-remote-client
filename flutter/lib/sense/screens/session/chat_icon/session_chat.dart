// Sense Remote: wires the chat of one Controller connection (YH O10, O11
// sesli, O12, S12, #62) to RustDesk: text through `session_send_chat`, the
// other side's text and voice-call events through ChatModel (which hands them
// to [SenseChatController] instead of RustDesk's floating chat), files through
// SenseSessionChatFiles (D3d1), call through SenseSessionChatCall.
//
// Mount once over the remote screen, under the toolbar:
//   SenseSessionChat(ffi: ffi, computerName: name, popups: sessionPopups)

import 'dart:async';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show SystemSound, SystemSoundType;
import 'package:flutter/widgets.dart';
import 'package:window_manager/window_manager.dart';

import '../../../../common.dart' show windowOnTop;
import '../../../../models/model.dart' show FFI;
import '../../../../models/platform_model.dart';
import '../../../../models/state_model.dart' show stateGlobal;
import '../../../sense.dart';
import '../../../strings/call.dart';
import '../../../strings/chat.dart';
import '../../shared/call/call_flow.dart';
import '../../shared/call/call_hub.dart';
import '../../shared/call/data/cam_source.dart';
import '../../shared/chat/chat_controller.dart';
import '../../shared/chat/data/call.dart';
import '../../shared/chat/data/files.dart';
import '../popups/status/status_widgets.dart' show SenseChatIconPlacement;
import 'chat_layer.dart';

/// The chat controller of a connection, made from its FFI.
SenseChatController senseSessionChatController(FFI ffi) {
  return SenseChatController(
    sendText: (t) => bind.sessionSendChat(sessionId: ffi.sessionId, text: t),
    files: SenseSessionChatFiles(sessionId: ffi.sessionId),
    call: SenseSessionChatCall(sessionId: ffi.sessionId),
  );
}

/// #62 (D3e): event the core sends to the session windows when a chat
/// notification was pressed (`tray_menu::NOTIFY_ACTIVATED_EVENT`).
const String kSenseNotifyActivatedEvent = 'sense_notify_activated';

/// `main_sense_notify`: true when the operating system showed it.
Future<bool> senseSystemNotify(String title, String body) async {
  try {
    return (await bind.mainSenseNotify(title: title, body: body)).isEmpty;
  } catch (_) {
    return false;
  }
}

/// desktop_drop around the chat popup (O12 sürükle-bırak).
Widget senseDesktopDrop(
    Widget child, void Function(List<String> paths) onFiles, ValueChanged<bool> onHover) {
  return DropTarget(
    onDragEntered: (_) => onHover(true),
    onDragExited: (_) => onHover(false),
    onDragDone: (d) {
      onHover(false);
      final paths = [for (final f in d.files) f.path].where((p) => p.isNotEmpty).toList();
      if (paths.isNotEmpty) onFiles(paths);
    },
    child: child,
  );
}

/// The system file chooser, several files, any kind.
Future<List<String>> sensePickFiles() async {
  final r = await FilePicker.platform.pickFiles(allowMultiple: true);
  return [for (final f in r?.files ?? const <PlatformFile>[]) f.path].whereType<String>().toList();
}

class SenseSessionChat extends StatefulWidget {
  const SenseSessionChat({
    super.key,
    required this.ffi,
    required this.computerName,
    this.popups,
    this.iconPlacement,
  });

  final FFI ffi;

  /// Where the icon is, for the right popups (C1).
  final ValueNotifier<SenseChatIconPlacement?>? iconPlacement;
  final String computerName;
  final SensePopupController? popups;

  @override
  State<SenseSessionChat> createState() => _SenseSessionChatState();
}

class _SenseSessionChatState extends State<SenseSessionChat> with WindowListener {
  late SenseChatController _chat;

  // Sürüm 14 (O11): the video call of this connection and its ringing.
  late final SenseCallHub _callHub;
  late final SenseCallFlow _callFlow;
  final ValueNotifier<bool> _focused = ValueNotifier(true);

  /// Title of the last system notification of this window (#62).
  String? _notified;
  late final String _handlerKey = 'sense-chat-${identityHashCode(this)}';

  @override
  void initState() {
    super.initState();
    _chat = senseSessionChatController(widget.ffi);
    widget.ffi.chatModel.attachSenseChat(_chat);
    _chat.startPolling();
    _callHub = SenseCallHub(
      key: widget.ffi.sessionId.toString(),
      source: SenseSessionCamSource(sessionId: widget.ffi.sessionId),
      chat: _chat,
    );
    _callFlow = SenseCallFlow(chat: _chat, onIncoming: _onIncomingCall);
    windowManager.addListener(this);
    platformFFI.registerEventHandler(kSenseNotifyActivatedEvent, _handlerKey, _onNotifyActivated);
  }

  /// A press on this window's notification: bring it forward; the chat opens
  /// when the focus arrives (chat_layer).
  Future<void> _onNotifyActivated(Map<String, dynamic> evt) async {
    if (_notified == null || evt['title'] != _notified) return;
    await windowOnTop(stateGlobal.windowId);
  }

  /// G-A4 (V6): a short ring here (`sense.call-ring` yok: zil yerelde) and, with the
  /// window behind, the system notification of the chat's kind. Only while connected:
  /// this widget lives as long as the connection window.
  void _onIncomingCall() {
    SystemSound.play(SystemSoundType.alert);
    if (_focused.value) return;
    final text = SenseChatLabels.controller.incoming(video: _callHub.state.videoCall);
    unawaited(_notify(SenseCallStrings.noticeTitle(widget.computerName), text));
  }

  Future<bool> _notify(String title, String body) async {
    final shown = await senseSystemNotify(title, body);
    if (shown) _notified = title;
    return shown;
  }

  @override
  void dispose() {
    windowManager.removeListener(this);
    platformFFI.unregisterEventHandler(kSenseNotifyActivatedEvent, _handlerKey);
    widget.ffi.chatModel.detachSenseChat(_chat);
    // #193 / G-A3: the window goes, the camera goes off with it.
    _callFlow.dispose();
    _callHub.dispose();
    // S12: the chat lives only as long as the connection window.
    _chat.clear();
    _chat.dispose();
    _focused.dispose();
    super.dispose();
  }

  @override
  void onWindowFocus() => _focused.value = true;

  @override
  void onWindowBlur() => _focused.value = false;

  @override
  Widget build(BuildContext context) {
    return SenseChatLayer(
      controller: _chat,
      computerName: widget.computerName,
      popups: widget.popups,
      windowFocused: _focused,
      onBringToFront: () => windowOnTop(stateGlobal.windowId),
      systemNotify: _notify,
      pickFiles: sensePickFiles,
      dropBuilder: senseDesktopDrop,
      iconPlacement: widget.iconPlacement,
      callHub: _callHub,
      callFlow: _callFlow,
      callTop: SenseSizes.sessionToolbarHeight,
    );
  }
}

