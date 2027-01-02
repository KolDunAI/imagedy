import 'dart:io';

import 'package:flutter/services.dart';
import 'package:glass_ui/glass_ui.dart';
import 'package:material_ui/material_ui.dart';

import '../control/app_control.dart';
import 'app_icons.dart';

/// Header button of the project list and the editor: lit while an agent may
/// control the app.
class ControlButton extends StatelessWidget {
  const ControlButton({
    super.key,
    this.control,
    this.small = false,
    this.onChat,
  });

  final AppControl? control;
  final bool small;

  /// Opens the chat with an ACP agent (only next to a picture).
  final VoidCallback? onChat;

  @override
  Widget build(BuildContext context) {
    final ctl = control ?? AppControl.instance;
    return ListenableBuilder(
      listenable: ctl,
      builder: (context, _) => GlassButton(
        key: const ValueKey('agentControl'),
        icon: AppIcons.robot,
        tooltip: ctl.running ? 'Claude control: on' : 'Claude control: off',
        small: small,
        flat: small,
        active: ctl.running,
        onPressed: () => showDialog<void>(
          context: context,
          builder: (_) => ControlDialog(control: ctl, onChat: onChat),
        ),
      ),
    );
  }
}

class ControlDialog extends StatelessWidget {
  const ControlDialog({super.key, required this.control, this.onChat});
  final AppControl control;
  final VoidCallback? onChat;

  Future<void> _copy(BuildContext context, String text) async {
    await Clipboard.setData(ClipboardData(text: text));
    if (!context.mounted) return;
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(glassSnackBar('Copied'));
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: control,
    builder: (context, _) {
      final p = GlassScope.paletteOf(context);
      final muted = TextStyle(fontSize: 12.5, color: p.textMuted);
      final phone = Platform.isAndroid || Platform.isIOS;
      final url = control.url;
      final command =
          'claude mcp add --transport http multiedy $url '
          '--header "Authorization: Bearer ${control.token}"';
      return GlassDialog(
        title: const Text('Claude control'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Expanded(
                  child: Text(
                    'Let Claude control Multiedy',
                    style: TextStyle(fontSize: 15),
                  ),
                ),
                GlassSwitch(
                  key: const ValueKey('agentControlSwitch'),
                  value: control.running,
                  onChanged: control.setEnabled,
                ),
              ],
            ),
            Text(
              'Claude can then open and edit pictures here with the same '
              'tools as you. Every step can be undone. It also reads image '
              'files you name and writes exports. Only programs on this '
              'device that know the secret key can connect.',
              style: muted,
            ),
            if (control.error != null) ...[
              const SizedBox(height: 10),
              Text(control.error!, style: const TextStyle(color: Colors.red)),
            ],
            if (control.running) ...[
              const SizedBox(height: 14),
              SelectableText('Address: $url'),
              if (phone) ...[
                const SizedBox(height: 6),
                Text(
                  'From a computer: connect the phone by USB and run\n'
                  'adb forward tcp:${url!.port} tcp:${url.port}',
                  style: muted,
                ),
              ],
              if (control.lastAction != null) ...[
                const SizedBox(height: 6),
                Text('Last step: ${control.lastAction}', style: muted),
              ],
              const SizedBox(height: 10),
              GlassButton(
                icon: AppIcons.copy,
                label: 'Copy command for Claude Code',
                tooltip: 'Contains the secret key',
                onPressed: () => _copy(context, command),
              ),
            ],
            if (onChat != null) ...[
              const SizedBox(height: 14),
              GlassButton(
                key: const ValueKey('openAgentChat'),
                icon: AppIcons.chat,
                label: 'Chat with an agent here…',
                tooltip: 'Claude, Codex, Gemini and others over ACP',
                onPressed: () {
                  Navigator.pop(context);
                  onChat!();
                },
              ),
            ],
          ],
        ),
        actions: [
          GlassTextButton(
            primary: true,
            onPressed: () => Navigator.pop(context),
            child: const Text('Done'),
          ),
        ],
      );
    },
  );
}
