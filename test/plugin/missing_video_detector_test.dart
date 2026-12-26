import 'package:PiliPlus/plugin/pl_player/utils/missing_video_detector.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late MissingVideoDetector detector;
  setUp(() => detector = MissingVideoDetector());

  bool second({bool isExpected = true, bool isOff = true}) =>
      detector.onSecond(isExpected: isExpected, isOff: () => isOff);

  test('a video without a picture is restarted, but not forever', () {
    expect(
      [for (var i = 0; i < 10; i++) second()],
      [
        false, true, false, true, false, true, //
        false, false, false, false,
      ],
    );
    expect(detector.restarts, 3);

    detector.reset();
    expect([second(), second()], [false, true]);
  });

  test('a picture that is a bit late is waited for', () {
    expect(second(), isFalse);
    expect(second(isOff: false), isFalse);
    expect(second(), isFalse);
    expect(detector.restarts, 0);
  });

  test('nothing is asked or done if only the sound is wanted', () {
    for (var i = 0; i < 5; i++) {
      expect(
        detector.onSecond(isExpected: false, isOff: () => fail('asked')),
        isFalse,
      );
    }
  });
}
