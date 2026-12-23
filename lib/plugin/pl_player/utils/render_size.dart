import 'dart:math' as math;

import 'package:flutter/painting.dart' show BoxFit, Size;

const _maxUpscale = 2.0;
const _maxZoomedSide = 3840;

/// The size to render a [video] at when it is shown in a [box] (both in
/// physical pixels), or `null` to keep the size of the video.
///
/// Rendering a 4K video for a phone screen costs several times the pixels that
/// can be seen, for every frame.
///
/// With [superResolution], small videos are rendered larger, up to twice their
/// size. The shaders compare the size of the video with this one, and skip
/// upscaling when it isn't larger.
///
/// With [maxPixels], for frame interpolation, the size is always given and both
/// sides are even.
({int width, int height})? renderSize({
  required Size video,
  required Size box,
  BoxFit fit = BoxFit.contain,
  double? aspectRatio,
  bool superResolution = false,
  bool zoomedIn = false,
  int? maxPixels,
}) {
  if (video.isEmpty || box.isEmpty) return null;
  final ratio = aspectRatio ?? video.aspectRatio;
  final double width, height;
  switch (fit) {
    case BoxFit.contain:
      width = math.min(box.width, box.height * ratio);
      height = width / ratio;
    case BoxFit.cover:
      width = math.max(box.width, box.height * ratio);
      height = width / ratio;
    case BoxFit.fill:
      width = box.width;
      height = box.height;
    case BoxFit.fitWidth:
      width = box.width;
      height = width / ratio;
    case BoxFit.fitHeight:
      height = box.height;
      width = height * ratio;
    // These depend on the size of the video.
    case BoxFit.none:
    case BoxFit.scaleDown:
      return null;
  }
  var scale = math.max(width / video.width, height / video.height);
  if (superResolution) {
    if (zoomedIn) {
      // Twice what fits the screen, short of upscaling beyond 4K.
      scale = math.max(
        1,
        math.min(scale * 2, _maxZoomedSide / video.longestSide),
      );
    }
    scale = math.min(scale, _maxUpscale);
  }
  if (maxPixels != null) {
    scale = math.min(
      zoomedIn || scale > 0.9 ? 1 : scale,
      math.sqrt(maxPixels / (video.width * video.height)),
    );
    int even(double side) => math.max(2, (side * scale / 2 + 0.01).floor() * 2);
    return (width: even(video.width), height: even(video.height));
  }
  // Not worth resampling for a few percent.
  if (scale > 0.9 && (!superResolution || scale < 1.05)) return null;
  return (
    width: (video.width * scale).ceil(),
    height: (video.height * scale).ceil(),
  );
}

/// The largest area the player may take, in physical pixels.
///
/// [view] is not trusted for the orientation on phones: it is still the old one
/// while entering or leaving fullscreen.
Size playerBox({
  required Size view,
  required bool isFullScreen,
  required bool isPortraitVideo,
  required bool followsRotation,
}) {
  final long = view.longestSide;
  final short = view.shortestSide;
  if (isFullScreen) {
    return followsRotation
        ? Size.square(long)
        : isPortraitVideo
        ? Size(short, long)
        : Size(long, short);
  }
  return followsRotation ? Size.square(long) : Size(short, long);
}
