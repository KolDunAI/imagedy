import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import 'cloud_store.dart';

/// Access only to files the app itself created: it does not see the rest of
/// the Drive, and Google asks for no app review.
const driveFileScope = 'https://www.googleapis.com/auth/drive.file';

/// OAuth client of the "Desktop app" type from Google Cloud. The repository is
/// public, so the client is not in the code: it is given to the build
/// (--dart-define) or picked as a file in the Google Drive dialog.
class GoogleClient {
  const GoogleClient(this.id, this.secret);
  final String id;
  final String secret;

  static const _id = String.fromEnvironment('GOOGLE_CLIENT_ID');
  static const _secret = String.fromEnvironment('GOOGLE_CLIENT_SECRET');
  static GoogleClient? get builtIn =>
      _id.isEmpty ? null : const GoogleClient(_id, _secret);

  Map<String, Object?> toJson() => {'id': id, 'secret': secret};

  static GoogleClient? fromJson(Object? j) {
    if (j is! Map || j['id'] is! String) return null;
    return GoogleClient(j['id'] as String, j['secret'] as String? ?? '');
  }

  /// The client_secret_….json file that Google Cloud gives out.
  static GoogleClient parseFile(String text) {
    Object? j;
    try {
      j = jsonDecode(text);
    } on FormatException {
      throw const CloudException('This is not a Google client file (JSON)');
    }
    final c = j is Map ? j['installed'] : null;
    if (c is! Map || c['client_id'] is! String) {
      throw const CloudException(
        'A client of the "Desktop app" type is needed',
      );
    }
    return GoogleClient(
      c['client_id'] as String,
      c['client_secret'] as String? ?? '',
    );
  }
}

/// Source of access tokens for Google Drive.
abstract class GoogleAuth {
  /// A token without asking the user. [renew]: the last one was refused.
  Future<String> token({bool renew = false});
}

/// Android: sign-in through Google Play services. Google knows the client by
/// the package name and the signature of the app.
class AndroidGoogleAuth implements GoogleAuth {
  static const _channel = MethodChannel('multiedy/google');
  String? _last;

  /// Sign-in with the account picker and the consent screen.
  Future<void> signIn() async => _last = await _ask({'interactive': true});

  @override
  Future<String> token({bool renew = false}) async =>
      _last = await _ask({'interactive': false, if (renew) 'stale': _last});

  Future<String> _ask(Map<String, Object?> args) async {
    try {
      return (await _channel.invokeMethod<String>('token', args))!;
    } on PlatformException catch (e) {
      throw CloudException(switch (e.code) {
        'consent' => 'Sign in to Google again',
        'cancelled' => 'Sign-in cancelled',
        // DEVELOPER_ERROR: no client with this signature in Google Cloud
        'developer' => 'Google does not know this app: check the package and SHA-1 of the Android client in Google Cloud',
        'network' => 'No connection to Google',
        _ => 'Google sign-in failed: ${e.message ?? e.code}',
      });
    } on MissingPluginException {
      throw const CloudException('Google sign-in does not work on this device');
    }
  }
}

/// Computers: sign-in in the browser, the answer comes to 127.0.0.1
/// (OAuth 2.0 for desktop apps, PKCE).
class DesktopGoogleAuth implements GoogleAuth {
  DesktopGoogleAuth({
    required this.client,
    required this.refreshToken,
    Uri? tokenEndpoint,
  }) : _tokenUri = tokenEndpoint ?? _google;

  static final _google = Uri.parse('https://oauth2.googleapis.com/token');

  final GoogleClient client;
  final String refreshToken;
  final Uri _tokenUri;
  String? _access;
  DateTime _until = DateTime(0);

  @override
  Future<String> token({bool renew = false}) async {
    if (!renew && _access != null && DateTime.now().isBefore(_until))
      return _access!;
    final j = await _post(_tokenUri, {
      'grant_type': 'refresh_token',
      'refresh_token': refreshToken,
      'client_id': client.id,
      if (client.secret.isNotEmpty) 'client_secret': client.secret,
    });
    _until = DateTime.now().add(
      Duration(seconds: ((j['expires_in'] as num?)?.toInt() ?? 3600) - 60),
    );
    return _access = j['access_token'] as String;
  }

  /// Sign-in in the browser. Returns the refresh token. [cancel] ends the wait.
  static Future<String> signIn(
    GoogleClient client, {
    Future<void>? cancel,
    Future<bool> Function(Uri)? open,
    Uri? tokenEndpoint,
    Duration timeout = const Duration(minutes: 5),
  }) async {
    final rnd = Random.secure();
    String random() => base64Url
        .encode(List.generate(48, (_) => rnd.nextInt(256)))
        .replaceAll('=', '');
    final verifier = random(), state = random();
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    try {
      final redirect = 'http://127.0.0.1:${server.port}';
      final answer = _waitAnswer(server, state);
      final opened =
          await (open ??
              (u) => launchUrl(u, mode: LaunchMode.externalApplication))(
            Uri.https('accounts.google.com', '/o/oauth2/v2/auth', {
              'client_id': client.id,
              'redirect_uri': redirect,
              'response_type': 'code',
              'scope': driveFileScope,
              'state': state,
              'code_challenge': base64Url
                  .encode(sha256.convert(ascii.encode(verifier)).bytes)
                  .replaceAll('=', ''),
              'code_challenge_method': 'S256',
              'access_type': 'offline',
              'prompt': 'consent select_account',
            }),
          );
      if (!opened) throw const CloudException('Could not open the browser');
      final q =
          await Future.any([
            answer,
            if (cancel != null)
              cancel.then(
                (_) => throw const CloudException('Sign-in cancelled'),
              ),
          ]).timeout(
            timeout,
            onTimeout: () =>
                throw const CloudException('Sign-in was not finished in time'),
          );
      final code = q['code'];
      if (code == null) {
        throw CloudException(
          q['error'] == 'access_denied'
              ? 'Sign-in cancelled'
              : 'Google refused the sign-in: ${q['error']}',
        );
      }
      final j = await _post(tokenEndpoint ?? _google, {
        'grant_type': 'authorization_code',
        'code': code,
        'code_verifier': verifier,
        'redirect_uri': redirect,
        'client_id': client.id,
        if (client.secret.isNotEmpty) 'client_secret': client.secret,
      });
      if (!'${j['scope']}'.split(' ').contains(driveFileScope)) {
        throw const CloudException(
          'No access to Google Drive: allow it on the sign-in page',
        );
      }
      final refresh = j['refresh_token'];
      if (refresh is! String)
        throw const CloudException(
          'Google gave no lasting access, sign in again',
        );
      return refresh;
    } finally {
      await server.close(force: true);
    }
  }

  static Future<Map<String, String>> _waitAnswer(
    HttpServer server,
    String state,
  ) {
    final done = Completer<Map<String, String>>();
    server.listen((rq) async {
      final q = rq.uri.queryParameters;
      // requests of others (favicon, another page) are not the answer
      final ours =
          q['state'] == state &&
          (q.containsKey('code') || q.containsKey('error'));
      rq.response.statusCode = ours ? 200 : 404;
      rq.response.headers.contentType = ContentType.html;
      if (ours) {
        rq.response.write(
          '<!doctype html><meta charset="utf-8"><title>Multiedy</title>'
          '<body style="font:18px system-ui;text-align:center;padding:20vh 24px;background:#1E4E8C;color:#fff">'
          '${q.containsKey('code') ? 'Done. Go back to Multiedy.' : 'Sign-in cancelled. Go back to Multiedy.'}',
        );
      }
      await rq.response.close();
      if (ours && !done.isCompleted) done.complete(q);
    });
    return done.future;
  }

  static Future<Map<String, Object?>> _post(
    Uri uri,
    Map<String, String> form,
  ) async {
    final http = HttpClient()..connectionTimeout = const Duration(seconds: 15);
    try {
      final rq = await http.postUrl(uri);
      rq.headers.contentType = ContentType(
        'application',
        'x-www-form-urlencoded',
      );
      rq.add(utf8.encode(Uri(queryParameters: form).query));
      final rs = await rq.close().timeout(const Duration(seconds: 30));
      final text = await utf8
          .decodeStream(rs)
          .timeout(const Duration(seconds: 30));
      Object? j;
      try {
        j = jsonDecode(text);
      } on FormatException {
        j = null;
      }
      if (rs.statusCode == 200 && j is Map && j['access_token'] is String)
        return j.cast<String, Object?>();
      final error = j is Map ? j['error'] : null;
      throw CloudException(switch (error) {
        'invalid_grant' => 'The Google sign-in has expired, sign in again',
        'invalid_client' || 'unauthorized_client' =>
          'Google refused the client file, choose it again',
        _ =>
          'Google answered ${rs.statusCode}${error == null ? '' : ' ($error)'} to the sign-in',
      });
    } on TimeoutException {
      throw const CloudException('Google did not answer in time');
    } on IOException {
      throw const CloudException('No connection to Google');
    } finally {
      http.close(force: true);
    }
  }
}
