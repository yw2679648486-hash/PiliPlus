import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:canvas_danmaku/base_danmaku_painter.dart';
import 'package:canvas_danmaku/canvas_danmaku.dart';
import 'package:canvas_danmaku/scroll_danmaku_painter.dart';
import 'package:canvas_danmaku/utils/utils.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';

const _ratio = 3.0;

Future<Uint8List> _pixels(ui.Image image) async =>
    (await image.toByteData())!.buffer.asUint8List();

/// Renders at [_ratio] like the screen does.
ui.Image _render(void Function(Canvas canvas) paint, int width, int height) {
  final recorder = ui.PictureRecorder();
  paint(Canvas(recorder)..scale(_ratio));
  return recorder.endRecording().toImageSync(width, height);
}

DanmakuItem _item({bool selfSend = false}) => DanmakuItem(
  content: DanmakuContentItem('弹幕 danmaku', selfSend: selfSend),
  width: 0,
  height: 0,
)..drawParagraphIfNeeded(16.3, 5, 1.5);

void main() {
  setUp(() => DmUtils.devicePixelRatio = _ratio);
  tearDown(() => DmUtils.devicePixelRatio = 1);

  for (final selfSend in [false, true]) {
    testWidgets('keeps every pixel of the text, selfSend: $selfSend', (
      tester,
    ) async {
      await tester.runAsync(() async {
        final item = _item(selfSend: selfSend);
        final image = item.image!;
        final expected = await _pixels(image);
        for (final (dx, dy) in [(0.0, 0.0), (10.1, 7.45), (3.5, 2.17)]) {
          final x = (dx * _ratio).round(), y = (dy * _ratio).round();
          final screen = _render(
            (canvas) => BaseDanmakuPainter.paintImg(canvas, item, dx, dy),
            image.width + 60,
            image.height + 60,
          );
          final actual = await _pixels(screen);
          var different = 0;
          for (var row = 0; row < image.height; row++) {
            final from = row * image.width * 4;
            final to = ((row + y) * screen.width + x) * 4;
            for (var i = 0; i < image.width * 4; i++) {
              if ((actual[to + i] - expected[from + i]).abs() > 1) different++;
            }
          }
          expect(different, 0, reason: 'at $dx, $dy');
        }
      });
    });
  }

  test('scrolling is not affected by the rounding', () {
    final item = _item();
    void paint(double tick) => ScrollDanmakuPainter(
      length: 1,
      trackHeight: 20,
      danmakuItems: [
        [item],
      ],
      durationInMilliseconds: 7000,
      fontSize: 16.3,
      fontWeight: 5,
      strokeWidth: 1.5,
      running: true,
      tick: tick,
    ).paint(Canvas(ui.PictureRecorder()), const Size(400, 200));

    const frames = 120;
    for (var i = 0; i <= frames; i++) {
      paint(i * 1000 / 60);
    }
    final distance = (400 + item.width) * frames * 1000 / 60 / 7000;
    expect(item.xPosition, closeTo(400 - distance, 1e-6));
  });
}
