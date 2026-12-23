import 'package:canvas_danmaku/canvas_danmaku.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  tearDown(() => LimitedTicker.maxFps = 0);

  double fps(double refreshRate, int maxFps) {
    final delay = LimitedTicker.delayFor(
      refreshRate: refreshRate,
      maxFps: maxFps,
    );
    if (delay == null) return refreshRate;
    // the frame is drawn at the first refresh after the delay
    final refreshes = (delay.inMicroseconds * refreshRate / 1e6).ceil();
    return refreshRate / refreshes;
  }

  test('limits the frame rate to a fraction of the refresh rate', () {
    expect(fps(120, 60), 60);
    expect(fps(120, 30), 30);
    expect(fps(60, 30), 30);
    expect(fps(119.88, 60), closeTo(60, 0.1));
    expect(fps(90, 60), 45);
  });

  test('does nothing without a limit or below it', () {
    expect(fps(120, 0), 120);
    expect(fps(60, 60), 60);
    expect(fps(59.94, 60), 59.94);
  });

  testWidgets('ticks less often and stops when disposed', (tester) async {
    LimitedTicker.maxFps = 60;
    var ticks = 0;
    final ticker = LimitedTicker((_) => ticks++)
      ..refreshRate = 120
      ..start();
    const refresh = Duration(microseconds: 8333);
    for (var i = 0; i < 120; i++) {
      await tester.pump(refresh);
    }
    expect(ticks, inInclusiveRange(58, 62));

    ticker.stop();
    final stopped = ticks;
    for (var i = 0; i < 10; i++) {
      await tester.pump(refresh);
    }
    expect(ticks, stopped);
    ticker.dispose();
  });

  testWidgets('dispose while waiting leaves no timer behind', (tester) async {
    LimitedTicker.maxFps = 30;
    final ticker = LimitedTicker((_) {})
      ..refreshRate = 120
      ..start();
    await tester.pump(const Duration(microseconds: 8333));
    ticker.dispose();
  });
}
