import 'dart:async';
import 'dart:io';

import 'package:PiliPlus/http/init.dart';
import 'package:PiliPlus/models_new/download/bili_download_entry_info.dart';
import 'package:PiliPlus/utils/video_utils.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;

enum DownloadRangeAction {
  /// The body continues the local file.
  append,

  /// The local file is already complete.
  complete,

  /// The body is the whole resource: overwrite the local file.
  overwrite,

  /// The local file doesn't belong to the resource: request it from the start.
  restart,
}

/// What to do with the response to a request for `bytes=[received]-`.
///
/// [resourceSize] is the size of the whole resource, `null` when unknown, and
/// [expectedSize] the one it had when the download was started.
DownloadRangeAction downloadRangeAction({
  required int? statusCode,
  required int received,
  required int? resourceSize,
  int? expectedSize,
}) {
  if (statusCode == HttpStatus.requestedRangeNotSatisfiable) {
    return received > 0 && received == resourceSize
        ? DownloadRangeAction.complete
        : DownloadRangeAction.restart;
  }
  if (received == 0) return DownloadRangeAction.overwrite;
  if (statusCode != HttpStatus.partialContent) {
    return DownloadRangeAction.overwrite;
  }
  if (expectedSize != null &&
      expectedSize > 0 &&
      resourceSize != null &&
      resourceSize != expectedSize) {
    return DownloadRangeAction.restart;
  }
  return DownloadRangeAction.append;
}

/// The size of the whole resource in a `Content-Range` header.
int? contentRangeSize(String? header) {
  if (header == null) return null;
  final slash = header.lastIndexOf('/');
  return slash < 0 ? null : int.tryParse(header.substring(slash + 1).trim());
}

/// The download of a file, which starts right away. What has been received is
/// kept if it fails or is cancelled.
abstract interface class DownloadTask {
  DownloadStatus get status;
  bool get isCancelled;
  Future<void> cancel({required bool isDelete});
}

class DownloadManager implements DownloadTask {
  final String url;
  final String path;

  /// The size of the resource when the download was started, if known.
  final int? expectedSize;
  final void Function(int, int)? onReceiveProgress;
  final void Function([Object? error]) onDone;
  final Future<void> Function()? _prepare;
  final Dio? _dio;

  DownloadStatus _status = DownloadStatus.downloading;

  @override
  DownloadStatus get status => _status;
  final _cancelToken = CancelToken();
  @override
  bool get isCancelled => _cancelToken.isCancelled;
  late Future<void> task;

  DownloadManager({
    required this.url,
    required this.path,
    this.expectedSize,
    required this.onReceiveProgress,
    required this.onDone,
    this._prepare,
    @visibleForTesting this._dio,
  }) {
    task = _start();
  }

  Future<void> _start() async {
    try {
      await _download();
    } catch (e) {
      // The part that has been received is kept, to be continued later.
      if (_status == DownloadStatus.downloading) {
        _status = DownloadStatus.failDownload;
      }
      onDone(e);
      return;
    }
    _status = DownloadStatus.completed;
    onDone();
  }

  Future<Response<ResponseBody>> _request(int received) {
    // The line was found to work with these.
    final (userAgent, referer) = playerHeaders(false);
    return (_dio ?? Request.http11Dio).get<ResponseBody>(
      url,
      options: Options(
        headers: {
          'user-agent': userAgent,
          'referer': ?referer,
          'range': 'bytes=$received-',
        },
        responseType: ResponseType.stream,
        validateStatus: (status) =>
            status != null &&
            (status == 416 || (status >= 200 && status < 300)),
      ),
      cancelToken: _cancelToken,
    );
  }

  static int? _resourceSize(Response<ResponseBody> response) {
    final size = contentRangeSize(
      response.headers.value(HttpHeaders.contentRangeHeader),
    );
    if (size != null) return size;
    final length = response.data!.contentLength;
    return response.statusCode == HttpStatus.ok && length >= 0 ? length : null;
  }

  Future<void> _download() async {
    // Let the constructor finish before anything is reported.
    await _prepare?.call();
    final file = File(path);
    int received;
    if (file.existsSync()) {
      received = await file.length();
    } else {
      await file.create(recursive: true);
      received = 0;
    }

    var response = await _request(received);
    var size = _resourceSize(response);
    var action = downloadRangeAction(
      statusCode: response.statusCode,
      received: received,
      resourceSize: size,
      expectedSize: expectedSize,
    );
    if (action == DownloadRangeAction.restart && received > 0) {
      await response.data!.stream.listen(null).cancel();
      received = 0;
      response = await _request(received);
      size = _resourceSize(response);
      action = downloadRangeAction(
        statusCode: response.statusCode,
        received: received,
        resourceSize: size,
      );
    }

    final data = response.data!;
    switch (action) {
      case DownloadRangeAction.complete:
        await data.stream.listen(null).cancel();
        return;
      case DownloadRangeAction.restart:
        await data.stream.listen(null).cancel();
        throw HttpException('HTTP ${response.statusCode}');
      case DownloadRangeAction.overwrite:
        received = 0;
      case DownloadRangeAction.append:
    }

    final total = size ?? 0;
    if (received == 0) {
      onReceiveProgress?.call(0, total);
    }

    final sink = file.openWrite(
      mode: received == 0 ? FileMode.writeOnly : FileMode.writeOnlyAppend,
    );
    int? last;
    try {
      await for (final chunk in data.stream) {
        sink.add(chunk);
        received += chunk.length;
        final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
        if (last != now) {
          last = now;
          onReceiveProgress?.call(received, total);
        }
      }
    } catch (_) {
      try {
        await sink.close();
      } catch (_) {}
      rethrow;
    }
    await sink.close();
    if (received < total) {
      throw HttpException('Received $received of $total bytes');
    }
  }

  @override
  Future<void> cancel({required bool isDelete}) {
    if (!isDelete && _status == DownloadStatus.downloading) {
      _status = DownloadStatus.pause;
    }
    if (!_cancelToken.isCancelled) {
      _cancelToken.cancel();
    }
    return task;
  }
}
