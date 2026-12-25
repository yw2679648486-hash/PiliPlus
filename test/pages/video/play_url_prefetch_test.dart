import 'package:PiliPlus/http/loading_state.dart';
import 'package:PiliPlus/pages/video/play_url_prefetch.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late List<(String, int)> requests;
  late DateTime now;
  late Object account;
  late PlayUrlPrefetch prefetch;

  setUp(() {
    requests = [];
    now = DateTime(2026);
    account = 'a';
    prefetch = PlayUrlPrefetch(
      fetch: (bvid, cid) async {
        requests.add((bvid, cid));
        return const Error('');
      },
      now: () => now,
      account: () => account,
    );
  });

  test('is asked for once and used once', () {
    prefetch
      ..start('a', 1)
      ..start('a', 1);
    expect(requests, [('a', 1)]);
    expect(prefetch.take('a', 1), isNotNull);
    expect(prefetch.take('a', 1), isNull);
  });

  test('is only for that video', () {
    prefetch.start('a', 1);
    expect(prefetch.take('a', 2), isNull);
    prefetch
      ..start('a', 1)
      ..start('b', 2);
    expect(prefetch.take('b', 2), isNotNull);
  });

  test('is not used later or for another account', () {
    prefetch.start('a', 1);
    now = now.add(const Duration(seconds: 21));
    expect(prefetch.take('a', 1), isNull);
    prefetch.start('a', 1);
    account = 'b';
    expect(prefetch.take('a', 1), isNull);
  });
}
