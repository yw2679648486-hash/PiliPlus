// Test entry: the recommendations, and opening one video after another. Only on
// the test branch.
import 'dart:async';
import 'dart:io';

import 'package:PiliPlus/e2e_log.dart';
import 'package:PiliPlus/http/live.dart';
import 'package:PiliPlus/http/loading_state.dart';
import 'package:PiliPlus/http/video.dart';
import 'package:PiliPlus/main.dart' as app;
import 'package:PiliPlus/models/common/rcmd_source.dart';
import 'package:PiliPlus/models/common/super_resolution_type.dart';
import 'package:PiliPlus/models/model_video.dart';
import 'package:PiliPlus/pages/rcmd/controller.dart';
import 'package:PiliPlus/pages/rcmd/rcmd_cache.dart';
import 'package:PiliPlus/pages/video/controller.dart';
import 'package:PiliPlus/plugin/pl_player/controller.dart';
import 'package:PiliPlus/plugin/pl_player/utils/spare_player.dart';
import 'package:PiliPlus/utils/image_utils.dart';
import 'package:PiliPlus/utils/page_utils.dart';
import 'package:PiliPlus/utils/storage.dart';
import 'package:PiliPlus/utils/storage_key.dart';
import 'package:PiliPlus/utils/storage_pref.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show Curves, PaintingBinding;
import 'package:get/get.dart';

final _watch = Stopwatch()..start();
void e2e(Object? text) => e2eLog(
  'E2E ${(_watch.elapsedMilliseconds / 1000).toStringAsFixed(1)} $text',
);

void main() {
  final old = FlutterError.onError;
  FlutterError.onError = (details) {
    e2e('FLUTTER ERROR ${details.exceptionAsString()}'.replaceAll('\n', ' '));
    old?.call(details);
  };
  PlatformDispatcher.instance.onError = (e, s) {
    e2e('ERROR $e ${s.toString().split('\n').take(6)}'.replaceAll('\n', ' '));
    return true;
  };
  app.main();
  unawaited(
    _run().catchError((Object e, StackTrace s) {
      e2e('CRASH $e $s'.replaceAll('\n', ' '));
      e2e('=== DONE');
    }),
  );
}

Future<void> _wait(num ms) => Future.delayed(Duration(milliseconds: ms.toInt()));

String get _memory => '${ProcessInfo.currentRss >> 20}MB';

PlayerConfig get _config => (
  hwdec: Pref.enableHA ? Pref.hardwareDecoding : null,
  videoSync: Pref.videoSync,
  autosync: Pref.autosync,
  audioOutput: null,
);

Future<void> _feed() async {
  for (var t = 0; t < 400; t++) {
    if (Get.isRegistered<RcmdController>()) {
      final state = Get.find<RcmdController>().loadingState.value;
      if (state is! Loading) break;
    }
    await _wait(50);
  }
  final c = Get.find<RcmdController>();
  List items() => c.loadingState.value.dataOrNull ?? const [];
  e2e('=== FEED source=${c.rcmdSource.name} ${items().length} items');
  final box = GStorage.localCache.get(LocalCacheKey.rcmdList);
  e2e(
    'cache ${box is String ? box.length : box} chars, '
    '${RcmdCache.read(c.rcmdSource)?.length} items, '
    'first the same ${(RcmdCache.read(c.rcmdSource)?.firstOrNull as BaseVideoItemModel?)?.bvid == (items().firstOrNull as BaseVideoItemModel?)?.bvid}',
  );
  e2e('cover ${ImageUtils.shownUrl(items().firstOrNull?.cover)}');
  for (var i = 0; i < 6; i++) {
    final p = c.scrollController.position;
    final before = items().length;
    final after = p.extentAfter;
    unawaited(
      c.scrollController.animateTo(
        p.pixels + p.viewportDimension * 1.5,
        duration: const Duration(milliseconds: 400),
        curve: Curves.linear,
      ),
    );
    await _wait(1800);
    final ids = [for (final e in items()) (e as BaseVideoItemModel).bvid];
    e2e(
      'scrolled: $before -> ${ids.length} items, '
      'different ${ids.toSet().length}, '
      'left ${(after / p.viewportDimension).toStringAsFixed(1)} -> '
      '${(p.extentAfter / p.viewportDimension).toStringAsFixed(1)} screens '
      'failed=${c.loadMoreFailed.value}',
    );
  }
  final cache = PaintingBinding.instance.imageCache;
  e2e(
    'images ${cache.currentSize} ${cache.currentSizeBytes >> 20}MB '
    'memory $_memory',
  );
  final n = items().length;
  c.scrollController.jumpTo(0);
  await c.onRefresh();
  final ids = [for (final e in items()) (e as BaseVideoItemModel).bvid];
  e2e(
    'refreshed: $n -> ${ids.length}, different ${ids.toSet().length}, '
    'seen until ${c.lastRefreshAt}',
  );
  for (final source in [RcmdSource.web, RcmdSource.desktop, RcmdSource.app]) {
    c
      ..rcmdSource = source
      ..lastRefreshAt = null;
    await c.onReload();
    e2e(
      'source ${source.name}: ${items().length} items, '
      'cache ${RcmdCache.read(source)?.length}',
    );
  }
}

Future<void> _create() async {
  e2e('=== CREATE memory $_memory');
  for (var i = 0; i < 3; i++) {
    final watch = Stopwatch()..start();
    final a = await SparePlayer.instance.take(_config);
    final taken = watch.elapsedMilliseconds;
    watch.reset();
    SparePlayer.instance.give(_config, a);
    final b = await SparePlayer.instance.take(_config);
    e2e(
      'created in $taken ms, given back in ${watch.elapsedMilliseconds} ms, '
      'same ${a.player == b.player} memory $_memory',
    );
    b.player.dispose();
    await _wait(500);
  }
}

String get _state {
  final pl = PlPlayerController.instance;
  final p = pl?.videoPlayerController;
  return 'handle=${p?.handle.toRadixString(16)} '
      'pos=${p?.state.position.inMilliseconds} playing=${p?.state.playing} '
      'size=${p?.state.width}x${p?.state.height} '
      'rect=${pl?.videoController?.rect.value?.size} '
      'vid=${p?.getProperty('vid')} aid=${p?.getProperty('aid')} '
      'sid=${p?.getProperty('sid')} speed=${p?.getProperty('speed')} '
      'volume=${p?.getProperty('volume')} '
      'shaders=${p?.getProperty('glsl-shaders').split(':').length} '
      'drops=${p?.getProperty('frame-drop-count')} '
      'memory=$_memory';
}

int? _lastHandle;

Future<void> _video(
  String title,
  dynamic item, {
  int stay = 2500,
  SuperResolutionType? shader,
  bool pause = false,
  int? progress,
}) async {
  e2e('--- VIDEO $title ${item.bvid}');
  final watch = Stopwatch()..start();
  unawaited(
    PageUtils.toVideoPage(
      bvid: item.bvid,
      cid: item.cid,
      progress: progress ?? 1000,
    ),
  );
  int? address, player, size, playing;
  final rects = <String>[];
  while (watch.elapsedMilliseconds < 15000) {
    await _wait(10);
    final ms = watch.elapsedMilliseconds;
    final pl = PlPlayerController.instance;
    final c = VideoDetailController.e2e;
    if (c == null || c.cid.value != item.cid) continue;
    if (c.videoUrl != null) address ??= ms;
    if (pl?.videoPlayerController != null) player ??= ms;
    final rect = pl?.videoController?.rect.value;
    if (rects.lastOrNull != '${rect?.size}') rects.add('${rect?.size}');
    if (rect?.isEmpty == false) size ??= ms;
    final p = pl?.videoPlayerController;
    if (p != null &&
        size != null &&
        p.state.playing &&
        p.state.position.inMilliseconds > (progress ?? 1000) + 50) {
      playing = ms;
      break;
    }
  }
  final handle = PlPlayerController.instance?.videoPlayerController?.handle;
  e2e(
    'OPENED address=$address player=$player picture=$size playing=$playing ms '
    'reused=${handle != null && handle == _lastHandle} rects=$rects',
  );
  _lastHandle = handle;
  await _wait(stay);
  e2e(_state);
  if (shader != null) {
    await PlPlayerController.instance?.setShader(shader);
    await PlPlayerController.instance?.setPlaybackSpeed(1.5);
    await _wait(1000);
    e2e('with shader $_state');
  }
  if (pause) {
    await PlPlayerController.instance?.pause();
    await _wait(500);
  }
  Get.back();
  await _wait(1200);
}

Future<void> _run() async {
  await _feed();
  await _create();
  await GStorage.setting.put(SettingBoxKey.autoPlayEnable, true);
  final result = await VideoHttp.hotVideoList(pn: 1, ps: 20);
  if (result is! Success<List>) return e2e('no list: $result');
  final list = (result as Success).response as List;

  e2e('=== VIDEOS');
  await _video('first', list[0]);
  await _video('other', list[1]);
  await _video('the same again', list[1]);
  await _video('with shader', list[2], shader: SuperResolutionType.quality);
  await _video('after shader', list[3], pause: true);
  await _video('after pause', list[4], progress: 30000);

  e2e('=== LEFT AT ONCE');
  for (final ms in [50, 200, 500, 900]) {
    unawaited(PageUtils.toVideoPage(bvid: list[5].bvid, cid: list[5].cid));
    await _wait(ms);
    Get.back();
    await _wait(ms.isEven ? 100 : 600);
  }
  await _video('after that', list[6]);

  e2e('=== TWO PAGES');
  unawaited(PageUtils.toVideoPage(bvid: list[7].bvid, cid: list[7].cid));
  await _wait(4000);
  await _video('on top', list[8]);
  e2e('below $_state');
  Get.back();
  await _wait(1200);

  e2e('=== LIVE');
  final live = await LiveHttp.liveFeedIndex(pn: 1);
  if (live case Success(:final response)) {
    final room = response.cardList
        ?.map((e) => e.cardData?.smallCardV1?.roomid)
        .nonNulls
        .firstOrNull;
    e2e('room $room');
    PageUtils.toLiveRoom(room);
    await _wait(6000);
    e2e(_state);
    Get.back();
    await _wait(1200);
  } else {
    e2e('no live $live');
  }
  await _video('after live', list[9]);

  e2e('=== BACKGROUND');
  await _wait(45000);
  e2e('back');
  await _video('after background', list[10]);
  e2e('memory with spare $_memory');
  SparePlayer.instance.didHaveMemoryPressure();
  await _wait(8000);
  e2e('memory without spare $_memory');
  await _video('without spare', list[11]);
  e2e('=== DONE');
}
