// Sense Remote: the remote picture and its touch gestures on the iPhone. Painting and gestures are
// RustDesk's mobile ones (remote_page.dart, remote_input.dart); this only tells the canvas where on
// the screen the picture is ([CanvasModel.senseViewRect]).
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../common.dart' show gFFI;
import '../../../common/widgets/remote_input.dart' show RawKeyFocusScope, RawTouchGestureDetectorRegion;
import '../../../mobile/pages/remote_page.dart' show CursorPaint, ImagePaint;
import '../../../models/model.dart' show CanvasModel, FfiModel;

/// The picture's place on the screen changed. The whole remote screen fits it again; when only the
/// height changed (keyboard, key row) a picture the person zoomed into keeps its zoom and middle.
Future<void> senseMobileFitCanvas(CanvasModel canvas, Rect next) async {
  final old = canvas.senseViewRect;
  canvas.senseViewRect = next;
  if (old?.size == next.size) return;
  final zoomed = old != null && old.width == next.width && canvas.scale > canvas.viewStyle.scale * 1.01;
  final x = canvas.x;
  final y = canvas.y;
  final scale = canvas.scale;
  await canvas.updateViewStyle(notify: !zoomed);
  // Null: the session closed meanwhile.
  if (zoomed && canvas.senseViewRect != null) canvas.update(x, y + (next.height - old.height) / 2, scale);
}

class SenseMobileCanvas extends StatefulWidget {
  const SenseMobileCanvas({super.key, required this.id, required this.keys});

  final String id;

  /// A keyboard connected to the phone writes to the remote computer while this has the focus.
  final FocusNode keys;

  @override
  State<SenseMobileCanvas> createState() => _SenseMobileCanvasState();
}

class _SenseMobileCanvasState extends State<SenseMobileCanvas> {
  bool _fitting = false;

  Rect? _place() {
    if (!mounted) return null;
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.hasSize || box.size.isEmpty) return null;
    return box.localToGlobal(Offset.zero) & box.size;
  }

  /// One size after the other: the keyboard's animation changes it on every frame.
  Future<void> _measure() async {
    if (_fitting) return;
    _fitting = true;
    try {
      final canvas = gFFI.canvasModel;
      for (var r = _place(); r != null && r != canvas.senseViewRect; r = _place()) {
        await senseMobileFitCanvas(canvas, r);
      }
    } finally {
      _fitting = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final model = Provider.of<FfiModel>(context);
    final painted = ClipRect(
      child: LayoutBuilder(builder: (context, _) {
        WidgetsBinding.instance.addPostFrameCallback((_) => _measure());
        return Stack(fit: StackFit.expand, children: [
          ImagePaint(ffiModel: model),
          CursorPaint(widget.id),
        ]);
      }),
    );
    if (!model.pi.isSet.value) return painted;
    return RawKeyFocusScope(
      focusNode: widget.keys,
      inputModel: gFFI.inputModel,
      child: RawTouchGestureDetectorRegion(ffi: gFFI, child: painted),
    );
  }
}
