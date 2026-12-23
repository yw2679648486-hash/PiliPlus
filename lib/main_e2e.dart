// Test entry: opens popular videos one after another and prints what the
// player does. Only on the test branch.
import 'dart:async';

import 'package:PiliPlus/e2e_log.dart';
import 'package:PiliPlus/http/loading_state.dart';
import 'package:PiliPlus/http/video.dart';
import 'package:PiliPlus/main.dart' as app;
import 'package:PiliPlus/models/common/video/cdn_type.dart';
import 'package:PiliPlus/pages/video/controller.dart';
import 'package:PiliPlus/plugin/pl_player/controller.dart';
import 'package:PiliPlus/utils/cdn/cdn_selector.dart';
import 'package:PiliPlus/utils/page_utils.dart';
import 'package:PiliPlus/utils/storage.dart';
import 'package:PiliPlus/utils/storage_key.dart';
import 'package:PiliPlus/utils/video_utils.dart';
import 'package:get/get.dart';

final _watch = Stopwatch()..start();
void e2e(Object? text) =>
    // ignore: avoid_print
    e2eLog('E2E ${(_watch.elapsedMilliseconds / 1000).toStringAsFixed(1)} $text');

String _host(String? url) => Uri.tryParse(url ?? '')?.host ?? '-';

void main() {
  app.main();
  unawaited(_run());
}

Future<void> _run() async {
  await Future.delayed(const Duration(seconds: 20));
  await GStorage.setting.put(SettingBoxKey.autoPlayEnable, true);
  e2e('cdn ${VideoUtils.cdnService.name}');
  final result = await VideoHttp.hotVideoList(pn: 1, ps: 12);
  if (result is! Success<List>) {
    e2e('no list: $result');
    return;
  }
  final list = (result as Success).response as List;
  e2e('videos ${list.length}');
  final cases = <CDNService>[
    CDNService.auto,
    CDNService.auto,
    CDNService.auto,
    CDNService.auto,
    CDNService.aliov,
    CDNService.cosov,
  ];
  for (var i = 0; i < cases.length && i < list.length; i++) {
    VideoUtils.cdnService = cases[i];
    // 1: only Akamai and a host with a port, 2 and 3: no mirror works either
    e2eUrls = i < 1 || i > 3
        ? null
        : (urls) {
            final akamai = urls.where(VideoUtils.isAkamai).toList();
            if (akamai.isEmpty) e2e('no akamai: ${urls.map(_host)}');
            final other = Uri.parse(
              urls.firstWhere((e) => !VideoUtils.isAkamai(e)),
            ).replace(host: 'xy1x2x3x4xy.mcdn.bilivideo.cn', port: 4483);
            return [...akamai, '$other'];
          };
    CdnSelector.mirrors = i == 2 || i == 3
        ? [CDNService.hwov]
        : [CDNService.cosov, CDNService.hw_08h, CDNService.hw_08ct];
    final item = list[i];
    e2e('=== OPEN $i ${cases[i].name} ${item.bvid}');
    // Resumed like videos in the history.
    unawaited(
      PageUtils.toVideoPage(
        bvid: item.bvid,
        cid: item.cid,
        progress: i.isEven ? 100000 : 40000,
      ),
    );
    var last = '';
    for (var t = 0; t < 60; t++) {
      await Future.delayed(const Duration(milliseconds: 500));
      final pl = PlPlayerController.instance;
      final c = VideoDetailController.e2e;
      final p = pl?.videoPlayerController;
      final state = [
        'status=${pl?.playerStatus.name}',
        'buffering=${pl?.isBuffering.value}',
        'buffered=${pl?.buffered.value}',
        'pos=${p?.state.position.inSeconds}',
        'line=${c?.lineInfo?.replaceAll('\n', ' ')}',
        'video=${_host(c?.videoUrl)}',
        'audio=${_host(c?.audioUrl)}',
        'idle=${p?.getProperty('idle-active')}',
        'speed=${p?.getProperty('cache-speed')}',
      ].join(' ');
      if (state != last || t % 10 == 0) e2e(state);
      last = state;
      if (t == 20) {
        e2e('--- seek');
        unawaited(pl?.seekTo(const Duration(seconds: 200)));
      }
      if (t == 36 && c != null) {
        final other = c.data.dash?.video
            ?.map((e) => e.quality)
            .where((e) => e != c.currentVideoQa.value)
            .firstOrNull;
        e2e('--- quality ${c.currentVideoQa.value?.code} -> ${other?.code}');
        if (other != null) {
          c.currentVideoQa.value = other;
          // ignore: unnecessary_lambdas
          Future(() => c.updatePlayer()).ignore();
        }
      }
    }
    Get.back();
    await Future.delayed(const Duration(seconds: 2));
  }
  e2e('=== DONE');
}
