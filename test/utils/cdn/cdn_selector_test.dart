import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:PiliPlus/models/common/video/cdn_type.dart';
import 'package:PiliPlus/utils/cdn/cdn_selector.dart';
import 'package:PiliPlus/utils/video_utils.dart';
import 'package:flutter_test/flutter_test.dart';

const _urls = [
  'https://upos-hz-mirrorakam.akamaized.net/upgcxcode/1/2/3/v.m4s?os=akam',
  'https://upos-sz-mirrorcosov.bilivideo.com/upgcxcode/1/2/3/v.m4s?os=cosov',
];

const _names = ['cosov', '08h', '08ct', 'akamai'];
const _cosovKey = 'mirror>upos-sz-mirrorcosov.bilivideo.com';

void main() {
  // The line and how fast it is, in Mbps.
  late Map<String, double> speeds;
  late List<String> asked;
  late Map<String, int> delays;
  late DateTime time;
  late CdnSelector selector;
  late String? Function(String) relay;

  setUp(() {
    speeds = {};
    delays = {};
    asked = [];
    time = DateTime(2026);
    relay = (_) => null;
    selector = CdnSelector(
      now: () => time,
      relay: (url, {grpc = false}) async => relay(url),
      probe:
          (
            line, {
            required neededBps,
            required offset,
            required timeout,
            required cancelled,
          }) async {
            asked.add(line.name);
            await Future.delayed(
              Duration(milliseconds: delays[line.name] ?? 1),
            );
            return CdnProbe(
              line: line,
              bps: (speeds[line.name] ?? 0) * 1e6,
              latency: Duration.zero,
            );
          },
    );
  });

  Future<String> choose({
    double need = 8,
    Set<String> avoid = const {},
    bool verify = false,
  }) async {
    final choice = await selector.choose(
      _urls,
      neededBps: need * 1e6,
      avoid: avoid,
      verify: verify,
    );
    return choice.line.name;
  }

  test('keeps the line of Bilibili if it is fast enough', () async {
    speeds = {'cosov': 12, '08h': 100};
    expect(await choose(), 'cosov');
    expect(asked, ['cosov']);
  });

  test('takes another one for a high bitrate', () async {
    speeds = {'cosov': 12, '08h': 100};
    expect(await choose(need: 50), '08h');
    expect(asked, ['cosov', '08h', '08ct']);
  });

  test("doesn't wait for a line that doesn't answer", () async {
    delays = {'cosov': 5000};
    speeds = {'cosov': 100, '08ct': 40};
    final watch = Stopwatch()..start();
    expect(await choose(), '08ct');
    expect(watch.elapsedMilliseconds, lessThan(1000));
  });

  test('opens the video soon even if nothing answers', () async {
    delays = {for (final line in _names) line: 60000};
    final watch = Stopwatch()..start();
    expect(await choose(), 'cosov');
    expect(watch.elapsedMilliseconds, lessThan(2000));
  });

  test('a line that did well a few times is used right away', () async {
    speeds = {'cosov': 30, '08h': 100};
    for (var i = 0; i < 3; i++) {
      await choose();
    }
    asked.clear();
    expect(await choose(), 'cosov');
    expect(asked, isEmpty);
    // not known to be enough for this one
    expect(await choose(need: 50), '08h');
    expect(asked, isNotEmpty);

    asked.clear();
    time = time.add(const Duration(minutes: 11));
    await choose();
    expect(asked, isNotEmpty);
  });

  test('a slow network is not measured for every video', () async {
    speeds = {'cosov': 2, '08h': 1};
    expect(await choose(), 'cosov');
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
    speeds = {'cosov': 12, '08h': 40};
    expect(await choose(need: 50), '08h');
    asked.clear();
    expect(await choose(need: 60), '08h');
    expect(asked, isEmpty);
    // this may be easier
    expect(await choose(), 'cosov');
    expect(asked, isNotEmpty);
  });

  test(
    'a line that stalled is asked last, and avoided for the video',
    () async {
      speeds = {for (final line in _names) line: 100};
      selector.reportSlow((await selector.linesOf(_urls)).first);
      expect(await choose(), '08h');
      expect(asked, ['08h']);
      asked.clear();
      await choose(avoid: {_cosovKey});
      expect(asked, isNot(contains('cosov')));
    },
  );

  test('a line is asked again to be sure', () async {
    speeds = {'cosov': 100};
    for (var i = 0; i < 3; i++) {
      await choose();
    }
    asked.clear();
    speeds = {'08h': 100};
    expect(await choose(verify: true), '08h');
    expect(asked.first, 'cosov');
  });

  test("a line that fails doesn't delay the others", () async {
    speeds = {'08ct': 100};
    final watch = Stopwatch()..start();
    expect(await choose(), '08ct');
    expect(watch.elapsedMilliseconds, lessThan(200));
  });

  group('addresses of other hosts', () {
    const akamai =
        'https://upos-hz-mirrorakam.akamaized.net/upgcxcode/1/2/3/v.m4s?os=akam';
    const other =
        'https://xy1x2x3x4xy.mcdn.bilivideo.cn:4483/upgcxcode/1/2/3/v.m4s'
        '?os=mcdn';
    const mirrored = '.bilivideo.com/upgcxcode/1/2/3/v.m4s';

    test('are tried as they are, and with the mirrors', () async {
      relay = (url) => 'http://127.0.0.1:1234/x';
      final lines = await selector.linesOf([akamai, other]);
      expect(lines.map((e) => e.url), [
        other,
        'https://upos-sz-mirrorcosov$mirrored?os=akam',
        'https://upos-sz-mirror08h$mirrored?os=akam',
        'https://upos-sz-mirror08ct$mirrored?os=akam',
        // without the port
        'https://upos-sz-mirrorcosov$mirrored?os=mcdn',
        'https://upos-sz-mirror08h$mirrored?os=mcdn',
        'https://upos-sz-mirror08ct$mirrored?os=mcdn',
        'http://127.0.0.1:1234/x',
      ]);
      expect({for (final line in lines) line.key}, hasLength(lines.length));
    });

    test('Akamai alone works', () async {
      expect((await selector.linesOf([akamai])).first.name, 'cosov');
      relay = (url) => url == akamai ? 'http://127.0.0.1:1234/x' : null;
      speeds = {'akamai': 100};
      final choice = await selector.choose([akamai], neededBps: 8e6);
      expect(choice.isOk, isTrue);
      expect(choice.line.name, 'akamai');
    });

    test('something is returned for unknown addresses', () async {
      for (final url in [
        'https://example.com/v.mp4',
        'https://1.2.3.4:480/v1/resource/x.m4s',
      ]) {
        final choice = await selector.choose([url], neededBps: 8e6);
        expect(choice.isOk, isFalse);
        expect(choice.line.url, isNotEmpty);
      }
    });
  });

  group('downloads and others', () {
    const nodes = [
      'https://xy1x2xy.mcdn.bilivideo.cn:4483/upgcxcode/1/2/3/v.m4s?os=mcdn',
      'http://b-baaa.edge.example.cn:8080/upgcxcode/1/2/3/v.m4s?os=x',
    ];

    setUp(() {
      VideoUtils.cdnService = CDNService.auto;
      VideoUtils.disableAudioCDN = false;
    });

    Future<List<String>> urlsFor(
      List<Iterable<String>> parts, {
      bool retry = false,
      bool relay = true,
    }) async => [
      for (final line in await selector.linesFor(
        parts,
        neededBps: 8e6,
        retry: retry,
        relay: relay,
      ))
        line.url,
    ];

    test('use addresses near the user as they are', () async {
      speeds = {'xy1x2xy': 50};
      expect(await urlsFor([nodes]), [nodes[0]]);
      speeds = {'b-baaa': 50};
      expect(await urlsFor([nodes], retry: true), [nodes[1]]);
    });

    test('keep the choice of the user until it fails', () async {
      VideoUtils.cdnService = CDNService.aliov;
      speeds = {'08h': 50};
      expect((await urlsFor([_urls])).single, contains('mirroraliov.'));
      expect(asked, isEmpty);
      expect(
        (await urlsFor([_urls], retry: true)).single,
        contains('mirror08h.'),
      );
    });

    test('are not relayed for other devices', () async {
      relay = (_) => 'http://127.0.0.1:1234/x';
      speeds = {'akamai': 50};
      expect(await urlsFor([_urls]), ['http://127.0.0.1:1234/x']);
      expect(
        await urlsFor([_urls], relay: false, retry: true),
        [_urls[1]],
      );
    });

    test('use the same line for all parts', () async {
      speeds = {'08h': 50};
      final parts = [
        _urls,
        [for (final url in _urls) url.replaceFirst('/3/', '/4/')],
        [nodes[1]],
      ];
      final urls = await urlsFor(parts);
      expect(urls.take(2), everyElement(contains('mirror08h.')));
      expect(urls[0], contains('/3/'));
      expect(urls[1], contains('/4/'));
      // This one has no other line.
      expect(urls.skip(2), [nodes[1]]);
      expect(asked, hasLength(lessThan(5)));
      expect(await urlsFor([]), isEmpty);
    });

    test('are named for the user', () async {
      final lines = await selector.linesOf([...nodes, _urls[1]]);
      expect(lines.map((e) => e.label), [
        '腾讯云海外 cosov',
        'B站就近节点',
        'B站就近节点（2）',
        '华为云 08h',
        '华为云 08ct',
      ]);
      expect(
        CdnProbe(line: lines[1], bps: 0, error: '超时').toString(),
        'B站就近节点 失败(超时)',
      );
    });

    test('of the app are told apart from those of the website', () async {
      final app = await selector.linesOf(_urls, grpc: true);
      final web = await selector.linesOf(_urls);
      expect(app.every((e) => e.grpc), isTrue);
      expect(
        {for (final e in app) e.key}.intersection({
          for (final e in web) e.key,
        }),
        isEmpty,
      );
    });
  });

  group('while playing', () {
    Future<String?> other() async {
      final result = await selector.chooseOther(
        _urls,
        current: (await selector.linesOf(_urls)).first,
        neededBps: 8e6,
      );
      return result.line?.name;
    }

    test('switches to a clearly faster line', () async {
      speeds = {'cosov': 3, '08h': 30};
      expect(await other(), '08h');
    });

    test('reconnects if the line is fine', () async {
      speeds = {'cosov': 50, '08h': 60};
      expect(await other(), 'cosov');
    });

    test('stays if none is better, or without network', () async {
      speeds = {'cosov': 3, '08h': 4};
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
      CdnLine(key: '', name: '', url: 'http://127.0.0.1:$port/v.m4s'),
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
