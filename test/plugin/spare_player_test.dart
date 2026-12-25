import 'dart:async';

import 'package:PiliPlus/plugin/pl_player/utils/spare_player.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late int created;
  late List<int> destroyed;
  late Future<bool> Function(int) recycle;
  late bool canDestroy;
  late SpareHolder<String, int> holder;

  setUp(() {
    created = 0;
    destroyed = [];
    recycle = (_) async => true;
    canDestroy = true;
    holder = SpareHolder(
      create: (_) async => ++created,
      recycle: (value) => recycle(value),
      destroy: destroyed.add,
      maxIdle: const Duration(minutes: 3),
      canDestroy: () => canDestroy,
    );
  });

  void run(void Function(FakeAsync) body) => fakeAsync(body);

  int take(FakeAsync async, [String config = 'a']) {
    int? result;
    holder.take(config).then((value) => result = value);
    async.flushMicrotasks();
    return result!;
  }

  test(
    'is used again',
    () => run((async) {
      final value = take(async);
      holder.give('a', value);
      expect(take(async), value);
      // It is in use now.
      expect(take(async), isNot(value));
      async.elapse(const Duration(hours: 1));
      expect(destroyed, isEmpty);
    }),
  );

  test(
    'is created in advance',
    () => run((async) {
      holder
        ..prepare('a')
        ..prepare('a');
      async.flushMicrotasks();
      expect(created, 1);
      expect(take(async), 1);
    }),
  );

  test(
    'isn\'t used with other settings',
    () => run((async) {
      holder.give('a', take(async));
      expect(take(async, 'b'), 2);
      expect(destroyed, [1]);
    }),
  );

  test(
    'isn\'t used if it couldn\'t be reset',
    () => run((async) {
      recycle = (_) async => false;
      holder.give('a', take(async));
      async.flushMicrotasks();
      expect(destroyed, [1]);
      recycle = (_) => Future.error('');
      holder.give('a', take(async));
      expect(take(async), 3);
      expect(destroyed, [1, 2]);
    }),
  );

  test(
    'waits for it being reset',
    () => run((async) {
      final reset = Completer<bool>();
      recycle = (_) => reset.future;
      holder.give('a', take(async));
      int? result;
      holder.take('a').then((value) => result = value);
      async.flushMicrotasks();
      expect(result, isNull);
      reset.complete(true);
      async.flushMicrotasks();
      expect(result, 1);
    }),
  );

  test(
    'only one is kept',
    () => run((async) {
      final a = take(async), b = take(async);
      holder
        ..give('a', a)
        ..give('a', b);
      async.flushMicrotasks();
      expect(destroyed, [b]);
    }),
  );

  test(
    'is destroyed after a while, but not in the background',
    () => run((
      async,
    ) {
      holder.give('a', take(async));
      async.elapse(const Duration(minutes: 2));
      expect(destroyed, isEmpty);
      canDestroy = false;
      async.elapse(const Duration(minutes: 2));
      expect(destroyed, isEmpty);
      canDestroy = true;
      holder.clearIfExpired();
      async.flushMicrotasks();
      expect(destroyed, [1]);
      holder.give('a', take(async));
      async.elapse(const Duration(minutes: 4));
      expect(destroyed, [1, 2]);
    }),
  );
}
