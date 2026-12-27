/// Controls the running Multiedy from a terminal.
///
///   dart run tool/multiedy_ctl.dart tools
///   dart run tool/multiedy_ctl.dart call view_canvas '{"max_size":1024}'
///   dart run tool/multiedy_ctl.dart call select_object @args.json
///   dart run tool/multiedy_ctl.dart run steps.json
///
/// "Claude control" must be on in the app (or start it with --control).
/// steps.json is a list of {"tool": …, "args": {…}}; it stops at the first
/// error. Images in an answer are written to --out (default: the temp folder) and
/// their paths printed. On Windows shells use @file, which avoids quoting.
///
/// Phone: add --adb [serial]. Needs USB debugging.
library;

import 'dart:convert';
import 'dart:io';

Future<void> main(List<String> args) async {
  final rest = <String>[];
  String? connection, serial;
  var adb = false;
  var out = Directory.systemTemp.path;
  for (var i = 0; i < args.length; i++) {
    switch (args[i]) {
      case '--connection' when i + 1 < args.length:
        connection = args[++i];
      case '--out' when i + 1 < args.length:
        out = args[++i];
      case '--adb':
        adb = true;
        if (i + 1 < args.length &&
            !const ['tools', 'call', 'run'].contains(args[i + 1])) {
          serial = args[++i];
        }
      default:
        rest.add(args[i]);
    }
  }
  final command = rest.firstOrNull;
  if (command != 'tools' &&
      !(const ['call', 'run'].contains(command) && rest.length >= 2)) {
    _fail(
      'Usage: multiedy_ctl [--adb [serial]] [--connection file] [--out dir] '
      "tools | call <tool> ['{json}' | @file.json] | run <steps.json>",
      64,
    );
  }

  final Map<String, dynamic> target;
  try {
    target = jsonDecode(
      adb
          ? await _phoneConnection(serial)
          : await File(connection ?? _defaultConnection()).readAsString(),
    );
  } on FileSystemException catch (e) {
    _fail('${e.path} not found. Turn on "Claude control" in Multiedy.', 69);
  }
  final url = Uri.parse(target['url'] as String);
  if (adb) {
    await _adb(serial, ['forward', 'tcp:${url.port}', 'tcp:${url.port}']);
  }

  if (command == 'tools') {
    final result = await _rpc(url, target, 'tools/list', {});
    for (final tool in result['tools'] as List) {
      stdout.writeln('${tool['name']}: ${tool['description']}');
      stdout.writeln('  ${jsonEncode(tool['inputSchema']['properties'])}');
    }
    return;
  }
  if (command == 'run') {
    final steps = jsonDecode(await File(rest[1]).readAsString()) as List;
    for (final step in steps) {
      stdout.writeln('> ${step['tool']}');
      if (!await _call(url, target, out, step['tool'], step['args'] ?? {})) {
        exitCode = 1;
        return;
      }
    }
    return;
  }
  var json = rest.length > 2 ? rest[2] : '{}';
  if (json.startsWith('@')) json = await File(json.substring(1)).readAsString();
  if (!await _call(url, target, out, rest[1], jsonDecode(json))) exitCode = 1;
}

/// Runs one tool and prints the answer; false when the tool failed.
Future<bool> _call(
  Uri url,
  Map<String, dynamic> target,
  String out,
  String tool,
  Map<String, dynamic> args,
) async {
  final result = await _rpc(url, target, 'tools/call', {
    'name': tool,
    'arguments': args,
  });
  for (final block in result['content'] as List) {
    if (block['type'] == 'image') {
      final ext = '${block['mimeType']}'.endsWith('png') ? 'png' : 'jpg';
      final file = File(
        '$out${Platform.pathSeparator}multiedy_'
        '${DateTime.now().millisecondsSinceEpoch}.$ext',
      );
      await file.writeAsBytes(base64Decode(block['data'] as String));
      stdout.writeln('Image: ${file.path}');
    } else {
      stdout.writeln(block['text']);
    }
  }
  return result['isError'] != true;
}

Never _fail(String message, int code) {
  stderr.writeln(message);
  exit(code);
}

/// Where the desktop app writes control.json.
String _defaultConnection() {
  final env = Platform.environment;
  if (Platform.isWindows) {
    return '${env['APPDATA']}\\com.multiedy\\multiedy\\control.json';
  }
  if (Platform.isMacOS) {
    return '${env['HOME']}/Library/Application Support/com.multiedy.multiedy/'
        'control.json';
  }
  final data = env['XDG_DATA_HOME'] ?? '${env['HOME']}/.local/share';
  return '$data/com.multiedy.multiedy/control.json';
}

/// adb of the Android SDK in its usual place, or the one on the PATH.
String _adbPath() {
  final env = Platform.environment;
  final exe = Platform.isWindows ? 'adb.exe' : 'adb';
  for (final sdk in [
    env['ANDROID_HOME'],
    env['ANDROID_SDK_ROOT'],
    if (env['LOCALAPPDATA'] case final dir?) '$dir\\Android\\Sdk',
    if (env['HOME'] case final dir?) '$dir/Android/Sdk',
    if (env['HOME'] case final dir?) '$dir/Library/Android/sdk',
  ]) {
    if (sdk == null) continue;
    final file = File('$sdk/platform-tools/$exe');
    if (file.existsSync()) return file.path;
  }
  return exe;
}

Future<String> _adb(String? serial, List<String> args) async {
  final result = await Process.run(_adbPath(), [
    if (serial != null) ...['-s', serial],
    ...args,
  ]);
  if (result.exitCode != 0) _fail('adb: ${result.stderr}', 69);
  return result.stdout as String;
}

Future<String> _phoneConnection(String? serial) => _adb(serial, [
  'shell',
  'cat',
  '/sdcard/Android/data/com.multiedy.multiedy/files/control.json',
]);

Future<Map<String, dynamic>> _rpc(
  Uri url,
  Map<String, dynamic> target,
  String method,
  Map<String, dynamic> params,
) async {
  final client = HttpClient();
  try {
    final request = await client.postUrl(url);
    request.headers
      ..contentType = ContentType.json
      ..set('Authorization', 'Bearer ${target['token']}')
      ..set('Accept', 'application/json, text/event-stream');
    request.add(
      utf8.encode(
        jsonEncode({
          'jsonrpc': '2.0',
          'id': 1,
          'method': method,
          'params': params,
        }),
      ),
    );
    final response = await request.close();
    final body = await utf8.decodeStream(response);
    if (response.statusCode == HttpStatus.unauthorized) {
      _fail('The app refused the key. Turn Claude control off and on.', 77);
    }
    final message = jsonDecode(body) as Map<String, dynamic>;
    final error = message['error'];
    if (error != null) _fail('${error['message']}', 1);
    return message['result'] as Map<String, dynamic>;
  } on SocketException {
    _fail('Multiedy does not answer at $url. Is it running?', 69);
  } finally {
    client.close(force: true);
  }
}
