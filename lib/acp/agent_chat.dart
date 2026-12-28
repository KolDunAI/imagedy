import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:agent_client_protocol_chat/agent_client_protocol_chat.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import 'editor_tools.dart';
import 'mcp_server.dart';

/// The chat inside the app, from the shared package agent_client_protocol_chat:
/// ACP agents, models by API key, and access for a phone through this
/// computer. The agent gets the editor's tools only, none that touch files:
/// they run without a question.
class AgentChat {
  AgentChat({
    required McpToolServer server,
    required Iterable<McpTool> tools,
    required this.canvasPng,
    required AgentStore store,
    required Directory folder,
    String? Function()? describe,
    @visibleForTesting
    Future<MessageChannel> Function(AgentConfig a, String cwd)? channelFactory,
  }) {
    const app = AcpAppInfo(id: 'multiedy', title: 'Multiedy');
    final folders = workspacesIn(folder);
    system = AgentSystem(
      app: app,
      store: store,
      workspace: folders,
      tools: [for (final t in tools) _adapt(server, t)],
      systemPrompt: editorInstructions,
      instructions: editorInstructions,
      contextProvider: describe,
      // every step can be undone
      approveToolsByDefault: true,
      channelFactory: channelFactory,
    );
    bridge = AcpBridge(
      app: app,
      store: store,
      agent: () => system.bridgeAgent,
      workspace: folders,
    );
    if (bridge.enabled) unawaited(bridge.start());
  }

  /// Settings and conversations go to the folder of the app; without one
  /// (tests) they last until the app closes.
  static Future<AgentChat> open({
    required McpToolServer server,
    required Iterable<McpTool> tools,
    required Future<Uint8List> Function() canvasPng,
    String? Function()? describe,
  }) async {
    Directory folder;
    AgentStore store;
    try {
      final dir = await getApplicationSupportDirectory();
      folder = Directory('${dir.path}/agent');
      store = FileAgentStore(File('${folder.path}/agents.json'));
    } catch (_) {
      folder = Directory('${Directory.systemTemp.path}/multiedy-agent');
      store = MemoryAgentStore();
    }
    return AgentChat(
      server: server,
      tools: tools,
      canvasPng: canvasPng,
      describe: describe,
      store: store,
      folder: folder,
    );
  }

  late final AgentSystem system;
  late final AcpBridge bridge;

  /// The open picture, to attach to a message.
  final Future<Uint8List> Function() canvasPng;

  /// Android drops the connection while the app is in the background.
  Future<void> resume() async {
    if (system.state == AgentState.failed) await system.connect();
  }

  void dispose() {
    bridge.dispose();
    system.dispose();
  }

  /// Calls go through the queue of [server], which outside control uses too:
  /// both change the same document.
  static AgentTool _adapt(McpToolServer server, McpTool tool) => AgentTool(
    name: tool.name,
    description: tool.description,
    parameters: tool.inputSchema,
    readOnly: tool.readOnly,
    title: (_) => tool.title,
    run: (args) async {
      final result = await server.callTool(tool, args);
      return ToolOutput(
        [
          for (final c in result.content)
            if (c['type'] == 'text') '${c['text']}',
        ].join('\n'),
        images: [
          for (final c in result.content)
            if (c['type'] == 'image') base64Decode('${c['data']}'),
        ],
        isError: result.isError,
      );
    },
  );
}
