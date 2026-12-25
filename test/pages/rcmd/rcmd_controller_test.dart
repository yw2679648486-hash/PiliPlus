import 'dart:async';
import 'dart:io';

import 'package:PiliPlus/http/loading_state.dart';
import 'package:PiliPlus/models/common/rcmd_source.dart';
import 'package:PiliPlus/models/model_rec_video_item.dart';
import 'package:PiliPlus/pages/rcmd/controller.dart';
import 'package:PiliPlus/pages/rcmd/rcmd_cache.dart';
import 'package:PiliPlus/utils/storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';

Map<String, dynamic> _json(int id) => {
  'id': id,
  'bvid': 'BV$id',
  'cid': id,
  'goto': 'av',
  'uri': '',
  'pic': 'https://i0.hdslb.com/$id.jpg',
  'title': '$id',
  'duration': 100,
  'pubdate': 0,
  'owner': {'mid': 1, 'name': 'a', 'face': ''},
  'stat': {'view': 1, 'like': 1, 'danmaku': 1},
  'is_followed': 0,
};

RcmdVideoItemModel _item(int id) => RcmdVideoItemModel.fromJson(_json(id));

class _Controller extends RcmdController {
  final requests = <Completer<LoadingState>>[];
  final waits = <Duration>[];

  @override
  Future<LoadingState> customGetData() {
    final request = Completer<LoadingState>();
    requests.add(request);
    return request.future;
  }

  @override
  Future<void> wait(Duration duration) async => waits.add(duration);

  Future<void> answer(List<int> ids) async {
    requests.last.complete(
      Success<List<RcmdVideoItemModel>>([for (final id in ids) _item(id)]),
    );
    await pumpEventQueue();
  }

  Future<void> fail() async {
    requests.last.complete(const Error('no network'));
    await pumpEventQueue();
  }

  List<int> get shown => [
    for (final item in loadingState.value.dataOrNull ?? const [])
      (item as RcmdVideoItemModel).cid!,
  ];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;

  setUpAll(() async {
    dir = await Directory.systemTemp.createTemp('piliplus-rcmd-');
    Hive.init(dir.path);
    GStorage.setting = await Hive.openBox('setting');
    GStorage.localCache = await Hive.openBox('localCache');
  });
  setUp(() => GStorage.localCache.clear());
  tearDownAll(() async {
    await Hive.close();
    await dir.delete(recursive: true);
  });

  Future<_Controller> open(List<int> ids) async {
    final controller = _Controller()..onInit();
    await controller.answer(ids);
    expect(controller.shown, ids);
    return controller;
  }

  test('what is there already is not added again', () async {
    final controller = await open([1, 2, 3]);
    controller.onLoadMore();
    await pumpEventQueue();
    await controller.answer([3, 4, 4, 1, 5]);
    expect(controller.shown, [1, 2, 3, 4, 5]);
  });

  test('a page without anything new is skipped', () async {
    final controller = await open([1, 2]);
    controller.onLoadMore();
    await pumpEventQueue();
    await controller.answer([]);
    await controller.answer([1, 2]);
    expect(controller.requests, hasLength(4));
    await controller.answer([3]);
    expect(controller.shown, [1, 2, 3]);
    expect(controller.isLoading, isFalse);
  });

  test('it gives up after some empty pages, the user can go on', () async {
    final controller = await open([1]);
    controller.onLoadMore();
    await pumpEventQueue();
    for (var i = 0; i < 4; i++) {
      await controller.answer([]);
    }
    expect(controller.requests, hasLength(5));
    expect(controller.loadMoreFailed.value, isTrue);
    controller.onLoadMore();
    await pumpEventQueue();
    expect(controller.loadMoreFailed.value, isFalse);
    await controller.answer([2]);
    expect(controller.shown, [1, 2]);
  });

  test('loading more is tried again', () async {
    final controller = await open([1]);
    controller.onLoadMore();
    await pumpEventQueue();
    await controller.fail();
    expect(controller.waits, hasLength(1));
    await controller.answer([2]);
    expect(controller.shown, [1, 2]);

    controller.onLoadMore();
    await pumpEventQueue();
    await controller.fail();
    await controller.fail();
    await controller.fail();
    expect(controller.loadMoreFailed.value, isTrue);
    expect(controller.isLoading, isFalse);
    expect(controller.shown, [1, 2]);
  });

  test('only one request at a time loads more', () async {
    final controller = await open([1]);
    controller
      ..onLoadMore()
      ..onLoadMore();
    await pumpEventQueue();
    expect(controller.requests, hasLength(2));
  });

  test('refreshing puts the new ones first and drops duplicates', () async {
    final controller = await open([1, 2, 3]);
    controller.onRefresh();
    await controller.answer([4, 2, 5]);
    expect(controller.shown, [4, 2, 5, 1, 3]);
    expect(controller.lastRefreshAt, 3);
    controller.onRemove(0);
    expect(controller.shown, [2, 5, 1, 3]);
    expect(controller.lastRefreshAt, 2);
    controller.onRemove(3);
    expect(controller.lastRefreshAt, 2);
  });

  test('refreshing doesn\'t wait for more being loaded', () async {
    final controller = await open([1]);
    controller.onLoadMore();
    await pumpEventQueue();
    final more = controller.requests.last;
    controller.onRefresh();
    expect(controller.requests, hasLength(3));
    more.complete(Success<List<RcmdVideoItemModel>>([_item(9)]));
    await pumpEventQueue();
    expect(controller.shown, [1]);
    expect(controller.isLoading, isTrue);
    await controller.answer([2]);
    expect(controller.shown, [2, 1]);
    expect(controller.isLoading, isFalse);
  });

  test('without the old list a refresh replaces it', () async {
    final controller = await open([1, 2]);
    controller
      ..enableSaveLastData = false
      ..onRefresh();
    await controller.answer([3]);
    expect(controller.shown, [3]);
    expect(controller.lastRefreshAt, isNull);
  });

  test('a failed refresh keeps the list', () async {
    final controller = await open([1, 2]);
    controller.onRefresh();
    await controller.fail();
    expect(controller.shown, [1, 2]);
    expect(controller.isLoading, isFalse);
  });

  test('a failed start can be repeated', () async {
    final controller = _Controller()..onInit();
    await controller.fail();
    expect(controller.loadingState.value, isA<Error>());
    controller.onReload();
    expect(controller.loadingState.value, isA<Loading>());
    await controller.answer([1]);
    expect(controller.shown, [1]);
  });

  test('another source replaces the list, late answers are dropped', () async {
    final controller = await open([1, 2]);
    controller.onRefresh();
    final old = controller.requests.last;
    controller.onReload();
    expect(controller.requests, hasLength(3));
    old.complete(Success<List<RcmdVideoItemModel>>([_item(9)]));
    await pumpEventQueue();
    expect(controller.loadingState.value, isA<Loading>());
    await controller.answer([3]);
    expect(controller.shown, [3]);
  });

  group('the list of the last start', () {
    const source = RcmdSource.web;
    final now = DateTime(2026, 12, 25);

    test('is kept without what is not needed', () {
      final data = RcmdCache.encode(source, 7, [
        {
          ..._json(1),
          'track_id': 'x' * 100,
          'uri':
              'bilibili://video/1?cid=1&player_preload=%7B%7D&player_width=9',
        },
      ], now);
      expect(data, isNot(contains('track_id')));
      final items = RcmdCache.decode(data, source, 7, now)!;
      expect(
        items.single['uri'],
        'bilibili://video/1?cid=1&player_width=9',
      );
      expect(RcmdVideoItemModel.fromJson(items.single).title, '1');
    });

    test('is only for the same source and account, and a few days', () {
      final data = RcmdCache.encode(source, 7, [_json(1)], now);
      expect(RcmdCache.decode(data, RcmdSource.app, 7, now), isNull);
      expect(RcmdCache.decode(data, source, 8, now), isNull);
      expect(
        RcmdCache.decode(data, source, 7, now.add(const Duration(days: 8))),
        isNull,
      );
      expect(RcmdCache.decode('{}', source, 7, now), isNull);
    });
  });
}
