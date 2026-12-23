import 'dart:ui' as ui show Image;

import 'package:canvas_danmaku/canvas_danmaku.dart';
import 'package:canvas_danmaku/utils/utils.dart';
import 'package:flutter/rendering.dart'
    show CustomPainter, Canvas, Paint, FilterQuality, Offset, Rect;

abstract base class BaseDanmakuPainter extends CustomPainter {
  final int length;
  final double fontSize;
  final int fontWeight;
  final double strokeWidth;
  final bool running;
  final int batchThreshold;

  /// in milliseconds
  final double tick;

  static final Paint _paint = Paint()..filterQuality = FilterQuality.low;

  const BaseDanmakuPainter({
    required this.length,
    required this.fontSize,
    required this.fontWeight,
    required this.strokeWidth,
    required this.running,
    required this.tick,
    this.batchThreshold = 10, // 默认值为10，可以自行调整
  });

  static void paintImg(
    Canvas canvas,
    DanmakuItem item,
    double dx,
    double dy,
  ) {
    drawImage(canvas, item.image!, dx, dy, item.width, item.height, _paint);
  }

  /// Draws an [image] that was rasterized for a size of [width] x [height] at
  /// the current pixel ratio.
  ///
  /// Text gets visibly softer when its pixels don't line up with those of the
  /// screen, so the position is rounded to physical pixels and the image keeps
  /// its own size, which is up to one pixel larger than the requested one.
  static void drawImage(
    Canvas canvas,
    ui.Image image,
    double dx,
    double dy,
    double width,
    double height,
    Paint paint,
  ) {
    final ratio = DmUtils.devicePixelRatio;
    // Not the case if the pixel ratio has decreased since.
    if (_isRoundedUp(image.width, width * ratio) &&
        _isRoundedUp(image.height, height * ratio)) {
      dx = DmUtils.snap(dx);
      dy = DmUtils.snap(dy);
      width = image.width / ratio;
      height = image.height / ratio;
      if (ratio == 1) {
        canvas.drawImage(image, Offset(dx, dy), paint);
        return;
      }
    }
    canvas.drawImageRect(
      image,
      Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
      Rect.fromLTWH(dx, dy, width, height),
      paint,
    );
  }

  /// Whether [pixels] is [size] rounded up, give or take rounding errors.
  static bool _isRoundedUp(int pixels, double size) {
    final diff = pixels - size;
    return diff > -0.01 && diff < 1.01;
  }

  @override
  bool shouldRepaint(covariant BaseDanmakuPainter oldDelegate) {
    return (running && length != 0) ||
        oldDelegate.length != length ||
        oldDelegate.fontSize != fontSize ||
        oldDelegate.fontWeight != fontWeight ||
        oldDelegate.strokeWidth != strokeWidth;
  }
}
