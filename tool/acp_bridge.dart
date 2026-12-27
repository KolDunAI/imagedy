// Lets Multiedy on a phone use an ACP agent that runs on this computer.
//
//   dart run tool/acp_bridge.dart [options] -- <agent command>
//
// Without a command it starts the Claude agent. It prints the address and the
// token to enter in Multiedy (Agent > Add agent > Network).
//
// Every WebSocket connection gets its own agent process; messages pass
// through unchanged except for `cwd`, which is a path on this computer that
// the phone cannot know.
//
// Options:
//   --port <n>    port to listen on (default 8765)
//   --dir <path>  working folder of the agent (default ./multiedy-agent)
//   --token <t>   fixed token (default: created once, kept in the folder)
//   --local       accept connections from this computer only
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:multiedy/acp/mcp_server.dart'
    show constantTimeEquals, randomToken;
import 'package:multiedy/acp/transports.dart';

Future<void> main(List<String> arguments) async {
  final split = arguments.indexOf('--');
  final options = split < 0 ? arguments : arguments.sublist(0, split);
  final command = split < 0 || split == arguments.length - 1
      ? ['npx', '-y', '@agentclientprotocol/claude-agent-acp']
      : arguments.sublist(split + 1);

  String? option(String name) {
    final i = options.indexOf(name);
    return i < 0 || i + 1 >= options.length ? null : options[i + 1];
  }

  final port = int.tryParse(option('--port') ?? '') ?? 8765;
  final dir = Directory(option('--dir') ?? 'multiedy-agent').absolute;
  await dir.create(recursive: true);
  final token = option('--token') ?? await _savedToken(dir);

  final server = await HttpServer.bind(
    options.contains('--local')
        ? InternetAddress.loopbackIPv4
        : InternetAddress.anyIPv4,
    port,
  );
  stdout.writeln('Agent: ${command.join(' ')}');
  stdout.writeln('Folder: ${dir.path}');
  stdout.writeln('\nIn Multiedy open Agent > Add agent > Network and enter:');
  if (options.contains('--local')) {
    stdout.writeln('  Address  ws://127.0.0.1:$port/acp');
  } else {
    for (final n in await NetworkInterface.list(
      type: InternetAddressType.IPv4,
    )) {
      for (final a in n.addresses) {
        stdout.writeln('  Address  ws://${a.address}:$port/acp   (${n.name})');
      }
    }
  }
  stdout.writeln('  Token    $token');
  stdout.writeln(
    '\nAnyone with the token can use the agent on this computer. '
    'Use it only in a network you trust. Ctrl+C stops the bridge.',
  );

  await for (final request in server) {
    unawaited(
      _accept(request, token, command, dir.path).catchError((Object e) {
        stderr.writeln('Connection failed: $e');
      }),
    );
  }
}

Future<String> _savedToken(Directory dir) async {
  final file = File('${dir.path}${Platform.pathSeparator}.bridge-token');
  if (await file.exists()) {
    final saved = (await file.readAsString()).trim();
    if (saved.length >= 16) return saved;
  }
  final token = randomToken(12);
  await file.writeAsString(token);
  return token;
}

Future<void> _accept(
  HttpRequest request,
  String token,
  List<String> command,
  String cwd,
) async {
  Future<void> refuse(int code) {
    request.response.statusCode = code;
    return request.response.close();
  }

  if (request.uri.path != '/acp') return refuse(HttpStatus.notFound);
  // A web page in the browser must not reach the agent.
  if (request.headers.value('origin') != null) {
    return refuse(HttpStatus.forbidden);
  }
  if (!constantTimeEquals(
    request.headers.value('authorization') ?? '',
    'Bearer $token',
  )) {
    stderr.writeln('Refused: wrong token');
    return refuse(HttpStatus.unauthorized);
  }
  if (!WebSocketTransformer.isUpgradeRequest(request)) {
    return refuse(HttpStatus.upgradeRequired);
  }
  request.response.headers.set('Acp-Connection-Id', randomToken(12));
  final socket = await WebSocketTransformer.upgrade(request);
  stdout.writeln('Connected');

  final StdioTransport agent;
  try {
    agent = await StdioTransport.start(command, workingDirectory: cwd);
  } catch (e) {
    stderr.writeln('Could not start the agent: $e');
    await socket.close(
      WebSocketStatus.internalServerError,
      'Could not start the agent',
    );
    return;
  }
  agent.incoming.listen(
    socket.add,
    onError: (_) => socket.close(WebSocketStatus.internalServerError),
    onDone: () {
      final reason = agent.closeReason;
      if (reason != null) stderr.writeln(reason);
      // the protocol limits a close reason to 123 bytes
      socket.close(WebSocketStatus.goingAway, 'The agent stopped');
    },
  );
  await for (final frame in socket) {
    if (frame is String) agent.send(withWorkingDirectory(frame, cwd));
  }
  stdout.writeln('Disconnected');
  await agent.close();
}

/// Replaces `params.cwd` of the session methods with [cwd].
String withWorkingDirectory(String message, String cwd) {
  if (!message.contains('"cwd"')) return message;
  try {
    final m = jsonDecode(message);
    if (m is Map &&
        '${m['method']}'.startsWith('session/') &&
        m['params'] is Map &&
        (m['params'] as Map).containsKey('cwd')) {
      (m['params'] as Map)['cwd'] = cwd;
      return jsonEncode(m);
    }
  } on FormatException {
    // the agent answers malformed messages itself
  }
  return message;
}
