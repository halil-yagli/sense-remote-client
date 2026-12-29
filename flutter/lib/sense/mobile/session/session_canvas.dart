// Sense Remote: the remote picture and its touch gestures on the iPhone. Painting and gestures are
// RustDesk's mobile ones (remote_page.dart, remote_input.dart); this only tells the canvas where on
// the screen the picture is ([CanvasModel.senseViewRect]).
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../common.dart' show gFFI;
import '../../../common/widgets/remote_input.dart' show RawKeyFocusScope, RawTouchGestureDetectorRegion;
import '../../../mobile/pages/remote_page.dart' show CursorPaint, ImagePaint;
import '../../../models/model.dart' show FfiModel;

class SenseMobileCanvas extends StatefulWidget {
  const SenseMobileCanvas({super.key, required this.id, required this.keys});

  final String id;

  /// A keyboard connected to the phone writes to the remote computer while this has the focus.
  final FocusNode keys;

  @override
  State<SenseMobileCanvas> createState() => _SenseMobileCanvasState();
}

class _SenseMobileCanvasState extends State<SenseMobileCanvas> {
  void _measure(_) {
    if (!mounted) return;
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.hasSize || box.size.isEmpty) return;
    final rect = box.localToGlobal(Offset.zero) & box.size;
    final canvas = gFFI.canvasModel;
    if (canvas.senseViewRect == rect) return;
    final resized = canvas.senseViewRect?.size != rect.size;
    canvas.senseViewRect = rect;
    if (resized) canvas.updateViewStyle();
  }

  @override
  Widget build(BuildContext context) {
    final model = Provider.of<FfiModel>(context);
    final painted = ClipRect(
      child: LayoutBuilder(builder: (context, _) {
        WidgetsBinding.instance.addPostFrameCallback(_measure);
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
