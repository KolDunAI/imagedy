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

  // ---- working next to the cloud sync (lib/cloud/cloud_sync.dart) ----

  /// A project was written or deleted here.
  void Function(String name)? onChanged;

  /// The user deletes a project: called before its folder goes.
  Future<void> Function(String name)? onDelete;

  /// The folder name of a project, its name on every device.
  static String nameOf(String dir) => dir.split(RegExp(r'[\\/]')).last;

  final _held = <String, int>{};

  /// The project is open: the sync leaves its folder alone until [release].
  /// Call it before reading the project.
  void hold(String dir) =>
      _held.update(nameOf(dir), (n) => n + 1, ifAbsent: () => 1);

  void release(String dir) {
    final name = nameOf(dir);
    final n = (_held[name] ?? 0) - 1;
    n > 0 ? _held[name] = n : _held.remove(name);
  }

  bool isHeld(String dir) => _held.containsKey(nameOf(dir));

  Future<void> _lock = Future.value();

  /// Runs [work] alone: a project folder is never read for the cloud while it
  /// is being replaced.
  Future<T> exclusive<T>(Future<T> Function() work) {
    final result = _lock.then((_) => work());
    _lock = result.then((_) {}, onError: (_) {});
    return result;
  }

  Future<void> _write(String dir, PhotoDocument doc) async {
    await exclusive(() => saveProject(dir, doc));
    onChanged?.call(nameOf(dir));
  }

  // ---- commands ----

  /// Create a project from [doc]; returns its folder.
  Future<String> create(PhotoDocument doc) async {
    final dir = await newDir();
    await _write(dir, doc);
    await refresh();
    return dir;
  }

  Future<PhotoDocument> load(ProjectInfo e) => loadProject(e.dir);

  Future<void> save(String dir, PhotoDocument doc) async {
    await _write(dir, doc);
    await refresh();
  }

  Future<void> delete(ProjectInfo e) async {
    await onDelete?.call(nameOf(e.dir));
    await exclusive(() async {
      final d = Directory(e.dir);
      if (d.existsSync()) d.deleteSync(recursive: true);
    });
    onChanged?.call(nameOf(e.dir));
    await refresh();
  }

  Future<void> rename(ProjectInfo e, String title) async {
    hold(e.dir);
    try {
      final doc = await loadProject(e.dir);
      doc.title = title;
      await _write(e.dir, doc);
    } finally {
      release(e.dir);
    }
    await refresh();
  }

  Future<void> duplicate(ProjectInfo e) async {
    hold(e.dir);
    final PhotoDocument doc;
    try {
      doc = await loadProject(e.dir);
    } finally {
      release(e.dir);
    }
    doc.title = '${e.title} (copy)';
    await _write(await newDir(), doc);
    await refresh();
  }
}
