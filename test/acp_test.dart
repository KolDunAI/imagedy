import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:agent_client_protocol_chat/agent_client_protocol_chat.dart'
    hide RpcError;
import 'package:flutter_test/flutter_test.dart';
import 'package:multiedy/acp/agent_chat.dart';
import 'package:multiedy/acp/mcp_server.dart';

/// Two channels wired back to back.
class _Pipe extends MessageChannel {
  final _in = StreamController<String>();
  late _Pipe other;
  @override
  Stream<String> get incoming => _in.stream;
  @override
  void send(String message) {
    if (!other._in.isClosed) other._in.add(message);
  }

  @override
  Future<void> close() async {
    unawaited(_in.close());
    if (!other._in.isClosed) unawaited(other._in.close());
  }

  static (_Pipe, _Pipe) pair() {
    final a = _Pipe(), b = _Pipe();
    a.other = b;
    b.other = a;
    return (a, b);
  }
}

McpToolServer _server(List<String> log) => McpToolServer(
  name: 'multiedy',
  version: '1',
  instructions: 'test',
  tools: [
    McpTool(
      name: 'echo',
      title: 'Echo',
      description: '',
      properties: const {
        'text': {'type': 'string'},
      },
      required: const ['text'],
      run: (a) async {
        log.add('${a['text']}');
        return McpToolResult.text('got ${a['text']}');
      },
    ),
  ],
);

void main() {
  test('an agent of the chat edits through the queue of the editor', () async {
    final dir = Directory.systemTemp.createTempSync('agent_chat');
    addTearDown(() => dir.deleteSync(recursive: true));
    final log = <String>[];
    final server = _server(log);
    late RpcPeer agent;
    late Map<String, Object?> session;
    String? answer;
    final (client, far) = _Pipe.pair();
    agent = RpcPeer(
      far,
      onNotification: (_, _) {},
      onRequest: (method, params, _) async {
        switch (method) {
          case 'initialize':
            return {
              'protocolVersion': 1,
              'agentCapabilities': {
                'mcpCapabilities': {'http': true},
              },
            };
          case 'session/new':
            session = params;
            return {'sessionId': 's1'};
          case 'session/prompt':
            final mcp = (session['mcpServers']! as List).single as Map;
            answer = await _call(mcp, 'echo', {'text': 'from the agent'});
            agent.notify('session/update', {
              'sessionId': 's1',
              'update': {
                'sessionUpdate': 'agent_message_chunk',
                'content': {'type': 'text', 'text': 'Done'},
              },
            });
            return {'stopReason': 'end_turn'};
        }
        return <String, Object?>{};
      },
    );
    final chat = AgentChat(
      server: server,
      tools: server.tools.values,
      canvasPng: () async => Uint8List(0),
      store: MemoryAgentStore(),
      folder: dir,
      channelFactory: (_, _) async => client,
    );
    addTearDown(chat.dispose);

    // outside control is in the middle of a call: the agent has to wait
    final gate = Completer<void>();
    final outside = server.callTool(
      McpTool(
        name: 'slow',
        title: 'Slow',
        description: '',
        run: (_) async {
          await gate.future;
          log.add('from outside');
          return McpToolResult.text('ok');
        },
      ),
      const {},
    );
    await chat.system.connect();
    expect(chat.system.state, AgentState.ready, reason: chat.system.error);
    final turn = chat.system.send('do it');
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(log, isEmpty);
    gate.complete();
    await outside;
    await turn;
    expect(log, ['from outside', 'from the agent']);
    expect(answer, 'got from the agent');
    expect(chat.system.asks, isEmpty);
    expect(
      chat.system.items.whereType<MessageItem>().map((m) => m.text),
      contains('Done'),
    );
  });

  group('MCP over HTTP', () {
    late McpHttpEndpoint endpoint;
    late HttpClient http;
    setUp(() async {
      // flutter_test replaces HttpClient with one that always answers 400
      http = HttpOverrides.runZoned(
        HttpClient.new,
        createHttpClient: (context) => _RealHttp().createHttpClient(context),
      );
      endpoint = await McpHttpEndpoint.start(_server([]));
    });
    tearDown(() async {
      http.close(force: true);
      await endpoint.close();
    });

    Future<(int, Object?)> post(
      Map<String, dynamic> body, {
      Map<String, String> headers = const {},
      bool token = true,
    }) async {
      final r = await http.postUrl(endpoint.url);
      if (token) endpoint.headers.forEach(r.headers.set);
      headers.forEach(r.headers.set);
      r.add(utf8.encode(jsonEncode(body)));
      final response = await r.close();
      final text = await utf8.decodeStream(response);
      return (response.statusCode, text.isEmpty ? null : jsonDecode(text));
    }

    final list = {'jsonrpc': '2.0', 'id': 1, 'method': 'tools/list'};

    test('needs the token and refuses web pages', () async {
      expect((await post(list, token: false)).$1, 401);
      expect((await post(list, headers: {'Origin': 'http://evil'})).$1, 403);
      final (code, body) = await post(list);
      expect(code, 200);
      expect((body as Map)['result']['tools'], hasLength(1));
    });

    test('older clients can initialize, new ones discover', () async {
      final (_, old) = await post({
        'jsonrpc': '2.0',
        'id': 1,
        'method': 'initialize',
        'params': {'protocolVersion': '2025-06-18'},
      });
      expect((old as Map)['result']['protocolVersion'], '2025-06-18');
      final modern = {
        'jsonrpc': '2.0',
        'id': 2,
        'method': 'server/discover',
        'params': {
          '_meta': {'io.modelcontextprotocol/protocolVersion': '2026-07-28'},
        },
      };
      expect((await post(modern)).$1, 400); // headers must match the body
      final (code, body) = await post(
        modern,
        headers: {
          'MCP-Protocol-Version': '2026-07-28',
          'Mcp-Method': 'server/discover',
        },
      );
      expect(code, 200);
      expect(
        (body as Map)['result']['supportedVersions'],
        contains('2026-07-28'),
      );
    });

    test('a wrong argument is explained to the model', () async {
      final (_, body) = await post({
        'jsonrpc': '2.0',
        'id': 1,
        'method': 'tools/call',
        'params': {
          'name': 'echo',
          'arguments': {'txt': 'x'},
        },
      });
      final result = (body as Map)['result'];
      expect(result['isError'], isTrue);
      expect(result['content'][0]['text'], contains('text'));
    });
  });
}

Future<String> _call(Map mcp, String tool, Map<String, Object?> args) async {
  final http = HttpOverrides.runZoned(
    HttpClient.new,
    createHttpClient: (context) => _RealHttp().createHttpClient(context),
  );
  try {
    final r = await http.postUrl(Uri.parse('${mcp['url']}'));
    for (final h in mcp['headers'] as List) {
      r.headers.set('${h['name']}', '${h['value']}');
    }
    r.add(
      utf8.encode(
        jsonEncode({
          'jsonrpc': '2.0',
          'id': 1,
          'method': 'tools/call',
          'params': {'name': tool, 'arguments': args},
        }),
      ),
    );
    final body = jsonDecode(await utf8.decodeStream(await r.close())) as Map;
    return '${((body['result'] as Map)['content'] as List).first['text']}';
  } finally {
    http.close();
  }
}

class _RealHttp extends HttpOverrides {}
