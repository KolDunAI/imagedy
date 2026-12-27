import 'dart:async';

import 'package:flutter/services.dart';
import 'package:glass_ui/glass_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../acp/agent_config.dart';
import '../acp/agent_controller.dart';
import '../acp/mcp_server.dart' show randomToken;
import '../acp/transports.dart' show StdioTransport;

/// Chat with an ACP agent that edits the open picture. Everything works by
/// touch; the panel leaves the canvas visible so the work can be watched.
const _danger = Color(0xFFE5534B);

class AgentPanel extends StatefulWidget {
  const AgentPanel({
    super.key,
    required this.agent,
    required this.onClose,
    this.canRevertTurn = false,
    this.onRevertTurn,
  });

  final AgentController agent;
  final VoidCallback onClose;

  /// The picture before the last request can be brought back.
  final bool canRevertTurn;
  final VoidCallback? onRevertTurn;

  @override
  State<AgentPanel> createState() => _AgentPanelState();
}

class _AgentPanelState extends State<AgentPanel> {
  final _input = TextEditingController();
  final _scroll = ScrollController();
  int _shownLength = 0;

  AgentController get a => widget.agent;

  @override
  void initState() {
    super.initState();
    a.addListener(_onChange);
    a.load();
  }

  @override
  void didUpdateWidget(AgentPanel old) {
    super.didUpdateWidget(old);
    if (old.agent != a) {
      old.agent.removeListener(_onChange);
      a.addListener(_onChange);
    }
  }

  @override
  void dispose() {
    a.removeListener(_onChange);
    _input.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _onChange() {
    if (!mounted) return;
    final length = a.entries.fold<int>(
      a.entries.length + (a.permission == null ? 0 : 1),
      (sum, e) => sum + e.text.length + e.images.length,
    );
    // Follow new text unless the user has scrolled up to read.
    final follow =
        length != _shownLength &&
        (!_scroll.hasClients ||
            _scroll.position.maxScrollExtent - _scroll.position.pixels < 80);
    _shownLength = length;
    setState(() {});
    if (follow) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_scroll.hasClients) {
          _scroll.jumpTo(_scroll.position.maxScrollExtent);
        }
      });
    }
  }

  void _send() {
    final text = _input.text;
    if (text.trim().isEmpty || !a.isReady) return;
    _input.clear();
    FocusScope.of(context).unfocus(); // give the canvas its space back
    a.send(text);
  }

  Future<void> _editAgent([AgentConfig? existing]) async {
    final result = await showDialog<AgentConfig>(
      context: context,
      builder: (_) => AgentConfigDialog(existing: existing),
    );
    if (result != null) await a.saveAgent(result);
  }

  @override
  Widget build(BuildContext context) {
    final p = GlassScope.paletteOf(context);
    return GlassCard(
      key: const ValueKey('agentPanel'),
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _header(p),
          const SizedBox(height: 4),
          Expanded(child: _body(p)),
          if (a.error != null) _errorLine(p),
          if (a.permission != null)
            _PermissionCard(
              key: ObjectKey(a.permission),
              agent: a,
              prompt: a.permission!,
            )
          else if (a.elicitation != null)
            _ElicitationCard(
              key: ObjectKey(a.elicitation),
              agent: a,
              prompt: a.elicitation!,
            )
          else if (a.isConnected)
            _composer(p),
        ],
      ),
    );
  }

  Widget _header(GlassPalette p) {
    final subtitle = switch (a.status) {
      AgentStatus.disconnected => 'Not connected',
      AgentStatus.connecting => 'Connecting…',
      AgentStatus.needsLogin => 'Login needed',
      AgentStatus.ready => a.sessionTitle ?? 'Ready',
      AgentStatus.working => 'Working…',
    };
    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                a.isConnected ? a.agentTitle : 'Agent',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                  color: p.text,
                ),
              ),
              Text(
                subtitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12, color: p.textMuted),
              ),
            ],
          ),
        ),
        if (widget.canRevertTurn && !a.isWorking)
          GlassButton(
            key: const ValueKey('agent.revert'),
            icon: Icons.restore,
            tooltip: 'Undo everything from the last request',
            small: true,
            flat: true,
            onPressed: widget.onRevertTurn,
          ),
        if (a.isConnected)
          GlassButton(
            key: const ValueKey('agent.settings'),
            icon: Icons.tune,
            tooltip: 'Agent settings',
            small: true,
            flat: true,
            onPressed: () => showDialog<void>(
              context: context,
              builder: (_) => _AgentSettingsDialog(agent: a),
            ),
          ),
        if (a.isConnected)
          GlassButton(
            key: const ValueKey('agent.newChat'),
            icon: Icons.add_comment_outlined,
            tooltip: 'New conversation',
            small: true,
            flat: true,
            onPressed: a.isReady ? a.newSession : null,
          ),
        GlassButton(
          key: const ValueKey('agent.close'),
          icon: Icons.close,
          tooltip: 'Close panel',
          small: true,
          flat: true,
          onPressed: widget.onClose,
        ),
      ],
    );
  }

  Widget _errorLine(GlassPalette p) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 6),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(Icons.error_outline, size: 18, color: _danger),
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            a.error!,
            maxLines: 5,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 12.5, color: _danger),
          ),
        ),
      ],
    ),
  );

  Widget _body(GlassPalette p) {
    if (a.status == AgentStatus.connecting && a.entries.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }
    if (a.status == AgentStatus.needsLogin) return _login(p);
    if (a.status == AgentStatus.disconnected && a.entries.isEmpty) {
      return _agentList(p);
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: a.entries.isEmpty
              ? Center(
                  child: Text(
                    'Tell the agent what to do with the picture.\n'
                    'For example: “Blur the background behind the people”.',
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 13, color: p.textMuted),
                  ),
                )
              : ListView.builder(
                  controller: _scroll,
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  itemCount: a.entries.length,
                  itemBuilder: (_, i) => _EntryView(entry: a.entries[i]),
                ),
        ),
        if (a.plan.isNotEmpty) _PlanView(plan: a.plan),
        if (a.status == AgentStatus.disconnected)
          Row(
            children: [
              Expanded(
                child: FilledButton(
                  key: const ValueKey('agent.reconnect'),
                  onPressed: a.connect,
                  child: const Text('Reconnect'),
                ),
              ),
              const SizedBox(width: 8),
              OutlinedButton(
                onPressed: () => setState(a.entries.clear),
                child: const Text('Agents'),
              ),
            ],
          ),
      ],
    );
  }

  Widget _login(GlassPalette p) => ListView(
    children: [
      Text(
        a.loginMethods.isEmpty
            ? 'The agent is not logged in. Log in to it in a terminal on the '
                  'computer where it runs, then try again.'
            : 'Choose how to log in to the agent.',
        style: TextStyle(fontSize: 13.5, color: p.text),
      ),
      const SizedBox(height: 10),
      for (final m in a.loginMethods)
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: FilledButton(
            onPressed: () => a.login('${m['id']}'),
            child: Text('${m['name']}'),
          ),
        ),
      if (a.loginMethods.isEmpty)
        FilledButton(
          onPressed: () async {
            await a.disconnect();
            await a.connect();
          },
          child: const Text('Try again'),
        ),
      TextButton(onPressed: a.disconnect, child: const Text('Disconnect')),
    ],
  );

  Widget _agentList(GlassPalette p) => ListView(
    children: [
      if (a.agents.isEmpty)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Text(
            StdioTransport.isSupported
                ? 'Add an agent to let it edit the picture for you.'
                : 'The agent runs on your computer. Start the bridge there '
                      '(tool/acp_bridge.dart in the Multiedy folder) and add '
                      'the address and token it prints.',
            style: TextStyle(fontSize: 13, color: p.textMuted),
          ),
        ),
      for (final config in a.agents)
        ListTile(
          key: ValueKey('agent.item.${config.id}'),
          contentPadding: const EdgeInsets.symmetric(horizontal: 4),
          selected: config.id == a.selected?.id,
          leading: Icon(
            config.link == AgentLink.command
                ? Icons.computer
                : Icons.wifi_tethering,
          ),
          title: Text(config.name),
          subtitle: Text(
            config.link == AgentLink.command ? config.command : config.url,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          onTap: () async {
            await a.selectAgent(config.id);
            await a.connect();
          },
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              IconButton(
                icon: const Icon(Icons.edit_outlined, size: 20),
                tooltip: 'Edit',
                onPressed: () => _editAgent(config),
              ),
              IconButton(
                icon: const Icon(Icons.delete_outline, size: 20),
                tooltip: 'Remove',
                onPressed: () => a.removeAgent(config.id),
              ),
            ],
          ),
        ),
      const SizedBox(height: 6),
      OutlinedButton.icon(
        key: const ValueKey('agent.add'),
        onPressed: _editAgent,
        icon: const Icon(Icons.add),
        label: const Text('Add agent'),
      ),
    ],
  );

  Widget _composer(GlassPalette p) => Padding(
    padding: const EdgeInsets.only(top: 8),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        if (a.canSendImages)
          GlassButton(
            key: const ValueKey('agent.attach'),
            icon: Icons.image_outlined,
            tooltip: a.attachCanvas
                ? 'The picture is sent with the message'
                : 'Send the picture with the message',
            active: a.attachCanvas,
            small: true,
            onPressed: () => a.setAttachCanvas(!a.attachCanvas),
          ),
        if (a.commands.isNotEmpty)
          GlassButton(
            key: const ValueKey('agent.commands'),
            icon: Icons.bolt_outlined,
            tooltip: 'Agent commands',
            small: true,
            onPressed: _pickCommand,
          ),
        const SizedBox(width: 6),
        Expanded(
          child: TextField(
            key: const ValueKey('agent.input'),
            controller: _input,
            minLines: 1,
            maxLines: 4,
            textCapitalization: TextCapitalization.sentences,
            decoration: const InputDecoration(
              hintText: 'What should be done?',
              isDense: true,
            ),
          ),
        ),
        const SizedBox(width: 6),
        a.isWorking
            ? GlassButton(
                key: const ValueKey('agent.stop'),
                icon: Icons.stop_rounded,
                tooltip: 'Stop',
                danger: true,
                onPressed: a.stop,
              )
            : GlassButton(
                key: const ValueKey('agent.send'),
                icon: Icons.arrow_upward_rounded,
                tooltip: 'Send',
                primary: true,
                onPressed: _send,
              ),
      ],
    ),
  );

  Future<void> _pickCommand() async {
    final picked = await showDialog<AgentCommand>(
      context: context,
      builder: (ctx) => GlassDialog(
        title: const Text('Agent commands'),
        maxWidth: 460,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final c in a.commands)
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text('/${c.name}'),
                subtitle: Text(
                  c.description,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                onTap: () => Navigator.of(ctx).pop(c),
              ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Cancel'),
          ),
        ],
      ),
    );
    if (picked != null) _input.text = '/${picked.name} ';
  }
}

class _EntryView extends StatefulWidget {
  const _EntryView({required this.entry});
  final AgentEntry entry;
  @override
  State<_EntryView> createState() => _EntryViewState();
}

class _EntryViewState extends State<_EntryView> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final p = GlassScope.paletteOf(context);
    final e = widget.entry;
    final images = [
      for (final bytes in e.images)
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(10),
            child: Image.memory(
              bytes,
              height: 140,
              fit: BoxFit.contain,
              alignment: Alignment.centerLeft,
              cacheHeight: 420,
              gaplessPlayback: true,
              errorBuilder: (_, _, _) => const SizedBox.shrink(),
            ),
          ),
        ),
    ];
    switch (e.kind) {
      case EntryKind.user:
        return Align(
          alignment: Alignment.centerRight,
          child: Container(
            margin: const EdgeInsets.fromLTRB(36, 6, 0, 6),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: p.accent.withValues(alpha: 0.18),
              borderRadius: BorderRadius.circular(14),
            ),
            child: Text(e.text, style: TextStyle(fontSize: 14, color: p.text)),
          ),
        );
      case EntryKind.agent:
        return GestureDetector(
          // selection handles would fight with scrolling on a phone
          onLongPress: () => _copy(context, e.text),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text.rich(
                  _markdown(e.text.trim(), p),
                  style: TextStyle(fontSize: 14, height: 1.35, color: p.text),
                ),
                ...images,
              ],
            ),
          ),
        );
      case EntryKind.notice:
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Text(
            e.text,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 12.5,
              color: e.isError ? _danger : p.textMuted,
            ),
          ),
        );
      case EntryKind.thought || EntryKind.tool:
        final isTool = e.kind == EntryKind.tool;
        final (icon, color) = !isTool
            ? (Icons.psychology_outlined, p.textMuted)
            : switch (e.status) {
                'completed' => (Icons.check_circle_outline, p.accent),
                'failed' => (Icons.error_outline, _danger),
                'cancelled' => (Icons.block, p.textMuted),
                _ => (Icons.pending_outlined, p.textMuted),
              };
        return InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: () => setState(() => _open = !_open),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 5),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(icon, size: 17, color: color),
                    const SizedBox(width: 7),
                    Expanded(
                      child: Text(
                        isTool ? toolTitle(e.title) : 'Thinking',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 13, color: p.textMuted),
                      ),
                    ),
                    Icon(
                      _open ? Icons.expand_less : Icons.expand_more,
                      size: 17,
                      color: p.textMuted,
                    ),
                  ],
                ),
                if (_open && e.text.trim().isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(left: 24, top: 4),
                    child: Text(
                      e.text.trim(),
                      style: TextStyle(fontSize: 12.5, color: p.textMuted),
                    ),
                  ),
                if (_open) ...images,
              ],
            ),
          ),
        );
    }
  }

  Future<void> _copy(BuildContext context, String text) async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    await Clipboard.setData(ClipboardData(text: text));
    messenger?.showSnackBar(const SnackBar(content: Text('Copied')));
  }
}

/// "mcp__multiedy__apply_filter" -> "Apply filter"
String toolTitle(String raw) {
  if (raw.isEmpty) return 'Tool';
  if (!raw.startsWith('mcp__')) return raw;
  final name = raw.split('__').last.replaceAll('_', ' ').trim();
  return name.isEmpty ? raw : name[0].toUpperCase() + name.substring(1);
}

/// Bold and inline code only: chat answers are short prose.
TextSpan _markdown(String text, GlassPalette p) {
  final spans = <InlineSpan>[];
  var last = 0;
  for (final m in RegExp(r'\*\*(.+?)\*\*|`([^`\n]+)`').allMatches(text)) {
    if (m.start > last)
      spans.add(TextSpan(text: text.substring(last, m.start)));
    spans.add(
      m.group(1) != null
          ? TextSpan(
              text: m.group(1),
              style: const TextStyle(fontWeight: FontWeight.w700),
            )
          : TextSpan(
              text: m.group(2),
              style: TextStyle(fontFamily: 'monospace', color: p.accent),
            ),
    );
    last = m.end;
  }
  if (last < text.length) spans.add(TextSpan(text: text.substring(last)));
  return TextSpan(children: spans);
}

class _PlanView extends StatelessWidget {
  const _PlanView({required this.plan});
  final List<AgentPlanEntry> plan;

  @override
  Widget build(BuildContext context) {
    final p = GlassScope.paletteOf(context);
    return ConstrainedBox(
      constraints: const BoxConstraints(maxHeight: 110),
      child: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (final e in plan)
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(
                    switch (e.status) {
                      'completed' => Icons.check_circle,
                      'in_progress' => Icons.timelapse,
                      _ => Icons.radio_button_unchecked,
                    },
                    size: 15,
                    color: e.status == 'pending' ? p.textMuted : p.accent,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      e.content,
                      style: TextStyle(fontSize: 12.5, color: p.text),
                    ),
                  ),
                ],
              ),
          ],
        ),
      ),
    );
  }
}

class _PermissionCard extends StatelessWidget {
  const _PermissionCard({super.key, required this.agent, required this.prompt});
  final AgentController agent;
  final PermissionPrompt prompt;

  @override
  Widget build(BuildContext context) {
    final p = GlassScope.paletteOf(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 6),
        Text(
          'Allow “${toolTitle(prompt.title)}”?',
          style: TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w700,
            color: p.text,
          ),
        ),
        if (prompt.details.isNotEmpty)
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 90),
            child: SingleChildScrollView(
              child: Text(
                prompt.details,
                style: TextStyle(
                  fontSize: 12,
                  fontFamily: 'monospace',
                  color: p.textMuted,
                ),
              ),
            ),
          ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 6,
          children: [
            for (final o in prompt.options)
              o.kind == 'allow_once'
                  ? FilledButton(
                      onPressed: () => agent.answerPermission(prompt, o.id),
                      child: Text(o.name),
                    )
                  : OutlinedButton(
                      onPressed: () => agent.answerPermission(prompt, o.id),
                      child: Text(o.name),
                    ),
            TextButton(onPressed: agent.stop, child: const Text('Stop')),
          ],
        ),
      ],
    );
  }
}

/// A question of the agent: a small form or a link to open.
class _ElicitationCard extends StatefulWidget {
  const _ElicitationCard({
    super.key,
    required this.agent,
    required this.prompt,
  });
  final AgentController agent;
  final ElicitationPrompt prompt;
  @override
  State<_ElicitationCard> createState() => _ElicitationCardState();
}

class _ElicitationCardState extends State<_ElicitationCard> {
  final Map<String, Object?> _values = {};
  String? _problem;

  Map<String, dynamic> get _properties {
    final raw = widget.prompt.schema['properties'];
    return raw is Map<String, dynamic> ? raw : const {};
  }

  List<Object?> get _required {
    final raw = widget.prompt.schema['required'];
    return raw is List ? raw : const [];
  }

  @override
  void initState() {
    super.initState();
    for (final e in _properties.entries) {
      final value = e.value;
      if (value is! Map) continue;
      _values[e.key] =
          value['default'] ?? (value['type'] == 'boolean' ? false : null);
    }
  }

  void _answer(String action, [Map<String, dynamic>? content]) =>
      widget.agent.answerElicitation(widget.prompt, {
        'action': action,
        'content': ?content,
      });

  Future<void> _submit() async {
    final url = widget.prompt.url;
    if (url != null) {
      final uri = Uri.tryParse(url);
      final web =
          uri != null && (uri.scheme == 'https' || uri.scheme == 'http');
      if (!web || !await launchUrl(uri, mode: LaunchMode.externalApplication)) {
        if (mounted) setState(() => _problem = 'Could not open the link');
        return;
      }
      _answer('accept');
      return;
    }
    final content = <String, dynamic>{};
    for (final e in _properties.entries) {
      final schema = e.value;
      if (schema is! Map) continue;
      final value = _values[e.key];
      final title = '${schema['title'] ?? e.key}';
      if (value == null || value == '' || (value is List && value.isEmpty)) {
        if (_required.contains(e.key)) {
          setState(() => _problem = 'Fill in “$title”');
          return;
        }
        continue;
      }
      if (schema['type'] == 'number' || schema['type'] == 'integer') {
        final n = value is num
            ? value
            : schema['type'] == 'integer'
            ? int.tryParse('$value'.trim())
            : double.tryParse('$value'.trim().replaceAll(',', '.'));
        final min = schema['minimum'], max = schema['maximum'];
        if (n == null || (min is num && n < min) || (max is num && n > max)) {
          setState(() => _problem = 'Check the number in “$title”');
          return;
        }
        content[e.key] = n;
      } else {
        content[e.key] = value;
      }
    }
    _answer('accept', content);
  }

  static List<(String, String)>? _choices(Object? schema) {
    if (schema is! Map) return null;
    final titled = schema['oneOf'] ?? schema['anyOf'];
    if (titled is List) {
      return [
        for (final o in titled)
          if (o is Map) ('${o['const']}', '${o['title'] ?? o['const']}'),
      ];
    }
    final plain = schema['enum'];
    return plain is List ? [for (final v in plain) ('$v', '$v')] : null;
  }

  Widget _field(String key, Map<dynamic, dynamic> schema, GlassPalette p) {
    final title = '${schema['title'] ?? key}';
    if (schema['type'] == 'boolean') {
      return SwitchListTile(
        contentPadding: EdgeInsets.zero,
        dense: true,
        title: Text(title),
        value: _values[key] == true,
        onChanged: (v) => setState(() => _values[key] = v),
      );
    }
    final many = schema['type'] == 'array';
    final choices = _choices(many ? schema['items'] : schema);
    if (choices != null) {
      final current = _values[key];
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: TextStyle(fontSize: 13, color: p.text)),
          Wrap(
            spacing: 6,
            children: [
              for (final (value, name) in choices)
                FilterChip(
                  label: Text(name),
                  selected: many
                      ? current is List && current.contains(value)
                      : current == value,
                  onSelected: (on) => setState(() {
                    if (!many) {
                      _values[key] = on ? value : null;
                      return;
                    }
                    final list = [...?(current as List?)];
                    on ? list.add(value) : list.remove(value);
                    _values[key] = list;
                  }),
                ),
            ],
          ),
        ],
      );
    }
    final number = schema['type'] == 'number' || schema['type'] == 'integer';
    return TextFormField(
      initialValue: _values[key] == null ? '' : '${_values[key]}',
      keyboardType: number
          ? const TextInputType.numberWithOptions(decimal: true, signed: true)
          : TextInputType.text,
      decoration: InputDecoration(
        labelText: title,
        helperText: schema['description'] as String?,
        isDense: true,
      ),
      onChanged: (v) => _values[key] = v,
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = GlassScope.paletteOf(context);
    final url = widget.prompt.url;
    return ConstrainedBox(
      constraints: const BoxConstraints(maxHeight: 260),
      child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const SizedBox(height: 6),
            Text(
              widget.prompt.message,
              style: TextStyle(fontSize: 14, color: p.text),
            ),
            if (url != null)
              Text(url, style: TextStyle(fontSize: 12, color: p.textMuted)),
            for (final e in _properties.entries)
              if (e.value is Map)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: _field(e.key, e.value as Map, p),
                ),
            if (_problem != null)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  _problem!,
                  style: TextStyle(fontSize: 12.5, color: _danger),
                ),
              ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              children: [
                FilledButton(
                  onPressed: _submit,
                  child: Text(url == null ? 'Send' : 'Open link'),
                ),
                OutlinedButton(
                  onPressed: () => _answer('decline'),
                  child: const Text('Decline'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// Session settings of the agent, saved conversations, approvals.
class _AgentSettingsDialog extends StatefulWidget {
  const _AgentSettingsDialog({required this.agent});
  final AgentController agent;
  @override
  State<_AgentSettingsDialog> createState() => _AgentSettingsDialogState();
}

class _AgentSettingsDialogState extends State<_AgentSettingsDialog> {
  @override
  void initState() {
    super.initState();
    if (widget.agent.canOpenSessions) {
      unawaited(widget.agent.refreshSessions());
    }
  }

  @override
  Widget build(BuildContext context) {
    final a = widget.agent;
    return ListenableBuilder(
      listenable: a,
      builder: (context, _) {
        final p = GlassScope.paletteOf(context);
        final used = a.usedTokens, size = a.contextSize;
        return GlassDialog(
          title: Text(a.agentTitle),
          maxWidth: 480,
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final o in a.options)
                if (o.value is bool)
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(o.name),
                    value: o.value as bool,
                    onChanged: (v) => a.setOption(o, v),
                  )
                else
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(o.name),
                    trailing: DropdownButton<String>(
                      value: o.choices.any((c) => c.$1 == o.value)
                          ? o.value as String
                          : null,
                      hint: Text(o.valueName),
                      items: [
                        for (final (value, name) in o.choices)
                          DropdownMenuItem(value: value, child: Text(name)),
                      ],
                      onChanged: (v) {
                        if (v != null) a.setOption(o, v);
                      },
                    ),
                  ),
              SwitchListTile(
                key: const ValueKey('agent.autoApprove'),
                contentPadding: EdgeInsets.zero,
                title: const Text('Use Multiedy tools without asking'),
                subtitle: const Text(
                  'They only change this picture and can be undone',
                ),
                value: a.autoApproveEditorTools,
                onChanged: a.setAutoApprove,
              ),
              if (used != null && size != null && size > 0)
                Text(
                  'Context: ${(used * 100 / size).round()}%'
                  '${a.cost == null ? '' : ' · ${a.cost}'}',
                  style: TextStyle(fontSize: 12.5, color: p.textMuted),
                ),
              if (a.canListSessions &&
                  a.canOpenSessions &&
                  a.sessions.isNotEmpty) ...[
                const SizedBox(height: 10),
                const PanelLabel('Conversations'),
                for (final s in a.sessions.take(30))
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                    selected: s['sessionId'] == a.sessionId,
                    title: Text(
                      '${s['title'] ?? 'Untitled'}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    onTap: a.isReady
                        ? () {
                            Navigator.of(context).pop();
                            a.openSession(s['sessionId'] as String);
                          }
                        : null,
                    trailing:
                        a.canDeleteSessions && s['sessionId'] != a.sessionId
                        ? IconButton(
                            icon: const Icon(Icons.delete_outline, size: 20),
                            tooltip: 'Delete',
                            onPressed: () =>
                                a.deleteSession(s['sessionId'] as String),
                          )
                        : null,
                  ),
              ],
            ],
          ),
          actions: [
            if (a.canLogout)
              TextButton(
                onPressed: () {
                  Navigator.of(context).pop();
                  a.logout();
                },
                child: const Text('Log out'),
              ),
            TextButton(
              key: const ValueKey('agent.disconnect'),
              onPressed: () {
                Navigator.of(context).pop();
                a.disconnect();
                a.entries.clear();
              },
              child: const Text('Disconnect'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('Done'),
            ),
          ],
        );
      },
    );
  }
}

/// Add or edit an agent. Pops with the new [AgentConfig].
class AgentConfigDialog extends StatefulWidget {
  const AgentConfigDialog({super.key, this.existing});
  final AgentConfig? existing;
  @override
  State<AgentConfigDialog> createState() => _AgentConfigDialogState();
}

class _AgentConfigDialogState extends State<AgentConfigDialog> {
  late AgentConfig _config =
      widget.existing ??
      AgentConfig(
        id: randomToken(6),
        name: 'My agent',
        link: StdioTransport.isSupported
            ? AgentLink.command
            : AgentLink.network,
      );
  late final _name = TextEditingController(text: _config.name);
  late final _command = TextEditingController(text: _config.command);
  late final _url = TextEditingController(text: _config.url);
  late final _token = TextEditingController(text: _config.token);
  String? _problem;

  @override
  void dispose() {
    for (final c in [_name, _command, _url, _token]) {
      c.dispose();
    }
    super.dispose();
  }

  void _save() {
    final config = _config.copyWith(
      name: _name.text.trim().isEmpty ? 'Agent' : _name.text.trim(),
      command: _command.text.trim(),
      url: _url.text.trim(),
      token: _token.text.trim(),
      // another agent does not know the old conversation
      lastSessionId: () => null,
    );
    final problem = config.problem;
    if (problem != null) {
      setState(() => _problem = problem);
      return;
    }
    Navigator.of(context).pop(config);
  }

  @override
  Widget build(BuildContext context) {
    final p = GlassScope.paletteOf(context);
    final network = _config.link == AgentLink.network;
    return GlassDialog(
      title: Text(widget.existing == null ? 'Add agent' : 'Edit agent'),
      maxWidth: 460,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            key: const ValueKey('agentConfig.name'),
            controller: _name,
            decoration: const InputDecoration(labelText: 'Name'),
          ),
          const SizedBox(height: 10),
          if (StdioTransport.isSupported)
            GlassSegmented<AgentLink>(
              value: _config.link,
              onChanged: (v) =>
                  setState(() => _config = _config.copyWith(link: v)),
              items: const [
                (
                  value: AgentLink.command,
                  icon: Icons.computer,
                  label: 'Command',
                  showLabel: true,
                ),
                (
                  value: AgentLink.network,
                  icon: Icons.wifi_tethering,
                  label: 'Network',
                  showLabel: true,
                ),
              ],
            ),
          if (network) ...[
            TextField(
              key: const ValueKey('agentConfig.url'),
              controller: _url,
              keyboardType: TextInputType.url,
              autocorrect: false,
              decoration: const InputDecoration(
                labelText: 'Address',
                hintText: 'ws://192.168.0.10:8765/acp',
              ),
            ),
            TextField(
              key: const ValueKey('agentConfig.token'),
              controller: _token,
              autocorrect: false,
              enableSuggestions: false,
              decoration: const InputDecoration(labelText: 'Token'),
            ),
            const SizedBox(height: 8),
            Text(
              'Both are printed by the bridge on the computer: '
              'dart run tool/acp_bridge.dart. Phone and computer must be in '
              'the same network.',
              style: TextStyle(fontSize: 12.5, color: p.textMuted),
            ),
          ] else
            TextField(
              key: const ValueKey('agentConfig.command'),
              controller: _command,
              autocorrect: false,
              decoration: const InputDecoration(
                labelText: 'Command',
                hintText: 'npx -y @agentclientprotocol/claude-agent-acp',
              ),
            ),
          if (_problem != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                _problem!,
                style: TextStyle(fontSize: 12.5, color: _danger),
              ),
            ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const ValueKey('agentConfig.save'),
          onPressed: _save,
          child: const Text('Save'),
        ),
      ],
    );
  }
}
