import 'package:PiliPlus/plugin/pl_player/utils/render_size.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  // iPhone 14 Pro Max
  const view = Size(1290, 2796);
  const uhd = Size(3840, 2160);
  const fhd = Size(1920, 1080);

  Size box({bool fullScreen = false, bool portraitVideo = false}) => playerBox(
    view: view,
    isFullScreen: fullScreen,
    isPortraitVideo: portraitVideo,
    followsRotation: false,
  );

  test('a video in the portrait page is limited to the screen width', () {
    expect(limitRenderSize(video: uhd, box: box()), (width: 1290, height: 726));
    expect(limitRenderSize(video: fhd, box: box()), (width: 1290, height: 726));
  });

  test('fullscreen limits 4K but not 1080P', () {
    final fs = box(fullScreen: true);
    final size = limitRenderSize(video: uhd, box: fs)!;
    expect(size.height, 1290);
    expect(size.width, 2294);
    expect(limitRenderSize(video: fhd, box: fs), isNull);
  });

  test('fullscreen ignores the orientation the view still has', () {
    expect(
      playerBox(
        view: view.flipped,
        isFullScreen: true,
        isPortraitVideo: false,
        followsRotation: false,
      ),
      box(fullScreen: true),
    );
  });

  test('portrait video keeps the full height', () {
    const video = Size(2160, 3840);
    final size = limitRenderSize(
      video: video,
      box: box(fullScreen: true, portraitVideo: true),
    )!;
    expect(size, (width: 1290, height: 2294));
  });

  test('cover needs more pixels than contain', () {
    final fs = box(fullScreen: true);
    final size = limitRenderSize(video: uhd, box: fs, fit: BoxFit.cover)!;
    expect(size, (width: 2796, height: 1573));
  });

  test('fits that depend on the video size are left alone', () {
    for (final fit in [BoxFit.none, BoxFit.scaleDown]) {
      expect(limitRenderSize(video: uhd, box: box(), fit: fit), isNull);
    }
  });

  test('never upscales and ignores empty sizes', () {
    expect(limitRenderSize(video: const Size(640, 360), box: box()), isNull);
    expect(limitRenderSize(video: Size.zero, box: box()), isNull);
    expect(limitRenderSize(video: uhd, box: Size.zero), isNull);
  });
}
