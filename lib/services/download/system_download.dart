import 'dart:async';
import 'dart:io';

import 'package:PiliPlus/http/init.dart';
import 'package:PiliPlus/models_new/download/bili_download_entry_info.dart';
import 'package:PiliPlus/services/download/download_manager.dart';
import 'package:PiliPlus/utils/cdn/range_relay.dart';
import 'package:PiliPlus/utils/extension/file_ext.dart';
import 'package:PiliPlus/utils/video_utils.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Lets iOS download a file, which goes on when the user leaves the app.
/// Implemented in `ios/Runner/SystemDownloadPlugin.swift`.
class SystemDownload implements DownloadTask {
  SystemDownload({
    required String url,
    required this.path,
    this.expectedSize,
    required this.onReceiveProgress,
    required this.onDone,
    @visibleForTesting this._dio,
    // Only parts are requested, so there is no need for the server on this
    // device, which stops when the app does.
  }) : url = RangeRelay.instance.originalOf(url) ?? url {
    task = _start();
  }

  static const _channel = MethodChannel('com.example.piliplus/system_download');

  /// iOS refuses connections without encryption.
  static bool canUse(String url) =>
      Platform.isIOS &&
      (RangeRelay.instance.originalOf(url) ?? url).startsWith('https://');

  /// The files that are being downloaded, maybe since an earlier run.
  static Future<List<String>> running() async {
    try {
      return await _channel.invokeListMethod<String>('running') ?? const [];
    } catch (e) {
      if (kDebugMode) debugPrint('SystemDownload: $e');
      return const [];
    }
  }

  /// Stops downloading to [path] and deletes what isn't in the file yet.
  static Future<void> discard(String path) async {
    try {
      await _channel.invokeMethod<void>('discard', {'path': path});
    } catch (e) {
      if (kDebugMode) debugPrint('SystemDownload: $e');
    }
  }

  /// Keeps the app running for a moment if the user leaves it now.
  static void stayAwake() {
    if (Platform.isIOS) _channel.invokeMethod<void>('stayAwake').ignore();
  }

  static final _active = <String, SystemDownload>{};

  static Future<void> _onEvent(MethodCall call) async {
    final arguments = call.arguments as Map;
    final download = _active[arguments['path']];
    if (download == null) return;
    switch (call.method) {
      case 'onProgress':
        if (download._status == DownloadStatus.downloading) {
          download.onReceiveProgress?.call(
            arguments['received'],
            arguments['total'],
          );
        }
      case 'onDone':
        download._finish();
      case 'onError':
        download._finish(HttpException('${arguments['error']}'));
    }
  }

  final String url;
  final String path;

  /// The size of the resource when the download was started, if known.
  final int? expectedSize;
  final void Function(int, int)? onReceiveProgress;
  final void Function([Object? error]) onDone;
  final Dio? _dio;

  @override
  DownloadStatus get status => _status;
  DownloadStatus _status = DownloadStatus.downloading;

  @override
  bool get isCancelled => _isCancelled;
  bool _isCancelled = false;
  late final Future<void> task;

  final _end = Completer<void>();
  void _finish([Object? error]) {
    if (_end.isCompleted) return;
    if (error == null) {
      _end.complete();
    } else {
      _end.completeError(error);
    }
  }

  Future<void> _start() async {
    // It may fail before it is awaited.
    _end.future.ignore();
    // Let the constructor finish before anything is reported.
    await null;
    _channel.setMethodCallHandler(_onEvent);
    _active[path] = this;
    try {
      await _download();
      _throwIfCancelled();
    } catch (e) {
      if (_status == DownloadStatus.downloading) {
        _status = DownloadStatus.failDownload;
      }
      _remove();
      onDone(e);
      return;
    }
    _status = DownloadStatus.completed;
    _remove();
    onDone();
  }

  void _remove() {
    if (_active[path] == this) _active.remove(path);
  }

  void _throwIfCancelled() {
    if (_isCancelled) throw const HttpException('cancelled');
  }

  Future<void> _download() async {
    await File(path).parent.create(recursive: true);
    final state = (await _channel.invokeMapMethod<String, Object?>(
      'prepare',
      {'path': path},
    ))!;
    _throwIfCancelled();
    var received = state['received'] as int;
    // Otherwise it goes on since an earlier run of the app.
    if (state['isRunning'] != true) {
      final total = await _sizeOf(received);
      _throwIfCancelled();
      final isOther =
          received > total ||
          received > 0 && (expectedSize ?? 0) > 0 && expectedSize != total;
      if (isOther) {
        await _channel.invokeMethod<void>('discard', {'path': path});
        await File(path).tryDel();
        received = 0;
      }
      if (received == total) return;
      final (userAgent, referer) = playerHeaders(false);
      onReceiveProgress?.call(received, total);
      final isStarted = await _channel.invokeMethod<bool>('start', {
        'path': path,
        'url': url,
        'total': total,
        'headers': {'User-Agent': userAgent, 'Referer': ?referer},
      });
      if (isStarted != true) return;
      // Cancelling had nothing to cancel yet.
      if (_isCancelled) {
        await _channel.invokeMethod<void>('cancel', {'path': path});
      }
      _throwIfCancelled();
    }
    await _end.future;
  }

  /// Asks for a byte that is there already, if any, since servers don't always
  /// tell the size when asked for what is past the end.
  Future<int> _sizeOf(int received) async {
    final (userAgent, referer) = playerHeaders(false);
    final position = received > 0 ? received - 1 : 0;
    final token = CancelToken();
    _probe = token;
    Future<Response<ResponseBody>> request(int position) =>
        (_dio ?? Request.http11Dio).get<ResponseBody>(
          url,
          options: Options(
            headers: {
              'user-agent': userAgent,
              'referer': ?referer,
              'range': 'bytes=$position-$position',
            },
            responseType: ResponseType.stream,
            validateStatus: (status) =>
                status == HttpStatus.partialContent ||
                status == HttpStatus.requestedRangeNotSatisfiable,
          ),
          cancelToken: token,
        );
    var response = await request(position);
    if (response.statusCode != HttpStatus.partialContent && position > 0) {
      // Shorter than the file, which belongs to something else then.
      await response.data!.stream.listen(null).cancel();
      response = await request(0);
    }
    await response.data!.stream.listen(null).cancel();
    final size = contentRangeSize(
      response.headers.value(HttpHeaders.contentRangeHeader),
    );
    if (size == null || size <= 0) {
      throw HttpException('HTTP ${response.statusCode}');
    }
    return size;
  }

  CancelToken? _probe;

  @override
  Future<void> cancel({required bool isDelete}) async {
    if (!isDelete && _status == DownloadStatus.downloading) {
      _status = DownloadStatus.pause;
    }
    if (!_isCancelled) {
      _isCancelled = true;
      _probe?.cancel();
      try {
        await _channel.invokeMethod<void>(
          isDelete ? 'discard' : 'cancel',
          {'path': path},
        );
      } finally {
        _finish(const HttpException('cancelled'));
      }
    }
    return task;
  }
}
