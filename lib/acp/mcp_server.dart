import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'json_rpc.dart';

/// Result of one tool call: MCP content blocks.
class McpToolResult {
  McpToolResult(this.content, {this.isError = false});
  McpToolResult.text(String text, {this.isError = false})
    : content = [
        {'type': 'text', 'text': text},
      ];
  McpToolResult.json(Object? value)
    : content = [
        {'type': 'text', 'text': jsonEncode(value)},
      ],
      isError = false;

  final List<Map<String, dynamic>> content;
  final bool isError;
}

/// Wrong arguments or a state that does not allow the call. The text goes to
/// the model, so it says what to do instead.
class McpToolError implements Exception {
  const McpToolError(this.message);
  final String message;
  @override
  String toString() => message;
}

class McpTool {
  const McpTool({
    required this.name,
    required this.title,
    required this.description,
    required this.run,
    this.properties = const {},
    this.required = const [],
    this.readOnly = false,
  });

  final String name;
  final String title;
  final String description;
  final Map<String, dynamic> properties;
  final List<String> required;
  final bool readOnly;
  final Future<McpToolResult> Function(Map<String, dynamic> args) run;

  Map<String, dynamic> get inputSchema => {
    'type': 'object',
    'properties': properties,
    if (required.isNotEmpty) 'required': required,
    'additionalProperties': false,
  };

  Map<String, dynamic> toJson() => {
    'name': name,
    'title': title,
    'description': description,
    'inputSchema': inputSchema,
    'annotations': {
      'title': title,
      'readOnlyHint': readOnly,
      'openWorldHint': false,
    },
  };
}

/// Transport-independent MCP server with tools only. Speaks the stateless
/// 2026-07-28 revision and the older `initialize`-based ones.
class McpToolServer {
  McpToolServer({
    required this.name,
    required this.version,
    required this.instructions,
    required List<McpTool> tools,
  }) : tools = {for (final t in tools) t.name: t};

  static const modernVersion = '2026-07-28';
  static const legacyVersions = ['2025-11-25', '2025-06-18', '2025-03-26'];
  static const _versionKey = 'io.modelcontextprotocol/protocolVersion';
  static const _serverInfoKey = 'io.modelcontextprotocol/serverInfo';

  final String name;
  final String version;
  final String instructions;
  final Map<String, McpTool> tools;

  /// Told the title of every tool that starts.
  void Function(McpTool tool)? onCall;

  /// Calls change one document, so they run strictly one after another.
  Future<void> _queue = Future.value();

  Map<String, dynamic> get _info => {'name': name, 'version': version};

  static String? modernVersionOf(Map<String, dynamic> params) {
    final meta = params['_meta'];
    final v = meta is Map ? meta[_versionKey] : null;
    return v is String ? v : null;
  }

  Future<Map<String, dynamic>> handle(
    String method,
    Map<String, dynamic> params,
  ) async {
    final requested = modernVersionOf(params);
    if (requested != null && requested != modernVersion) {
      throw RpcError(-32022, 'Unsupported protocol version', {
        'supported': const [modernVersion, ...legacyVersions],
        'requested': requested,
      });
    }
    final modern = requested != null;
    Map<String, dynamic> cacheable(Map<String, dynamic> r) => {
      if (modern) 'resultType': 'complete',
      ...r,
      if (modern) 'ttlMs': 0,
      if (modern) 'cacheScope': 'private',
    };
    switch (method) {
      case 'server/discover':
        return {
          'resultType': 'complete',
          'supportedVersions': const [modernVersion, ...legacyVersions],
          'capabilities': {'tools': <String, dynamic>{}},
          '_meta': {_serverInfoKey: _info},
          'instructions': instructions,
          'ttlMs': 0,
          'cacheScope': 'private',
        };
      case 'initialize':
        final want = params['protocolVersion'];
        return {
          'protocolVersion': legacyVersions.contains(want)
              ? want
              : legacyVersions.first,
          'capabilities': {'tools': <String, dynamic>{}},
          'serverInfo': _info,
          'instructions': instructions,
        };
      case 'ping':
        return {};
      case 'tools/list':
        return cacheable({
          'tools': [for (final t in tools.values) t.toJson()],
        });
      case 'tools/call':
        final tool = tools[params['name']];
        if (tool == null) {
          throw RpcError(
            RpcError.invalidParams,
            'Unknown tool: ${params['name']}',
          );
        }
        final args = params['arguments'];
        final result = await callTool(
          tool,
          args is Map<String, dynamic> ? args : const {},
        );
        return {
          if (modern) 'resultType': 'complete',
          'content': result.content,
          'isError': result.isError,
        };
    }
    throw RpcError(RpcError.methodNotFound, 'Method not found: $method');
  }

  /// Runs [tool] after the calls before it; errors become its answer.
  Future<McpToolResult> callTool(McpTool tool, Map<String, dynamic> args) {
    final done = Completer<McpToolResult>();
    _queue = _queue.then((_) async {
      try {
        for (final key in tool.required) {
          if (args[key] == null) throw McpToolError('Missing "$key".');
        }
        for (final key in args.keys) {
          if (!tool.properties.containsKey(key)) {
            throw McpToolError(
              'Unknown argument "$key". Allowed: '
              '${tool.properties.keys.join(', ')}.',
            );
          }
        }
        onCall?.call(tool);
        done.complete(await tool.run(args));
      } on McpToolError catch (e) {
        done.complete(McpToolResult.text(e.message, isError: true));
      } catch (e) {
        done.complete(
          McpToolResult.text('${tool.name} failed: $e', isError: true),
        );
      }
    });
    return done.future;
  }
}

/// Serves an [McpToolServer] as Streamable HTTP on the loopback interface,
/// for agents that run on this computer. Every request needs the token.
class McpHttpEndpoint {
  McpHttpEndpoint._(this._http, this._server, this.token);

  /// [port] 0 or a busy one: the system picks a free port.
  static Future<McpHttpEndpoint> start(
    McpToolServer server, {
    int port = 0,
    String? token,
  }) async {
    HttpServer http;
    try {
      http = await HttpServer.bind(InternetAddress.loopbackIPv4, port);
    } on SocketException {
      if (port == 0) rethrow;
      http = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    }
    final endpoint = McpHttpEndpoint._(http, server, token ?? randomToken());
    http.listen(endpoint._serve, onError: (_) {});
    return endpoint;
  }

  final HttpServer _http;
  final McpToolServer _server;
  final String token;

  Uri get url => Uri.parse('http://127.0.0.1:${_http.port}/mcp');

  Map<String, String> get headers => {'Authorization': 'Bearer $token'};

  Future<void> close() => _http.close(force: true);

  Future<void> _serve(HttpRequest request) async {
    try {
      await _answer(request);
    } catch (_) {
      try {
        request.response.statusCode = HttpStatus.internalServerError;
        await request.response.close();
      } catch (_) {}
    }
  }

  Future<void> _answer(HttpRequest request) async {
    final response = request.response;
    Future<void> status(int code) {
      response.statusCode = code;
      return response.close();
    }

    if (request.uri.path != '/mcp') return status(HttpStatus.notFound);
    // Browsers always send Origin; no web page may talk to the editor.
    if (request.headers.value('origin') != null) {
      return status(HttpStatus.forbidden);
    }
    if (!constantTimeEquals(
      request.headers.value('authorization') ?? '',
      'Bearer $token',
    )) {
      return status(HttpStatus.unauthorized);
    }
    if (request.method != 'POST') return status(HttpStatus.methodNotAllowed);

    final bytes = BytesBuilder(copy: false);
    await for (final chunk in request) {
      bytes.add(chunk);
      if (bytes.length > 32 * 1024 * 1024) {
        return status(HttpStatus.requestEntityTooLarge);
      }
    }
    Future<void> reply(int code, Map<String, dynamic> body) {
      response
        ..statusCode = code
        ..headers.contentType = ContentType.json
        ..add(utf8.encode(jsonEncode({'jsonrpc': '2.0', ...body})));
      return response.close();
    }

    final Object? message;
    try {
      message = jsonDecode(utf8.decode(bytes.takeBytes()));
    } on FormatException {
      return reply(HttpStatus.badRequest, {
        'id': null,
        'error': const RpcError(RpcError.parseError, 'Parse error').toJson(),
      });
    }
    if (message is! Map<String, dynamic> || message['method'] is! String) {
      return reply(HttpStatus.badRequest, {
        'id': null,
        'error': const RpcError(
          RpcError.invalidRequest,
          'Invalid request',
        ).toJson(),
      });
    }
    final id = message['id'];
    if (id == null) return status(HttpStatus.accepted);
    final method = message['method'] as String;
    final rawParams = message['params'];
    final params = rawParams is Map<String, dynamic>
        ? rawParams
        : const <String, dynamic>{};
    final version = McpToolServer.modernVersionOf(params);
    if (version != null) {
      final mismatch = _headerMismatch(
        request.headers,
        version,
        method,
        params,
      );
      if (mismatch != null) {
        return reply(HttpStatus.badRequest, {
          'id': id,
          'error': RpcError(-32020, 'Header mismatch: $mismatch').toJson(),
        });
      }
    }
    try {
      final result = await _server.handle(method, params);
      return await reply(HttpStatus.ok, {'id': id, 'result': result});
    } on RpcError catch (e) {
      final code = switch (e.code) {
        _ when version == null => HttpStatus.ok,
        RpcError.methodNotFound => HttpStatus.notFound,
        -32022 => HttpStatus.badRequest,
        _ => HttpStatus.ok,
      };
      return reply(code, {'id': id, 'error': e.toJson()});
    }
  }

  static String? _headerMismatch(
    HttpHeaders headers,
    String version,
    String method,
    Map<String, dynamic> params,
  ) {
    if (headers.value('mcp-protocol-version') != version) {
      return 'MCP-Protocol-Version';
    }
    if (headers.value('mcp-method') != method) return 'Mcp-Method';
    if (method == 'tools/call') {
      var name = headers.value('mcp-name') ?? '';
      if (name.startsWith('=?base64?') && name.endsWith('?=')) {
        name = utf8.decode(
          base64Decode(name.substring(9, name.length - 2)),
          allowMalformed: true,
        );
      }
      if (name != params['name']) return 'Mcp-Name';
    }
    return null;
  }
}

String randomToken([int bytes = 24]) {
  final random = Random.secure();
  return base64UrlEncode([for (var i = 0; i < bytes; i++) random.nextInt(256)])
      .replaceAll('=', '');
}

bool constantTimeEquals(String a, String b) {
  final x = utf8.encode(a), y = utf8.encode(b);
  var diff = x.length ^ y.length;
  for (var i = 0; i < x.length; i++) {
    diff |= x[i] ^ (y.isEmpty ? 0 : y[i % y.length]);
  }
  return diff == 0;
}
