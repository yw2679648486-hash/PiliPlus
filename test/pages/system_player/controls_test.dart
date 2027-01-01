import 'package:PiliPlus/pages/system_player/widgets/controls.dart';
import 'package:PiliPlus/plugin/system_player/system_player.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  for (final (name, size) in const [
    ('landscape', Size(932, 430)),
    ('portrait', Size(430, 932)),
  ]) {
    group(name, () {
      late List<String> events;

      Future<void> pump(WidgetTester tester) async {
        events = [];
        tester.view
          ..physicalSize = size
          ..devicePixelRatio = 1
          ..padding = const FakeViewPadding(left: 20, top: 30, bottom: 21);
        addTearDown(tester.view.reset);
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Stack(
                fit: .expand,
                children: [
                  GestureDetector(
                    behavior: .opaque,
                    onTap: () => events.add('picture'),
                  ),
                  SystemPlayerControls(
                    title: 'A video with quite a long title ' * 3,
                    state: ValueNotifier(
                      const SystemPlayerState(
                        isReady: true,
                        isPlaying: true,
                        duration: Duration(minutes: 10),
                      ),
                    ),
                    position: ValueNotifier(const Duration(minutes: 1)),
                    rate: 1,
                    isInfoShown: false,
                    onBack: () => events.add('back'),
                    onPlayOrPause: () => events.add('pause'),
                    onSeek: (e) => events.add('seek ${e.inMinutes}'),
                    onDragging: (e) => events.add('dragging $e'),
                    onRate: (_) {},
                    onPip: () {},
                    onInfo: () {},
                    onRotate: () => events.add('rotate'),
                  ),
                ],
              ),
            ),
          ),
        );
        expect(tester.takeException(), isNull);
      }

      testWidgets('the buttons can be tapped', (tester) async {
        await pump(tester);
        await tester.tap(find.byTooltip('返回'));
        await tester.tap(find.byTooltip('暂停'));
        await tester.tap(
          find.byTooltip(name == 'landscape' ? '竖屏' : '横屏'),
        );
        expect(events, ['back', 'pause', 'rotate']);
      });

      testWidgets('the progress bar is at the bottom', (tester) async {
        await pump(tester);
        final bar = tester.getRect(find.byType(Slider));
        expect(bar.top, greaterThan(size.height - 80));
        expect(bar.height, lessThan(60));

        await tester.tapAt(bar.center);
        await tester.pump();
        expect(events.first, 'dragging true');
        expect(events[1], startsWith('seek '));
        expect(events.last, 'dragging false');
      });

      testWidgets('the picture between the bars can be tapped', (tester) async {
        await pump(tester);
        await tester.tapAt(size.center(Offset.zero));
        expect(events, ['picture']);
      });
    });
  }
}
