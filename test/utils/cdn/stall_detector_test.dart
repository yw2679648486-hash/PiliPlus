import 'package:PiliPlus/utils/cdn/stall_detector.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late DateTime time;
  late List<bool> calls;
  late StallDetector detector;

  setUp(() {
    time = DateTime(2026);
    calls = [];
    detector = StallDetector(
      onStalled: ({required isLoading}) => calls.add(isLoading),
      now: () => time,
    )..reset();
  });

  testWidgets('a long stall is reported until it is over', (tester) async {
    detector.onLoading(true);
    await tester.pump(const Duration(seconds: 3));
    expect(calls, isEmpty);
    await tester.pump(const Duration(seconds: 1));
    expect(calls, [true]);
    detector.onLoading(true);
    await tester.pump(const Duration(seconds: 4));
    expect(calls, [true, true]);
    detector.onLoading(false);
    await tester.pump(const Duration(seconds: 20));
    expect(calls, hasLength(2));
  });

  void stall({int after = 10}) {
    time = time.add(Duration(seconds: after));
    detector
      ..onLoading(true)
      ..onLoading(false);
  }

  test('frequent stalls are reported', () {
    stall();
    stall();
    expect(calls, isEmpty);
    stall();
    expect(calls, [false]);
  });

  test('occasional stalls, and those after seeking, are not', () {
    for (var i = 0; i < 5; i++) {
      stall(after: 40);
    }
    for (var i = 0; i < 5; i++) {
      time = time.add(const Duration(seconds: 100));
      detector.onJump();
      stall(after: 1);
    }
    expect(calls, isEmpty);
  });
}
