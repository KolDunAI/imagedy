import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart' show debugPrint, visibleForTesting;
import 'package:flutter/services.dart' show AssetManifest, rootBundle;
import 'package:onnxruntime_v2/onnxruntime_v2.dart';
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

  /// Download, going on from where an earlier try stopped. [onProgress] gets
  /// 0..1.
  Future<bool> download({void Function(double)? onProgress}) async {
    final f = await file();
    if (f.existsSync() && f.lengthSync() >= minBytes) return true;
    return fetchFile(Uri.parse(url), f, minBytes, onProgress: onProgress);
  }
}

/// Loads [url] into [target] through `target.part`. A broken or stalled
/// connection is taken up again from the same byte; after [tries] attempts in
/// a row without any new data it gives up and keeps the part for next time.
Future<bool> fetchFile(
  Uri url,
  File target,
  int minBytes, {
  void Function(double)? onProgress,
  int tries = 5,
  Duration pause = const Duration(seconds: 2),
  Duration stall = const Duration(seconds: 30),
}) async {
  target.parent.createSync(recursive: true);
  final part = File('${target.path}.part');
  var failures = 0;
  while (true) {
    final before = part.existsSync() ? part.lengthSync() : 0;
    try {
      await _fetchOnce(url, part, before, stall, onProgress);
      if (part.lengthSync() >= minBytes) {
        part.renameSync(target.path);
        return true;
      }
      // complete, but not the expected file
      part.deleteSync();
      debugPrint('Model download: $url is too small');
      return false;
    } on _Refused catch (e) {
      debugPrint('Model download failed: HTTP ${e.status} ($url)');
      return false;
    } catch (e) {
      debugPrint('Model download interrupted: $e ($url)');
    }
    final got = part.existsSync() ? part.lengthSync() : 0;
    failures = got > before ? 0 : failures + 1;
    if (failures >= tries) return false;
    await Future<void>.delayed(pause * (failures + 1));
  }
}

class _Refused implements Exception {
  const _Refused(this.status);
  final int status;
}

Future<void> _fetchOnce(
  Uri url,
  File part,
  int from,
  Duration stall,
  void Function(double)? onProgress,
) async {
  final client = HttpClient()..connectionTimeout = stall;
  IOSink? sink;
  try {
    final request = await client.getUrl(url);
    if (from > 0) request.headers.set(HttpHeaders.rangeHeader, 'bytes=$from-');
    final response = await request.close().timeout(stall);
    final status = response.statusCode;
    if (status == HttpStatus.requestedRangeNotSatisfiable) {
      // nothing is left to load, or the part does not belong to this file
      final size = response.headers.value(HttpHeaders.contentRangeHeader);
      if (size == 'bytes */$from') return;
      part.deleteSync();
      throw const HttpException('the partial file does not fit');
    }
    if (status == HttpStatus.tooManyRequests || status >= 500) {
      throw HttpException('HTTP $status');
    }
    if (status != HttpStatus.ok && status != HttpStatus.partialContent) {
      throw _Refused(status);
    }
    final resumed = status == HttpStatus.partialContent;
    var got = resumed ? from : 0;
    final length = response.contentLength;
    final total = length < 0 ? -1 : got + length;
    sink = part.openWrite(mode: resumed ? FileMode.append : FileMode.write);
    await sink.addStream(
      response.timeout(stall).map((chunk) {
        got += chunk.length;
        if (total > 0) onProgress?.call(got / total);
        return chunk;
      }),
    );
    if (total > 0 && got < total) {
      throw const HttpException('the connection ended early');
    }
  } finally {
    // Windows cannot rename or delete a file that is still open.
    try {
      await sink?.close();
    } catch (_) {}
    client.close(force: true);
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
  if (!Platform.isWindows) return OrtSession.fromFile(File(path), options);
  final wide = widePath(path);
  return wide != null
      ? OrtSession.fromFile(File(wide), options)
      : OrtSession.fromBuffer(File(path).readAsBytesSync(), options);
}

/// ONNX Runtime wants a UTF-16 path on Windows, but the package passes the
/// UTF-8 bytes of a string. For plain ASCII a zero after every character
/// makes the two the same. Null for other paths: those models are read into
/// memory instead, which needs twice their size on top while loading.
@visibleForTesting
String? widePath(String path) {
  if (path.codeUnits.any((c) => c == 0 || c > 127)) return null;
  // one more zero: together with the package's own it ends the string
  return '${path.split('').map((c) => '$c\x00').join()}\x00';
}
