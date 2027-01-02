import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../model/project_io.dart';
import '../projects/project_library.dart';
import 'cloud_store.dart';
import 'google_auth.dart';
import 'google_drive.dart';
import 'project_pack.dart';

enum CloudStatus { off, syncing, ok, error }

/// Another device has a new version of the project that is open here.
/// [conflict]: it was edited here as well.
class CloudOutdated {
  const CloudOutdated(this.name, this.etag, {required this.conflict});
  final String name;
  final String etag;
  final bool conflict;
}

/// The signed-in account and the client file, kept between runs.
class CloudSettings {
  /// In memory only (tests).
  CloudSettings();

  static const _key = 'multiedy.cloud';
  SharedPreferences? _prefs;
  Map<String, Object?>? _account;
  Map<String, Object?>? _client;

  static Future<CloudSettings> load() async {
    final s = CloudSettings();
    try {
      final prefs = s._prefs = await SharedPreferences.getInstance();
      final text = prefs.getString(_key);
      if (text != null) {
        final j = jsonDecode(text) as Map;
        s._account = (j['account'] as Map?)?.cast();
        s._client = (j['client'] as Map?)?.cast();
      }
    } catch (_) {
      // without the store the sign-in lives until the app is closed
    }
    return s;
  }

  Map<String, Object?>? get account => _account;
  set account(Map<String, Object?>? v) {
    _account = v;
    _save();
  }

  /// The desktop client from Google Cloud that the user has picked.
  GoogleClient? get client => GoogleClient.fromJson(_client);
  set client(GoogleClient? v) {
    _client = v?.toJson();
    _save();
  }

  void _save() => _prefs
      ?.setString(_key, jsonEncode({'account': _account, 'client': _client}))
      .ignore();
}

/// Keeps the project list the same on all devices through Google Drive.
///
/// For every project we remember what it was at the last sync: the etag in the
/// cloud, the time of the file here and the signature of the content. That
/// shows who has changed. Edits are never lost: when a project was edited on
/// two devices, it keeps the version from the cloud and the one from here
/// becomes a project of its own.
///
/// A project is deleted in the cloud only when the user has deleted it in the
/// app. One that is simply missing here (a fresh install, a lost folder) is
/// downloaded again. A project deleted on another device goes to .trash here
/// for 30 days, unless it was edited here since.
class CloudSync extends ChangeNotifier {
  CloudSync({
    required this.settings,
    required this.library,
    CloudStore? Function(Map<String, Object?> account)? store,
    String? device,
  }) : _makeStore = store ?? _defaultStore,
       _device =
           device ??
           (Platform.isAndroid || Platform.isIOS
               ? 'phone or tablet'
               : Platform.localHostname) {
    library.onChanged = (name) => syncProject(name).ignore();
    library.onDelete = _noteDeletion;
  }

  CloudSettings settings;
  final ProjectLibrary library;
  final CloudStore? Function(Map<String, Object?> account) _makeStore;
  final String _device;

  CloudStatus status = CloudStatus.off;
  String? error;
  DateTime? lastSync;

  /// The open project is out of date.
  CloudOutdated? outdated;

  /// For the user: projects that were split after edits on two devices.
  final _notices = <String>[];
  List<String> takeNotices() {
    final n = List.of(_notices);
    _notices.clear();
    return n;
  }

  // ---- account ----

  bool get connected => settings.account != null;
  String? get email => settings.account?['email'] as String?;

  static final _androidAuth = AndroidGoogleAuth();

  static CloudStore? _defaultStore(Map<String, Object?> account) {
    if (Platform.isAndroid) return GoogleDriveStore(_androidAuth);
    final client = GoogleClient.fromJson(account['client']);
    final refresh = account['refresh'];
    if (client == null || refresh is! String) return null;
    return GoogleDriveStore(
      DesktopGoogleAuth(client: client, refreshToken: refresh),
    );
  }

  /// Signs in to Google and connects the Drive. [client] is needed on a
  /// computer only. Returns an error or null.
  Future<String?> connectGoogle({
    GoogleClient? client,
    Future<void>? cancel,
  }) async {
    try {
      final account = <String, Object?>{};
      if (Platform.isAndroid) {
        await _androidAuth.signIn();
      } else {
        account['client'] = client!.toJson();
        account['refresh'] = await DesktopGoogleAuth.signIn(
          client,
          cancel: cancel,
        );
      }
      return await connect(account);
    } on CloudException catch (e) {
      return e.message;
    }
  }

  /// Checks the access, remembers the account and syncs.
  Future<String?> connect(Map<String, Object?> account) async {
    final s = _makeStore(account);
    if (s == null) return 'The sign-in data is not complete';
    try {
      await s.ensureFolder();
      if (s is GoogleDriveStore) account['email'] = await s.email();
    } on CloudException catch (e) {
      return e.message;
    } finally {
      s.close();
    }
    _epoch++;
    settings.account = account;
    outdated = null;
    await _forgetState();
    await syncNow();
    return error;
  }

  Future<void> disconnect() async {
    _epoch++;
    settings.account = null;
    status = CloudStatus.off;
    error = null;
    lastSync = null;
    outdated = null;
    await _forgetState();
    notifyListeners();
  }

  /// Grows with every change of the account: a running sync with the old one
  /// writes nothing any more.
  int _epoch = 0;

  // ---- what was at the last sync ----

  _State? _state;

  /// Lives next to the projects on purpose: when they are lost, the memory of
  /// them is lost too, and they are downloaded again.
  Future<File> _stateFile() async =>
      File('${await library.root()}/.cloud.json');

  Future<_State> _loadState() async {
    final known = _state;
    if (known != null) return known;
    var s = _State();
    try {
      final f = await _stateFile();
      if (await f.exists()) {
        s = _State.fromJson(jsonDecode(await f.readAsString()) as Map);
      }
    } catch (_) {
      // a damaged file: everything is compared by content once more
    }
    return _state ??= s;
  }

  Future<void> _saveState(_State s) async {
    if (!identical(s, _state)) return;
    final f = await _stateFile();
    final tmp = '${f.path}.saving';
    File(tmp).writeAsStringSync(jsonEncode(s.toJson()), flush: true);
    File(tmp).renameSync(f.path);
  }

  Future<void> _forgetState() => _saveState(_state = _State());

  Future<void> _noteDeletion(String name) async {
    if (!connected) return;
    final s = await _loadState();
    s.deleted.add(name);
    await _saveState(s);
  }

  // ---- open projects ----

  /// The project is closed and its last save is written.
  void release(String dir) {
    library.release(dir);
    if (!library.isHeld(dir) && outdated?.name == ProjectLibrary.nameOf(dir)) {
      outdated = null;
    }
  }

  // ---- sync ----

  Future<void> _queue = Future.value();
  Future<void>? _waiting;
  bool _disposed = false;

  /// Syncs all projects. [silent]: in the background, the icon does not blink
  /// when there is nothing to send.
  Future<void> syncNow({bool silent = false}) {
    if (!connected) return Future.value();
    // a sync that has not begun yet will see the changes of now as well
    final w = _waiting;
    if (w != null) return w;
    final next = _queue.then((_) {
      _waiting = null;
      return _run(null, silent);
    });
    return _queue = _waiting = next;
  }

  /// Syncs one project, after it was saved.
  Future<void> syncProject(String name) {
    if (!connected) return Future.value();
    return _queue = _queue.then((_) => _run(name, false));
  }

  Future<void> _run(String? only, bool silent) async {
    final account = settings.account;
    if (account == null || _disposed) return;
    final store = _makeStore(account);
    if (store == null) return;
    if (!silent) _setStatus(CloudStatus.syncing);
    final epoch = _epoch;
    String? failure;
    var changedLocal = false;
    try {
      final pass = _Pass(store, epoch, await _loadState());
      try {
        // the whole folder is gone from the Drive: not a wish to delete all
        if (await store.ensureFolder()) {
          pass.state.projects.clear();
          await _saveState(pass.state);
        }
        final remote = <String, List<RemoteFile>>{};
        for (final r in await store.list()) {
          final name = _projectName(r.name);
          if (name != null) (remote[name] ??= []).add(r);
        }
        final names = only != null
            ? {only}
            : {
                ...remote.keys,
                ...await _localNames(),
                ...pass.state.projects.keys,
              };
        for (final name in names) {
          if (epoch != _epoch || _disposed) break;
          try {
            final same = remote[name] ?? const [];
            if (same.length > 1) await _splitTwins(pass, same);
            await _one(pass, name, same.firstOrNull);
          } on FileSystemException catch (e) {
            // one busy project does not stop the others
            failure = 'Project $name: ${e.message}';
          } on FormatException catch (e) {
            failure = 'Project $name: ${e.message}';
          }
        }
        // split off copies go to the cloud too
        for (final name in pass.created) {
          if (epoch != _epoch || _disposed) break;
          await _one(pass, name, null);
        }
        if (only == null) await _emptyTrash();
      } finally {
        changedLocal = pass.changedLocal;
      }
    } on CloudException catch (e) {
      failure = e.message;
    } on FileSystemException catch (e) {
      failure = 'Storage: ${e.message}';
    } catch (e) {
      failure = '$e';
    } finally {
      store.close();
    }
    if (_disposed) return;
    if (changedLocal) await library.refresh();
    if (epoch != _epoch || _disposed) return;
    error = failure;
    if (failure == null) lastSync = DateTime.now();
    _setStatus(failure == null ? CloudStatus.ok : CloudStatus.error);
  }

  void _setStatus(CloudStatus s) {
    if (_disposed) return;
    status = s;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    library.onChanged = null;
    library.onDelete = null;
    super.dispose();
  }

  /// A name from the cloud becomes the name of a folder here: nothing that
  /// could lead out of the library.
  static String? _projectName(String file) {
    final name = file.substring(0, file.length - projectFileExtension.length);
    return RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(name) ? name : null;
  }

  Future<String> _dir(String name) async => '${await library.root()}/$name';

  Future<Set<String>> _localNames() async => {
    await for (final e in Directory(await library.root()).list())
      if (e is Directory && !ProjectLibrary.nameOf(e.path).contains('.'))
        ProjectLibrary.nameOf(e.path),
  };

  /// Time of the last save; null: there is no such project here.
  static int? _mtime(String dir) {
    final f = File('$dir/project.json');
    return f.existsSync() ? f.lastModifiedSync().millisecondsSinceEpoch : null;
  }

  /// One project; [r] is its file in the cloud, null when it is not there.
  Future<void> _one(_Pass p, String name, RemoteFile? r) async {
    final dir = await _dir(name);
    final open = library.isHeld(name);
    final lm = _mtime(dir);
    final was = p.state.projects[name];
    final localTouched = lm != null && was?.mtime != lm;
    final remoteTouched = r != null && was?.etag != r.etag;

    if (lm == null) {
      if (open) return; // a new project, not saved yet
      if (r == null) {
        await _forget(p, name);
      } else if (p.state.deleted.contains(name) &&
          was != null &&
          !remoteTouched) {
        await p.store.delete(r); // deleted here by the user
        await _forget(p, name);
      } else {
        await _pull(p, name, r, await _download(p, r), lm);
      }
      return;
    }

    if (r == null) {
      // deleted on another device; edits made here matter more
      if (was != null && (!localTouched || await _sigOf(dir) == was.sig)) {
        if (open) return;
        if (!await _toTrash(name, dir, lm)) return;
        await _forget(p, name);
        p.changedLocal = true;
      } else {
        await _push(p, name, dir, null);
      }
      return;
    }

    if (!remoteTouched) {
      if (localTouched) await _push(p, name, dir, r);
      return;
    }
    if (!localTouched && !open) {
      await _pull(p, name, r, await _download(p, r), lm);
      return;
    }

    // Both changed. Often it was only opened and closed without edits, so the
    // content itself is compared.
    if (open && outdated?.name == name && outdated?.etag == r.etag) return;
    final bytes = await _download(p, r);
    final there = await packSignature(bytes);
    final here = await _sigOf(dir), base = was?.sig;
    if (there == here) {
      await _remember(p, name, r.etag, lm, here);
    } else if (there == base) {
      await _push(p, name, dir, r);
    } else if (open) {
      outdated = CloudOutdated(name, r.etag, conflict: here != base);
    } else if (here == base) {
      await _pull(p, name, r, bytes, lm);
    } else {
      final (copy, title) = await _split(dir);
      if (await _pull(p, name, r, bytes, lm)) {
        p.created.add(ProjectLibrary.nameOf(copy));
        _notices.add(
          '"$title" was edited on two devices. The version from this device '
          'is now a separate project.',
        );
      } else {
        // it was opened or saved just now: next time
        await Directory(copy).delete(recursive: true);
      }
    }
  }

  Future<String> _sigOf(String dir) =>
      library.exclusive(() => projectSignature(dir));

  Future<void> _remember(
    _Pass p,
    String name,
    String etag,
    int mtime,
    String sig,
  ) async {
    p.state.projects[name] = _Known(etag, mtime, sig);
    await _saveState(p.state);
  }

  Future<void> _forget(_Pass p, String name) async {
    final a = p.state.projects.remove(name) != null;
    final b = p.state.deleted.remove(name);
    if (a || b) await _saveState(p.state);
  }

  Future<Uint8List> _download(_Pass p, RemoteFile r) {
    if (status != CloudStatus.syncing) _setStatus(CloudStatus.syncing);
    return p.store.download(r);
  }

  /// Puts the version from the cloud here. false: the project was changed or
  /// opened meanwhile, the next sync will sort it out.
  Future<bool> _pull(
    _Pass p,
    String name,
    RemoteFile r,
    Uint8List bytes,
    int? seen,
  ) async {
    final dir = await _dir(name), tmp = '$dir.download';
    final sig = await packSignature(bytes);
    await unpackProject(bytes, tmp);
    final done = await library.exclusive(() async {
      // no await from the check to the swap: nobody can open it in between
      if (p.epoch != _epoch || library.isHeld(name) || _mtime(dir) != seen) {
        Directory(tmp).deleteSync(recursive: true);
        return false;
      }
      swapInProject(tmp, dir);
      return true;
    });
    if (!done) return false;
    p.changedLocal = true;
    p.state.deleted.remove(name);
    await _remember(p, name, r.etag, _mtime(dir)!, sig);
    return true;
  }

  Future<void> _push(
    _Pass p,
    String name,
    String dir,
    RemoteFile? replace,
  ) async {
    if (status != CloudStatus.syncing) _setStatus(CloudStatus.syncing);
    final packed = await library.exclusive(() async {
      final m = _mtime(dir);
      return m == null ? null : (m, await packProject(dir));
    });
    if (packed == null) return; // deleted meanwhile
    final (m, (bytes, sig)) = packed;
    final file = '$name$projectFileExtension';
    // the list may be out of date after the other uploads
    final now = (await p.store.list()).where((x) => x.name == file);
    final fresh = replace == null
        ? now.firstOrNull
        : now.where((x) => x.id == replace.id).firstOrNull;
    if (fresh?.etag != replace?.etag) return; // changed: at the next sync
    if (p.epoch != _epoch) return;
    final r = await p.store.upload(file, bytes, replace: replace);
    await _remember(p, name, r.etag, m, sig);
  }

  /// Makes the version from here a project of its own. Returns its folder and
  /// the title of the original.
  Future<(String, String)> _split(String dir) async {
    final now = DateTime.now();
    String two(int n) => '$n'.padLeft(2, '0');
    final mark =
        '$_device, ${two(now.day)}.${two(now.month)} '
        '${two(now.hour)}:${two(now.minute)}';
    final to = await library.newDir();
    final title = await library.exclusive(
      () => copyProject(dir, to, (t) => '$t ($mark)'),
    );
    return (to, title);
  }

  /// Names may repeat in Google Drive (two devices uploaded one project at
  /// once). The newest file stays, other contents become separate projects.
  /// [same] is cut down to one file.
  Future<void> _splitTwins(_Pass p, List<RemoteFile> same) async {
    same.sort((a, b) => b.modified.compareTo(a.modified));
    while (same.length > 1) {
      final extra = same.last;
      if (same.take(same.length - 1).every((x) => x.etag != extra.etag)) {
        final to = await library.newDir();
        await unpackProject(await _download(p, extra), to);
        p.created.add(ProjectLibrary.nameOf(to));
        p.changedLocal = true;
      }
      await p.store.delete(extra);
      same.removeLast();
    }
  }

  Future<Directory> _trash() async =>
      Directory('${await library.root()}/.trash');

  /// false: the project was opened or saved meanwhile.
  Future<bool> _toTrash(String name, String dir, int seen) async {
    final trash = await _trash();
    return library.exclusive(() async {
      if (library.isHeld(name) || _mtime(dir) != seen) return false;
      trash.createSync(recursive: true);
      Directory(dir).renameSync(
        '${trash.path}/${DateTime.now().millisecondsSinceEpoch}-$name',
      );
      return true;
    });
  }

  Future<void> _emptyTrash() async {
    final trash = await _trash();
    if (!await trash.exists()) return;
    final old = DateTime.now()
        .subtract(const Duration(days: 30))
        .millisecondsSinceEpoch;
    await for (final e in trash.list()) {
      final at = int.tryParse(ProjectLibrary.nameOf(e.path).split('-').first);
      if (at != null && at < old) await e.delete(recursive: true);
    }
  }
}

class _Known {
  const _Known(this.etag, this.mtime, this.sig);
  final String etag;
  final int mtime;
  final String sig;
}

class _State {
  _State();

  _State.fromJson(Map<dynamic, dynamic> j) {
    for (final e in (j['projects'] as Map).entries) {
      final v = e.value as Map;
      projects[e.key as String] = _Known(
        v['etag'] as String,
        v['mtime'] as int,
        v['sig'] as String,
      );
    }
    deleted.addAll((j['deleted'] as List).cast());
  }

  final projects = <String, _Known>{};

  /// Deleted here by the user, not yet in the cloud.
  final deleted = <String>{};

  Map<String, Object?> toJson() => {
    'projects': {
      for (final e in projects.entries)
        e.key: {
          'etag': e.value.etag,
          'mtime': e.value.mtime,
          'sig': e.value.sig,
        },
    },
    'deleted': [...deleted],
  };
}

/// One sync: the cloud, the state and what has been done.
class _Pass {
  _Pass(this.store, this.epoch, this.state);
  final CloudStore store;
  final int epoch;
  final _State state;
  final created = <String>[];
  bool changedLocal = false;
}
