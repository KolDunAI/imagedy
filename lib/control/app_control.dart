import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:agent_client_protocol_chat/agent_client_protocol_chat.dart'
    show canRunLocalAgents;
import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as img;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../acp/agent_chat.dart';
import '../acp/editor_tools.dart';
import '../acp/mcp_server.dart';
import '../io/open_image.dart';
import '../model/document.dart';
import '../projects/project_library.dart';
import '../state/editor_controller.dart';
import 'pan_benchmark.dart';

const _appInstructions = '''
Multiedy is running and you control it. Call app_status first: if no picture is open, open one with open_image, open_project or new_document. The project is saved with save_project; export_image writes a finished PNG or JPEG.

$editorInstructions''';

/// The editor that is on the screen.
class EditorSession {
  EditorSession({
    required this.controller,
    this.projectId = '',
    this.save,
    this.close,
  });

  final EditorController controller;

  /// Folder name of the project, the same at every opening.
  final String projectId;

  /// Saves the project; null when the editor has no project behind it.
  final Future<void> Function()? save;

  /// Saves and returns to the project list.
  final Future<void> Function()? close;
}

/// The project list, which opens editors.
class ControlHost {
  ControlHost({required this.library, required this.open});

  final ProjectLibrary library;

  /// Opens the project folder [dir] holding [doc] in the editor.
  final void Function(String dir, PhotoDocument doc) open;
}

/// Lets an agent outside the app (Claude Code, a script) work in the running
/// app: an MCP server on the loopback interface with the editor's tools and
/// a few for projects and files. Off until the user turns it on.
///
/// Address and token are written to [connectionFile], where a client on the
/// same computer (or adb for a phone) finds them.
class AppControl extends ChangeNotifier {
  AppControl({this.connectionDir});

  static final AppControl instance = AppControl();

  static const defaultPort = 8917;
  static const _enabledKey = 'multiedy.control.enabled';
  static const _tokenKey = 'multiedy.control.token';

  /// Tests: where to write [connectionFile].
  final String? connectionDir;

  ControlHost? _host;
  EditorSession? _editor;
  Completer<void>? _editorOpened;
  McpHttpEndpoint? _endpoint;
  bool _busy = false;

  String? connectionFile;
  String? error;

  /// The last tool an agent used and when.
  String? lastAction;
  DateTime? lastActionAt;

  bool get running => _endpoint != null;
  Uri? get url => _endpoint?.url;
  String? get token => _endpoint?.token;

  late final McpToolServer server = buildEditorToolServer(
    () => _editor?.controller,
    instructions: _appInstructions,
    extraTools: _appTools,
  )..onCall = _onCall;

  Future<AgentChat>? _agent;

  /// The chat inside the app. Its agent gets the editor's tools only: they
  /// run without a question, so none of them may touch files.
  Future<AgentChat> get agent => _agent ??= _openAgent();

  /// Every widget test has its own clock: the chat of another one is stuck.
  @visibleForTesting
  void forgetAgent() => _agent = null;

  Future<AgentChat> _openAgent() async {
    final own = {for (final t in _appTools) t.name};
    final chat = await AgentChat.open(
      server: server,
      tools: server.tools.values.where((t) => !own.contains(t.name)),
      canvasPng: () async {
        final c = _editor?.controller;
        if (c == null) throw StateError('No picture is open');
        return _encode(compositeDocument(c.doc), null);
      },
      describe: () => jsonEncode(_status()),
    );
    await _followProject(chat);
    return chat;
  }

  /// Every project has its own conversations.
  Future<void> _followProject(AgentChat chat) async {
    final editor = _editor;
    if (editor == null) return;
    await chat.system.openProject(
      editor.projectId,
      title: editor.controller.doc.title,
    );
  }

  /// Lets phones in through this computer when the user has turned that on.
  Future<void> restoreAgent() async {
    if (canRunLocalAgents) await agent;
  }

  Future<void> resumeAgent() async => (await _agent)?.resume();

  void _onCall(McpTool tool) {
    lastAction = tool.title;
    lastActionAt = DateTime.now();
    notifyListeners();
  }

  // ---- registration ----

  void attachHost(ControlHost host) => _host = host;

  void detachHost(ControlHost host) {
    if (identical(_host, host)) _host = null;
  }

  void attachEditor(EditorSession editor) {
    _editor = editor;
    _agent?.then(_followProject).ignore();
    _editorOpened?.complete();
    _editorOpened = null;
  }

  void detachEditor(EditorSession editor) {
    if (identical(_editor, editor)) _editor = null;
  }

  // ---- on / off ----

  /// Starts the server when the user left it on, or for [force].
  Future<void> restore({bool force = false}) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (force || (prefs.getBool(_enabledKey) ?? false)) await start();
    } catch (e) {
      error = '$e';
    }
  }

  Future<void> setEnabled(bool on) async {
    if (_busy) return;
    on ? await start() : await stop();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_enabledKey, running);
  }

  Future<void> start({int port = defaultPort}) async {
    if (running || _busy) return;
    _busy = true;
    error = null;
    try {
      final prefs = await SharedPreferences.getInstance();
      // The token stays the same, so a configured client keeps working.
      var token = prefs.getString(_tokenKey);
      if (token == null) {
        token = randomToken();
        await prefs.setString(_tokenKey, token);
      }
      final endpoint = await McpHttpEndpoint.start(
        server,
        port: port,
        token: token,
      );
      _endpoint = endpoint;
      final file = File('${await _connectionDir()}/control.json');
      await file.parent.create(recursive: true);
      await file.writeAsString(
        jsonEncode({'url': '${endpoint.url}', 'token': token, 'pid': pid}),
        flush: true,
      );
      connectionFile = file.path;
    } catch (e) {
      error = '$e';
      if (_endpoint != null && connectionFile == null) {
        // Without the file the address is still shown in the dialog.
        error = 'The connection file could not be written: $e';
      }
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  Future<void> stop() async {
    final endpoint = _endpoint;
    if (endpoint == null) return;
    _endpoint = null;
    final path = connectionFile;
    connectionFile = null;
    notifyListeners();
    await endpoint.close();
    if (path != null) {
      try {
        await File(path).delete();
      } on FileSystemException {
        // Already gone.
      }
    }
  }

  /// The app is closing: do not leave the address of a dead server behind.
  void removeConnectionFile() {
    final path = connectionFile;
    if (path == null) return;
    try {
      File(path).deleteSync();
    } on FileSystemException {
      // Already gone.
    }
  }

  Future<String> _connectionDir() async {
    final fixed = connectionDir;
    if (fixed != null) return fixed;
    if (Platform.isAndroid) {
      // Other apps cannot read it, adb can.
      final dir = await getExternalStorageDirectory();
      if (dir != null) return dir.path;
    }
    return (await getApplicationSupportDirectory()).path;
  }

  // ---- tools for projects and files ----

  ControlHost get _needHost =>
      _host ??
      (throw const McpToolError('The project list is not available here.'));

  Map<String, dynamic> _status() {
    final doc = _editor?.controller.doc;
    return {
      'screen': doc == null ? 'projects' : 'editor',
      if (doc != null) 'title': doc.title,
      if (doc != null) 'width': doc.width,
      if (doc != null) 'height': doc.height,
      'platform': Platform.operatingSystem,
    };
  }

  /// Leaves the open editor (which saves) and shows [doc] instead.
  Future<McpToolResult> _show(
    String dir,
    PhotoDocument doc,
    ControlHost host,
  ) async {
    await _leaveEditor();
    final opened = _editorOpened = Completer<void>();
    host.open(dir, doc);
    try {
      await opened.future.timeout(const Duration(seconds: 15));
    } on TimeoutException {
      _editorOpened = null;
      throw const McpToolError(
        'The editor did not open. Is the app window visible?',
      );
    }
    return McpToolResult.json(_status());
  }

  Future<void> _leaveEditor() async {
    final editor = _editor;
    if (editor == null) return;
    final close = editor.close;
    if (close == null) {
      throw const McpToolError('This editor cannot be closed.');
    }
    await close();
    // The route is taken down in the next frames.
    for (var i = 0; i < 100 && identical(_editor, editor); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
  }

  /// An image file given by "path" or "data_base64".
  Future<PhotoDocument> _readImage(Map<String, dynamic> a) async {
    final path = a['path'], data = a['data_base64'];
    final Uint8List bytes;
    var name = 'Image.png';
    if (path is String) {
      final file = File(path);
      if (!await file.exists()) throw McpToolError('No file at $path.');
      bytes = await file.readAsBytes();
      name = path.split(RegExp(r'[\\/]')).last;
    } else if (data is String) {
      try {
        bytes = base64Decode(data);
      } on FormatException {
        throw const McpToolError('"data_base64" is not valid base64.');
      }
    } else {
      throw const McpToolError('Pass "path" or "data_base64".');
    }
    try {
      return await documentFromImageBytes(
        bytes,
        name,
        maxSide: ((a['max_side'] as num?) ?? 2048).round().clamp(64, 4096),
      );
    } on FormatException catch (e) {
      throw McpToolError(e.message);
    }
  }

  Future<McpToolResult> _addImage(Map<String, dynamic> a) async {
    final c = _editor?.controller;
    if (c == null) throw const McpToolError('No picture is open.');
    if (c.transformActive) c.commitTransform();
    final picture = await _readImage(a);
    final layer = c.addPictureLayer(
      picture.layers.first.image,
      a['name'] is String ? a['name'] as String : picture.title,
      cover: a['fit'] == 'cover',
    );
    return McpToolResult.json({'layer_id': layer.id, 'name': layer.name});
  }

  Future<McpToolResult> _openImage(Map<String, dynamic> a) async {
    final host = _needHost;
    final doc = await _readImage(a);
    if (a['title'] is String) doc.title = a['title'] as String;
    return _show(await host.library.create(doc), doc, host);
  }

  Future<McpToolResult> _exportImage(Map<String, dynamic> a) async {
    final c = _editor?.controller;
    if (c == null) throw const McpToolError('No picture is open.');
    if (c.transformActive) c.commitTransform();
    final jpeg = a['format'] == 'jpeg';
    final ext = jpeg ? 'jpg' : 'png';
    final quality = ((a['quality'] as num?) ?? 92).round().clamp(1, 100);
    final File file;
    if (a['path'] is String) {
      file = File(a['path'] as String);
      if (!await file.parent.exists()) {
        throw McpToolError('There is no folder ${file.parent.path}.');
      }
      if (await file.exists() && a['overwrite'] != true) {
        throw McpToolError(
          '${file.path} exists. Choose another name or pass overwrite true.',
        );
      }
    } else {
      final dir = Directory('${await _connectionDir()}/Export');
      await dir.create(recursive: true);
      final safe = c.doc.title.trim().replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
      final base = safe.isEmpty ? 'image' : safe;
      var candidate = File('${dir.path}/$base.$ext');
      for (var i = 2; await candidate.exists(); i++) {
        candidate = File('${dir.path}/$base $i.$ext');
      }
      file = candidate;
    }
    final flat = compositeDocument(c.doc);
    final bytes = await _encode(flat, jpeg ? quality : null);
    await file.writeAsBytes(bytes, flush: true);
    return McpToolResult.json({
      'path': file.path,
      'bytes': bytes.length,
      'width': flat.width,
      'height': flat.height,
    });
  }

  static Future<Uint8List> _encode(img.Image flat, int? jpegQuality) =>
      Isolate.run(() {
        if (jpegQuality == null) return img.encodePng(flat);
        // JPEG has no transparency: put the picture on white.
        final page = img.Image(width: flat.width, height: flat.height);
        img.fill(page, color: img.ColorRgb8(255, 255, 255));
        img.compositeImage(page, flat);
        return img.encodeJpg(page, quality: jpegQuality);
      });

  List<McpTool> get _appTools {
    Map<String, dynamic> string(String d) => {
      'type': 'string',
      'description': d,
    };
    Map<String, dynamic> integer(String d, int min, int max) => {
      'type': 'integer',
      'description': d,
      'minimum': min,
      'maximum': max,
    };
    return [
      McpTool(
        name: 'app_status',
        title: 'App status',
        description: 'Which screen is shown and which picture is open.',
        readOnly: true,
        run: (_) async => McpToolResult.json(_status()),
      ),
      McpTool(
        name: 'pan_benchmark',
        title: 'Pan benchmark',
        description:
            'TEMPORARY. Pans the canvas for seconds (default 3) in each of '
            'modes and returns frame times in ms.',
        properties: {
          'modes': {
            'type': 'array',
            'items': {'type': 'integer'},
          },
          'seconds': {'type': 'number'},
        },
        run: (a) async {
          final c = _editor?.controller;
          if (c == null) throw const McpToolError('Open a picture first.');
          return panBenchmark(c, a);
        },
      ),
      McpTool(
        name: 'list_projects',
        title: 'List projects',
        description: 'Saved projects, newest first.',
        readOnly: true,
        run: (_) async {
          final library = _needHost.library;
          await library.refresh();
          return McpToolResult.json([
            for (final e in library.entries)
              {
                'id': e.dir.split(RegExp(r'[\\/]')).last,
                'title': e.title,
                'width': e.width,
                'height': e.height,
                'modified': e.modified.toIso8601String(),
              },
          ]);
        },
      ),
      McpTool(
        name: 'open_project',
        title: 'Open project',
        description:
            'Opens a saved project in the editor. An open one is saved first.',
        properties: {'id': string('Project id from list_projects')},
        required: const ['id'],
        run: (a) async {
          final host = _needHost;
          await _leaveEditor();
          await host.library.refresh();
          for (final e in host.library.entries) {
            if (e.dir.split(RegExp(r'[\\/]')).last == a['id']) {
              return _show(e.dir, await host.library.load(e), host);
            }
          }
          throw McpToolError('No project "${a['id']}". Call list_projects.');
        },
      ),
      McpTool(
        name: 'open_image',
        title: 'Open image',
        description:
            'Creates a project from an image file on the device the app runs '
            'on, or from base64 data, and opens it. The file itself is never '
            'changed.',
        properties: {
          'path': string('Full path of a PNG, JPEG, WebP, BMP or GIF file'),
          'data_base64': string('The image file, base64 encoded'),
          'title': string('Project title (default: the file name)'),
          'max_side': integer(
            'Larger pictures are scaled down to this (default 2048)',
            64,
            4096,
          ),
        },
        run: _openImage,
      ),
      McpTool(
        name: 'add_image',
        title: 'Add image as layer',
        description:
            'Puts an image file on a new layer above the active one in the '
            'open picture, scaled to the canvas and centred.',
        properties: {
          'path': string('Full path of a PNG, JPEG, WebP, BMP or GIF file'),
          'data_base64': string('The image file, base64 encoded'),
          'name': string('Layer name (default: the file name)'),
          'fit': {
            'type': 'string',
            'enum': ['contain', 'cover'],
            'description':
                'contain (default): all of it is visible; cover: it fills the '
                'canvas',
          },
        },
        run: _addImage,
      ),
      McpTool(
        name: 'new_document',
        title: 'New picture',
        description: 'Creates a project with a white canvas and opens it.',
        properties: {
          'width': integer('Pixels', 1, 4096),
          'height': integer('Pixels', 1, 4096),
          'title': string('Project title'),
        },
        required: const ['width', 'height'],
        run: (a) async {
          final host = _needHost;
          final w = a['width'], h = a['height'];
          if (w is! num || h is! num || w < 1 || h < 1) {
            throw const McpToolError('width and height must be 1 to 4096.');
          }
          final doc = blankWhiteDocument(
            w.round().clamp(1, 4096),
            h.round().clamp(1, 4096),
            title: a['title'] is String ? a['title'] as String : 'Image',
          );
          return _show(await host.library.create(doc), doc, host);
        },
      ),
      McpTool(
        name: 'save_project',
        title: 'Save project',
        description:
            'Saves the open project with its layers. close true also returns '
            'to the project list.',
        properties: {
          'close': {'type': 'boolean', 'description': 'Close the editor too'},
        },
        run: (a) async {
          final editor = _editor;
          if (editor == null) throw const McpToolError('No picture is open.');
          if (a['close'] == true) {
            await _leaveEditor();
          } else {
            final save = editor.save;
            if (save == null) {
              throw const McpToolError('This picture has no project.');
            }
            await save();
          }
          return McpToolResult.json(_status());
        },
      ),
      McpTool(
        name: 'export_image',
        title: 'Export image',
        description:
            'Writes the finished picture to a file and returns its path. '
            'Without a path it goes to the export folder of the app.',
        properties: {
          'path': string('Full path of the new file'),
          'format': {
            'type': 'string',
            'enum': ['png', 'jpeg'],
            'description': 'Default png',
          },
          'quality': integer('JPEG quality (default 92)', 1, 100),
          'overwrite': {
            'type': 'boolean',
            'description': 'Replace an existing file',
          },
        },
        run: _exportImage,
      ),
    ];
  }
}
