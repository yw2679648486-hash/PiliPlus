import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:PiliPlus/plugin/system_player/hls.dart';
import 'package:PiliPlus/plugin/system_player/hls_server.dart';
import 'package:PiliPlus/plugin/system_player/mp4.dart';
import 'package:flutter_test/flutter_test.dart';

List<int> u16(int value) => [value >> 8 & 0xff, value & 0xff];
List<int> u32(int value) => [...u16(value >> 16), ...u16(value & 0xffff)];

List<int> box(String type, List<int> content) => [
  ...u32(content.length + 8),
  ...type.codeUnits,
  ...content,
];

List<int> sidx(
  List<(int size, int duration)> segments, {
  int first = 0,
  bool isLong = false,
}) => box('sidx', [
  ...u32(isLong ? 1 << 24 : 0),
  ...u32(1),
  ...u32(1000),
  if (isLong) ...[
    ...u32(0),
    ...u32(0),
    ...u32(0),
    ...u32(first),
  ] else ...[
    ...u32(0),
    ...u32(first),
  ],
  ...u16(0),
  ...u16(segments.length),
  for (final (size, duration) in segments) ...[
    ...u32(size),
    ...u32(duration),
    ...u32(0x90000000),
  ],
]);

List<int> header(String entry, {int? transfer}) => [
  ...box('ftyp', 'iso5'.codeUnits),
  ...box(
    'moov',
    box(
      'trak',
      box(
        'mdia',
        box(
          'minf',
          box(
            'stbl',
            box('stsd', [
              ...u32(0),
              ...u32(1),
              ...box(entry, [
                ...List.filled(78, 0),
                ...box('hvcC', [1, 2, 3]),
                if (transfer != null)
                  ...box('colr', [
                    ...'nclx'.codeUnits,
                    ...u16(9),
                    ...u16(transfer),
                    ...u16(9),
                    0,
                  ]),
              ]),
            ]),
          ),
        ),
      ),
    ),
  ),
];

void main() {
  test('finds the segments of a file', () {
    for (final isLong in [false, true]) {
      final start = [
        ...header('avc1'),
        ...sidx([(500, 5000), (300, 2500)], first: 10, isLong: isLong),
      ];
      expect(parseSegments(Uint8List.fromList(start)), [
        (offset: start.length + 10, size: 500, duration: 5.0),
        (offset: start.length + 510, size: 300, duration: 2.5),
      ]);
    }
  });

  test('does not guess if the index is missing or incomplete', () {
    final index = sidx([(500, 5000)]);
    for (final bytes in [
      <int>[],
      header('avc1'),
      index.sublist(0, index.length - 4),
      box('sidx', index.sublist(8, 30)),
    ]) {
      expect(
        () => parseSegments(Uint8List.fromList(bytes)),
        throwsFormatException,
      );
    }
  });

  test('names HEVC the way AVPlayer wants', () {
    final original = Uint8List.fromList(header('hev1', transfer: 16));
    final (:bytes, :range) = patchInitSegment(original);
    expect(bytes, header('hvc1', transfer: 16));
    expect(range, VideoRange.pq);
    expect(original, header('hev1', transfer: 16));

    expect(patchCodecs('hev1.1.6.L153.90'), 'hvc1.1.6.L153.90');
    expect(patchCodecs('avc1.640032'), 'avc1.640032');
  });

  test('leaves other videos as they are', () {
    final original = Uint8List.fromList(header('av01', transfer: 18));
    final (:bytes, :range) = patchInitSegment(original);
    expect(bytes, original);
    expect(range, VideoRange.hlg);
    expect(
      patchInitSegment(Uint8List.fromList(header('avc1'))).range,
      VideoRange.sdr,
    );
  });

  test('reads the ranges told by the server', () {
    const parse = DashTrack.parseRanges;
    expect(parse({'initialization': '0-995', 'index_range': '996-2111'}), (
      initEnd: 995,
      indexEnd: 2111,
    ));
    expect(parse({'Initialization': '0-9', 'indexRange': '10-20'}), (
      initEnd: 9,
      indexEnd: 20,
    ));
    expect(parse(null), isNull);
    expect(parse({'initialization': '0-995'}), isNull);
    expect(parse({'initialization': '', 'index_range': ''}), isNull);
  });

  test('reads frame rates', () {
    expect(parseFrameRate('30000/1001'), closeTo(29.97, 0.001));
    expect(parseFrameRate('60.000'), 60);
    expect(parseFrameRate('16000/0'), isNull);
    expect(parseFrameRate(''), isNull);
    expect(parseFrameRate(null), isNull);
  });

  test('serves playlists that refer to the original files', () async {
    final video = [
      ...header('hev1', transfer: 18),
      ...sidx([(1000, 4000), (4000, 4000)]),
    ];
    final audio = [
      ...header('mp4a'),
      ...sidx([(100, 5000), (100, 3000)]),
    ];
    final requested = <String, int>{};
    DashTrack track(String url, String codecs, List<int> start, int index) =>
        DashTrack(
          url: url,
          codecs: codecs,
          bandwidth: 1,
          initEnd: start.length - index - 1,
          indexEnd: start.length - 1,
          width: 1920,
          height: 1080,
          frameRate: 30,
        );
    final server = await HlsServer.start(
      video: track(
        'https://a/v.m4s?x=1&y=2',
        'hev1.1.6.L120.90',
        video,
        sidx([(0, 0), (0, 0)]).length,
      ),
      audio: track(
        'https://a/a.m4s',
        'mp4a.40.2',
        audio,
        sidx([(0, 0), (0, 0)]).length,
      ),
      read: (url, length) async {
        requested[url] = length;
        return Uint8List.fromList(url.contains('/v.') ? video : audio);
      },
    );
    addTearDown(server.close);
    expect(requested, {
      'https://a/v.m4s?x=1&y=2': video.length,
      'https://a/a.m4s': audio.length,
    });

    final client = HttpClient();
    addTearDown(client.close);
    Future<List<int>> get(Uri uri) async {
      final response = await (await client.getUrl(uri)).close();
      expect(response.statusCode, 200);
      return [for (final part in await response.toList()) ...part];
    }

    final uri = Uri.parse(server.url);
    final master = utf8.decode(await get(uri));
    expect(master, contains('CODECS="hvc1.1.6.L120.90,mp4a.40.2"'));
    expect(master, contains('BANDWIDTH=8267,AVERAGE-BANDWIDTH=5200'));
    expect(master, contains('RESOLUTION=1920x1080,FRAME-RATE=30.000'));
    expect(master, contains('VIDEO-RANGE=HLG,AUDIO="audio"'));
    expect(master.trim().split('\n').last, 'video.m3u8');

    final list = utf8.decode(await get(uri.resolve('video.m3u8')));
    expect(list, contains('#EXT-X-TARGETDURATION:4\n'));
    expect(
      list,
      contains(
        '#EXTINF:4.00000,\n'
        '#EXT-X-BYTERANGE:4000@${video.length + 1000}\n'
        'https://a/v.m4s?x=1&y=2\n'
        '#EXT-X-ENDLIST\n',
      ),
    );
    expect(await get(uri.resolve('video.mp4')), header('hvc1', transfer: 18));
    expect(await get(uri.resolve('audio.mp4')), header('mp4a'));

    final other = await (await client.getUrl(uri.resolve('/video.mp4')))
        .close();
    expect(other.statusCode, 404);
  });
}
