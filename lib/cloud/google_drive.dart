import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'cloud_store.dart';
import 'google_auth.dart';

/// The folder with projects in Google Drive (Drive API v3).
class GoogleDriveStore implements CloudStore {
  GoogleDriveStore(
    this.auth, {
    this.folder = 'Multiedy',
    String? base,
    this.retryDelay = const Duration(seconds: 1),
  }) : _base = base ?? 'https://www.googleapis.com';

  final GoogleAuth auth;
  final String folder;
  final Duration retryDelay;
  final String _base;
  final _http = HttpClient()..connectionTimeout = const Duration(seconds: 15);

  static const _folderMime = 'application/vnd.google-apps.folder';
  static const _fields = 'id,name,md5Checksum,modifiedTime,size';

  /// Folders with our name, oldest first. There can be two when two devices
  /// connected at once: all are read, the first one is written to.
  List<String> _folders = const [];

  Uri _uri(String path, Map<String, String> q) =>
      Uri.parse('$_base$path').replace(queryParameters: q);

  Future<(HttpClientResponse, Uint8List)> _send(
    String method,
    Uri uri, {
    Map<String, String> headers = const {},
    List<int>? body,
  }) async {
    var renewed = false;
    for (var attempt = 0; ; attempt++) {
      final token = await auth.token(renew: renewed);
      final (rs, bytes) = await _once(method, uri, token, headers, body);
      final code = rs.statusCode;
      if (code < 400) return (rs, bytes);
      if (code == 401 && !renewed) {
        renewed = true;
        continue;
      }
      final reason = _reason(bytes);
      final busy =
          code == 429 ||
          code >= 500 ||
          reason == 'rateLimitExceeded' ||
          reason == 'userRateLimitExceeded';
      if (busy && attempt < 3) {
        await Future<void>.delayed(retryDelay * (1 << attempt));
        continue;
      }
      if (code == 404) throw const _NotFound();
      throw CloudException(switch (reason) {
        'storageQuotaExceeded' => 'Google Drive is full',
        'accessNotConfigured' || 'SERVICE_DISABLED' =>
          'The Google Drive API is off in the Google Cloud project',
        _ when code == 401 || reason == 'insufficientPermissions' =>
          'Sign in to Google again',
        _ => 'Google Drive answered $code${reason == null ? '' : ' ($reason)'}',
      });
    }
  }

  Future<(HttpClientResponse, Uint8List)> _once(
    String method,
    Uri uri,
    String token,
    Map<String, String> headers,
    List<int>? body,
  ) async {
    try {
      final rq = await _http.openUrl(method, uri);
      rq.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
      headers.forEach(rq.headers.set);
      if (body != null) {
        rq.contentLength = body.length;
        rq.add(body);
      }
      // a big project takes a while over a mobile network
      final rs = await rq.close().timeout(const Duration(minutes: 15));
      final b = await rs
          .timeout(const Duration(seconds: 60))
          .fold<BytesBuilder>(BytesBuilder(copy: false), (b, d) => b..add(d));
      return (rs, b.takeBytes());
    } on TimeoutException {
      throw const CloudException('Google Drive did not answer in time');
    } on IOException {
      throw const CloudException('No connection to Google Drive');
    }
  }

  static String? _reason(Uint8List body) {
    try {
      final e = (jsonDecode(utf8.decode(body)) as Map)['error'] as Map;
      return ((e['errors'] as List?)?.firstOrNull as Map?)?['reason']
              as String? ??
          e['status'] as String?;
    } on Object {
      return null;
    }
  }

  Future<Map<String, Object?>> _json(
    String method,
    Uri uri, {
    Object? body,
  }) async {
    final (_, bytes) = await _send(
      method,
      uri,
      headers: {
        if (body != null) 'Content-Type': 'application/json; charset=utf-8',
      },
      body: body == null ? null : utf8.encode(jsonEncode(body)),
    );
    return (jsonDecode(utf8.decode(bytes)) as Map).cast<String, Object?>();
  }

  Future<List<Map<String, Object?>>> _query(String q, {String? orderBy}) async {
    final out = <Map<String, Object?>>[];
    String? page;
    do {
      final j = await _json(
        'GET',
        _uri('/drive/v3/files', {
          'q': q,
          'fields': 'nextPageToken,files($_fields)',
          'pageSize': '1000',
          'orderBy': ?orderBy,
          'pageToken': ?page,
        }),
      );
      out.addAll([
        for (final f in j['files'] as List? ?? const [])
          (f as Map).cast<String, Object?>(),
      ]);
      page = j['nextPageToken'] as String?;
    } while (page != null);
    return out;
  }

  /// Address of the signed-in account, shown in the dialog.
  Future<String?> email() async {
    final j = await _json(
      'GET',
      _uri('/drive/v3/about', {'fields': 'user(emailAddress)'}),
    );
    return (j['user'] as Map?)?['emailAddress'] as String?;
  }

  @override
  Future<bool> ensureFolder() async {
    final name = folder.replaceAll(r'\', r'\\').replaceAll("'", r"\'");
    final found = await _query(
      "mimeType='$_folderMime' and name='$name' and trashed=false",
      orderBy: 'createdTime',
    );
    if (found.isNotEmpty) {
      _folders = [for (final f in found) f['id'] as String];
      return false;
    }
    final j = await _json(
      'POST',
      _uri('/drive/v3/files', {'fields': 'id'}),
      body: {'name': folder, 'mimeType': _folderMime},
    );
    _folders = [j['id'] as String];
    return true;
  }

  @override
  Future<List<RemoteFile>> list() async {
    final parents = _folders.map((id) => "'$id' in parents").join(' or ');
    return [
      for (final f in await _query('($parents) and trashed=false'))
        if ('${f['name']}'.toLowerCase().endsWith(projectFileExtension))
          _file(f),
    ];
  }

  static RemoteFile _file(Map<String, Object?> f) => RemoteFile(
    f['name'] as String,
    f['md5Checksum'] as String? ?? '',
    DateTime.tryParse('${f['modifiedTime']}') ??
        DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
    int.tryParse('${f['size']}') ?? 0,
    id: f['id'] as String,
  );

  @override
  Future<Uint8List> download(RemoteFile f) async {
    try {
      final (_, bytes) = await _send(
        'GET',
        _uri('/drive/v3/files/${f.id}', {'alt': 'media'}),
      );
      return bytes;
    } on _NotFound {
      throw CloudException(
        '${f.name} disappeared from Google Drive during the sync',
      );
    }
  }

  /// Resumable upload: a simple one is limited to 5 MB.
  @override
  Future<RemoteFile> upload(
    String name,
    List<int> bytes, {
    RemoteFile? replace,
  }) async {
    try {
      final path = replace == null
          ? '/upload/drive/v3/files'
          : '/upload/drive/v3/files/${replace.id}';
      final (start, _) = await _send(
        replace == null ? 'POST' : 'PATCH',
        _uri(path, {'uploadType': 'resumable', 'fields': _fields}),
        headers: {
          'Content-Type': 'application/json; charset=utf-8',
          'X-Upload-Content-Type': 'application/octet-stream',
          'X-Upload-Content-Length': '${bytes.length}',
        },
        body: utf8.encode(
          jsonEncode({
            if (replace == null) ...{
              'name': name,
              'parents': [_folders.first],
            },
          }),
        ),
      );
      final to = start.headers.value(HttpHeaders.locationHeader);
      if (to == null)
        throw const CloudException('Google Drive did not accept the upload');
      final (_, body) = await _send(
        'PUT',
        Uri.parse(to),
        headers: {'Content-Type': 'application/octet-stream'},
        body: bytes,
      );
      final r = _file(
        (jsonDecode(utf8.decode(body)) as Map).cast<String, Object?>(),
      );
      if (r.etag != '${md5.convert(bytes)}')
        throw CloudException(
          '$name was damaged on the way, it will be sent again',
        );
      return r;
    } on _NotFound {
      throw CloudException(
        '$name disappeared from Google Drive during the upload',
      );
    }
  }

  /// To the bin of the Drive, where the project can be restored for 30 days.
  @override
  Future<void> delete(RemoteFile f) async {
    try {
      await _json(
        'PATCH',
        _uri('/drive/v3/files/${f.id}', {'fields': 'id'}),
        body: {'trashed': true},
      );
    } on _NotFound {
      // already gone
    }
  }

  @override
  void close() => _http.close(force: true);
}

class _NotFound extends CloudException {
  const _NotFound() : super('Not found in Google Drive');
}
