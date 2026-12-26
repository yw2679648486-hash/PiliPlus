import 'dart:ffi';
import 'dart:io' show Platform;

/// Processor time this app has used, in microseconds. Wraps around.
final int Function() _clock = DynamicLibrary.process()
    .lookupFunction<UnsignedLong Function(), int Function()>('clock');

/// What the app uses between two calls, in percent of one core.
class CpuMeter {
  int _start = 0;
  final _watch = Stopwatch();

  void start() {
    if (!Platform.isIOS) return;
    _start = _clock();
    _watch
      ..reset()
      ..start();
  }

  double? read() {
    if (!Platform.isIOS || !_watch.isRunning) return null;
    final used = _clock() - _start;
    final elapsed = _watch.elapsedMicroseconds;
    start();
    return used < 0 || elapsed == 0 ? null : used / elapsed * 100;
  }
}

/// What the app uses now, in percent of one core.
///
/// Decoding by the hardware, drawing and downloads made by the system are not
/// part of it.
Future<double?> measureCpuUsage([
  Duration duration = const Duration(milliseconds: 600),
]) async {
  if (!Platform.isIOS) return null;
  final start = _clock();
  final watch = Stopwatch()..start();
  await Future<void>.delayed(duration);
  return (_clock() - start) / watch.elapsedMicroseconds * 100;
}
