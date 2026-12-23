import 'package:PiliPlus/utils/ios/device_state.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('saving power lowers the danmaku frame rate but never raises it', () {
    int fps(int pref, bool savePower) =>
        IOSDeviceState.danmakuFps(pref: pref, savePower: savePower);
    expect(fps(60, false), 60);
    expect(fps(0, false), 0);
    expect(fps(60, true), 30);
    expect(fps(0, true), 30);
    expect(fps(30, true), 30);
  });

  test('unknown thermal states count as normal', () {
    expect(ThermalState.fromIndex(null), ThermalState.nominal);
    expect(ThermalState.fromIndex(9), ThermalState.nominal);
    expect(ThermalState.fromIndex(2), ThermalState.serious);
  });
}
