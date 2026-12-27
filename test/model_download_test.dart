import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:multiedy/ai/model_store.dart';

void main() {
  final data = [for (var i = 0; i < 100000; i++) i * 7 % 251];
  late Directory tmp;
  late HttpServer server;
  late File target;
  final ranges = <String?>[];

  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('medy_dl');
    target = File('${tmp.path}/models/m.onnx');
    server = await HttpServer.bind('127.0.0.1', 0);
    ranges.clear();
  });
  tearDown(() async {
    await server.close(force: true);
    tmp.deleteSync(recursive: true);
  });

  /// Sends at most [most] bytes per connection, then breaks it.
  void serve({int most = 1 << 30, bool resume = true}) {
    server.listen((request) async {
      final range = request.headers.value('range');
      ranges.add(range);
      final from = resume && range != null
          ? int.parse(range.substring(6, range.length - 1))
          : 0;
      final left = data.length - from;
      final socket = await request.response.detachSocket(writeHeaders: false);
      socket.write(
        'HTTP/1.1 ${from > 0 ? '206 Partial Content' : '200 OK'}\r\n'
        'Content-Length: $left\r\n\r\n',
      );
      socket.add(data.sublist(from, from + (left < most ? left : most)));
      await socket.flush();
      await socket.close();
    });
  }

  Future<bool> load({void Function(double)? onProgress}) => fetchFile(
    Uri.parse('http://127.0.0.1:${server.port}/m'),
    target,
    data.length,
    onProgress: onProgress,
    tries: 2,
    pause: Duration.zero,
    stall: const Duration(seconds: 5),
  );

  test('goes on after broken connections', () async {
    serve(most: 40000);
    final shown = <double>[];
    expect(await load(onProgress: shown.add), isTrue);
    expect(target.readAsBytesSync(), data);
    expect(ranges, [null, 'bytes=40000-', 'bytes=80000-']);
    expect(shown.last, 1);
    expect(File('${target.path}.part').existsSync(), isFalse);
  });

  test('starts again when the server cannot resume', () async {
    File('${target.path}.part')
      ..createSync(recursive: true)
      ..writeAsBytesSync([1, 2, 3]);
    serve(resume: false);
    expect(await load(), isTrue);
    expect(target.readAsBytesSync(), data);
  });

  test('gives up without new data but keeps what it has', () async {
    final part = File('${target.path}.part')
      ..createSync(recursive: true)
      ..writeAsBytesSync(data.sublist(0, 500));
    serve(most: 0);
    expect(await load(), isFalse);
    expect(ranges.length, 2);
    expect(part.lengthSync(), 500);
  });

  test('a missing file is not tried again', () async {
    server.listen((r) {
      ranges.add(null);
      r.response.statusCode = 404;
      r.response.close();
    });
    expect(await load(), isFalse);
    expect(ranges.length, 1);
  });

  test('an ASCII path becomes UTF-16, others are refused', () {
    expect(
      [...utf8.encode(widePath(r'C:\m')!), 0],
      [0x43, 0, 0x3A, 0, 0x5C, 0, 0x6D, 0, 0, 0],
    );
    expect(widePath(r'C:\Модели\m'), isNull);
  });
}
