// Test entry: the recommendations, and opening one video after another. Only on
// the test branch.
import 'dart:async';
import 'dart:convert' show jsonEncode;
import 'dart:io';

import 'package:PiliPlus/e2e_log.dart';
import 'package:PiliPlus/http/live.dart';
import 'package:PiliPlus/http/loading_state.dart';
import 'package:PiliPlus/models/common/super_resolution_type.dart';
import 'package:PiliPlus/http/video.dart';
import 'package:PiliPlus/main.dart' as app;
import 'package:PiliPlus/pages/live_room/widgets/header_control.dart';
import 'package:PiliPlus/pages/system_player/view.dart';
import 'package:PiliPlus/pages/system_player/widgets/controls.dart';
import 'package:PiliPlus/pages/video/controller.dart';
import 'package:PiliPlus/plugin/system_player/hls_server.dart';
import 'package:PiliPlus/services/play_stats/play_stats.dart';
import 'package:PiliPlus/services/play_stats/play_summary.dart';
import 'package:PiliPlus/plugin/pl_player/controller.dart';
import 'package:PiliPlus/utils/ios/cpu_usage.dart';
import 'package:PiliPlus/utils/ios/device_state.dart';
import 'package:PiliPlus/utils/page_utils.dart';
import 'package:PiliPlus/utils/storage.dart';
import 'package:PiliPlus/utils/storage_key.dart';
import 'package:flutter/foundation.dart';
// ignore: undefined_shown_name
import 'package:flutter/rendering.dart' show debugOnProfilePaint, debugFailedChecks;
import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart' show Slider, Tooltip;
import 'package:flutter/scheduler.dart' show debugPrintScheduleFrameStacks;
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
    _system().catchError((Object e, StackTrace s) {
      e2e('CRASH $e $s'.replaceAll('\n', ' '));
      e2e('=== DONE');
    }),
  );
}

Future<void> _wait(num ms) =>
    Future.delayed(Duration(milliseconds: ms.toInt()));

String get _memory => '${ProcessInfo.currentRss >> 20}MB';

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

Future<void> _open(dynamic item) async {
  PageUtils.toVideoPage(bvid: item.bvid, cid: item.cid, progress: 1000);
  await _wait(4000);
  await _until(() => _isShown);
  await _wait(1500);
}

/// Machines of Intel are slow.
Future<bool> _until(bool Function() test, [int seconds = 40]) async {
  final watch = Stopwatch()..start();
  while (!test()) {
    if (watch.elapsed.inSeconds >= seconds) return false;
    await _wait(100);
  }
  return true;
}

bool get _isShown {
  final p = PlPlayerController.instance?.videoPlayerController;
  return p != null &&
      p.state.playing &&
      p.state.position.inMilliseconds > 800 &&
      (p.state.videoParams.dw ?? 0) > 0;
}

LiveHeaderControl? _findLiveHeader() {
  LiveHeaderControl? result;
  void visit(Element e) {
    if (e.widget case final LiveHeaderControl widget) {
      result = widget;
    } else {
      e.visitChildren(visit);
    }
  }

  WidgetsBinding.instance.rootElement?.visitChildren(visit);
  return result;
}

int _frames = 0;

/// How often the interface is built and drawn again, the video not included.
/// Who is rebuilt and painted, and who asks for the frames.
Future<void> _findCulprits(String title) async {
  final built = <String, int>{};
  final painted = <String, int>{};
  final asked = <String, int>{};
  void add(Map<String, int> map, String key) =>
      map[key] = (map[key] ?? 0) + 1;
  String chain(Element e) => e.debugGetCreatorChain(14).replaceAll('\n', ' ');

  final oldPrint = debugPrint;
  debugOnRebuildDirtyWidget = (e, _) => add(built, chain(e));
  debugOnProfilePaint = (o) {
    final creator = o.debugCreator;
    add(painted, creator is DebugCreator ? chain(creator.element) : '$o');
  };
  debugPrint = (text, {wrapWidth}) {
    if (text != null && text.contains('scheduleFrame() called')) return;
    if (text != null && text.startsWith('#')) {
      _stack.add(text);
      return;
    }
    oldPrint(text, wrapWidth: wrapWidth);
  };
  debugPrintScheduleFrameStacks = true;
  final frames = _frames;
  await _wait(3000);
  debugPrintScheduleFrameStacks = false;
  debugPrint = oldPrint;
  debugOnProfilePaint = null;
  debugOnRebuildDirtyWidget = null;

  for (final line in _stack) {
    for (final part in line.split('\n')) {
      if (part.contains('package:PiliPlus') ||
          part.contains('Ticker') ||
          part.contains('markNeeds') ||
          part.contains('image_stream')) {
        add(asked, part.replaceFirst(RegExp(r'^#\d+\s+'), ''));
      }
    }
  }
  _stack.clear();
  // ignore: undefined_identifier
  e2e('WHO $title: ${_frames - frames} frames in 3 s, checks $debugFailedChecks');
  for (final (name, map) in [
    ('built', built),
    ('painted', painted),
    ('asked', asked),
  ]) {
    final top = map.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    for (final e in top.take(name == 'asked' ? 8 : 5)) {
      e2e('  $name ${e.value}x ${e.key}');
    }
  }
}

final _stack = <String>[];

Future<void> _countFrames(String title) async {
  await _wait(3000);
  await _findCulprits(title);
  final before = _frames;
  final watch = Stopwatch()..start();
  await _wait(6000);
  e2e(
    'FRAMES $title: '
    '${((_frames - before) * 1000 / watch.elapsedMilliseconds).toStringAsFixed(1)}/s '
    'cpu=${(await measureCpuUsage(const Duration(seconds: 2)))?.round()}%',
  );
}

/// Takes the picture away, like a failure of mpv would.
Future<void> _breakPicture(String title) async {
  final pl = PlPlayerController.instance!;
  final p = pl.videoPlayerController!;
  final watch = Stopwatch()..start();
  p.setProperty('vid', 'no');
  await _wait(300);
  final broken = p.getProperty('vid');
  final isBack = await _until(
    () => p.getProperty('vid') != 'no' && (p.state.videoParams.dw ?? 0) > 0,
    15,
  );
  e2e(
    'BROKEN $title vid=$broken, ${isBack ? 'back' : 'NOT BACK'} after '
    '${watch.elapsedMilliseconds} ms, '
    'restarts=${pl.missingVideoDetector.restarts} $_state',
  );
}

Future<void> _all() async {
  WidgetsBinding.instance.addPersistentFrameCallback((_) => _frames++);
  await _wait(3000);
  _logErrors();
  await GStorage.setting.put(SettingBoxKey.autoPlayEnable, true);
  final hot = await VideoHttp.hotVideoList(pn: 1, ps: 20);
  final list = (hot as Success).response as List;

  e2e('=== FRAMES');
  await _countFrames('home');
  // One that doesn't end meanwhile.
  await _open(list.firstWhere((e) => (e.duration as int) > 300));
  final pl = PlPlayerController.instance!;
  e2e(_state);
  await _breakPicture('video');
  await pl.pause();
  pl.videoPlayerController!.setProperty('vid', 'no');
  await _wait(3000);
  e2e('paused without a picture: vid='
      '${pl.videoPlayerController!.getProperty('vid')}');
  await pl.play();
  await _until(() => pl.videoPlayerController!.getProperty('vid') != 'no', 15);
  e2e('playing again: $_state');
  final hadDanmaku = pl.enableShowDanmaku.value;
  pl.controls = false;
  pl.enableShowDanmaku.value = false;
  await _wait(12000);
  await _countFrames('video, controls hidden, no danmaku');
  pl.controls = true;
  await _countFrames('video, controls shown, no danmaku');
  pl.controls = false;
  pl.enableShowDanmaku.value = hadDanmaku;
  await _wait(3000);
  await _countFrames('video, danmaku $hadDanmaku');
  await pl.pause();
  await _countFrames('video paused');
  Get.back();
  await _wait(1500);

  final live = await LiveHttp.liveFeedIndex(pn: 1);
  final rooms =
      ((live as Success).response.cardList as List?)
          ?.map((e) => e.cardData?.smallCardV1?.roomid)
          .whereType<int>()
          .take(5)
          .toList() ??
      [];
  for (final (i, room) in rooms.indexed) {
    PageUtils.toLiveRoom(room);
    await _wait(2000);
    final isShown = await _until(() => _isShown);
    e2e('room $room ${isShown ? '' : 'NO PICTURE '}$_state');
    if (i < 3 && isShown) {
      final pl = PlPlayerController.instance!;
      if (i == 0) await _breakPicture('live');
      final hadDanmaku = pl.enableShowLiveDanmaku.value;
      pl.enableShowLiveDanmaku.value = false;
      _findLiveHeader()?.liveController.title.value = '很长的直播间标题' * 8;
      pl.controls = false;
      await _wait(3000);
      await _countFrames('live, controls hidden, no danmaku');
      pl.controls = true;
      await _countFrames('live, controls shown, no danmaku');
      pl.controls = false;
      pl.enableShowLiveDanmaku.value = hadDanmaku;
    }
    Get.back();
    await _wait(1500);
  }
  if (_isFull) await _run();
  e2e('=== DONE');
}

const _isFull = true;

Future<void> _systemOnly() async {
  WidgetsBinding.instance.addPersistentFrameCallback((_) => _frames++);
  await _wait(4000);
  _logErrors();
  await GStorage.setting.put(SettingBoxKey.autoPlayEnable, true);
  await GStorage.setting.put(SettingBoxKey.continuePlayInBackground, true);
  var hot = await VideoHttp.hotVideoList(pn: 1, ps: 20);
  for (var i = 0; i < 20 && hot is! Success; i++) {
    e2e('no list yet: $hot');
    await _wait(3000);
    hot = await VideoHttp.hotVideoList(pn: 1, ps: 20);
  }
  final list = ((hot as Success).response as List)
      .where((e) => (e.duration as int) > 200 && e.redirectUrl == null)
      .toList();
  for (var i = 0; i < 4; i++) {
    if (i == 2) {
      // Not live any more: only its dialog is closed, the page stays below.
      PageUtils.toLiveRoom(27672448);
      await _wait(5000);
      Get.back();
      await _wait(2000);
    }
    e2e('--- SYSTEM $i ${list[i].bvid} live=${PlPlayerController.instance?.isLive}');
    await _open(list[i]);
    e2e(_state);
    final watch = Stopwatch()..start();
    final done = VideoDetailController.e2e!.openSystemPlayer(
      Get.context!,
      'test',
    );
    unawaited(
      done.then(
        (_) => e2e('SYSTEM $i done'),
        onError: (Object e, StackTrace s) =>
            e2e('SYSTEM $i ERROR $e $s'.replaceAll('\n', ' ')),
      ),
    );
    int? page;
    final isPlaying = await _until(() {
      final v = _findSystemPage()?.player.state.value;
      if (v != null) page ??= watch.elapsedMilliseconds;
      // Round 1 leaves before it plays.
      return v != null && (i == 1 || v.isReady && v.isPlaying);
    });
    e2e('SYSTEM $i page=$page ms playing=$isPlaying ${watch.elapsedMilliseconds} ms');
    await _wait(i == 1 ? 300 : 4000);
    final s = _findSystemPage();
    if (s != null) {
      e2e(_systemState(s));
      if (i == 3) await _away('system', () => _systemState(s));
      final didPop = await Navigator.of(s.context).maybePop();
      await _wait(3000);
      e2e('SYSTEM $i back pop=$didPop $_state');
    }
    Get.until((route) => route.isFirst);
    await _wait(2500);
    e2e('SYSTEM $i left, instance=${PlPlayerController.instance != null}');
  }
  e2e('=== DONE');
}

String get _short {
  final p = PlPlayerController.instance?.videoPlayerController;
  return 'handle=${p?.handle.toRadixString(16)} '
      'pos=${p?.state.position.inMilliseconds} playing=${p?.state.playing} '
      'size=${p?.state.width}x${p?.state.height} ao=${p?.getProperty('current-ao')} '
      'cache=${p?.getProperty('demuxer-cache-duration')} memory=$_memory';
}

/// Watches the picture and the position while [action] exchanges the player.
Future<void> _switch(
  String title,
  Future<void>? Function() action, {
  int seconds = 40,
  Future<void> Function()? meanwhile,
}) async {
  final pl = PlPlayerController.instance!;
  final old = pl.videoPlayerController!;
  final before = pl.playerChanges.value;
  e2e('SWITCH $title from $_short');
  final watch = Stopwatch()..start();
  var isDone = false;
  int? changed, longest = 0, empty = 0, notLoaded = 0, back = 0;
  int still = 0, last = watch.elapsedMilliseconds;
  final stops = <String>[];
  int? jump;
  Duration position = old.state.position;
  unawaited(
    Future.sync(() => action()).whenComplete(() {
      isDone = true;
      e2e('  action done after ${watch.elapsedMilliseconds} ms');
    }),
  );
  if (meanwhile != null) unawaited(meanwhile());
  while (watch.elapsed.inSeconds < seconds) {
    await _wait(20);
    final now = watch.elapsedMilliseconds;
    final p = pl.videoPlayerController;
    if (pl.playerChanges.value != before && changed == null) {
      changed = now;
      jump = (p!.state.position - position).inMilliseconds;
    }
    if (p == null) continue;
    if (pl.videoController?.rect.value?.isEmpty ?? true) empty = empty! + now - last;
    if (pl.dataStatus.value.name != 'loaded') notLoaded = notLoaded! + now - last;
    if (p.state.position != position) {
      if (p.state.position < position) back = back! + 1;
      position = p.state.position;
      if (still > 300) stops.add('${now - still}+$still');
      still = 0;
    } else {
      still += now - last;
      if (still > longest!) longest = still;
    }
    last = now;
    if (isDone && now > (changed ?? now) + 3000) break;
  }
  e2e(
    'SWITCH $title changed=$changed ms jump=$jump ms longest stop=$longest ms '
    'no picture=$empty ms loading=$notLoaded ms backwards=$back to $_short',
  );
  e2e('  stops $stops');
  e2e('  audio ${await IOSDeviceState.playbackStatus()}');
}

Future<void> _switches() async {
  await _wait(4000);
  _logErrors();
  await GStorage.setting.put(SettingBoxKey.autoPlayEnable, true);
  await GStorage.setting.put(SettingBoxKey.continuePlayInBackground, true);
  var hot = await VideoHttp.hotVideoList(pn: 1, ps: 20);
  for (var i = 0; i < 20 && hot is! Success; i++) {
    e2e('no list yet: $hot');
    await _wait(3000);
    hot = await VideoHttp.hotVideoList(pn: 1, ps: 20);
  }
  final list = ((hot as Success).response as List)
      .where((e) => (e.duration as int) > 300 && e.redirectUrl == null)
      .toList();
  await _open(list[0]);
  final pl = PlPlayerController.instance!;
  final c = VideoDetailController.e2e!;
  e2e('video ${await _kernel(pl.videoPlayerController!)}');
  e2e('audio ${await IOSDeviceState.playbackStatus()}');
  e2e('card ${(await IOSDeviceState.nowPlayingInfo())?.replaceAll('\n', ' ')}');
  // For comparison.
  await _switch('nothing', () => _wait(12000));
  await _switch('same address', pl.refreshPlayer);
  await _switch('again', pl.refreshPlayer);
  final qualities = c.data.dash!.video!.map((e) => e.quality).toSet().toList();
  e2e('qualities $qualities now ${c.currentVideoQa.value}');
  await _switch('quality', () {
    c.currentVideoQa.value = qualities.last;
    return c.updatePlayer();
  });
  await _switch(
    'seek meanwhile',
    pl.refreshPlayer,
    meanwhile: () async {
      await _wait(300);
      await pl.seekTo(const Duration(seconds: 120));
    },
  );
  await pl.setPlaybackSpeed(1.5);
  await _switch('speed 1.5', pl.refreshPlayer);
  e2e('speed=${pl.videoPlayerController!.getProperty('speed')}');
  await pl.pause();
  await _wait(500);
  await _switch('paused', pl.refreshPlayer);
  e2e('still paused: ${!pl.videoPlayerController!.state.playing}');
  await pl.play();
  await _wait(2000);
  e2e('plays again $_short');
  // Left while the next one is loading.
  unawaited(pl.refreshPlayer());
  await _wait(200);
  Get.back();
  await _wait(4000);
  e2e('left meanwhile: instance=${PlPlayerController.instance != null}');

  e2e('--- SYSTEM instead of the full screen');
  await GStorage.setting.put(SettingBoxKey.preferSystemPlayer, true);
  await _open(list[1]);
  unawaited(PlPlayerController.instance!.triggerFullScreen());
  await _until(() {
    final v = _findSystemPage()?.player.state.value;
    return v != null && v.isReady && v.isPlaying;
  });
  await _wait(3000);
  // As if the device was rotated.
  unawaited(PlPlayerController.instance!.triggerFullScreen());
  await _wait(1000);
  final s = _findSystemPage();
  if (s == null) {
    e2e('NO PAGE $_short');
  } else {
    e2e('system ${_systemState(s)}');
    e2e('audio ${await IOSDeviceState.playbackStatus()}');
    final position = s.player.position.value;
    // The address stops working.
    unawaited(
      s.player.open(
        video: const DashTrack(
          url: 'https://upos-sz-mirrorcosov.bilivideo.com/none.m4s',
          codecs: 'avc1.640032',
          bandwidth: 1,
          initEnd: 10,
          indexEnd: 20,
        ),
        audio: null,
        position: position,
      ),
    );
    await _wait(500);
    final isBack = await _until(
      () => s.player.state.value.isReady && s.player.state.value.isPlaying,
    );
    await _wait(3000);
    e2e('renewed=$isBack from ${position.inMilliseconds} ${_systemState(s)}');
    await s.player.togglePip();
    await _wait(3000);
    e2e('pip=${s.player.state.value.isInPip} ${_systemState(s)}');
    if (s.player.state.value.isInPip) {
      await s.player.togglePip();
      await _wait(2000);
      e2e('pip left=${!s.player.state.value.isInPip} ${_systemState(s)}');
    }
    await Navigator.of(s.context).maybePop();
    await _wait(4000);
    e2e('back $_short full=${PlPlayerController.instance!.isFullScreen.value}');
  }
  await GStorage.setting.put(SettingBoxKey.preferSystemPlayer, false);
  Get.until((route) => route.isFirst);
  await _wait(2000);

  e2e('--- LIVE');
  final live = await LiveHttp.liveFeedIndex(pn: 1);
  final rooms =
      ((live as Success).response.cardList as List?)
          ?.map((e) => e.cardData?.smallCardV1?.roomid)
          .whereType<int>()
          .take(2)
          .toList() ??
      [];
  for (final room in rooms) {
    PageUtils.toLiveRoom(room);
    await _wait(2000);
    final isShown = await _until(() => _isShown);
    e2e('room $room shown=$isShown $_short');
    if (isShown) {
      await _wait(15000);
      await _switch('live', PlPlayerController.instance!.refreshPlayer);
      await _switch('live new address', () async {
        await _findLiveHeader()?.liveController.queryLiveUrl();
      });
      await _wait(20000);
      e2e('room $room $_short');
    }
    Get.back();
    await _wait(1500);
  }

  await _logStats();
  unawaited(Get.toNamed('/playStats'));
  await _wait(8000);
  Get.back();
  await _wait(1500);
  e2e('=== FOREGROUND DONE');

  await _open(list[2]);
  await _away('mpv', () => _short);
  await _switch(
    'after the background',
    PlPlayerController.instance!.refreshPlayer,
  );
  await GStorage.setting.put(SettingBoxKey.preferSystemPlayer, true);
  unawaited(PlPlayerController.instance!.triggerFullScreen());
  await _until(() => _findSystemPage()?.player.state.value.isPlaying ?? false);
  await _wait(3000);
  if (_findSystemPage() case final s?) {
    await _away('system', () => _systemState(s));
  } else {
    e2e('NO PAGE $_short');
  }
  e2e('=== DONE');
}

/// Only what was changed last.
Rect? _rect(bool Function(Widget) test) {
  Rect? result;
  void visit(Element e) {
    if (result == null && test(e.widget)) {
      if (e.renderObject case final RenderBox box when box.hasSize) {
        result = box.localToGlobal(Offset.zero) & box.size;
      }
    }
    e.visitChildren(visit);
  }

  WidgetsBinding.instance.rootElement?.visitChildren(visit);
  return result;
}

int _pointer = 900;
Future<void> _tap(Offset at) async {
  final id = _pointer++;
  GestureBinding.instance.handlePointerEvent(
    PointerDownEvent(pointer: id, position: at),
  );
  await _wait(60);
  GestureBinding.instance.handlePointerEvent(
    PointerUpEvent(pointer: id, position: at),
  );
}

Rect? _button(String tooltip) =>
    _rect((w) => w is Tooltip && w.message == tooltip);

Future<void> _system() async {
  await _wait(4000);
  _logErrors();
  final start = File('${Directory.systemTemp.path}/pacing.start')
    ..writeAsStringSync('');
  final result = File('${Directory.systemTemp.path}/pacing.txt');
  await _until(result.existsSync, 90);
  e2e(result.existsSync() ? result.readAsStringSync() : 'NO PACING RESULT');
  start.deleteSync();
  await GStorage.setting.put(SettingBoxKey.autoPlayEnable, true);
  var hot = await VideoHttp.hotVideoList(pn: 1, ps: 20);
  for (var i = 0; i < 20 && hot is! Success; i++) {
    await _wait(3000);
    hot = await VideoHttp.hotVideoList(pn: 1, ps: 20);
  }
  final list = ((hot as Success).response as List)
      .where((e) => (e.duration as int) > 300 && e.redirectUrl == null)
      .toList();
  await _open(list[0]);
  final pl = PlPlayerController.instance!;
  e2e('before $_short');
  Size view() {
    final v = WidgetsBinding.instance.platformDispatcher.views.first;
    return v.physicalSize / v.devicePixelRatio;
  }

  void log(String name) => e2e(
    'LAYOUT $name screen=${view()} controls=${_rect((w) => w is SystemPlayerControls)} '
    'slider=${_rect((w) => w is Slider)} back=${_button('返回')}',
  );
  // From the menu, then instead of the full screen.
  for (final isDefault in [false, true]) {
    await GStorage.setting.put(SettingBoxKey.preferSystemPlayer, isDefault);
    if (isDefault) {
      unawaited(pl.triggerFullScreen());
    } else {
      final detail = Get.find<VideoDetailController>(
        tag: Get.arguments['heroTag'],
      );
      unawaited(detail.openSystemPlayer(Get.context!, 'Title'));
    }
    await _until(() {
      final v = _findSystemPage()?.player.state.value;
      return v != null && v.isReady && v.isPlaying && !v.isBuffering;
    });
    await _wait(1500);
    log('open default=$isDefault');
    e2e('system ${_systemState(_findSystemPage()!)}');
    for (var i = 0; i < 2; i++) {
      // The bars hide by themselves.
      if (_button('返回') == null) {
        await _tap(view().center(Offset.zero));
        await _wait(600);
      }
      final button = _button('竖屏') ?? _button('横屏');
      if (button == null) {
        e2e('NO ROTATE BUTTON');
        break;
      }
      await _tap(button.center);
      await _wait(3000);
      if (_button('返回') == null) await _tap(view().center(Offset.zero));
      await _wait(600);
      log('rotated $i');
      await _wait(2500);
    }
    if (_button('返回') == null) {
      await _tap(view().center(Offset.zero));
      await _wait(600);
    }
    await _tap(_button('返回')!.center);
    final isClosed = await _until(() => _findSystemPage() == null, 15);
    await _wait(4000);
    e2e('BACK closed=$isClosed screen=${view()} $_short');
  }
  Get.until((route) => route.isFirst);
  await _wait(2000);
  e2e('=== DONE');
}

Future<void> _renewal() async {
  await _wait(4000);
  _logErrors();
  await GStorage.setting.put(SettingBoxKey.autoPlayEnable, true);
  var hot = await VideoHttp.hotVideoList(pn: 1, ps: 20);
  for (var i = 0; i < 20 && hot is! Success; i++) {
    await _wait(3000);
    hot = await VideoHttp.hotVideoList(pn: 1, ps: 20);
  }
  final list = ((hot as Success).response as List)
      .where((e) => (e.duration as int) > 300 && e.redirectUrl == null)
      .toList();
  await GStorage.setting.put(SettingBoxKey.preferSystemPlayer, true);
  await _open(list[0]);
  final pl = PlPlayerController.instance!;
  await pl.seekTo(const Duration(milliseconds: 123400));
  await _wait(3000);
  await _until(() => _isShown);
  e2e('before $_short');
  unawaited(pl.triggerFullScreen());
  bool isPlaying() {
    final v = _findSystemPage()?.player.state.value;
    return v != null && v.isReady && v.isPlaying && !v.isBuffering;
  }

  await _until(isPlaying);
  await _wait(1000);
  final s = _findSystemPage()!;
  e2e('system ${_systemState(s)}');
  for (final seconds in [203, 151]) {
    await s.player.seek(Duration(seconds: seconds));
    await _wait(4000);
    final position = s.player.position.value;
    e2e('at ${_systemState(s)}');
    unawaited(
      s.player.open(
        video: const DashTrack(
          url: 'https://upos-sz-mirrorcosov.bilivideo.com/none.m4s',
          codecs: 'avc1.640032',
          bandwidth: 1,
          initEnd: 10,
          indexEnd: 20,
        ),
        audio: null,
        position: position,
      ),
    );
    await _until(() => !isPlaying());
    final isBack = await _until(isPlaying);
    e2e('renewed=$isBack from ${position.inMilliseconds} ${_systemState(s)}');
    await _wait(3000);
    e2e('3 s later ${_systemState(s)}');
  }
  await Navigator.of(s.context).maybePop();
  await _wait(4000);
  e2e('back $_short');
  Get.until((route) => route.isFirst);
  await _wait(2000);
  final live = await LiveHttp.liveFeedIndex(pn: 1);
  final room = ((live as Success).response.cardList as List)
      .map((e) => e.cardData?.smallCardV1?.roomid)
      .whereType<int>()
      .first;
  PageUtils.toLiveRoom(room);
  await _wait(2000);
  await _until(() => _isShown);
  await _wait(8000);
  await _switch('live', PlPlayerController.instance!.refreshPlayer);
  await _wait(8000);
  Get.back();
  await _wait(1500);
  await _logStats();
  e2e('=== DONE');
}

Future<void> _logStats() async {
  final sessions = await PlayStats.instance.read();
  for (final e in sessions) {
    e2e('STATS ${jsonEncode(e)}');
  }
  for (final MapEntry(:key, :value) in PlaySummary.byKind(sessions).entries) {
    e2e('SUMMARY ${key.label}: ${value.describe().join('; ')}');
  }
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
  while (watch.elapsedMilliseconds < 45000) {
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
  e2e('$_state ${await _kernel(PlPlayerController.instance!.videoPlayerController!)}');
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

Future<void> _away(String title, String Function() state) async {
  e2e('$title ${state()}');
  e2e('=== BACKGROUND $title');
  final watch = Stopwatch()..start();
  var left = false;
  while (watch.elapsed.inSeconds < 150) {
    await _wait(3000);
    final now = WidgetsBinding.instance.lifecycleState;
    e2e('$now ${state()}');
    if (now != AppLifecycleState.resumed) {
      left = true;
    } else if (left) {
      break;
    }
  }
  await _wait(2000);
  e2e('back, was away $left ${state()}');
}

int _errors = 0;

/// The app has set its own handler by now.
void _logErrors() {
  final old = FlutterError.onError;
  FlutterError.onError = (details) {
    if (++_errors <= 12) {
      final stack = details.stack
          .toString()
          .split('\n')
          .where((e) => e.trim().isNotEmpty)
          .take(45)
          .join(' | ');
      e2e(
        'FLUTTER ERROR $_errors ${details.context} '
        '${details.exceptionAsString().replaceAll('\n', ' ')} STACK $stack',
      );
    }
    old?.call(details);
  };
}

/// Joins live rooms again and again, to see whether the picture is ever missing.
// ignore: unused_element
Future<void> _liveRooms() async {
  await _wait(4000);
  _logErrors();
  await GStorage.setting.put(SettingBoxKey.audioNormalization, '2');
  await GStorage.setting.put(SettingBoxKey.autoPlayEnable, true);
  final hot = await VideoHttp.hotVideoList(pn: 1, ps: 20);
  final list = (hot as Success).response as List;
  final live = await LiveHttp.liveFeedIndex(pn: 1);
  final rooms = [
    1819685091,
    15006768,
    ...?(live as Success).response.cardList
        ?.map((e) => e.cardData?.smallCardV1?.roomid)
        .whereType<int>()
        .take(6),
  ];
  for (var i = 0; i < 14; i++) {
    final room = rooms[(i ~/ 3) % rooms.length];
    // Like the one time the picture was missing: a video is closed, which makes
    // the one below load again, and that is left before it plays.
    final ms = const [1200, 300, 2000, 700, 1200][i % 5];
    final leaves = i % 4 != 3;
    final kind = '${leaves ? 'left' : 'above'} a page after $ms ms';
    unawaited(
      PageUtils.toVideoPage(bvid: list[i % 20].bvid, cid: list[i % 20].cid),
    );
    {
      await _wait(3000);
      final top = list[(i + 1) % 20];
      unawaited(PageUtils.toVideoPage(bvid: top.bvid, cid: top.cid));
      await _wait(4000);
      Get.back();
    }
    await _wait(ms);
    e2e('below $_state');
    if (leaves) {
      Get.back();
      await _wait(i.isEven ? 1200 : 2500);
    }
    e2e('--- $i room $room $kind');
    PageUtils.toLiveRoom(room);
    Player? p;
    final watch = Stopwatch()..start();
    int? opened, played;
    while (watch.elapsedMilliseconds < 25000) {
      await _wait(200);
      p = PlPlayerController.instance?.videoPlayerController;
      if (p?.getProperty('path').contains('live-bvc') != true) continue;
      opened ??= watch.elapsedMilliseconds;
      if (p!.state.position.inMilliseconds > 800) {
        played = watch.elapsedMilliseconds;
        break;
      }
    }
    await _wait(1500);
    p = PlPlayerController.instance?.videoPlayerController;
    e2e(
      '${p?.getProperty('vid') == 'no' ? 'NO PICTURE ' : ''}'
      'opened=$opened played=$played $_state '
      'log=${p?.getProperty('log-file').split('/').last} '
      'vo=${p?.getProperty('current-vo')} '
      'configured=${p?.getProperty('vo-configured')} '
      'video=${p?.getProperty('video-codec')} '
      'format=${p?.getProperty('file-format')} '
      'path=${p?.getProperty('path').split('?').first} '
      'tracks=${p?.getProperty('track-list')}',
    );
    Get.back();
    await _wait(1500);
    if (!leaves) {
      e2e('below again $_state');
      Get.back();
      await _wait(1200);
    }
  }
  e2e('=== DONE');
}

Future<void> _run() async {
  await _wait(4000);
  await GStorage.setting.put(SettingBoxKey.audioNormalization, '2');
  await GStorage.setting.put(SettingBoxKey.autoPlayEnable, true);
  await GStorage.setting.put(SettingBoxKey.continuePlayInBackground, true);
  final result = await VideoHttp.hotVideoList(pn: 1, ps: 20);
  if (result is! Success<List>) return e2e('no list: $result');
  final list = (result as Success).response as List;

  e2e('=== VIDEOS');
  await _video('first', list[0]);
  await _video('other', list[1]);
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
    final rooms = response.cardList
        ?.map((e) => e.cardData?.smallCardV1?.roomid)
        .nonNulls
        .take(2);
    for (final room in rooms ?? const <int>[]) {
      e2e('room $room');
      PageUtils.toLiveRoom(room);
      await _wait(3000);
      await _until(() => _isShown);
      await _wait(2000);
      final p = PlPlayerController.instance?.videoPlayerController;
      e2e('$_state ${p == null ? '' : await _kernel(p)}');
      Get.back();
      await _wait(1200);
    }
  } else {
    e2e('no live $live');
  }
  await _video('after live', list[9]);

  await _open(list[10]);
  await _away('mpv', () => _state);
  final c = VideoDetailController.e2e!;
  c.firstVideo = c.data.dash!.video!.firstWhere(
    (e) => e.codecs?.startsWith('av01') == true,
    orElse: () => c.firstVideo,
  );
  e2e(
    'av1 offered: ${c.firstVideo.codecs} supported '
    '${IOSDeviceState.supportsAV1} ${c.systemPlayerSource != null}',
  );
  Get.back();
  await _wait(1500);

  await _open(list[11]);
  unawaited(
    VideoDetailController.e2e!.openSystemPlayer(Get.context!, 'test'),
  );
  await _wait(5000);
  await _until(() {
    final v = _findSystemPage()?.player.state.value;
    return v != null && v.isReady && v.isPlaying;
  });
  await _wait(3000);
  final s = _findSystemPage();
  if (s == null) {
    e2e('no page');
  } else {
    await _away('system', () => _systemState(s));
    e2e('info ${await s.player.info()}');
    await Navigator.of(s.context).maybePop();
    await _wait(2500);
    e2e('back in the other: $_state');
  }
  e2e('=== DONE');
}
