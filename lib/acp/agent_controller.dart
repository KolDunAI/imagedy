import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import 'acp_client.dart';
import 'agent_config.dart';
import 'json_rpc.dart';
import 'mcp_server.dart';
import 'transports.dart';

enum AgentStatus { disconnected, connecting, needsLogin, ready, working }

enum EntryKind { user, agent, thought, tool, notice }

/// One item of the conversation.
class AgentEntry {
  AgentEntry(this.kind, {this.text = '', this.messageId, this.toolCallId});

  final EntryKind kind;
  String text;
  final String? messageId;

  final String? toolCallId;
  String title = '';
  String status = 'pending';
  String toolKind = 'other';
  String? toolName;
  bool isError = false;

  /// Images the agent or a tool returned.
  final List<Uint8List> images = [];
}

class AgentPlanEntry {
  const AgentPlanEntry(this.content, this.status);
  final String content;
  final String status;
}

class PermissionOption {
  const PermissionOption(this.id, this.name, this.kind);
  final String id;
  final String name;
  final String kind;
  bool get allows => kind.startsWith('allow');
}

class PermissionPrompt {
  PermissionPrompt(this.title, this.details, this.options);
  final String title;
  final String details;
  final List<PermissionOption> options;
  final Completer<String?> _done = Completer<String?>();
}

class ElicitationPrompt {
  ElicitationPrompt.form(this.message, this.schema)
    : url = null,
      elicitationId = null;
  ElicitationPrompt.link(this.message, this.url, this.elicitationId)
    : schema = const {};
  final String message;
  final Map<String, dynamic> schema;
  final String? url;
  final String? elicitationId;
  final Completer<Map<String, dynamic>> _done = Completer();
}

class AgentCommand {
  const AgentCommand(this.name, this.description, this.hint);
  final String name;
  final String description;
  final String? hint;
}

/// A setting of the session that the agent offers (model, mode, effort…).
class AgentOption {
  const AgentOption({
    required this.id,
    required this.name,
    required this.value,
    this.choices = const [],
    this.isMode = false,
  });
  final String id;
  final String name;

  /// String for a list, bool for a switch.
  final Object value;
  final List<(String value, String name)> choices;

  /// Legacy session mode: changed with `session/set_mode`.
  final bool isMode;

  String get valueName => value is bool
      ? (value as bool ? 'On' : 'Off')
      : choices
            .firstWhere(
              (c) => c.$1 == value,
              orElse: () => ('$value', '$value'),
            )
            .$2;
}

typedef TransportFactory = Future<AcpTransport> Function(AgentConfig config);

/// Conversation with one ACP agent: connection, session, transcript,
/// questions of the agent. The UI only listens and calls methods.
class AgentController extends ChangeNotifier implements AcpClientDelegate {
  AgentController({
    required this.toolServer,
    required this.canvasPng,
    this.clientVersion = '1.0.0',
    this.onTurnStart,
    TransportFactory? transportFactory,
    Future<String> Function()? workingDirectory,
  }) : _transportFactory = transportFactory ?? _openTransport,
       _workingDirectory = workingDirectory ?? _defaultWorkingDirectory;

  final McpToolServer toolServer;

  /// The picture as the user sees it, for "send the canvas along".
  final Future<Uint8List> Function() canvasPng;

  /// Called right before every turn, so the editor can offer to undo it.
  final VoidCallback? onTurnStart;
  final String clientVersion;
  final TransportFactory _transportFactory;
  final Future<String> Function() _workingDirectory;

  List<AgentConfig> agents = [];
  String? selectedId;
  bool autoApproveEditorTools = true;
  bool attachCanvas = false;

  AgentStatus status = AgentStatus.disconnected;
  String? error;
  final List<AgentEntry> entries = [];
  List<AgentPlanEntry> plan = const [];
  List<AgentCommand> commands = const [];
  List<AgentOption> options = const [];
  List<Map<String, dynamic>> sessions = const [];
  String? sessionTitle;
  int? usedTokens;
  int? contextSize;
  String? cost;
  PermissionPrompt? permission;
  ElicitationPrompt? elicitation;

  AcpClient? _client;
  String? _sessionId;
  String _cwd = '/';
  int _generation = 0;
  bool _disposed = false;
  bool _loaded = false;
  final List<PermissionPrompt> _permissionQueue = [];

  AgentConfig? get selected {
    for (final a in agents) {
      if (a.id == selectedId) return a;
    }
    return agents.isEmpty ? null : agents.first;
  }

  bool get isConnected =>
      status == AgentStatus.ready || status == AgentStatus.working;
  bool get isWorking => status == AgentStatus.working;
  List<Map<String, dynamic>> get loginMethods =>
      _client?.authMethods ?? const [];
  bool get canListSessions => _client?.canListSessions ?? false;
  bool get canOpenSessions =>
      (_client?.canLoadSession ?? false) ||
      (_client?.canResumeSession ?? false);
  bool get canDeleteSessions => _client?.canDeleteSession ?? false;
  bool get canLogout => _client?.canLogout ?? false;
  bool get canSendImages => _client?.acceptsImages ?? false;
  String? get sessionId => _sessionId;
  String get agentTitle {
    final info = _client?.agentInfo;
    return '${info?['title'] ?? info?['name'] ?? selected?.name ?? 'Agent'}';
  }

  static Future<AcpTransport> _openTransport(AgentConfig config) =>
      switch (config.link) {
        AgentLink.command => StdioTransport.start(
          splitCommandLine(config.command),
        ),
        AgentLink.network => WebSocketTransport.connect(
          Uri.parse(config.url.trim()),
          token: config.token.trim(),
        ),
      };

  static Future<String> _defaultWorkingDirectory() async {
    final support = await getApplicationSupportDirectory();
    final dir = Directory('${support.path}${Platform.pathSeparator}agent');
    await dir.create(recursive: true);
    return dir.path;
  }

  @override
  void notifyListeners() {
    if (!_disposed) super.notifyListeners();
  }

  // ---- saved agents ----

  Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    final (saved, selected, autoApprove) = await AgentStore.load();
    agents = saved;
    selectedId = selected;
    autoApproveEditorTools = autoApprove;
    notifyListeners();
  }

  Future<void> _save() =>
      AgentStore.save(agents, selected?.id, autoApproveEditorTools);

  Future<void> selectAgent(String id) async {
    if (selected?.id == id && status != AgentStatus.disconnected) return;
    await disconnect();
    selectedId = id;
    entries.clear();
    error = null;
    notifyListeners();
    await _save();
  }

  Future<void> saveAgent(AgentConfig config) async {
    final i = agents.indexWhere((a) => a.id == config.id);
    if (i < 0) {
      agents = [...agents, config];
    } else {
      agents = [...agents]..[i] = config;
      if (config.id == selected?.id) await disconnect();
    }
    selectedId = config.id;
    error = null;
    notifyListeners();
    await _save();
  }

  Future<void> removeAgent(String id) async {
    if (selected?.id == id) await disconnect();
    agents = [
      for (final a in agents)
        if (a.id != id) a,
    ];
    if (selectedId == id) selectedId = agents.isEmpty ? null : agents.first.id;
    notifyListeners();
    await _save();
  }

  void setAutoApprove(bool v) {
    autoApproveEditorTools = v;
    notifyListeners();
    _save();
  }

  void setAttachCanvas(bool v) {
    attachCanvas = v;
    notifyListeners();
  }

  // ---- connection ----

  /// Connects to the selected agent and opens a session: the previous one
  /// when the agent can continue it, otherwise a new one.
  Future<void> connect() async {
    final config = selected;
    if (config == null || status != AgentStatus.disconnected) return;
    final problem = config.problem;
    if (problem != null) {
      error = problem;
      notifyListeners();
      return;
    }
    final generation = ++_generation;
    status = AgentStatus.connecting;
    error = null;
    notifyListeners();
    AcpTransport? transport;
    try {
      _cwd = await _workingDirectory();
      transport = await _transportFactory(config);
      if (generation != _generation) {
        await transport.close();
        return;
      }
      final client = AcpClient(
        transport,
        delegate: this,
        toolServer: toolServer,
        clientVersion: clientVersion,
        agentIsLocal: config.link == AgentLink.command,
      );
      _client = client;
      await client.initialize();
      if (generation != _generation) return;
      await _openSession(resume: config.lastSessionId);
    } catch (e) {
      if (generation != _generation) return;
      await _fail(_describe(e, config));
    }
  }

  static String _describe(Object e, AgentConfig config) => switch (e) {
    ProcessException() =>
      'Could not start "${splitCommandLine(config.command).first}": '
          '${e.message}',
    TimeoutException() => 'No answer from ${config.url}',
    SocketException() => 'Cannot reach ${config.url}: ${e.message}',
    WebSocketException() =>
      'The bridge refused the connection. Check the address and the token.',
    _ => '$e',
  };

  Future<void> _fail(String message) async {
    await disconnect();
    error = message;
    notifyListeners();
  }

  Future<void> _openSession({String? resume}) async {
    final client = _client!;
    final generation = _generation;
    try {
      Map<String, dynamic>? opened;
      if (resume != null && canOpenSessions) {
        // The transcript may still be on screen: then no replay is needed.
        final replay = entries.isEmpty;
        try {
          _sessionId = resume;
          opened = await client.openSession(resume, _cwd, replay: replay);
        } on RpcError catch (e) {
          if (e.code == RpcError.authRequired) rethrow;
          // the agent forgot it: start over
          entries.clear();
          _sessionId = null;
        }
      }
      if (opened == null) {
        opened = await client.newSession(_cwd);
        final id = opened['sessionId'];
        if (id is! String) {
          throw const RpcError(
            RpcError.internalError,
            'The agent did not return a session id',
          );
        }
        _sessionId = id;
        _resetSessionState();
      }
      if (generation != _generation) return;
      _readOptions(opened);
      status = AgentStatus.ready;
      if (!client.canUseEditorTools && !_hasNotice(_noToolsNotice)) {
        _notice(_noToolsNotice);
      }
      _rememberSession(_sessionId);
      notifyListeners();
    } on RpcError catch (e) {
      if (generation != _generation) return;
      if (e.code != RpcError.authRequired) rethrow;
      if (client.authMethods.isEmpty) {
        throw RpcError(
          e.code,
          'The agent is not logged in. Log in to it in a terminal on the '
          'computer where it runs, then connect again',
        );
      }
      status = AgentStatus.needsLogin;
      notifyListeners();
    }
  }

  static const _noToolsNotice =
      'This agent cannot use Multiedy tools over this connection, so it can '
      'only chat.';

  bool _hasNotice(String text) =>
      entries.any((e) => e.kind == EntryKind.notice && e.text == text);

  void _resetSessionState() {
    plan = const [];
    commands = const [];
    options = const [];
    sessionTitle = null;
    usedTokens = contextSize = null;
    cost = null;
  }

  void _rememberSession(String? id) {
    final config = selected;
    if (config == null) return;
    agents = [
      for (final a in agents)
        a.id == config.id ? a.copyWith(lastSessionId: () => id) : a,
    ];
    _save();
  }

  Future<void> login(String methodId) async {
    final client = _client;
    if (client == null) return;
    status = AgentStatus.connecting;
    error = null;
    notifyListeners();
    final generation = _generation;
    try {
      await client.authenticate(methodId);
      if (generation == _generation) await _openSession();
    } catch (e) {
      if (generation != _generation) return;
      status = AgentStatus.needsLogin;
      error = '$e';
      notifyListeners();
    }
  }

  Future<void> logout() async {
    try {
      await _client?.logout();
    } catch (e) {
      error = '$e';
    }
    _rememberSession(null);
    await disconnect();
  }

  Future<void> disconnect() async {
    _generation++;
    final client = _client;
    _client = null;
    _sessionId = null;
    status = AgentStatus.disconnected;
    _dropQuestions();
    _finishOpenTools();
    notifyListeners();
    await client?.dispose();
  }

  /// Phones close sockets of apps in the background.
  Future<void> reconnectIfDropped() async {
    if (_dropped && status == AgentStatus.disconnected) await connect();
  }

  bool _dropped = false;

  @override
  void onDisconnected(String? reason) {
    if (_client == null) return; // our own disconnect
    final wasWorking = status == AgentStatus.working;
    final wasOpen = isConnected;
    _client = null;
    _sessionId = null;
    _generation++;
    status = AgentStatus.disconnected;
    _dropped = wasOpen;
    _dropQuestions();
    _finishOpenTools();
    final detail = reason == null || reason.isEmpty ? '' : ': $reason';
    error = wasWorking
        ? 'The connection broke while the agent was working$detail'
        : 'The agent disconnected$detail';
    notifyListeners();
  }

  // ---- sessions ----

  Future<void> newSession() async {
    if (status != AgentStatus.ready) return;
    final old = _sessionId;
    entries.clear();
    _resetSessionState();
    status = AgentStatus.connecting;
    notifyListeners();
    try {
      if (old != null) {
        unawaited(_client!.closeSession(old).catchError((_) {}));
      }
      await _openSession();
    } catch (e) {
      await _fail('$e');
    }
  }

  Future<void> refreshSessions() async {
    final client = _client;
    if (client == null || !client.canListSessions) return;
    try {
      final all = <Map<String, dynamic>>[];
      String? cursor;
      do {
        final (page, next) = await client.listSessions(cursor: cursor);
        all.addAll(page);
        cursor = next;
      } while (cursor != null && all.length < 100);
      sessions = all;
    } catch (e) {
      error = '$e';
    }
    notifyListeners();
  }

  Future<void> openSession(String id) async {
    if (status != AgentStatus.ready) return;
    entries.clear();
    _resetSessionState();
    status = AgentStatus.connecting;
    notifyListeners();
    try {
      await _openSession(resume: id);
    } catch (e) {
      await _fail('$e');
    }
  }

  Future<void> deleteSession(String id) async {
    try {
      await _client?.deleteSession(id);
      sessions = [
        for (final s in sessions)
          if (s['sessionId'] != id) s,
      ];
    } catch (e) {
      error = '$e';
    }
    notifyListeners();
  }

  // ---- turns ----

  Future<void> send(String text) async {
    final message = text.trim();
    final client = _client, session = _sessionId;
    if (message.isEmpty || client == null || session == null || !isReady) {
      return;
    }
    final generation = _generation;
    status = AgentStatus.working;
    error = null;
    plan = const [];
    final entry = AgentEntry(EntryKind.user, text: message);
    entries.add(entry);
    onTurnStart?.call();
    notifyListeners();
    try {
      final content = <Map<String, dynamic>>[
        {'type': 'text', 'text': message},
      ];
      if (attachCanvas && client.acceptsImages) {
        final png = await canvasPng();
        entry.images.add(png);
        content.add({
          'type': 'image',
          'mimeType': 'image/png',
          'data': base64Encode(png),
        });
      }
      final reason = await client.prompt(session, content);
      if (generation != _generation) return;
      status = AgentStatus.ready;
      _finishOpenTools();
      switch (reason) {
        case 'cancelled':
          _notice('Stopped');
        case 'refusal':
          _notice('The agent declined this request');
        case 'max_tokens':
          _notice('Stopped: the answer reached its length limit');
        case 'max_turn_requests':
          _notice('Stopped: too many steps in one turn');
      }
    } on RpcClosed {
      return; // onDisconnected has reported it
    } catch (e) {
      if (generation != _generation) return;
      status = e is RpcError && e.code == RpcError.authRequired
          ? AgentStatus.needsLogin
          : AgentStatus.ready;
      _finishOpenTools();
      error = '$e';
    }
    notifyListeners();
  }

  bool get isReady => status == AgentStatus.ready;

  void stop() {
    final session = _sessionId;
    if (!isWorking || session == null) return;
    _client?.cancel(session);
    // The protocol wants open questions answered with "cancelled".
    _dropQuestions();
    notifyListeners();
  }

  Future<void> setOption(AgentOption option, Object value) async {
    final client = _client, session = _sessionId;
    if (client == null || session == null) return;
    try {
      if (option.isMode) {
        await client.setMode(session, '$value');
        _replaceOption(option.id, value);
      } else {
        final updated = await client.setConfigOption(session, option.id, value);
        if (updated != null) {
          options = [
            ...options.where((o) => o.isMode),
            ..._parseConfigOptions(updated),
          ];
        }
      }
    } catch (e) {
      error = '$e';
    }
    notifyListeners();
  }

  void _replaceOption(String id, Object value) {
    options = [
      for (final o in options)
        o.id == id
            ? AgentOption(
                id: o.id,
                name: o.name,
                value: value,
                choices: o.choices,
                isMode: o.isMode,
              )
            : o,
    ];
  }

  void _readOptions(Map<String, dynamic> session) {
    final config = session['configOptions'];
    if (config is List) {
      options = _parseConfigOptions(config);
      return; // config options replace the older session modes
    }
    final modes = session['modes'];
    if (modes is! Map) return;
    options = [
      AgentOption(
        id: '__mode',
        name: 'Mode',
        value: '${modes['currentModeId']}',
        isMode: true,
        choices: [
          for (final m in (modes['availableModes'] as List? ?? const []))
            if (m is Map) ('${m['id']}', '${m['name']}'),
        ],
      ),
    ];
  }

  static List<AgentOption> _parseConfigOptions(List<dynamic> raw) {
    final out = <AgentOption>[];
    for (final o in raw) {
      if (o is! Map) continue;
      final id = '${o['id']}', name = '${o['name']}';
      final value = o['currentValue'];
      if (o['type'] == 'boolean' && value is bool) {
        out.add(AgentOption(id: id, name: name, value: value));
      } else if (o['type'] == 'select' && value is String) {
        final choices = <(String, String)>[];
        void add(Object? list) {
          if (list is! List) return;
          for (final c in list) {
            if (c is! Map) continue;
            if (c['options'] is List) {
              add(c['options']);
            } else {
              choices.add(('${c['value']}', '${c['name']}'));
            }
          }
        }

        add(o['options']);
        out.add(
          AgentOption(id: id, name: name, value: value, choices: choices),
        );
      }
    }
    return out;
  }

  // ---- updates from the agent ----

  void _notice(String text, {bool isError = false}) {
    entries.add(AgentEntry(EntryKind.notice, text: text)..isError = isError);
  }

  AgentEntry? _toolEntry(Object? id) {
    for (final e in entries.reversed) {
      if (e.kind == EntryKind.tool && e.toolCallId == id) return e;
    }
    return null;
  }

  void _finishOpenTools() {
    for (final e in entries) {
      if (e.kind == EntryKind.tool &&
          (e.status == 'pending' || e.status == 'in_progress')) {
        e.status = 'cancelled';
      }
    }
  }

  void _chunk(EntryKind kind, Map<String, dynamic> update) {
    final content = update['content'];
    if (content is! Map) return;
    final id = update['messageId'] as String?;
    var entry = entries.isEmpty ? null : entries.last;
    if (entry == null ||
        entry.kind != kind ||
        (id != null && entry.messageId != null && entry.messageId != id)) {
      entry = AgentEntry(kind, messageId: id);
      entries.add(entry);
    }
    _addContent(entry, content);
    if (entry.text.isEmpty && entry.images.isEmpty) entries.remove(entry);
  }

  void _addContent(AgentEntry entry, Map<dynamic, dynamic> content) {
    switch (content['type']) {
      case 'text':
        entry.text += '${content['text'] ?? ''}';
      case 'image':
        final data = content['data'];
        if (data is! String) return;
        try {
          entry.images.add(base64Decode(data));
        } on FormatException {
          // not an image we can show
        }
      case 'resource_link':
        entry.text += '${content['title'] ?? content['name']}';
      case 'resource':
        final resource = content['resource'];
        if (resource is Map && resource['text'] is String) {
          entry.text += resource['text'] as String;
        }
    }
  }

  void _tool(Map<String, dynamic> update) {
    final id = update['toolCallId'];
    if (id is! String) return;
    var entry = _toolEntry(id);
    if (entry == null) {
      entry = AgentEntry(EntryKind.tool, toolCallId: id);
      entries.add(entry);
    }
    if (update['title'] is String) entry.title = update['title'] as String;
    if (update['name'] is String) entry.toolName = update['name'] as String;
    if (update['kind'] is String) entry.toolKind = update['kind'] as String;
    if (update['status'] is String) entry.status = update['status'] as String;
    final content = update['content'];
    if (content is List) {
      entry
        ..text = ''
        ..images.clear();
      for (final c in content) {
        if (c is Map && c['type'] == 'content' && c['content'] is Map) {
          if (entry.text.isNotEmpty) entry.text += '\n';
          _addContent(entry, c['content'] as Map);
        }
      }
    }
  }

  @override
  void onSessionUpdate(String sessionId, Map<String, dynamic> update) {
    if (sessionId != _sessionId && _sessionId != null) return;
    switch (update['sessionUpdate']) {
      case 'user_message_chunk':
        // Live turns are already on screen; only a replay adds them.
        if (status != AgentStatus.working) _chunk(EntryKind.user, update);
      case 'agent_message_chunk':
        _chunk(EntryKind.agent, update);
      case 'agent_thought_chunk':
        _chunk(EntryKind.thought, update);
      case 'tool_call' || 'tool_call_update':
        _tool(update);
      case 'plan':
        plan = _planEntries(update['entries']);
      case 'plan_update':
        final p = update['plan'];
        if (p is Map) {
          plan = p['type'] == 'markdown'
              ? [AgentPlanEntry('${p['content']}', 'pending')]
              : _planEntries(p['entries']);
        }
      case 'plan_removed':
        plan = const [];
      case 'available_commands_update':
        commands = [
          for (final c in (update['availableCommands'] as List? ?? const []))
            if (c is Map)
              AgentCommand(
                '${c['name']}',
                '${c['description'] ?? ''}',
                c['input'] is Map ? '${(c['input'] as Map)['hint']}' : null,
              ),
        ];
      case 'current_mode_update':
        _replaceOption('__mode', '${update['currentModeId']}');
      case 'config_option_update':
        final raw = update['configOptions'];
        if (raw is List) options = _parseConfigOptions(raw);
      case 'session_info_update':
        if (update.containsKey('title')) {
          sessionTitle = update['title'] as String?;
        }
      case 'usage_update':
        usedTokens = (update['used'] as num?)?.toInt();
        contextSize = (update['size'] as num?)?.toInt();
        final c = update['cost'];
        cost = c is Map && c['amount'] is num
            ? '${(c['amount'] as num).toStringAsFixed(2)} ${c['currency']}'
            : cost;
      case 'notice':
        final details = update['description'];
        _notice(
          details is String && details.isNotEmpty
              ? '${update['title']}\n$details'
              : '${update['title']}',
          isError: update['severity'] == 'error',
        );
      case 'compaction_update':
        if (update['status'] == 'completed') {
          _notice('The conversation was summarised to free up space');
        }
      default:
        return;
    }
    notifyListeners();
  }

  static List<AgentPlanEntry> _planEntries(Object? raw) => [
    if (raw is List)
      for (final e in raw)
        if (e is Map) AgentPlanEntry('${e['content']}', '${e['status']}'),
  ];

  @override
  void onAuthStatus(Map<String, dynamic> update) {
    if (update['state'] == 'unauthenticated' && isReady) {
      status = AgentStatus.needsLogin;
      notifyListeners();
    }
  }

  // ---- questions from the agent ----

  bool _isEditorTool(Map<dynamic, dynamic> call) {
    final entry = _toolEntry(call['toolCallId']);
    for (final raw in [
      call['name'],
      entry?.toolName,
      call['title'],
      entry?.title,
    ]) {
      if (raw is! String) continue;
      for (final tool in toolServer.tools.keys) {
        if (raw == 'mcp__${toolServer.name}__$tool') return true;
      }
    }
    return false;
  }

  @override
  Future<String?> onPermission(
    Map<String, dynamic> request,
    RpcRequestContext context,
  ) async {
    if (request['sessionId'] != _sessionId || !isWorking) return null;
    final call = request['toolCall'];
    if (call is Map<String, dynamic>) _tool(call);
    final choices = [
      for (final o in (request['options'] as List? ?? const []))
        if (o is Map)
          PermissionOption('${o['optionId']}', '${o['name']}', '${o['kind']}'),
    ];
    if (autoApproveEditorTools && call is Map && _isEditorTool(call)) {
      for (final o in choices) {
        if (o.kind == 'allow_once') {
          notifyListeners();
          return o.id;
        }
      }
    }
    final entry = call is Map ? _toolEntry(call['toolCallId']) : null;
    final input = call is Map ? call['rawInput'] : null;
    final prompt = PermissionPrompt(
      entry != null && entry.title.isNotEmpty ? entry.title : 'Use a tool',
      input == null ? '' : const JsonEncoder.withIndent('  ').convert(input),
      choices,
    );
    _permissionQueue.add(prompt);
    permission ??= prompt;
    notifyListeners();
    unawaited(context.onCancel.then((_) => _closePermission(prompt, null)));
    return prompt._done.future;
  }

  void answerPermission(PermissionPrompt prompt, String? optionId) =>
      _closePermission(prompt, optionId);

  void _closePermission(PermissionPrompt prompt, String? optionId) {
    if (prompt._done.isCompleted) return;
    prompt._done.complete(optionId);
    _permissionQueue.remove(prompt);
    permission = _permissionQueue.isEmpty ? null : _permissionQueue.first;
    notifyListeners();
  }

  @override
  Future<Map<String, dynamic>> onElicitation(
    Map<String, dynamic> request,
    RpcRequestContext context,
  ) {
    final ElicitationPrompt prompt;
    switch (request['mode']) {
      case 'form':
        final schema = request['requestedSchema'];
        prompt = ElicitationPrompt.form(
          '${request['message']}',
          schema is Map<String, dynamic> ? schema : const {},
        );
      case 'url':
        prompt = ElicitationPrompt.link(
          '${request['message']}',
          '${request['url']}',
          '${request['elicitationId']}',
        );
      default:
        throw const RpcError(RpcError.invalidParams, 'Unsupported mode');
    }
    final previous = elicitation;
    if (previous != null) answerElicitation(previous, {'action': 'cancel'});
    elicitation = prompt;
    notifyListeners();
    context.onCancel.then(
      (_) => answerElicitation(prompt, {'action': 'cancel'}),
    );
    return prompt._done.future;
  }

  void answerElicitation(
    ElicitationPrompt prompt,
    Map<String, dynamic> answer,
  ) {
    if (!prompt._done.isCompleted) prompt._done.complete(answer);
    if (elicitation == prompt) elicitation = null;
    notifyListeners();
  }

  @override
  void onElicitationComplete(String elicitationId) {
    if (elicitation?.elicitationId == elicitationId) {
      elicitation = null;
      notifyListeners();
    }
  }

  void _dropQuestions() {
    for (final p in [..._permissionQueue]) {
      if (!p._done.isCompleted) p._done.complete(null);
    }
    _permissionQueue.clear();
    permission = null;
    final e = elicitation;
    if (e != null && !e._done.isCompleted) {
      e._done.complete({'action': 'cancel'});
    }
    elicitation = null;
  }

  @override
  void dispose() {
    _disposed = true;
    _generation++;
    final client = _client;
    _client = null;
    _dropQuestions();
    client?.dispose();
    super.dispose();
  }
}
