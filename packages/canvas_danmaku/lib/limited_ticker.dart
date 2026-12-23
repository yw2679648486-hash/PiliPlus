import 'dart:async' show Timer;

import 'package:flutter/scheduler.dart' show Ticker;

/// A [Ticker] that can run below the display refresh rate.
///
/// A plain [Ticker] requests a new frame from every frame, which keeps a 120Hz
/// display (and the whole pipeline behind it) at full speed for as long as a
/// danmaku is visible. This one lets some refreshes pass before requesting the
/// next frame.
class LimitedTicker extends Ticker {
  LimitedTicker(super.onTick, {super.debugLabel});

  /// Upper bound of ticks per second, `0` for the display refresh rate.
  static int maxFps = 0;

  double refreshRate = 60;

  Timer? _timer;

  /// How long to wait after a frame before requesting the next one, `null` to
  /// request it immediately.
  ///
  /// The request is made halfway between two refreshes, so that timer jitter
  /// doesn't move the frame to a neighboring one and make the motion uneven.
  static Duration? delayFor({required double refreshRate, required int maxFps}) {
    if (maxFps <= 0 || refreshRate <= 0) return null;
    // tolerate rates like 119.88
    final refreshes = (refreshRate / maxFps - 0.1).ceil();
    if (refreshes <= 1) return null;
    return Duration(
      microseconds: ((refreshes - 0.5) * 1e6 / refreshRate).round(),
    );
  }

  @override
  void scheduleTick({bool rescheduling = false}) {
    _timer?.cancel();
    _timer = null;
    final delay = rescheduling
        ? delayFor(refreshRate: refreshRate, maxFps: maxFps)
        : null;
    if (delay == null) {
      super.scheduleTick(rescheduling: rescheduling);
    } else {
      _timer = Timer(delay, () {
        _timer = null;
        if (shouldScheduleTick) super.scheduleTick();
      });
    }
  }

  @override
  void unscheduleTick() {
    _timer?.cancel();
    _timer = null;
    super.unscheduleTick();
  }
}
