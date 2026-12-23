import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:PiliPlus/http/browser_ua.dart';
import 'package:PiliPlus/http/constants.dart';
import 'package:PiliPlus/models/common/video/cdn_type.dart';
import 'package:PiliPlus/utils/video_utils.dart';
import 'package:flutter/foundation.dart';

/// What was measured of a line, [bps] is 0 if it failed.
@immutable
class CdnProbe {
  const CdnProbe({
    required this.line,
    required this.bps,
    this.latency,
    this.error,
  });

  final CDNService line;
  final double bps;
  final Duration? latency;
  final String? error;

  bool get isOk => bps > 0;

  @override
  String toString() => isOk
      ? '$_name ${(bps / 1e6).toStringAsFixed(0)}Mbps'
            '/${latency?.inMilliseconds}毫秒'
      : '$_name 失败${error == null ? '' : '($error)'}';

  String get _name => line == CDNService.backupUrl ? '默认线路' : line.name;
}

typedef ProbeFunction = Future<CdnProbe> Function(
  CDNService line,
  Uri url, {
  required double neededBps,
  required int offset,
  required Duration timeout,
  required Future<void> cancelled,
});

/// Finds the line that is fast enough for a video.
///
/// How fast a line is depends on the video, those that few people watch may
/// not be cached near the user. So it is measured with the video itself.
class CdnSelector {
  CdnSelector({
    @visibleForTesting this.probe = measure,
    @visibleForTesting this.now = DateTime.now,
  });

  static final instance = CdnSelector();

  /// In order of preference. [CDNService.backupUrl] is what Bilibili chose for
  /// this user, the others are reachable from most places.
  static const lines = [
    CDNService.backupUrl,
    CDNService.cosov,
    CDNService.hw_08h,
    CDNService.hw_08ct,
  ];

  /// How long opening a video may be delayed.
  static const openTimeout = Duration(milliseconds: 1200);
  static const switchTimeout = Duration(milliseconds: 2500);

  /// The others are only asked if the preferred line doesn't deliver by then.
  static const _headStart = Duration(milliseconds: 300);
  static const _memory = Duration(minutes: 10);

  final ProbeFunction probe;
  final DateTime Function() now;

  final _history = <String, List<({DateTime time, double bps})>>{};

  /// The best that could be had when it wasn't enough.
  ({DateTime time, double bps})? _slow;
  bool? _isWiFi;

  /// The results of the last measurement, to be shown.
  List<CdnProbe> lastProbes = const [];

  /// Twice the bitrate, so that the buffer fills while playing, and enough to
  /// start and seek quickly.
  static double neededBps(int? bandwidth, {double speed = 1}) =>
      math.max(8e6, (bandwidth ?? 0) * math.max(1, speed) * 2);

  /// What was measured in another network says nothing.
  set isWiFi(bool value) {
    if (_isWiFi != value) {
      if (_isWiFi != null) {
        _history.clear();
        _slow = null;
      }
      _isWiFi = value;
    }
  }

  /// The line to open a video with.
  Future<CDNService> choose(
    Iterable<String> urls, {
    required double neededBps,
    Set<CDNService> avoid = const {},
  }) async {
    final candidates = _candidates(urls, avoid);
    final first = candidates.keys.first;
    if (candidates.length == 1 || _isTrusted(candidates[first]!, neededBps)) {
      return first;
    }
    if (_slow case final slow?
        when _isRecent(slow.time) && neededBps > slow.bps) {
      double speed(CDNService line) =>
          _recent(candidates[line]!.host).lastOrNull?.bps ?? 0;
      return candidates.keys.reduce((a, b) => speed(b) > speed(a) ? b : a);
    }

    final results = <CdnProbe>[];
    final cancel = Completer<void>();
    final done = Completer<void>();
    var pending = candidates.length;

    void start(CDNService line) {
      probe(
        line,
        candidates[line]!,
        neededBps: neededBps,
        offset: 0,
        timeout: openTimeout,
        cancelled: cancel.future,
      ).then((result) {
        pending--;
        if (cancel.isCompleted) return;
        results.add(result);
        _remember(candidates[line]!, result.bps);
        if (!done.isCompleted && (pending == 0 || result.bps >= neededBps)) {
          done.complete();
        }
      });
    }

    start(first);
    await Future.any([done.future, Future.delayed(_headStart)]);
    if (!done.isCompleted) {
      candidates.keys.skip(1).forEach(start);
      await Future.any([
        done.future,
        Future.delayed(openTimeout + const Duration(milliseconds: 100)),
      ]);
    }
    cancel.complete();

    lastProbes = List.unmodifiable(results);
    final best = _best(results);
    // Then it is the network, asking for every video would only delay them.
    _slow = best == null || best.bps < neededBps
        ? (time: now(), bps: best?.bps ?? 0)
        : null;
    return best?.line ?? first;
  }

  /// A better line than [current], which doesn't keep up, or `null`.
  ///
  /// It is [current] itself if there is nothing wrong with it any more: the
  /// connection may just be stuck.
  Future<CDNService?> chooseOther(
    Iterable<String> urls, {
    required CDNService current,
    required double neededBps,
    int offset = 0,
    Set<CDNService> avoid = const {},
  }) async {
    final candidates = _candidates(urls, avoid.difference({current}));
    final currentUrl = _url(urls, current);
    final cancel = Completer<void>();
    final results = await Future.wait([
      for (final MapEntry(key: line, value: url) in candidates.entries)
        probe(
          line,
          url,
          neededBps: double.infinity,
          offset: offset,
          timeout: switchTimeout,
          cancelled: cancel.future,
        ),
    ]);
    for (final result in results) {
      _remember(candidates[result.line]!, result.bps);
    }
    lastProbes = List.unmodifiable(results);

    final best = _best(results);
    if (best == null) return null;
    final now = results
        .where((e) => candidates[e.line]!.host == currentUrl?.host)
        .firstOrNull;
    if (now == null || best.bps > now.bps * 1.5) return best.line;
    return now.bps >= neededBps ? current : null;
  }

  /// To be called when playing with [url] stalled.
  void reportSlow(String url) {
    if (Uri.tryParse(url) case final uri?) _remember(uri, 0);
    _slow = null;
  }

  Map<CDNService, Uri> _candidates(
    Iterable<String> urls,
    Set<CDNService> avoid,
  ) {
    final hosts = <String>{};
    final all = {
      for (final line in lines)
        if (_url(urls, line) case final url? when hosts.add(url.host))
          line: url,
    };
    final preferred = {
      for (final MapEntry(:key, :value) in all.entries)
        if (!avoid.contains(key)) key: value,
    };
    if (preferred.isEmpty) return all;
    // Those that failed lately go last.
    bool hasFailed(Uri url) => _recent(url.host).lastOrNull?.bps == 0;
    return {
      for (final e in preferred.entries)
        if (!hasFailed(e.value)) e.key: e.value,
      for (final e in preferred.entries)
        if (hasFailed(e.value)) e.key: e.value,
    };
  }

  static Uri? _url(Iterable<String> urls, CDNService line) =>
      Uri.tryParse(VideoUtils.getCdnUrl(urls, defaultCDNService: line));

  static CdnProbe? _best(List<CdnProbe> results) {
    CdnProbe? best;
    for (final result in results) {
      if (result.isOk && result.bps > (best?.bps ?? 0)) best = result;
    }
    return best;
  }

  bool _isRecent(DateTime time) => now().difference(time).abs() < _memory;

  Iterable<({DateTime time, double bps})> _recent(String host) =>
      _history[host]?.where((e) => _isRecent(e.time)) ?? const [];

  /// Whether the last few videos all did well.
  bool _isTrusted(Uri url, double neededBps) {
    final recent = _recent(url.host);
    return recent.length >= 3 && recent.every((e) => e.bps >= neededBps);
  }

  void _remember(Uri url, double bps) {
    final list = (_history[url.host] ??= [])..add((time: now(), bps: bps));
    if (list.length > 3) list.removeAt(0);
  }

  /// Downloads a part of [url] until [neededBps] is reached.
  @visibleForTesting
  static Future<CdnProbe> measure(
    CDNService line,
    Uri url, {
    required double neededBps,
    required int offset,
    required Duration timeout,
    required Future<void> cancelled,
  }) async {
    // Enough to tell, and little compared to the video.
    final maxBytes = (neededBps / 8 * 0.3).clamp(1536 * 1024, 4096 * 1024);

    final client = HttpClient()
      ..connectionTimeout = timeout
      ..userAgent = BrowserUa.pc;
    final watch = Stopwatch()..start();
    Duration? first;
    final meter = SpeedMeter();

    final done = Completer<void>();
    void finish() {
      if (!done.isCompleted) done.complete();
    }

    Future<void> download() async {
      final request = await client.getUrl(url);
      request.headers
        ..set(HttpHeaders.refererHeader, HttpString.baseUrl)
        // Like the player, some lines only accept requests without an end.
        ..set(HttpHeaders.rangeHeader, 'bytes=$offset-');
      final response = await request.close();
      if (response.statusCode ~/ 100 != 2) {
        throw HttpException('${response.statusCode}', uri: url);
      }
      await for (final chunk in response) {
        first ??= watch.elapsed;
        meter.add(watch.elapsed, chunk.length);
        if (done.isCompleted ||
            meter.bytes >= maxBytes ||
            meter.best >= neededBps) {
          break;
        }
      }
    }

    String? error;
    final timer = Timer(timeout, finish);
    unawaited(cancelled.then((_) => finish()));
    unawaited(
      download()
          .catchError((Object e) {
            // Closing the client below also ends up here.
            if (!done.isCompleted) {
              error = switch (e) {
                HttpException(:final message) => message,
                TimeoutException() => '超时',
                HandshakeException() => '加密连接失败',
                SocketException() => '连接失败',
                _ => '${e.runtimeType}',
              };
              if (kDebugMode) debugPrint('CdnSelector ${line.name}: $e');
            }
          })
          .whenComplete(finish),
    );
    await done.future;
    timer.cancel();
    watch.stop();
    client.close(force: true);
    final bps = error == null ? meter.result : 0.0;
    return CdnProbe(
      line: line,
      bps: bps,
      latency: first,
      error: error ?? (bps == 0 ? '超时' : null),
    );
  }
}

/// The speed of a download. It starts slowly, more so on far away lines, hence
/// the best moment counts rather than the average.
@visibleForTesting
class SpeedMeter {
  static const _window = Duration(milliseconds: 150);

  /// Data comes in bursts, faster ones than this aren't told apart.
  static const _minTime = Duration(milliseconds: 60);

  final _samples = <({Duration time, int bytes})>[];

  int bytes = 0;

  /// In bits per second, 0 until it is certain.
  double best = 0;

  void add(Duration time, int length) {
    bytes += length;
    // The first part may have been waiting for long.
    _samples.add((time: time, bytes: bytes));
    while (_samples.length > 2 && time - _samples[1].time >= _window) {
      _samples.removeAt(0);
    }
    final elapsed = time - _samples.first.time;
    if (elapsed >= _window) best = math.max(best, _speed(elapsed));
  }

  double _speed(Duration time) =>
      (bytes - _samples.first.bytes) * 8 / time.inMicroseconds * 1e6;

  /// Including downloads that were over before [best] was certain.
  double get result {
    if (best > 0 || _samples.length < 2) return best;
    final elapsed = _samples.last.time - _samples.first.time;
    return _speed(elapsed < _minTime ? _minTime : elapsed);
  }
}
