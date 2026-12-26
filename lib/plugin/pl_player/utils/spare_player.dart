import 'dart:async';
import 'dart:io' show Platform;
import 'dart:ui' show AppLifecycleState, Rect;

import 'package:PiliPlus/plugin/pl_player/utils/player_options.dart';
import 'package:PiliPlus/utils/ios/frame_interpolation.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart'
    show WidgetsBinding, WidgetsBindingObserver;
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

/// Keeps one [T] that nobody needs right now, since creating another one takes
/// long. It is only given to those who want it with the same config.
class SpareHolder<C, T> {
  SpareHolder({
    required this.create,
    required this.recycle,
    required this.destroy,
    this.maxIdle = const Duration(minutes: 3),
    bool Function()? canDestroy,
  }) : _canDestroy = canDestroy ?? (() => true);

  final Future<T> Function(C config) create;

  /// Makes it like new, returns whether that was possible.
  final Future<bool> Function(T value) recycle;
  final void Function(T value) destroy;
  final Duration maxIdle;
  final bool Function() _canDestroy;

  C? _config;
  Future<T?>? _spare;
  Timer? _timer;
  bool _isExpired = false;

  /// Creates one that will be needed soon, unless there is one already.
  void prepare(C config) {
    if (_spare != null && _config == config) return;
    clear();
    _keep(config, () async {
      try {
        return await create(config);
      } catch (e) {
        // [take] tries again, and tells what is wrong.
        if (kDebugMode) debugPrint('SpareHolder: $e');
        return null;
      }
    }());
  }

  Future<T> take(C config) async {
    final spare = _spare;
    if (spare != null && _config == config) {
      _forget();
      if (await spare case final value?) return value;
    } else {
      clear();
    }
    return create(config);
  }

  void give(C config, T value) {
    if (_spare != null) {
      destroy(value);
      return;
    }
    _keep(config, () async {
      var isUsable = false;
      try {
        isUsable = await recycle(value);
      } catch (e) {
        if (kDebugMode) debugPrint('SpareHolder: $e');
      }
      if (isUsable) return value;
      destroy(value);
      return null;
    }());
  }

  void clear() {
    final spare = _spare;
    _forget();
    spare?.then((value) {
      if (value != null) destroy(value);
    });
  }

  /// To be called when [_canDestroy] has changed.
  void clearIfExpired() {
    if (_isExpired && _canDestroy()) clear();
  }

  void _keep(C config, Future<T?> spare) {
    _config = config;
    _spare = spare;
    _timer = Timer(maxIdle, () {
      _isExpired = true;
      clearIfExpired();
    });
    spare.then((value) {
      if (value == null && identical(_spare, spare)) _forget();
    });
  }

  void _forget() {
    _timer?.cancel();
    _timer = null;
    _isExpired = false;
    _config = null;
    _spare = null;
  }
}

/// What can't be changed for a player that exists.
typedef PlayerConfig = ({
  String? hwdec,
  String videoSync,
  String autosync,
  String? audioOutput,
});

typedef PlayerWithOutput = ({Player player, VideoController output});

/// The player of the last video is kept for the next one.
class SparePlayer with WidgetsBindingObserver {
  SparePlayer._() {
    if (_isSupported) WidgetsBinding.instance.addObserver(this);
  }

  static final instance = SparePlayer._();

  /// The reset below relies on how the video output of iOS works.
  static final _isSupported = Platform.isIOS;

  late final _holder = SpareHolder<PlayerConfig, PlayerWithOutput>(
    create: _create,
    recycle: _recycle,
    destroy: (value) => value.player.dispose(),
    canDestroy: () => !_isInBackground,
  );

  /// iOS doesn't allow to use the GPU then.
  bool _isInBackground = false;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    switch (state) {
      case .paused:
        _isInBackground = true;
      case .resumed:
        _isInBackground = false;
        _holder.clearIfExpired();
      default:
    }
  }

  @override
  void didHaveMemoryPressure() {
    if (!_isInBackground) _holder.clear();
  }

  void prepare(PlayerConfig config) {
    if (_isSupported) _holder.prepare(config);
  }

  Future<PlayerWithOutput> take(PlayerConfig config) =>
      _isSupported ? _holder.take(config) : _create(config);

  /// [value] must not be used any more.
  void give(PlayerConfig config, PlayerWithOutput value) {
    if (_isSupported) {
      _holder.give(config, value);
    } else {
      value.player.dispose();
    }
  }

  static Future<PlayerWithOutput> _create(PlayerConfig config) async {
    final player = await Player.create(
      configuration: PlayerConfiguration(
        // Gaps in the sound are only warnings.
        logLevel: kDebugMode || Platform.isIOS ? .warn : .error,
        options: {
          ...playerOptions(),
          'video-sync': config.videoSync,
          'ao': ?config.audioOutput,
          if (config.autosync != '0') 'autosync': config.autosync,
        },
      ),
    );

    final output = await VideoController.create(
      player,
      configuration: VideoControllerConfiguration(
        enableHardwareAcceleration: config.hwdec != null,
        androidAttachSurfaceAfterVideoParameters: false,
        hwdec: config.hwdec,
      ),
    );

    if (Platform.isAndroid) {
      // Avoid sizing the surface using mpv's idle window between media loads.
      player.setProperty('force-window', 'no');
    } else if (Platform.isIOS) {
      // The texture always has the aspect ratio of the video, except for the
      // rounding of a limited size, which must not add a black line.
      player.setProperty('keepaspect', 'no');
    }
    return (player: player, output: output);
  }

  /// No video has this size.
  static const _idleSize = 16;

  static Future<bool> _recycle(PlayerWithOutput value) async {
    final (:player, :output) = value;
    await player.pause();
    if (output.rect.value?.isEmpty == false) {
      await FrameInterpolation.setEnabled(player.handle, false);
      // Its texture still has the last frame, which must not be seen when the
      // next video starts. It also takes less memory this way.
      if (!await _shrink(player, output)) return false;
    }
    await player.stop();
    player
      ..setProperty('vid', 'auto')
      ..setProperty('sid', 'auto')
      ..setProperty('af', '')
      ..setProperty('video-rotate', '0');
    await player.command(const ['change-list', 'glsl-shaders', 'clr', '']);
    // Like for a new one: not to be shown until there is a frame.
    output.rect.value = Rect.zero;
    return true;
  }

  /// Changing any option of the video output, here one without effect on iOS,
  /// makes mpv redraw. It has to be a real change: setting the same value, or
  /// another one and then the first again, may go unnoticed.
  static void redraw(Player player) {
    const option = 'hidpi-window-scale';
    player.setProperty(
      option,
      player.getProperty(option) == 'yes' ? 'no' : 'yes',
    );
  }

  static Future<bool> _shrink(Player player, VideoController output) async {
    final done = Completer<bool>();
    void onChanged() {
      if (output.rect.value?.width == _idleSize && !done.isCompleted) {
        done.complete(true);
      }
    }

    output.rect.addListener(onChanged);
    // Nothing is drawn if the video is off, like in the background.
    final timer = Timer(const Duration(milliseconds: 500), () {
      if (!done.isCompleted) done.complete(false);
    });
    try {
      await output.setSize(width: _idleSize, height: _idleSize);
      redraw(player);
      return await done.future;
    } finally {
      timer.cancel();
      output.rect.removeListener(onChanged);
    }
  }
}
