import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'transports.dart';

enum AgentLink {
  /// Child process on this computer.
  command,

  /// WebSocket address: another computer, or a bridge on this device.
  network,
}

/// How to reach one ACP agent.
class AgentConfig {
  const AgentConfig({
    required this.id,
    required this.name,
    required this.link,
    this.command = '',
    this.url = '',
    this.token = '',
    this.lastSessionId,
  });

  factory AgentConfig.fromJson(Map<String, dynamic> json) => AgentConfig(
    id: '${json['id']}',
    name: '${json['name']}',
    link: AgentLink.values.asNameMap()[json['link']] ?? AgentLink.network,
    command: '${json['command'] ?? ''}',
    url: '${json['url'] ?? ''}',
    token: '${json['token'] ?? ''}',
    lastSessionId: json['lastSessionId'] as String?,
  );

  final String id;
  final String name;
  final AgentLink link;
  final String command;
  final String url;
  final String token;
  final String? lastSessionId;

  AgentConfig copyWith({
    String? name,
    AgentLink? link,
    String? command,
    String? url,
    String? token,
    String? Function()? lastSessionId,
  }) => AgentConfig(
    id: id,
    name: name ?? this.name,
    link: link ?? this.link,
    command: command ?? this.command,
    url: url ?? this.url,
    token: token ?? this.token,
    lastSessionId: lastSessionId == null ? this.lastSessionId : lastSessionId(),
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'link': link.name,
    'command': command,
    'url': url,
    'token': token,
    'lastSessionId': ?lastSessionId,
  };

  /// Text for the user when the settings cannot work, otherwise null.
  String? get problem {
    if (link == AgentLink.command) {
      if (!StdioTransport.isSupported) {
        return 'Agents cannot run as a command on this device. '
            'Use a network address.';
      }
      return splitCommandLine(command).isEmpty ? 'Enter a command' : null;
    }
    final uri = Uri.tryParse(url.trim());
    if (uri == null ||
        uri.host.isEmpty ||
        (uri.scheme != 'ws' && uri.scheme != 'wss')) {
      return 'Enter an address like ws://192.168.0.10:8765/acp';
    }
    return null;
  }

  /// Agents offered on a computer. They need Node.js and their own login.
  static const presets = [
    AgentConfig(
      id: 'claude',
      name: 'Claude',
      link: AgentLink.command,
      command: 'npx -y @agentclientprotocol/claude-agent-acp',
    ),
    AgentConfig(
      id: 'codex',
      name: 'Codex',
      link: AgentLink.command,
      command: 'npx -y @agentclientprotocol/codex-acp',
    ),
    AgentConfig(
      id: 'gemini',
      name: 'Gemini',
      link: AgentLink.command,
      command: 'npx -y @google/gemini-cli --acp',
    ),
    AgentConfig(
      id: 'opencode',
      name: 'OpenCode',
      link: AgentLink.command,
      command: 'npx -y opencode-ai acp',
    ),
  ];
}

/// Saved agents and the panel's preferences.
class AgentStore {
  static const _agentsKey = 'acp.agents';
  static const _selectedKey = 'acp.selected';
  static const _autoApproveKey = 'acp.autoApproveEditorTools';

  static Future<(List<AgentConfig>, String?, bool)> load() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_agentsKey);
    var agents = <AgentConfig>[];
    if (raw != null) {
      try {
        agents = [
          for (final a in jsonDecode(raw) as List)
            AgentConfig.fromJson(a as Map<String, dynamic>),
        ];
      } catch (_) {
        // unreadable settings: start from the defaults
      }
    } else if (StdioTransport.isSupported) {
      agents = [...AgentConfig.presets];
    }
    return (
      agents,
      prefs.getString(_selectedKey),
      prefs.getBool(_autoApproveKey) ?? true,
    );
  }

  static Future<void> save(
    List<AgentConfig> agents,
    String? selected,
    bool autoApprove,
  ) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _agentsKey,
      jsonEncode([for (final a in agents) a.toJson()]),
    );
    if (selected != null) await prefs.setString(_selectedKey, selected);
    await prefs.setBool(_autoApproveKey, autoApprove);
  }
}
