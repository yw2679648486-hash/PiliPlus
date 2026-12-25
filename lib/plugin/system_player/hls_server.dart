import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:PiliPlus/plugin/system_player/hls.dart';
import 'package:PiliPlus/plugin/system_player/mp4.dart';

/// Where to find a track, and where its header and index are in the file.
class DashTrack {
  const DashTrack({
    required this.url,
    required this.codecs,
    required this.bandwidth,
    required this.initEnd,
    required this.indexEnd,
    this.width,
    this.height,
    this.frameRate,
  });

  final String url;
  final String codecs;
  final int bandwidth;

  /// The last byte of the header, and that of the index following it.
  final int initEnd;
  final int indexEnd;

  final int? width;
  final int? height;
  final double? frameRate;

  /// The last bytes of the ranges in what the server calls `segment_base`,
  /// `null` if they aren't usable.
  static ({int initEnd, int indexEnd})? parseRanges(Map? segmentBase) {
    if (segmentBase == null) return null;
    int? end(Object? range) =>
        range is String ? int.tryParse(range.split('-').last) : null;
    final initEnd = end(
      segmentBase['initialization'] ?? segmentBase['Initialization'],
    );
    final indexEnd = end(
      segmentBase['index_range'] ?? segmentBase['indexRange'],
    );
    if (initEnd == null || indexEnd == null || indexEnd <= initEnd) return null;
    return (initEnd: initEnd, indexEnd: indexEnd);
  }
}

/// Reads the first [length] bytes of a file.
typedef ReadStart = Future<Uint8List> Function(String url, int length);

/// Turns the two files of a video into what AVPlayer can play (HLS).
///
/// Only the playlists and the headers come from here, the player loads the
/// rest from the original address.
class HlsServer {
  HlsServer._(this._server, this._files);

  final HttpServer _server;
  final Map<String, ({ContentType type, List<int> bytes})> _files;

  String get url => 'http://127.0.0.1:${_server.port}${_files.keys.first}';

  static final _playlistType = ContentType(
    'application',
    'vnd.apple.mpegurl',
    charset: 'utf-8',
  );

  static Future<HlsServer> start({
    required DashTrack video,
    required DashTrack? audio,
    required ReadStart read,
  }) async {
    final (videoStart, audioStart) = await (
      read(video.url, video.indexEnd + 1),
      audio == null
          ? Future<Uint8List?>.value()
          : read(audio.url, audio.indexEnd + 1),
    ).wait;

    final (:bytes, :range) = patchInitSegment(
      Uint8List.sublistView(videoStart, 0, video.initEnd + 1),
    );
    final videoTrack = _track(video, videoStart);
    final audioTrack = audio == null ? null : _track(audio, audioStart!);

    // Other apps can reach this as well, but not guess the address.
    final random = Random.secure();
    final dir =
        '/${List.generate(4, (_) {
          return random.nextInt(1 << 32).toRadixString(16);
        }).join()}';
    List<int> text(String value) => utf8.encode(value);
    final videoType = ContentType('video', 'mp4');
    final files = {
      '$dir/index.m3u8': (
        type: _playlistType,
        bytes: text(
          masterPlaylist(
            video: videoTrack,
            videoUrl: 'video.m3u8',
            audio: audioTrack,
            audioUrl: 'audio.m3u8',
            range: range,
            width: video.width,
            height: video.height,
            frameRate: video.frameRate,
          ),
        ),
      ),
      '$dir/video.m3u8': (
        type: _playlistType,
        bytes: text(videoTrack.playlist('video.mp4')),
      ),
      '$dir/video.mp4': (type: videoType, bytes: bytes as List<int>),
      if (audio != null) ...{
        '$dir/audio.m3u8': (
          type: _playlistType,
          bytes: text(audioTrack!.playlist('audio.mp4')),
        ),
        '$dir/audio.mp4': (
          type: ContentType('audio', 'mp4'),
          bytes: Uint8List.sublistView(audioStart!, 0, audio.initEnd + 1),
        ),
      },
    };

    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    return HlsServer._(server, files).._listen();
  }

  static HlsTrack _track(DashTrack track, Uint8List start) => HlsTrack(
    url: track.url,
    segments: parseSegments(start),
    codecs: patchCodecs(track.codecs),
    bandwidth: track.bandwidth,
  );

  void _listen() {
    _server.listen((request) {
      final response = request.response;
      final file = _files[request.uri.path];
      if (file == null) {
        response.statusCode = HttpStatus.notFound;
      } else {
        response.headers
          ..contentType = file.type
          ..contentLength = file.bytes.length;
        if (request.method != 'HEAD') response.add(file.bytes);
      }
      // The player may be gone already.
      response.close().ignore();
    });
  }

  Future<void> close() => _server.close(force: true);
}
