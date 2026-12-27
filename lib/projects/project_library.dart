import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';

import '../model/document.dart';
import '../model/project_io.dart';

/// Project library: one folder per project under the app's support
/// folder (see project_io.dart). The list reads only project.json and
/// thumb.png, newest first.
class ProjectLibrary extends ChangeNotifier {
  ProjectLibrary({this.rootOverride});

  /// Tests: a temp folder instead of the app support folder.
  final String? rootOverride;

  List<ProjectInfo> entries = const [];
  bool loading = false;

  /// Bumped on every refresh so thumbnails re-read their file.
  int stamp = 0;

  Future<String> root() async {
    final r =
        rootOverride ??
        '${(await getApplicationSupportDirectory()).path}/projects';
    Directory(r).createSync(recursive: true);
    return r;
  }

  Future<void> refresh() async {
    loading = true;
    notifyListeners();
    final out = <ProjectInfo>[];
    try {
      final r = Directory(await root());
      for (final e in r.listSync()) {
        if (e is! Directory) continue;
        final name = e.path.split(Platform.pathSeparator).last;
        if (name.contains('.')) continue; // .saving / .old leftovers
        final info = await peekProject(e.path);
        if (info != null) out.add(info);
      }
    } catch (_) {
      // an unreadable folder must not break the list
    }
    out.sort((a, b) => b.modified.compareTo(a.modified));
    entries = out;
    loading = false;
    stamp++;
    notifyListeners();
  }

  Future<String> newDir() async =>
      '${await root()}/p${DateTime.now().microsecondsSinceEpoch}';

  /// Create a project from [doc]; returns its folder.
  Future<String> create(PhotoDocument doc) async {
    final dir = await newDir();
    await saveProject(dir, doc);
    await refresh();
    return dir;
  }

  Future<PhotoDocument> load(ProjectInfo e) => loadProject(e.dir);

  Future<void> save(String dir, PhotoDocument doc) async {
    await saveProject(dir, doc);
    await refresh();
  }

  Future<void> delete(ProjectInfo e) async {
    final d = Directory(e.dir);
    if (d.existsSync()) d.deleteSync(recursive: true);
    await refresh();
  }

  Future<void> rename(ProjectInfo e, String title) async {
    final doc = await loadProject(e.dir);
    doc.title = title;
    await saveProject(e.dir, doc);
    await refresh();
  }

  Future<void> duplicate(ProjectInfo e) async {
    final doc = await loadProject(e.dir);
    doc.title = '${e.title} (copy)';
    await saveProject(await newDir(), doc);
    await refresh();
  }
}
