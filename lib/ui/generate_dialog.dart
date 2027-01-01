import 'dart:io';

import 'package:glass_ui/glass_ui.dart';
import 'package:material_ui/material_ui.dart';

import '../ai/image_generator.dart';
import '../state/editor_controller.dart';
import 'app_icons.dart';

/// "Generate picture": prompt, model with its one-time download, progress.
/// True when the layer was added, false when the canvas changed meanwhile,
/// null when closed.
Future<bool?> showGenerateDialog(BuildContext context, EditorController c) =>
    showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _GenerateDialog(controller: c),
    );

class _GenerateDialog extends StatefulWidget {
  const _GenerateDialog({required this.controller});
  final EditorController controller;

  @override
  State<_GenerateDialog> createState() => _GenerateDialogState();
}

class _GenerateDialogState extends State<_GenerateDialog> {
  /// The larger model does not fit into the memory of a phone.
  static final _models = Platform.isAndroid || Platform.isIOS
      ? const [GeneratorModel.fast]
      : GeneratorModel.values;

  /// Kept for the next try.
  static String _lastPrompt = '';
  static GeneratorModel _model = GeneratorModel.fast;

  final _prompt = TextEditingController(text: _lastPrompt);
  bool _ready = true;
  bool _busy = false;
  bool _downloading = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _check();
  }

  @override
  void dispose() {
    _prompt.dispose();
    super.dispose();
  }

  Future<void> _check() async {
    final model = _model;
    final ready =
        widget.controller.generateOverride != null || await model.downloaded();
    if (mounted && model == _model) setState(() => _ready = ready);
  }

  Future<void> _run() async {
    final text = _prompt.text.trim();
    if (text.isEmpty || _busy) return;
    _lastPrompt = text;
    final model = _model;
    setState(() {
      _busy = true;
      _downloading = !_ready;
      _error = null;
    });
    try {
      if (!_ready) {
        final ok = await model.download();
        // closed meanwhile: the model is there for the next time
        if (!mounted) return;
        if (!ok) {
          _error = 'The download failed. Check the connection and try again.';
          return;
        }
        setState(() {
          _ready = true;
          _downloading = false;
        });
      }
      final layer = await widget.controller.generateLayer(text, model: model);
      if (mounted) Navigator.pop(context, layer != null);
    } catch (e) {
      _error = 'The model failed: $e';
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _downloading = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = GlassScope.paletteOf(context);
    final note = TextStyle(fontSize: 12.5, color: p.textMuted);
    final mb = _model.megabytes;
    return GlassDialog(
      title: const Text('Generate picture'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            key: const ValueKey('generate.prompt'),
            controller: _prompt,
            enabled: !_busy,
            minLines: 2,
            maxLines: 4,
            decoration: const InputDecoration(
              labelText: 'What to show, in English',
              hintText: 'a red fox in a snowy forest, photo',
              border: OutlineInputBorder(),
            ),
          ),
          if (_models.length > 1) ...[
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final m in _models)
                  GlassButton(
                    key: ValueKey('generate.${m.name}'),
                    icon: m == GeneratorModel.fast
                        ? AppIcons.fast
                        : AppIcons.ai,
                    label: m.label,
                    tooltip: m.label,
                    small: true,
                    active: m == _model,
                    onPressed: _busy
                        ? null
                        : () {
                            setState(() => _model = m);
                            _check();
                          },
                  ),
              ],
            ),
          ],
          const SizedBox(height: 10),
          Text(
            widget.controller.hasSelection
                ? 'The picture goes into the selection, on a new layer.'
                : 'The picture goes on a new layer.',
            style: note,
          ),
          if (_model == GeneratorModel.quality)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                'Needs about 9 GB of free memory and takes a minute or two.',
                style: note,
              ),
            ),
          if (!_ready)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                'The model is downloaded once, $mb MB, and then works '
                'offline.',
                style: note,
              ),
            ),
          if (_busy) ...[
            const SizedBox(height: 12),
            ListenableBuilder(
              listenable: Listenable.merge([
                widget.controller,
                _model.downloadProgress,
              ]),
              builder: (_, _) {
                final loaded = _model.downloadProgress.value;
                final v = _downloading
                    ? loaded
                    : widget.controller.generateProgress ?? 0;
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    LinearProgressIndicator(value: v == 0 ? null : v),
                    const SizedBox(height: 6),
                    Text(
                      _downloading
                          ? 'Downloading ${(loaded * mb).round()} / $mb MB. '
                                'You can close this window, the download '
                                'goes on.'
                          : 'Generating…',
                      style: note,
                    ),
                  ],
                );
              },
            ),
          ],
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(_error!, style: note),
            ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: _busy && !_downloading
              ? null
              : () => Navigator.pop(context),
          child: Text(_downloading ? 'Close' : 'Cancel'),
        ),
        ListenableBuilder(
          listenable: _prompt,
          builder: (_, _) => FilledButton(
            onPressed: _busy || _prompt.text.trim().isEmpty ? null : _run,
            child: Text(_ready ? 'Generate' : 'Download and generate'),
          ),
        ),
      ],
    );
  }
}
