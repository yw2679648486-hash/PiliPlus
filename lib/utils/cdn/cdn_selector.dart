import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:PiliPlus/models/common/video/cdn_type.dart';
import 'package:PiliPlus/utils/cdn/range_relay.dart';
import 'package:PiliPlus/utils/connectivity_utils.dart';
import 'package:PiliPlus/utils/platform_utils.dart';
import 'package:PiliPlus/utils/video_utils.dart';
import 'package:flutter/foundation.dart';

/// A way to get a video.
@immutable
class CdnLine {
  const CdnLine({
    required this.key,
    required this.url,
    required this.name,
    this.label,
    this.grpc = false,
  });

  /// Tells it apart from the others of a video, and recognizes it for others.
  final String key;
  final String url;
  final String name;

  /// What the user sees, [name] if `null`.
  final String? label;

  /// Whether [url] is meant for the app of Bilibili rather than its website.
  final bool grpc;

  @override
  String toString() => '$name $key';
}

/// What was measured of a line, [bps] is 0 if it failed.
@immutable
class CdnProbe {
  const CdnProbe({
    required this.line,
    required this.bps,
    this.latency,
    this.error,
  });

  final CdnLine line;
  final double bps;
  final Duration? latency;
  final String? error;

  bool get isOk => bps > 0;

  @override
  String toString() => isOk
      ? '${line.label ?? line.name} ${(bps / 1e6).toStringAsFixed(0)}Mbps'
            '/${latency?.inMilliseconds}毫秒'
      : '${line.label ?? line.name} 失败${error == null ? '' : '($error)'}';
}

@immutable
class CdnChoice {
  const CdnChoice(this.line, {required this.isOk, this.probes = const []});

  final CdnLine line;

  /// Whether it is known to work.
  final bool isOk;
  final List<CdnProbe> probes;
}

typedef RelayFunction = Future<String?> Function(String url, {bool grpc});

typedef ProbeFunction = Future<CdnProbe> Function(
  CdnLine line, {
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
    @visibleForTesting RelayFunction? relay,
  }) : _relay = relay ?? RangeRelay.instance.relay;

  static final instance = CdnSelector();

  /// The mirrors that are reachable from most places.
  static List<CDNService> mirrors = [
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
  final RelayFunction _relay;

  final _history = <String, List<({DateTime time, double bps})>>{};

  /// The best that could be had when it wasn't enough.
  ({DateTime time, double bps})? _slow;
  bool? _isWiFi;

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

  /// The addresses to use for each of [parts], which belong together, with the
  /// line that the user chose or the best one.
  ///
  /// With [retry] a line is looked for in any case, since the last one failed.
  /// [relay] is for this device only, others can't connect to it.
  Future<List<CdnLine>> linesFor(
    List<Iterable<String>> parts, {
    required double neededBps,
    bool isAudio = false,
    bool grpc = false,
    bool retry = false,
    bool relay = true,
  }) async {
    if (parts.isEmpty) return const [];
    if (VideoUtils.cdnService != CDNService.auto && !retry) {
      return [
        for (final urls in parts)
          CdnLine(
            key: 'chosen',
            url: VideoUtils.getCdnUrl(urls, isAudio: isAudio),
            name: VideoUtils.cdnService.name,
            grpc: grpc,
          ),
      ];
    }
    if (PlatformUtils.isMobile) isWiFi = await ConnectivityUtils.isWiFi;
    final line = (await choose(
      parts.first,
      neededBps: neededBps,
      verify: retry,
      grpc: grpc,
      relay: relay,
    )).line;
    return [
      line,
      // Measuring each of them would take too long.
      for (final urls in parts.skip(1))
        await linesOf(urls, grpc: grpc, relay: relay).then(
          (lines) => lines.firstWhere(
            (e) => e.key == line.key,
            orElse: () => lines.first,
          ),
        ),
    ];
  }

  /// The line to open a video with. If [verify] is set, those that did well
  /// before are asked too.
  Future<CdnChoice> choose(
    Iterable<String> urls, {
    required double neededBps,
    Set<String> avoid = const {},
    bool verify = false,
    bool grpc = false,
    bool relay = true,
  }) async {
    final lines = _sort(await linesOf(urls, grpc: grpc, relay: relay), avoid);
    final first = lines.first;
    if (!verify) {
      if (_isTrusted(first, neededBps)) return CdnChoice(first, isOk: true);
      if (_slow case final slow?
          when _isRecent(slow.time) && neededBps > slow.bps) {
        double speed(CdnLine line) => _recent(line).lastOrNull?.bps ?? 0;
        final best = lines.reduce((a, b) => speed(b) > speed(a) ? b : a);
        if (speed(best) > 0) return CdnChoice(best, isOk: true);
      }
    }

    final results = <CdnProbe>[];
    final cancel = Completer<void>();
    final done = Completer<void>();
    var pending = lines.length;

    void start(CdnLine line) {
      probe(
        line,
        neededBps: neededBps,
        offset: 0,
        timeout: openTimeout,
        cancelled: cancel.future,
      ).then((result) {
        pending--;
        if (cancel.isCompleted) return;
        results.add(result);
        _remember(line, result.bps);
        if (!done.isCompleted && (pending == 0 || result.bps >= neededBps)) {
          done.complete();
        }
      });
    }

    start(first);
    await Future.any([
      done.future,
      Future.doWhile(() async {
        await Future.delayed(const Duration(milliseconds: 20));
        // No need to wait for a line that failed.
        return results.isEmpty && !cancel.isCompleted;
      }),
      Future.delayed(_headStart),
    ]);
    if (!done.isCompleted) {
      lines.skip(1).forEach(start);
      await Future.any([
        done.future,
        Future.delayed(openTimeout + const Duration(milliseconds: 100)),
      ]);
    }
    cancel.complete();

    final best = _best(results);
    // Then it is the network, asking for every video would only delay them.
    _slow = best == null || best.bps < neededBps
        ? (time: now(), bps: best?.bps ?? 0)
        : null;
    return CdnChoice(
      best?.line ?? first,
      isOk: best != null,
      probes: List.unmodifiable(results),
    );
  }

  /// A better line than [current], which doesn't keep up, or `null`.
  ///
  /// It is [current] itself if there is nothing wrong with it any more: the
  /// connection may just be stuck.
  Future<({CdnLine? line, List<CdnProbe> probes})> chooseOther(
    Iterable<String> urls, {
    required CdnLine current,
    required double neededBps,
    int offset = 0,
    Set<String> avoid = const {},
  }) async {
    final lines = _sort(await linesOf(urls), avoid.difference({current.key}));
    final cancel = Completer<void>();
    final probes = await Future.wait([
      for (final line in lines)
        probe(
          line,
          neededBps: double.infinity,
          offset: offset,
          timeout: switchTimeout,
          cancelled: cancel.future,
        ),
    ]);
    for (final result in probes) {
      _remember(result.line, result.bps);
    }

    CdnLine? line;
    if (_best(probes) case final best?) {
      final now = probes.where((e) => e.line.key == current.key).firstOrNull;
      if (now == null || best.bps > now.bps * 1.5) {
        line = best.line;
      } else if (now.bps >= neededBps) {
        line = current;
      }
    }
    return (line: line, probes: probes);
  }

  /// To be called when playing with [line] stalled.
  void reportSlow(CdnLine line) {
    _remember(line, 0);
    _slow = null;
  }

  /// All ways to get a video, in order of preference: as Bilibili gave them to
  /// this user, then from other mirrors.
  @visibleForTesting
  Future<List<CdnLine>> linesOf(
    Iterable<String> urls, {
    bool grpc = false,
    bool relay = true,
  }) async {
    final lines = <String, CdnLine>{};
    final labels = <String, int>{};
    void add(String kind, String url, [String? name]) {
      // They are signed in another way for the app.
      final key = '${grpc ? 'app-' : ''}$kind>${Uri.tryParse(url)?.host}';
      if (lines.containsKey(key)) return;
      final label = CDNService.labelOf(url);
      final count = labels[label] = (labels[label] ?? 0) + 1;
      lines[key] = CdnLine(
        key: key,
        url: url,
        name: name ?? CDNService.shortNameOf(url),
        label: count == 1 ? label : '$label（$count）',
        grpc: grpc,
      );
    }

    final mirror = urls.where(VideoUtils.isMirror).toList();
    final akamai = urls.where(VideoUtils.isAkamai).toList();
    final resources = urls.where(VideoUtils.isMcdnResource).toList();
    final others = urls
        .where(
          (e) =>
              !mirror.contains(e) &&
              !akamai.contains(e) &&
              !resources.contains(e),
        )
        .toList();

    for (final url in mirror) {
      add('mirror', url);
    }
    for (final url in others) {
      add('other', url);
    }
    // Not every signature is accepted by the mirrors.
    for (final (kind, sources) in [
      ('mirror', mirror),
      if (mirror.isEmpty) ...[('akamai', akamai), ('other', others)],
    ]) {
      final uri = sources.isEmpty ? null : Uri.tryParse(sources.first);
      if (uri == null || !uri.path.contains('/upgcxcode/')) continue;
      for (final service in mirrors) {
        add(kind, VideoUtils.onHost(sources.first, service.host!));
      }
    }
    if (akamai.isNotEmpty && relay) {
      final url = await _relay(akamai.first, grpc: grpc);
      if (url != null) add('relay', url, 'akamai');
    }
    if (lines.isEmpty) {
      add('default', VideoUtils.getCdnUrl(urls, defaultCDNService: .backupUrl));
    } else if (mirror.isEmpty && resources.isNotEmpty) {
      add(
        'proxy',
        VideoUtils.getCdnUrl(resources, defaultCDNService: .backupUrl),
      );
    }
    return lines.values.toList();
  }

  List<CdnLine> _sort(List<CdnLine> all, Set<String> avoid) {
    final preferred = all.where((e) => !avoid.contains(e.key));
    if (preferred.isEmpty) return all;
    // Those that failed lately go last.
    bool hasFailed(CdnLine line) => _recent(line).lastOrNull?.bps == 0;
    return [
      ...preferred.where((e) => !hasFailed(e)),
      ...preferred.where(hasFailed),
    ];
  }

  static CdnProbe? _best(List<CdnProbe> results) {
    CdnProbe? best;
    for (final result in results) {
      if (result.isOk && result.bps > (best?.bps ?? 0)) best = result;
    }
    return best;
  }

  bool _isRecent(DateTime time) => now().difference(time).abs() < _memory;

  Iterable<({DateTime time, double bps})> _recent(CdnLine line) =>
      _history[line.key]?.where((e) => _isRecent(e.time)) ?? const [];

  /// Whether the last few videos all did well.
  bool _isTrusted(CdnLine line, double neededBps) {
    final recent = _recent(line);
    return recent.length >= 3 && recent.every((e) => e.bps >= neededBps);
  }

  void _remember(CdnLine line, double bps) {
    final list = (_history[line.key] ??= [])..add((time: now(), bps: bps));
    if (list.length > 3) list.removeAt(0);
  }

  /// Downloads a part of [line] until [neededBps] is reached.
  @visibleForTesting
  static Future<CdnProbe> measure(
    CdnLine line, {
    required double neededBps,
    required int offset,
    required Duration timeout,
    required Future<void> cancelled,
  }) async {
    final url = Uri.parse(line.url);
    // Enough to tell, and little compared to the video.
    final maxBytes = (neededBps / 8 * 0.3).clamp(1536 * 1024, 4096 * 1024);

    final (userAgent, referer) = playerHeaders(line.grpc);
    final client = HttpClient()
      ..connectionTimeout = timeout
      ..userAgent = userAgent;
    final watch = Stopwatch()..start();
    Duration? first;
    final meter = SpeedMeter();

    final done = Completer<void>();
    void finish() {
      if (!done.isCompleted) done.complete();
    }

    Future<void> download() async {
      final request = await client.getUrl(url);
      if (referer != null) {
        request.headers.set(HttpHeaders.refererHeader, referer);
      }
      // Like the player, some lines only accept requests without an end.
      request.headers.set(HttpHeaders.rangeHeader, 'bytes=$offset-');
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
