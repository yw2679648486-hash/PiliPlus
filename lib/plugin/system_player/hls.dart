import 'package:PiliPlus/plugin/system_player/mp4.dart';

/// A file with a picture or sound, of which the parts can be loaded on their
/// own.
class HlsTrack {
  const HlsTrack({
    required this.url,
    required this.segments,
    required this.codecs,
    required this.bandwidth,
  });

  final String url;
  final List<Mp4Segment> segments;
  final String codecs;

  /// In bits per second, as told by the server.
  final int bandwidth;

  double get duration => segments.fold(0, (sum, s) => sum + s.duration);

  /// The highest of a segment, and the average. The player complains if a
  /// segment has more than it was told.
  ({int peak, int average}) get bitrate {
    var peak = 0.0;
    var bytes = 0;
    var seconds = 0.0;
    for (final segment in segments) {
      bytes += segment.size;
      seconds += segment.duration;
      // The last one may be very short.
      if (segment.duration > 0.5) {
        final rate = segment.size * 8 / segment.duration;
        if (rate > peak) peak = rate;
      }
    }
    final average = seconds == 0 ? bandwidth : (bytes * 8 / seconds).ceil();
    return (
      peak: peak == 0 ? average : peak.ceil(),
      average: average,
    );
  }

  /// The playlist of this track, whose header is at [initUrl].
  String playlist(String initUrl) {
    final longest = segments.fold(
      0.0,
      (max, s) => s.duration > max ? s.duration : max,
    );
    final buffer = StringBuffer(
      '#EXTM3U\n'
      '#EXT-X-VERSION:7\n'
      '#EXT-X-TARGETDURATION:${longest.ceil().clamp(1, 1 << 30)}\n'
      '#EXT-X-MEDIA-SEQUENCE:0\n'
      '#EXT-X-PLAYLIST-TYPE:VOD\n'
      '#EXT-X-MAP:URI="$initUrl"\n',
    );
    for (final (:offset, :size, :duration) in segments) {
      buffer.write(
        '#EXTINF:${duration.toStringAsFixed(5)},\n'
        '#EXT-X-BYTERANGE:$size@$offset\n'
        '$url\n',
      );
    }
    buffer.write('#EXT-X-ENDLIST\n');
    return buffer.toString();
  }
}

/// The playlist that refers to those of [video] and [audio].
String masterPlaylist({
  required HlsTrack video,
  required String videoUrl,
  HlsTrack? audio,
  String? audioUrl,
  VideoRange range = VideoRange.sdr,
  int? width,
  int? height,
  double? frameRate,
}) {
  final videoRate = video.bitrate;
  final audioRate = audio?.bitrate;
  final codecs = [video.codecs, ?audio?.codecs].join(',');
  final attributes = [
    'BANDWIDTH=${videoRate.peak + (audioRate?.peak ?? 0)}',
    'AVERAGE-BANDWIDTH=${videoRate.average + (audioRate?.average ?? 0)}',
    'CODECS="$codecs"',
    if (width != null && height != null) 'RESOLUTION=${width}x$height',
    if (frameRate != null) 'FRAME-RATE=${frameRate.toStringAsFixed(3)}',
    'VIDEO-RANGE=${range.hls}',
    if (audio != null) 'AUDIO="audio"',
  ];
  return '#EXTM3U\n'
      '#EXT-X-VERSION:7\n'
      '#EXT-X-INDEPENDENT-SEGMENTS\n'
      '${audio == null ? '' : '#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="audio",'
                'NAME="audio",DEFAULT=YES,AUTOSELECT=YES,URI="$audioUrl"\n'}'
      '#EXT-X-STREAM-INF:${attributes.join(',')}\n'
      '$videoUrl\n';
}

/// `30000/1001`, or a number.
double? parseFrameRate(String? value) {
  if (value == null) return null;
  final parts = value.split('/').map(double.tryParse).toList();
  final result = switch (parts) {
    [final rate?] => rate,
    [final a?, final b?] when b != 0 => a / b,
    _ => null,
  };
  return result != null && result > 0 ? result : null;
}
