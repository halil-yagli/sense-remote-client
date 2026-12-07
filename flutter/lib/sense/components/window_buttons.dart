// Sense Remote (Sürüm 14, YH O1, #184 #185): the window buttons of the session windows —
// "–" küçült · "▢" büyüt / geri al · "×" kapat — on the right end of the bar (prototype
// `.p14wc`: 46 px wide, the full bar height, thin 10 px glyphs; hover = hover surface + white,
// "×" hover = red). macOS draws its own traffic lights instead (the bar keeps
// `SenseSizes.sessionMacTrafficInset` free on the left), so this is not drawn there.
//
// A plain widget: what the buttons do comes in as callbacks, so goldens draw it without a window.
import 'package:flutter/widgets.dart';

import '../tokens/sense_tokens.dart';
import 'button.dart';

/// Width of one window button (prototype `.p14wc button`).
const double kSenseWindowButtonWidth = 46;

/// Glyph box (prototype `svg` 10 × 10, stroke 1.1).
const double _kGlyph = 10;
const double _kStroke = 1.1;

enum SenseWindowGlyph { minimize, maximize, restore, close }

/// Texts of the three buttons (tooltips and screen reader labels; strings/ owns them).
class SenseWindowButtonLabels {
  const SenseWindowButtonLabels({
    required this.minimize,
    required this.maximize,
    required this.restore,
    required this.close,
  });

  final String minimize;
  final String maximize;
  final String restore;

  /// Says what "×" does in this window (main: ends the connection; extra screen: only this window).
  final String close;
}

class SenseWindowButtons extends StatelessWidget {
  const SenseWindowButtons({
    super.key,
    required this.labels,
    required this.maximized,
    this.onMinimize,
    this.onToggleMaximize,
    this.onClose,
  });

  final SenseWindowButtonLabels labels;

  /// Drives the maximise / restore glyph.
  final bool maximized;
  final VoidCallback? onMinimize;
  final VoidCallback? onToggleMaximize;
  final VoidCallback? onClose;

  @override
  Widget build(BuildContext context) {
    return Row(
      key: const ValueKey('sense-window-buttons'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _WindowButton(
          key: const ValueKey('sense-window-minimize'),
          glyph: SenseWindowGlyph.minimize,
          label: labels.minimize,
          onTap: onMinimize,
        ),
        _WindowButton(
          key: const ValueKey('sense-window-maximize'),
          glyph: maximized ? SenseWindowGlyph.restore : SenseWindowGlyph.maximize,
          label: maximized ? labels.restore : labels.maximize,
          onTap: onToggleMaximize,
        ),
        _WindowButton(
          key: const ValueKey('sense-window-close'),
          glyph: SenseWindowGlyph.close,
          label: labels.close,
          onTap: onClose,
          danger: true,
        ),
      ],
    );
  }
}

class _WindowButton extends StatelessWidget {
  const _WindowButton({super.key, required this.glyph, required this.label, required this.onTap, this.danger = false});

  final SenseWindowGlyph glyph;
  final String label;
  final VoidCallback? onTap;
  final bool danger;

  @override
  Widget build(BuildContext context) {
    return SenseInteractive(
      onTap: onTap,
      tooltip: label,
      semanticLabel: label,
      builder: (context, s) {
        final hot = s.hovered || s.pressed;
        final bg = !hot ? null : (danger ? SenseColors.danger : SenseColors.hover);
        return Container(
          width: kSenseWindowButtonWidth,
          color: bg,
          alignment: Alignment.center,
          child: CustomPaint(
            size: const Size.square(_kGlyph),
            painter: SenseWindowGlyphPainter(glyph, hot ? SenseColors.text : SenseColors.textSecondary),
          ),
        );
      },
    );
  }
}

/// The prototype's 10 × 10 glyphs, drawn as thin strokes.
class SenseWindowGlyphPainter extends CustomPainter {
  const SenseWindowGlyphPainter(this.glyph, this.color);

  final SenseWindowGlyph glyph;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final k = size.width / _kGlyph;
    final p = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = _kStroke * k;
    Offset o(double x, double y) => Offset(x * k, y * k);
    switch (glyph) {
      case SenseWindowGlyph.minimize:
        canvas.drawLine(o(0, 5.5), o(10, 5.5), p);
      case SenseWindowGlyph.maximize:
        canvas.drawRect(Rect.fromPoints(o(.5, .5), o(9.5, 9.5)), p);
      case SenseWindowGlyph.restore:
        canvas.drawRect(Rect.fromPoints(o(2.5, .5), o(9.5, 7.5)), p);
        canvas.drawPath(
          Path()
            ..moveTo(.5 * k, 2.5 * k)
            ..lineTo(2.5 * k, 2.5 * k)
            ..moveTo(.5 * k, 2.5 * k)
            ..lineTo(.5 * k, 9.5 * k)
            ..lineTo(7.5 * k, 9.5 * k)
            ..lineTo(7.5 * k, 7.5 * k),
          p,
        );
      case SenseWindowGlyph.close:
        canvas.drawLine(o(0, 0), o(10, 10), p);
        canvas.drawLine(o(10, 0), o(0, 10), p);
    }
  }

  @override
  bool shouldRepaint(SenseWindowGlyphPainter old) => old.glyph != glyph || old.color != color;
}
