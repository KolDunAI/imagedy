import 'dart:io';

import 'package:flutter/services.dart';
import 'package:glass_ui/glass_ui.dart';
import 'package:material_ui/material_ui.dart';

import '../cloud/cloud_dialog.dart';
import '../cloud/cloud_sync.dart';
import '../model/project_io.dart';
import '../ui/control_dialog.dart';
import '../ui/glass_settings.dart';
import 'project_library.dart';
import '../ui/app_icons.dart';

/// Project list (as in BlueSketchy): grid of preview cards, search, and
/// "New image" as the main action. Long press / right click on a
/// card: rename, duplicate, delete.
class ProjectsScreen extends StatefulWidget {
  const ProjectsScreen({
    super.key,
    required this.library,
    required this.onNew,
    required this.onImport,
    required this.onOpen,
    this.onCycleTheme,
    this.cloud,
  });

  final ProjectLibrary library;
  final VoidCallback onNew;

  /// New project from an image file.
  final VoidCallback onImport;
  final void Function(ProjectInfo e) onOpen;
  final VoidCallback? onCycleTheme;

  /// Sync with other devices.
  final CloudSync? cloud;

  @override
  State<ProjectsScreen> createState() => _ProjectsScreenState();
}

class _ProjectsScreenState extends State<ProjectsScreen> {
  String _q = '';

  @override
  Widget build(BuildContext context) {
    final p = GlassPalette.of(context);
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyN, control: true):
            widget.onNew,
        const SingleActivator(LogicalKeyboardKey.keyO, control: true):
            widget.onImport,
      },
      child: Scaffold(
        body: Stack(
          children: [
            const Positioned.fill(child: GlassBackground()),
            SafeArea(
              child: ListenableBuilder(
                listenable: widget.library,
                builder: (context, _) {
                  final q = _q.toLowerCase();
                  final list = widget.library.entries
                      .where(
                        (e) => q.isEmpty || e.title.toLowerCase().contains(q),
                      )
                      .toList();
                  return LayoutBuilder(
                    builder: (context, cons) {
                      final wide = cons.maxWidth >= 600;
                      return Center(
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 1400),
                          child: Padding(
                            padding: const EdgeInsets.all(12),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                GlassCard(
                                  blur: false,
                                  radius: Dims.headerRadius,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 12,
                                    vertical: 4,
                                  ),
                                  child: Row(
                                    children: [
                                      if (wide) ...[
                                        Icon(AppIcons.layers, color: p.accent),
                                        const SizedBox(width: 8),
                                        Text(
                                          'Multiedy',
                                          style: TextStyle(
                                            fontSize: 16,
                                            fontWeight: FontWeight.w800,
                                            color: p.text,
                                          ),
                                        ),
                                        const SizedBox(width: 16),
                                      ],
                                      Expanded(
                                        child: GlassTextField(
                                          key: const ValueKey('projectSearch'),
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 12,
                                            vertical: 9,
                                          ),
                                          prefix: Icon(
                                            AppIcons.search,
                                            size: 20,
                                            color: p.textMuted,
                                          ),
                                          hint: wide
                                              ? 'Search projects'
                                              : 'Search',
                                          onChanged: (v) =>
                                              setState(() => _q = v),
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      if (wide && widget.cloud != null)
                                        CloudButton(sync: widget.cloud!),
                                      const ControlButton(),
                                      const GlassTuningButton(),
                                      if (widget.onCycleTheme != null)
                                        GlassButton(
                                          icon: AppIcons.theme,
                                          tooltip: 'Theme',
                                          onPressed: widget.onCycleTheme,
                                        ),
                                      GlassButton(
                                        icon: AppIcons.openImage,
                                        label: wide ? 'Open image' : null,
                                        tooltip: 'New project from an image',
                                        onPressed: widget.onImport,
                                      ),
                                      const SizedBox(width: 4),
                                      GlassButton(
                                        icon: AppIcons.newDocument,
                                        label: wide ? 'New image' : null,
                                        tooltip: 'New image',
                                        primary: true,
                                        autofocus: true,
                                        onPressed: widget.onNew,
                                      ),
                                    ],
                                  ),
                                ),
                                // the header has no room for it on a phone
                                if (!wide && widget.cloud != null)
                                  Align(
                                    alignment: Alignment.centerLeft,
                                    child: Padding(
                                      padding: const EdgeInsets.only(top: 6),
                                      child: CloudButton(
                                        sync: widget.cloud!,
                                        labelled: true,
                                      ),
                                    ),
                                  ),
                                SizedBox(height: wide ? 12 : 6),
                                Expanded(
                                  child:
                                      widget.library.entries.isEmpty &&
                                          !widget.library.loading
                                      ? Center(
                                          child: Column(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              GlassButton(
                                                icon: AppIcons.newDocument,
                                                label: 'New image',
                                                tooltip: 'New image',
                                                primary: true,
                                                onPressed: widget.onNew,
                                              ),
                                              const SizedBox(height: 10),
                                              GlassButton(
                                                icon: Icons
                                                    .add_photo_alternate_outlined,
                                                label: 'Open image',
                                                tooltip:
                                                    'New project from an image',
                                                onPressed: widget.onImport,
                                              ),
                                            ],
                                          ),
                                        )
                                      : GridView.builder(
                                          physics:
                                              const ClampingScrollPhysics(),
                                          gridDelegate:
                                              const SliverGridDelegateWithMaxCrossAxisExtent(
                                                maxCrossAxisExtent: 320,
                                                mainAxisSpacing: 12,
                                                crossAxisSpacing: 12,
                                                childAspectRatio: 1.2,
                                              ),
                                          itemCount: list.length,
                                          itemBuilder: (context, i) =>
                                              StaggerIn(
                                                key: ValueKey(list[i].dir),
                                                delay: Duration(
                                                  milliseconds: 40 * (i % 12),
                                                ),
                                                child: _ProjectCard(
                                                  e: list[i],
                                                  stamp: widget.library.stamp,
                                                  library: widget.library,
                                                  cloud: widget.cloud,
                                                  onOpen: () =>
                                                      widget.onOpen(list[i]),
                                                ),
                                              ),
                                        ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      );
                    },
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ProjectCard extends StatelessWidget {
  const _ProjectCard({
    required this.e,
    required this.stamp,
    required this.library,
    required this.onOpen,
    this.cloud,
  });
  final ProjectInfo e;
  final CloudSync? cloud;
  final int stamp;
  final ProjectLibrary library;
  final VoidCallback onOpen;

  Future<void> _menu(BuildContext context, Offset pos) async {
    final v = await showGlassMenu<String>(context, pos, const [
      GlassMenuItem(value: 'rename', label: 'Rename', icon: AppIcons.edit),
      GlassMenuItem(value: 'dup', label: 'Duplicate', icon: AppIcons.copy),
      GlassMenuItem(
        value: 'delete',
        label: 'Delete',
        icon: AppIcons.trash,
        danger: true,
      ),
    ], width: 220);
    if (!context.mounted || v == null) return;
    switch (v) {
      case 'dup':
        await library.duplicate(e);
      case 'delete':
        final ok = await showDialog<bool>(
          context: context,
          builder: (context) => GlassDialog(
            title: Text('Delete "${e.title}"?'),
            content: Text(
              cloud?.connected ?? false
                  ? 'It will also be deleted on your other devices. The bin '
                        'of Google Drive keeps it for 30 days.'
                  : 'The project will be deleted for good.',
            ),
            actions: [
              GlassTextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('Cancel'),
              ),
              GlassTextButton(
                primary: true,
                onPressed: () => Navigator.pop(context, true),
                child: const Text('Delete'),
              ),
            ],
          ),
        );
        if (ok == true) await library.delete(e);
      case 'rename':
        final t = TextEditingController(text: e.title);
        final name = await showDialog<String>(
          context: context,
          builder: (context) => GlassDialog(
            title: const Text('Rename'),
            content: GlassTextField(
              controller: t,
              autofocus: true,
              onSubmitted: (v) => Navigator.pop(context, v),
            ),
            actions: [
              GlassTextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('Cancel'),
              ),
              GlassTextButton(
                primary: true,
                onPressed: () => Navigator.pop(context, t.text),
                child: const Text('Done'),
              ),
            ],
          ),
        );
        if (name != null && name.trim().isNotEmpty) {
          await library.rename(e, name.trim());
        }
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = GlassPalette.of(context);
    final d = e.modified;
    final thumb = File(e.thumbPath);
    return Semantics(
      button: true,
      label: 'Project ${e.title}',
      child: GestureDetector(
        key: ValueKey('projectCard.${e.title}'),
        onLongPressStart: (x) => _menu(context, x.globalPosition),
        onSecondaryTapDown: (x) => _menu(context, x.globalPosition),
        child: InkWell(
          borderRadius: BorderRadius.circular(Dims.cardRadius),
          onTap: onOpen,
          child: GlassCard(
            blur: false,
            padding: const EdgeInsets.all(10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  child: GlassSwatch(
                    radius: 14,
                    child: thumb.existsSync()
                        ? Image.memory(
                            thumb.readAsBytesSync(),
                            key: ValueKey('${e.dir}#$stamp'),
                            fit: BoxFit.cover,
                            gaplessPlayback: true,
                          )
                        : Container(
                            color: p.text.withValues(alpha: 0.08),
                            child: Icon(
                              AppIcons.image,
                              color: p.textMuted,
                              size: 40,
                            ),
                          ),
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  e.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                    color: p.text,
                  ),
                ),
                Text(
                  '${d.day.toString().padLeft(2, '0')}.'
                  '${d.month.toString().padLeft(2, '0')}.${d.year} · '
                  '${e.width}×${e.height}',
                  style: TextStyle(fontSize: 12, color: p.textMuted),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
