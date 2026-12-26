import 'dart:async';
import 'dart:math' as math;

import 'package:PiliPlus/pages/danmaku/controller.dart';
import 'package:PiliPlus/pages/danmaku/danmaku_model.dart';
import 'package:PiliPlus/pages/danmaku/view.dart' show addDanmakuElems;
import 'package:PiliPlus/plugin/pl_player/controller.dart';
import 'package:PiliPlus/plugin/pl_player/models/play_status.dart';
import 'package:PiliPlus/plugin/pl_player/utils/danmaku_options.dart';
import 'package:PiliPlus/plugin/pl_player/utils/fullscreen.dart';
import 'package:PiliPlus/plugin/system_player/hls_server.dart';
import 'package:PiliPlus/plugin/system_player/system_player.dart';
import 'package:PiliPlus/services/play_stats/play_session.dart';
import 'package:PiliPlus/services/play_stats/play_stats.dart';
import 'package:PiliPlus/services/service_locator.dart';
import 'package:PiliPlus/models/common/video/cdn_type.dart';
import 'package:PiliPlus/utils/duration_utils.dart';
import 'package:PiliPlus/utils/ios/cpu_usage.dart';
import 'package:PiliPlus/utils/ios/device_state.dart';
import 'package:PiliPlus/utils/storage_pref.dart';
import 'package:canvas_danmaku/canvas_danmaku.dart';
import 'package:material_ui/material_ui.dart';

typedef SystemPlayerSource = ({DashTrack video, DashTrack? audio});

/// Plays the current video with the player of the system instead. Closes with
/// the position it was left at.
class SystemPlayerPage extends StatefulWidget {
  const SystemPlayerPage({
    super.key,
    required this.title,
    required this.cid,
    required this.source,
    required this.position,
    required this.playerController,
    this.renew,
    this.isDefault = false,
  });

  final String title;
  final int cid;
  final SystemPlayerSource source;

  /// Finds other addresses if [source] doesn't work any more.
  final Future<SystemPlayerSource?> Function()? renew;

  /// Not opened to compare the players, but instead of the full screen.
  final bool isDefault;
  final Duration position;

  /// Of the page below, for the danmaku settings.
  final PlPlayerController playerController;

  @override
  State<SystemPlayerPage> createState() => SystemPlayerPageState();
}

class SystemPlayerPageState extends State<SystemPlayerPage> {
  final player = SystemPlayer();
  final _opening = Stopwatch()..start();

  /// From opening the page until the sound and picture move.
  Duration? startup;
  final info = ValueNotifier<List<String>>(const []);

  late final _danmaku = PlDanmakuController(
    widget.cid,
    widget.playerController,
    false,
  );
  DanmakuController<DanmakuExtra>? _danmakuController;
  int _lastDanmaku = -1;

  bool _showControls = true;
  late bool _showInfo = !widget.isDefault;
  bool _isLeaving = false;
  Timer? _hideTimer;
  Timer? _infoTimer;
  double? _dragging;
  double _rate = 1;

  static const _maxRenewals = 3;

  /// Loading for that long without going on isn't going to end.
  static const _maxLoading = Duration(seconds: 10);
  int _renewals = 0;
  bool _isRenewing = false;
  Timer? _loadingTimer;

  PlaySession? _session;
  final _cpu = CpuMeter();
  Timer? _statsTimer;
  int _lastSecond = 0;

  @override
  void initState() {
    super.initState();
    final video = widget.source.video;
    if ((video.width ?? 16) >= (video.height ?? 9)) {
      landscapeLeftMode();
    }
    hideSystemBar();
    // Buttons of the headset or the lock screen still belong to that one.
    widget.playerController.addStatusLister(_onOtherPlayer);
    player.position.addListener(_onPosition);
    player.state.addListener(_onState);
    _open(widget.source, widget.position);
    _takeRemoteControl();
    if (Pref.enablePlayStats) {
      _session = PlaySession(.system)
        ..media['codec'] = video.codecs.split('.').first
        ..media['fps'] = video.frameRate ?? 0
        ..hosts.add(CDNService.shortNameOf(video.url));
      _cpu.start();
      _statsTimer = Timer.periodic(const Duration(seconds: 10), (_) {
        _sample();
      });
    }
    _infoTimer = Timer.periodic(const Duration(seconds: 2), (_) => _readInfo());
    _scheduleHide();
  }

  @override
  void dispose() {
    widget.playerController.removeStatusLister(_onOtherPlayer);
    _releaseRemoteControl();
    _loadingTimer?.cancel();
    _statsTimer?.cancel();
    if (_session case final session?) {
      session.onPlaying(false);
      PlayStats.instance.add(session);
    }
    _hideTimer?.cancel();
    _infoTimer?.cancel();
    _danmaku.dispose();
    player.dispose();
    info.dispose();
    super.dispose();
  }

  void _onOtherPlayer(PlayerStatus status) {
    if (status.isPlaying && !_isLeaving) {
      widget.playerController.pause(isInterrupt: true);
    }
  }

  void _open(SystemPlayerSource source, Duration position) => player.open(
    video: source.video,
    audio: source.audio,
    position: position,
    rate: _rate,
    autoPip: widget.playerController.autoPiP,
  );

  /// The headset, the lock screen and calls control this one.
  void _takeRemoteControl() {
    videoPlayerServiceHandler
      ?..isPlaying = (() => player.state.value.isPlaying)
      ..onPlay = player.play
      ..onPause = player.pause
      ..onSeek = _seek;
  }

  void _releaseRemoteControl() {
    videoPlayerServiceHandler
      ?..isPlaying = null
      ..onPlay = null
      ..onPause = null
      ..onSeek = null;
  }

  /// Goes on with other addresses, if there are any.
  Future<void> _renew() async {
    final renew = widget.renew;
    if (renew == null || _isRenewing || _renewals >= _maxRenewals) return;
    _isRenewing = true;
    _renewals++;
    _session?.onEvent('switch.reopen');
    setState(() {});
    try {
      final position = player.position.value;
      final source = await renew();
      if (!mounted || source == null) return;
      _session?.hosts.add(CDNService.shortNameOf(source.video.url));
      _open(source, position);
    } finally {
      _isRenewing = false;
      if (mounted) setState(() {});
    }
  }

  Future<void> _sample() async {
    final session = _session;
    if (session == null || !player.state.value.isPlaying) return;
    final cpu = _cpu.read();
    final (values, status) = await (
      player.info(),
      IOSDeviceState.playbackStatus(),
    ).wait;
    session
      ..onSample(
        cpu: cpu,
        buffered: (values?['buffered'] as num?)?.toDouble(),
        dropped: values?['dropped'] as int?,
        thermal: IOSDeviceState.thermal.index,
      )
      ..onBattery(
        status == null || status['charging'] == true
            ? null
            : status['battery'] as int?,
      );
    if (values != null) {
      session.media['size'] = '${values['width']}x${values['height']}';
    }
  }

  void _onState() {
    final state = player.state.value;
    final isLoading = state.isBuffering && (state.isPlaying || !state.isReady);
    _session
      ?..onPlaying(state.isPlaying)
      ..onLoading(isLoading && state.isReady);
    if (!isLoading || state.error != null) {
      _loadingTimer?.cancel();
      _loadingTimer = null;
    } else {
      _loadingTimer ??= Timer(_maxLoading, () {
        _loadingTimer = null;
        _renew();
      });
    }
    if (state.error != null) _renew();
    if (state.isEnded && widget.isDefault) {
      // The page below decides what comes next.
      _leave();
      return;
    }
    videoPlayerServiceHandler?.onUpdateState(
      state.isPlaying ? .playing : .paused,
      isLoading,
      false,
      position: player.position.value,
      speed: _rate,
    );
    if (state.isPlaying && !state.isBuffering) {
      _danmakuController?.resume();
    } else {
      _danmakuController?.pause();
    }
  }

  void _onPosition() {
    final position = player.position.value;
    if (startup == null && position > widget.position) {
      startup = _opening.elapsed;
      _session?.onStarted();
    }
    if (position.inSeconds != _lastSecond) {
      _lastSecond = position.inSeconds;
      // It may break off again much later.
      if (_lastSecond % 60 == 0) _renewals = 0;
      widget.playerController.makeHeartBeat(_lastSecond, isManual: true);
    }
    final controller = _danmakuController;
    final ms = position.inMilliseconds ~/ 100 * 100;
    if (controller == null ||
        ms == _lastDanmaku ||
        !widget.playerController.enableShowDanmaku.value ||
        !player.state.value.isPlaying) {
      return;
    }
    _lastDanmaku = ms;
    if (_danmaku.getCurrentDanmaku(ms) case final elems?) {
      addDanmakuElems(controller, elems, widget.playerController);
    }
  }

  Future<void> _readInfo() async {
    if (!_showInfo) return;
    final (values, cpu) = await (player.info(), measureCpuUsage()).wait;
    if (!mounted) return;
    info.value = [
      '系统播放器',
      if (values != null) ...[
        '画面：${values['width']}x${values['height']}，'
            '编码 ${values['codec'] ?? '未知'}',
        '已缓冲 ${(values['buffered'] as num? ?? 0).round()} 秒，'
            '卡顿 ${values['stalls'] ?? 0} 次，丢帧 ${values['dropped'] ?? 0}',
      ],
      if (startup case final startup?) '打开用时：${startup.inMilliseconds} 毫秒',
      if (cpu != null) '处理器占用：${cpu.round()}%（单核为100%）',
      '温度：${IOSDeviceState.thermal.desc}',
    ];
  }

  void _scheduleHide() {
    _hideTimer?.cancel();
    _hideTimer = Timer(const Duration(seconds: 4), () {
      if (mounted && _dragging == null && player.state.value.isPlaying) {
        setState(() => _showControls = false);
      }
    });
  }

  void _toggleControls() {
    setState(() => _showControls = !_showControls);
    if (_showControls) _scheduleHide();
  }

  Future<void> _seek(Duration position) {
    _danmakuController?.clear();
    _session?.onSeek();
    return player.seek(position);
  }

  void _setRate(double rate) {
    setState(() => _rate = rate);
    player.setRate(rate);
    _danmakuController?.updateOption(
      DanmakuOptions.get(notFullscreen: false, speed: rate),
    );
  }

  void _leave() {
    if (_isLeaving) return;
    _isLeaving = true;
    final controller = widget.playerController;
    if (!controller.isFullScreen.value) {
      if (!controller.removeSafeArea) showSystemBar();
      controller.horizontalScreen ? fullMode() : portraitUpMode();
    }
    Navigator.of(context).pop(player.position.value);
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _leave();
      },
      child: Theme(
        data: ThemeData.dark(),
        child: Scaffold(
          backgroundColor: Colors.black,
          body: Stack(
            fit: .expand,
            children: [
              const UiKitView(
                viewType: SystemPlayer.viewType,
                hitTestBehavior: .transparent,
              ),
              IgnorePointer(
                child: DanmakuScreen<DanmakuExtra>(
                  createdController: (e) => _danmakuController = e,
                  option: DanmakuOptions.get(notFullscreen: false),
                ),
              ),
              GestureDetector(
                behavior: .opaque,
                onTap: _toggleControls,
                onDoubleTap: _playOrPause,
              ),
              if (_showInfo)
                Positioned(
                  left: 0,
                  top: 48,
                  child: SafeArea(
                    child: IgnorePointer(child: _buildInfo()),
                  ),
                ),
              Center(child: _buildState()),
              if (_showControls) ...[
                Align(alignment: .topCenter, child: _buildTop()),
                Align(alignment: .bottomCenter, child: _buildBottom()),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildInfo() => Container(
    margin: const .only(left: 12),
    padding: const .symmetric(horizontal: 8, vertical: 6),
    decoration: const BoxDecoration(
      color: Colors.black54,
      borderRadius: .all(.circular(6)),
    ),
    child: ValueListenableBuilder(
      valueListenable: info,
      builder: (_, lines, _) => Text(
        lines.isEmpty ? '系统播放器' : lines.join('\n'),
        style: const TextStyle(fontSize: 11, color: Colors.white),
      ),
    ),
  );

  Widget _buildState() => ValueListenableBuilder(
    valueListenable: player.state,
    builder: (_, state, _) {
      if (state.error case final error? when !_isRenewing) {
        return Padding(
          padding: const .all(32),
          child: SelectableText('系统播放器放不了这个视频\n$error', textAlign: .center),
        );
      }
      if (_isRenewing ||
          state.isBuffering && (state.isPlaying || !state.isReady)) {
        return const IgnorePointer(child: CircularProgressIndicator());
      }
      return const SizedBox.shrink();
    },
  );

  Widget _buildTop() => ColoredBox(
    color: Colors.black38,
    child: SafeArea(
      bottom: false,
      child: Row(
        children: [
          IconButton(
            tooltip: '返回',
            onPressed: _leave,
            icon: const Icon(Icons.arrow_back, color: Colors.white),
          ),
          Expanded(
            child: Text(
              widget.title,
              maxLines: 1,
              overflow: .ellipsis,
              style: const TextStyle(color: Colors.white),
            ),
          ),
          PopupMenuButton<double>(
            tooltip: '倍速',
            initialValue: _rate,
            onSelected: _setRate,
            itemBuilder: (_) => [
              for (final rate in const [0.5, 0.75, 1.0, 1.25, 1.5, 2.0])
                PopupMenuItem(value: rate, child: Text('${rate}x')),
            ],
            child: Padding(
              padding: const .all(12),
              child: Text(
                '${_rate}x',
                style: const TextStyle(color: Colors.white),
              ),
            ),
          ),
          IconButton(
            tooltip: '画中画',
            onPressed: player.togglePip,
            icon: const Icon(Icons.picture_in_picture_alt, color: Colors.white),
          ),
          IconButton(
            tooltip: '播放数据',
            onPressed: () => setState(() => _showInfo = !_showInfo),
            icon: Icon(
              _showInfo ? Icons.info : Icons.info_outline,
              color: Colors.white,
            ),
          ),
        ],
      ),
    ),
  );

  Widget _buildBottom() => ColoredBox(
    color: Colors.black38,
    child: SafeArea(
      top: false,
      child: ListenableBuilder(
        listenable: Listenable.merge([player.position, player.state]),
        builder: (_, _) {
          final state = player.state.value;
          final total = state.duration.inMilliseconds.toDouble();
          final position = math.min(
            _dragging ?? player.position.value.inMilliseconds.toDouble(),
            total,
          );
          String format(double ms) => DurationUtils.formatDuration(
            ms ~/ Duration.millisecondsPerSecond,
          );
          return Row(
            children: [
              IconButton(
                tooltip: state.isPlaying ? '暂停' : '播放',
                onPressed: _playOrPause,
                icon: Icon(
                  state.isPlaying ? Icons.pause : Icons.play_arrow,
                  color: Colors.white,
                ),
              ),
              Text(
                '${format(position)} / ${format(total)}',
                style: const TextStyle(fontSize: 12, color: Colors.white),
              ),
              Expanded(
                child: Slider(
                  max: math.max(total, 1),
                  value: position,
                  onChanged: total == 0
                      ? null
                      : (value) => setState(() => _dragging = value),
                  onChangeEnd: (value) {
                    _seek(Duration(milliseconds: value.round()));
                    setState(() => _dragging = null);
                    _scheduleHide();
                  },
                ),
              ),
            ],
          );
        },
      ),
    ),
  );

  void _playOrPause() {
    if (player.state.value.isPlaying) {
      player.pause();
    } else {
      player.play();
    }
    _scheduleHide();
  }
}
