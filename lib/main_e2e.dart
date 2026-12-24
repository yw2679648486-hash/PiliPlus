// Test entry: downloads, audio, videos of the old format and casting, with
// addresses like those of servers near the user. Only on the test branch.
import 'dart:async';
import 'dart:ffi' as ffi;
import 'dart:io';

import 'package:PiliPlus/e2e_log.dart';
import 'package:PiliPlus/grpc/bilibili/app/listener/v1.pbenum.dart';
import 'package:PiliPlus/http/loading_state.dart';
import 'package:PiliPlus/http/video.dart';
import 'package:PiliPlus/main.dart' as app;
import 'package:PiliPlus/models/common/video/cdn_type.dart';
import 'package:PiliPlus/models/common/video/source_type.dart';
import 'package:PiliPlus/models/common/video/base_quality.dart';
import 'package:PiliPlus/models_new/download/bili_download_entry_info.dart';
import 'package:PiliPlus/pages/audio/online_controller.dart';
import 'package:PiliPlus/pages/audio/view.dart';
import 'package:PiliPlus/pages/download/detail/view.dart';
import 'package:PiliPlus/pages/download/download/controller.dart';
import 'package:PiliPlus/pages/video/controller.dart';
import 'package:PiliPlus/plugin/pl_player/controller.dart';
import 'package:PiliPlus/services/download/download_service.dart';
import 'package:PiliPlus/utils/page_utils.dart';
import 'package:PiliPlus/utils/storage.dart';
import 'package:PiliPlus/utils/storage_key.dart';
import 'package:PiliPlus/utils/video_utils.dart';
import 'package:flutter/foundation.dart' show ChangeNotifier;
import 'package:flutter/scheduler.dart';
import 'package:get/get.dart';

final _watch = Stopwatch()..start();
void e2e(Object? text) => e2eLog(
  'E2E ${(_watch.elapsedMilliseconds / 1000).toStringAsFixed(1)} $text',
);

String _host(String? url) => Uri.tryParse(url ?? '')?.authority ?? '-';

/// A server that only knows its own addresses, without encryption and with a
/// port, like those near the user.
late final HttpServer _node;
final _nodeUrls = <String, String>{};
int _nodeRequests = 0;

Future<void> _startNode() async {
  final client = HttpClient()..autoUncompress = false;
  _node = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  _node.listen((request) async {
    _nodeRequests++;
    final response = request.response;
    try {
      final upstream = await client.getUrl(
        Uri.parse(_nodeUrls[request.uri.pathSegments[1]]!),
      );
      for (final name in ['range', 'referer', 'user-agent']) {
        if (request.headers.value(name) case final value?) {
          upstream.headers.set(name, value);
        }
      }
      final result = await upstream.close();
      response
        ..statusCode = result.statusCode
        ..contentLength = result.contentLength;
      if (result.headers.value('content-range') case final range?) {
        response.headers.set('content-range', range);
      }
      await response.addStream(result);
      await response.close();
    } catch (_) {
      response.close().ignore();
    }
  });
}

Iterable<String> _nodeOnly(Iterable<String> urls) {
  final real = urls.firstWhere(
    (e) => !VideoUtils.isAkamai(e),
    orElse: () => VideoUtils.getCdnUrl(urls, defaultCDNService: .cosov),
  );
  var id = _nodeUrls.entries.where((e) => e.value == real).firstOrNull?.key;
  id ??= 'e2e${_nodeUrls.length}';
  _nodeUrls[id] = real;
  return ['http://localhost:${_node.port}/upgcxcode/$id/v.m4s?os=x'];
}

/// Only Akamai works, and only for bounded requests.
Iterable<String> _akamaiOnly(Iterable<String> urls) => [
  ...urls.where(VideoUtils.isAkamai),
  'https://xy1x2x3x4xy.mcdn.bilivideo.cn:4483/upgcxcode/x/v.m4s?os=mcdn',
];

void main() {
  app.main();
  unawaited(
    _run().catchError((Object e, StackTrace s) {
      e2e('CRASH $e $s'.replaceAll('\n', ' '));
      e2e('=== DONE');
    }),
  );
}

Future<void> _wait(double seconds) =>
    Future.delayed(Duration(milliseconds: (seconds * 1000).toInt()));

Future<void> _download(String title, dynamic item) async {
  e2e('=== DOWNLOAD $title');
  final requests = _nodeRequests;
  final service = Get.find<DownloadService>();
  final detail = await VideoHttp.videoIntro(bvid: item.bvid);
  if (detail case Success(:final response)) {
    service.downloadVideo(
      page: response.pages!.first,
      videoDetail: response,
      videoQuality: VideoQuality.clear480,
    );
    var last = '';
    final cid = response.pages!.first.cid;
    for (var t = 0; t < 90; t++) {
      await _wait(0.5);
      final done = service.downloadList.where((e) => e.cid == cid).firstOrNull;
      final entry =
          done ??
          service.waitDownloadQueue.where((e) => e.cid == cid).firstOrNull ??
          service.curDownload.value;
      final state =
          'status=${entry?.status.name} '
          'bytes=${entry?.downloadedBytes}/${entry?.totalBytes}';
      if (state != last) e2e(state);
      last = state;
      if (done != null) {
        final dir = Directory(done.entryDirPath);
        for (final f in dir.listSync(recursive: true).whereType<File>()) {
          e2e('file ${f.path.split('/').last} ${f.lengthSync()}');
          if (f.path.endsWith('index.json')) {
            e2e(
              RegExp(r'https?://[^/"]+').allMatches(f.readAsStringSync()).map(
                (e) => e[0],
              ),
            );
          }
        }
        break;
      }
    }
    e2e('node requests ${_nodeRequests - requests}');
  } else {
    e2e('no detail $detail');
  }
}

Future<void> _audio(String title, dynamic item) async {
  e2e('=== AUDIO $title');
  unawaited(_ping());
  final requests = _nodeRequests;
  unawaited(
    AudioPage.toAudioPage(
      oid: item.aid,
      subId: [item.cid],
      itemType: 1,
      from: PlaylistSource.UP_ARCHIVE,
      start: const Duration(seconds: 30),
    ),
  );
  var last = '';
  for (var t = 0; t < 36; t++) {
    await _wait(0.5);
    final c = OnlineAudioController.e2e;
    final state =
        'pos=${c?.position.value}/${c?.duration.value} '
        'playing=${c?.player?.state.playing} '
        'url=${_host(c?.url)} line=${c?.lineInfo?.replaceAll('\n', ' ')} '
        'list=${c?.playlist?.length}';
    if (state != last) e2e(state);
    last = state;
    if (t == 22) {
      e2e('--- next ${c?.playNext()}');
    }
  }
  e2e('node requests ${_nodeRequests - requests}');
  Get.back();
  await _wait(1.5);
}

Future<void> _video(String title, dynamic item, {bool cast = false}) async {
  e2e('=== VIDEO $title');
  unawaited(_ping());
  final requests = _nodeRequests;
  unawaited(
    PageUtils.toVideoPage(bvid: item.bvid, cid: item.cid, progress: 40000),
  );
  var last = '';
  for (var t = 0; t < 32; t++) {
    await _wait(0.5);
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
    ].join(' ');
    if (state != last) e2e(state);
    last = state;
    if (t == 20) {
      e2e('--- seek');
      unawaited(pl?.seekTo(const Duration(seconds: 80)));
    }
  }
  e2e('node requests ${_nodeRequests - requests}');
  if (cast) {
    unawaited(VideoDetailController.e2e?.onCast());
    await _wait(4);
    e2e('cast route=${Get.currentRoute} url=${_host(Get.parameters['url'])}');
    if (Get.currentRoute.startsWith('/dlna')) Get.back();
    await _wait(1);
  }
  Get.back();
  await _wait(1.5);
}

/// CPU time of this process in microseconds.
final int Function() _clock = ffi.DynamicLibrary.process()
    .lookupFunction<ffi.UnsignedLong Function(), int Function()>('clock');

int _frames = 0;
int _builds = 0;

/// What playing costs, after it has settled.
Future<void> _cost(String title) async {
  final pl = PlPlayerController.instance;
  final p = pl?.videoPlayerController;
  for (final danmaku in [true, false]) {
    pl?.enableShowDanmaku.value = danmaku;
    await _wait(4);
    final cpu = _clock();
    final watch = Stopwatch()..start();
    _frames = _builds = 0;
    final pos = p?.state.position;
    await _wait(8);
    e2e(
      'COST $title danmaku=$danmaku '
      'cpu=${((_clock() - cpu) / watch.elapsedMicroseconds * 100).toStringAsFixed(1)}% '
      'frames/s=${(_frames / 8).toStringAsFixed(1)} '
      'build+raster ms/s=${(_builds / 8000).toStringAsFixed(1)} '
      'played=${p?.state.position.inSeconds}-${pos?.inSeconds} '
      'fps=${p?.getProperty('container-fps')} '
      'codec=${p?.getProperty('video-format')} '
      'size=${p?.state.width}x${p?.state.height} '
      'hwdec=${p?.getProperty('hwdec-current')} '
      'af=${p?.getProperty('af')} '
      'render=${pl?.videoController?.rect.value} '
      'buffering=${pl?.isBuffering.value} '
      'transient=${SchedulerBinding.instance.transientCallbackCount}',
    );
  }
  pl?.enableShowDanmaku.value = true;
}

Future<void> _compare() async {
  e2e('=== COMPARE offline and online');
  final BiliDownloadEntryInfo? entry =
      Get.find<DownloadService>().downloadList.firstOrNull;
  if (entry == null) return e2e('nothing downloaded');
  final plays = PlPlayerController.instance;
  e2e('player before $plays');
  Get.put(DownloadController());
  await _wait(1);
  // Opened like the user does.
  unawaited(
    Get.to<void>(
      DownloadDetailPage(
        pageId: entry.pageId,
        title: entry.title,
        progress: ChangeNotifier(),
      ),
    ),
  );
  await _wait(2);
  unawaited(
    PageUtils.toVideoPage(
      aid: entry.avid,
      cid: entry.cid,
      cover: entry.cover,
      title: entry.showTitle,
      extraArguments: {'sourceType': SourceType.file, 'entry': entry},
    ),
  );
  await _wait(4);
  await _cost('offline');
  Get.back();
  await _wait(1);
  Get.back();
  await _wait(3);
  final cpu = _clock();
  _frames = 0;
  await _wait(4);
  e2e('COST nothing cpu=${(_clock() - cpu) / 40000}% frames/s=${_frames / 4}');
  unawaited(
    PageUtils.toVideoPage(bvid: entry.bvid, cid: entry.cid, progress: 1000),
  );
  await _wait(5);
  final c = VideoDetailController.e2e;
  final same = c?.data.dash?.video
      ?.where((e) => e.id == entry.videoQuality)
      .firstOrNull;
  if (same != null) {
    c!.currentVideoQa.value = same.quality;
    await c.updatePlayer();
  }
  await _wait(3);
  await _cost('online');
  Get.back();
  await _wait(2);
}

String _files(BiliDownloadEntryInfo entry) => [
  for (final f in Directory(
    entry.entryDirPath,
  ).listSync(recursive: true).whereType<File>())
    if (f.path.contains('.m4s'))
      '${f.path.split('/').last}=${f.lengthSync()}',
].join(' ');

/// The script leaves the app when it sees the title, and comes back.
Future<void> _leave(String title, List items) async {
  final service = Get.find<DownloadService>();
  final cids = <int>{};
  for (final item in items) {
    final detail = await VideoHttp.videoIntro(bvid: item.bvid);
    if (detail case Success(:final response)) {
      cids.add(response.pages!.first.cid!);
      service.downloadVideo(
        page: response.pages!.first,
        videoDetail: response,
        videoQuality: VideoQuality.high1080,
      );
    }
  }
  e2e('leaving, seconds ${items.map((e) => e.duration)}');
  for (var t = 0; t < 100; t++) {
    if ((service.curDownload.value?.downloadedBytes ?? 0) > 1000000) break;
    await _wait(0.2);
  }
  e2e('=== $title');
  final states = <String>{};
  for (var t = 0; t < 80; t++) {
    final e = service.curDownload.value;
    final done = service.downloadList.where((e) => cids.contains(e.cid));
    final state =
        'current=${e?.status.name} ${e?.downloadedBytes}/${e?.totalBytes} '
        'done=${done.map((e) => e.totalBytes)} '
        'app=${SchedulerBinding.instance.lifecycleState?.name}';
    if (states.add(state)) e2e(state);
    if (done.length == cids.length) break;
    await _wait(1);
  }
  for (final e in [...service.downloadList, ...service.waitDownloadQueue]) {
    if (cids.contains(e.cid)) {
      e2e('${e.status.name} ${_files(e)}');
      await service.deleteDownload(
        entry: e,
        removeList: true,
        removeQueue: true,
        downloadNext: false,
      );
    }
  }
}

/// After the app has been ended and started again. It goes on by itself.
Future<void> _afterKill() async {
  e2e('noted ${GStorage.localCache.get(LocalCacheKey.activeDownload)}');
  await _wait(6);
  final service = Get.find<DownloadService>();
  final states = <String>{};
  for (var t = 0; t < 60; t++) {
    final e = service.curDownload.value;
    final state =
        'current=${e?.status.name} ${e?.downloadedBytes}/${e?.totalBytes} '
        'waiting=${service.waitDownloadQueue.length} '
        'done=${service.downloadList.map((e) => e.totalBytes)}';
    if (states.add(state)) e2e(state);
    if (service.waitDownloadQueue.isEmpty) break;
    await _wait(1);
  }
  for (final e in service.downloadList) {
    e2e('${e.totalBytes}: ${_files(e)}');
  }
  await _wait(1);
  e2e('noted ${GStorage.localCache.get(LocalCacheKey.activeDownload)}');
  e2e('=== DONE');
}

/// Whether the servers answer at all, without anything of the app.
Future<void> _ping() async {
  final watch = Stopwatch()..start();
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
  try {
    final request = await client.getUrl(
      Uri.parse('https://api.bilibili.com/x/web-interface/zone'),
    );
    final response = await request.close().timeout(const Duration(seconds: 8));
    e2e('ping ${response.statusCode} ${watch.elapsedMilliseconds} ms');
  } catch (e) {
    e2e('ping $e ${watch.elapsedMilliseconds} ms');
  } finally {
    client.close(force: true);
  }
}

Future<void> _run() async {
  final log = File('${Directory.systemTemp.path}/e2e.txt');
  if (log.existsSync() && log.readAsStringSync().contains('=== KILL')) {
    e2e('=== STARTED AGAIN');
    await _wait(3);
    return _afterKill();
  }
  SchedulerBinding.instance.addTimingsCallback((timings) {
    _frames += timings.length;
    for (final t in timings) {
      _builds +=
          t.buildDuration.inMicroseconds + t.rasterDuration.inMicroseconds;
    }
  });
  await _wait(20);
  await _startNode();
  await GStorage.setting.put(SettingBoxKey.autoPlayEnable, true);
  final result = await VideoHttp.hotVideoList(pn: 1, ps: 20);
  if (result is! Success<List>) {
    e2e('no list: $result');
    return;
  }
  // Short, for the downloads.
  final list = [...(result as Success).response as List]
    ..removeWhere((e) => (e.duration as int) < 120)
    ..sort((a, b) => (a.duration as int).compareTo(b.duration as int));
  e2e('videos ${list.map((e) => e.duration)}');

  VideoUtils.cdnService = CDNService.auto;
  e2eUrls = _nodeOnly;
  await _download('node', list[0]);
  e2eUrls = null;
  await _compare();
  await _leave('BACKGROUND', list.sublist(list.length - 5));
  e2eUrls = _nodeOnly;
  await _audio('node', list[2]);
  await _video('node', list[3], cast: true);
  e2eFnval = 0;
  await _video('old format, node', list[4]);
  e2eUrls = null;
  VideoUtils.cdnService = CDNService.hwov;
  await _video('old format, hwov which is dead', list[5]);
  e2eFnval = null;
  await _audio('hwov which is dead', list[6]);
  await _download('hwov which is dead', list[1]);
  VideoUtils.cdnService = CDNService.auto;
  e2eUrls = _akamaiOnly;
  await _download('Akamai only', list[7]);
  e2eUrls = null;
  await _leave('KILL', list.reversed.take(3).toList());
  e2e('=== DONE');
}
