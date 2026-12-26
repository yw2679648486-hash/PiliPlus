import 'dart:async' show StreamSubscription, Timer;
import 'dart:convert' show ascii, utf8;
import 'dart:io' show Platform;
import 'dart:math' show max, min;
import 'dart:ui' as ui;

import 'package:PiliPlus/e2e_log.dart';
import 'package:PiliPlus/http/browser_ua.dart';
import 'package:PiliPlus/http/constants.dart';
import 'package:PiliPlus/http/loading_state.dart';
import 'package:PiliPlus/http/video.dart';
import 'package:PiliPlus/models/common/account_type.dart';
import 'package:PiliPlus/models/common/audio_normalization.dart';
import 'package:PiliPlus/models/common/super_resolution_type.dart';
import 'package:PiliPlus/models/common/video/video_type.dart';
import 'package:PiliPlus/models/user/danmaku_rule.dart';
import 'package:PiliPlus/models/video/play/url.dart';
import 'package:PiliPlus/models_new/video/video_shot/data.dart';
import 'package:PiliPlus/pages/danmaku/danmaku_model.dart';
import 'package:PiliPlus/pages/sponsor_block/block_mixin.dart';
import 'package:PiliPlus/plugin/pl_player/models/data_source.dart';
import 'package:PiliPlus/plugin/pl_player/models/data_status.dart';
import 'package:PiliPlus/plugin/pl_player/models/double_tap_type.dart';
import 'package:PiliPlus/plugin/pl_player/models/duration.dart';
import 'package:PiliPlus/plugin/pl_player/models/fullscreen_mode.dart';
import 'package:PiliPlus/plugin/pl_player/models/heart_beat_type.dart';
import 'package:PiliPlus/plugin/pl_player/models/play_repeat.dart';
import 'package:PiliPlus/plugin/pl_player/models/play_status.dart';
import 'package:PiliPlus/plugin/pl_player/models/video_fit_type.dart';
import 'package:PiliPlus/plugin/pl_player/utils/danmaku_options.dart';
import 'package:PiliPlus/plugin/pl_player/utils/fullscreen.dart';
import 'package:PiliPlus/plugin/pl_player/utils/missing_video_detector.dart';
import 'package:PiliPlus/plugin/pl_player/utils/render_size.dart';
import 'package:PiliPlus/plugin/pl_player/utils/source_handover.dart';
import 'package:PiliPlus/plugin/pl_player/utils/spare_player.dart';
import 'package:PiliPlus/plugin/pl_player/widgets/screenshot_layout.dart';
import 'package:PiliPlus/services/play_stats/play_recorder.dart';
import 'package:PiliPlus/services/service_locator.dart';
import 'package:PiliPlus/utils/accounts.dart';
import 'package:PiliPlus/utils/android/android_helper.dart';
import 'package:PiliPlus/utils/android/bindings.g.dart';
import 'package:PiliPlus/utils/asset_utils.dart';
import 'package:PiliPlus/utils/desktop/window_controller.dart';
import 'package:PiliPlus/utils/device_utils.dart';
import 'package:PiliPlus/utils/duration_utils.dart';
import 'package:PiliPlus/utils/extension/box_ext.dart';
import 'package:PiliPlus/utils/extension/native_geometry_ext.dart';
import 'package:PiliPlus/utils/extension/num_ext.dart';
import 'package:PiliPlus/utils/feed_back.dart';
import 'package:PiliPlus/utils/cdn/stall_detector.dart';
import 'package:PiliPlus/utils/global_data.dart';
import 'package:PiliPlus/utils/image_utils.dart';
import 'package:PiliPlus/utils/ios/device_state.dart';
import 'package:PiliPlus/utils/ios/frame_interpolation.dart';
import 'package:PiliPlus/utils/ios/hwdec_recovery.dart';
import 'package:PiliPlus/utils/ios/pip_helper.dart';
import 'package:PiliPlus/utils/page_utils.dart';
import 'package:PiliPlus/utils/path_utils.dart';
import 'package:PiliPlus/utils/platform_utils.dart';
import 'package:PiliPlus/utils/storage.dart';
import 'package:PiliPlus/utils/storage_key.dart';
import 'package:PiliPlus/utils/storage_pref.dart';
import 'package:PiliPlus/utils/utils.dart';
import 'package:PiliPlus/utils/video_utils.dart';
import 'package:archive/archive.dart' show getCrc32;
import 'package:canvas_danmaku/canvas_danmaku.dart';
import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter/services.dart'
    show DeviceOrientation, HapticFeedback, KeyDownEvent;
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:flutter_volume_controller/flutter_volume_controller.dart';
import 'package:get/get.dart';
import 'package:hive_ce/hive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:native_device_orientation/native_device_orientation.dart';
import 'package:nativeapi/nativeapi.dart' as nativeapi show Size, Rectangle;
import 'package:path/path.dart' as path;
import 'package:screen_brightness_platform_interface/screen_brightness_platform_interface.dart';
import 'package:wakelock_plus/wakelock_plus.dart';
import 'package:window_manager/window_manager.dart';

typedef PlayCallback = Future<void>? Function();
typedef PlayOwner = ({String tag, Type? type});

class PlPlayerController with BlockConfigMixin, AudioNormalizationMixin {
  Player? _videoPlayerController;
  VideoController? _videoController;

  static PlPlayerController? _instance;

  PlayerStatus playerStatus = .paused;

  final Rx<DataStatus> dataStatus = Rx(.none);

  Duration? seekToPos;
  bool hasToasted = false;
  final RxBool isSeeking = false.obs;

  final RxInt position = RxInt(0);
  final RxInt seekPosition = RxInt(0);
  int get progress =>
      isSeeking.value && hoverDx == null ? seekPosition.value : position.value;

  int get positionInMilliseconds =>
      videoPlayerController?.state.position.inMilliseconds ?? 0;

  final RxInt buffered = RxInt(0);

  final RxInt duration = RxInt(0);

  int durationInMilliseconds = 0;

  void updateDuration(Duration value) {
    duration.value = value.inSeconds;
    durationInMilliseconds = value.inMilliseconds;
  }

  int _playerCount = 0;

  late double lastPlaybackSpeed = 1.0;
  final RxDouble _playbackSpeed = Pref.playSpeedDefault.obs;
  late final RxDouble _longPressSpeed = Pref.longPressSpeedDefault.obs;

  final RxDouble volume = RxDouble(
    PlatformUtils.isDesktop ? Pref.desktopVolume : 1.0,
  );
  final setSystemBrightness = Pref.setSystemBrightness;

  final RxDouble brightness = (-1.0).obs;

  final RxBool showControls = false.obs;

  final RxBool showBrightnessStatus = false.obs;

  final RxBool longPressStatus = false.obs;

  final RxBool controlsLock = false.obs;

  final RxBool isFullScreen = false.obs;
  bool isLive = false;

  bool _isVertical = false;

  final Rx<VideoFitType> videoFit = Rx(.contain);

  late final RxBool continuePlayInBackground =
      Pref.continuePlayInBackground.obs;

  bool _autoPlay = false;

  // 记录历史记录
  int? _aid;
  String? _bvid;
  int? cid;
  int? _epid;
  int? _seasonId;
  int? _pgcType;
  VideoType _videoType = VideoType.ugc;
  int _heartDuration = 0;
  int? width;
  int? height;

  static bool get shouldTryLook =>
      !Accounts.get(AccountType.video).isLogin && Pref.p1080;
  late final tryLook = shouldTryLook;

  late DataSource dataSource;

  Timer? _timer;

  Box setting = GStorage.setting;

  // final Durations durations;

  String get bvid => _bvid!;

  /// 视频播放速度
  double get playbackSpeed => _playbackSpeed.value;

  // 长按倍速
  double get longPressSpeed => _longPressSpeed.value;

  /// [videoPlayerController] instance of Player
  Player? get videoPlayerController => _videoPlayerController;

  /// [videoController] instance of Player
  VideoController? get videoController => _videoController;

  bool isMuted = false;

  /// 听视频
  late final RxBool onlyPlayAudio = false.obs;

  /// 镜像
  late final RxBool flipX = false.obs;

  late final RxBool flipY = false.obs;

  final RxBool isBuffering = true.obs;

  /// 全屏方向
  // ignore: unnecessary_getters_setters
  bool get isVertical => _isVertical;

  set isVertical(bool value) {
    _isVertical = value;
  }

  /// 弹幕开关
  late final RxBool enableShowDanmaku = Pref.enableShowDanmaku.obs;
  late final RxBool enableShowLiveDanmaku = Pref.enableShowLiveDanmaku.obs;
  RxBool get enableShowDanmakuAdaptive =>
      isLive ? enableShowLiveDanmaku : enableShowDanmaku;

  late final bool autoPiP = Pref.autoPiP;
  bool get isPipMode =>
      (Platform.isAndroid && AndroidHelper.isPipMode) ||
      (PlatformUtils.isDesktop && isDesktopPip);
  late bool isDesktopPip = false;
  late nativeapi.Rectangle _lastWindowBounds;
  static nativeapi.Rectangle? _lastPipBounds;

  nativeapi.Rectangle _adjustPipBounds(
    nativeapi.Rectangle lastRect,
    nativeapi.Size size,
    double aspectRatio,
  ) {
    final lastSize = lastRect.size;
    final lastOrientation = lastSize.orientation;
    final orientation = size.orientation;

    if (lastOrientation != orientation) {
      final double width, height;
      switch (orientation) {
        case .portrait:
          if (lastSize.width > size.height) {
            height = min(lastSize.width, _lastWindowBounds.size.height);
            width = height * aspectRatio;
          } else {
            height = size.height;
            width = size.width;
          }
        case .landscape:
          if (lastSize.height > size.width) {
            width = lastSize.height;
            height = width / aspectRatio;
          } else {
            height = size.height;
            width = size.width;
          }
      }

      return _lastPipBounds = nativeapi.Rectangle(
        x: lastRect.x,
        y: lastRect.y,
        width: width,
        height: height,
      );
    }
    return _lastPipBounds = nativeapi.Rectangle(
      x: lastRect.x,
      y: lastRect.y,
      width: lastSize.width,
      height: lastSize.width / aspectRatio,
    );
  }

  bool updatePipBounds(Window window) {
    if (isDesktopPip) {
      _lastPipBounds = window.bounds;
      return true;
    }
    return false;
  }

  late final showWindowTitleBar = Pref.showWindowTitleBar;
  late final RxBool isAlwaysOnTop = false.obs;
  void setAlwaysOnTop(bool value, {Window? window}) {
    window ??= WindowController.instance.window;
    if (window == null) return;

    isAlwaysOnTop.value = value;
    window.isAlwaysOnTop = value;
  }

  void exitDesktopPip() {
    final window = WindowController.instance.window;
    if (window == null) return;

    isDesktopPip = false;
    isFullScreen.value = false;
    if (showWindowTitleBar) window.titleBarStyle = .normal;
    window
      ..minimumSize = DeviceUtils.desktopMinSize
      ..bounds = _lastWindowBounds
      ..aspectRatio = 0;
    setAlwaysOnTop(false, window: window);
  }

  void enterDesktopPip() {
    final window = WindowController.instance.window;
    if (window == null) return;

    if (isFullScreen.value) return;

    isDesktopPip = true;
    isFullScreen.value = true;

    _lastWindowBounds = window.bounds;

    if (showWindowTitleBar) window.titleBarStyle = .hidden;

    const shortSide = 280.0;
    const minShortSide = 160.0;
    final nativeapi.Size size;
    final nativeapi.Size minimumSize;
    final state = videoPlayerController!.state;
    int width = state.width;
    int height = state.height;
    if (width == 0) width = this.width ?? 16;
    if (height == 0) height = this.height ?? 9;
    final aspectRatio = width / height;
    if (height > width) {
      size = nativeapi.Size(width: shortSide, height: shortSide / aspectRatio);
      minimumSize = nativeapi.Size(
        width: minShortSide,
        height: minShortSide / aspectRatio,
      );
    } else {
      size = nativeapi.Size(width: shortSide * aspectRatio, height: shortSide);
      minimumSize = nativeapi.Size(
        width: minShortSide * aspectRatio,
        height: minShortSide,
      );
    }

    window.minimumSize = minimumSize;
    setAlwaysOnTop(true, window: window);
    if (_lastPipBounds != null) {
      window.bounds = _adjustPipBounds(_lastPipBounds!, size, aspectRatio);
    } else {
      window.contentSize = size;
    }
    window.aspectRatio = aspectRatio;
  }

  void toggleDesktopPip() {
    if (isDesktopPip) {
      exitDesktopPip();
    } else {
      enterDesktopPip();
    }
  }

  late bool _isAutoEnterPip = false;
  bool get isAutoEnterPip => _isAutoEnterPip;

  static bool get _isCurrVideoPage {
    final routing = Get.routing;
    if (routing.route is! GetPageRoute) {
      return false;
    }
    return _isVideoPage(routing.current);
  }

  static bool _isVideoPage(String routeName) {
    return routeName == '/videoV' || routeName == '/liveRoom';
  }

  void enterPip({bool autoEnter = false}) {
    if (videoPlayerController case NativePlayer(:final state)) {
      if (Platform.isIOS) {
        if (videoController?.id.value case final textureId?) {
          IOSPipHelper.enter(
            textureId,
            width: state.width == 0 ? width : state.width,
            height: state.height == 0 ? height : state.height,
            autoEnter: autoEnter,
            state: _iosPipState(state),
          );
        }
        return;
      }
      PageUtils.enterPip(
        autoEnter: autoEnter,
        width: state.width == 0 ? width : state.width,
        height: state.height == 0 ? height : state.height,
        isLive: isLive,
        isPlaying: playerStatus.isPlaying,
      );
    }
  }

  void _disableAutoEnterPip() {
    if (_isAutoEnterPip) {
      if (Platform.isIOS) {
        IOSPipHelper.disableAutoEnter();
      } else {
        PiliAndroidHelper.disableAutoEnterPip();
      }
    }
  }

  Map<String, Object> _iosPipState(PlayerState state, [Duration? position]) {
    return {
      'isPlaying': playerStatus.isPlaying,
      'isBuffering': isBuffering.value,
      'isLive': isLive,
      'position': (position ?? state.position).inMilliseconds,
      'duration': durationInMilliseconds,
      'speed': state.rate,
    };
  }

  void _updateIOSPip([Duration? position]) {
    if (Platform.isIOS && IOSPipHelper.needsUpdate) {
      if (_videoPlayerController case final player?) {
        IOSPipHelper.update(_iosPipState(player.state, position));
      }
    }
  }

  // 弹幕相关配置
  late final enableTapDm = PlatformUtils.isMobile && Pref.enableTapDm;
  late RuleFilter filters = Pref.danmakuFilterRule;
  // 关联弹幕控制器
  DanmakuController<DanmakuExtra>? danmakuController;
  bool showDanmaku = true;
  Set<int> dmState = <int>{};
  late final mergeDanmaku = Pref.mergeDanmaku;
  late final String midHash = getCrc32(
    ascii.encode(Accounts.main.mid.toString()),
    0,
  ).toRadixString(16);
  late final RxDouble danmakuOpacity = Pref.danmakuOpacity.obs;

  late List<double> speedList = Pref.speedList;
  late bool enableAutoLongPressSpeed = Pref.enableAutoLongPressSpeed;
  late final showControlDuration = Pref.enableLongShowControl
      ? const Duration(seconds: 30)
      : const Duration(seconds: 3);
  // 字幕
  late double subtitleFontScale = Pref.subtitleFontScale;
  late double subtitleFontScaleFS = Pref.subtitleFontScaleFS;
  late int subtitlePaddingH = Pref.subtitlePaddingH;
  int? tmpSubtitlePaddingB;
  late int subtitlePaddingB = Pref.subtitlePaddingB;
  late double subtitleBgOpacity = Pref.subtitleBgOpacity;
  final bool showVipDanmaku = Pref.showVipDanmaku; // loop unswitching
  late double subtitleStrokeWidth = Pref.subtitleStrokeWidth;
  late int subtitleFontWeight = Pref.subtitleFontWeight;

  // settings
  late final showFSActionItem = Pref.showFSActionItem;
  late final enableShrinkVideoSize = Pref.enableShrinkVideoSize;
  late final darkVideoPage = Pref.darkVideoPage;
  late final enableSlideVolumeBrightness = Pref.enableSlideVolumeBrightness;
  late final enableSlideFS = Pref.enableSlideFS;
  late final enableScrollVolume = Pref.enableScrollVolume;
  late final enableDragSubtitle = Pref.enableDragSubtitle;
  late final fastForBackwardInSeconds = Pref.fastForBackwardDuration;
  late final fastForBackwardDuration = Duration(
    seconds: fastForBackwardInSeconds,
  );

  late final horizontalSeasonPanel = Pref.horizontalSeasonPanel;
  late final preInitPlayer = Pref.preInitPlayer;
  late final showRelatedVideo = Pref.showRelatedVideo;
  late final showVideoReply = Pref.showVideoReply;
  late final showBangumiReply = Pref.showBangumiReply;
  late final reverseFromFirst = Pref.reverseFromFirst;
  late final horizontalPreview = Pref.horizontalPreview;
  late final showDmChart = Pref.showDmChart;
  late final showViewPoints = Pref.showViewPoints;
  late final showFsScreenshotBtn = Pref.showFsScreenshotBtn;
  late final showFsLockBtn = Pref.showFsLockBtn;
  late final keyboardControl = Pref.keyboardControl;
  late final uiScale = Pref.uiScale;

  late final bool autoEnterFullScreen = Pref.autoEnterFullScreen;
  late final bool autoExitFullscreen = Pref.autoExitFullscreen;
  late final bool autoPlayEnable = Pref.autoPlayEnable;
  late final bool enableVerticalExpand = Pref.enableVerticalExpand;
  late final bool pipNoDanmaku = Pref.pipNoDanmaku;

  late final bool tempPlayerConf = Pref.tempPlayerConf;

  late int? cacheVideoQa = PlatformUtils.isMobile || Platform.isLinux
      ? null
      : Pref.defaultVideoQa;
  late int cacheAudioQa = Pref.defaultAudioQa;
  bool enableHeart = true;
  late final String? hwdec = Pref.enableHA ? Pref.hardwareDecoding : null;
  IOSHwdecRecovery? _hwdecRecovery;
  AppLifecycleListener? _iosLifecycleListener;

  late final progressType = Pref.btmProgressBehavior;
  late final enableQuickDouble = Pref.enableQuickDouble;
  late final fullScreenGestureReverse = Pref.fullScreenGestureReverse;

  late final isRelative = Pref.useRelativeSlide;
  late final offset = isRelative
      ? Pref.sliderDuration / 100
      : Pref.sliderDuration * 1000;

  num get sliderScale => isRelative ? durationInMilliseconds * offset : offset;

  // 播放顺序相关
  late PlayRepeat playRepeat = Pref.playRepeat;

  TextStyle get subTitleStyle => TextStyle(
    height: 1.5,
    fontSize:
        16 * (isFullScreen.value ? subtitleFontScaleFS : subtitleFontScale),
    letterSpacing: 0.1,
    wordSpacing: 0.1,
    color: Colors.white,
    fontWeight: FontWeight.values[subtitleFontWeight],
    backgroundColor: subtitleBgOpacity == 0
        ? null
        : Colors.black.withValues(alpha: subtitleBgOpacity),
  );

  late final Rx<SubtitleViewConfiguration> subtitleConfig = getSubConfig.obs;

  SubtitleViewConfiguration get getSubConfig {
    final subTitleStyle = this.subTitleStyle;
    return SubtitleViewConfiguration(
      style: subTitleStyle,
      strokeStyle: subtitleBgOpacity == 0
          ? subTitleStyle.copyWith(
              color: null,
              background: null,
              backgroundColor: null,
              foreground: Paint()
                ..color = Colors.black
                ..style = PaintingStyle.stroke
                ..strokeWidth = subtitleStrokeWidth,
            )
          : null,
      padding: EdgeInsets.only(
        left: subtitlePaddingH.toDouble(),
        right: subtitlePaddingH.toDouble(),
        bottom: subtitlePaddingB.toDouble(),
      ),
      textScaleFactor: 1,
    );
  }

  void updateSubtitleStyle() {
    subtitleConfig.value = getSubConfig;
  }

  void onUpdatePadding(EdgeInsets padding) {
    tmpSubtitlePaddingB = null;
    subtitlePaddingB = padding.bottom.round().clamp(0, 200);
    updateSubtitleStyle();
    putSubtitleSettings();
  }

  static PlPlayerController? get instance => _instance;

  static bool instanceExists() {
    return _instance != null;
  }

  static void setPlayCallBack(
    PlayCallback? playCallBack, {
    PlayOwner? playOwner,
  }) {
    _playCallBack = playCallBack;
    _playOwner = playOwner;
  }

  static PlayOwner? _playOwner;
  static PlayOwner? get playOwner => _playOwner;
  static PlayCallback? _playCallBack;

  static Future<void>? playIfExists() {
    return _playCallBack?.call();
  }

  // try to get PlayerStatus
  static PlayerStatus? getPlayerStatusIfExists() {
    return _instance?.playerStatus;
  }

  static Future<void>? pauseIfExists({
    bool notify = true,
    bool isInterrupt = false,
  }) {
    if (_instance?.playerStatus.isPlaying ?? false) {
      return _instance?.pause(notify: notify, isInterrupt: isInterrupt);
    }
    return null;
  }

  static Future<void>? seekToIfExists(Duration position) {
    return _instance?.seekTo(position);
  }

  static double? getVolumeIfExists() {
    return _instance?.volume.value;
  }

  static Future<void>? setVolumeIfExists(
    double volumeNew, {
    bool showIndicator = true,
  }) {
    return _instance?.setVolume(volumeNew, showIndicator: showIndicator);
  }

  Box video = GStorage.video;

  bool visible = true;

  DeviceOrientation? _orientation;
  late final checkIsAutoRotate = Platform.isAndroid && mode != .gravity;
  StreamSubscription<OrientationParams>? _orientationListener;

  void _stopOrientationListener() {
    _orientationListener?.cancel();
    _orientationListener = null;
  }

  void _onOrientationChanged(OrientationParams param) {
    _orientation = param.orientation;
    if (Platform.isIOS && !visible) return;
    if (controlsLock.value) return;
    final orientation = param.orientation;
    final isFullScreen = this.isFullScreen.value;
    if (checkIsAutoRotate &&
        param.isAutoRotate != true &&
        (!isFullScreen ||
            _isVertical ||
            orientation == .portraitUp ||
            orientation == .portraitDown)) {
      return;
    }
    switch (orientation) {
      case .portraitUp:
        if (!horizontalScreen && !_isVertical && isFullScreen) {
          if (!isManualFS) {
            triggerFullScreen(status: false, orientation: orientation);
          }
        } else {
          portraitUpMode();
        }
      case .portraitDown:
        if (!horizontalScreen) return;
        portraitDownMode();
      case .landscapeLeft:
        if (!horizontalScreen && !isFullScreen) {
          triggerFullScreen(orientation: orientation, isManualFS: false);
        } else {
          landscapeLeftMode();
        }
      case .landscapeRight:
        if (!horizontalScreen && !isFullScreen) {
          triggerFullScreen(orientation: orientation, isManualFS: false);
        } else {
          landscapeRightMode();
        }
    }
  }

  // 添加一个私有构造函数
  PlPlayerController._() {
    if (PlatformUtils.isMobile && !DeviceUtils.isChromeOS) {
      _orientationListener = NativeDeviceOrientationPlatform.instance
          .onOrientationChanged(
            checkIsAutoRotate: checkIsAutoRotate,
            angleDegrees: Platform.isAndroid ? Pref.angleDegrees : null,
          )
          .listen(_onOrientationChanged);
    }

    if (!Accounts.heartbeat.isLogin || Pref.historyPause) {
      enableHeart = false;
    }

    if (Platform.isAndroid && autoPiP) {
      if (DeviceUtils.sdkInt < 31) {
        final func = Runnable.implement($Runnable(run: _onUserLeaveHint));
        AndroidHelper$ToDart.onUserLeaveHint = func;
        func.release();
      } else {
        _isAutoEnterPip = true;
      }
    } else if (Platform.isIOS && autoPiP && IOSPipHelper.isAvailable) {
      _isAutoEnterPip = true;
    }
  }

  void _onUserLeaveHint() {
    if (playerStatus.isPlaying && _isCurrVideoPage) {
      enterPip();
    }
  }

  // 获取实例 传参
  static PlPlayerController getInstance({bool isLive = false}) {
    // 如果实例尚未创建，则创建一个新实例
    return (_instance ??= PlPlayerController._())
      ..isLive = isLive
      .._playerCount += 1;
  }

  bool _processing = false;
  bool get processing => _processing;

  /// Expiry of the current network play URLs (`deadline=`, about 2h after
  /// they were fetched). Past it the CDN rejects new range requests, so the
  /// player stalls as soon as the buffered part runs out.
  DateTime? _playUrlDeadline;

  /// Fetches fresh play URLs and reopens the player at the given position.
  Future<void> Function(Duration position)? _onPlayUrlExpired;
  bool _refreshingPlayUrl = false;
  DateTime? _lastPlayUrlRefresh;

  /// Last non-zero playback position; mpv reports zero after a failed read.
  Duration _lastPosition = Duration.zero;

  /// Called when the video can't be loaded, or not fast enough. Returns whether
  /// it was opened again.
  Future<bool> Function(Duration position, LoadProblem problem)? _onProblem;
  bool _isHandlingProblem = false;
  late final _stallDetector = StallDetector(
    onStalled: ({required isLoading}) {
      if (_hasFailedToOpen) return;
      _handleProblem(isLoading ? _loadingProblem() : LoadProblem.interrupted);
    },
  );

  final missingVideoDetector = MissingVideoDetector();

  /// iOS: selects the video track again if it is off without a reason.
  void _checkVideoTrack(NativePlayer player) {
    if (missingVideoDetector.onSecond(
      isExpected:
          // The first ones are "auto" and "no".
          player.state.tracks.video.length > 2 &&
          player.state.playing &&
          !onlyPlayAudio.value &&
          !_isInBackground &&
          !_isVideoOff,
      isOff: () => player.getProperty('vid') == 'no',
    )) {
      // "auto" alone changes nothing if it was set before.
      player
        ..setProperty('vid', 'no')
        ..setProperty('vid', 'auto');
    }
  }

  /// What was loaded when it was last checked.
  String? _loadedUntil;

  /// The last error of the player, to be shown.
  String? lastError;

  LoadProblem _loadingProblem() {
    final loaded = _videoPlayerController?.getProperty('demuxer-cache-time');
    final isStuck = loaded != null && loaded == _loadedUntil;
    _loadedUntil = loaded;
    return isStuck ? LoadProblem.stuck : LoadProblem.slow;
  }

  Future<bool> _handleProblem(LoadProblem problem) async {
    final callback = _onProblem;
    if (callback == null ||
        _isHandlingProblem ||
        _processing ||
        _isPlayUrlExpired) {
      return false;
    }
    _isHandlingProblem = true;
    _recorder.session?.onEvent('problem.${problem.name}');
    try {
      final position = _videoPlayerController?.state.position ?? Duration.zero;
      return await callback(
        position > Duration.zero ? position : _lastPosition,
        problem,
      );
    } finally {
      _isHandlingProblem = false;
    }
  }

  Timer? _failureTimer;
  int _failures = 0;

  /// The player reports errors even if it goes on loading, e.g. for connections
  /// that it closed itself. It is only idle if the video wasn't opened.
  bool get _hasFailedToOpen =>
      _videoPlayerController?.getProperty('idle-active') == 'yes';

  void _checkFailure() {
    _failureTimer ??= Timer(const Duration(milliseconds: 500), () async {
      _failureTimer = null;
      if (_isHandlingProblem || _processing) return _checkFailure();
      if (_playerCount == 0 || !_hasFailedToOpen) return;

      final failed = dataSource;
      if (await _handleProblem(LoadProblem.failed)) return;
      if (_failureTimer != null ||
          _playerCount == 0 ||
          !identical(failed, dataSource) ||
          !_hasFailedToOpen) {
        return;
      }
      final seconds = min(30, 3 << min(_failures++, 4));
      // ignore: avoid_print
      e2eLog('E2E TOAST 视频打开失败，$seconds秒后重试');
      SmartDialog.showToast('视频打开失败，$seconds秒后重试');
      _failureTimer = Timer(Duration(seconds: seconds), () {
        _failureTimer = null;
        if (_playerCount != 0 &&
            identical(failed, dataSource) &&
            _hasFailedToOpen) {
          refreshPlayer();
        }
      });
    });
  }

  bool get _isPlayUrlExpired =>
      _onPlayUrlExpired != null &&
      _playUrlDeadline != null &&
      DateTime.now().isAfter(
        _playUrlDeadline!.subtract(const Duration(seconds: 30)),
      );

  Future<void>? _refreshExpiredPlayUrl() {
    final callback = _onPlayUrlExpired;
    if (callback == null || _refreshingPlayUrl) return null;
    // Fetching may keep failing, e.g. without network.
    final now = DateTime.now();
    if (_lastPlayUrlRefresh case final last?
        when now.difference(last).abs() < const Duration(seconds: 5)) {
      return null;
    }
    _lastPlayUrlRefresh = now;
    _refreshingPlayUrl = true;
    final oldDeadline = _playUrlDeadline;
    final position = _videoPlayerController?.state.position ?? Duration.zero;
    return callback(
      position > Duration.zero ? position : _lastPosition,
    ).whenComplete(() {
      _refreshingPlayUrl = false;
      // freshly fetched URLs still look expired: the device clock is off,
      // stop checking instead of reloading over and over
      if (_playUrlDeadline != oldDeadline && _isPlayUrlExpired) {
        _playUrlDeadline = null;
      }
    });
  }

  // offline
  bool get isFileSource => dataSource is FileSource;

  /// iOS: the player was replaced by another one. Whatever belongs to a player
  /// has to be built again.
  final RxInt playerChanges = 0.obs;
  int _handoverId = 0;
  int? _liveRoomId;
  Volume? _volume;
  int? _rotate;

  bool get _canHandOver =>
      Platform.isIOS &&
      _playerCount != 0 &&
      _videoPlayerController != null &&
      dataStatus.loaded &&
      (onlyPlayAudio.value ||
          _videoController?.rect.value?.isEmpty == false &&
              _videoPlayerController!.state.width > 0) &&
      // The GPU can't be used, and the window belongs to the old picture.
      !_isInBackground &&
      !IOSPipHelper.isActive;

  final _recorder = PlayRecorder();

  /// Returns whether something else is shown instead.
  bool Function()? _onFullScreen;

  /// Loads [source], which has the same video as the current one, with another
  /// player, that takes over when it has got as far. There is no gap this way.
  Future<HandoverResult> _handOver(
    DataSource source, {
    bool autoplay = true,
    VoidCallback? onTakeOver,
  }) async {
    final watch = Stopwatch()..start();
    final result = await _tryHandOver(source, autoplay, onTakeOver);
    if (result == .done) {
      _recorder.onSwitched([source.videoSource, source.audioSource]);
    }
    if (result != .cancelled) {
      _recorder.session?.onEvent(
        'switch.${result.name}',
        ms: watch.elapsedMilliseconds,
      );
    }
    return result;
  }

  Future<HandoverResult> _tryHandOver(
    DataSource source,
    bool autoplay,
    VoidCallback? onTakeOver,
  ) async {
    if (!_canHandOver || source is! NetworkSource) return .unsupported;
    final id = ++_handoverId;
    final player = _videoPlayerController!;
    final oldSource = dataSource;
    bool isCancelled() =>
        id != _handoverId ||
        _playerCount == 0 ||
        _videoPlayerController != player ||
        !identical(dataSource, oldSource);
    // It plays on with the old one then, or has to be opened the usual way.
    bool isImpossible() => _isInBackground || IOSPipHelper.isActive;

    final next = await _takePlayer();
    var result = HandoverResult.failed;
    try {
      if (isCancelled()) {
        result = .cancelled;
      } else {
        final current = _HandoverSide(player, () => _lastPosition);
        final start = isLive ? null : SourceHandover.startOf(current);
        await next.output.setSize();
        if (superResolutionType.value != .disable) {
          await setShader(null, next.player);
        }
        final rate = player.state.rate;
        if (next.player.state.rate != rate) await next.player.setRate(rate);
        await next.player.open(
          _createMedia(source, start, _volume, _rotate),
          play: false,
        );
        result = await SourceHandover(
          current: current,
          next: _HandoverSide(
            next.player,
            () => Duration.zero,
            output: onlyPlayAudio.value ? null : next.output,
          ),
          isLive: isLive,
          isCancelled: () => isCancelled() || isImpossible(),
        ).run(start ?? Duration.zero);
      }
    } catch (e) {
      if (kDebugMode) debugPrint('handover: $e');
    }
    if (isCancelled()) {
      result = .cancelled;
    } else if (isImpossible()) {
      result = .unsupported;
    }
    if (result != .done) {
      SparePlayer.instance.give(_playerConfig, next);
      return result;
    }

    // Paused by the user, not because the stream has ended.
    final isPaused = !player.state.playing && !player.state.completed;
    final output = _videoController!;
    _removeListeners();
    player.setProperty('pause', 'yes');
    onTakeOver?.call();
    _videoPlayerController = next.player;
    _videoController = next.output;
    _startListeners(next.player);
    // Nobody was listening yet.
    updateDuration(next.player.state.duration);
    buffered.value = next.player.state.buffer.inSeconds;
    if (autoplay && !isPaused) await next.player.play();
    isBuffering.value = false;
    playerChanges.value++;
    updateRenderSize();
    // Its picture is still shown until the next frame.
    Timer(
      const Duration(milliseconds: 200),
      () => SparePlayer.instance.give(_playerConfig, (
        player: player,
        output: output,
      )),
    );
    return .done;
  }

  bool _isPlayingAt(Duration position) {
    final current = _videoPlayerController?.state.position ?? Duration.zero;
    return ((current > Duration.zero ? current : _lastPosition) - position)
            .abs() <
        const Duration(seconds: 10);
  }

  /// To be done whenever other addresses are used from now on.
  void _onNewSource(
    DataSource source,
    Future<void> Function(Duration position)? onPlayUrlExpired,
    Future<bool> Function(Duration position, LoadProblem problem)? onProblem,
  ) {
    dataSource = source;
    _onPlayUrlExpired = source is NetworkSource ? onPlayUrlExpired : null;
    _playUrlDeadline = isLive || _onPlayUrlExpired == null
        ? null
        : VideoUtils.getPlayUrlDeadline([
            source.videoSource,
            source.audioSource,
          ]);
    _onProblem = source is NetworkSource && !isLive ? onProblem : null;
    _stallDetector.reset();
    _loadedUntil = null;
    _failureTimer?.cancel();
    _failureTimer = null;
  }

  // 初始化资源
  Future<void> setDataSource(
    DataSource dataSource, {
    bool isLive = false,
    bool autoplay = true,
    // 初始化播放位置
    Duration? seekTo,
    // 初始化播放速度
    double speed = 1.0,
    int? width,
    int? height,
    Duration? duration,
    // 方向
    bool? isVertical,
    // 记录历史记录
    int? aid,
    String? bvid,
    int? cid,
    int? epid,
    int? seasonId,
    int? pgcType,
    VideoType? videoType,
    VoidCallback? onInit,
    Volume? volume,
    bool autoFullScreenFlag = false,
    int? rotate,
    Future<void> Function(Duration position)? onPlayUrlExpired,
    Future<bool> Function(Duration position, LoadProblem problem)? onProblem,
    int? liveRoomId,
    bool Function()? onFullScreen,
  }) async {
    _onFullScreen = onFullScreen;
    if (isLive == this.isLive &&
        (isLive
            ? liveRoomId != null && liveRoomId == _liveRoomId
            : cid != null &&
                  cid == this.cid &&
                  _isPlayingAt(seekTo ?? .zero))) {
      // Nothing changes but the addresses.
      switch (await _handOver(
        dataSource,
        autoplay: autoplay,
        onTakeOver: () => _onNewSource(dataSource, onPlayUrlExpired, onProblem),
      )) {
        case .done:
          this.width = width;
          this.height = height;
          _volume = volume;
          _rotate = rotate;
          onInit?.call();
          return;
        case .cancelled:
          return;
        case .failed || .unsupported:
      }
    }
    // Whoever is loading for the last one is too late.
    _handoverId++;
    try {
      _processing = true;
      this.isLive = isLive;
      _liveRoomId = liveRoomId;
      _volume = volume;
      _rotate = rotate;
      _onNewSource(dataSource, onPlayUrlExpired, onProblem);
      _recorder.begin(
        isLive
            ? .live
            : dataSource is FileSource
            ? .local
            : .video,
        urls: [dataSource.videoSource, dataSource.audioSource],
        autoplay: autoplay,
        describe: () => {
          if (superResolutionType.value != .disable)
            'superResolution': superResolutionType.value.name,
          if (frameInterpolation.value)
            'interpolation': frameInterpolationBlocker ?? 'on',
          'danmaku': enableShowDanmakuAdaptive.value,
          if (onlyPlayAudio.value) 'onlyAudio': true,
        },
      );
      missingVideoDetector.reset();
      if (cid != this.cid) {
        _failures = 0;
        lastError = null;
      }
      _lastPosition = seekTo ?? Duration.zero;
      _videoType = videoType ?? VideoType.ugc;
      this.width = width;
      this.height = height;
      _autoPlay = autoplay;
      // 初始化数据加载状态
      dataStatus.value = DataStatus.loading;
      // 初始化全屏方向
      _isVertical = isVertical ?? false;
      _aid = aid;
      _bvid = bvid;
      this.cid = cid;
      _epid = epid;
      _seasonId = seasonId;
      _pgcType = pgcType;

      if (showSeekPreview) {
        _clearPreview();
      }
      cancelLongPressTimer();
      if (_videoPlayerController != null &&
          _videoPlayerController!.state.playing) {
        await pause(notify: false);
      }

      if (_playerCount == 0) {
        return;
      }
      // 配置Player 音轨、字幕等等
      await _createVideoController(dataSource, seekTo, volume, rotate);

      if (_playerCount == 0) {
        _removeListeners();
        if (_videoPlayerController case final player?) _releasePlayer(player);
        _videoPlayerController = null;
        return;
      }

      updateDuration(duration ?? _videoPlayerController!.state.duration);
      position.value = buffered.value = seekTo?.inSeconds ?? 0;

      dataStatus.value = .loaded;

      if (autoFullScreenFlag && autoEnterFullScreen) {
        triggerFullScreen(status: true);
      }

      await _initializePlayer();
      onInit?.call();
    } catch (err, stackTrace) {
      dataStatus.value = DataStatus.error;
      if (kDebugMode) {
        debugPrint(stackTrace.toString());
        debugPrint('plPlayer err:  $err');
      }
    } finally {
      _processing = false;
    }
  }

  String? shadersDirPath;
  Future<String> get copyShadersToExternalDirectory async {
    if (shadersDirPath != null) {
      return shadersDirPath!;
    }

    return shadersDirPath = await AssetUtils.getOrCopy(
      'assets/shaders',
      {for (final type in SuperResolutionType.values) ...type.shaders},
      path.join(appSupportDirPath, 'anime_shaders'),
    );
  }

  late final isAnim = _pgcType == 1 || _pgcType == 4;
  late final Rx<SuperResolutionType> superResolutionType =
      (isAnim
              ? Pref.superResolutionType
              : isLive
              ? SuperResolutionType.disable
              : Pref.superResolutionTypeUgc)
          .obs;

  /// iOS only
  late final RxBool frameInterpolation = Pref.frameInterpolation.obs;
  void setFrameInterpolation(bool value) {
    frameInterpolation.value = value;
    if (!tempPlayerConf) {
      setting.put(SettingBoxKey.frameInterpolation, value);
    }
  }

  /// Why frames aren't interpolated although it is turned on.
  String? get frameInterpolationBlocker {
    if (superResolutionType.value != .disable) return '已开启超分辨率';
    if (IOSDeviceState.shouldSavePower) {
      return IOSDeviceState.isHot ? '手机过热' : '低电量模式';
    }
    final player = _videoPlayerController;
    if (player == null) return '未播放';
    final fps = double.tryParse(player.getProperty('container-fps'));
    if (!FrameInterpolation.isUseful(fps: fps, speed: player.state.rate)) {
      return '视频帧率已足够高';
    }
    return null;
  }

  Future<void> setShader([SuperResolutionType? type, NativePlayer? pp]) async {
    if (type == null) {
      type = superResolutionType.value;
    } else {
      superResolutionType.value = type;
      if (isAnim && !tempPlayerConf) {
        setting.put(SettingBoxKey.superResolutionType, type.index);
      }
    }
    final isOwn = pp == null;
    pp ??= _videoPlayerController!;
    if (type == SuperResolutionType.disable) {
      return pp.command(const ['change-list', 'glsl-shaders', 'clr', '']);
    }
    final shadersDirPath = await copyShadersToExternalDirectory;
    // It may be the player of somebody else by now.
    if (isOwn && pp != _videoPlayerController) return;
    return pp.command([
      'change-list',
      'glsl-shaders',
      'set',
      PathUtils.buildShadersAbsolutePath(shadersDirPath, type.shaders),
    ]);
  }

  late final PlayerConfig _playerConfig = (
    hwdec: hwdec,
    videoSync: Pref.videoSync,
    autosync: Pref.autosync,
    audioOutput: Platform.isAndroid
        ? Pref.audioOutput
        : Platform.isIOS
        ? Pref.iosAudioOutput.ao(isAudioOnly: false)
        : null,
  );

  /// To be called when a player will be needed soon.
  void preparePlayer() {
    if (_videoPlayerController == null && !_processing) {
      SparePlayer.instance.prepare(_playerConfig);
    }
  }

  /// [player] must not be used afterwards.
  void _releasePlayer(NativePlayer player) {
    if (_videoController case final output?) {
      SparePlayer.instance.give(_playerConfig, (
        player: player,
        output: output,
      ));
    } else {
      player.dispose();
    }
    _videoController = null;
  }

  Future<Player> _initPlayer() async {
    assert(_videoPlayerController == null);
    final (:player, :output) = await _takePlayer();

    assert(_videoController == null);
    _videoController = output;

    _startListeners(player);

    return player;
  }

  Future<PlayerWithOutput> _takePlayer() async {
    final value = await SparePlayer.instance.take(_playerConfig);
    final player = value.player;

    // >100% 的音量走 af 增益+限幅，避免直接放大 mpv volume 导致削波
    await setVolumeCapped(
      player,
      PlatformUtils.isMobile ? Pref.playerVolume / 100 : volume.value,
    );
    player.setMediaHeader(userAgent: BrowserUa.pc, referer: HttpString.baseUrl);
    return value;
  }

  late final buffer = Pref.initBuffer(_playbackSpeed.value);
  late final liveBuffer = Pref.initLiveBuffer();

  // 配置播放器
  Future<void> _createVideoController(
    DataSource dataSource,
    Duration? seekTo,
    Volume? volume,
    int? rotate,
  ) async {
    isBuffering.value = false;
    _heartDuration = 0;
    danmakuController?.clear();

    var player = _videoPlayerController;

    if (player == null) {
      player = await _initPlayer();
      if (_playerCount == 0) {
        _removeListeners();
        _releasePlayer(player);
        return;
      }
      _videoPlayerController = player;
      if (superResolutionType.value != .disable) {
        await setShader();
      }
    }

    assert(!isLive || seekTo == null);
    // The size of the next video is unknown yet.
    if (Platform.isIOS) await _videoController?.setSize();
    // It may belong to somebody else by now.
    if (_videoPlayerController != player) return;
    await player.open(
      _createMedia(dataSource, seekTo, volume, rotate),
      play: false,
    );
  }

  Media _createMedia(
    DataSource dataSource,
    Duration? seekTo,
    Volume? volume,
    int? rotate,
  ) {
    final Map<String, String> extras = {
      if (dataSource is FileSource)
        'cache': 'no'
      else if (isLive)
        ...liveBuffer
      else
        ...buffer,
      'video-rotate': ?rotate?.toString(),
    };

    String video = dataSource.videoSource;
    if (dataSource.audioSource case final audio? when (audio.isNotEmpty)) {
      if (onlyPlayAudio.value) {
        video = audio;
      } else {
        // dely_open need provide length
        video =
            ('edl://'
            '!no_chapters;'
            // '!delay_open,media_type=video;'
            '%${isFileSource ? utf8.encode(video).length : video.length}%$video;'
            '!new_stream;!no_chapters;'
            // '!delay_open,media_type=audio;'
            '%${isFileSource ? utf8.encode(audio).length : audio.length}%$audio');
      }
      audioFilterExtras(volume, map: extras);
    }

    return Media(
      video,
      start: seekTo,
      extras: extras.isEmpty ? null : extras,
    );
  }

  Future<void> refreshPlayer() async {
    if (dataSource is FileSource) {
      return;
    }
    if (_isPlayUrlExpired) {
      return _refreshExpiredPlayUrl();
    }
    final source = dataSource;
    if (await _handOver(source) case .done || .cancelled) {
      _stallDetector.reset();
      return;
    }
    if (_playerCount == 0 || !identical(source, dataSource)) return;
    if (_videoPlayerController case final ctr? when (ctr.current.isNotEmpty)) {
      var media = ctr.current.last;
      if (!isLive) {
        final position = ctr.state.position;
        media = media.copyWith(
          start: position > Duration.zero ? position : _lastPosition,
        );
      }
      return ctr.open(media, play: true);
    }
  }

  // iOS: rendering no more than what can be seen

  /// Whether the video is enlarged by the pinch gesture.
  bool _isZoomedIn = false;
  set isZoomedIn(bool value) {
    if (_isZoomedIn != value) {
      _isZoomedIn = value;
      updateRenderSize();
    }
  }

  bool _wasInterpolating = false;

  /// Makes mpv render at the size the screen can show: less than that of large
  /// videos, or more for super resolution.
  Future<void> updateRenderSize() async {
    if (!Platform.isIOS) return;
    final player = _videoPlayerController;
    final controller = _videoController;
    if (player == null || controller == null) return;
    final params = player.state.videoParams;
    var video = Size(
      (params.dw ?? 0).toDouble(),
      (params.dh ?? 0).toDouble(),
    );
    // Not loaded, or the video track is off.
    if (video.isEmpty) return;
    if (params.rotate == 90 || params.rotate == 270) video = video.flipped;

    final fit = videoFit.value;
    final interpolate =
        frameInterpolation.value && frameInterpolationBlocker == null;
    if (interpolate || _wasInterpolating) {
      _wasInterpolating = interpolate;
      FrameInterpolation.setEnabled(player.handle, interpolate);
    }
    final size =
        _isZoomedIn && !interpolate && superResolutionType.value == .disable
        ? null
        : renderSize(
            video: video,
            box: playerBox(
              view: WidgetsBinding
                  .instance
                  .platformDispatcher
                  .views
                  .first
                  .physicalSize,
              isFullScreen: isFullScreen.value,
              isPortraitVideo: video.height > video.width,
              followsRotation: horizontalScreen,
            ),
            fit: fit.boxFit,
            aspectRatio: fit.aspectRatio,
            superResolution: superResolutionType.value != .disable,
            zoomedIn: _isZoomedIn,
            maxPixels: interpolate ? FrameInterpolation.maxPixels : null,
          );
    final future = controller.setSize(width: size?.width, height: size?.height);
    if (future == null) return;
    await future;
    // The size is only applied when a frame is rendered.
    if (!player.state.playing && _videoPlayerController == player) {
      SparePlayer.redraw(player);
    }
  }

  // iOS: background

  Timer? _videoOffTimer;
  bool _isVideoOff = false;
  bool _isInBackground = false;

  void _startIOSListeners(NativePlayer player) {
    if (!Platform.isIOS) return;
    if (hwdec case final hwdec?) {
      _hwdecRecovery = IOSHwdecRecovery(
        getCurrent: () => player.getProperty('hwdec-current'),
        isPlaying: () => player.state.playing,
        reinit: () {
          if (kDebugMode) debugPrint('restoring hwdec after background');
          // Changing the option reinitializes the decoder, which clears mpv's
          // record of the failed hwdec. Setting the same value may not count.
          player
            ..setProperty('hwdec', 'no')
            ..setProperty('hwdec', hwdec);
        },
      );
    }
    _iosLifecycleListener = AppLifecycleListener(
      onStateChange: (state) {
        _hwdecRecovery?.onLifecycleChanged(state);
        _onIOSLifecycleChanged(player, state);
      },
    );
  }

  void _stopIOSListeners() {
    _iosLifecycleListener?.dispose();
    _iosLifecycleListener = null;
    _hwdecRecovery?.dispose();
    _hwdecRecovery = null;
    _videoOffTimer?.cancel();
    _videoOffTimer = null;
    _isVideoOff = false;
    _isInBackground = false;
  }

  /// Nobody sees the video in the background, but mpv would go on decoding it,
  /// in software since iOS takes the hardware decoder away.
  void _onIOSLifecycleChanged(NativePlayer player, AppLifecycleState state) {
    switch (state) {
      case AppLifecycleState.paused:
        _isInBackground = true;
        _scheduleVideoOff(player);
      case AppLifecycleState.resumed:
        _isInBackground = false;
        _videoOffTimer?.cancel();
        _videoOffTimer = null;
        if (_isVideoOff) {
          _isVideoOff = false;
          player.setProperty('vid', 'auto');
        }
      default:
    }
  }

  void _scheduleVideoOff(NativePlayer player) {
    if (!_isInBackground || _isVideoOff) return;
    _videoOffTimer?.cancel();
    // PiP reports itself a moment after the app has left the foreground.
    _videoOffTimer = Timer(const Duration(seconds: 2), () {
      _videoOffTimer = null;
      if (IOSPipHelper.isActive ||
          onlyPlayAudio.value ||
          !player.state.playing) {
        return;
      }
      _isVideoOff = true;
      player.setProperty('vid', 'no');
    });
  }

  // 开始播放
  Future<void> _initializePlayer() async {
    if (_instance == null) return;
    // 设置倍速
    if (_videoPlayerController != null) {
      final speed = isLive ? 1.0 : playbackSpeed;
      if (_videoPlayerController!.state.rate != speed) {
        await setPlaybackSpeed(speed);
      }
    }
    _initVideoFit();

    // 自动播放
    if (_autoPlay) {
      playIfExists();
    }
  }

  List<StreamSubscription>? _subscriptions;
  final Set<ValueChanged<Duration>> _positionListeners = {};
  final Set<ValueChanged<PlayerStatus>> _statusListeners = {};

  Timer? _wakeLockTimer;

  void _startWakeLockTimer() {
    _wakeLockTimer?.cancel();
    _wakeLockTimer = Timer(
      const Duration(milliseconds: 500),
      _stopWakeLock,
    );
  }

  void _stopWakeLockTimer() {
    _wakeLockTimer?.cancel();
    _wakeLockTimer = null;
  }

  void _stopWakeLock() {
    WakelockPlus.disable();
    _updatePlaybackState(debugLabel: 'onVideoPaused');
  }

  void _updatePlaybackState({Duration? position, String? debugLabel}) {
    videoPlayerServiceHandler?.onUpdateState(
      playerStatus,
      isBuffering.value,
      isLive,
      position: position ?? _videoPlayerController!.state.position,
      speed: playbackSpeed,
      debugLabel: debugLabel,
    );
    _updateIOSPip(position);
  }

  /// 播放事件监听
  void _startListeners(NativePlayer player) {
    assert(_subscriptions == null);
    _startIOSListeners(player);
    _recorder.attach(player);
    final stream = player.stream;
    _subscriptions = [
      if (Platform.isIOS) ...[
        stream.videoParams.listen((_) => updateRenderSize()),
        isFullScreen.listen((_) => updateRenderSize()),
        videoFit.listen((_) => updateRenderSize()),
        superResolutionType.listen((_) => updateRenderSize()),
        frameInterpolation.listen((_) => updateRenderSize()),
        _playbackSpeed.listen((_) {
          // Not worth restarting it for a moment.
          if (frameInterpolation.value && !longPressStatus.value) {
            updateRenderSize();
          }
        }),
        IOSDeviceState.changes.listen((_) {
          if (frameInterpolation.value) updateRenderSize();
        }),
      ],

      /// playing
      stream.playing.listen((bool playing) {
        if (playing) {
          _hwdecRecovery?.onPlaying();
          _scheduleVideoOff(player);
          // resumed after a long pause: the buffered part would play, then
          // stall on the expired URL
          if (_isPlayUrlExpired) _refreshExpiredPlayUrl();
          playerStatus = .playing;
          _stopWakeLockTimer();
          _updatePlaybackState();
          WakelockPlus.enable();

          if (_isAutoEnterPip) {
            if (_isCurrVideoPage) {
              enterPip(autoEnter: true);
            } else {
              _disableAutoEnterPip();
            }
          }
        } else {
          playerStatus = .paused;
          _startWakeLockTimer();
          _disableAutoEnterPip();
          _updateIOSPip();
        }

        _stallDetector.onLoading(playing && player.state.buffering);

        for (final element in _statusListeners) {
          element(playing ? .playing : .paused);
        }

        final seconds = videoPlayerController!.state.position.inSeconds;
        if (seconds != 0) {
          makeHeartBeat(seconds, type: .status);
        }
      }),

      ///completed
      stream.completed.listen((bool completed) {
        if (completed) {
          playerStatus = .completed;
          _startWakeLockTimer();

          for (final element in _statusListeners) {
            element(.completed);
          }

          makeHeartBeat(-1, type: .completed);
        }
      }),

      /// position
      stream.position.listen((Duration position) {
        if (position > Duration.zero) {
          _lastPosition = position;
          if (isLive && !isBuffering.value) _liveFailures = 0;
        }
        final posInSeconds = position.inSeconds;

        if (posInSeconds != this.position.value) {
          if (posInSeconds == 0 && playerStatus.isPlaying) {
            _updatePlaybackState(position: position);
          }

          this.position.value = posInSeconds;
          if (Platform.isIOS) _checkVideoTrack(player);

          makeHeartBeat(posInSeconds);
        }

        for (final element in _positionListeners) {
          element(position);
        }
      }),
      stream.duration.listen((Duration duration) {
        updateDuration(duration);
        _updateIOSPip();
      }),
      stream.buffer.listen((Duration buffer) {
        buffered.value = buffer.inSeconds;
      }),
      stream.buffering.listen((bool buffering) {
        isBuffering.value = buffering;
        if (!buffering) {
          _loadedUntil = null;
          if (player.state.position > Duration.zero) _failures = 0;
        }
        _stallDetector.onLoading(buffering && player.state.playing);
        // needs new data but the URL has expired (e.g. a long video played
        // past the deadline, or a seek after it): any new request will fail
        if (buffering && player.state.playing && _isPlayUrlExpired) {
          _refreshExpiredPlayUrl();
        }
        if (!playerStatus.isCompleted) {
          _stopWakeLockTimer();
          _updatePlaybackState();
        }
      }),
      if (kDebugMode)
        stream.log.listen(((PlayerLog log) {
          if (log.level == 'error' || log.level == 'fatal') {
            Utils.reportError(
              '${log.level}: ${log.prefix}: ${log.text}\n${player.state.playlist}',
              null,
            );
          } else {
            debugPrint(log.toString());
          }
        })),
      stream.error.listen((String event) {
        // ignore: avoid_print
        e2eLog('E2E ERROR buffering=${isBuffering.value} buffered=${buffered.value} ${event.split('?').first}');
        if (dataSource is FileSource &&
            event.startsWith("Failed to open file")) {
          return;
        }
        if (isLive) {
          if (event.startsWith('tcp: ffurl_read returned ') ||
              event.startsWith("Failed to open https://") ||
              event.startsWith("Can not open external file https://")) {
            _retryLive();
          }
          return;
        }
        if (_isPlayUrlExpired) {
          if (player.state.playing) _refreshExpiredPlayUrl();
          return;
        }
        if (dataSource is NetworkSource) {
          // Without the signature.
          lastError = event.split('?').first;
          _checkFailure();
        }
        if (event.startsWith("Failed to open https://") ||
            event.startsWith("Can not open external file https://") ||
            //tcp: ffurl_read returned 0xdfb9b0bb
            //tcp: ffurl_read returned 0xffffff99
            event.startsWith('tcp: ffurl_read returned ')) {
          return;
        } else if (event.startsWith('Could not open codec')) {
          SmartDialog.showToast('无法加载解码器, $event，可能会切换至软解');
        } else if (!onlyPlayAudio.value) {
          if (event.startsWith("error running") ||
              event.startsWith("Failed to open .") ||
              event.startsWith("Cannot open") ||
              event.startsWith("Can not open")) {
            return;
          }
          if (!kDebugMode) {
            Utils.reportError('$event\n${player.state.playlist}');
          }
          // SmartDialog.showToast('视频加载错误, $event');
        }
      }),
    ];
  }

  Timer? _liveRetryTimer;
  int _liveFailures = 0;

  /// One failure is reported as several errors.
  void _retryLive() {
    if (_liveRetryTimer != null) return;
    final failures = _liveFailures++;
    _liveRetryTimer = Timer(
      Duration(seconds: min(30, 3 << min(failures, 4))),
      () {
        _liveRetryTimer = null;
        if (!isLive) return;
        // The address may have expired if opening it again didn't help.
        if (failures > 0 && _onPlayUrlExpired != null) {
          _refreshExpiredPlayUrl();
        } else {
          refreshPlayer();
        }
      },
    );
  }

  /// 移除事件监听
  void _removeListeners() {
    _liveRetryTimer?.cancel();
    _liveRetryTimer = null;
    _liveFailures = 0;
    _stopIOSListeners();
    _recorder.detach();
    _stallDetector.reset();
    _failureTimer?.cancel();
    _failureTimer = null;
    _subscriptions?.forEach((e) => e.cancel());
    _subscriptions?.clear();
    _subscriptions = null;
  }

  /// 跳转至指定位置
  Future<void> seekTo(Duration position) async {
    if (_playerCount == 0) return;

    _heartDuration = position.inSeconds;

    danmakuController?.clear();
    _stallDetector.onJump();
    _recorder.session?.onSeek();
    _lastPosition = position;
    try {
      await _videoPlayerController?.seek(position);
      _updateIOSPip(position);
    } catch (e) {
      if (kDebugMode) debugPrint('seek failed: $e');
    }
  }

  /// 设置倍速
  Future<void> setPlaybackSpeed(double speed) async {
    lastPlaybackSpeed = playbackSpeed;

    if (speed == _videoPlayerController?.state.rate) return;

    await _videoPlayerController?.setRate(speed);
    if (!isLive) _playbackSpeed.value = speed;
    _updatePlaybackState();
    if (danmakuController != null) {
      try {
        danmakuController?.updateOption(
          danmakuController!.option.copyWith(
            duration: DanmakuOptions.danmakuDuration / speed,
            staticDuration: DanmakuOptions.danmakuStaticDuration / speed,
          ),
        );
      } catch (_) {}
    }
  }

  /// 播放视频
  Future<void> play({bool repeat = false, bool hideControls = true}) async {
    if (_playerCount == 0) return;
    // 播放时自动隐藏控制条
    if (hideControls) controls = false;
    // repeat为true，将从头播放
    if (repeat) {
      await seekTo(Duration.zero);
    }

    await _videoPlayerController?.play();

    audioSessionHandler?.setActive(true);

    playerStatus = .playing;
  }

  /// 暂停播放
  Future<void> pause({bool notify = true, bool isInterrupt = false}) async {
    await _videoPlayerController?.pause();
    playerStatus = .paused;

    // 主动暂停时让出音频焦点
    if (!isInterrupt) {
      audioSessionHandler?.setActive(false);
    }
  }

  bool tripling = false;

  /// 隐藏控制条
  void hideTaskControls() {
    _timer?.cancel();
    _timer = Timer(showControlDuration, () {
      if (!isSeeking.value && !tripling && hoverDx == null) {
        controls = false;
      }
      _timer = null;
    });
  }

  void onSeekStart(int seekFrom) {
    seekPosition.value = seekFrom;
    isSeeking.value = true;
  }

  void onSeekEnd() {
    hidePreviewIfNeeded();
    hasToasted = false;
    isSeeking.value = false;
    hideTaskControls();
  }

  final RxBool volumeIndicator = false.obs;
  Timer? volumeTimer;
  bool volumeInterceptEventStream = false;

  final double maxVolume = PlatformUtils.isDesktop ? Pref.maxVolume : 1.0;
  Future<void> setVolume(double volume, {bool showIndicator = true}) async {
    if (this.volume.value != volume) {
      this.volume.value = volume;
      try {
        if (PlatformUtils.isDesktop) {
          await setVolumeCapped(_videoPlayerController, volume);
        } else {
          FlutterVolumeController.updateShowSystemUI(false);
          await FlutterVolumeController.setVolume(volume);
        }
      } catch (err) {
        if (kDebugMode) debugPrint(err.toString());
      }
    }
    if (showIndicator) {
      volumeIndicator.value = true;
    }
    volumeInterceptEventStream = true;
    volumeTimer?.cancel();
    volumeTimer = Timer(const Duration(milliseconds: 200), () {
      volumeIndicator.value = false;
      volumeInterceptEventStream = false;
      if (PlatformUtils.isDesktop) {
        setting.put(SettingBoxKey.desktopVolume, volume.toPrecision(3));
      }
    });
  }

  /// Toggle Change the videofit accordingly
  void toggleVideoFit(VideoFitType value) {
    _prefFit = videoFit.value = value;
    video.put(VideoBoxKey.cacheVideoFit, value.index);
  }

  /// 读取fit
  var _prefFit = VideoFitType.values[Pref.cacheVideoFit];
  void _initVideoFit() {
    if (_prefFit == .fill && _isVertical) {
      videoFit.value = .contain;
    } else {
      videoFit.value = _prefFit;
    }
  }

  /// 设置后台播放
  void setBackgroundPlay(bool val) {
    videoPlayerServiceHandler?.enableBackgroundPlay = val;
    if (!tempPlayerConf) {
      setting.put(SettingBoxKey.enableBackgroundPlay, val);
    }
  }

  set controls(bool visible) {
    showControls.value = visible;
    _timer?.cancel();
    if (visible) {
      hideTaskControls();
    }
  }

  Timer? longPressTimer;
  void cancelLongPressTimer() {
    longPressTimer?.cancel();
    longPressTimer = null;
  }

  /// 设置长按倍速状态 live模式下禁用
  Future<void> setLongPressStatus(bool val) async {
    if (isLive) {
      return;
    }
    if (controlsLock.value) {
      return;
    }
    if (longPressStatus.value == val) {
      return;
    }
    if (val) {
      if (playerStatus.isPlaying) {
        longPressStatus.value = val;
        HapticFeedback.lightImpact();
        await setPlaybackSpeed(
          enableAutoLongPressSpeed ? playbackSpeed * 2 : longPressSpeed,
        );
      }
    } else {
      // if (kDebugMode) debugPrint('$playbackSpeed');
      longPressStatus.value = val;
      await setPlaybackSpeed(lastPlaybackSpeed);
    }
  }

  bool get isCompleted =>
      videoPlayerController!.state.completed ||
      durationInMilliseconds - positionInMilliseconds <= 50;

  // 双击播放、暂停
  Future<void> onDoubleTapCenter() async {
    if (!isLive && isCompleted) {
      await videoPlayerController!.seek(Duration.zero);
      await videoPlayerController!.play();
    } else if (videoPlayerController!.state.playing) {
      await pause();
    } else {
      await play(hideControls: false);
    }
  }

  final RxBool mountSeekBackwardButton = false.obs;
  final RxBool mountSeekForwardButton = false.obs;

  void onDoubleTapSeekBackward() {
    mountSeekBackwardButton.value = true;
  }

  void onDoubleTapSeekForward() {
    mountSeekForwardButton.value = true;
  }

  void onForward(Duration duration) {
    onForwardBackward(videoPlayerController!.state.position + duration);
  }

  void onBackward(Duration duration) {
    onForwardBackward(videoPlayerController!.state.position - duration);
  }

  void multiBackwardStart([_]) {
    isSeeking.value = true;
    seekPosition.value = max(0, seekPosition.value - fastForBackwardInSeconds);
  }

  void multiBackwardEnd() {
    if (isSeeking.value) {
      isSeeking.value = false;
      onForwardBackward(Duration(seconds: seekPosition.value));
    } else {
      onBackward(fastForBackwardDuration);
    }
  }

  void onForwardBackward(Duration duration) {
    seekTo(
      duration.clamp(Duration.zero, videoPlayerController!.state.duration),
    ).whenComplete(play);
  }

  void doubleTapFuc(DoubleTapType type) {
    if (!enableQuickDouble) {
      onDoubleTapCenter();
      return;
    }
    switch (type) {
      case DoubleTapType.left:
        // 双击左边区域 👈
        onDoubleTapSeekBackward();
        break;
      case DoubleTapType.center:
        onDoubleTapCenter();
        break;
      case DoubleTapType.right:
        // 双击右边区域 👈
        onDoubleTapSeekForward();
        break;
    }
  }

  /// 关闭控制栏
  void onLockControl(bool val) {
    feedBack();
    controlsLock.value = val;
    if (!val && showControls.value) {
      showControls.refresh();
    }
    controls = !val;
  }

  void _setFullScreen(bool val) {
    isFullScreen.value = val;
    updateSubtitleStyle();
  }

  double screenRatio = 0.0;
  bool isManualFS = true;
  late final FullScreenMode mode = Pref.fullScreenMode;
  late final horizontalScreen = GlobalData().horizontalScreen;
  late final removeSafeArea = Pref.removeSafeArea;

  Future<void>? changeOrientation({
    required bool isVertical,
    DeviceOrientation? orientation,
  }) {
    if (orientation == null && (mode == .none || mode == .gravity)) {
      return null;
    }
    if (orientation == null &&
        (mode == .vertical ||
            (mode == .auto && isVertical) ||
            (mode == .ratio && (isVertical || screenRatio < kScreenRatio)))) {
      return portraitUpMode();
    } else {
      // https://github.com/flutter/flutter/issues/73651
      // https://github.com/flutter/flutter/issues/183708
      if (Platform.isAndroid) {
        if ((orientation ?? _orientation) == .landscapeRight) {
          return landscapeRightMode();
        } else {
          return landscapeLeftMode();
        }
      } else {
        if (orientation == .landscapeLeft) {
          return landscapeLeftMode();
        } else {
          return landscapeRightMode();
        }
      }
    }
  }

  // 全屏
  bool _fsProcessing = false;
  Future<void> triggerFullScreen({
    bool status = true,
    bool inAppFullScreen = false,
    DeviceOrientation? orientation,
    bool isManualFS = true,
  }) async {
    if (isDesktopPip) return;
    if (isFullScreen.value == status) return;

    if (_fsProcessing) return;
    if (status && (_onFullScreen?.call() ?? false)) return;
    _fsProcessing = true;
    this.isManualFS = isManualFS;
    try {
      if (status) {
        if (PlatformUtils.isMobile) {
          hideSystemBar();
          await changeOrientation(
            isVertical: isVertical,
            orientation: orientation,
          );
        } else {
          enterDesktopFullScreen(inAppFullScreen: inAppFullScreen);
        }
      } else {
        if (PlatformUtils.isMobile) {
          if (!removeSafeArea) {
            showSystemBar();
          }
          if (orientation == null && mode == .none) {
            return;
          }
          await resetScreenRotation();
        } else {
          exitDesktopFullScreen();
        }
      }
    } finally {
      _setFullScreen(status);
      _fsProcessing = false;
    }
  }

  void addPositionListener(ValueChanged<Duration> listener) {
    if (_playerCount == 0) return;
    _positionListeners.add(listener);
  }

  void removePositionListener(ValueChanged<Duration> listener) =>
      _positionListeners.remove(listener);

  void addStatusLister(ValueChanged<PlayerStatus> listener) {
    if (_playerCount == 0) return;
    _statusListeners.add(listener);
  }

  void removeStatusLister(ValueChanged<PlayerStatus> listener) =>
      _statusListeners.remove(listener);

  // 记录播放记录
  Future<void>? makeHeartBeat(
    int progress, {
    HeartBeatType type = .playing,
    bool isManual = false,
    dynamic aid,
    dynamic bvid,
    dynamic cid,
    dynamic epid,
    dynamic seasonId,
    dynamic pgcType,
    VideoType? videoType,
  }) {
    if (isLive ||
        !enableHeart ||
        progress == 0 ||
        (playerStatus.isPaused && !isManual)) {
      return null;
    }

    Future<void> send() {
      return VideoHttp.heartBeat(
        aid: aid ?? _aid,
        bvid: bvid ?? _bvid,
        cid: cid ?? this.cid,
        progress: progress,
        epid: epid ?? _epid,
        seasonId: seasonId ?? _seasonId,
        subType: pgcType ?? _pgcType,
        videoType: videoType ?? _videoType,
      );
    }

    switch (type) {
      case .playing:
        if (progress - _heartDuration >= 5) {
          _heartDuration = progress;
          return send();
        }
      case .status:
        if (progress - _heartDuration >= 2) {
          _heartDuration = progress;
          return send();
        }
      case .completed:
        if (playerStatus.isCompleted &&
            (durationInMilliseconds - positionInMilliseconds) <= 1000) {
          progress = -1;
        }
        return send();
    }
    return null;
  }

  void setPlayRepeat(PlayRepeat type) {
    playRepeat = type;
    if (!tempPlayerConf) video.put(VideoBoxKey.playRepeat, type.index);
  }

  void putSubtitleSettings() {
    setting.putAllNE({
      SettingBoxKey.subtitleFontScale: subtitleFontScale,
      SettingBoxKey.subtitleFontScaleFS: subtitleFontScaleFS,
      SettingBoxKey.subtitlePaddingH: subtitlePaddingH,
      SettingBoxKey.subtitlePaddingB: subtitlePaddingB,
      SettingBoxKey.subtitleBgOpacity: subtitleBgOpacity,
      SettingBoxKey.subtitleStrokeWidth: subtitleStrokeWidth,
      SettingBoxKey.subtitleFontWeight: subtitleFontWeight,
    });
  }

  bool _isCloseAll = false;
  bool get isCloseAll => _isCloseAll;

  Future<void>? resetScreenRotation() {
    if (horizontalScreen) {
      return fullMode();
    } else {
      return portraitUpMode();
    }
  }

  void onCloseAll() {
    _isCloseAll = true;
    if (PlatformUtils.isDesktop) exitDesktopFullScreen();
    dispose();
    Get.until((route) => route.isFirst);
  }

  void dispose() {
    // 每次减1，最后销毁
    resetScreenRotation();
    cancelLongPressTimer();
    if (!_isCloseAll && _playerCount > 1) {
      _playerCount -= 1;
      _heartDuration = 0;
      return;
    }

    _playerCount = 0;
    if (removeSafeArea) {
      showSystemBar();
    }
    danmakuController = null;
    _stopOrientationListener();
    _disableAutoEnterPip();
    setPlayCallBack(null);
    dmState.clear();
    if (showSeekPreview) {
      _clearPreview();
    }
    if (Platform.isAndroid) {
      AndroidHelper$ToDart.onUserLeaveHint = null;
    } else if (Platform.isIOS) {
      IOSPipHelper.dispose();
    }
    _timer?.cancel();
    // _position.close();
    // _playerEventSubs?.cancel();
    // _sliderPosition.close();
    // _sliderTempPosition.close();
    // _isSliderMoving.close();
    // _duration.close();
    // _buffered.close();
    // _showControls.close();
    // _controlsLock.close();

    // playerStatus.close();
    // dataStatus.close();

    if (PlatformUtils.isDesktop && isAlwaysOnTop.value) {
      WindowController.instance.window?.isAlwaysOnTop = false;
    }

    _recorder.end();
    _removeListeners();
    _positionListeners.clear();
    _statusListeners.clear();
    _stopWakeLockTimer();
    WakelockPlus.disable();
    if (kDebugMode) {
      debugPrint('dispose player');
    }
    if (_videoPlayerController case final player?) _releasePlayer(player);
    _videoPlayerController = null;
    _videoController = null;
    _instance = null;
    videoPlayerServiceHandler?.clear();
  }

  static void updatePlayCount() {
    if (_instance?._playerCount == 1) {
      _instance?.dispose();
    } else {
      _instance?._playerCount -= 1;
    }
  }

  void setContinuePlayInBackground() {
    continuePlayInBackground.toggle();
    if (!tempPlayerConf) {
      setting.put(
        SettingBoxKey.continuePlayInBackground,
        continuePlayInBackground.value,
      );
    }
  }

  late final Map<String, ui.Image?> previewCache = {};
  LoadingState<VideoShotData>? videoShot;
  double? hoverDx;
  late final RxBool showPreview = false.obs;
  late final showSeekPreview = Pref.showSeekPreview;
  late final previewIndex = RxnInt();

  void updatePreviewIndex(int seconds) {
    if (videoShot == null) {
      videoShot = LoadingState.loading();
      getVideoShot();
      return;
    }
    if (videoShot case Success(:final response)) {
      showPreview.value = true;
      final index = max(
        0,
        (response.index.where((item) => item <= seconds).length - 2),
      );
      if (previewIndex.value != index) {
        previewIndex.value = index;
      } else if (hoverDx != null) {
        previewIndex.refresh();
      }
    }
  }

  void hidePreviewIfNeeded() {
    if (showSeekPreview) {
      hidePreview();
    }
  }

  void hidePreview() {
    hoverDx = null;
    showPreview.value = false;
  }

  void _clearPreview() {
    hidePreview();
    previewIndex.value = null;
    videoShot = null;
    for (final i in previewCache.values) {
      i?.dispose();
    }
    previewCache.clear();
  }

  Future<void> getVideoShot() async {
    final cid = this.cid!;
    final res = await VideoHttp.videoshot(bvid: bvid, cid: cid);
    if (cid == this.cid) videoShot = res;
  }

  int _screenshotState = 0;
  Future<void> takeScreenshot() async {
    if (_screenshotState > 0) return;
    _screenshotState = 1;
    SmartDialog.showToast('截图中');
    final image = await videoPlayerController?.screenshot();
    if (image != null) {
      SmartDialog.showToast('点击弹窗或按 Enter 保存截图');
      await showDialog(
        context: Get.context!,
        requestFocus: true,
        builder: (context) {
          Future<void> save() async {
            if (_screenshotState > 1) return;
            _screenshotState = 2;
            final bytes = await image.toByteData(format: .png);
            if (bytes != null) {
              final time = DurationUtils.formatDuration(
                positionInMilliseconds / 1000,
              ).replaceAll(':', '-');
              ImageUtils.saveByteImg(
                bytes: bytes.buffer.asUint8List(),
                fileName: 'screenshot_${cid}_$time',
              );
            } else {
              SmartDialog.showToast('保存失败');
            }
            Get.back();
          }

          return Focus(
            autofocus: true,
            onKeyEvent: (node, event) {
              if (event is KeyDownEvent) {
                final key = event.logicalKey;
                if (key == .keyS || key == .enter || key == .numpadEnter) {
                  save();
                  return .handled;
                }
              }
              return .ignored;
            },
            child: GestureDetector(
              onTap: save,
              child: ScreenshotLayout(
                color: ColorScheme.of(context).onInverseSurface,
                child: RawImage(image: image),
              ),
            ),
          );
        },
      );
      image.dispose();
    } else {
      SmartDialog.showToast('截图失败');
    }
    _screenshotState = 0;
  }

  void onPopInvokedWithResult(bool didPop, Object? result) {
    if (didPop) {
      if (playerStatus.isPlaying) {
        pause();
      }

      setPlayCallBack(null);

      if (Platform.isAndroid && _playerCount <= 1) {
        _disableAutoEnterPip();
        if (!setSystemBrightness) {
          ScreenBrightnessPlatform.instance.resetApplicationScreenBrightness();
        }
      }

      return;
    }

    if (controlsLock.value) {
      onLockControl(false);
      return;
    }
    if (isDesktopPip) {
      exitDesktopPip();
      return;
    }
    if (isFullScreen.value) {
      triggerFullScreen(status: false);
      return;
    }
    Get.back();
  }
}

class _HandoverSide implements HandoverPlayer {
  _HandoverSide(this._player, this._fallback, {this._output});

  final NativePlayer _player;

  /// mpv reports zero after a failed read.
  final Duration Function() _fallback;
  final VideoController? _output;
  int _idleChecks = 0;

  @override
  Duration get position {
    final position = _player.state.position;
    return position > Duration.zero ? position : _fallback();
  }

  @override
  bool get isMoving {
    final state = _player.state;
    return state.playing && !state.buffering && !state.completed;
  }

  @override
  bool get isReady {
    if (_output case final output? when output.rect.value?.isEmpty ?? true) {
      return false;
    }
    if (_player.getProperty('seeking') != 'no') return false;
    final cached = double.tryParse(
      _player.getProperty('demuxer-cache-duration'),
    );
    return cached != null && cached >= 1 ||
        _player.getProperty('demuxer-cache-idle') == 'yes';
  }

  /// It takes a moment until it begins to load.
  @override
  bool get hasFailed {
    if (_player.getProperty('idle-active') != 'yes') {
      _idleChecks = 0;
      return false;
    }
    return ++_idleChecks > 25;
  }

  @override
  Future<void> seek(Duration position) => _player.seek(position);
}
