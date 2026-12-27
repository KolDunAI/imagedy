import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'json_rpc.dart';

/// Largest single message accepted from a peer.
const maxAcpMessageBytes = 32 * 1024 * 1024;

/// Splits a byte stream into newline-delimited UTF-8 messages.
Stream<String> decodeLines(Stream<List<int>> bytes) async* {
  final buffer = BytesBuilder(copy: false);
  await for (final chunk in bytes) {
    var start = 0;
    for (var i = 0; i < chunk.length; i++) {
      if (chunk[i] != 10) continue;
      buffer.add(chunk.sublist(start, i));
      start = i + 1;
      final line = utf8.decode(buffer.takeBytes(), allowMalformed: true).trim();
      if (line.isNotEmpty) yield line;
    }
    if (start < chunk.length) buffer.add(chunk.sublist(start));
    if (buffer.length > maxAcpMessageBytes) {
      throw const FormatException('ACP message is too large');
    }
  }
  final rest = utf8.decode(buffer.takeBytes(), allowMalformed: true).trim();
  if (rest.isNotEmpty) yield rest;
}

/// Splits a command line into arguments: spaces separate, quotes group.
/// Backslashes are literal, so Windows paths can be pasted as they are.
List<String> splitCommandLine(String line) {
  final out = <String>[];
  final current = StringBuffer();
  String? quote;
  var started = false;
  for (final ch in line.trim().split('')) {
    if (quote != null) {
      if (ch == quote) {
        quote = null;
      } else {
        current.write(ch);
      }
    } else if (ch == '"' || ch == "'") {
      quote = ch;
      started = true;
    } else if (ch.trim().isEmpty) {
      if (started) out.add(current.toString());
      current.clear();
      started = false;
    } else {
      current.write(ch);
      started = true;
    }
  }
  if (started) out.add(current.toString());
  return out;
}

/// The agent runs as a child process and talks over stdin/stdout (the
/// standard ACP transport). Desktop only: phones cannot start processes.
class StdioTransport extends AcpTransport {
  StdioTransport._(this._process) {
    _lines = decodeLines(_process.stdout).asBroadcastStream();
    _process.stderr
        .transform(const Utf8Decoder(allowMalformed: true))
        .transform(const LineSplitter())
        .listen((line) {
          if (line.trim().isEmpty) return;
          _stderrTail.add(line.trim());
          if (_stderrTail.length > 6) _stderrTail.removeAt(0);
        }, onError: (_) {});
    // Writing to a process that has died must not become an unhandled error.
    _process.stdin.done.catchError((_) {});
  }

  static bool get isSupported =>
      Platform.isWindows || Platform.isLinux || Platform.isMacOS;

  static Future<StdioTransport> start(
    List<String> command, {
    String? workingDirectory,
    Map<String, String>? environment,
  }) async {
    if (command.isEmpty) throw ArgumentError('Agent command is empty');
    final process = await Process.start(
      command.first,
      command.sublist(1),
      workingDirectory: workingDirectory,
      environment: environment,
      // npx / claude-agent-acp are .cmd shims on Windows
      runInShell: Platform.isWindows,
    );
    return StdioTransport._(process);
  }

  final Process _process;
  late final Stream<String> _lines;
  final List<String> _stderrTail = [];

  @override
  Stream<String> get incoming => _lines;

  @override
  String? get closeReason =>
      _stderrTail.isEmpty ? null : _stderrTail.join('\n');

  @override
  void send(String message) {
    _process.stdin.add(utf8.encode('$message\n'));
  }

  @override
  Future<void> close() async {
    try {
      await _process.stdin.close().timeout(const Duration(seconds: 1));
    } catch (_) {}
    await _process.exitCode.timeout(
      const Duration(seconds: 2),
      onTimeout: () async {
        if (Platform.isWindows) {
          // the shim's child (node) outlives a plain kill
          await Process.run('taskkill', [
            '/pid',
            '${_process.pid}',
            '/T',
            '/F',
          ]);
        } else {
          _process.kill();
        }
        return -1;
      },
    );
  }
}

/// ACP over WebSocket: one JSON-RPC message per text frame, the profile of
/// the ACP "Streamable HTTP & WebSocket" proposal. Works on phones.
class WebSocketTransport extends AcpTransport {
  WebSocketTransport._(this._socket) {
    _socket.pingInterval = const Duration(seconds: 20);
  }

  static Future<WebSocketTransport> connect(
    Uri url, {
    String? token,
    Duration timeout = const Duration(seconds: 12),
  }) async {
    if (url.scheme != 'ws' && url.scheme != 'wss') {
      throw FormatException('Address must start with ws:// or wss://', '$url');
    }
    final socket = await WebSocket.connect(
      '$url',
      headers: {
        if (token != null && token.isNotEmpty) 'Authorization': 'Bearer $token',
      },
    ).timeout(timeout);
    return WebSocketTransport._(socket);
  }

  /// Wraps an accepted server-side socket (used by the desktop bridge).
  factory WebSocketTransport.fromSocket(WebSocket socket) =>
      WebSocketTransport._(socket);

  final WebSocket _socket;

  @override
  late final Stream<String> incoming = _socket
      .where((frame) => frame is String)
      .cast<String>();

  @override
  String? get closeReason {
    final reason = _socket.closeReason;
    if (reason != null && reason.isNotEmpty) return reason;
    final code = _socket.closeCode;
    return code == null || code == WebSocketStatus.normalClosure
        ? null
        : 'code $code';
  }

  @override
  void send(String message) => _socket.add(message);

  @override
  Future<void> close() async {
    await _socket
        .close(WebSocketStatus.normalClosure)
        .timeout(const Duration(seconds: 2), onTimeout: () {});
  }
}
