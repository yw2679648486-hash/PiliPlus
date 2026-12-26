import 'dart:math' as math;

import 'package:PiliPlus/services/play_stats/play_session.dart';

/// What several sessions have in common, made from their JSON.
class PlaySummary {
  PlaySummary(this.sessions) {
    final startups = <int>[];
    var cpuTime = 0.0, cpuSum = 0.0;
    for (final e in sessions) {
      final seconds = _int(e['played']);
      played += seconds;
      background += _int(e['background']);
      if (e['startup'] case final num ms) startups.add(ms.toInt());
      for (final cause in StallCause.values) {
        if (e['stall.${cause.name}'] case [final num count, final num ms]) {
          stalls[cause] = stalls[cause]! + count.toInt();
          stallMs += ms.toInt();
        }
        underruns[cause] =
            underruns[cause]! + _int(e['underrun.${cause.name}']);
      }
      longestStallMs = math.max(longestStallMs, _int(e['longestStall']));
      dropped += _int(e['dropped']);
      timestampJumps += _int(e['timestampJumps']);
      if (e['cpu'] case [_, final num average, final num max]) {
        cpuSum += average * seconds;
        cpuTime += seconds;
        cpuMax = math.max(cpuMax ?? 0, max.toDouble());
      }
      if (e['thermal'] case final Map thermal) {
        for (final MapEntry(:key, :value) in thermal.entries) {
          final index = int.tryParse('$key') ?? 0;
          if (index > 0) hotSeconds += _int(value);
        }
      }
      if (e['battery'] case [final num start, final num end, final num time]) {
        _batteryUsed += start - end;
        batterySeconds += time.toInt();
      }
      if (e['counts'] case final Map counts) {
        for (final MapEntry(:key, :value) in counts.entries) {
          this.counts.update(
            '$key',
            (e) => e + _int(value),
            ifAbsent: () => _int(value),
          );
        }
      }
    }
    if (cpuTime > 0) cpu = cpuSum / cpuTime;
    if (startups.isNotEmpty) {
      startups.sort();
      startupMs = startups[startups.length ~/ 2];
    }
  }

  static int _int(Object? value) => value is num ? value.toInt() : 0;

  final List<Map<String, dynamic>> sessions;

  /// In seconds.
  int played = 0;
  int background = 0;
  int hotSeconds = 0;

  /// The median.
  int? startupMs;
  final stalls = {for (final e in StallCause.values) e: 0};
  int stallMs = 0;
  int longestStallMs = 0;
  final underruns = {for (final e in StallCause.values) e: 0};
  int timestampJumps = 0;
  int dropped = 0;
  double? cpu;
  double? cpuMax;
  num _batteryUsed = 0;
  int batterySeconds = 0;
  final counts = <String, int>{};

  double _perHour(num value) => played == 0 ? 0 : value / played * 3600;

  /// Percent per hour. It is only known in whole percents (or worse), so that
  /// less than ten minutes tell nothing.
  double? get batteryPerHour =>
      batterySeconds < 600 ? null : _batteryUsed / batterySeconds * 3600;

  static Map<PlayKind, PlaySummary> byKind(
    List<Map<String, dynamic>> sessions,
  ) => {
    for (final kind in PlayKind.values)
      if (sessions.where((e) => e['kind'] == kind.name).toList() case final list
          when list.isNotEmpty)
        kind: PlaySummary(list),
  };

  static String _time(int seconds) => seconds < 60
      ? '$seconds 秒'
      : seconds < 3600
      ? '${seconds ~/ 60} 分钟'
      : '${(seconds / 3600).toStringAsFixed(1)} 小时';

  /// In the words of the user.
  List<String> describe() {
    final network = stalls[StallCause.network]!;
    final device = stalls[StallCause.device]!;
    final cracks = underruns[StallCause.network]!;
    final deviceCracks = underruns[StallCause.device]!;
    final switches = counts['switch.done'] ?? 0;
    final reopened =
        (counts['switch.failed'] ?? 0) + (counts['switch.unsupported'] ?? 0);
    return [
      '${sessions.length} 次，共 ${_time(played)}'
          '${background > 0 ? '（后台 ${_time(background)}）' : ''}',
      if (startupMs case final ms?) '打开用时：${(ms / 1000).toStringAsFixed(1)} 秒',
      if (network + device == 0)
        '卡顿：没有'
      else
        '卡顿：每小时 ${_perHour(network + device).toStringAsFixed(1)} 次，'
            '网络 $network 次、软件 $device 次，'
            '共 ${(stallMs / 1000).toStringAsFixed(1)} 秒，'
            '最长 ${(longestStallMs / 1000).toStringAsFixed(1)} 秒',
      if (cracks + deviceCracks > 0) '声音断开（爆音）：网络 $cracks 次、软件 $deviceCracks 次',
      if (timestampJumps > 0) '直播流时间跳变：$timestampJumps 次',
      if (switches + reopened > 0) '换线：无缝 $switches 次，重新打开 $reopened 次',
      if (dropped > 0) '丢帧：每小时 ${_perHour(dropped).round()} 帧',
      if (cpu case final cpu?)
        '处理器占用：平均 ${cpu.round()}%，最高 ${cpuMax!.round()}%（单核为100%）',
      if (batteryPerHour case final percent?)
        '耗电：每小时约 ${percent.toStringAsFixed(1)}%',
      if (hotSeconds > 0) '发热：${_time(hotSeconds)}',
    ];
  }
}
