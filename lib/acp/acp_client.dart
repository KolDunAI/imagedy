import 'dart:async';

import 'json_rpc.dart';
import 'mcp_server.dart';

/// What the editor shows and answers on behalf of the agent.
abstract class AcpClientDelegate {
  void onSessionUpdate(String sessionId, Map<String, dynamic> update);

  /// Returns the chosen option id, or null when the turn was cancelled.
  Future<String?> onPermission(
    Map<String, dynamic> request,
    RpcRequestContext context,
  );

  /// Returns the elicitation response (`action`, optional `content`).
  Future<Map<String, dynamic>> onElicitation(
    Map<String, dynamic> request,
    RpcRequestContext context,
  );

  void onElicitationComplete(String elicitationId);
  void onAuthStatus(Map<String, dynamic> status);
  void onDisconnected(String? reason);
}

/// Client side of the Agent Client Protocol v1 (agentclientprotocol.com).
///
/// The editor's tools reach the agent as an MCP server: through this very
/// connection (`"type": "acp"`) when the agent can do that, otherwise over
/// loopback HTTP. File system and terminal capabilities are deliberately not
/// offered: an image editor has no business handing those out.
class AcpClient {
  AcpClient(
    AcpTransport transport, {
    required this.delegate,
    required this.toolServer,
    required this.clientVersion,
    this.agentIsLocal = true,
  }) {
    _peer = JsonRpcPeer(
      transport,
      onRequest: _onRequest,
      onNotification: _onNotification,
      onClosed: (reason) {
        _http?.close();
        _http = null;
        delegate.onDisconnected(reason);
      },
    );
  }

  static const protocolVersion = 1;

  final AcpClientDelegate delegate;
  final McpToolServer toolServer;
  final String clientVersion;

  /// The agent runs on this device, so it can reach a loopback address.
  final bool agentIsLocal;

  late final JsonRpcPeer _peer;
  McpHttpEndpoint? _http;
  final String _serverId = 'multiedy-${randomToken(9)}';

  Map<String, dynamic> agentCapabilities = const {};
  Map<String, dynamic>? agentInfo;
  List<Map<String, dynamic>> authMethods = const [];

  bool get isClosed => _peer.isClosed;

  static Map<String, dynamic> _map(Object? v) =>
      v is Map<String, dynamic> ? v : const {};

  Map<String, dynamic> _caps(String key) => _map(agentCapabilities[key]);

  bool get canLoadSession => agentCapabilities['loadSession'] == true;
  bool get canResumeSession => _caps('sessionCapabilities')['resume'] != null;
  bool get canListSessions => _caps('sessionCapabilities')['list'] != null;
  bool get canDeleteSession => _caps('sessionCapabilities')['delete'] != null;
  bool get canCloseSession => _caps('sessionCapabilities')['close'] != null;
  bool get canLogout => _caps('auth')['logout'] != null;
  bool get acceptsImages => _caps('promptCapabilities')['image'] == true;
  bool get _mcpOverAcp => _caps('mcpCapabilities')['acp'] == true;
  bool get _mcpOverHttp => _caps('mcpCapabilities')['http'] == true;

  /// The agent can use the editor's tools (not only chat).
  bool get canUseEditorTools => _mcpOverAcp || (_mcpOverHttp && agentIsLocal);

  Future<void> initialize() async {
    final result = _map(
      await _peer.request('initialize', {
        'protocolVersion': protocolVersion,
        'clientInfo': {
          'name': 'multiedy',
          'title': 'Multiedy',
          'version': clientVersion,
        },
        'clientCapabilities': {
          'fs': {'readTextFile': false, 'writeTextFile': false},
          'terminal': false,
          'plan': <String, dynamic>{},
          'session': {
            'configOptions': {'boolean': <String, dynamic>{}},
            'notices': <String, dynamic>{},
            'compaction': <String, dynamic>{},
          },
          'elicitation': {
            'form': <String, dynamic>{},
            'url': <String, dynamic>{},
          },
        },
      }),
    );
    final version = result['protocolVersion'];
    if (version != protocolVersion) {
      throw RpcError(
        RpcError.invalidRequest,
        'The agent speaks ACP version $version, Multiedy needs version '
        '$protocolVersion',
      );
    }
    agentCapabilities = _map(result['agentCapabilities']);
    final info = result['agentInfo'];
    agentInfo = info is Map<String, dynamic> ? info : null;
    final methods = result['authMethods'];
    authMethods = [
      if (methods is List)
        for (final m in methods)
          // terminal logins need a terminal, which this client does not have
          if (m is Map<String, dynamic> && m['type'] != 'terminal') m,
    ];
  }

  Future<void> authenticate(String methodId) =>
      _peer.request('authenticate', {'methodId': methodId});

  Future<void> logout() => _peer.request('logout');

  Future<List<Map<String, dynamic>>> _mcpServers() async {
    if (_mcpOverAcp) {
      return [
        {'type': 'acp', 'name': toolServer.name, 'serverId': _serverId},
      ];
    }
    if (_mcpOverHttp && agentIsLocal) {
      final http = _http ??= await McpHttpEndpoint.start(toolServer);
      return [
        {
          'type': 'http',
          'name': toolServer.name,
          'url': '${http.url}',
          'headers': [
            for (final h in http.headers.entries)
              {'name': h.key, 'value': h.value},
          ],
        },
      ];
    }
    return [];
  }

  Future<Map<String, dynamic>> newSession(String cwd) async => _map(
    await _peer.request('session/new', {
      'cwd': cwd,
      'mcpServers': await _mcpServers(),
    }),
  );

  /// Continues a session. With [replay] the agent sends the whole
  /// conversation again as session updates.
  Future<Map<String, dynamic>> openSession(
    String sessionId,
    String cwd, {
    required bool replay,
  }) async {
    final method = replay && canLoadSession || !canResumeSession
        ? 'session/load'
        : 'session/resume';
    return _map(
      await _peer.request(method, {
        'sessionId': sessionId,
        'cwd': cwd,
        'mcpServers': await _mcpServers(),
      }),
    );
  }

  Future<(List<Map<String, dynamic>>, String?)> listSessions({
    String? cursor,
  }) async {
    final result = _map(
      await _peer.request('session/list', {'cursor': ?cursor}),
    );
    final sessions = result['sessions'];
    final next = result['nextCursor'];
    return (
      [
        if (sessions is List)
          for (final s in sessions)
            if (s is Map<String, dynamic> && s['sessionId'] is String) s,
      ],
      next is String ? next : null,
    );
  }

  Future<void> deleteSession(String sessionId) =>
      _peer.request('session/delete', {'sessionId': sessionId});

  Future<void> closeSession(String sessionId) async {
    if (!canCloseSession) return;
    await _peer.request('session/close', {'sessionId': sessionId});
  }

  /// Runs one turn and returns its stop reason.
  Future<String> prompt(
    String sessionId,
    List<Map<String, dynamic>> content,
  ) async {
    final result = _map(
      await _peer.request('session/prompt', {
        'sessionId': sessionId,
        'prompt': content,
      }),
    );
    return '${result['stopReason'] ?? 'end_turn'}';
  }

  void cancel(String sessionId) =>
      _peer.notify('session/cancel', {'sessionId': sessionId});

  Future<void> setMode(String sessionId, String modeId) => _peer.request(
    'session/set_mode',
    {'sessionId': sessionId, 'modeId': modeId},
  );

  Future<List<dynamic>?> setConfigOption(
    String sessionId,
    String configId,
    Object value,
  ) async {
    final result = _map(
      await _peer.request('session/set_config_option', {
        'sessionId': sessionId,
        'configId': configId,
        if (value is bool) 'type': 'boolean',
        'value': value,
      }),
    );
    final options = result['configOptions'];
    return options is List ? options : null;
  }

  Future<void> dispose() => _peer.close();

  // ---- agent -> editor ----

  Future<Object?> _onRequest(
    String method,
    Map<String, dynamic> params,
    RpcRequestContext context,
  ) async {
    switch (method) {
      case 'session/request_permission':
        final choice = await delegate.onPermission(params, context);
        return {
          'outcome': choice == null
              ? {'outcome': 'cancelled'}
              : {'outcome': 'selected', 'optionId': choice},
        };
      case 'elicitation/create':
        return delegate.onElicitation(params, context);
      case 'mcp/message':
        if (params['serverId'] != _serverId) {
          throw const RpcError(RpcError.resourceNotFound, 'Unknown MCP server');
        }
        final inner = params['method'];
        if (inner is! String || params['requestId'] is! String) {
          throw const RpcError(RpcError.invalidParams, 'Invalid envelope');
        }
        // An MCP error is a successful ACP answer that carries the error.
        try {
          return {
            'result': await toolServer.handle(inner, _map(params['params'])),
          };
        } on RpcError catch (e) {
          return {'error': e.toJson()};
        }
    }
    throw RpcError(RpcError.methodNotFound, 'Method not found: $method');
  }

  void _onNotification(String method, Map<String, dynamic> params) {
    switch (method) {
      case 'session/update':
        final update = params['update'];
        if (update is Map<String, dynamic>) {
          delegate.onSessionUpdate('${params['sessionId']}', update);
        }
      case 'elicitation/complete':
        delegate.onElicitationComplete('${params['elicitationId']}');
      case 'auth/status_update':
        delegate.onAuthStatus(params);
    }
  }
}
