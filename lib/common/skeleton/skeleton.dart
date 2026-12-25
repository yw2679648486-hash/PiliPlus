import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';

class Skeleton extends StatefulWidget {
  final Widget child;

  const Skeleton({super.key, required this.child});

  @override
  State<Skeleton> createState() => _SkeletonState();
}

class _SkeletonState extends State<Skeleton> {
  late List<Color> _colors;
  late bool _isEnabled;
  final _matrix = Matrix4.identity();

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final color = ColorScheme.of(context).surface.withAlpha(10);
    _colors = [Colors.transparent, color, color, Colors.transparent];
    _isEnabled = TickerMode.valuesOf(context).enabled;
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      // Only the clock stops while nobody can see it. The [ShaderMask] has to
      // stay, since a list doesn't allow to replace what is directly in it.
      listenable: _isEnabled
          ? SkeletonClock.instance
          : const AlwaysStoppedAnimation(0),
      builder: (context, child) => ShaderMask(
        blendMode: BlendMode.srcATop,
        shaderCallback: (Rect bounds) {
          final width = bounds.width;
          final height = bounds.height;
          _matrix[12] = width * SkeletonClock.instance.value;
          return ui.Gradient.linear(
            Offset(0, 0.35 * height),
            Offset(width, 0.95 * height),
            _colors,
            const [0.1, 0.3, 0.5, 0.7],
            TileMode.clamp,
            _matrix.storage,
          );
        },
        child: child,
      ),
      child: widget.child,
    );
  }
}

/// Moves the light over all [Skeleton]s. It is too faint to be worth drawing
/// it 120 times a second while the phone is busy with loading.
@visibleForTesting
class SkeletonClock extends ChangeNotifier implements ValueListenable<double> {
  SkeletonClock._();

  static final instance = SkeletonClock._();

  static const _interval = Duration(milliseconds: 40);
  static const _period = 1000;

  final _watch = Stopwatch();
  Timer? _timer;

  bool get isRunning => _timer != null;

  /// From -0.5 to 1.5 times the width.
  @override
  double get value => _watch.elapsedMilliseconds % _period / _period * 2 - 0.5;

  @override
  void addListener(VoidCallback listener) {
    super.addListener(listener);
    if (_timer != null) return;
    _watch.start();
    _timer = Timer.periodic(_interval, (_) {
      if (SchedulerBinding.instance.framesEnabled) notifyListeners();
    });
  }

  @override
  void removeListener(VoidCallback listener) {
    super.removeListener(listener);
    if (hasListeners) return;
    _timer?.cancel();
    _timer = null;
    _watch.stop();
  }
}
