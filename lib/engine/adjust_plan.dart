import 'dart:typed_data';

import '../model/document.dart';
import 'adjustments.dart';
import 'blend.dart';
import 'compositor.dart';
import 'parallel.dart';

/// Side of the colour table of [buildColorTable].
const kTableCells = 33;

/// All corrections of [s] as a 3D colour table, RGBA bytes: red runs across
/// a cell, green down, and there is one cell per step of blue side by side
/// (an image of 33·33 × 33 pixels).
Uint8List buildColorTable(AdjustmentSettings s) {
  const n = kTableCells;
  final map = s.buildMap();
  final out = Uint8List(n * n * n * 4);
  final level = [for (var i = 0; i < n; i++) (i * 255 / (n - 1)).round()];
  var o = 0;
  for (var g = 0; g < n; g++) {
    for (var b = 0; b < n; b++) {
      for (var r = 0; r < n; r++) {
        final c = map(level[r], level[g], level[b]);
        out[o] = c >> 16;
        out[o + 1] = (c >> 8) & 255;
        out[o + 2] = c & 255;
        out[o + 3] = 255;
        o += 4;
      }
    }
  }
  return out;
}

/// What is done to the picture below an adjustment layer, step by step, up
/// to the finished composite.
sealed class AdjustStep {}

/// Recolour by [layer], an adjustment layer. [mask] holds its strength per
/// pixel (RGBA bytes, red is used), null = everywhere.
class RecolorStep extends AdjustStep {
  RecolorStep(this.layer, this.mask);
  final PhotoLayer layer;
  final Uint8List? mask;
}

/// Put [pixels] on top.
class CoverStep extends AdjustStep {
  CoverStep(this.pixels, this.opacity, {this.atop = false});
  final Future<Uint8List> pixels;
  final double opacity;

  /// Only where the picture already is (clipping mask).
  final bool atop;
}

/// Put the picture made so far on [below] and go on with the result.
class LandStep extends AdjustStep {
  LandStep(this.below, this.opacity);
  final Future<Uint8List> below;
  final double opacity;
}

/// The composite of a document split at one adjustment layer, so that a new
/// value of this layer needs neither the layers below nor those above again.
class AdjustPlan {
  AdjustPlan._(this.width, this.height, this.base, this.steps);

  final int width;
  final int height;

  /// Everything the layer recolours.
  final Future<Uint8List> base;
  final List<AdjustStep> steps;

  /// Null when something above the layer needs the whole compositor (blend
  /// modes, a faded group around it).
  static AdjustPlan? of(PhotoDocument doc, String layerId) {
    final w = doc.width, h = doc.height;
    final flat = <PhotoLayer>[];
    if (!_flatten(doc.layers, layerId, flat)) return null;
    final at = flat.indexWhere((l) => l.id == layerId);
    final target = flat[at];
    if (!target.visible) return null;

    var start = at;
    while (start > 0 && flat[start].clippedToPrevious) {
      start--;
    }
    final clipped =
        start < at &&
        flat[start].kind != LayerKind.adjustment &&
        target.clippedToPrevious;
    var end = at + 1;
    final List<PhotoLayer> below;
    final before = <PhotoLayer>[];
    PhotoLayer? clipBase;
    final atop = <PhotoLayer>[];
    if (clipped) {
      clipBase = flat[start];
      if (!clipBase.visible || clipBase.effectiveBlend != BlendMode.normal) {
        return null;
      }
      while (end < flat.length && flat[end].clippedToPrevious) {
        atop.add(flat[end++]);
      }
      before.addAll(flat.sublist(0, start));
      below = [_plain(clipBase), ...flat.sublist(start + 1, at)];
      if (atop.any((l) => l.visible && !_simple(l))) return null;
    } else {
      below = flat.sublist(0, at);
    }
    final above = flat.sublist(end);
    final runs = <List<PhotoLayer>>[];
    for (var i = 0; i < above.length;) {
      var j = i + 1;
      while (j < above.length && above[j].clippedToPrevious) {
        j++;
      }
      runs.add(above.sublist(i, j));
      i = j;
    }
    // layers clipped to an adjustment are drawn as if they were not: rare
    if (above.isNotEmpty && above.first.clippedToPrevious ||
        runs.any((r) => r.length > 1 && r.first.kind == LayerKind.adjustment)) {
      return null;
    }
    runs.removeWhere((r) => !r.first.visible);
    if (runs.any((r) => !_simple(r.first))) return null;

    // from here on everything is read at once, before the document changes
    final steps = <AdjustStep>[_recolor(target, w, h)];
    for (final l in atop) {
      if (!l.visible) continue;
      steps.add(
        l.kind == LayerKind.adjustment
            ? _recolor(l, w, h)
            : CoverStep(
                compositeParallel([_plain(l)], w, h),
                l.opacity,
                atop: true,
              ),
      );
    }
    if (clipBase != null) {
      steps.add(LandStep(compositeParallel(before, w, h), clipBase.opacity));
    }
    for (var i = 0; i < runs.length; i++) {
      if (runs[i].first.kind == LayerKind.adjustment) {
        steps.add(_recolor(runs[i].first, w, h));
        continue;
      }
      final cover = <PhotoLayer>[];
      while (i < runs.length && runs[i].first.kind != LayerKind.adjustment) {
        cover.addAll(runs[i++]);
      }
      i--;
      steps.add(CoverStep(compositeParallel(cover, w, h), 1));
    }
    return AdjustPlan._(w, h, compositeParallel(below, w, h), steps);
  }

  /// Opens the groups around [id] that change nothing by themselves.
  static bool _flatten(List<PhotoLayer> list, String id, List<PhotoLayer> out) {
    var found = false;
    for (var i = 0; i < list.length; i++) {
      final l = list[i];
      final inside =
          l.isGroup &&
          l.id != id &&
          l.selfAndDescendants.any((x) => x.id == id);
      if (!inside) {
        found |= l.id == id;
        out.add(l);
        continue;
      }
      final clipping =
          l.clippedToPrevious ||
          (i + 1 < list.length && list[i + 1].clippedToPrevious);
      if (clipping || !_open(l)) return false;
      final children = l.children!;
      // the bottom layer of a group has nothing in the group to be clipped to
      if (children.first.clippedToPrevious) return false;
      if (!_flatten(children, id, out)) return false;
      found = true;
    }
    return found;
  }

  static bool _open(PhotoLayer g) =>
      g.visible &&
      g.passThrough &&
      g.opacity >= 1 &&
      (g.mask == null || !g.maskEnabled);

  /// Can be drawn apart and put on the picture afterwards.
  static bool _simple(PhotoLayer l) {
    if (l.kind == LayerKind.group && l.passThrough) {
      if (!l.visible) return true;
      return _open(l) &&
          l.children!.every(
            (c) => !c.visible || (c.kind != LayerKind.adjustment && _simple(c)),
          );
    }
    return l.effectiveBlend == BlendMode.normal;
  }

  /// [l] at full strength: its opacity is used when it lands.
  static PhotoLayer _plain(PhotoLayer l) => PhotoLayer(
    id: l.id,
    name: l.name,
    image: l.image,
    kind: l.kind,
    visible: l.visible,
    mask: l.mask,
    maskEnabled: l.maskEnabled,
    maskDensity: l.maskDensity,
    children: l.children,
    passThrough: false,
    effects: l.effects,
  );

  static RecolorStep _recolor(PhotoLayer l, int w, int h) {
    final m = maskFactors(l, w, h);
    if (m == null) return RecolorStep(l, null);
    final out = Uint8List(w * h * 4);
    for (var i = 0, o = 0; i < m.length; i++, o += 4) {
      out[o] = (m[i] * 255).round();
      out[o + 3] = 255;
    }
    return RecolorStep(l, out);
  }
}
