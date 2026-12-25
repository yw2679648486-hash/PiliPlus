// Test entry: the recommendations, and opening one video after another. Only on
// the test branch.
import 'dart:async';
import 'dart:io';

import 'package:PiliPlus/e2e_log.dart';
import 'package:PiliPlus/grpc/bilibili/app/listener/v1.pb.dart'
    show PlaylistSource;
import 'package:PiliPlus/http/loading_state.dart';
import 'package:PiliPlus/http/video.dart';
import 'package:PiliPlus/main.dart' as app;
import 'package:PiliPlus/models/video/play/url.dart';
import 'package:PiliPlus/pages/audio/online_controller.dart';
import 'package:PiliPlus/pages/audio/view.dart';
import 'package:PiliPlus/pages/system_player/view.dart';
import 'package:PiliPlus/pages/video/controller.dart';
import 'package:PiliPlus/plugin/pl_player/controller.dart';
import 'package:PiliPlus/plugin/pl_player/utils/spare_player.dart';
import 'package:PiliPlus/utils/ios/cpu_usage.dart';
import 'package:PiliPlus/utils/ios/device_state.dart';
import 'package:PiliPlus/utils/ios/frame_interpolation.dart';
import 'package:PiliPlus/utils/page_utils.dart';
import 'package:PiliPlus/utils/storage.dart';
import 'package:PiliPlus/utils/storage_key.dart';
import 'package:PiliPlus/utils/storage_pref.dart';
import 'package:PiliPlus/utils/video_utils.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:get/get.dart';
import 'package:media_kit/media_kit.dart' show Player;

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

Future<void> _wait(num ms) =>
    Future.delayed(Duration(milliseconds: ms.toInt()));

String get _memory => '${ProcessInfo.currentRss >> 20}MB';

PlayerConfig get _config => (
  hwdec: Pref.enableHA ? Pref.hardwareDecoding : null,
  videoSync: Pref.videoSync,
  autosync: Pref.autosync,
  audioOutput: Pref.iosAudioOutput.ao(isAudioOnly: false),
);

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

/// How long it takes until a new speed is heard.
Future<String> _speedLag(Player p) async {
  await p.setRate(2);
  final watch = Stopwatch()..start();
  var last = double.parse(p.getProperty('time-pos'));
  var lastMs = 0;
  while (watch.elapsedMilliseconds < 6000) {
    await _wait(200);
    final now = double.tryParse(p.getProperty('time-pos')) ?? last;
    final ms = watch.elapsedMilliseconds;
    final speed = (now - last) * 1000 / (ms - lastMs);
    if (speed > 1.6) {
      await p.setRate(1);
      return '$ms ms';
    }
    last = now;
    lastMs = ms;
  }
  await p.setRate(1);
  return 'none';
}

Future<String> _kernel(Player p) async =>
    'ao=${p.getProperty('current-ao')} '
    'hwdec=${p.getProperty('hwdec-current')} '
    'video=${p.getProperty('video-codec')} '
    'audio=${p.getProperty('audio-codec')} '
    'out=${p.getProperty('audio-out-params/samplerate')} '
    'delay=${p.getProperty('audio-device')} '
    'avsync=${p.getProperty('avsync')} '
    'cpu=${(await measureCpuUsage(const Duration(seconds: 2)))?.round()}% '
    'af=${p.getProperty('af')} complex=${p.getProperty('lavfi-complex')}';

SystemPlayerPageState? _findSystemPage() {
  SystemPlayerPageState? result;
  void visit(Element e) {
    if (result != null) return;
    if (e is StatefulElement && e.state is SystemPlayerPageState) {
      result = e.state as SystemPlayerPageState;
    } else {
      e.visitChildren(visit);
    }
  }

  WidgetsBinding.instance.rootElement?.visitChildren(visit);
  return result;
}

String _systemState(SystemPlayerPageState s) {
  final v = s.player.state.value;
  return 'pos=${s.player.position.value.inMilliseconds} ready=${v.isReady} '
      'playing=${v.isPlaying} buffering=${v.isBuffering} '
      '${v.width}x${v.height} duration=${v.duration.inMilliseconds} '
      'startup=${s.startup?.inMilliseconds} '
      'error=${v.error?.replaceAll('\n', ' ')}';
}

Future<void> _system(VideoDetailController c, VideoItem item) async {
  e2e('--- SYSTEM ${item.id} ${item.codecs}');
  c
    ..firstVideo = item
    ..videoUrl = VideoUtils.getCdnUrl(item.playUrls);
  final before = c.plPlayerController.position.value;
  unawaited(c.openSystemPlayer(Get.context!, 'test'));
  await _wait(6000);
  final s = _findSystemPage();
  if (s == null) return e2e('no page');
  e2e('opened from $before ${_systemState(s)}');
  e2e('info ${s.info.value.join(' | ').replaceAll('\n', ' ')}');
  if (s.player.state.value.error != null) {
    Navigator.of(s.context).pop();
    await _wait(1000);
    return;
  }
  final watch = Stopwatch()..start();
  await s.player.seek(const Duration(seconds: 60));
  final sought = watch.elapsedMilliseconds;
  while (s.player.position.value.inMilliseconds < 60200 &&
      watch.elapsedMilliseconds < 8000) {
    await _wait(20);
  }
  e2e('sought in $sought ms, went on after ${watch.elapsedMilliseconds} ms');
  await s.player.setRate(2);
  await _wait(500);
  final a = s.player.position.value;
  await _wait(2000);
  e2e(
    'speed 2: ${(s.player.position.value - a).inMilliseconds} ms in 2000, '
    '${await s.player.info()}',
  );
  await s.player.pause();
  await _wait(300);
  final b = s.player.position.value;
  await _wait(700);
  e2e('paused: ${s.player.position.value == b} ${_systemState(s)}');
  await Navigator.of(s.context).maybePop();
  await _wait(2500);
  e2e('back in the other: $_state');
}

Future<void> _open(dynamic item) async {
  PageUtils.toVideoPage(bvid: item.bvid, cid: item.cid, progress: 1000);
  await _wait(5000);
}

Future<void> _audio(String output, dynamic item) async {
  await GStorage.setting.put(SettingBoxKey.iosAudioOutput, output);
  AudioPage.toAudioPage(
    oid: item.aid,
    subId: [item.cid],
    itemType: 1,
    from: PlaylistSource.UP_ARCHIVE,
  );
  await _wait(6000);
  final p = OnlineAudioController.e2e?.player;
  if (p == null) {
    e2e('AUDIO $output no player');
  } else {
    e2e('AUDIO $output pos=${p.state.position} ${await _kernel(p)}');
    e2e('AUDIO $output speed after ${await _speedLag(p)}');
  }
  Get.back();
  await _wait(1500);
}

Future<void> _run() async {
  await _wait(4000);
  await _create();
  await GStorage.setting.put(SettingBoxKey.autoPlayEnable, true);
  final result = await VideoHttp.hotVideoList(pn: 1, ps: 20);
  if (result is! Success<List>) return e2e('no list: $result');
  final list = (result as Success).response as List;

  e2e('=== KERNEL');
  await _open(list[0]);
  final p = PlPlayerController.instance!.videoPlayerController!;
  for (final name in ['mpv-version', 'ffmpeg-version', 'libass-version']) {
    e2e('$name ${p.getProperty(name)}');
  }
  e2e('protocols ${p.getProperty('protocol-list')}'.replaceAll('\n', ' '));
  e2e(_state);
  e2e(await _kernel(p));
  e2e('speed after ${await _speedLag(p)}');
  await PlPlayerController.instance!.setVolumeCapped(p, 2);
  await _wait(1000);
  e2e('volume 200% ${await _kernel(p)}');
  await PlPlayerController.instance!.setVolumeCapped(p, 1);

  e2e(
    '=== SYSTEM av1 ${IOSDeviceState.supportsAV1} '
    '${FrameInterpolation.maxPixels}',
  );
  final c = VideoDetailController.e2e!;
  final seen = <int?>{};
  for (final item in c.data.dash!.video!) {
    if (seen.add(item.codecid)) await _system(c, item);
  }
  Get.back();
  await _wait(1500);

  e2e('=== NORMALIZED');
  await GStorage.setting.put(SettingBoxKey.audioNormalization, '2');
  await _open(list[1]);
  if (PlPlayerController.instance?.videoPlayerController case final p?) {
    e2e('$_state ${await _kernel(p)}');
  }
  Get.back();
  await GStorage.setting.put(SettingBoxKey.audioNormalization, '0');
  await _wait(1500);

  e2e('=== AUDIO');
  await _audio('auto', list[2]);
  await _audio('audiounit', list[2]);

  await _open(list[3]);
  final d = VideoDetailController.e2e!;
  unawaited(d.openSystemPlayer(Get.context!, 'test'));
  await _wait(4000);
  final s = _findSystemPage();
  if (s != null) {
    e2e('before ${_systemState(s)}');
    e2e('=== BACKGROUND');
    for (var i = 0; i < 9; i++) {
      await _wait(5000);
      e2e('${WidgetsBinding.instance.lifecycleState} ${_systemState(s)}');
    }
    e2e('info ${await s.player.info()}');
  }
  e2e('=== DONE');
}
