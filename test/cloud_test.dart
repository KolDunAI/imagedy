import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:glass_ui/glass_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:multiedy/cloud/cloud_store.dart';
import 'package:multiedy/cloud/cloud_sync.dart';
import 'package:multiedy/cloud/google_auth.dart';
import 'package:multiedy/cloud/google_drive.dart';
import 'package:multiedy/cloud/project_pack.dart';
import 'package:multiedy/io/open_image.dart';
import 'package:multiedy/model/project_io.dart';
import 'package:multiedy/projects/project_library.dart';
import 'package:multiedy/projects/projects_screen.dart';

class _Item {
  _Item(this.id, this.name, this.parent, this.bytes, this.modified);
  final String id, name;
  final String? parent; // null: a folder
  Uint8List bytes;
  DateTime modified;
  bool trashed = false;
}

/// Google Drive in memory: files.list/create/update/get, resumable upload.
class FakeDrive {
  final items = <String, _Item>{};
  final log = <String>[];
  int _n = 0;
  int failNext = 0; // this many 503 answers in a row
  String token = 't1';
  late HttpServer server;
  final _uploads = <String, Map<String, Object?>>{};
  String get url => 'http://127.0.0.1:${server.port}';

  Future<void> start() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen(_handle);
  }

  _Item put(String name, String? parent, List<int> bytes) {
    final id = 'id${++_n}';
    // one second apart: the order of versions is clear
    return items[id] = _Item(
      id,
      name,
      parent,
      Uint8List.fromList(bytes),
      DateTime.utc(2026).add(Duration(seconds: _n)),
    );
  }

  String? get folder =>
      items.values.where((i) => i.parent == null && !i.trashed).firstOrNull?.id;
  List<_Item> get files =>
      items.values.where((i) => i.parent != null && !i.trashed).toList();

  Map<String, Object?> _json(_Item i) => {
    'id': i.id,
    'name': i.name,
    if (i.parent != null) 'md5Checksum': '${md5.convert(i.bytes)}',
    'modifiedTime': i.modified.toIso8601String(),
    'size': '${i.bytes.length}',
  };

  Future<void> _handle(HttpRequest rq) async {
    final body = (await rq.fold<BytesBuilder>(
      BytesBuilder(),
      (b, d) => b..add(d),
    )).takeBytes();
    final r = rq.response, path = rq.uri.path, q = rq.uri.queryParameters;
    log.add('${rq.method} $path');
    Object? out;
    if (failNext > 0) {
      failNext--;
      r.statusCode = 503;
    } else if (rq.headers.value('authorization') != 'Bearer $token') {
      r.statusCode = 401;
    } else if (path == '/drive/v3/about') {
      out = {
        'user': {'emailAddress': 'me@example.com'},
      };
    } else if (rq.method == 'GET' && path == '/drive/v3/files') {
      final query = q['q']!;
      expect(query, contains('trashed=false'));
      final all = query.contains('mimeType=')
          ? items.values.where(
              (i) =>
                  i.parent == null &&
                  !i.trashed &&
                  query.contains("name='${i.name}'"),
            )
          : files.where((i) => query.contains("'${i.parent}' in parents"));
      // pages of two files
      final from = int.parse(q['pageToken'] ?? '0');
      out = {
        'files': [for (final i in all.skip(from).take(2)) _json(i)],
        if (all.length > from + 2) 'nextPageToken': '${from + 2}',
      };
    } else if (rq.method == 'POST' && path == '/drive/v3/files') {
      out = {
        'id': put(
          (jsonDecode(utf8.decode(body)) as Map)['name'] as String,
          null,
          const [],
        ).id,
      };
    } else if (path.startsWith('/upload/')) {
      final key = 'u${++_n}';
      _uploads[key] = {
        ...(jsonDecode(utf8.decode(body)) as Map).cast<String, Object?>(),
        if (rq.method == 'PATCH') 'id': path.split('/').last,
      };
      r.headers.set('location', '$url/session/$key');
    } else if (path.startsWith('/session/')) {
      final u = _uploads.remove(path.split('/').last)!;
      var i = items[u['id']];
      if (i == null) {
        i = put(
          u['name'] as String,
          (u['parents'] as List).single as String,
          body,
        );
      } else {
        i.bytes = body;
        i.modified = DateTime.utc(2026).add(Duration(seconds: ++_n));
      }
      out = _json(i);
    } else {
      final i = items[path.split('/').last];
      if (i == null || i.trashed) {
        r.statusCode = 404;
      } else if (rq.method == 'PATCH') {
        i.trashed = (jsonDecode(utf8.decode(body)) as Map)['trashed'] == true;
        out = {'id': i.id};
      } else if (q['alt'] == 'media') {
        r.add(i.bytes);
      }
    }
    if (out != null) r.write(jsonEncode(out));
    await r.close();
  }
}

class _Auth implements GoogleAuth {
  _Auth(this.drive);
  final FakeDrive drive;
  String _t = 'old';
  @override
  Future<String> token({bool renew = false}) async =>
      renew ? _t = drive.token : _t;
}

class _Device {
  _Device(FakeDrive drive, String name)
    : dir = Directory.systemTemp.createTempSync('gd_$name').path {
    addTearDown(() => Directory(dir).deleteSync(recursive: true));
    library = ProjectLibrary(rootOverride: dir);
    sync = CloudSync(
      settings: CloudSettings(),
      library: library,
      device: name,
      store: (_) => GoogleDriveStore(
        _Auth(drive),
        base: drive.url,
        retryDelay: Duration.zero,
      ),
    );
  }
  final String dir;
  late final ProjectLibrary library;
  late final CloudSync sync;

  Future<void> connect() async => expect(await sync.connect({}), isNull);

  /// The title stands for the content.
  Future<String> create(String title) =>
      library.create(blankWhiteDocument(8, 6, title: title));

  /// An edit: a save under another title. Returns when the sync is over.
  Future<void> edit(String title) async {
    await tick();
    await library.rename(library.entries.single, title);
    await sync.syncNow();
  }

  /// An edit that stays on this device for now.
  Future<void> editOffline(String title) async {
    await tick();
    final cb = library.onChanged;
    library.onChanged = null;
    await library.rename(library.entries.single, title);
    library.onChanged = cb;
  }

  static Future<void> tick() =>
      Future<void>.delayed(const Duration(milliseconds: 5));

  Future<List<String>> titles() async {
    await library.refresh();
    return [for (final e in library.entries) e.title];
  }
}

void main() {
  late FakeDrive drive;
  setUp(() async {
    HttpOverrides.global = null; // widget tests replace HttpClient
    drive = FakeDrive();
    await drive.start();
  });
  tearDown(() => drive.server.close(force: true));

  Future<(_Device, _Device)> pair() async {
    final a = _Device(drive, 'A'), b = _Device(drive, 'B');
    await a.create('v1');
    await a.connect();
    await b.connect();
    expect(await b.titles(), ['v1']);
    return (a, b);
  }

  test('projects, edits and deletions reach the other device', () async {
    final (a, b) = await pair();
    await b.edit('v2');
    await a.sync.syncNow();
    expect(await a.titles(), ['v2']);
    expect((await loadProject(a.library.entries.single.dir)).width, 8);

    // nothing changed: only the list is read
    drive.log.clear();
    await a.sync.syncNow();
    expect(
      drive.log.where((l) => !l.startsWith('GET /drive/v3/files')),
      isEmpty,
    );

    for (var i = 0; i < 4; i++) {
      await a.create('x$i'); // more than one page of the list
    }
    await a.sync.syncNow();
    await b.sync.syncNow();
    expect((await b.titles()).length, 5);

    await a.library.delete(
      a.library.entries.firstWhere((e) => e.title == 'v2'),
    );
    await a.sync.syncNow();
    await b.sync.syncNow();
    expect(await b.titles(), isNot(contains('v2')));
    expect(Directory('${b.dir}/.trash').listSync(), hasLength(1));
    expect(drive.files, hasLength(4));
  });

  test('lost projects come back and are not deleted elsewhere', () async {
    final (a, b) = await pair();
    // the folders are gone, the memory of the sync is still there
    for (final d in Directory(a.dir).listSync().whereType<Directory>()) {
      d.deleteSync(recursive: true);
    }
    await a.sync.syncNow();
    expect(await a.titles(), ['v1']);
    expect(drive.files, hasLength(1));
    // a fresh install signs in
    final c = _Device(drive, 'C');
    await c.connect();
    await b.sync.syncNow();
    expect(await c.titles(), ['v1']);
    expect(await b.titles(), ['v1']);
  });

  test('a deletion made offline is remembered over a restart', () async {
    final (a, _) = await pair();
    drive.failNext = 100;
    await a.library.delete(a.library.entries.single);
    await a.sync.syncNow();
    expect(a.sync.status, CloudStatus.error);
    drive.failNext = 0;
    final again = CloudSync(
      settings: a.sync.settings,
      library: a.library,
      store: (_) => GoogleDriveStore(_Auth(drive), base: drive.url),
    );
    await again.syncNow();
    expect(drive.files, isEmpty);
    expect(await a.titles(), isEmpty);
  });

  test('edits on two devices: both versions stay on both', () async {
    final (a, b) = await pair();
    await a.editOffline('from A');
    await b.editOffline('from B');
    await a.sync.syncNow();
    await b.sync.syncNow();
    expect(b.sync.takeNotices(), hasLength(1));
    await a.sync.syncNow();
    for (final d in [a, b]) {
      expect(
        await d.titles(),
        unorderedEquals(['from A', startsWith('from B (B, ')]),
      );
    }
  });

  test('an edit matters more than a deletion', () async {
    final (a, b) = await pair();
    await b.editOffline('v2');
    await a.library.delete(a.library.entries.single);
    await a.sync.syncNow();
    await b.sync.syncNow();
    await a.sync.syncNow();
    expect(await a.titles(), ['v2']);
  });

  test('opened and closed without edits is not a change', () async {
    final (a, b) = await pair();
    final dir = a.library.entries.single.dir;
    final before = await projectSignature(dir);
    await _Device.tick();
    await saveProject(dir, await loadProject(dir));
    expect(await projectSignature(dir), before);
    await b.edit('v2');
    await a.sync.syncNow();
    expect(await a.titles(), ['v2']);
  });

  test('an open project is left alone and the user is told', () async {
    final (a, b) = await pair();
    final e = a.library.entries.single;
    a.library.hold(e.dir);
    await b.edit('v2');
    await a.sync.syncNow();
    expect(await a.titles(), ['v1']);
    expect(a.sync.outdated!.conflict, isFalse);
    // the old version was edited further: both stay
    await a.editOffline('v1+A');
    a.sync.release(e.dir);
    await a.sync.syncNow();
    expect(a.sync.outdated, isNull);
    expect(await a.titles(), unorderedEquals(['v2', startsWith('v1+A (A, ')]));
    expect(drive.files, hasLength(2));
  });

  test('the folder is gone from the Drive: projects are uploaded', () async {
    final (a, b) = await pair();
    final files = drive.files;
    drive.items[drive.folder]!.trashed = true;
    for (final f in files) {
      f.trashed = true;
    }
    await a.sync.syncNow();
    await b.sync.syncNow();
    expect(drive.files, hasLength(1));
    expect(await a.titles(), ['v1']);
    expect(await b.titles(), ['v1']);
  });

  test('two files with one name in the Drive', () async {
    final a = _Device(drive, 'A'), c = _Device(drive, 'C');
    final old = await c.create('old'), fresh = await c.create('new');
    final folder = drive.put('Multiedy', null, const []).id;
    final (o, _) = await packProject(old);
    final (n, _) = await packProject(fresh);
    for (final bytes in [o, n, n]) {
      drive.put('p1.multiedy', folder, bytes);
    }
    await a.connect();
    expect(await a.titles(), unorderedEquals(['old', 'new']));
    expect(drive.files, hasLength(2));
  });

  test('nothing from the cloud is written outside its folder', () async {
    final a = _Device(drive, 'A'), c = _Device(drive, 'C');
    final (bytes, _) = await packProject(await c.create('ok'));
    final folder = drive.put('Multiedy', null, const []).id;
    final evil = ZipDecoder().decodeBytes(bytes)
      ..addFile(ArchiveFile.noCompress('../../evil', 1, [1]));
    drive.put('../evil.multiedy', folder, bytes);
    drive.put('p2.multiedy', folder, ZipEncoder().encodeBytes(evil));
    drive.put('p3.multiedy', folder, utf8.encode('not a zip'));
    await a.sync.connect({});
    expect(await a.titles(), ['ok']);
    expect(a.sync.error, contains('p3'));
    expect(File('${a.dir}/../evil').existsSync(), isFalse);
    expect(Directory('${a.dir}/../evil').existsSync(), isFalse);
  });

  test('a short failure is retried, a long one breaks nothing', () async {
    final (a, b) = await pair();
    drive.failNext = 2;
    await a.edit('v2');
    expect(a.sync.status, CloudStatus.ok);
    drive.failNext = 100;
    await b.sync.syncNow();
    expect(b.sync.status, CloudStatus.error);
    expect(await b.titles(), ['v1']);
    drive.failNext = 0;
    await b.sync.syncNow();
    expect(await b.titles(), ['v2']);
  });

  group('sign-in on a computer', () {
    late HttpServer google;
    final forms = <Map<String, String>>[];
    setUp(() async {
      forms.clear();
      google = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      google.listen((rq) async {
        final f = Uri.splitQueryString(await utf8.decodeStream(rq));
        forms.add(f);
        final bad = f['refresh_token'] == 'revoked';
        rq.response.statusCode = bad ? 400 : 200;
        rq.response.write(
          jsonEncode(
            bad
                ? {'error': 'invalid_grant'}
                : {
                    'access_token': 'acc',
                    'expires_in': 3600,
                    'scope': driveFileScope,
                    'refresh_token': 'ref',
                  },
          ),
        );
        await rq.response.close();
      });
    });
    tearDown(() => google.close(force: true));
    Uri endpoint() => Uri.parse('http://127.0.0.1:${google.port}/token');
    const client = GoogleClient('cid', 'sec');

    Future<int> visit(Uri u) async {
      final http = HttpClient();
      final rs = await (await http.getUrl(u)).close();
      await rs.drain<void>();
      http.close();
      return rs.statusCode;
    }

    test(
      'the browser returns the code, PKCE matches, a foreign answer is refused',
      () async {
        late Uri asked;
        final refresh = await DesktopGoogleAuth.signIn(
          client,
          tokenEndpoint: endpoint(),
          open: (u) async {
            asked = u;
            final back = Uri.parse(u.queryParameters['redirect_uri']!);
            expect(
              await visit(
                back.replace(
                  queryParameters: {'code': 'evil', 'state': 'other'},
                ),
              ),
              404,
            );
            unawaited(
              visit(
                back.replace(
                  queryParameters: {
                    'code': 'c&1',
                    'state': u.queryParameters['state'],
                  },
                ),
              ),
            );
            return true;
          },
        );
        expect(refresh, 'ref');
        expect(asked.queryParameters['scope'], driveFileScope);
        expect(forms.single['code'], 'c&1');
        expect(
          base64Url
              .encode(
                sha256
                    .convert(ascii.encode(forms.single['code_verifier']!))
                    .bytes,
              )
              .replaceAll('=', ''),
          asked.queryParameters['code_challenge'],
        );
      },
    );

    test('cancelled and expired sign-in', () async {
      await expectLater(
        DesktopGoogleAuth.signIn(
          client,
          cancel: Future.value(),
          open: (_) async => true,
        ),
        throwsA(
          isA<CloudException>().having(
            (e) => e.message,
            'message',
            contains('cancelled'),
          ),
        ),
      );
      final old = DesktopGoogleAuth(
        client: client,
        refreshToken: 'revoked',
        tokenEndpoint: endpoint(),
      );
      await expectLater(old.token(), throwsA(isA<CloudException>()));
    });
  });

  test('Google client file', () {
    final c = GoogleClient.parseFile(
      '{"installed":{"client_id":"i","client_secret":"s"}}',
    );
    expect((c.id, c.secret), ('i', 's'));
    expect(
      () => GoogleClient.parseFile('{"web":{"client_id":"i"}}'),
      throwsA(isA<CloudException>()),
    );
    expect(() => GoogleClient.parseFile('no'), throwsA(isA<CloudException>()));
  });

  testWidgets('project list: sync button and dialog, phone and computer', (
    t,
  ) async {
    final d = _Device(drive, 'A');
    addTearDown(t.view.reset);
    for (final size in const [Size(360, 640), Size(1280, 800)]) {
      t.view.physicalSize = size;
      t.view.devicePixelRatio = 1;
      await t.pumpWidget(
        MaterialApp(
          key: ValueKey(size),
          theme: buildTheme(GlassPalette.light),
          builder: (_, child) =>
              GlassScope(palette: GlassPalette.light, child: child!),
          home: ProjectsScreen(
            library: d.library,
            cloud: d.sync,
            onNew: () {},
            onImport: () {},
            onOpen: (_) {},
            onCycleTheme: () {},
          ),
        ),
      );
      await t.pump(const Duration(seconds: 1));
      await t.tap(find.byKey(const ValueKey('cloud')));
      await t.pump();
      await t.pump(const Duration(seconds: 1));
      expect(find.text('Choose client file…'), findsOneWidget);
      // no client file yet: nothing to sign in with
      expect(
        t
            .widget<GlassTextButton>(find.byKey(const ValueKey('cloudSignIn')))
            .onPressed,
        isNull,
      );
      expect(t.takeException(), isNull);
    }
  });
}
