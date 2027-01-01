import 'dart:convert';
import 'dart:io';

import 'package:PiliPlus/services/play_stats/play_session.dart';
import 'package:PiliPlus/services/play_stats/play_stats.dart';
import 'package:PiliPlus/services/play_stats/play_summary.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late int now;
  setUp(() => now = 1000);
  PlaySession create([PlayKind kind = PlayKind.live]) =>
      PlaySession(kind, clock: () => now, startedAt: DateTime(2026, 12, 27));

  /// Playing after [ms].
  PlaySession started({int ms = 800}) {
    final session = create();
    now += ms;
    return session
      ..onPlaying(true)
      ..onStarted();
  }

  test('tells the network from the device', () {
    final session = started();
    expect(session.toJson()['startup'], 800);

    now += 10000;
    session.onLoading(true, buffered: 0);
    now += 1500;
    session.onLoading(false);
    now += 5000;
    session.onLoading(true, buffered: 5);
    now += 500;
    session.onLoading(false);
    session
      ..onUnderrun(0.1)
      ..onLog('ao/audiounit', 'Audio device underrun detected.', () => 6);
    final json = session.toJson();
    expect(json['stall.network'], [1, 1500]);
    expect(json['stall.device'], [1, 500]);
    expect(json['longestStall'], 1500);
    expect(json['underrun.network'], 1);
    expect(json['underrun.device'], 1);
    expect(json['played'], 17);
    expect((json['events'] as List).first, [10, 'stall.network', 1500]);
  });

  test('loading is expected at the start, after a jump and at the end', () {
    final session = create()..onPlaying(true);
    session.onLoading(true, buffered: 0);
    now += 2000;
    session
      ..onLoading(false)
      ..onStarted();
    now += 5000;
    session
      ..onSeek()
      ..onLoading(true, buffered: 0);
    now += 700;
    session.onLoading(false);
    now += 60000;
    session.onLoading(true, buffered: 0);
    now += 20;
    session.onPlaying(false);
    final json = session.toJson();
    expect(session.stalls, 0);
    expect(json['seekLoads'], [1, 700]);
    expect(json.containsKey('stall.network'), isFalse);
  });

  test('counts a stall that still lasts', () {
    final session = started();
    now += 5000;
    session.onLoading(true, buffered: 0);
    now += 9000;
    expect(session.toJson()['stall.network'], [1, 9000]);
  });

  test('keeps no addresses and not too much', () {
    final session = started();
    for (var i = 0; i < 100; i++) {
      now += 1000;
      session
        ..onLog(
          'ffmpeg',
          'http: $i of https://a.b/c?token=secret&mid=1',
          () => 1,
        )
        ..onLog('x${String.fromCharCode(97 + i % 26)}', 'warning', () => 1)
        ..onEvent('switch.done', ms: 5);
    }
    final json = session.toJson();
    expect(jsonEncode(json), isNot(contains('secret')));
    expect((json['warnings'] as Map)['ffmpeg: http: # of <url>'], 100);
    expect((json['warnings'] as Map).length, lessThanOrEqualTo(8));
    expect(json['events'], hasLength(40));
    expect(json['counts'], {'switch.done': 100});
  });

  test('samples', () {
    final session = started()
      ..onSample(cpu: 20, buffered: 8, thermal: 0, dropped: 3)
      ..onBattery(80);
    now += 600000;
    session
      ..onSample(cpu: 40, buffered: 2, thermal: 1, dropped: 5)
      // Another player.
      ..onSample(dropped: 1)
      ..onEvenness(unpaced: 40, paced: 0, irregular: 2)
      ..onBattery(78);
    final json = session.toJson();
    expect(json['cpu'], [20, 30, 40]);
    expect(json['buffer'], [2, 5, 8]);
    expect(json['dropped'], 6);
    expect(json['unpaced'], [40, 40, 40]);
    expect(json['uneven'], [0, 0, 0]);
    expect(json['irregular'], [2, 2, 2]);
    expect(json['thermal'], {'0': 0, '1': 600});
    expect(json['battery'], [80, 78, 600]);
    session.onBattery(null);
    expect(session.toJson().containsKey('battery'), isFalse);
  });

  test('sums up', () {
    Map<String, dynamic> session() {
      final session = started();
      now += 1800000;
      session
        ..onLoading(true, buffered: 0)
        ..onSample(cpu: 30);
      now += 2000;
      session
        ..onLoading(false)
        ..onEvent('switch.done');
      // As read from the file.
      return jsonDecode(jsonEncode(session.toJson())) as Map<String, dynamic>;
    }

    final kinds = PlaySummary.byKind([session(), session()]);
    expect(kinds.keys, [PlayKind.live]);
    final text = kinds[PlayKind.live]!.describe();
    expect(text.first, '2 次，共 1.0 小时');
    expect(text, contains('卡顿：每小时 2.0 次，网络 2 次、软件 0 次，共 4.0 秒，最长 2.0 秒'));
    expect(text, contains('换线：无缝 2 次，重新打开 0 次'));
    expect(text, contains('处理器占用：平均 30%，最高 30%（单核为100%）'));
  });

  group('file', () {
    late Directory dir;
    setUp(() => dir = Directory.systemTemp.createTempSync('play_stats'));
    tearDown(() => dir.deleteSync(recursive: true));

    PlaySession played() {
      final session = started();
      now += 60000;
      return session;
    }

    test('keeps the sessions', () async {
      final stats = PlayStats(dir.path);
      await stats.checkpoint(played());
      await stats.add(played());
      // Nothing was played.
      await stats.add(create());
      expect(await stats.read(), hasLength(1));
      expect(await PlayStats(dir.path).read(), hasLength(1));
      await stats.clear();
      expect(await stats.read(), isEmpty);
    });

    test('has the one the app was closed during', () async {
      await PlayStats(dir.path).checkpoint(played());
      final stats = PlayStats(dir.path);
      expect(await stats.read(), hasLength(1));
      expect(await stats.read(), hasLength(1));
    });

    test('has a limit, and survives a broken line', () async {
      final stats = PlayStats(dir.path, maxBytes: 2000);
      for (var i = 0; i < 50; i++) {
        await stats.add(played());
      }
      final file = File('${dir.path}/play_stats.jsonl');
      expect(file.lengthSync(), lessThanOrEqualTo(2000));
      final count = (await stats.read()).length;
      expect(count, greaterThan(3));
      file.writeAsStringSync('{"kind":', mode: FileMode.append);
      expect(await stats.read(), hasLength(count));
    });
  });
}
