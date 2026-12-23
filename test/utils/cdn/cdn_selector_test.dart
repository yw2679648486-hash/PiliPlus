import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:PiliPlus/models/common/video/cdn_type.dart';
import 'package:PiliPlus/utils/cdn/cdn_selector.dart';
import 'package:flutter_test/flutter_test.dart';

const _urls = [
  'https://upos-hz-mirrorakam.akamaized.net/upgcxcode/1/2/3/v.m4s?os=akam',
  'https://upos-sz-mirrorcosov.bilivideo.com/upgcxcode/1/2/3/v.m4s?os=cosov',
];

void main() {
  // The line and how fast it is, in Mbps.
  late Map<CDNService, double> speeds;
  late List<CDNService> asked;
  late Map<CDNService, int> delays;
  late DateTime time;
  late CdnSelector selector;

  setUp(() {
    speeds = {};
    delays = {};
    asked = [];
    time = DateTime(2026);
    selector = CdnSelector(
      now: () => time,
      probe:
          (
            line,
            url, {
            required neededBps,
            required offset,
            required timeout,
            required cancelled,
          }) async {
            asked.add(line);
            await Future.delayed(Duration(milliseconds: delays[line] ?? 1));
            return CdnProbe(
              line: line,
              bps: (speeds[line] ?? 0) * 1e6,
              latency: Duration.zero,
            );
          },
    );
  });

  Future<CDNService> choose({
    double need = 8,
    Set<CDNService> avoid = const {},
  }) => selector.choose(_urls, neededBps: need * 1e6, avoid: avoid);

  test('keeps the line of Bilibili if it is fast enough', () async {
    speeds = {CDNService.backupUrl: 12, CDNService.hw_08h: 100};
    expect(await choose(), CDNService.backupUrl);
    expect(asked, [CDNService.backupUrl]);
  });

  test('takes another one for a high bitrate', () async {
    speeds = {CDNService.backupUrl: 12, CDNService.hw_08h: 100};
    expect(await choose(need: 50), CDNService.hw_08h);
    // cosov is the same as the default here
    expect(asked, isNot(contains(CDNService.cosov)));
  });

  test("doesn't wait for a line that doesn't answer", () async {
    delays = {CDNService.backupUrl: 5000};
    speeds = {CDNService.backupUrl: 100, CDNService.hw_08ct: 40};
    final watch = Stopwatch()..start();
    expect(await choose(), CDNService.hw_08ct);
    expect(watch.elapsedMilliseconds, lessThan(1000));
  });

  test('opens the video soon even if nothing answers', () async {
    delays = {for (final line in CDNService.values) line: 60000};
    final watch = Stopwatch()..start();
    expect(await choose(), CDNService.backupUrl);
    expect(watch.elapsedMilliseconds, lessThan(2000));
  });

  test('a line that did well a few times is used right away', () async {
    speeds = {CDNService.backupUrl: 30, CDNService.hw_08h: 100};
    for (var i = 0; i < 3; i++) {
      await choose();
    }
    asked.clear();
    expect(await choose(), CDNService.backupUrl);
    expect(asked, isEmpty);
    // not known to be enough for this one
    expect(await choose(need: 50), CDNService.hw_08h);
    expect(asked, isNotEmpty);

    asked.clear();
    time = time.add(const Duration(minutes: 11));
    await choose();
    expect(asked, isNotEmpty);
  });

  test('a slow network is not measured for every video', () async {
    speeds = {CDNService.backupUrl: 2, CDNService.hw_08h: 1};
    expect(await choose(), CDNService.backupUrl);
    asked.clear();
    await choose();
    expect(asked, isEmpty);
    selector
      ..isWiFi = true
      ..isWiFi = false;
    await choose();
    expect(asked, isNotEmpty);
  });

  test('the fastest line is kept if none is enough for a video', () async {
    speeds = {CDNService.backupUrl: 12, CDNService.hw_08h: 40};
    expect(await choose(need: 50), CDNService.hw_08h);
    asked.clear();
    expect(await choose(need: 60), CDNService.hw_08h);
    expect(asked, isEmpty);
    // this may be easier
    expect(await choose(), CDNService.backupUrl);
    expect(asked, isNotEmpty);
  });

  test(
    'a line that stalled is asked last, and avoided for the video',
    () async {
      speeds = {for (final line in CdnSelector.lines) line: 100};
      selector.reportSlow(_urls.last);
      expect(await choose(), CDNService.hw_08h);
      expect(asked, [CDNService.hw_08h]);
      asked.clear();
      await choose(avoid: {CDNService.backupUrl});
      expect(asked, isNot(contains(CDNService.backupUrl)));
      expect(asked, isNot(contains(CDNService.cosov)));
    },
  );

  group('while playing', () {
    Future<CDNService?> other() => selector.chooseOther(
      _urls,
      current: CDNService.backupUrl,
      neededBps: 8e6,
    );

    test('switches to a clearly faster line', () async {
      speeds = {CDNService.backupUrl: 3, CDNService.hw_08h: 30};
      expect(await other(), CDNService.hw_08h);
    });

    test('reconnects if the line is fine', () async {
      speeds = {CDNService.backupUrl: 50, CDNService.hw_08h: 60};
      expect(await other(), CDNService.backupUrl);
    });

    test('stays if none is better, or without network', () async {
      speeds = {CDNService.backupUrl: 3, CDNService.hw_08h: 4};
      expect(await other(), isNull);
      speeds = {};
      expect(await other(), isNull);
    });
  });

  test('the speed counts once it is certain', () {
    SpeedMeter meter(List<(int ms, int kb)> parts) {
      final meter = SpeedMeter();
      for (final (ms, kb) in parts) {
        meter.add(Duration(milliseconds: ms), kb * 1000);
      }
      return meter;
    }

    expect(meter([(300, 100)]).result, 0);
    // over within a moment
    expect(meter([(300, 100), (310, 1500)]).result, 1500e3 * 8 / 0.06);
    // slow start, 1 MB in the last 150 ms
    final slowStart = meter([
      (300, 10),
      (400, 20),
      (500, 50),
      (650, 500),
      (700, 500),
    ]);
    expect(slowStart.best, greaterThan(35e6));
    expect(slowStart.best, lessThan(60e6));
  });

  group('measuring', () {
    late HttpServer server;
    late int port;
    late void Function(HttpRequest) handler;

    setUp(() async {
      HttpOverrides.global = null;
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      port = server.port;
      server.listen((request) => handler(request));
    });
    tearDown(() => server.close(force: true));

    Future<CdnProbe> measure({double need = 8e6}) => CdnSelector.measure(
      CDNService.cosov,
      Uri.parse('http://127.0.0.1:$port/v.m4s'),
      neededBps: need,
      offset: 100,
      timeout: const Duration(milliseconds: 800),
      cancelled: Completer<void>().future,
    );

    test('asks like the player', () async {
      late HttpHeaders headers;
      handler = (request) {
        headers = request.headers;
        request.response
          ..statusCode = HttpStatus.partialContent
          ..add(utf8.encode('x' * 3000000))
          ..close();
      };
      expect((await measure()).bps, greaterThan(8e6));
      expect(headers.value('range'), 'bytes=100-');
      expect(headers.value('referer'), contains('bilibili.com'));
    });

    test('refused, broken and silent lines fail', () async {
      handler = (request) => request.response
        ..statusCode = HttpStatus.forbidden
        ..close();
      final refused = await measure();
      expect(refused.isOk, isFalse);
      expect(refused.error, '403');
      handler = (_) {};
      final watch = Stopwatch()..start();
      final silent = await measure();
      expect(silent.isOk, isFalse);
      expect(silent.error, '超时');
      expect(watch.elapsedMilliseconds, lessThan(1500));
      await server.close(force: true);
      expect((await measure()).isOk, isFalse);
    });
  });
}
