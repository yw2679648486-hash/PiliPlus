import 'package:PiliPlus/plugin/pl_player/utils/source_handover.dart';
import 'package:flutter_test/flutter_test.dart';

class _Player implements HandoverPlayer {
  _Player(this._position, {this.isMoving = false, this.readyAfter = 0});

  Duration _position;
  @override
  bool isMoving;
  @override
  bool hasFailed = false;

  /// How often it is asked before it is ready, again after every seek.
  int readyAfter;
  late int _left = readyAfter;
  final seeks = <Duration>[];

  /// What it plays every time it is asked.
  Duration step = const Duration(milliseconds: 100);

  @override
  Duration get position => isMoving ? _position += step : _position;

  @override
  bool get isReady => --_left < 0;

  @override
  Future<void> seek(Duration position) async {
    seeks.add(position);
    _position = position;
    _left = readyAfter;
  }
}

void main() {
  const s = Duration(seconds: 1);

  Future<HandoverResult> run(
    _Player current,
    _Player next, {
    bool isLive = false,
    bool Function()? isCancelled,
  }) => SourceHandover(
    current: current,
    next: next,
    isLive: isLive,
    isCancelled: isCancelled ?? () => false,
    timeout: const Duration(milliseconds: 400),
    tick: const Duration(milliseconds: 1),
  ).run(next._position);

  test('meets a player that goes on', () async {
    final current = _Player(s * 10, isMoving: true), next = _Player(s * 12);
    expect(await run(current, next), HandoverResult.done);
    expect(next.seeks, isEmpty);
    expect(current._position, greaterThanOrEqualTo(s * 12));
    expect(current._position, lessThan(s * 12.4));
  });

  test('takes over at once from one that waits for data', () async {
    final current = _Player(s * 10), next = _Player(s * 10, readyAfter: 5);
    expect(SourceHandover.startOf(current), s * 10);
    expect(await run(current, next), HandoverResult.done);
    expect(next.seeks, isEmpty);
  });

  test('follows if it stops before they meet', () async {
    final current = _Player(s * 11), next = _Player(s * 12);
    expect(await run(current, next), HandoverResult.done);
    expect(next.seeks, [s * 11]);
  });

  test('aims ahead again if it was too slow', () async {
    final current = _Player(s * 10, isMoving: true);
    final next = _Player(s * 12, readyAfter: 60);
    // The first time that it is ready, the other one is still before it, so
    // let it be past that.
    current._position = s * 13;
    expect(await run(current, next), HandoverResult.done);
    expect(next.seeks, hasLength(greaterThanOrEqualTo(1)));
    expect(next.seeks.first, greaterThan(s * 15));
  });

  test('follows if the user goes elsewhere', () async {
    final current = _Player(s * 100, isMoving: true), next = _Player(s * 12);
    expect(await run(current, next), HandoverResult.done);
    expect(next.seeks.first, greaterThan(s * 102));
  });

  test('needs no position for a live stream', () async {
    final current = _Player(s * 500), next = _Player(Duration.zero);
    expect(await run(current, next, isLive: true), HandoverResult.done);
    expect(next.seeks, isEmpty);
  });

  test('gives up', () async {
    final current = _Player(s * 10),
        next = _Player(s * 10, readyAfter: 1 << 30);
    expect(await run(current, next), HandoverResult.failed);
    expect(
      await run(current, _Player(s * 10)..hasFailed = true),
      HandoverResult.failed,
    );
    expect(
      await run(current, _Player(s * 10), isCancelled: () => true),
      HandoverResult.cancelled,
    );
  });
}
