import 'dart:async';
import 'dart:io';

import 'package:PiliPlus/models_new/download/bili_download_entry_info.dart';
import 'package:PiliPlus/services/download/system_download.dart';
import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const _name = 'com.example.piliplus/system_download';
const _size = 100;

class _Server implements HttpClientAdapter {
  int status = 206;
  final ranges = <String>[];

  @override
  Future<ResponseBody> fetch(options, requestStream, cancelFuture) async {
    final range = options.headers['range'] as String;
    ranges.add(range);
    if (status != 206) return ResponseBody.fromString('', status);
    final position = int.parse(range.split('-').last);
    return position >= _size
        ? ResponseBody.fromString(
            '',
            416,
            headers: {
              'content-range': ['bytes */$_size'],
            },
          )
        : ResponseBody.fromBytes(
            Uint8List(1),
            206,
            headers: {
              'content-range': ['bytes $position-$position/$_size'],
            },
          );
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  const channel = MethodChannel(_name);

  late Directory dir;
  late String path;
  late _Server server;
  late List<String> calls;
  late Map? started;
  late Map<String, Object?> prepared;
  late Completer<void>? holdStart;
  late List<(int, int)> progress;
  late Completer<Object?> done;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('piliplus-system-download-');
    path = '${dir.path}/sub/video.m4s';
    server = _Server();
    calls = [];
    started = null;
    prepared = {'isRunning': false, 'received': 0};
    holdStart = null;
    progress = [];
    done = Completer();
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      switch (call.method) {
        case 'prepare':
          return prepared;
        case 'start':
          started = call.arguments as Map;
          await holdStart?.future;
          return true;
      }
      return null;
    });
  });
  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
    dir.deleteSync(recursive: true);
  });

  SystemDownload download({int? expectedSize}) => SystemDownload(
    url: 'https://example.com/v',
    path: path,
    expectedSize: expectedSize,
    onReceiveProgress: (received, total) => progress.add((received, total)),
    onDone: ([error]) => done.complete(error),
    dio: Dio()..httpClientAdapter = server,
  );

  Future<void> event(String method, [Map<String, Object?>? arguments]) =>
      messenger.handlePlatformMessage(
        _name,
        const StandardMethodCodec().encodeMethodCall(
          MethodCall(method, {'path': path, ...?arguments}),
        ),
        null,
      );

  Future<void> until(bool Function() test) async {
    for (var i = 0; !test() && i < 200; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect(test(), true);
  }

  test('hands a new file over to the system', () async {
    final task = download();
    await until(() => started != null);
    expect(started!['total'], _size);
    expect(started!['url'], 'https://example.com/v');
    expect((started!['headers'] as Map)['User-Agent'], isNotEmpty);
    await event('onProgress', {'received': 50, 'total': _size});
    expect(task.status, DownloadStatus.downloading);
    await event('onDone');
    expect(await done.future, null);
    expect(task.status, DownloadStatus.completed);
    expect(progress, [(0, _size), (50, _size)]);
  });

  test('continues a file', () async {
    prepared['received'] = 40;
    download(expectedSize: _size);
    await until(() => started != null);
    expect(server.ranges, ['bytes=39-39']);
    expect(calls, isNot(contains('discard')));
    await event('onDone');
    expect(await done.future, null);
  });

  test('has nothing to do for a complete file', () async {
    prepared['received'] = _size;
    final task = download(expectedSize: _size);
    expect(await done.future, null);
    expect(task.status, DownloadStatus.completed);
    expect(started, null);
  });

  test('starts over when the file belongs to something else', () async {
    prepared['received'] = 40;
    download(expectedSize: 90);
    await until(() => started != null);
    expect(calls, containsAllInOrder(['prepare', 'discard', 'start']));
    await event('onDone');
    await done.future;
  });

  test('starts over when the file is too long', () async {
    prepared['received'] = 140;
    download();
    await until(() => started != null);
    expect(server.ranges, ['bytes=139-139', 'bytes=0-0']);
    expect(calls, contains('discard'));
    await event('onDone');
    await done.future;
  });

  test('joins what the system still does', () async {
    prepared = {'isRunning': true, 'received': 30, 'total': _size};
    final task = download();
    await until(() => calls.contains('prepare'));
    await event('onDone');
    expect(await done.future, null);
    expect(task.status, DownloadStatus.completed);
    expect(started, null);
    expect(server.ranges, isEmpty);
  });

  test('reports errors of the system', () async {
    final task = download();
    await until(() => started != null);
    await event('onError', {'error': 'HTTP 403'});
    expect('${await done.future}', contains('403'));
    expect(task.status, DownloadStatus.failDownload);
  });

  test('reports errors of the server', () async {
    server.status = 403;
    final task = download();
    expect(await done.future, isNotNull);
    expect(task.status, DownloadStatus.failDownload);
    expect(started, null);
  });

  test('ends before the start is confirmed', () async {
    holdStart = Completer();
    final task = download();
    await until(() => started != null);
    await event('onError', {'error': 'HTTP 403'});
    holdStart!.complete();
    expect(await done.future, isNotNull);
    expect(task.status, DownloadStatus.failDownload);
  });

  test('is paused', () async {
    final task = download();
    await until(() => started != null);
    await task.cancel(isDelete: false);
    expect(calls, contains('cancel'));
    expect(task.status, DownloadStatus.pause);
    expect(await done.future, isNotNull);
    await event('onProgress', {'received': 60, 'total': _size});
    expect(progress, [(0, _size)]);
  });

  test('is paused while it is handed over', () async {
    holdStart = Completer();
    final task = download();
    await until(() => started != null);
    final cancelled = task.cancel(isDelete: false);
    await until(() => calls.contains('cancel'));
    holdStart!.complete();
    await cancelled;
    expect(calls.where((e) => e == 'cancel'), hasLength(2));
    expect(task.status, DownloadStatus.pause);
  });

  test('is paused right away', () async {
    final task = download();
    await task.cancel(isDelete: false);
    expect(started, null);
    expect(task.status, DownloadStatus.pause);
  });
}
