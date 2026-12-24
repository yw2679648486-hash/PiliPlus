import 'dart:io';
import 'dart:math';

import 'package:PiliPlus/utils/cdn/range_relay.dart';
import 'package:PiliPlus/utils/video_utils.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final data = List.generate(1000003, (_) => Random(1).nextInt(256));
  late HttpServer origin;
  late RangeRelay relay;
  late HttpClient client;
  late List<String> ranges;
  late List<(String?, String?)> askers;
  late bool Function(int request) fails;
  late bool Function(int request) isSilent;

  setUp(() async {
    HttpOverrides.global = null;
    ranges = [];
    askers = [];
    fails = (_) => false;
    client = HttpClient();
    relay = RangeRelay(
      partSize: 100000,
      timeout: const Duration(milliseconds: 300),
    );
    isSilent = (_) => false;
    origin = await HttpServer.bind(InternetAddress.loopbackIPv4, 0)
      ..listen((request) async {
        final range = request.headers.value('range')!;
        ranges.add(range);
        askers.add((
          request.headers.value('user-agent'),
          request.headers.value('referer'),
        ));
        final response = request.response;
        final match = RegExp(r'^bytes=(\d+)-(\d+)$').firstMatch(range);
        // like Akamai
        if (match == null) {
          response.statusCode = HttpStatus.forbidden;
          return response.close();
        }
        final start = int.parse(match[1]!);
        final end = min(int.parse(match[2]!), data.length - 1);
        if (start >= data.length) {
          response
            ..statusCode = HttpStatus.requestedRangeNotSatisfiable
            ..headers.set('content-range', 'bytes */${data.length}');
          return response.close();
        }
        response
          ..statusCode = HttpStatus.partialContent
          ..contentLength = end - start + 1
          ..headers.set('content-range', 'bytes $start-$end/${data.length}');
        if (fails(ranges.length)) {
          // Too short, this breaks the connection.
          response.add(data.sublist(start, start + 1000));
          return response.close().then((_) {}, onError: (_) {});
        }
        response.add(
          data.sublist(start, isSilent(ranges.length) ? start + 1000 : end + 1),
        );
        if (isSilent(ranges.length)) return response.flush();
        return response.close();
      });
  });
  tearDown(() async {
    client.close(force: true);
    await relay.close();
    await origin.close(force: true);
  });

  String original([String query = '']) =>
      'http://127.0.0.1:${origin.port}/v.m4s$query';

  Future<(HttpClientResponse, List<int>)> get(
    String url, [
    String? range,
  ]) async {
    final request = await client.getUrl(Uri.parse(url));
    if (range != null) request.headers.set('range', range);
    final response = await request.close();
    return (response, await response.expand((e) => e).toList());
  }

  test('serves everything from a position on', () async {
    final url = (await relay.relay(original()))!;
    for (final start in [0, 123456, data.length - 1]) {
      final (response, body) = await get(url, 'bytes=$start-');
      expect(response.statusCode, 206);
      expect(
        response.headers.value('content-range'),
        'bytes $start-${data.length - 1}/${data.length}',
      );
      expect(body, data.sublist(start));
    }
    final (_, body) = await get(url);
    expect(body, data);
    expect(ranges, everyElement(matches(r'^bytes=\d+-\d+$')));
  });

  test('tells that there is nothing left', () async {
    final url = (await relay.relay(original()))!;
    final (response, body) = await get(url, 'bytes=${data.length}-');
    expect(response.statusCode, 416);
    expect(response.headers.value('content-range'), 'bytes */${data.length}');
    expect(body, isEmpty);
  });

  test('asks like the player', () async {
    for (final grpc in [false, true]) {
      final url = (await relay.relay(original(), grpc: grpc))!;
      await get(url, 'bytes=0-9');
      expect(askers.last, playerHeaders(grpc));
    }
  });

  test('serves a part', () async {
    final url = (await relay.relay(original()))!;
    final (response, body) = await get(url, 'bytes=500-250499');
    expect(response.contentLength, 250000);
    expect(body, data.sublist(500, 250500));
  });

  test('goes on after a lost connection', () async {
    final url = (await relay.relay(original()))!;
    fails = (request) => request == 1 || request == 4;
    final (_, body) = await get(url, 'bytes=0-');
    expect(body, data);
  });

  test('goes on if nothing arrives any more', () async {
    final url = (await relay.relay(original()))!;
    isSilent = (request) => request == 2;
    final (_, body) = await get(url, 'bytes=0-');
    expect(body, data);
  });

  test('passes on that it was refused', () async {
    final url = (await relay.relay('${original()}x'))!;
    await origin.close(force: true);
    final (response, _) = await get(url, 'bytes=0-');
    expect(response.statusCode, 502);
    final (unknown, _) = await get('${Uri.parse(url).origin}/abc');
    expect(unknown.statusCode, 404);
  });

  test('stops loading when the player leaves', () async {
    final url = (await relay.relay(original()))!;
    final socket = await Socket.connect('127.0.0.1', Uri.parse(url).port);
    socket.write(
      'GET ${Uri.parse(url).path} HTTP/1.1\r\n'
      'host: x\r\nrange: bytes=0-\r\n\r\n',
    );
    await socket.first;
    socket.destroy();
    await Future.delayed(const Duration(milliseconds: 500));
    final count = ranges.length;
    await Future.delayed(const Duration(milliseconds: 500));
    expect(ranges.length, count);
  });

  test('keeps the address when the server has to be started again', () async {
    final url = (await relay.relay(original()))!;
    await relay.close(keepPort: true);
    expect(await relay.ensureRunning(), isTrue);
    final (_, body) = await get(url, 'bytes=999000-');
    expect(body, data.sublist(999000));
    expect(await relay.relay(original()), url);
  });

  test('tells when the original expires', () async {
    final url = (await relay.relay(original('?deadline=1800000000')))!;
    expect(
      VideoUtils.getPlayUrlDeadline([url]),
      DateTime.fromMillisecondsSinceEpoch(1800000000000),
    );
    expect(RangeRelay.isRelayed(url), isTrue);
    expect(RangeRelay.isRelayed('https://a.bilivideo.com/x'), isFalse);
  });
}
