import 'package:PiliPlus/common/widgets/marquee.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late ContextSingleTicker ticker;

  Widget page({bool isEnabled = true}) => Directionality(
    textDirection: TextDirection.ltr,
    child: TickerMode(
      enabled: isEnabled,
      child: Center(
        child: SizedBox(
          width: 50,
          child: Builder(
            builder: (context) => MarqueeText(
              'a title that is far too long for this',
              style: const TextStyle(fontSize: 16),
              provider: ticker = ContextSingleTicker(context),
            ),
          ),
        ),
      ),
    ),
  );

  testWidgets('a hidden title takes no frames', (tester) async {
    await tester.pumpWidget(page());
    await tester.pump(const Duration(seconds: 1));
    expect(tester.binding.hasScheduledFrame, isTrue);

    ticker.isHidden = true;
    await tester.pump();
    expect(tester.binding.hasScheduledFrame, isFalse);

    ticker.isHidden = false;
    expect(tester.binding.hasScheduledFrame, isTrue);
  });

  testWidgets('it stays still after another page covered it', (tester) async {
    late StateSetter setState;
    var isEnabled = true;
    ContextSingleTicker? kept;
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: StatefulBuilder(
          builder: (context, set) {
            setState = set;
            return TickerMode(
              enabled: isEnabled,
              child: Center(
                child: SizedBox(
                  width: 50,
                  child: Builder(
                    builder: (context) => MarqueeText(
                      'a title that is far too long for this',
                      style: const TextStyle(fontSize: 16),
                      provider: kept ??= ContextSingleTicker(context),
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
    kept!.isHidden = true;
    setState(() => isEnabled = false);
    await tester.pump();
    setState(() => isEnabled = true);
    await tester.pump();
    await tester.pump();
    expect(tester.binding.hasScheduledFrame, isFalse);
  });
}
