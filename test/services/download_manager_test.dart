import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:PiliPlus/models_new/download/bili_download_entry_info.dart';
import 'package:PiliPlus/services/download/download_manager.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

final _content = Uint8List.fromList(List.generate(100, (i) => i));

class _Server implements HttpClientAdapter {
  _Server(this.respond);
  final ResponseBody Function(int start) respond;
  final starts = <int>[];

  @override
  Future<ResponseBody> fetch(options, requestStream, cancelFuture) async {
    final range = options.headers['range'] as String;
    final start = int.parse(range.substring(6, range.length - 1));
    starts.add(start);
    return respond(start);
  }

  @override
  void close({bool force = false}) {}
}

ResponseBody _partial(int start, {Uint8List? content}) {
  content ??= _content;
  if (start >= content.length) {
    return ResponseBody.fromString(
      'error page',
      416,
      headers: {
        'content-range': ['bytes */${content.length}'],
        'content-length': ['10'],
      },
    );
  }
  return ResponseBody.fromBytes(
    content.sublist(start),
    206,
    headers: {
      'content-range': [
        'bytes $start-${content.length - 1}/${content.length}',
      ],
      'content-length': ['${content.length - start}'],
    },
  );
}

void main() {
  late Directory dir;
  late File file;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('piliplus-download-');
    file = File('${dir.path}/sub/video.m4s');
  });
  tearDown(() => dir.deleteSync(recursive: true));

  void writeLocal(int length) => file
    ..createSync(recursive: true)
    ..writeAsBytesSync(_content.sublist(0, length));

  Future<DownloadManager> run(_Server server, {int? expectedSize}) async {
    final done = Completer<void>();
    final manager = DownloadManager(
      url: 'https://example.com/v',
      path: file.path,
      expectedSize: expectedSize,
      onReceiveProgress: null,
      onDone: ([error]) => done.complete(),
      dio: Dio()..httpClientAdapter = server,
    );
    await done.future;
    return manager;
  }

  test('downloads a new file', () async {
    final manager = await run(_Server(_partial));
    expect(manager.status, DownloadStatus.completed);
    expect(file.readAsBytesSync(), _content);
  });

  test('continues a partial file', () async {
    writeLocal(40);
    final server = _Server(_partial);
    await run(server, expectedSize: 100);
    expect(server.starts, [40]);
    expect(file.readAsBytesSync(), _content);
  });

  test('a complete file is left alone', () async {
    writeLocal(100);
    final manager = await run(_Server(_partial), expectedSize: 100);
    expect(manager.status, DownloadStatus.completed);
    expect(file.readAsBytesSync(), _content);
  });

  test('starts over when the local file is too long', () async {
    file
      ..createSync(recursive: true)
      ..writeAsBytesSync(List.filled(120, 1));
    final server = _Server(_partial);
    final manager = await run(server);
    expect(server.starts, [120, 0]);
    expect(manager.status, DownloadStatus.completed);
    expect(file.readAsBytesSync(), _content);
  });

  test('starts over when the resource is another one', () async {
    writeLocal(40);
    final other = Uint8List.fromList(List.filled(80, 7));
    final manager = await run(
      _Server((start) => _partial(start, content: other)),
      expectedSize: 100,
    );
    expect(manager.status, DownloadStatus.completed);
    expect(file.readAsBytesSync(), other);
  });

  test('overwrites the file when the server ignores the range', () async {
    writeLocal(40);
    await run(
      _Server(
        (_) => ResponseBody.fromBytes(
          _content,
          200,
          headers: {
            'content-length': ['100'],
          },
        ),
      ),
    );
    expect(file.readAsBytesSync(), _content);
  });

  test('keeps what it has when the connection fails', () async {
    writeLocal(40);
    final manager = await run(
      _Server((_) => throw const SocketException('offline')),
    );
    expect(manager.status, DownloadStatus.failDownload);
    expect(manager.isCancelled, isFalse);
    expect(file.lengthSync(), 40);
  });

  test('keeps what it has received when the stream breaks', () async {
    final manager = await run(
      _Server(
        (_) => ResponseBody(
          () async* {
            yield _content.sublist(0, 30);
            throw const HttpException('closed');
          }(),
          206,
          headers: {
            'content-range': ['bytes 0-99/100'],
          },
        ),
      ),
    );
    expect(manager.status, DownloadStatus.failDownload);
    expect(file.readAsBytesSync(), _content.sublist(0, 30));
  });

  test('a body that is too short is not a success', () async {
    final manager = await run(
      _Server(
        (_) => ResponseBody.fromBytes(
          _content.sublist(0, 30),
          206,
          headers: {
            'content-range': ['bytes 0-99/100'],
          },
        ),
      ),
    );
    expect(manager.status, DownloadStatus.failDownload);
  });

  test('content range reports the complete size', () {
    expect(contentRangeSize('bytes 64-127/128'), 128);
    expect(contentRangeSize('bytes */128'), 128);
    expect(contentRangeSize('bytes 0-1/*'), isNull);
    expect(contentRangeSize(null), isNull);
  });
}
