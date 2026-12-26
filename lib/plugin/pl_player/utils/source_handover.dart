/// What [SourceHandover] has to know about a player.
abstract interface class HandoverPlayer {
  Duration get position;

  /// Whether it moves on, i.e. neither is paused nor waits for data.
  bool get isMoving;

  /// Whether it has a picture and enough data to go on at [position].
  bool get isReady;

  /// Whether it gave up.
  bool get hasFailed;

  Future<void> seek(Duration position);
}

enum HandoverResult {
  /// The next player took over.
  done,

  /// The next one didn't get ready.
  failed,

  /// There is no need for it any more.
  cancelled,

  /// It isn't possible now.
  unsupported,
}

/// Finds the moment when a player that was opened in the background can go on
/// where another one is, so that neither the picture nor the sound stops.
class SourceHandover {
  SourceHandover({
    required this.current,
    required this.next,
    required this.isCancelled,
    this.isLive = false,
    this.timeout = const Duration(seconds: 15),
    this.tick = const Duration(milliseconds: 40),
  });

  final HandoverPlayer current;
  final HandoverPlayer next;
  final bool Function() isCancelled;

  /// Both are at the end of the stream then, wherever that is.
  final bool isLive;
  final Duration timeout;
  final Duration tick;

  /// Where the next one is to be opened, seen from the current one.
  static const lead = Duration(seconds: 2);

  /// Not worth waiting or loading for.
  static const _tolerance = Duration(milliseconds: 400);

  static Duration startOf(HandoverPlayer current) =>
      current.isMoving ? current.position + lead : current.position;

  /// [start] is where [next] was opened. It may start as soon as this returns
  /// [HandoverResult.done].
  Future<HandoverResult> run(Duration start) async {
    final watch = Stopwatch()..start();
    var target = start;
    // Nobody has to wait for it as long as the current one goes on.
    while (watch.elapsed < (current.isMoving ? timeout * 2 : timeout)) {
      await Future<void>.delayed(tick);
      if (isCancelled()) return .cancelled;
      if (next.hasFailed) return .failed;
      if (!next.isReady) continue;
      if (isLive) return .done;
      // It hasn't got there yet.
      if ((next.position - target).abs() > const Duration(seconds: 1)) continue;

      final ahead = next.position - current.position;
      if (current.isMoving) {
        if (ahead > tick && ahead <= lead + _tolerance) continue;
        if (ahead <= tick && ahead >= -_tolerance) return .done;
        // Too late, or the user chose another position.
        target = current.position + lead;
      } else {
        if (ahead.abs() <= _tolerance) return .done;
        target = current.position;
      }
      await next.seek(target);
    }
    return .failed;
  }
}
