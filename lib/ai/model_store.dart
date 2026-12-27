import 'dart:io';
import 'dart:isolate';

import 'package:flutter/services.dart' show AssetManifest, rootBundle;
import 'package:onnxruntime/onnxruntime.dart';
import 'package:path_provider/path_provider.dart';

/// A large ONNX model. It is bundled in the app as [asset] and copied once
/// to the app support folder (ONNX Runtime opens it from a file, without
/// holding a second copy in memory). A build without the asset (or with
/// an empty placeholder, as in tests) can still download it from [url].
class ModelStore {
  const ModelStore({
    required this.url,
    required this.fileName,
    required this.minBytes,
    required this.approxMb,
    this.asset,
  });

  /// Bundled asset path, e.g. assets/models/lama_fp32.onnx.
  final String? asset;

  final String url;
  final String fileName;

  /// Smaller files are treated as broken downloads.
  final int minBytes;

  /// Shown to the user before the download.
  final int approxMb;

  Future<File> file() async {
    final dir = await getApplicationSupportDirectory();
    return File('${dir.path}/models/$fileName');
  }

  /// The model file is ready (copied from the bundled asset when
  /// needed).
  Future<bool> downloaded() async {
    try {
      final f = await file();
      if (f.existsSync() && f.lengthSync() >= minBytes) return true;
      return await _copyBundled(f);
    } catch (_) {
      return false;
    }
  }

  /// Is the model bundled in this build (a real file, not a placeholder)?
  Future<bool> bundled() async {
    final a = asset;
    if (a == null) return false;
    try {
      final m = await AssetManifest.loadFromAssetBundle(rootBundle);
      return m.listAssets().contains(a);
    } catch (_) {
      return false;
    }
  }

  static final Map<String, Future<bool>> _copying = {};

  Future<bool> _copyBundled(File f) {
    final a = asset;
    if (a == null) return Future.value(false);
    return _copying[a] ??= () async {
      try {
        if (!await bundled()) return false;
        final data = await rootBundle.load(a);
        if (data.lengthInBytes < minBytes) return false; // placeholder
        f.parent.createSync(recursive: true);
        final part = File('${f.path}.part');
        await part.writeAsBytes(
          data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
          flush: true,
        );
        part.renameSync(f.path);
        return true;
      } catch (_) {
        return false;
      } finally {
        _copying.remove(a);
      }
    }();
  }

  /// Download (resumes nothing: a failed download is discarded).
  /// [onProgress] gets 0..1.
  Future<bool> download({void Function(double)? onProgress}) async {
    final f = await file();
    if (f.existsSync() && f.lengthSync() >= minBytes) return true;
    f.parent.createSync(recursive: true);
    final part = File('${f.path}.part');
    final client = HttpClient();
    String? httpError;
    try {
      final req = await client.getUrl(Uri.parse(url));
      final res = await req.close();
      if (res.statusCode != 200) {
        httpError = 'HTTP ${res.statusCode}';
        return false;
      }
      final total = res.contentLength;
      final sink = part.openWrite();
      var got = 0;
      await for (final chunk in res) {
        sink.add(chunk);
        got += chunk.length;
        if (total > 0) onProgress?.call(got / total);
      }
      await sink.close();
      if (part.lengthSync() < minBytes) {
        part.deleteSync();
        httpError = 'downloaded file too small (< $minBytes bytes)';
        return false;
      }
      part.renameSync(f.path);
      return true;
    } catch (e) {
      httpError = '$e';
      if (part.existsSync()) part.deleteSync();
      return false;
    } finally {
      client.close(force: true);
      if (httpError != null) {
        print('ModelStore download failed: $httpError (url=$url)');
      }
    }
  }
}

/// Open an ONNX model file in a background isolate (creating a session
/// for a 200 MB model takes 10–20 s and would freeze the UI), then adopt
/// the native session here. [basic] = basic graph optimisation (loads
/// LaMa ~1.5× faster at a slightly slower run).
Future<OrtSession> openSessionInBackground(
  String path, {
  bool basic = false,
}) async {
  final address = await Isolate.run(
    () => openSession(path, basic: basic).address,
  );
  OrtEnv.instance.init();
  return OrtSession.fromAddress(address);
}

/// Opens a model file and blocks meanwhile, for use inside an isolate.
OrtSession openSession(String path, {bool basic = false, int threads = 4}) {
  OrtEnv.instance.init();
  final options = OrtSessionOptions()
    ..setInterOpNumThreads(2)
    ..setIntraOpNumThreads(threads)
    ..setSessionGraphOptimizationLevel(
      basic
          ? GraphOptimizationLevel.ortEnableBasic
          : GraphOptimizationLevel.ortEnableAll,
    );
  // ONNX Runtime wants a UTF-16 path on Windows, but the package passes
  // UTF-8, so fromFile never finds the model there.
  return Platform.isWindows
      ? OrtSession.fromBuffer(File(path).readAsBytesSync(), options)
      : OrtSession.fromFile(File(path), options);
}
