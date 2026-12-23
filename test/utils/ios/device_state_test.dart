import 'package:PiliPlus/utils/ios/device_state.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('a hot device lowers the danmaku frame rate but never raises it', () {
    int fps(int pref, bool isHot) =>
        IOSDeviceState.danmakuFps(pref: pref, isHot: isHot);
    expect(fps(60, false), 60);
    expect(fps(0, false), 0);
    expect(fps(60, true), 40);
    expect(fps(0, true), 40);
    expect(fps(30, true), 30);
  });

  test('unknown thermal states count as normal', () {
    expect(ThermalState.fromIndex(null), ThermalState.nominal);
    expect(ThermalState.fromIndex(9), ThermalState.nominal);
    expect(ThermalState.fromIndex(2), ThermalState.serious);
  });

  test('reports an app signed for another bundle id', () {
    String describe(String signed) => IOSDeviceState.describeSigning(
      signed: signed,
      bundle: 'com.example.piliplus',
    );
    expect(describe('com.example.piliplus'), startsWith('签名正常'));
    expect(describe('*'), contains('签名 ID：*'));
    expect(describe('com.other.app'), contains('不一致'));
  });

  test('describes the frame processors of the system', () {
    const describe = IOSDeviceState.describeFrameProcessors;
    expect(describe(null), contains('iOS 26'));
    expect(
      describe({'interpolation': true, 'superResolution': false}),
      startsWith('插帧：支持，超分：不支持'),
    );
  });
}
