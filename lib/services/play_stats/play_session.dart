import 'dart:math' as math;

enum PlayKind {
  video('视频'),
  live('直播'),
  local('离线视频'),
  listening('听视频'),
  system('系统播放器');

  const PlayKind(this.label);
  final String label;
}

/// Something the user notices, with what is needed to tell its cause.
enum StallCause {
  /// All that was loaded had been played.
  network,

  /// There was enough, so that the app or the device was too slow.
  device,
}

/// Counts what happens while one video is played.
///
/// Only numbers and names of servers and formats: no titles, ids, addresses or
/// accounts.
class PlaySession {
  PlaySession(this.kind, {int Function()? clock, DateTime? startedAt})
    : _clock = clock ?? _stopwatchClock(),
      startedAt = startedAt ?? DateTime.now() {
    _begin = _clock();
  }

  static int Function() _stopwatchClock() {
    final watch = Stopwatch()..start();
    return () => watch.elapsedMilliseconds;
  }

  final PlayKind kind;
  final DateTime startedAt;

  /// In milliseconds.
  final int Function() _clock;
  late final int _begin;

  /// Loading is expected for that long after a jump.
  static const _seekGrace = 3000;

  /// Nobody notices, e.g. before it ends.
  static const _shortestStall = 100;

  /// With less than that, in seconds, a stall is due to loading.
  static const _emptyBuffer = 0.4;
  static const _maxEvents = 40;
  static const _maxWarnings = 8;

  /// What was played: codec, decoder, size, output and so on.
  final media = <String, Object>{};
  final hosts = <String>{};

  int? startupMs;

  /// Whether it was to play at once.
  bool measuresStartup = true;
  int _playedMs = 0;
  int _backgroundMs = 0;
  int? _playingSince;
  int? _backgroundSince;
  int? _seekAt;

  final _stallCounts = {for (final e in StallCause.values) e: 0};
  final _stallMs = {for (final e in StallCause.values) e: 0};
  int _longestStallMs = 0;
  int _seekLoads = 0;
  int _seekLoadMs = 0;
  ({int start, StallCause? cause})? _loading;

  final _underruns = {for (final e in StallCause.values) e: 0};
  int _timeJumps = 0;
  final _counters = <String, int>{};
  final _events = <List<Object>>[];
  final _warnings = <String, int>{};

  final _cpu = _Range(), _buffer = _Range(), _memory = _Range();
  final _thermalMs = <int, int>{};
  int? _lastSample;
  int _droppedBefore = 0;
  int _dropped = 0;
  final _uneven = _Range();
  final _unpaced = _Range();
  final _irregular = _Range();
  int? _batteryStart, _batteryEnd, _batteryStartAt, _batteryEndAt;

  int get _now => _clock() - _begin;
  bool get isPlaying => _playingSince != null;
  int get playedMs =>
      _playedMs + (_playingSince == null ? 0 : _now - _playingSince!);
  int get stalls => _stallCounts.values.reduce((a, b) => a + b);

  /// Nothing to learn from.
  bool get isEmpty => playedMs < 3000 && _counters.isEmpty;

  void onPlaying(bool isPlaying) {
    if (isPlaying) {
      _playingSince ??= _now;
    } else if (_playingSince case final since?) {
      _playedMs += _now - since;
      _playingSince = null;
      // Whether it would have loaded any longer is unknown.
      onLoading(false);
    }
  }

  /// The first picture or sound.
  void onStarted() => startupMs ??= _now;

  void onSeek() => _seekAt = _now;

  /// [buffered] is what is loaded, in seconds.
  void onLoading(bool isLoading, {double? buffered}) {
    if (!isLoading) {
      if (_loading case (:final start, :final cause)) {
        final ms = _now - start;
        if (ms < _shortestStall) {
          _loading = null;
          return;
        }
        if (cause == null) {
          _seekLoads++;
          _seekLoadMs += ms;
        } else {
          _stallCounts[cause] = _stallCounts[cause]! + 1;
          _stallMs[cause] = _stallMs[cause]! + ms;
          _longestStallMs = math.max(_longestStallMs, ms);
          onEvent('stall.${cause.name}', ms: ms, at: start, isCounted: false);
        }
        _loading = null;
      }
      return;
    }
    if (_loading != null || startupMs == null || !isPlaying) return;
    final isSeeking = _seekAt != null && _now - _seekAt! < _seekGrace;
    _loading = (start: _now, cause: isSeeking ? null : _causeOf(buffered));
  }

  static StallCause _causeOf(double? buffered) =>
      (buffered ?? 0) > _emptyBuffer ? .device : .network;

  /// The sound output had nothing to play, which is heard as a crack.
  void onUnderrun(double? buffered) {
    if (startupMs == null || _seekAt != null && _now - _seekAt! < _seekGrace) {
      return;
    }
    final cause = _causeOf(buffered);
    _underruns[cause] = _underruns[cause]! + 1;
    onEvent('underrun.${cause.name}', isCounted: false);
  }

  static final _url = RegExp(r'\S*://\S+');
  static final _number = RegExp(r'\d+(\.\d+)?');

  /// A message of the player, at least a warning. [buffered] is only read if
  /// it is needed.
  void onLog(String prefix, String text, double? Function() buffered) {
    if (text.contains('underrun')) return onUnderrun(buffered());
    if (text.contains('timestamp reset') ||
        text.contains('Invalid audio PTS') ||
        text.contains('Invalid video timestamp')) {
      _timeJumps++;
      onEvent('timestamp', isCounted: false);
    }
    // The same one with other numbers is the same one.
    final name =
        '$prefix: ${text.replaceAll(_url, '<url>').replaceAll(_number, '#')}';
    final short = name.length > 100 ? name.substring(0, 100) : name;
    if (_warnings.containsKey(short) || _warnings.length < _maxWarnings) {
      _warnings.update(short, (e) => e + 1, ifAbsent: () => 1);
    }
  }

  /// E.g. another server was chosen, which took [ms].
  void onEvent(String name, {int? ms, int? at, bool isCounted = true}) {
    if (isCounted) _counters.update(name, (e) => e + 1, ifAbsent: () => 1);
    if (_events.length < _maxEvents) {
      _events.add([(at ?? _now) ~/ 1000, name, ?ms]);
    }
  }

  void onBackground(bool isInBackground) {
    if (isInBackground) {
      _backgroundSince ??= _now;
    } else if (_backgroundSince case final since?) {
      _backgroundMs += _now - since;
      _backgroundSince = null;
    }
  }

  /// To be called regularly while it is playing.
  /// See `FrameInterpolation.evenness`.
  void onEvenness({
    required double unpaced,
    required double paced,
    required double irregular,
  }) {
    _unpaced.add(unpaced);
    _uneven.add(paced);
    _irregular.add(irregular);
  }

  void onSample({
    double? cpu,
    double? buffered,
    int? memoryMB,
    int? thermal,
    int? dropped,
  }) {
    if (cpu != null) _cpu.add(cpu);
    if (buffered != null) _buffer.add(buffered);
    if (memoryMB != null) _memory.add(memoryMB.toDouble());
    if (dropped != null) {
      // It starts again with another player or file.
      if (dropped < _droppedBefore) _droppedBefore = 0;
      _dropped += dropped - _droppedBefore;
      _droppedBefore = dropped;
    }
    if (thermal != null) {
      final ms = _now - (_lastSample ?? _now);
      _thermalMs.update(thermal, (e) => e + ms, ifAbsent: () => ms);
    }
    _lastSample = _now;
  }

  /// Not to be counted in for the next sample.
  void onSamplingPaused() => _lastSample = null;

  /// [percent] is `null` if it is charging or unknown.
  void onBattery(int? percent) {
    if (percent == null) {
      // Can't be told apart any more.
      _batteryStart = _batteryEnd = null;
      return;
    }
    if (_batteryStart == null) {
      _batteryStart = percent;
      _batteryStartAt = playedMs;
    }
    _batteryEnd = percent;
    _batteryEndAt = playedMs;
  }

  Map<String, dynamic> toJson() {
    final loading = _loading;
    final pending = loading == null || loading.cause == null
        ? 0
        : _now - loading.start;
    final batteryMs = (_batteryEndAt ?? 0) - (_batteryStartAt ?? 0);
    return {
      'kind': kind.name,
      'at': startedAt.toIso8601String().substring(0, 19),
      'played': playedMs ~/ 1000,
      'background':
          (_backgroundMs +
              (_backgroundSince == null ? 0 : _now - _backgroundSince!)) ~/
          1000,
      if (measuresStartup) 'startup': ?startupMs,
      if (hosts.isNotEmpty) 'hosts': hosts.toList(),
      if (media.isNotEmpty) 'media': media,
      for (final e in StallCause.values)
        if (_stallCounts[e]! > 0 || pending > 0 && loading!.cause == e)
          'stall.${e.name}': [
            _stallCounts[e]! + (pending > 0 && loading!.cause == e ? 1 : 0),
            _stallMs[e]! + (pending > 0 && loading!.cause == e ? pending : 0),
          ],
      if (_longestStallMs > 0) 'longestStall': _longestStallMs,
      if (_seekLoads > 0) 'seekLoads': [_seekLoads, _seekLoadMs],
      for (final e in StallCause.values)
        if (_underruns[e]! > 0) 'underrun.${e.name}': _underruns[e],
      if (_timeJumps > 0) 'timestampJumps': _timeJumps,
      if (_dropped > 0) 'dropped': _dropped,
      'uneven': ?_uneven.toJson(),
      'unpaced': ?_unpaced.toJson(),
      'irregular': ?_irregular.toJson(),
      'cpu': ?_cpu.toJson(),
      'buffer': ?_buffer.toJson(),
      'memory': ?_memory.toJson(),
      if (_thermalMs.values.any((e) => e > 0))
        'thermal': {
          for (final MapEntry(:key, :value) in _thermalMs.entries)
            '$key': value ~/ 1000,
        },
      if (_batteryStart != null && batteryMs > 0)
        'battery': [_batteryStart, _batteryEnd, batteryMs ~/ 1000],
      if (_counters.isNotEmpty) 'counts': _counters,
      if (_events.isNotEmpty) 'events': _events,
      if (_warnings.isNotEmpty) 'warnings': _warnings,
    };
  }
}

/// Lowest, average and highest.
class _Range {
  double _min = double.infinity;
  double _max = double.negativeInfinity;
  double _sum = 0;
  int _count = 0;

  void add(double value) {
    if (!value.isFinite) return;
    _min = math.min(_min, value);
    _max = math.max(_max, value);
    _sum += value;
    _count++;
  }

  static double _round(double value) => (value * 10).round() / 10;

  List<double>? toJson() =>
      _count == 0 ? null : [_round(_min), _round(_sum / _count), _round(_max)];
}
