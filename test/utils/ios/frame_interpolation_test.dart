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
