import 'dart:io' show Platform;
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;

import '../model/document.dart';
import 'compositor.dart';

/// Composites [layers] like [compositeStack] on a transparent canvas, on
/// several processor cores and without holding up the caller. The layers are
/// read before this returns, so they may change afterwards.
Future<Uint8List> compositeParallel(
  List<PhotoLayer> layers,
  int width,
  int height, {
  int? cores,
}) {
  // small pictures take less time than handing them over
  if (width * height < 200000) {
    final out = Uint8List(width * height * 4);
    compositeStack(out, layers, width, height);
    return Future.value(out);
  }
  // a shadow or glow reaches beyond the edge of a strip
  final spreads = layers.any(
    (l) => l.selfAndDescendants.any((l) => !l.effects.isEmpty),
  );
  final whole = layers.every(
    (l) => l.selfAndDescendants.every(
      (l) =>
          (!l.hasPixels || l.image.height == height) &&
          (l.mask == null || l.mask!.height == height),
    ),
  );
  final n = spreads || !whole
      ? 1
      : (cores ?? math.min(6, Platform.numberOfProcessors - 1)).clamp(
          1,
          height,
        );
  final strips = [
    for (var i = 0; i < n; i++)
      _run(_Strip(layers, width, height * i ~/ n, height * (i + 1) ~/ n)),
  ];
  return Future.wait(strips).then((parts) {
    if (parts.length == 1) return parts.single;
    final out = Uint8List(width * height * 4);
    var at = 0;
    for (final p in parts) {
      out.setAll(at, p);
      at += p.length;
    }
    return out;
  });
}

// on its own, so that the closure holds nothing but the strip
Future<Uint8List> _run(_Strip strip) => Isolate.run(strip.composite);

/// Rows [top]..[bottom] of a stack of layers, ready to be sent: the pixels
/// are moved instead of being copied twice.
class _Strip {
  _Strip(List<PhotoLayer> source, this.width, int top, int bottom)
    : height = bottom - top {
    TransferableTypedData rows(img.Image im) {
      final row = im.width * 4;
      final bytes = rgbaBytes(im);
      return TransferableTypedData.fromList([
        Uint8List.sublistView(
          bytes,
          math.min(bytes.length, top * row),
          math.min(bytes.length, bottom * row),
        ),
      ]);
    }

    PhotoLayer pack(PhotoLayer l) {
      // in the order of selfAndDescendants
      _images.add(
        l.hasPixels && l.visible ? (l.image.width, rows(l.image)) : null,
      );
      final mask = l.maskEnabled && l.visible ? l.mask : null;
      _masks.add(mask == null ? null : (mask.width, rows(mask)));
      return PhotoLayer(
        id: l.id,
        name: '',
        image: _empty,
        kind: l.kind,
        opacity: l.opacity,
        blend: l.blend,
        visible: l.visible,
        maskDensity: l.maskDensity,
        children: l.children?.map(pack).toList(),
        adjustment: l.adjustment?.clone(),
        passThrough: l.passThrough,
        clippedToPrevious: l.clippedToPrevious,
        effects: l.effects.clone(),
      );
    }

    layers = source.map(pack).toList();
  }

  static final _empty = img.Image(width: 1, height: 1, numChannels: 4);

  final int width;
  final int height;
  late final List<PhotoLayer> layers;
  final List<(int, TransferableTypedData)?> _images = [];
  final List<(int, TransferableTypedData)?> _masks = [];

  Uint8List composite() {
    img.Image? open((int, TransferableTypedData)? rows) {
      if (rows == null) return null;
      final bytes = rows.$2.materialize().asUint8List();
      return imageFromRgba(rows.$1, bytes.length ~/ 4 ~/ rows.$1, bytes);
    }

    var i = 0;
    for (final l in layers.expand((l) => l.selfAndDescendants)) {
      l.image = open(_images[i]) ?? l.image;
      l.mask = open(_masks[i]);
      i++;
    }
    final out = Uint8List(width * height * 4);
    compositeStack(out, layers, width, height);
    return out;
  }
}
