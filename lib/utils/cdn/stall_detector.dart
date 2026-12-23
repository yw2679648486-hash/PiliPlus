import 'dart:async';

import 'package:flutter/foundation.dart';

enum LoadProblem {
  /// It wasn't opened at all.
  failed,

  /// Loading goes on, but for long.
  slow,

  /// Nothing was received for long.
  stuck,

  /// Playing stopped several times.
  interrupted,
}

/// Tells when a video keeps stopping because it isn't loaded fast enough.
class StallDetector {
  StallDetector({
    required this.onStalled,
    @visibleForTesting this.now = DateTime.now,
  });

  /// Called again every [_longStall] while loading goes on.
  final void Function({required bool isLoading}) onStalled;
  final DateTime Function() now;

  static const _longStall = Duration(seconds: 4);
  static const _maxStalls = 3;
  static const _window = Duration(seconds: 60);

  /// Loading is expected right after opening and seeking.
  static const _grace = Duration(seconds: 3);

  Timer? _timer;
  DateTime? _jumpedAt;
  final _stalls = <DateTime>[];

  /// The video was opened, or another position chosen.
  void onJump() {
    _jumpedAt = now();
  }

  void onLoading(bool isLoading) {
    if (!isLoading) {
      _timer?.cancel();
      _timer = null;
      return;
    }
    if (_timer != null) return;
    _timer = Timer.periodic(_longStall, (_) => onStalled(isLoading: true));

    final time = now();
    if (_jumpedAt case final jump? when time.difference(jump) < _grace) return;
    _stalls
      ..removeWhere((e) => time.difference(e) > _window)
      ..add(time);
    if (_stalls.length >= _maxStalls) {
      _stalls.clear();
      onStalled(isLoading: false);
    }
  }

  /// To start over with another video or line.
  void reset() {
    _timer?.cancel();
    _timer = null;
    _stalls.clear();
    onJump();
  }
}
