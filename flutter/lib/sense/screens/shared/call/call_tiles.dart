// Sense Remote: the camera tiles of a video call (YH O11 "Düzen", H4 Sürüm 14; prototype
// P14 `.p14cams`, onay 2026-12-07). Not a popup but a layer: the other side large
// (≈240×135), "Sen" small (≈120×68), each dragged anywhere inside the area (never under
// the bar or the island), the place remembered on this computer. "–" makes them the
// smallest size, "×" hides them while the call goes on — not while this side's camera
// is on (G-B5: the other side sees you). No camera → the Sense logo and why (G-B4); the
// other side's microphone off → red "sessiz" by its name (G-B3).

import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../../../sense.dart';
import '../../../strings/call.dart';
import '../chat/chat_call.dart' show SenseCallTicker;
import '../chat/chat_controller.dart';
import 'call_hub.dart';
import 'call_strip.dart';
import 'data/cam_state.dart';
import 'data/tile_place.dart';

abstract final class SenseCallTileStyle {
  static const double radiusLarge = SenseRadii.categoryLarge;
  static const double radiusSmall = SenseRadii.button;
  static const double logoLarge = 34;
  static const double logoSmall = 20;
  static const double toolSize = 20;
  static const double toolGap = 3;
  static const double toolInset = 4;
  static const double nameInset = 6;
  static const double shadowOpacity = 0.65;
  static const double labelOpacity = 0.7;
  static const double fadedTool = 0.35;
}

/// Draws the picture of one side; null = the hub's picture (goldens pass a still).
typedef SenseCallPicture = Widget? Function(bool own);

class SenseCallTiles extends StatefulWidget {
  const SenseCallTiles({
    super.key,
    required this.hub,
    required this.peerName,
    this.top = 0,
    this.island = false,
    this.picture,
  });

  final SenseCallHub hub;

  /// "Sahadaki kişi" / "Sense Department".
  final String peerName;

  /// The session bar's height: the tiles never go under it.
  final double top;

  /// The Sense island sits at the top centre (Controller window).
  final bool island;
  final SenseCallPicture? picture;

  @override
  State<SenseCallTiles> createState() => _SenseCallTilesState();
}

class _SenseCallTilesState extends State<SenseCallTiles> {
  /// Place while a drag runs (saved when it ends).
  Offset? _dragLarge;
  Offset? _dragSmall;

  SenseCallHub get hub => widget.hub;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: hub,
      builder: (context, _) {
        if (!hub.showTiles) return const SizedBox.shrink(key: Key('sense-call-tiles-none'));
        return LayoutBuilder(builder: (context, box) {
          final b = SenseTileBounds(
            area: Size(box.maxWidth, box.maxHeight),
            top: widget.top,
            island: widget.island,
          );
          final p = hub.place;
          final large = b.clamp(_dragLarge ?? b.largeAt(p), senseTileBlock(large: true, mini: p.mini));
          final small = b.clamp(_dragSmall ?? b.smallAt(p), senseTileBlock(large: false, mini: p.mini));
          return Stack(key: const Key('sense-call-tiles'), clipBehavior: Clip.none, children: [
            Positioned(
              left: large.dx,
              top: large.dy,
              child: _drag(
                onMove: (d) => setState(() => _dragLarge = (_dragLarge ?? large) + d),
                onEnd: () {
                  final at = _dragLarge;
                  _dragLarge = null;
                  if (at != null) hub.moveTo(large: b.clamp(at, senseTileBlock(large: true, mini: p.mini)));
                },
                child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                  _tile(own: false, mini: p.mini),
                  if (!p.mini) ...[
                    const SizedBox(height: SenseCallTileSize.stripGap),
                    SenseCallTicker(
                      controller: hub.chat,
                      builder: (context, elapsed) => SenseCallStrip(
                        hub: hub,
                        elapsed: elapsed,
                        onEnd: hub.chat.endCall,
                      ),
                    ),
                  ],
                ]),
              ),
            ),
            // "Sen" is painted last: it must never be hidden under the large tile (Y1).
            Positioned(
              left: small.dx,
              top: small.dy,
              child: _drag(
                onMove: (d) => setState(() => _dragSmall = (_dragSmall ?? small) + d),
                onEnd: () {
                  final at = _dragSmall;
                  _dragSmall = null;
                  if (at != null) hub.moveTo(small: b.clamp(at, senseTileBlock(large: false, mini: p.mini)));
                },
                child: _tile(own: true, mini: p.mini),
              ),
            ),
          ]);
        });
      },
    );
  }

  Widget _drag({required ValueChanged<Offset> onMove, required VoidCallback onEnd, required Widget child}) {
    return MouseRegion(
      cursor: SystemMouseCursors.grab,
      child: GestureDetector(
        behavior: HitTestBehavior.deferToChild,
        onPanUpdate: (d) => onMove(d.delta),
        onPanEnd: (_) => onEnd(),
        onPanCancel: onEnd,
        child: child,
      ),
    );
  }

  Widget _tile({required bool own, required bool mini}) {
    final s = hub.state;
    final look = senseTileLook(s, own: own);
    final image = own ? hub.meImage : hub.peerImage;
    final custom = widget.picture?.call(own);
    final picture = look.picture ? (custom ?? (image == null ? null : _Picture(image: image))) : null;
    return SenseCallTile(
      key: Key(own ? 'sense-call-tile-me' : 'sense-call-tile-peer'),
      size: senseTileSize(large: !own, mini: mini),
      large: !own,
      name: own ? SenseCallStrings.me : widget.peerName,
      muted: own ? !hub.micOn : !s.peerMic,
      look: look,
      picture: picture,
      tools: own
          ? null
          : _TileTools(
              mini: mini,
              hideable: senseTilesHideable(s),
              onMini: hub.toggleMini,
              onHide: hub.hide,
            ),
    );
  }
}

class _Picture extends StatelessWidget {
  const _Picture({required this.image});

  final ui.Image image;

  @override
  Widget build(BuildContext context) => RawImage(image: image, fit: BoxFit.cover, filterQuality: FilterQuality.medium);
}

/// One tile (`.cv .vbox`): the picture, or the Sense logo with why; the name at the
/// bottom left; [tools] (– ×) at the top right while the pointer is over it.
class SenseCallTile extends StatefulWidget {
  const SenseCallTile({
    super.key,
    required this.size,
    required this.large,
    required this.name,
    required this.muted,
    required this.look,
    this.picture,
    this.tools,
  });

  final Size size;
  final bool large;
  final String name;
  final bool muted;
  final SenseTileLook look;
  final Widget? picture;
  final Widget? tools;

  @override
  State<SenseCallTile> createState() => _SenseCallTileState();
}

class _SenseCallTileState extends State<SenseCallTile> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final big = widget.size.width >= SenseCallTileSize.large.width;
    final radius = widget.large ? SenseCallTileStyle.radiusLarge : SenseCallTileStyle.radiusSmall;
    final look = widget.look;
    final showText = big && !look.picture;
    final body = widget.picture ??
        Center(
          child: Padding(
            padding: const EdgeInsets.all(6),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              SenseMark(
                width: big ? SenseCallTileStyle.logoLarge : SenseCallTileStyle.logoSmall,
                height: (big ? SenseCallTileStyle.logoLarge : SenseCallTileStyle.logoSmall) * 0.9,
              ),
              if (showText && look.title != null) ...[
                const SizedBox(height: 5),
                Text(look.title!,
                    key: const Key('sense-call-tile-title'),
                    textAlign: TextAlign.center,
                    style: SenseTextStyles.of(
                        size: SenseFontSize.capsSmall, weight: SenseFontWeight.bold, color: SenseColors.textSecondary)),
                if (look.line != null)
                  Text(look.line!,
                      textAlign: TextAlign.center,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: SenseTextStyles.of(size: SenseFontSize.capsSmall, color: SenseColors.textMuted)),
              ],
            ]),
          ),
        );
    return Semantics(
      container: true,
      label: [widget.name, if (widget.muted) SenseCallStrings.muted, if (!look.picture && look.title != null) look.title!]
          .join(' · '),
      child: MouseRegion(
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: Container(
          width: widget.size.width,
          height: widget.size.height,
          decoration: BoxDecoration(
            color: SenseColors.surface,
            border: Border.all(color: SenseColors.lineStrong),
            borderRadius: BorderRadius.circular(radius),
            boxShadow: [
              BoxShadow(
                  color: SenseColors.bg.withOpacity(SenseCallTileStyle.shadowOpacity),
                  offset: const Offset(0, 10),
                  blurRadius: 28),
            ],
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(radius - 1),
            child: Stack(fit: StackFit.expand, children: [
              ExcludeSemantics(child: body),
              Positioned(
                left: SenseCallTileStyle.nameInset,
                bottom: SenseCallTileStyle.nameInset - 2,
                child: _Name(name: widget.name, muted: widget.muted, small: !big),
              ),
              if (widget.tools != null)
                Positioned(
                  right: SenseCallTileStyle.toolInset,
                  top: SenseCallTileStyle.toolInset,
                  child: AnimatedOpacity(
                    opacity: _hover ? 1 : 0,
                    duration: SenseMotion.popupOpen.duration,
                    child: widget.tools,
                  ),
                ),
            ]),
          ),
        ),
      ),
    );
  }
}

class _Name extends StatelessWidget {
  const _Name({required this.name, required this.muted, required this.small});

  final String name;
  final bool muted;
  final bool small;

  @override
  Widget build(BuildContext context) {
    final size = small ? SenseFontSize.capsSmall - 1 : SenseFontSize.capsSmall;
    return Container(
      padding: EdgeInsets.symmetric(horizontal: small ? 5 : 6, vertical: 1),
      decoration: BoxDecoration(
        color: SenseColors.bg.withOpacity(SenseCallTileStyle.labelOpacity),
        borderRadius: BorderRadius.circular(SenseRadii.button),
      ),
      child: Text.rich(
        TextSpan(children: [
          TextSpan(text: name),
          if (muted)
            TextSpan(
              text: ' · ${SenseCallStrings.muted}',
              style: const TextStyle(fontWeight: SenseFontWeight.bold, color: SenseColors.dangerTextSoft),
            ),
        ]),
        key: Key(muted ? 'sense-call-name-muted' : 'sense-call-name'),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: SenseTextStyles.of(size: size),
      ),
    );
  }
}

/// "–"/"+" and "×" of the large tile (`.cv .tb`).
class _TileTools extends StatelessWidget {
  const _TileTools({required this.mini, required this.hideable, required this.onMini, required this.onHide});

  final bool mini;
  final bool hideable;
  final VoidCallback onMini;
  final VoidCallback onHide;

  @override
  Widget build(BuildContext context) {
    return Row(mainAxisSize: MainAxisSize.min, children: [
      _ToolButton(
        key: const Key('sense-call-mini'),
        text: mini ? '+' : '–',
        tip: mini ? SenseCallStrings.expand : SenseCallStrings.minimize,
        onTap: onMini,
      ),
      const SizedBox(width: SenseCallTileStyle.toolGap),
      _ToolButton(
        key: const Key('sense-call-hide'),
        text: '×',
        tip: hideable ? SenseCallStrings.hide : SenseCallStrings.hideLocked,
        onTap: hideable ? onHide : null,
      ),
    ]);
  }
}

class _ToolButton extends StatelessWidget {
  const _ToolButton({super.key, required this.text, required this.tip, required this.onTap});

  final String text;
  final String tip;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final b = SenseInteractive(
      onTap: onTap,
      tooltip: tip,
      semanticLabel: tip,
      builder: (context, s) => Container(
        width: SenseCallTileStyle.toolSize,
        height: SenseCallTileStyle.toolSize,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: SenseColors.bg.withOpacity(SenseCallTileStyle.labelOpacity),
          borderRadius: BorderRadius.circular(6),
        ),
        child: Text(text, style: SenseTextStyles.of(size: SenseFontSize.bodySmall, height: 1)),
      ),
    );
    return onTap == null ? Opacity(opacity: SenseCallTileStyle.fadedTool, child: b) : b;
  }
}

/// Chat popup line during a video call (`.p14hint`): "Kamera kutuları uzak ekranın
/// üstünde · sürükleyerek taşı" and, after "×", "Kutuları göster".
class SenseCallHint extends StatelessWidget {
  const SenseCallHint({super.key, required this.hub});

  final SenseCallHub hub;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: hub,
      builder: (context, _) {
        if (!hub.running || !hub.state.video || hub.chat.phase != SenseCallPhase.active) {
          return const SizedBox.shrink();
        }
        return Padding(
          key: const Key('sense-call-hint'),
          padding: const EdgeInsets.only(top: 6),
          child: Row(children: [
            const SenseStatusDot(color: SenseColors.ok, size: 7),
            const SizedBox(width: 7),
            Flexible(
              child: Text(SenseCallStrings.hint,
                  maxLines: 1, overflow: TextOverflow.ellipsis, style: SenseTextStyles.of(size: SenseFontSize.hint, color: SenseColors.textMuted)),
            ),
            if (hub.hidden) ...[
              Text(' · ', style: SenseTextStyles.of(size: SenseFontSize.hint, color: SenseColors.textMuted)),
              SenseInteractive(
                key: const Key('sense-call-show'),
                onTap: hub.show,
                semanticLabel: SenseCallStrings.showTiles,
                builder: (context, s) => Text(
                  SenseCallStrings.showTiles,
                  style: SenseTextStyles.of(size: SenseFontSize.hint).copyWith(decoration: TextDecoration.underline),
                ),
              ),
            ],
          ]),
        );
      },
    );
  }
}
