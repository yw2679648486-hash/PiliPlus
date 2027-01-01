import 'dart:async';
import 'dart:io' show Platform, ProcessInfo;

import 'package:PiliPlus/models/common/video/cdn_type.dart';
import 'package:PiliPlus/services/play_stats/play_session.dart';
import 'package:PiliPlus/services/play_stats/play_stats.dart';
import 'package:PiliPlus/utils/connectivity_utils.dart';
import 'package:PiliPlus/utils/ios/cpu_usage.dart';
import 'package:PiliPlus/utils/ios/device_state.dart';
import 'package:PiliPlus/utils/ios/frame_interpolation.dart';
import 'package:PiliPlus/utils/storage_pref.dart';
import 'package:flutter/widgets.dart';
import 'package:media_kit/media_kit.dart';

/// Watches a player for [PlayStats].
///
/// It listens to what the player tells anyway, and only looks at the rest every
/// [_interval].
class PlayRecorder with WidgetsBindingObserver {
  static const _interval = Duration(seconds: 10);

  /// It changes slowly, and is only known in steps.
  static const _batteryEvery = 6;

  PlaySession? _session;
  PlaySession? get session => _session;
  NativePlayer? _player;
  List<StreamSubscription>? _subscriptions;
  Timer? _timer;
  int _ticks = 0;
  final _cpu = CpuMeter();
  Map<String, Object> Function()? _describe;

  /// Closing a stream somewhere in the middle causes errors that mean nothing.
  static const _closing = Duration(milliseconds: 1500);
  Stopwatch? _sinceSwitch;

  /// [describe] tells about settings that matter for the device.
  void begin(
    PlayKind kind, {
    Iterable<String?> urls = const [],
    bool autoplay = true,
    Map<String, Object> Function()? describe,
  }) {
    end();
    if (!Platform.isIOS || !Pref.enablePlayStats) return;
    final session = _session = PlaySession(kind)..measuresStartup = autoplay;
    _describe = describe;
    WidgetsBinding.instance.addObserver(this);
    setSource(urls);
    ConnectivityUtils.isWiFi.then((isWiFi) {
      session.media['network'] = isWiFi ? 'wifi' : 'cellular';
    });
    if (_player case final player?) attach(player);
  }

  /// Another server is used from now on.
  void setSource(Iterable<String?> urls) {
    _session?.hosts.addAll([
      for (final url in urls)
        if (url != null && url.startsWith('http')) CDNService.shortNameOf(url),
    ]);
  }

  /// Another player has taken over with [urls], and the last one is closed.
  void onSwitched(Iterable<String?> urls) {
    _sinceSwitch = Stopwatch()..start();
    setSource(urls);
  }

  bool _isFromClosing(String prefix) {
    final watch = _sinceSwitch;
    if (watch == null || !prefix.startsWith('ffmpeg')) return false;
    if (watch.elapsed < _closing) return true;
    _sinceSwitch = null;
    return false;
  }

  void attach(NativePlayer player) {
    detach();
    _player = player;
    final session = _session;
    if (session == null) return;
    final stream = player.stream;
    if (player.state.playing) _onPlaying(true);
    var isOpened = false;
    Duration? start;
    _subscriptions = [
      stream.playing.listen(_onPlaying),
      stream.buffering.listen(
        (isLoading) => session.onLoading(
          isLoading,
          buffered: isLoading && session.startupMs != null
              ? _buffered(player)
              : null,
        ),
      ),
      stream.log.listen((log) {
        // All players tell about ffmpeg in the same place.
        if (_isFromClosing(log.prefix)) return;
        session.onLog(log.prefix, log.text, () => _buffered(player));
      }),
      if (session.startupMs == null)
        stream.position.listen((position) {
          if (session.startupMs != null) return;
          if (position <= Duration.zero) {
            // The end of the last one.
            isOpened = true;
            start = null;
          } else if (isOpened) {
            // The first one is where it is going to start.
            start ??= position;
            if (position != start) session.onStarted();
          }
        }),
    ];
  }

  void detach() {
    _subscriptions?.forEach((e) => e.cancel());
    _subscriptions = null;
    _player = null;
  }

  void end() {
    final session = _session;
    if (session == null) return;
    _timer?.cancel();
    _timer = null;
    WidgetsBinding.instance.removeObserver(this);
    _readMedia();
    session.onPlaying(false);
    _session = null;
    PlayStats.instance.add(session);
  }

  static double? _buffered(NativePlayer player) =>
      double.tryParse(player.getProperty('demuxer-cache-duration'));

  void _onPlaying(bool isPlaying) {
    final session = _session;
    if (session == null) return;
    session.onPlaying(isPlaying);
    if (!isPlaying) {
      _timer?.cancel();
      _timer = null;
      session.onSamplingPaused();
    } else if (_timer == null) {
      _cpu.start();
      _ticks = 0;
      _timer = Timer.periodic(_interval, (_) => _sample());
    }
  }

  void _sample() {
    final session = _session, player = _player;
    if (session == null || player == null) return;
    int read(String name) => int.tryParse(player.getProperty(name)) ?? 0;
    session.onSample(
      cpu: _cpu.read(),
      buffered: _buffered(player),
      memoryMB: ProcessInfo.currentRss >> 20,
      thermal: IOSDeviceState.thermal.index,
      dropped: read('decoder-frame-drop-count') + read('frame-drop-count'),
    );
    if (Platform.isIOS) {
      FrameInterpolation.info(player.handle).then((info) {
        if (FrameInterpolation.evenness(info) case final values?) {
          session.onEvenness(
            unpaced: values.unpaced,
            paced: values.paced,
            irregular: values.irregular,
          );
        }
      });
    }
    if (_ticks++ % _batteryEvery == 0) {
      if (_ticks == 1) _readMedia();
      IOSDeviceState.playbackStatus().then((status) {
        if (status == null) return;
        session.onBattery(
          status['charging'] == true ? null : status['battery'] as int?,
        );
        session.media.addAll({
          for (final key in const ['route', 'sampleRate'])
            if (status[key] case final Object value) key: value,
        });
      });
    }
  }

  void _readMedia() {
    final session = _session, player = _player;
    if (session == null || player == null) return;
    final state = player.state;
    void set(String key, String property) {
      final value = player.getProperty(property);
      if (value.isNotEmpty) session.media[key] = value;
    }

    if (state.width > 0) {
      session.media['size'] = '${state.width}x${state.height}';
    }
    set('codec', 'video-format');
    set('decoder', 'hwdec-current');
    set('fps', 'container-fps');
    set('audio', 'audio-codec-name');
    set('output', 'current-ao');
    if (state.rate != 1) session.media['speed'] = state.rate;
    if (_describe case final describe?) session.media.addAll(describe());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final session = _session;
    if (session == null) return;
    switch (state) {
      case .paused:
        session.onBackground(true);
        PlayStats.instance.checkpoint(session);
      case .resumed:
        session.onBackground(false);
      default:
    }
  }
}
