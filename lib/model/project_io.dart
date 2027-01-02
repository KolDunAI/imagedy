import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';
import 'dart:ui' show Offset;

import 'package:image/image.dart' as img;

import '../engine/adjustments.dart';
import '../engine/blend.dart';
import '../engine/color_grade.dart';
import '../engine/effects.dart';
import 'document.dart';

/// Project storage: one folder per project in the app's library folder.
///
///   project.json   document, layer tree, every layer setting
///   thumb.png      preview for the project list (longest side 512)
///   px/N.png       layer pixels, masks and off-canvas pixels
///
/// PNG keeps everything lossless (alpha included); the folder layout lets
/// the project list read only project.json + thumb.png.
const projectFormatVersion = 1;

Map<String, dynamic> _effectsToJson(LayerEffects e) => {
  'stroke': {
    'on': e.stroke.enabled,
    'size': e.stroke.size,
    'color': e.stroke.color,
    'opacity': e.stroke.opacity,
    'pos': e.stroke.position.name,
  },
  'shadow': {
    'on': e.shadow.enabled,
    'color': e.shadow.color,
    'opacity': e.shadow.opacity,
    'blur': e.shadow.blur,
    'dx': e.shadow.offsetX,
    'dy': e.shadow.offsetY,
  },
  'outerGlow': {
    'on': e.outerGlow.enabled,
    'color': e.outerGlow.color,
    'opacity': e.outerGlow.opacity,
    'size': e.outerGlow.size,
  },
  'innerGlow': {
    'on': e.innerGlow.enabled,
    'color': e.innerGlow.color,
    'opacity': e.innerGlow.opacity,
    'size': e.innerGlow.size,
    'choke': e.innerGlow.choke,
  },
  'bevel': {
    'on': e.bevel.enabled,
    'size': e.bevel.size,
    'depth': e.bevel.depth,
    'angle': e.bevel.angle,
    'down': e.bevel.down,
    'hiColor': e.bevel.highlightColor,
    'hiOpacity': e.bevel.highlightOpacity,
    'shColor': e.bevel.shadowColor,
    'shOpacity': e.bevel.shadowOpacity,
  },
  'colorOverlay': {
    'on': e.colorOverlay.enabled,
    'color': e.colorOverlay.color,
    'opacity': e.colorOverlay.opacity,
  },
};

double _d(Object? v, double def) => v is num ? v.toDouble() : def;
int _i(Object? v, int def) => v is num ? v.toInt() : def;
bool _b(Object? v, bool def) => v is bool ? v : def;

LayerEffects _effectsFromJson(Map<String, dynamic>? j) {
  final e = LayerEffects();
  if (j == null) return e;
  final s = j['stroke'] as Map<String, dynamic>? ?? const {};
  e.stroke
    ..enabled = _b(s['on'], false)
    ..size = _d(s['size'], e.stroke.size)
    ..color = _i(s['color'], e.stroke.color)
    ..opacity = _d(s['opacity'], e.stroke.opacity)
    ..position = StrokePosition.values.firstWhere(
      (p) => p.name == s['pos'],
      orElse: () => e.stroke.position,
    );
  final sh = j['shadow'] as Map<String, dynamic>? ?? const {};
  e.shadow
    ..enabled = _b(sh['on'], false)
    ..color = _i(sh['color'], e.shadow.color)
    ..opacity = _d(sh['opacity'], e.shadow.opacity)
    ..blur = _d(sh['blur'], e.shadow.blur)
    ..offsetX = _d(sh['dx'], e.shadow.offsetX)
    ..offsetY = _d(sh['dy'], e.shadow.offsetY);
  final og = j['outerGlow'] as Map<String, dynamic>? ?? const {};
  e.outerGlow
    ..enabled = _b(og['on'], false)
    ..color = _i(og['color'], e.outerGlow.color)
    ..opacity = _d(og['opacity'], e.outerGlow.opacity)
    ..size = _d(og['size'], e.outerGlow.size);
  final ig = j['innerGlow'] as Map<String, dynamic>? ?? const {};
  e.innerGlow
    ..enabled = _b(ig['on'], false)
    ..color = _i(ig['color'], e.innerGlow.color)
    ..opacity = _d(ig['opacity'], e.innerGlow.opacity)
    ..size = _d(ig['size'], e.innerGlow.size)
    ..choke = _d(ig['choke'], e.innerGlow.choke);
  final bv = j['bevel'] as Map<String, dynamic>? ?? const {};
  e.bevel
    ..enabled = _b(bv['on'], false)
    ..size = _d(bv['size'], e.bevel.size)
    ..depth = _d(bv['depth'], e.bevel.depth)
    ..angle = _d(bv['angle'], e.bevel.angle)
    ..down = _b(bv['down'], e.bevel.down)
    ..highlightColor = _i(bv['hiColor'], e.bevel.highlightColor)
    ..highlightOpacity = _d(bv['hiOpacity'], e.bevel.highlightOpacity)
    ..shadowColor = _i(bv['shColor'], e.bevel.shadowColor)
    ..shadowOpacity = _d(bv['shOpacity'], e.bevel.shadowOpacity);
  final co = j['colorOverlay'] as Map<String, dynamic>? ?? const {};
  e.colorOverlay
    ..enabled = _b(co['on'], false)
    ..color = _i(co['color'], e.colorOverlay.color)
    ..opacity = _d(co['opacity'], e.colorOverlay.opacity);
  return e;
}

Map<String, dynamic> _adjToJson(AdjustmentSettings a) => {
  'tone': {
    'temperature': a.tone.temperature,
    'tint': a.tone.tint,
    'exposure': a.tone.exposure,
    'brightness': a.tone.brightness,
    'contrast': a.tone.contrast,
    'highlights': a.tone.highlights,
    'shadows': a.tone.shadows,
    'saturation': a.tone.saturation,
    'hue': a.tone.hue,
  },
  'levels': {
    'inBlack': a.levels.inBlack,
    'inWhite': a.levels.inWhite,
    'gamma': a.levels.gamma,
  },
  'curves': [
    for (final p in a.curves.points) [p.dx, p.dy],
  ],
  'colors': {
    for (final b in ColorBand.values)
      if (!a.colors[b].isIdentity)
        b.name: {
          'hue': a.colors[b].hue,
          'saturation': a.colors[b].saturation,
          'brightness': a.colors[b].brightness,
          'contrast': a.colors[b].contrast,
        },
  },
  'grading': {
    for (final r in ToneRange.values)
      r.name: {
        'hue': a.grading[r].hue,
        'saturation': a.grading[r].saturation,
        'brightness': a.grading[r].brightness,
      },
  },
};

AdjustmentSettings _adjFromJson(Map<String, dynamic>? j) {
  final a = AdjustmentSettings();
  if (j == null) return a;
  final t = j['tone'] as Map<String, dynamic>? ?? const {};
  a.tone
    ..temperature = _d(t['temperature'], 0)
    ..tint = _d(t['tint'], 0)
    ..exposure = _d(t['exposure'], 0)
    ..brightness = _d(t['brightness'], 0)
    ..contrast = _d(t['contrast'], 0)
    ..highlights = _d(t['highlights'], 0)
    ..shadows = _d(t['shadows'], 0)
    ..saturation = _d(t['saturation'], 1)
    ..hue = _d(t['hue'], 0);
  final l = j['levels'] as Map<String, dynamic>? ?? const {};
  a.levels
    ..inBlack = _i(l['inBlack'], 0)
    ..inWhite = _i(l['inWhite'], 255)
    ..gamma = _d(l['gamma'], 1);
  final colors = j['colors'] as Map<String, dynamic>? ?? const {};
  for (final b in ColorBand.values) {
    final v = colors[b.name] as Map<String, dynamic>? ?? const {};
    a.colors[b]
      ..hue = _d(v['hue'], 0)
      ..saturation = _d(v['saturation'], 1)
      ..brightness = _d(v['brightness'], 0)
      ..contrast = _d(v['contrast'], 0);
  }
  final grading = j['grading'] as Map<String, dynamic>? ?? const {};
  for (final r in ToneRange.values) {
    final v = grading[r.name] as Map<String, dynamic>? ?? const {};
    a.grading[r]
      ..hue = _d(v['hue'], 0)
      ..saturation = _d(v['saturation'], 0)
      ..brightness = _d(v['brightness'], 0);
  }
  final c = j['curves'];
  if (c is List && c.length >= 2) {
    a.curves = CurvesAdjustment([
      for (final p in c)
        if (p is List && p.length == 2) Offset(_d(p[0], 0), _d(p[1], 0)),
    ]);
  }
  return a;
}

/// Plain data of a project ready to write: JSON + PNG files. Built on the
/// UI isolate (cheap), encoded in a background isolate.
class _Pending {
  _Pending(this.json, this.images);
  final String json;

  /// file name → (width, height, channels, raw bytes)
  final Map<String, (int, int, int, Uint8List)> images;
}

_Pending _collect(PhotoDocument doc, img.Image thumb) {
  final images = <String, (int, int, int, Uint8List)>{};
  var n = 0;
  String put(img.Image im) {
    final name = 'px/${n++}.png';
    images[name] = (
      im.width,
      im.height,
      im.numChannels,
      Uint8List.fromList(im.getBytes()),
    );
    return name;
  }

  Map<String, dynamic> layer(PhotoLayer l) => {
    'id': l.id,
    'name': l.name,
    'kind': l.kind.name,
    if (l.hasPixels) 'image': put(l.image),
    if (l.extent != null) ...{
      'extent': put(l.extent!),
      'extentX': l.extentX,
      'extentY': l.extentY,
    },
    if (l.text != null)
      'text': {
        'text': l.text!.text,
        'x': l.text!.x,
        'y': l.text!.y,
        'fontSize': l.text!.fontSize,
        'argb': l.text!.argb,
        'bold': l.text!.bold,
        'italic': l.text!.italic,
      },
    'opacity': l.opacity,
    'blend': l.blend.name,
    'visible': l.visible,
    'locked': l.locked,
    if (l.mask != null) 'mask': put(l.mask!),
    'maskEnabled': l.maskEnabled,
    if (!l.maskLinked) 'maskLinked': false,
    if (l.maskExtent != null) ...{
      'maskExtent': put(l.maskExtent!),
      'maskExtentX': l.maskExtentX,
      'maskExtentY': l.maskExtentY,
      'maskOutside': l.maskOutside,
    },
    'maskDensity': l.maskDensity,
    if (l.children != null) 'children': [for (final c in l.children!) layer(c)],
    if (l.adjustment != null) 'adjustment': _adjToJson(l.adjustment!),
    'passThrough': l.passThrough,
    'clipped': l.clippedToPrevious,
    if (!l.effects.isEmpty) 'effects': _effectsToJson(l.effects),
  };

  final json = jsonEncode({
    'format': projectFormatVersion,
    'title': doc.title,
    'width': doc.width,
    'height': doc.height,
    'modified': DateTime.now().toIso8601String(),
    'layers': [for (final l in doc.layers) layer(l)],
  });
  images['thumb.png'] = (
    thumb.width,
    thumb.height,
    thumb.numChannels,
    Uint8List.fromList(thumb.getBytes()),
  );
  return _Pending(json, images);
}

/// Save [doc] into the project folder [dir] (written to a temporary
/// folder first, then swapped in, so a crash never leaves half a project).
Future<void> saveProject(String dir, PhotoDocument doc) async {
  final flat = compositeDocument(doc);
  final s = 512 / (flat.width > flat.height ? flat.width : flat.height);
  final thumb = s >= 1
      ? flat
      : img.copyResize(
          flat,
          width: (flat.width * s).round().clamp(1, 512),
          height: (flat.height * s).round().clamp(1, 512),
          interpolation: img.Interpolation.average,
        );
  final p = _collect(doc, thumb);
  await Isolate.run(() {
    final tmp = Directory('$dir.saving');
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
    Directory('${tmp.path}/px').createSync(recursive: true);
    for (final e in p.images.entries) {
      final (w, h, ch, bytes) = e.value;
      final im = img.Image.fromBytes(
        width: w,
        height: h,
        bytes: bytes.buffer,
        numChannels: ch,
      );
      File('${tmp.path}/${e.key}').writeAsBytesSync(img.encodePng(im));
    }
    File('${tmp.path}/project.json').writeAsStringSync(p.json);
    swapInProject(tmp.path, dir);
  });
}

/// Puts the finished project folder [from] in the place of [dir].
void swapInProject(String from, String dir) {
  final old = Directory(dir);
  final trash = Directory('$dir.old');
  if (trash.existsSync()) trash.deleteSync(recursive: true);
  if (old.existsSync()) old.renameSync(trash.path);
  Directory(from).renameSync(dir);
  if (trash.existsSync()) trash.deleteSync(recursive: true);
}

/// Load the project in folder [dir].
Future<PhotoDocument> loadProject(String dir) async {
  final json = await File('$dir/project.json').readAsString();
  final j = jsonDecode(json) as Map<String, dynamic>;
  final w = _i(j['width'], 1), h = _i(j['height'], 1);
  // decode all PNGs in the background
  final names = <String>{};
  void scan(Map<String, dynamic> l) {
    for (final k in ['image', 'extent', 'mask', 'maskExtent']) {
      final v = l[k];
      if (v is String) names.add(v);
    }
    for (final c in (l['children'] as List? ?? const [])) {
      scan(c as Map<String, dynamic>);
    }
  }

  for (final l in (j['layers'] as List? ?? const [])) {
    scan(l as Map<String, dynamic>);
  }
  final decoded = await Isolate.run(() {
    final out = <String, (int, int, int, Uint8List)>{};
    for (final n in names) {
      final f = File('$dir/$n');
      if (!f.existsSync()) continue;
      final im = img.decodePng(f.readAsBytesSync());
      if (im == null) continue;
      final c = im.convert(format: img.Format.uint8, numChannels: 4);
      out[n] = (c.width, c.height, 4, Uint8List.fromList(c.getBytes()));
    }
    return out;
  });
  img.Image? image(Object? name) {
    final d = decoded[name];
    if (d == null) return null;
    final (iw, ih, ch, bytes) = d;
    return img.Image.fromBytes(
      width: iw,
      height: ih,
      bytes: bytes.buffer,
      numChannels: ch,
    );
  }

  PhotoLayer layer(Map<String, dynamic> l) {
    final kind = LayerKind.values.firstWhere(
      (k) => k.name == l['kind'],
      orElse: () => LayerKind.raster,
    );
    final t = l['text'] as Map<String, dynamic>?;
    final out = PhotoLayer(
      id: l['id'] as String? ?? newLayerId(),
      name: l['name'] as String? ?? 'Layer',
      image:
          image(l['image']) ?? img.Image(width: 1, height: 1, numChannels: 4),
      kind: kind,
      text: t == null
          ? null
          : TextLayerData(
              text: t['text'] as String? ?? '',
              x: _d(t['x'], 0),
              y: _d(t['y'], 0),
              fontSize: _d(t['fontSize'], 64),
              argb: _i(t['argb'], 0xFF000000),
              bold: _b(t['bold'], false),
              italic: _b(t['italic'], false),
            ),
      opacity: _d(l['opacity'], 1),
      blend: BlendMode.values.firstWhere(
        (b) => b.name == l['blend'],
        orElse: () => BlendMode.normal,
      ),
      visible: _b(l['visible'], true),
      locked: _b(l['locked'], false),
      mask: image(l['mask']),
      maskEnabled: _b(l['maskEnabled'], true),
      maskLinked: _b(l['maskLinked'], true),
      maskDensity: _d(l['maskDensity'], 1),
      children: l['children'] == null
          ? (kind == LayerKind.group ? [] : null)
          : [
              for (final c in l['children'] as List)
                layer(c as Map<String, dynamic>),
            ],
      adjustment: kind == LayerKind.adjustment
          ? _adjFromJson(l['adjustment'] as Map<String, dynamic>?)
          : null,
      passThrough: _b(l['passThrough'], true),
      clippedToPrevious: _b(l['clipped'], false),
      effects: _effectsFromJson(l['effects'] as Map<String, dynamic>?),
    );
    final ext = image(l['extent']);
    if (ext != null) {
      out
        ..extent = ext
        ..extentX = _i(l['extentX'], 0)
        ..extentY = _i(l['extentY'], 0);
    }
    final maskExt = image(l['maskExtent']);
    if (maskExt != null && out.mask != null) {
      out
        ..maskExtent = maskExt
        ..maskExtentX = _i(l['maskExtentX'], 0)
        ..maskExtentY = _i(l['maskExtentY'], 0)
        ..maskOutside = _i(l['maskOutside'], 255);
    }
    if (out.hasPixels && (out.image.width != w || out.image.height != h)) {
      out.image = img.Image(width: w, height: h, numChannels: 4);
    }
    return out;
  }

  final layers = [
    for (final l in (j['layers'] as List? ?? const []))
      layer(l as Map<String, dynamic>),
  ];
  if (layers.isEmpty) {
    layers.add(
      PhotoLayer(
        id: newLayerId(),
        name: 'Layer 1',
        image: img.Image(width: w, height: h, numChannels: 4),
      ),
    );
  }
  return PhotoDocument(
    width: w,
    height: h,
    title: j['title'] as String? ?? 'Untitled',
    layers: layers,
  );
}

/// What the project list shows, read without loading the layers.
class ProjectInfo {
  ProjectInfo(this.dir, this.title, this.width, this.height, this.modified);
  final String dir;
  final String title;
  final int width;
  final int height;
  final DateTime modified;

  String get thumbPath => '$dir/thumb.png';
}

Future<ProjectInfo?> peekProject(String dir) async {
  try {
    final j = jsonDecode(
      await File('$dir/project.json').readAsString(),
    ) as Map<String, dynamic>;
    return ProjectInfo(
      dir,
      j['title'] as String? ?? 'Untitled',
      _i(j['width'], 0),
      _i(j['height'], 0),
      DateTime.tryParse(j['modified'] as String? ?? '') ??
          File('$dir/project.json').lastModifiedSync(),
    );
  } catch (_) {
    return null;
  }
}
