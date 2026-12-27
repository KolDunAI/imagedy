import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';

import 'dart:ui' show Rect;

import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

/// Save an image (PNG or JPEG by the extension of [fileName]).
///
/// Desktop: the system "Save as" dialog (the extension is added when the
/// dialog drops it). Phone / tablet: the file goes to the app's Export
/// folder and the system share sheet opens, so it can be saved to
/// Downloads / Files / Photos or sent anywhere. [shareOrigin] is the
/// button's rect (iPad anchors the sheet to it).
///
/// Returns the path written, or null when the user cancelled.
Future<String?> saveImageBytes(
  Uint8List bytes,
  String fileName, {
  Rect? shareOrigin,
}) async {
  if (kIsWeb) return null;
  final png = fileName.toLowerCase().endsWith('.png');
  final ext = png ? 'png' : 'jpg';
  if (Platform.isWindows || Platform.isLinux || Platform.isMacOS) {
    final loc = await getSaveLocation(
      suggestedName: fileName,
      acceptedTypeGroups: [
        png
            ? const XTypeGroup(label: 'PNG image', extensions: ['png'])
            : const XTypeGroup(
                label: 'JPEG image',
                extensions: ['jpg', 'jpeg'],
              ),
      ],
    );
    if (loc == null || loc.path.isEmpty) return null;
    var path = loc.path;
    final lower = path.toLowerCase();
    final hasExt = png
        ? lower.endsWith('.png')
        : lower.endsWith('.jpg') || lower.endsWith('.jpeg');
    if (!hasExt) path = '$path.$ext';
    await File(path).writeAsBytes(bytes, flush: true);
    return path;
  }
  final dir = await getApplicationDocumentsDirectory();
  final d = Directory('${dir.path}/Export');
  await d.create(recursive: true);
  final path = '${d.path}/$fileName';
  await File(path).writeAsBytes(bytes, flush: true);
  // The app folder is not visible to the user: open the share sheet.
  final res = await SharePlus.instance.share(
    ShareParams(
      files: [XFile(path, mimeType: png ? 'image/png' : 'image/jpeg')],
      sharePositionOrigin: shareOrigin,
    ),
  );
  if (res.status == ShareResultStatus.dismissed) return null;
  return path;
}
