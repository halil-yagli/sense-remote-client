// Sense Remote: sizes and small controls of the iPhone app (#198; prototype `.ip-*`).
// Desktop components are drawn for a mouse; here every target is at least 44 pt.
import 'package:flutter/material.dart';

import '../sense.dart';

/// Sizes of the prototype's IPHONE block, in points.
abstract final class SenseMobileSize {
  static const double page = 18;
  static const double touch = 44;

  /// Between two columns while the phone lies on its side.
  static const double gap = 14;
  static const double button = 52;
  static const double row = 66;
  static const double tabBar = 56;
  static const double cardRadius = 16;
  static const double controlRadius = 14;
  static const double sheetRadius = 26;

  /// Width of a sheet beside the picture while the phone lies on its side.
  static const double sideSheet = 350;

  // Text sizes (the desktop scale is too small to read at arm's length).
  static const double h1 = 30;
  static const double h2 = 24;
  static const double code = 38;
  static const double sheetTitle = 18;
  static const double group = 16;
  static const double body = 15;
  static const double action = 14;
  static const double small = 13;
  static const double tiny = 12;
}

/// The phone lies on its side: the screens put things beside each other.
bool senseMobileOnSide(BuildContext context) {
  final size = MediaQuery.of(context).size;
  return size.width > size.height;
}

TextStyle senseMobileText(double size,
        {FontWeight weight = SenseFontWeight.regular, Color color = SenseColors.text, double? spacing, double? height}) =>
    SenseTextStyles.of(size: size, weight: weight, color: color, letterSpacingEm: spacing, height: height);

enum SenseMobileButtonKind { primary, normal, danger, dangerText }

class SenseMobileButton extends StatelessWidget {
  const SenseMobileButton({
    super.key,
    required this.label,
    required this.onTap,
    this.kind = SenseMobileButtonKind.normal,
    this.height = SenseMobileSize.button,
    this.size = SenseMobileSize.group,
  });

  final String label;

  /// Null = cannot be used now.
  final VoidCallback? onTap;
  final SenseMobileButtonKind kind;
  final double height;
  final double size;

  @override
  Widget build(BuildContext context) {
    final primary = kind == SenseMobileButtonKind.primary;
    final danger = kind == SenseMobileButtonKind.danger;
    final base = primary
        ? SenseColors.text
        : danger
            ? SenseColors.danger
            : SenseColors.surface;
    final fg = primary
        ? SenseColors.bg
        : kind == SenseMobileButtonKind.dangerText
            ? SenseColors.dangerText
            : SenseColors.text;
    return Opacity(
      opacity: onTap == null ? 0.45 : 1,
      child: SenseInteractive(
        onTap: onTap,
        semanticLabel: label,
        builder: (context, s) => ExcludeSemantics(
          child: Container(
            height: height,
            alignment: Alignment.center,
            padding: const EdgeInsets.symmetric(horizontal: 14),
            decoration: BoxDecoration(
              color: s.pressed ? Color.lerp(base, SenseColors.textMuted, .35) : base,
              borderRadius: BorderRadius.circular(SenseMobileSize.controlRadius),
              border: primary || danger ? null : Border.all(color: SenseColors.line),
            ),
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(label, maxLines: 1, style: senseMobileText(size, weight: SenseFontWeight.bold, color: fg)),
            ),
          ),
        ),
      ),
    );
  }
}

/// Card with a hairline between its rows.
class SenseMobileCard extends StatelessWidget {
  const SenseMobileCard({super.key, required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Container(
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(
          color: SenseColors.surface,
          borderRadius: BorderRadius.circular(SenseMobileSize.cardRadius),
          border: Border.all(color: SenseColors.line),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            for (var i = 0; i < children.length; i++) ...[
              if (i > 0) const ColoredBox(color: SenseColors.line, child: SizedBox(height: 1)),
              children[i],
            ],
          ],
        ),
      );
}

/// Title, optional second line, value or control on the right.
class SenseMobileRow extends StatelessWidget {
  const SenseMobileRow({
    super.key,
    required this.title,
    this.titleColor = SenseColors.text,
    this.sub,
    this.value,
    this.valueColor = SenseColors.textMuted,
    this.trailing,
    this.onTap,
    this.selected,
  });

  final String title;
  final Color titleColor;
  final String? sub;
  final String? value;
  final Color valueColor;
  final Widget? trailing;
  final VoidCallback? onTap;
  final bool? selected;

  @override
  Widget build(BuildContext context) {
    Widget body(bool pressed) => Container(
          constraints: const BoxConstraints(minHeight: 52),
          color: pressed ? SenseColors.hover : null,
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          child: Row(children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(title,
                      style: senseMobileText(SenseMobileSize.body, weight: SenseFontWeight.medium, color: titleColor)),
                  if (sub != null) Text(sub!, style: senseMobileText(SenseMobileSize.small, color: SenseColors.textMuted)),
                ],
              ),
            ),
            if (value != null) ...[
              const SizedBox(width: 12),
              // Only as wide as its text: the value ends at the right edge.
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 190),
                child: Text(value!,
                    textAlign: TextAlign.right,
                    overflow: TextOverflow.ellipsis,
                    style: senseMobileText(SenseMobileSize.action, color: valueColor)),
              ),
            ],
            if (trailing != null) ...[const SizedBox(width: 12), trailing!],
          ]),
        );
    if (onTap == null) return body(false);
    return SenseInteractive(
      onTap: onTap,
      selected: selected,
      builder: (context, s) => body(s.pressed),
    );
  }
}

/// Row with a switch; the whole row is the target.
class SenseMobileSwitchRow extends StatelessWidget {
  const SenseMobileSwitchRow({super.key, required this.title, this.sub, required this.value, required this.onChanged});

  final String title;
  final String? sub;
  final bool value;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) => SenseInteractive(
        onTap: onChanged == null ? null : () => onChanged!(!value),
        toggled: value,
        semanticLabel: title,
        builder: (context, s) => ExcludeSemantics(
          child: SenseMobileRow(title: title, sub: sub, trailing: _Switch(on: value, enabled: onChanged != null)),
        ),
      );
}

/// A few choices side by side, one of them chosen.
class SenseMobileSegment extends StatelessWidget {
  const SenseMobileSegment({super.key, required this.options, required this.value, required this.onChanged});

  final Map<String, String> options;
  final String? value;
  final ValueChanged<String>? onChanged;

  @override
  Widget build(BuildContext context) => Opacity(
        opacity: onChanged == null ? 0.45 : 1,
        child: Container(
          padding: const EdgeInsets.all(3),
          decoration: BoxDecoration(
            color: SenseColors.bg,
            borderRadius: BorderRadius.circular(SenseMobileSize.controlRadius),
            border: Border.all(color: SenseColors.line),
          ),
          child: Row(children: [
            for (final MapEntry(:key, value: label) in options.entries)
              Expanded(
                child: SenseInteractive(
                  key: Key('sense-m-choice-$key'),
                  selected: key == value,
                  onTap: onChanged == null ? null : () => onChanged!(key),
                  builder: (context, s) => Container(
                    height: SenseMobileSize.touch,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: key == value ? SenseColors.text : (s.pressed ? SenseColors.hover : null),
                      borderRadius: BorderRadius.circular(SenseMobileSize.controlRadius - 3),
                    ),
                    child: Text(label,
                        maxLines: 1,
                        style: senseMobileText(SenseMobileSize.action,
                            weight: SenseFontWeight.medium, color: key == value ? SenseColors.bg : SenseColors.text)),
                  ),
                ),
              ),
          ]),
        ),
      );
}

class _Switch extends StatelessWidget {
  const _Switch({required this.on, required this.enabled});

  final bool on;
  final bool enabled;

  @override
  Widget build(BuildContext context) => Opacity(
        opacity: enabled ? 1 : 0.45,
        child: AnimatedContainer(
          duration: SenseMotion.popupOpen.duration,
          width: 50,
          height: 30,
          padding: const EdgeInsets.all(2),
          alignment: on ? Alignment.centerRight : Alignment.centerLeft,
          decoration: BoxDecoration(
            // Brand green, darker: the white knob has to stay readable on it.
            color: on ? Color.lerp(SenseColors.ok, SenseColors.bg, .34) : SenseColors.lineStrong,
            borderRadius: BorderRadius.circular(15),
          ),
          child: const DecoratedBox(
            decoration: BoxDecoration(color: SenseColors.text, shape: BoxShape.circle),
            child: SizedBox.square(dimension: 26),
          ),
        ),
      );
}

/// Bordered box with a title and one line under it.
class SenseMobileStatusBox extends StatelessWidget {
  const SenseMobileStatusBox({super.key, required this.title, required this.text, this.level = SenseLevel.unknown});

  final String title;
  final String text;
  final SenseLevel level;

  @override
  Widget build(BuildContext context) => Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 12),
        decoration: BoxDecoration(
          color: SenseColors.bg,
          borderRadius: BorderRadius.circular(SenseMobileSize.controlRadius),
          border: Border.all(
              color: switch (level) {
            SenseLevel.ok => SenseColors.ok.withOpacity(.4),
            SenseLevel.warn => SenseColors.warn,
            SenseLevel.hot => SenseColors.hot,
            SenseLevel.unknown => SenseColors.lineStrong,
          }),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(title, style: senseMobileText(SenseMobileSize.body, weight: SenseFontWeight.bold)),
          if (text.isNotEmpty) ...[
            const SizedBox(height: 2),
            Text(text, style: senseMobileText(SenseMobileSize.small, color: SenseColors.textMuted, height: 1.4)),
          ],
        ]),
      );
}

class SenseMobileField extends StatelessWidget {
  const SenseMobileField({
    super.key,
    required this.controller,
    required this.hint,
    this.obscure = false,
    this.autofocus = false,
    this.error = false,
    this.keyboardType,
    this.maxLength,
    this.onSubmitted,
    this.onChanged,
    this.leading,
    this.trailing,
    this.action = TextInputAction.done,
    this.focusNode,
  });

  final TextEditingController controller;
  final FocusNode? focusNode;
  final String hint;
  final bool obscure;
  final bool autofocus;
  final bool error;
  final TextInputType? keyboardType;
  final int? maxLength;
  final ValueChanged<String>? onSubmitted;
  final ValueChanged<String>? onChanged;
  final Widget? leading;
  final Widget? trailing;
  final TextInputAction action;

  @override
  Widget build(BuildContext context) => Container(
        constraints: const BoxConstraints(minHeight: SenseMobileSize.touch),
        padding: EdgeInsets.only(left: leading == null ? 14 : 0),
        decoration: BoxDecoration(
          color: SenseColors.raised,
          borderRadius: BorderRadius.circular(12),
          border: error ? Border.all(color: SenseColors.danger) : null,
        ),
        child: Row(children: [
          if (leading != null) leading!,
          Expanded(
            child: Material(
              type: MaterialType.transparency,
              child: TextField(
                controller: controller,
                focusNode: focusNode,
                obscureText: obscure,
                autofocus: autofocus,
                autocorrect: !obscure,
                enableSuggestions: !obscure,
                keyboardType: keyboardType,
                maxLength: maxLength,
                textInputAction: action,
                onSubmitted: onSubmitted,
                onChanged: onChanged,
                cursorColor: SenseColors.text,
                style: senseMobileText(SenseMobileSize.body),
                decoration: InputDecoration(
                  isDense: true,
                  counterText: '',
                  filled: false,
                  hintText: hint,
                  hintStyle: senseMobileText(SenseMobileSize.body, color: SenseColors.textDim),
                  border: InputBorder.none,
                  enabledBorder: InputBorder.none,
                  focusedBorder: InputBorder.none,
                  contentPadding: const EdgeInsets.symmetric(vertical: 11),
                ),
              ),
            ),
          ),
          if (trailing != null) trailing! else const SizedBox(width: 14),
        ]),
      );
}

/// "Kapat" cross, 44 pt.
class SenseMobileClose extends StatelessWidget {
  const SenseMobileClose({super.key, required this.label, required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => SenseInteractive(
        onTap: onTap,
        semanticLabel: label,
        builder: (context, s) => SizedBox.square(
          dimension: SenseMobileSize.touch,
          child: Center(
            child: SenseGlyph(SenseGlyphKind.cross,
                size: SenseMobileSize.action, color: s.pressed ? SenseColors.text : SenseColors.textMuted),
          ),
        ),
      );
}
