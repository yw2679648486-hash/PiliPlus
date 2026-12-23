import 'dart:convert';
import 'dart:io';
import 'dart:math' show max;

import 'package:PiliPlus/services/logger.dart';
import 'package:catcher_2/catcher_2.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;

class JsonFileHandler extends ReportHandler {
  final bool enableDeviceParameters;
  final bool enableApplicationParameters;
  final bool enableStackTrace;
  final bool enableCustomParameters;
  final bool printLogs;
  final bool handleWhenRejected;

  static Future<RandomAccessFile> _future = LoggerUtils.getLogsPath()
      .then((file) => file.open(mode: FileMode.writeOnlyAppend))
      .then((raf) => raf.writeFrom(const []))
      .then(_flush);

  JsonFileHandler._({
    this.enableDeviceParameters = true,
    this.enableApplicationParameters = true,
    this.enableStackTrace = true,
    this.enableCustomParameters = true,
    this.printLogs = false,
    this.handleWhenRejected = false,
  });

  static Future<JsonFileHandler?> init({
    bool enableDeviceParameters = true,
    bool enableApplicationParameters = true,
    bool enableStackTrace = true,
    bool enableCustomParameters = true,
    bool printLogs = false,
    bool handleWhenRejected = false,
  }) async {
    try {
      await _future;
      return JsonFileHandler._(
        enableDeviceParameters: enableDeviceParameters,
        enableApplicationParameters: enableApplicationParameters,
        enableStackTrace: enableStackTrace,
        enableCustomParameters: enableCustomParameters,
        printLogs: printLogs,
        handleWhenRejected: handleWhenRejected,
      );
    } catch (e, s) {
      logger.e('Init log file', error: e, stackTrace: s);
      return null;
    }
  }

  static Future<RandomAccessFile> _flush(RandomAccessFile raf) => raf.flush();

  static const _maxLength = 2 * 1024 * 1024;

  /// Drops the older half of the log, which has one report per line.
  static Future<RandomAccessFile> _trim(RandomAccessFile raf) async {
    if (await raf.length() <= _maxLength) return raf;
    return trimLog(raf, keep: _maxLength ~/ 2);
  }

  @visibleForTesting
  static Future<RandomAccessFile> trimLog(
    RandomAccessFile raf, {
    required int keep,
  }) async {
    final length = await raf.length();
    // [raf] can't be read.
    final chunks = await File(raf.path)
        .openRead(max(0, length - keep))
        .toList();
    final tail = chunks.expand((e) => e).toList();
    final newline = tail.indexOf(0x0A);
    await raf.setPosition(0);
    await raf.truncate(0);
    if (newline >= 0) await raf.writeFrom(tail, newline + 1);
    return raf;
  }

  static Future<RandomAccessFile> add(
    Future<RandomAccessFile> Function(RandomAccessFile) onValue,
  ) {
    return _future = _future.then(onValue).then(_flush);
  }

  @override
  Future<bool> handle(Report report) async {
    try {
      await _processReport(report);
      return true;
    } catch (exc, stackTrace) {
      logger.e(
        'Write Json Exception occurred',
        error: exc,
        stackTrace: stackTrace,
      );
      return false;
    }
  }

  Future<void> _processReport(Report report) {
    if (printLogs) {
      logger.d('Writing report to file');
    }
    final json = report.toJson(
      enableDeviceParameters: enableDeviceParameters,
      enableApplicationParameters: enableApplicationParameters,
      enableStackTrace: enableStackTrace,
      enableCustomParameters: enableCustomParameters,
    );
    return add(
      (raf) => raf.writeString('${jsonEncode(json)}\n').then(_trim),
    );
  }
}
