import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';

/// A project folder (see model/project_io.dart) as one file for the cloud,
/// and back. PNG is compressed already, so the ZIP only stores.
Future<(Uint8List, String)> packProject(String dir) => Isolate.run(() {
  final files = _readFolder(dir);
  final zip = Archive();
  for (final e in files.entries) {
    zip.addFile(ArchiveFile.noCompress(e.key, e.value.length, e.value));
  }
  return (ZipEncoder().encodeBytes(zip), _signature(files));
});

/// Signature of the content: the document and its pictures, without the time
/// of saving and the preview. A project that was only opened and closed keeps
/// its signature.
Future<String> projectSignature(String dir) =>
    Isolate.run(() => _signature(_readFolder(dir)));

/// [projectSignature] of a packed project.
Future<String> packSignature(Uint8List bytes) =>
    Isolate.run(() => _signature(_readPack(bytes)));

/// Writes a packed project into the folder [dir], which is created anew.
Future<void> unpackProject(Uint8List bytes, String dir) => Isolate.run(() {
  final files = _readPack(bytes);
  final d = Directory(dir);
  if (d.existsSync()) d.deleteSync(recursive: true);
  Directory('$dir/px').createSync(recursive: true);
  for (final e in files.entries) {
    File('$dir/${e.key}').writeAsBytesSync(e.value, flush: true);
  }
});

/// Copies the project folder [from] to [to] under the title [rename] gives.
/// Returns the old title.
Future<String> copyProject(
  String from,
  String to,
  String Function(String title) rename,
) async {
  final json = jsonDecode(await File('$from/project.json').readAsString());
  final title = json['title'] as String? ?? 'Untitled';
  json['title'] = rename(title);
  final text = jsonEncode(json);
  await Isolate.run(() {
    final files = _readFolder(from);
    Directory('$to/px').createSync(recursive: true);
    files['project.json'] = utf8.encode(text);
    for (final e in files.entries) {
      File('$to/${e.key}').writeAsBytesSync(e.value);
    }
  });
  return title;
}

/// The only names a project consists of: nothing from the cloud is written
/// outside its folder.
final _known = RegExp(r'^(project\.json|thumb\.png|px/\d+\.png)$');

Map<String, Uint8List> _readFolder(String dir) => {
  for (final name in ['project.json', 'thumb.png'])
    if (File('$dir/$name').existsSync())
      name: File('$dir/$name').readAsBytesSync(),
  if (Directory('$dir/px').existsSync())
    for (final f in Directory('$dir/px').listSync().whereType<File>())
      if (_known.hasMatch('px/${f.uri.pathSegments.last}'))
        'px/${f.uri.pathSegments.last}': f.readAsBytesSync(),
};

/// Throws a [FormatException] when [bytes] are not a whole project.
Map<String, Uint8List> _readPack(Uint8List bytes) {
  final out = <String, Uint8List>{};
  try {
    for (final f in ZipDecoder().decodeBytes(bytes, verify: true)) {
      if (f.isFile && _known.hasMatch(f.name)) out[f.name] = f.content;
    }
  } catch (_) {
    throw const FormatException('The project file is damaged');
  }
  final Object? json;
  try {
    json = jsonDecode(utf8.decode(out['project.json'] ?? const []));
  } on FormatException {
    throw const FormatException('The project file is damaged');
  }
  void check(Object? layers) {
    for (final l in layers is List ? layers : const []) {
      if (l is! Map) continue;
      for (final k in const ['image', 'extent', 'mask', 'maskExtent']) {
        if (l[k] is String && !out.containsKey(l[k])) {
          throw const FormatException('The project file is not complete');
        }
      }
      check(l['children']);
    }
  }

  if (json is! Map) throw const FormatException('The project file is damaged');
  check(json['layers']);
  return out;
}

String _signature(Map<String, Uint8List> files) {
  final parts = <String>[];
  for (final name in files.keys.toList()..sort()) {
    if (name == 'thumb.png') continue;
    var bytes = files[name]!;
    if (name == 'project.json') {
      final j = jsonDecode(utf8.decode(bytes)) as Map..remove('modified');
      bytes = utf8.encode(jsonEncode(j));
    }
    parts.add('$name:${md5.convert(bytes)}');
  }
  return '${md5.convert(utf8.encode(parts.join('\n')))}';
}
