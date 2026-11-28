// Sense Remote (Sürüm 13, B-9): a question, menu or popup that takes the keyboard focus
// gives it back when it closes. Without this, the terminal (and the remote screen until the
// pointer enters it again) loses the keys typed after an in-place question or a menu.
import 'package:flutter/widgets.dart';

/// Wraps a short-lived layer that may take the focus (autofocus button, menu, text field).
/// When the layer leaves the tree while the focus is inside it, the focus goes back to the
/// node that had it before the layer opened, if that node is still there and nothing else
/// took the focus meanwhile.
class SenseFocusReturn extends StatefulWidget {
  const SenseFocusReturn({super.key, required this.child});

  final Widget child;

  @override
  State<SenseFocusReturn> createState() => _SenseFocusReturnState();
}

class _SenseFocusReturnState extends State<SenseFocusReturn> {
  FocusNode? _before;
  bool _inside = false;

  @override
  void initState() {
    super.initState();
    // Autofocus inside the layer runs after this build: this is still the old focus.
    _before = FocusManager.instance.primaryFocus;
  }

  @override
  void dispose() {
    final before = _before;
    if (_inside && before != null) senseReturnFocus(before);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Focus(
        canRequestFocus: false,
        skipTraversal: true,
        onFocusChange: (has) => _inside = has,
        child: widget.child,
      );
}

/// After this frame, gives the focus back to [before] when the focus went nowhere in
/// particular (a scope, or none) and [before] is still in the tree.
void senseReturnFocus(FocusNode before) {
  WidgetsBinding.instance.addPostFrameCallback((_) {
    final now = FocusManager.instance.primaryFocus;
    if (identical(now, before)) return;
    final idle = now == null || now is FocusScopeNode || now.context == null;
    if (!idle) return;
    if (before.context?.mounted != true || !before.canRequestFocus) return;
    try {
      before.requestFocus();
    } catch (_) {
      // The node went away in this frame (its page closed): nothing to give back.
    }
  });
}
