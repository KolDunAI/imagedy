import 'dart:isolate';
import 'dart:typed_data';

import 'package:file_selector/file_selector.dart';
import 'package:image/image.dart' as img;

import '../model/document.dart';

/// Pick an image file and turn it into a one-layer document. Returns null
/// when the user cancelled; throws [FormatException] when it can't be
/// decoded.
Future<PhotoDocument?> pickImageDocument({int maxSide = 2048}) async {
  final file = await openFile(
    acceptedTypeGroups: const [
      XTypeGroup(
        label: 'Images',
        extensions: ['png', 'jpg', 'jpeg', 'webp', 'bmp', 'gif'],
      ),
    ],
  );
  if (file == null) return null;
  final bytes = await file.readAsBytes();
  return documentFromImageBytes(bytes, file.name, maxSide: maxSide);
}

/// One-layer document from an encoded image; larger ones are scaled down to
/// [maxSide]. Throws [FormatException] when it can't be decoded.
Future<PhotoDocument> documentFromImageBytes(
  Uint8List bytes,
  String fileName, {
  int maxSide = 2048,
}) async {
  final image = await Isolate.run(() {
    final decoded = img.decodeImage(bytes);
    if (decoded == null) return null;
    final rgba = decoded.numChannels == 4 && decoded.format == img.Format.uint8
        ? decoded
        : decoded.convert(format: img.Format.uint8, numChannels: 4);
    return capSize(rgba, maxSide);
  });
  if (image == null) throw FormatException('Could not decode $fileName');
  final dot = fileName.lastIndexOf('.');
  final name = dot > 0 ? fileName.substring(0, dot) : fileName;
  return PhotoDocument(
    width: image.width,
    height: image.height,
    title: name.isEmpty ? 'Image' : name,
    layers: [PhotoLayer(id: newLayerId(), name: 'Background', image: image)],
  );
}

/// A new white canvas.
PhotoDocument blankWhiteDocument(int w, int h, {String title = 'Untitled'}) {
  final bg = img.Image(width: w, height: h, numChannels: 4);
  img.fill(bg, color: img.ColorRgba8(255, 255, 255, 255));
  return PhotoDocument(
    width: w,
    height: h,
    title: title,
    layers: [PhotoLayer(id: newLayerId(), name: 'Background', image: bg)],
  );
}
