import 'dart:typed_data';

/// A part of a file that can be played on its own.
typedef Mp4Segment = ({int offset, int size, double duration});

/// What a video with a high dynamic range is encoded with.
enum VideoRange {
  sdr('SDR'),
  pq('PQ'),
  hlg('HLG');

  const VideoRange(this.hls);
  final String hls;
}

typedef _Box = ({String type, int start, int end});

/// The boxes in [start]..[end]. A size that doesn't fit ends it, since only the
/// beginning of a file is read.
Iterable<_Box> _boxes(ByteData data, int start, int end) sync* {
  while (start + 8 <= end) {
    var size = data.getUint32(start);
    var header = 8;
    if (size == 1 && start + 16 <= end) {
      size = data.getUint64(start + 8);
      header = 16;
    } else if (size == 0) {
      size = end - start;
    }
    if (size < header || start + size > end) return;
    yield (
      type: _fourCC(data, start + 4),
      start: start + header,
      end: start + size,
    );
    start += size;
  }
}

String _fourCC(ByteData data, int offset) => String.fromCharCodes([
  for (var i = 0; i < 4; i++) data.getUint8(offset + i),
]);

/// The segments in the `sidx` box of the first bytes of a file.
///
/// Throws a [FormatException] if there is none.
List<Mp4Segment> parseSegments(Uint8List bytes) {
  final data = ByteData.sublistView(bytes);
  for (final box in _boxes(data, 0, data.lengthInBytes)) {
    if (box.type != 'sidx') continue;
    try {
      return _parseSidx(data, box);
    } on RangeError {
      throw const FormatException('incomplete sidx');
    }
  }
  throw const FormatException('no sidx');
}

List<Mp4Segment> _parseSidx(ByteData data, _Box box) {
  var i = box.start;
  final isLong = data.getUint8(i) > 0;
  // version, flags, reference id
  final timescale = data.getUint32(i + 8);
  i += 12;
  // the earliest presentation time
  i += isLong ? 8 : 4;
  final first = isLong ? data.getUint64(i) : data.getUint32(i);
  i += isLong ? 8 : 4;
  final count = data.getUint16(i + 2);
  i += 4;
  if (timescale == 0 || i + count * 12 > box.end) {
    throw const FormatException('invalid sidx');
  }
  // Counted from the end of the box.
  var offset = box.end + first;
  return [
    for (var n = 0; n < count; n++, i += 12)
      () {
        final reference = data.getUint32(i);
        if (reference >> 31 != 0) {
          throw const FormatException('sidx refers to another one');
        }
        final segment = (
          offset: offset,
          size: reference & 0x7fffffff,
          duration: data.getUint32(i + 4) / timescale,
        );
        offset += segment.size;
        return segment;
      }(),
  ];
}

typedef InitSegment = ({Uint8List bytes, VideoRange range});

/// Makes the beginning of a video file, up to its `sidx`, fit for AVPlayer.
///
/// It only takes HEVC if the entry is called `hvc1`. That promises that the
/// parameters are in the header, where the files with `hev1` have them as well.
InitSegment patchInitSegment(Uint8List bytes) {
  final result = Uint8List.fromList(bytes);
  final data = ByteData.sublistView(result);
  var range = VideoRange.sdr;
  void visit(int start, int end) {
    for (final box in _boxes(data, start, end)) {
      switch (box.type) {
        case 'moov' || 'trak' || 'mdia' || 'minf' || 'stbl':
          visit(box.start, box.end);
        case 'stsd':
          // version, flags and count
          visit(box.start + 8, box.end);
        case 'hev1' || 'dvhe':
          // To `hvc1` and `dvh1`.
          const name = {'hev1': 'hvc1', 'dvhe': 'dvh1'};
          result.setAll(box.start - 4, name[box.type]!.codeUnits);
          visit(box.start + 78, box.end);
        case 'hvc1' || 'dvh1' || 'avc1' || 'av01':
          visit(box.start + 78, box.end);
        case 'colr' when box.end - box.start >= 10:
          if (_fourCC(data, box.start) == 'nclx') {
            range = switch (data.getUint16(box.start + 6)) {
              16 => VideoRange.pq,
              18 => VideoRange.hlg,
              _ => VideoRange.sdr,
            };
          }
      }
    }
  }

  visit(0, data.lengthInBytes);
  return (bytes: result, range: range);
}

/// The name of [codecs] that goes with [patchInitSegment].
String patchCodecs(String codecs) => codecs
    .replaceFirst(RegExp('^hev1'), 'hvc1')
    .replaceFirst(RegExp('^dvhe'), 'dvh1');
