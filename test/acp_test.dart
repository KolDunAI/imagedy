import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:multiedy/acp/agent_config.dart';
import 'package:multiedy/acp/agent_controller.dart';
import 'package:multiedy/acp/json_rpc.dart';
import 'package:multiedy/acp/mcp_server.dart';
import 'package:multiedy/acp/transports.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Two transports wired back to back.
class _Pipe extends AcpTransport {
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

/// A scripted ACP agent.
class _FakeAgent {
  _FakeAgent({this.capabilities = const {}, this.onPrompt});
  final Map<String, dynamic> capabilities;
  Future<String> Function(_FakeAgent agent, Map<String, dynamic> params)?
  onPrompt;
  late JsonRpcPeer peer;
  final calls = <(String, Map<String, dynamic>)>[];
  final cancelled = Completer<void>();
  Object? Function(String method)? override;

  AcpTransport connect() {
    final (client, agent) = _Pipe.pair();
    peer = JsonRpcPeer(
      agent,
      onNotification: (m, p) {
        calls.add((m, p));
        if (m == 'session/cancel' && !cancelled.isCompleted) {
          cancelled.complete();
        }
      },
      onRequest: (m, p, _) async {
        calls.add((m, p));
        final forced = override?.call(m);
        if (forced != null) return forced;
        return switch (m) {
          'initialize' => {
            'protocolVersion': 1,
            'agentInfo': {'name': 'fake', 'title': 'Fake', 'version': '1'},
            'agentCapabilities': capabilities,
          },
          'session/new' => {'sessionId': 's1'},
          'session/prompt' => {
            'stopReason': await (onPrompt?.call(this, p) ?? 'end_turn'),
          },
          _ => <String, dynamic>{},
        };
      },
    );
    return client;
  }

  void update(Map<String, dynamic> u) =>
      peer.notify('session/update', {'sessionId': 's1', 'update': u});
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

const _config = AgentConfig(
  id: 'x',
  name: 'X',
  link: AgentLink.network,
  url: 'ws://host:1/acp',
);

Future<AgentController> _connected(
  _FakeAgent agent, {
  List<String>? log,
}) async {
  final c = AgentController(
    toolServer: _server(log ?? []),
    canvasPng: () async => Uint8List.fromList([1, 2, 3]),
    transportFactory: (_) async => agent.connect(),
    workingDirectory: () async => '/work',
  );
  addTearDown(c.dispose);
  await c.saveAgent(_config);
  await c.connect();
  return c;
}

const _overAcp = {
  'mcpCapabilities': {'acp': true},
};

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('connects, offers the tools and shows a streamed answer', () async {
    final agent = _FakeAgent(
      capabilities: _overAcp,
      onPrompt: (a, _) async {
        a
          ..update({
            'sessionUpdate': 'agent_message_chunk',
            'content': {'type': 'text', 'text': 'Hel'},
          })
          ..update({
            'sessionUpdate': 'agent_message_chunk',
            'content': {'type': 'text', 'text': 'lo'},
          });
        return 'end_turn';
      },
    );
    final c = await _connected(agent);
    expect(c.status, AgentStatus.ready);
    final init = agent.calls.first;
    expect(init.$1, 'initialize');
    expect(init.$2['protocolVersion'], 1);
    final created = agent.calls.firstWhere((x) => x.$1 == 'session/new').$2;
    expect(created['cwd'], '/work');
    expect((created['mcpServers'] as List).single['type'], 'acp');

    await c.send('hi');
    expect(c.entries.map((e) => e.kind), [EntryKind.user, EntryKind.agent]);
    expect(c.entries.last.text, 'Hello');
    expect(c.status, AgentStatus.ready);
  });

  test('the agent calls an editor tool through the connection', () async {
    final log = <String>[];
    late Object? answer;
    final agent = _FakeAgent(
      capabilities: _overAcp,
      onPrompt: (a, _) async {
        final created = a.calls.firstWhere((x) => x.$1 == 'session/new').$2;
        final id = (created['mcpServers'] as List).single['serverId'];
        answer = await a.peer.request('mcp/message', {
          'serverId': id,
          'requestId': 'r1',
          'method': 'tools/call',
          'params': {
            'name': 'echo',
            'arguments': {'text': 'ping'},
          },
        });
        return 'end_turn';
      },
    );
    final c = await _connected(agent, log: log);
    await c.send('go');
    expect(log, ['ping']);
    expect(
      (((answer as Map)['result'] as Map)['content'] as List).single['text'],
      'got ping',
    );
  });

  group('permissions', () {
    Map<String, dynamic> ask(String title) => {
      'sessionId': 's1',
      'toolCall': {'toolCallId': 't', 'title': title},
      'options': [
        {'optionId': 'yes', 'name': 'Yes', 'kind': 'allow_once'},
        {'optionId': 'no', 'name': 'No', 'kind': 'reject_once'},
      ],
    };

    _FakeAgent asking(String title, List<Object?> outcomes) => _FakeAgent(
      capabilities: _overAcp,
      onPrompt: (a, _) async {
        final r = await a.peer.request(
          'session/request_permission',
          ask(title),
        );
        outcomes.add((r as Map)['outcome']);
        return a.cancelled.isCompleted ? 'cancelled' : 'end_turn';
      },
    );

    test('editor tools pass without a question', () async {
      final outcomes = <Object?>[];
      final c = await _connected(asking('mcp__multiedy__echo', outcomes));
      await c.send('go');
      expect(outcomes.single, {'outcome': 'selected', 'optionId': 'yes'});
    });

    test('anything else waits for the user', () async {
      final outcomes = <Object?>[];
      final c = await _connected(asking('Run rm -rf', outcomes));
      final turn = c.send('go');
      await pumpEventQueue();
      expect(c.permission?.title, 'Run rm -rf');
      expect(outcomes, isEmpty);
      c.answerPermission(c.permission!, 'no');
      await turn;
      expect(outcomes.single, {'outcome': 'selected', 'optionId': 'no'});
      expect(c.permission, isNull);
    });

    test('Stop cancels the turn and the open question', () async {
      final outcomes = <Object?>[];
      final agent = asking('Run', outcomes);
      final c = await _connected(agent);
      final turn = c.send('go');
      await pumpEventQueue();
      c.stop();
      await turn;
      expect(agent.cancelled.isCompleted, isTrue);
      expect(outcomes.single, {'outcome': 'cancelled'});
      expect(c.status, AgentStatus.ready);
      expect(c.entries.last.text, 'Stopped');
    });
  });

  test('a broken connection ends the turn with an explanation', () async {
    final agent = _FakeAgent(
      onPrompt: (a, _) async {
        await a.peer.close();
        return 'end_turn';
      },
    );
    final c = await _connected(agent);
    await c.send('go');
    await pumpEventQueue();
    expect(c.status, AgentStatus.disconnected);
    expect(c.error, contains('while the agent was working'));
  });

  test('an agent that needs a login is reported as such', () async {
    final agent = _FakeAgent()
      ..override = (m) => m == 'session/new'
          ? throw const RpcError(RpcError.authRequired, 'Login')
          : m == 'initialize'
          ? {
              'protocolVersion': 1,
              'authMethods': [
                {'id': 'oauth', 'name': 'Log in'},
                {'id': 'tty', 'name': 'Terminal', 'type': 'terminal'},
              ],
            }
          : null;
    final c = await _connected(agent);
    expect(c.status, AgentStatus.needsLogin);
    expect(c.loginMethods.map((m) => m['id']), ['oauth']);
    agent.override = null;
    await c.login('oauth');
    expect(c.status, AgentStatus.ready);
  });

  test('another protocol version is refused', () async {
    final agent = _FakeAgent()
      ..override = (m) => m == 'initialize' ? {'protocolVersion': 7} : null;
    final c = await _connected(agent);
    expect(c.status, AgentStatus.disconnected);
    expect(c.error, contains('version 7'));
  });

  test('the canvas is attached only when the agent accepts images', () async {
    for (final accepts in [true, false]) {
      final agent = _FakeAgent(
        capabilities: {
          'promptCapabilities': {'image': accepts},
        },
      );
      final c = await _connected(agent);
      c.setAttachCanvas(true);
      await c.send('look');
      final prompt = agent.calls.last.$2['prompt'] as List;
      expect(prompt.length, accepts ? 2 : 1);
      if (accepts) expect(prompt.last['data'], 'AQID');
    }
  });

  test('the saved conversation is continued', () async {
    final agent = _FakeAgent(capabilities: {'loadSession': true});
    final c = await _connected(agent);
    await c.disconnect();
    agent.calls.clear();
    await c.connect();
    expect(agent.calls.map((x) => x.$1), ['initialize', 'session/load']);
    expect(c.sessionId, 's1');
  });

  test('command lines keep Windows paths and quotes', () {
    expect(splitCommandLine(r'"C:\Program Files\node.exe" a.js --x "b c"'), [
      r'C:\Program Files\node.exe',
      'a.js',
      '--x',
      'b c',
    ]);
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

class _RealHttp extends HttpOverrides {}
