import 'dart:math' as math;

import 'package:flutter/painting.dart' show BoxFit, Size;

/// The size to render a [video] at when it is shown in a [box] (both in
/// physical pixels), or `null` to keep the size of the video.
///
/// Rendering a 4K video for a phone screen costs several times the pixels that
/// can be seen, for every frame.
({int width, int height})? limitRenderSize({
  required Size video,
  required Size box,
  BoxFit fit = BoxFit.contain,
  double? aspectRatio,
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
  final scale = math.max(width / video.width, height / video.height);
  // Not worth resampling for a few percent.
  if (scale > 0.9) return null;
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
