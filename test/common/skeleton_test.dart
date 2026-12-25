import 'package:PiliPlus/common/skeleton/skeleton.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets('one clock for all, that stops with the last one', (
    tester,
  ) async {
    Widget app({required bool enabled, int count = 3}) => MaterialApp(
      home: TickerMode(
        enabled: enabled,
        child: Column(
          children: [
            for (var i = 0; i < count; i++)
              const Skeleton(child: SizedBox.square(dimension: 20)),
          ],
        ),
      ),
    );

    await tester.pumpWidget(app(enabled: true));
    expect(SkeletonClock.instance.isRunning, isTrue);
    expect(find.byType(ShaderMask), findsNWidgets(3));
    await tester.pump(const Duration(milliseconds: 100));
    expect(tester.binding.hasScheduledFrame, isFalse);

    await tester.pumpWidget(app(enabled: false));
    expect(SkeletonClock.instance.isRunning, isFalse);
    await tester.pumpWidget(app(enabled: true, count: 1));
    expect(SkeletonClock.instance.isRunning, isTrue);
    await tester.pumpWidget(app(enabled: true, count: 0));
    expect(SkeletonClock.instance.isRunning, isFalse);
  });
}
