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

  testWidgets('can be covered by another page while in a list', (tester) async {
    Widget page(bool isVisible) => MaterialApp(
      home: TickerMode(
        enabled: isVisible,
        child: CustomScrollView(
          slivers: [
            SliverList.builder(
              itemCount: 3,
              addAutomaticKeepAlives: false,
              addRepaintBoundaries: false,
              addSemanticIndexes: false,
              itemBuilder: (context, index) => const Skeleton(
                child: SizedBox(height: 20, width: 20),
              ),
            ),
          ],
        ),
      ),
    );
    for (final isVisible in [true, false, true, false]) {
      await tester.pumpWidget(page(isVisible));
      expect(tester.takeException(), isNull);
      expect(find.byType(Skeleton), findsNWidgets(3));
      expect(SkeletonClock.instance.isRunning, isVisible);
    }
    await tester.pumpWidget(const SizedBox.shrink());
    expect(SkeletonClock.instance.isRunning, isFalse);
  });
}
