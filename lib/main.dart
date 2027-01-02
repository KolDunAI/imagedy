import 'dart:async';
import 'dart:ui' show AppExitResponse;

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/services.dart' show SystemChrome, SystemUiMode;
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:glass_ui/glass_ui.dart';

import 'ai/edge_refiner.dart';
import 'ai/lama_inpainter.dart';
import 'cloud/cloud_dialog.dart';
import 'cloud/cloud_sync.dart';
import 'control/app_control.dart';
import 'io/open_image.dart';
import 'model/document.dart';
import 'model/project_io.dart';
import 'projects/project_library.dart';
import 'projects/projects_screen.dart';
import 'state/brush_prefs.dart';
import 'state/toolbar_prefs.dart';
import 'ui/editor_screen.dart';
import 'ui/glass_settings.dart';

Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  // Hide the Android status/navigation bars (immersive): they stay
  // hidden while editing and reappear temporarily on a swipe from
  // the screen edge. No-op on desktop/web.
  await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
  await MultiedySettings.load();
  await BrushPrefs.instance.load();
  await ToolbarPrefs.instance.load();
  await restoreGlassSettings();
  // --control: let an agent in for this run without changing the setting.
  await AppControl.instance.restore(force: args.contains('--control'));
  AppControl.instance.restoreAgent().ignore();
  // Glass rims glint as the phone is tilted (Android, iOS).
  GlassLight.instance.enableTilt();
  runApp(const MultiedyApp());
}

/// Minimal persisted settings: theme mode only (system / light / dark),
/// cycled by one header button per design guide §2.2.
class MultiedySettings {
  static ThemeMode themeMode = ThemeMode.system;
  static const _key = 'multiedy.themeMode';

  static Future<void> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getString(_key);
      themeMode = switch (saved) {
        'light' => ThemeMode.light,
        'dark' => ThemeMode.dark,
        _ => ThemeMode.system,
      };
    } catch (_) {
      themeMode = ThemeMode.system;
    }
  }

  static Future<void> saveThemeMode(ThemeMode mode) async {
    themeMode = mode;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_key, switch (mode) {
        ThemeMode.light => 'light',
        ThemeMode.dark => 'dark',
        ThemeMode.system => 'system',
      });
    } catch (_) {}
  }
}

class MultiedyApp extends StatefulWidget {
  const MultiedyApp({super.key, this.editorOnly = false});

  /// Open the editor straight away (demo picture, no project list).
  final bool editorOnly;

  @override
  State<MultiedyApp> createState() => _MultiedyAppState();
}

class _MultiedyAppState extends State<MultiedyApp> {
  ThemeMode _themeMode = MultiedySettings.themeMode;

  void _cycleTheme() {
    final next = switch (_themeMode) {
      ThemeMode.system => ThemeMode.light,
      ThemeMode.light => ThemeMode.dark,
      ThemeMode.dark => ThemeMode.system,
    };
    setState(() => _themeMode = next);
    MultiedySettings.saveThemeMode(next);
  }

  String get _themeLabel => switch (_themeMode) {
    ThemeMode.system => 'System',
    ThemeMode.light => 'Light',
    ThemeMode.dark => 'Dark',
  };

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Multiedy',
      debugShowCheckedModeBanner: false,
      theme: buildTheme(GlassPalette.light),
      darkTheme: buildTheme(GlassPalette.dark),
      themeMode: _themeMode,
      scrollBehavior: const _AppScrollBehavior(),
      builder: (context, child) {
        final brightness = _themeMode == ThemeMode.system
            ? MediaQuery.platformBrightnessOf(context)
            : (_themeMode == ThemeMode.dark
                  ? Brightness.dark
                  : Brightness.light);
        final palette = brightness == Brightness.dark
            ? GlassPalette.dark
            : GlassPalette.light;
        return GlassScope(
          palette: palette,
          // above the navigator, so dialogs and menus follow the pointer too
          child: MagneticPointerHost(
            child: GlassTuningHost(child: child ?? const SizedBox.shrink()),
          ),
        );
      },
      home: widget.editorOnly
          ? EditorScreen(onCycleTheme: _cycleTheme, themeModeLabel: _themeLabel)
          : _Home(onCycleTheme: _cycleTheme, themeModeLabel: _themeLabel),
    );
  }
}

/// Mouse/trackpad/stylus scroll lists; no stretch overscroll
/// (design handoff §1), matching the BlueSketchy app behaviour.
class _AppScrollBehavior extends MaterialScrollBehavior {
  const _AppScrollBehavior();

  @override
  ScrollPhysics getScrollPhysics(BuildContext context) =>
      const ClampingScrollPhysics();

  @override
  Set<PointerDeviceKind> get dragDevices => {
    PointerDeviceKind.touch,
    PointerDeviceKind.mouse,
    PointerDeviceKind.stylus,
    PointerDeviceKind.invertedStylus,
    PointerDeviceKind.trackpad,
  };
}

/// Start screen: the project list; a project opens in the editor, which
/// saves it when leaving (and when the app goes to the background).
class _Home extends StatefulWidget {
  const _Home({required this.onCycleTheme, required this.themeModeLabel});
  final VoidCallback onCycleTheme;
  final String themeModeLabel;

  @override
  State<_Home> createState() => _HomeState();
}

class _HomeState extends State<_Home> {
  final ProjectLibrary _library = ProjectLibrary();
  late final AppLifecycleListener _lifecycle;
  late final CloudSync _cloud;
  Timer? _cloudTimer;

  /// Folder of the project in the editor.
  String? _openDir;

  /// The version from the cloud the user was told about.
  String? _toldEtag;
  late final ControlHost _host = ControlHost(library: _library, open: _edit);

  @override
  void initState() {
    super.initState();
    _cloud = CloudSync(settings: CloudSettings(), library: _library)
      ..addListener(_onCloud);
    _startCloud();
    AppControl.instance.attachHost(_host);
    _lifecycle = AppLifecycleListener(
      onExitRequested: () async {
        AppControl.instance.removeConnectionFile();
        return AppExitResponse.exit;
      },
      onResume: () {
        _foreground = true;
        _cloud.syncNow(silent: _openDir != null).ignore();
      },
      onHide: () => _foreground = false,
    );
    // unpack the bundled AI models to files in the background (first run)
    LamaInpainter.store.downloaded();
    EdgeRefiner.store.downloaded();
  }

  @override
  void dispose() {
    AppControl.instance.detachHost(_host);
    _lifecycle.dispose();
    _cloudTimer?.cancel();
    _cloud.dispose();
    _library.dispose();
    super.dispose();
  }

  bool _foreground = true;

  Future<void> _startCloud() async {
    final list = _library.refresh();
    _cloud.settings = await CloudSettings.load();
    await list;
    if (!mounted) return;
    _cloudTimer = Timer.periodic(const Duration(minutes: 1), (_) {
      if (_foreground) _cloud.syncNow(silent: true).ignore();
    });
    await _cloud.syncNow();
  }

  void _onCloud() {
    if (!mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    for (final n in _cloud.takeNotices()) {
      messenger.showSnackBar(
        glassSnackBar(n, duration: const Duration(seconds: 10)),
      );
    }
    final o = _cloud.outdated, dir = _openDir;
    if (o == null || dir == null || o.etag == _toldEtag) return;
    if (ProjectLibrary.nameOf(dir) != o.name) return;
    _toldEtag = o.etag;
    messenger.showSnackBar(
      cloudSnackBar(
        o.conflict
            ? 'This project was also edited on another device.'
            : 'Another device has a newer version of this project.',
        action: o.conflict ? 'Keep both' : 'Update',
        onAction: () => _reopen(dir),
      ),
    );
  }

  /// Saves and closes the project, takes the version from the cloud and opens
  /// it again. Edits made here become a separate project.
  Future<void> _reopen(String dir) async {
    if (_openDir != dir) return;
    try {
      await AppControl.instance.leaveEditor();
      await _cloud.syncNow();
      if (!mounted || _openDir != null) return;
      final info = await peekProject(dir);
      if (info != null) await _open(info);
    } catch (e) {
      _snack('Could not update the project: $e');
    }
  }

  void _snack(String m) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(glassSnackBar(m));
  }

  Future<void> _edit(String dir, PhotoDocument doc) async {
    if (!mounted) return;
    _library.hold(dir);
    _openDir = dir;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (ctx) => EditorScreen(
          onCycleTheme: widget.onCycleTheme,
          themeModeLabel: widget.themeModeLabel,
          initialDocument: doc,
          projectId: dir.split(RegExp(r'[\\/]')).last,
          onSave: (d) => _library.save(dir, d),
          onClose: () => Navigator.of(ctx).pop(),
        ),
      ),
    );
    if (_openDir == dir) _openDir = null;
    _cloud.release(dir);
    // the last save is already queued; this also takes what had to wait
    _cloud.syncProject(ProjectLibrary.nameOf(dir)).ignore();
    if (mounted) await _library.refresh();
  }

  Future<void> _new() async {
    final doc = blankWhiteDocument(1920, 1080, title: 'Image');
    final dir = await _library.create(doc);
    await _edit(dir, doc);
  }

  Future<void> _import() async {
    try {
      final doc = await pickImageDocument();
      if (doc == null) return;
      final dir = await _library.create(doc);
      await _edit(dir, doc);
    } on FormatException catch (e) {
      _snack(e.message);
    } catch (e) {
      _snack('Could not open the image: $e');
    }
  }

  Future<void> _open(ProjectInfo e) async {
    // the sync must not replace it between reading and opening
    _library.hold(e.dir);
    Future<void>? editing;
    try {
      // _edit holds it at once, up to the end of the editing
      editing = _edit(e.dir, await loadProject(e.dir));
    } catch (x) {
      _snack('Could not open the project: $x');
    } finally {
      _library.release(e.dir);
    }
    await editing;
  }

  @override
  Widget build(BuildContext context) => ProjectsScreen(
    library: _library,
    onNew: _new,
    onImport: _import,
    onOpen: _open,
    onCycleTheme: widget.onCycleTheme,
    cloud: _cloud,
  );
}
