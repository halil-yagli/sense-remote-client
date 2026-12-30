// Sense Remote: the iPhone app's only popup pattern — a sheet from the bottom, or a panel on
// the right while the phone lies on its side (prototype `.ip-sheet`). A page holds one sheet at
// a time: [child] is what is open now, null = closed.
import 'package:flutter/material.dart';

import '../sense.dart';
import '../strings/mobile.dart';
import 'mobile_ui.dart';

class SenseMobileSheet extends StatelessWidget {
  const SenseMobileSheet({super.key, required this.title, this.sub, required this.onClose, required this.child, this.footer, this.scroll});

  final String title;
  final String? sub;
  final VoidCallback onClose;

  /// Scrolls when it does not fit.
  final Widget child;
  final ScrollController? scroll;

  /// Stays at the bottom (the chat's message field, "Bağlan" on its side).
  final Widget? footer;

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final side = senseMobileOnSide(context);
    final radius = side
        ? const BorderRadius.horizontal(left: Radius.circular(SenseMobileSize.sheetRadius))
        : const BorderRadius.vertical(top: Radius.circular(SenseMobileSize.sheetRadius));
    // The system keyboard (chat) pushes the sheet up; the home indicator is under it then.
    final keyboard = media.viewInsets.bottom;
    final bottom = keyboard > 0 ? 12.0 : (media.padding.bottom < 18 ? 18.0 : media.padding.bottom);
    final right = side ? media.padding.right : 0.0;
    final panel = Container(
      width: side ? SenseMobileSize.sideSheet + right : double.infinity,
      constraints: side
          ? null
          : BoxConstraints(maxHeight: (media.size.height - keyboard - media.padding.top) * (keyboard > 0 ? 1 : .92)),
      decoration: BoxDecoration(
        color: SenseColors.surface,
        borderRadius: radius,
        border: Border.all(color: SenseColors.lineStrong),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(mainAxisSize: side ? MainAxisSize.max : MainAxisSize.min, children: [
        Padding(
          padding: EdgeInsets.fromLTRB(18, 14, 8 + right, 6),
          child: Row(children: [
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(title, style: senseMobileText(SenseMobileSize.sheetTitle, weight: SenseFontWeight.bold)),
                if (sub != null && sub!.isNotEmpty)
                  Text(sub!, style: senseMobileText(SenseMobileSize.small, color: SenseColors.textMuted)),
              ]),
            ),
            SenseMobileClose(key: const Key('sense-m-sheet-close'), label: SenseMobileStrings.close, onTap: onClose),
          ]),
        ),
        Flexible(
          fit: side ? FlexFit.tight : FlexFit.loose,
          child: _SheetScroll(
            controller: scroll,
            padding: EdgeInsets.fromLTRB(18, 4, 18 + right, footer == null ? bottom : 8),
            child: child,
          ),
        ),
        if (footer != null) Padding(padding: EdgeInsets.fromLTRB(18, 4, 18 + right, bottom), child: footer),
      ]),
    );
    return Padding(
      padding: EdgeInsets.only(bottom: keyboard),
      child: Align(alignment: side ? Alignment.centerRight : Alignment.bottomCenter, child: panel),
    );
  }
}

/// The sheet's contents. The thin mark at the edge is there while more is below or above, not only
/// during a scroll: a row cut by the edge looked like the end.
class _SheetScroll extends StatefulWidget {
  const _SheetScroll({required this.controller, required this.padding, required this.child});

  final ScrollController? controller;
  final EdgeInsets padding;
  final Widget child;

  @override
  State<_SheetScroll> createState() => _SheetScrollState();
}

class _SheetScrollState extends State<_SheetScroll> {
  final ScrollController _own = ScrollController();

  @override
  void dispose() {
    _own.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller ?? _own;
    return RawScrollbar(
      controller: controller,
      thumbVisibility: true,
      fadeDuration: Duration.zero,
      interactive: false,
      thickness: 3,
      radius: const Radius.circular(2),
      thumbColor: SenseColors.textDim,
      padding: EdgeInsets.only(right: widget.padding.right - 12, bottom: 8),
      child: ScrollConfiguration(
        behavior: ScrollConfiguration.of(context).copyWith(scrollbars: false),
        child: SingleChildScrollView(controller: controller, padding: widget.padding, child: widget.child),
      ),
    );
  }
}

/// [page] with at most one [sheet] over it.
class SenseMobileSheetHost extends StatelessWidget {
  const SenseMobileSheetHost({super.key, required this.page, required this.sheet, required this.onClose});

  final Widget page;
  final Widget? sheet;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final open = sheet;
    return Stack(fit: StackFit.expand, children: [
      // Behind an open sheet nothing can be reached, also not by VoiceOver.
      ExcludeSemantics(excluding: open != null, child: page),
      if (open != null) ...[
        Positioned.fill(
          child: Semantics(
            button: true,
            label: SenseMobileStrings.close,
            child: GestureDetector(
              key: const Key('sense-m-sheet-dim'),
              behavior: HitTestBehavior.opaque,
              onTap: onClose,
              child: ColoredBox(color: SenseColors.bg.withOpacity(.6)),
            ),
          ),
        ),
        Positioned.fill(child: _SlideIn(child: open)),
      ],
    ]);
  }
}

class _SlideIn extends StatelessWidget {
  const _SlideIn({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (MediaQuery.of(context).disableAnimations) return child;
    final side = senseMobileOnSide(context); // from the edge it stands on
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 1, end: 0),
      duration: SenseMotion.popupOpen.duration,
      curve: Curves.easeOut,
      child: child,
      builder: (context, v, c) => FractionalTranslation(
          translation: side ? Offset(v * .15, 0) : Offset(0, v * .15), child: Opacity(opacity: 1 - v, child: c)),
    );
  }
}
