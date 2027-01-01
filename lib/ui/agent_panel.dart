import 'package:agent_client_protocol_chat/agent_client_protocol_chat.dart';
import 'package:glass_ui/glass_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../acp/agent_chat.dart';
import 'app_icons.dart';

/// The panel of agent_client_protocol_chat on glass. The package speaks
/// Russian, so the texts given to it here are Russian too.
class EditorAgentPanel extends StatelessWidget {
  const EditorAgentPanel({
    super.key,
    required this.chat,
    required this.onClose,
  });

  final Future<AgentChat> chat;
  final VoidCallback onClose;

  /// The accent colour is too pale for text on glass.
  static Widget _readable(BuildContext context, Widget child) => Theme(
    data: Theme.of(context).copyWith(
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: GlassScope.paletteOf(context).text,
        ),
      ),
    ),
    child: child,
  );

  @override
  Widget build(BuildContext context) => GlassCard(
    key: const ValueKey('agentPanel'),
    padding: EdgeInsets.zero,
    child: FutureBuilder(
      future: chat,
      builder: (context, snapshot) {
        final chat = snapshot.data;
        if (chat == null) {
          return const Center(child: CircularProgressIndicator());
        }
        return _readable(
          context,
          AgentPanel(
            system: chat.system,
            bridge: canRunLocalAgents ? chat.bridge : null,
            onClose: onClose,
            attachments: [
              ChatAttachment(
                'Картинка с холста',
                AppIcons.image,
                chat.canvasPng,
              ),
            ],
            ui: AgentUi(
              introText:
                  'Агент правит открытую картинку, каждый шаг можно отменить. '
                  'Чем подключиться?',
              emptyText: 'Напишите, что сделать с картинкой.',
              suggestions: const [
                'Сделай фон размытым',
                'Убери лишние предметы на фоне',
              ],
              openUrl: (u) =>
                  launchUrl(u, mode: LaunchMode.externalApplication),
              dialogBuilder: (context, title, child) => _readable(
                context,
                GlassDialog(title: Text(title), maxWidth: 520, content: child),
              ),
            ),
          ),
        );
      },
    ),
  );
}
