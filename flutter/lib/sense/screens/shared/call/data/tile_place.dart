// Sense Remote: where the call tiles sit (YH O11 "Düzen"; prototype `.p14cams`; onay
// 2026-12-07: varsayılan yer uzak ekranın sol üstü). Pure: the tiles stay inside the
// area, never under the session bar or the Sense island, and the place is remembered on
// this computer (local option, JSON).

import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui';

import '../../../../tokens/sense_tokens.dart';

abstract final class SenseCallTileSize {
  /// The other side: ≈240×135 (`call.tileLarge`).
  static const Size large = Size(SenseSizes.callTileLargeWidth, SenseSizes.callTileLargeHeight);

  /// "Sen": ≈120×68 (`call.tileSmall`).
  static const Size small = Size(SenseSizes.callTileSmallWidth, SenseSizes.callTileSmallHeight);

  /// "En küçük boyuta indir" (`.p14cams.mini`): the large tile takes the small size and
  /// the small one two thirds of it (80×46 in the prototype).
  static const double miniRatio = 2 / 3;

  /// First place: from the top-left corner of the area (`left:16px; top:14px`).
  static const Offset start = Offset(16, 14);

  /// Tiles never go closer than this to an edge.
  static const double edge = 8;

  /// Strip under the large tile (`.strip`: 6 px margin + 4 px padding + 28 px buttons + 2
  /// px frame).
  static const double stripGap = 6;
  static const double stripHeight = 38;
}

Size senseTileSize({required bool large, required bool mini}) {
  if (large) return mini ? SenseCallTileSize.small : SenseCallTileSize.large;
  return mini ? SenseCallTileSize.small * SenseCallTileSize.miniRatio : SenseCallTileSize.small;
}

/// The moving block of a tile: the large one carries its strip (not when mini).
Size senseTileBlock({required bool large, required bool mini}) {
  final s = senseTileSize(large: large, mini: mini);
  if (!large || mini) return s;
  return Size(s.width, s.height + SenseCallTileSize.stripGap + SenseCallTileSize.stripHeight);
}

/// Saved place of the tiles. Null offsets = the first place.
class SenseTilePlace {
  const SenseTilePlace({this.large, this.small, this.mini = false});

  final Offset? large;
  final Offset? small;
  final bool mini;

  SenseTilePlace copyWith({Offset? large, Offset? small, bool? mini}) => SenseTilePlace(
        large: large ?? this.large,
        small: small ?? this.small,
        mini: mini ?? this.mini,
      );

  String encode() => jsonEncode({
        if (large != null) 'l': [large!.dx.round(), large!.dy.round()],
        if (small != null) 's': [small!.dx.round(), small!.dy.round()],
        if (mini) 'm': true,
      });

  /// Broken or empty text = the first place.
  static SenseTilePlace decode(String raw) {
    try {
      final d = jsonDecode(raw);
      if (d is! Map) return const SenseTilePlace();
      Offset? at(Object? v) =>
          v is List && v.length == 2 && v[0] is num && v[1] is num
              ? Offset((v[0] as num).toDouble(), (v[1] as num).toDouble())
              : null;
      return SenseTilePlace(large: at(d['l']), small: at(d['s']), mini: d['m'] == true);
    } catch (_) {
      return const SenseTilePlace();
    }
  }
}

/// Keep-out of the area: [top] = the session bar's height (nothing goes under it);
/// [island] = the Sense island at the top centre (a tile over the centre band starts
/// below it).
class SenseTileBounds {
  const SenseTileBounds({required this.area, this.top = 0, this.island = false});

  final Size area;
  final double top;
  final bool island;

  Offset clamp(Offset p, Size block) {
    const e = SenseCallTileSize.edge;
    final x = p.dx.clamp(e, math.max(e, area.width - block.width - e)).toDouble();
    var minY = top + e;
    if (island) {
      final half = SenseSizes.islandWidthHover / 2 + e;
      final centre = area.width / 2;
      final overBand = x < centre + half && x + block.width > centre - half;
      if (overBand) minY = math.max(minY, top + SenseSizes.islandHeightHover + e);
    }
    final y = p.dy.clamp(minY, math.max(minY, area.height - block.height - e)).toDouble();
    return Offset(x, y);
  }

  /// First places: large at the top left, "Sen" right of it.
  Offset firstLarge() => clamp(Offset(SenseCallTileSize.start.dx, top + SenseCallTileSize.start.dy),
      senseTileBlock(large: true, mini: false));

  /// Right of the large tile; when the area is too narrow for that (the Host's call column is
  /// 256 px) it goes under the large tile and its strip, so it is never hidden behind it (Y1).
  Offset firstSmall(bool mini) {
    final l = firstLarge();
    final w = senseTileSize(large: true, mini: mini).width;
    final block = senseTileBlock(large: false, mini: mini);
    final right = l.dx + w + SenseSizes.callTileGap;
    if (right + block.width + SenseCallTileSize.edge <= area.width) return clamp(Offset(right, l.dy), block);
    final under = senseTileBlock(large: true, mini: mini).height + SenseSizes.callTileGap;
    return clamp(Offset(l.dx, l.dy + under), block);
  }

  Offset largeAt(SenseTilePlace p) =>
      clamp(p.large ?? firstLarge(), senseTileBlock(large: true, mini: p.mini));

  Offset smallAt(SenseTilePlace p) =>
      clamp(p.small ?? firstSmall(p.mini), senseTileBlock(large: false, mini: p.mini));
}
