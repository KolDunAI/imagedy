import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show Rect;

import 'package:image/image.dart' as img;

import '../engine/blend.dart';
import '../engine/adjustments.dart';
import '../engine/effects.dart';
import '../engine/paint_ops.dart' show pixelAt, setPx;
import '../engine/selection.dart';
import '../engine/compositor.dart';
import '../engine/transform_ops.dart' show GrayPlane;

export '../engine/compositor.dart' show compositeDocument, compositeBelow;

enum LayerKind { raster, text, adjustment, group }

/// Editable text payload backing a [LayerKind.text] layer. The layer's
/// raster [PhotoLayer.image] is regenerated from this by the UI layer
/// (Flutter text rendering) whenever it changes.
class TextLayerData {
  TextLayerData({
    required this.text,
    required this.x,
    required this.y,
    required this.fontSize,
    required this.argb,
    this.bold = false,
    this.italic = false,
  });

  String text;
  double x; // document coords of the text origin (top-left)
  double y;
  double fontSize;
  int argb;
  bool bold;
  bool italic;

  TextLayerData clone() => TextLayerData(
    text: text,
    x: x,
    y: y,
    fontSize: fontSize,
    argb: argb,
    bold: bold,
    italic: italic,
  );
}

class PhotoLayer {
  PhotoLayer({
    required this.id,
    required this.name,
    required this.image,
    this.kind = LayerKind.raster,
    this.text,
    double? opacity,
    this.blend = BlendMode.normal,
    this.visible = true,
    this.locked = false,
    this._mask,
    this.maskEnabled = true,
    this.maskLinked = true,
    this.maskDensity = 1.0,
    this.children,
    this.adjustment,
    this.passThrough = true,
    this.clippedToPrevious = false,
    LayerEffects? effects,
  }) : opacity = opacity ?? 1.0,
       effects = effects ?? LayerEffects();

  /// A new empty group (pass-through by default, like Photoshop).
  factory PhotoLayer.group({
    required int width,
    required int height,
    String name = 'Group',
    List<PhotoLayer>? children,
  }) => PhotoLayer(
    id: newLayerId(),
    name: name,
    image: img.Image(width: 1, height: 1, numChannels: 4),
    kind: LayerKind.group,
    children: children ?? [],
  );

  /// A new identity adjustment layer (changes nothing until edited).
  factory PhotoLayer.adjustmentLayer({String name = 'Adjustment'}) =>
      PhotoLayer(
        id: newLayerId(),
        name: name,
        image: img.Image(width: 1, height: 1, numChannels: 4),
        kind: LayerKind.adjustment,
        adjustment: AdjustmentSettings(),
      );

  String id;
  String name;

  /// Full-canvas pixels for raster/text layers. Groups and adjustment
  /// layers keep a 1×1 placeholder — they have no pixels of their own.
  img.Image image;
  LayerKind kind;
  TextLayerData? text;

  double opacity; // 0..1
  BlendMode blend;
  bool visible;
  bool locked;

  /// Layer mask: full-canvas grayscale (white = visible, black = hidden).
  /// Null = no mask. Works for every layer kind (adjustment masks limit
  /// where the correction applies, group masks hide the whole group).
  img.Image? get mask => _mask;
  img.Image? _mask;
  set mask(img.Image? v) {
    _mask = v;
    maskExtent = null;
  }

  bool maskEnabled = true;

  /// The mask is moved and transformed together with the pixels.
  bool maskLinked = true;

  /// The mask including its parts outside the canvas (like [extent]), so a
  /// layer moved past the edge and back keeps its cut-out. Past this buffer
  /// the mask is [maskOutside]. Null = nothing off-canvas.
  img.Image? maskExtent;
  int maskExtentX = 0;
  int maskExtentY = 0;
  int maskOutside = 255;

  /// Photoshop mask density 0..1: at 0 the mask has no effect.
  double maskDensity = 1.0;

  /// Group members (bottom -> top). Non-null only for [LayerKind.group].
  List<PhotoLayer>? children;

  /// Colour corrections of a [LayerKind.adjustment] layer. They apply to
  /// everything composited below the layer (or only to the clip base when
  /// the layer is a clipping mask).
  AdjustmentSettings? adjustment;

  /// Groups only: pass-through (children blend straight into the stack
  /// below, adjustment layers inside reach under the group) vs. isolated
  /// (rendered as one unit with [blend]).
  bool passThrough;

  /// Clipping mask: this layer is shown only where the first unclipped
  /// layer or group directly below it has pixels.
  bool clippedToPrevious = false;

  LayerEffects effects;

  /// Pixels of the layer outside the canvas (kept when the layer is moved
  /// past the edge or the canvas is cropped without deleting pixels).
  /// [extent] covers the document rect (extentX, extentY, w, h), which
  /// always contains the canvas; inside the canvas [image] is the
  /// authoritative copy (see [fullPixels]). Null = nothing off-canvas.
  img.Image? extent;
  int extentX = 0;
  int extentY = 0;

  /// Bumped by the controller whenever [image] is mutated, so caches
  /// (thumbnails, composite) know to refresh.
  int version = 0;

  bool get isGroup => kind == LayerKind.group;
  bool get isAdjustment => kind == LayerKind.adjustment;

  /// Has own pixels that painting tools can edit.
  bool get hasPixels => kind == LayerKind.raster || kind == LayerKind.text;

  /// Blend used when the layer is composited as a unit.
  BlendMode get effectiveBlend =>
      isGroup && passThrough ? BlendMode.normal : blend;

  PhotoLayer cloneDeep() {
    final copy = PhotoLayer(
      id: id,
      name: name,
      image: img.Image.from(image),
      kind: kind,
      text: text?.clone(),
      opacity: opacity,
      blend: blend,
      visible: visible,
      locked: locked,
      mask: mask == null ? null : img.Image.from(mask!),
      maskEnabled: maskEnabled,
      maskLinked: maskLinked,
      maskDensity: maskDensity,
      children: children?.map((l) => l.cloneDeep()).toList(),
      adjustment: adjustment?.clone(),
      passThrough: passThrough,
      clippedToPrevious: clippedToPrevious,
      effects: effects.clone(),
    );
    copy.version = version;
    if (extent != null) {
      copy
        ..extent = img.Image.from(extent!)
        ..extentX = extentX
        ..extentY = extentY;
    }
    if (maskExtent != null) {
      copy
        ..maskExtent = img.Image.from(maskExtent!)
        ..maskExtentX = maskExtentX
        ..maskExtentY = maskExtentY
        ..maskOutside = maskOutside;
    }
    return copy;
  }

  /// The whole mask, its off-canvas parts included. Without such parts the
  /// value past the edge is what most of the mask's border has.
  GrayPlane? fullMask() {
    final m = mask;
    if (m == null) return null;
    final w = m.width, h = m.height;
    Uint8List grey(img.Image im) {
      final b = rgbaBytes(im);
      final out = Uint8List(im.width * im.height);
      for (var i = 0, j = 0; i < out.length; i++, j += 4) {
        out[i] = (b[j] + b[j + 1] + b[j + 2]) ~/ 3;
      }
      return out;
    }

    final px = grey(m);
    final ext = maskExtent;
    if (ext != null) {
      final full = GrayPlane(
        grey(ext),
        maskExtentX,
        maskExtentY,
        ext.width,
        ext.height,
        maskOutside,
      );
      for (var y = 0; y < h; y++) {
        final at = (y - maskExtentY) * ext.width - maskExtentX;
        full.px.setRange(at, at + w, px, y * w);
      }
      return full;
    }
    var light = 0;
    for (var x = 0; x < w; x++) {
      light += (px[x] >> 7) + (px[(h - 1) * w + x] >> 7);
    }
    for (var y = 0; y < h; y++) {
      light += (px[y * w] >> 7) + (px[y * w + w - 1] >> 7);
    }
    return GrayPlane(px, 0, 0, w, h, light >= w + h ? 255 : 0);
  }

  /// Set the mask from [full]; what is outside the canvas is kept.
  void setFullMask(GrayPlane full, int docW, int docH) {
    img.Image image(GrayPlane g) {
      final b = Uint8List(g.px.length * 4);
      for (var i = 0, j = 0; i < g.px.length; i++, j += 4) {
        b[j] = b[j + 1] = b[j + 2] = g.px[i];
        b[j + 3] = 255;
      }
      return imageFromRgba(g.w, g.h, b);
    }

    mask = image(full.window(0, 0, docW, docH));
    maskOutside = full.outside;
    final canvas = Rect.fromLTWH(0, 0, docW.toDouble(), docH.toDouble());
    final all = (full.bounds ?? canvas).expandToInclude(canvas);
    if (all != canvas) {
      maskExtentX = all.left.toInt();
      maskExtentY = all.top.toInt();
      maskExtent = image(
        full.window(
          maskExtentX,
          maskExtentY,
          all.width.toInt(),
          all.height.toInt(),
        ),
      );
    }
    version++;
  }

  /// All pixels of the layer (canvas + off-canvas) and the document
  /// position of the returned buffer's top-left corner. The on-canvas
  /// part of [image] is copied into [extent] first.
  (img.Image, int, int) fullPixels() {
    final ext = extent;
    if (ext == null) return (image, 0, 0);
    final ox = -extentX, oy = -extentY;
    final src = image.getBytes(order: img.ChannelOrder.rgba);
    final dst = ext.getBytes(order: img.ChannelOrder.rgba);
    final w = image.width, ew = ext.width;
    for (var y = 0; y < image.height; y++) {
      final si = y * w * 4;
      final di = ((y + oy) * ew + ox) * 4;
      dst.setRange(di, di + w * 4, src, si);
    }
    final out = img.Image.fromBytes(
      width: ew,
      height: ext.height,
      bytes: dst.buffer,
      numChannels: 4,
      order: img.ChannelOrder.rgba,
    );
    extent = out;
    return (out, extentX, extentY);
  }

  /// Set the layer from a full buffer [full] whose top-left is at
  /// document (fx, fy): [image] becomes the canvas window, the rest is
  /// kept in [extent] (trimmed to the pixels that are not transparent).
  void setFullPixels(img.Image full, int fx, int fy, int docW, int docH) {
    image = cropWindow(full, fx, fy, 0, 0, docW, docH);
    // content bounds outside the canvas decide the extent
    var minX = 0, minY = 0, maxX = docW, maxY = docH;
    final bytes = full.getBytes(order: img.ChannelOrder.rgba);
    for (var y = 0; y < full.height; y++) {
      final dy = y + fy;
      for (var x = 0; x < full.width; x++) {
        if (bytes[(y * full.width + x) * 4 + 3] == 0) continue;
        final dx = x + fx;
        if (dx >= 0 && dy >= 0 && dx < docW && dy < docH) continue;
        if (dx < minX) minX = dx;
        if (dy < minY) minY = dy;
        if (dx + 1 > maxX) maxX = dx + 1;
        if (dy + 1 > maxY) maxY = dy + 1;
      }
    }
    if (minX == 0 && minY == 0 && maxX == docW && maxY == docH) {
      extent = null;
      extentX = extentY = 0;
    } else {
      extent = cropWindow(full, fx, fy, minX, minY, maxX - minX, maxY - minY);
      extentX = minX;
      extentY = minY;
    }
    version++;
  }

  bool get hasOffCanvasPixels => extent != null;

  /// Deep copy with fresh ids for this layer and all descendants
  /// (duplicate layer / group).
  PhotoLayer duplicate() {
    final copy = cloneDeep();
    void renew(PhotoLayer l) {
      l.id = newLayerId();
      l.children?.forEach(renew);
    }

    renew(copy);
    return copy;
  }

  /// This layer and every descendant, depth-first.
  Iterable<PhotoLayer> get selfAndDescendants sync* {
    yield this;
    for (final c in children ?? const <PhotoLayer>[]) {
      yield* c.selfAndDescendants;
    }
  }
}

int _layerSeq = 0;
String newLayerId() =>
    'layer-${++_layerSeq}-${DateTime.now().microsecondsSinceEpoch}';

/// A document: fixed-size canvas with a stack of full-canvas layers
/// (index 0 = bottom). Full-size buffers keep cut/copy/paste and
/// selection maths simple and predictable.
/// The part of [src] (top-left at document fx, fy) inside the document
/// rect (x, y, w, h); areas outside [src] are transparent.
img.Image cropWindow(
  img.Image src,
  int fx,
  int fy,
  int x,
  int y,
  int w,
  int h,
) {
  final out = img.Image(width: w, height: h, numChannels: 4);
  final sb = src.getBytes(order: img.ChannelOrder.rgba);
  final ob = out.getBytes(order: img.ChannelOrder.rgba);
  final x0 = math.max(x, fx), x1 = math.min(x + w, fx + src.width);
  if (x1 > x0) {
    for (
      var yy = math.max(y, fy);
      yy < math.min(y + h, fy + src.height);
      yy++
    ) {
      final si = ((yy - fy) * src.width + (x0 - fx)) * 4;
      final di = ((yy - y) * w + (x0 - x)) * 4;
      ob.setRange(di, di + (x1 - x0) * 4, sb, si);
    }
  }
  return img.Image.fromBytes(
    width: w,
    height: h,
    bytes: ob.buffer,
    numChannels: 4,
    order: img.ChannelOrder.rgba,
  );
}

/// Crop / extend the canvas to [r] (document coords, may reach past the
/// canvas). With [deletePixels] everything outside [r] is dropped;
/// otherwise the layers keep their off-canvas pixels. Masks are cut /
/// extended with white (visible). Returns the new document.
PhotoDocument cropDocument(
  PhotoDocument doc,
  Rect r, {
  required bool deletePixels,
}) {
  final x = r.left.round(), y = r.top.round();
  final w = math.max(1, r.width.round()), h = math.max(1, r.height.round());
  final next = doc.cloneDeep();
  for (final l in next.allLayers) {
    if (l.hasPixels) {
      final (full, fx, fy) = l.fullPixels();
      if (deletePixels) {
        l
          ..image = cropWindow(full, fx, fy, x, y, w, h)
          ..extent = null
          ..extentX = 0
          ..extentY = 0
          ..version += 1;
      } else {
        l.setFullPixels(full, fx - x, fy - y, w, h);
      }
      if (l.text != null) {
        l.text!.x -= x;
        l.text!.y -= y;
      }
    } else {
      // groups / adjustments keep their 1×1 placeholder
      l.version++;
    }
    final m = l.fullMask();
    if (m != null) {
      // everything known about the mask, in the new coordinates
      final ux = math.min(0, m.x - x), uy = math.min(0, m.y - y);
      final uw = math.max(w, m.x - x + m.w) - ux;
      final uh = math.max(h, m.y - y + m.h) - uy;
      final all = GrayPlane.filled(ux, uy, uw, uh, m.outside);
      for (var yy = 0; yy < uh; yy++) {
        for (var xx = 0; xx < uw; xx++) {
          final mx = xx + ux + x - m.x, my = yy + uy + y - m.y;
          if (mx >= 0 && my >= 0 && mx < m.w && my < m.h) {
            all.px[yy * uw + xx] = m.px[my * m.w + mx];
          } else if (xx + ux >= 0 &&
              yy + uy >= 0 &&
              xx + ux < w &&
              yy + uy < h) {
            all.px[yy * uw + xx] = 255; // new canvas area
          }
        }
      }
      l.setFullMask(all, w, h);
      if (deletePixels) l.maskExtent = null;
    }
  }
  return PhotoDocument(
    width: w,
    height: h,
    title: doc.title,
    layers: next.layers,
  );
}

class PhotoDocument {
  PhotoDocument({
    required this.width,
    required this.height,
    required this.layers,
    this.title = 'Untitled',
  });

  final int width;
  final int height;
  final List<PhotoLayer> layers; // bottom -> top
  String title;

  PhotoLayer? layerById(String id) {
    for (final top in layers) {
      for (final l in top.selfAndDescendants) {
        if (l.id == id) return l;
      }
    }
    return null;
  }

  /// ([container], [index]) of the layer with [id] at any nesting depth,
  /// so the controller can mutate the right list.
  (List<PhotoLayer>, int)? positionOf(String id) {
    (List<PhotoLayer>, int)? search(List<PhotoLayer> list) {
      for (var i = 0; i < list.length; i++) {
        final l = list[i];
        if (l.id == id) return (list, i);
        final ch = l.children;
        if (ch != null) {
          final hit = search(ch);
          if (hit != null) return hit;
        }
      }
      return null;
    }

    return search(layers);
  }

  /// The group that directly contains [id], or null at the root.
  PhotoLayer? parentOf(String id) {
    for (final top in layers) {
      for (final l in top.selfAndDescendants) {
        if (l.children?.any((c) => c.id == id) ?? false) return l;
      }
    }
    return null;
  }

  /// Every layer in the tree (depth-first, bottom → top per container).
  Iterable<PhotoLayer> get allLayers sync* {
    for (final l in layers) {
      yield* l.selfAndDescendants;
    }
  }

  int indexOfId(String id) => layers.indexWhere((l) => l.id == id);

  PhotoDocument cloneDeep() => PhotoDocument(
    width: width,
    height: height,
    title: title,
    layers: layers.map((l) => l.cloneDeep()).toList(),
  );

  /// Blank document with a single transparent layer.
  factory PhotoDocument.blank(int w, int h, {String title = 'Untitled'}) {
    final img1 = img.Image(width: w, height: h, numChannels: 4);
    return PhotoDocument(
      width: w,
      height: h,
      title: title,
      layers: [PhotoLayer(id: newLayerId(), name: 'Layer 1', image: img1)],
    );
  }

  /// Starter document used on first launch: a diagonal gradient with a
  /// few-painted shapes, so selection/AI tools have something to grab.
  factory PhotoDocument.demo() {
    const w = 1024, h = 768;
    final base = img.Image(width: w, height: h, numChannels: 4);
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        final t = (x + y) / (w + h);
        setPx(
          base,
          x,
          y,
          rgba(
            (28 + 70 * t).round(),
            (78 + 90 * t).round(),
            (140 - 40 * t).round(),
          ),
        );
      }
    }
    void disc(double cx, double cy, double r, Rgba c) {
      final x0 = (cx - r).floor(), x1 = (cx + r).ceil();
      final y0 = (cy - r).floor(), y1 = (cy + r).ceil();
      for (var y = y0; y < y1; y++) {
        for (var x = x0; x < x1; x++) {
          if (x < 0 || y < 0 || x >= w || y >= h) continue;
          final dx = x - cx, dy = y - cy;
          if (dx * dx + dy * dy <= r * r) setPx(base, x, y, c);
        }
      }
    }

    disc(330, 380, 150, rgba(245, 180, 60)); // sun-like disc (try AI select)
    disc(700, 280, 105, rgba(240, 110, 130));
    disc(760, 520, 70, rgba(120, 220, 180));
    // Ground strip.
    for (var y = h - 90; y < h; y++) {
      for (var x = 0; x < w; x++) {
        setPx(base, x, y, rgba(24, 60, 46));
      }
    }
    disc(330, 380, 150, rgba(245, 180, 60)); // re-disc after ground
    return PhotoDocument(
      width: w,
      height: h,
      title: 'Demo',
      layers: [PhotoLayer(id: newLayerId(), name: 'Background', image: base)],
    );
  }
}

img.Image scaleAlpha(img.Image image, double scale) {
  final out = img.Image.from(image);
  for (var y = 0; y < out.height; y++) {
    for (var x = 0; x < out.width; x++) {
      final p = pixelAt(out, x, y);
      if (p.a == 0) continue;
      setPx(out, x, y, (
        r: p.r,
        g: p.g,
        b: p.b,
        a: (p.a * scale).round().clamp(0, 255),
      ));
    }
  }
  return out;
}

// ---------------------------------------------------------------------------
// Layer / selection operations

/// Copy the selected pixels of [src] into a brand-new layer inserted
/// directly above it. With [cut], the source pixels are also removed
/// (alpha reduced by the mask). The new layer is full-canvas sized with
/// transparency outside the selection.
PhotoLayer extractSelectionToNewLayer(
  PhotoDocument doc,
  PhotoLayer src,
  SelectionMask mask, {
  bool cut = false,
}) {
  final copy = img.Image(width: doc.width, height: doc.height, numChannels: 4);
  for (var y = 0; y < doc.height; y++) {
    for (var x = 0; x < doc.width; x++) {
      final m = mask.alphaAt(x, y);
      if (m == 0) continue;
      final p = pixelAt(src.image, x, y);
      if (p.a == 0) continue;
      final a = (p.a * m / 255).round();
      setPx(copy, x, y, (r: p.r, g: p.g, b: p.b, a: a));
      if (cut) {
        final remain = (p.a * (255 - m) / 255).round();
        setPx(src.image, x, y, (r: p.r, g: p.g, b: p.b, a: remain));
      }
    }
  }
  src.version++;
  final layer = PhotoLayer(
    id: newLayerId(),
    name: cut ? '${src.name} cut' : '${src.name} copy',
    image: copy,
  );
  final pos = doc.positionOf(src.id);
  if (pos == null) {
    doc.layers.add(layer);
  } else {
    pos.$1.insert(pos.$2 + 1, layer);
  }
  return layer;
}

/// Delete selected pixels: alpha is reduced by the mask (feather-aware).
void deleteSelectionPixels(PhotoLayer layer, SelectionMask mask) {
  for (var y = 0; y < layer.image.height; y++) {
    for (var x = 0; x < layer.image.width; x++) {
      final m = mask.alphaAt(x, y);
      if (m == 0) continue;
      final p = pixelAt(layer.image, x, y);
      final a = (p.a * (255 - m) / 255).round();
      setPx(layer.image, x, y, (r: p.r, g: p.g, b: p.b, a: a.clamp(0, 255)));
    }
  }
  layer.version++;
}

/// Fill the whole selection with [color] at [opacity] using [blend].
void fillSelection(
  PhotoLayer layer,
  SelectionMask mask,
  Rgba color, {
  double opacity = 1,
  BlendMode blend = BlendMode.normal,
}) {
  final topA = (color.a * opacity).round();
  if (topA <= 0) return;
  final top = (r: color.r, g: color.g, b: color.b, a: topA);
  for (var y = 0; y < layer.image.height; y++) {
    for (var x = 0; x < layer.image.width; x++) {
      final m = mask.alphaAt(x, y);
      if (m == 0) continue;
      final t = (r: top.r, g: top.g, b: top.b, a: (top.a * m / 255).round());
      final cur = pixelAt(layer.image, x, y);
      setPx(layer.image, x, y, compositePixel(cur, t, blend, 1));
    }
  }
  layer.version++;
}

/// Fill the entire layer (no selection) — used by "fill layer" actions.
void fillLayer(PhotoLayer layer, Rgba color, {double opacity = 1}) {
  final top = (
    r: color.r,
    g: color.g,
    b: color.b,
    a: (color.a * opacity).round(),
  );
  for (var y = 0; y < layer.image.height; y++) {
    for (var x = 0; x < layer.image.width; x++) {
      final cur = pixelAt(layer.image, x, y);
      setPx(layer.image, x, y, compositePixel(cur, top, BlendMode.normal, 1));
    }
  }
  layer.version++;
}

/// Whether the layer at [index] in [container] can be merged into the
/// layer below it: the lower one must have editable pixels.
bool canMergeDownIn(List<PhotoLayer> container, int index) =>
    index > 0 && index < container.length && container[index - 1].hasPixels;

/// Merge the layer at [index] in [container] down into the layer below
/// (Photoshop "Merge Down"):
/// * raster/text upper: its pixels (mask + effects baked) blend onto the
///   lower layer with the upper blend mode and opacity — "atop" when the
///   upper layer is clipped, so it stays inside the lower layer's alpha;
/// * adjustment upper: the correction is baked into the lower pixels;
/// * group upper: the group is flattened first.
/// The lower layer keeps its own blend/opacity/effects. Returns false when
/// the lower item has no pixels (group/adjustment) or there is none.
bool mergeLayerDownIn(List<PhotoLayer> container, int index) {
  if (!canMergeDownIn(container, index)) return false;
  final upper = container[index];
  final lower = container[index - 1];
  final w = lower.image.width, h = lower.image.height;
  final dst = Uint8List.fromList(rgbaBytes(lower.image));
  if (upper.visible) {
    if (upper.isAdjustment) {
      applyAdjustmentLayer(dst, upper, w, h);
    } else {
      final src = renderIsolated(upper, w, h);
      if (src != null) {
        if (upper.clippedToPrevious) {
          blendAtop(dst, src, upper.effectiveBlend, upper.opacity);
        } else {
          blendInto(dst, src, upper.effectiveBlend, upper.opacity);
        }
      }
    }
  }
  lower.image = imageFromRgba(w, h, dst);
  if (lower.kind == LayerKind.text) {
    // Baked pixels no longer match the editable text.
    lower.kind = LayerKind.raster;
    lower.text = null;
  }
  lower.version++;
  container.removeAt(index);
  return true;
}

/// Merge [layerId] down into the layer below it (any container).
bool mergeLayerDown(PhotoDocument doc, String layerId) {
  final pos = doc.positionOf(layerId);
  if (pos == null) return false;
  return mergeLayerDownIn(pos.$1, pos.$2);
}

/// Flatten a group into a single raster layer (same id/name/opacity/
/// blend/clip). Pass-through adjustments inside only affect the group's
/// own content after flattening, as in Photoshop.
PhotoLayer rasterizeGroup(PhotoLayer group, int width, int height) {
  final buf = renderIsolated(group, width, height)!;
  return PhotoLayer(
    id: group.id,
    name: group.name,
    image: imageFromRgba(width, height, buf),
    opacity: group.opacity,
    blend: group.effectiveBlend,
    visible: group.visible,
    clippedToPrevious: group.clippedToPrevious,
  );
}

/// Resize an image so its longest side is at most [maxSide] (for open).
img.Image capSize(img.Image src, int maxSide) {
  final longest = math.max(src.width, src.height);
  if (longest <= maxSide) return src;
  final scale = maxSide / longest;
  return img.copyResize(
    src,
    width: (src.width * scale).round().clamp(1, maxSide),
    height: (src.height * scale).round().clamp(1, maxSide),
    interpolation: img.Interpolation.average,
  );
}

/// Bounds of the pixels of [image] that are not fully transparent, or
/// null when it is empty.
Rect? alphaBounds(img.Image image) {
  final b = image.getBytes(order: img.ChannelOrder.rgba);
  final w = image.width, h = image.height;
  var minX = w, minY = h, maxX = -1, maxY = -1;
  for (var y = 0; y < h; y++) {
    final row = y * w * 4;
    for (var x = 0; x < w; x++) {
      if (b[row + x * 4 + 3] == 0) continue;
      if (x < minX) minX = x;
      if (x > maxX) maxX = x;
      if (y < minY) minY = y;
      if (y > maxY) maxY = y;
    }
  }
  if (maxX < 0) return null;
  return Rect.fromLTRB(
    minX.toDouble(),
    minY.toDouble(),
    maxX + 1.0,
    maxY + 1.0,
  );
}
