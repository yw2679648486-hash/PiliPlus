import 'package:PiliPlus/utils/ios/frame_interpolation.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('only videos with a low frame rate are interpolated', () {
    const isUseful = FrameInterpolation.isUseful;
    expect(isUseful(fps: 23.976), isTrue);
    expect(isUseful(fps: 30), isTrue);
    expect(isUseful(fps: 30, speed: 1.5), isTrue);
    expect(isUseful(fps: 30, speed: 2), isFalse);
    expect(isUseful(fps: 59.94), isFalse);
    expect(isUseful(fps: null), isTrue);
    expect(isUseful(fps: 0), isTrue);
  });

  test('goes on with 720p if 1080p is too much', () {
    bool fail(int width, int height) =>
        FrameInterpolation.onFailed(width: width, height: height);
    addTearDown(() => FrameInterpolation.supports1080p = false);

    expect(FrameInterpolation.maxPixels, 1280 * 720);
    expect(fail(1280, 720), isFalse);
    FrameInterpolation.supports1080p = true;
    expect(FrameInterpolation.maxPixels, 1920 * 1080);
    // Less won't help here.
    expect(fail(1280, 720), isFalse);
    expect(FrameInterpolation.maxPixels, 1920 * 1080);
    expect(fail(1920, 1080), isTrue);
    expect(FrameInterpolation.maxPixels, 1280 * 720);
    expect(fail(1920, 1080), isFalse);
  });

  test('describes how evenly frames are shown', () {
    const describe = FrameInterpolation.describeEvenness;
    expect(describe(null), isNull);
    expect(describe(const {'state': 'off'}), isNull);
    expect(
      describe(const {'unpaced': 0.456, 'paced': 0.0, 'irregular': 0.021}),
      '0% 的帧长短不一（校准前 46%），2% 没按时到',
    );
  });

  test('describes the state', () {
    String describe(String state, [String? reason]) =>
        FrameInterpolation.describe({
          'state': state,
          'reason': ?reason,
          'width': 1280,
          'height': 720,
          'interpolated': 300,
          'missed': 2,
          'latency': 0.0124,
        });
    expect(FrameInterpolation.describe(null), '未运行');
    expect(describe('off'), '未运行');
    expect(
      describe('active'),
      '运行中（1280x720），已生成300帧，来不及显示2帧，每帧耗时12毫秒',
    );
    expect(describe('failed', 'slow'), contains('来不及计算，已停止'));
    expect(describe('failed', 'size'), contains('1280x720'));
    expect(describe('failed', 'pool -1'), contains('pool -1'));
    expect(describe('idle'), contains('等待'));
  });
}
