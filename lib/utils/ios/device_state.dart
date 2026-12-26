import 'dart:async' show StreamController;
import 'dart:io' show Platform;

import 'package:PiliPlus/utils/ios/frame_interpolation.dart';
import 'package:PiliPlus/utils/storage_pref.dart';
import 'package:canvas_danmaku/canvas_danmaku.dart' show LimitedTicker;
import 'package:flutter/foundation.dart'
    show kDebugMode, debugPrint, visibleForTesting;
import 'package:flutter/services.dart';
import 'package:package_info_plus/package_info_plus.dart';

/// `ProcessInfo.ThermalState`
enum ThermalState {
  nominal('正常'),
  fair('微热'),
  serious('过热'),
  critical('严重过热');

  const ThermalState(this.desc);
  final String desc;

  static ThermalState fromIndex(int? index) =>
      index == null || index < 0 || index >= values.length
      ? nominal
      : values[index];
}

/// Thermal state and Low Power Mode, implemented in
/// `ios/Runner/DeviceStatePlugin.swift`.
abstract final class IOSDeviceState {
  static const _channel = MethodChannel('com.example.piliplus/device_state');

  /// Danmaku frame rate while the device [isHot].
  ///
  /// Moving text is smeared by the distance it covers in a frame, 40 is clearly
  /// better than 30 for little more. Displays that can't show it evenly fall
  /// back to a lower rate.
  static const hotDanmakuFps = 40;

  static final _changes = StreamController<void>.broadcast();

  /// Emits when [shouldSavePower] or [FrameInterpolation.maxPixels] may have
  /// changed.
  static Stream<void> get changes => _changes.stream;

  static ThermalState thermal = ThermalState.nominal;
  static bool isLowPowerMode = false;

  /// Whether videos with AV1 are decoded by the hardware.
  static bool supportsAV1 = false;

  static Future<void> init() async {
    if (!Platform.isIOS) return;
    _channel.setMethodCallHandler((call) async {
      switch (call.method) {
        case 'onChanged':
          update(call.arguments as Map);
        case 'onInterpolationFailed':
          final args = call.arguments as Map;
          if (FrameInterpolation.onFailed(
            width: args['width'] as int,
            height: args['height'] as int,
          )) {
            _changes.add(null);
          }
      }
    });
    try {
      final (state, capabilities) = await (
        _channel.invokeMethod<Map>('get'),
        _channel.invokeMethod<Map>('capabilities'),
      ).wait;
      if (state != null) update(state);
      if (capabilities != null) {
        supportsAV1 = capabilities['av1'] == true;
        FrameInterpolation.supports1080p =
            capabilities['interpolates1080p'] == true;
      }
    } catch (e) {
      if (kDebugMode) debugPrint('IOSDeviceState init: $e');
    }
  }

  /// Tells whether iOS can open the app from the Now Playing card (lock screen,
  /// Control Center, Dynamic Island), `null` if unknown.
  static Future<String?> nowPlayingInfo() async {
    if (!Platform.isIOS) return null;
    try {
      final (signed, status) = await (
        _channel.invokeMethod<String>('signedBundleId'),
        playbackStatus(),
      ).wait;
      final info = await PackageInfo.fromPlatform();
      final lines = [
        ?describeAudioSession(status),
        if (signed != null)
          describeSigning(signed: signed, bundle: info.packageName),
      ];
      return lines.isEmpty ? null : lines.join('\n');
    } catch (e) {
      if (kDebugMode) debugPrint('nowPlayingInfo: $e');
      return null;
    }
  }

  /// Battery and sound output: `battery` in percent, `charging`, `route`,
  /// `sampleRate`, `category`, `mixes`.
  static Future<Map?> playbackStatus() async {
    if (!Platform.isIOS) return null;
    try {
      return await _channel.invokeMethod<Map>('playbackStatus');
    } catch (e) {
      if (kDebugMode) debugPrint('playbackStatus: $e');
      return null;
    }
  }

  /// Whether iOS regards the app as the one that is playing. It shows no card
  /// for sound that mixes with that of other apps.
  @visibleForTesting
  static String? describeAudioSession(Map? status) {
    if (status == null) return null;
    final isMain =
        status['category'] == 'AVAudioSessionCategoryPlayback' &&
        status['mixes'] != true;
    return isMain
        ? '声音：独占播放，会显示播放卡片和灵动岛'
        : '声音：与其他应用混合（${status['category']}），不会显示播放卡片和灵动岛';
  }

  /// Support for the frame interpolation and super resolution of the system.
  static Future<String?> frameProcessorInfo() async {
    if (!Platform.isIOS) return null;
    try {
      return describeFrameProcessors(
        await _channel.invokeMethod<Map>('frameProcessors'),
      );
    } catch (e) {
      if (kDebugMode) debugPrint('frameProcessorInfo: $e');
      return null;
    }
  }

  @visibleForTesting
  static String describeFrameProcessors(Map? supported) {
    if (supported == null) return '需要 iOS 26 或更高版本';
    String desc(String key) => supported[key] == true ? '支持' : '不支持';
    return '插帧：${desc('interpolation')}，'
        '超分：${desc('superResolution')}';
  }

  @visibleForTesting
  static String describeSigning({
    required String signed,
    required String bundle,
  }) => signed == bundle
      ? '签名正常（$bundle）'
      : '签名与应用不一致，点击通知栏或锁屏的播放卡片可能打不开应用\n'
            '签名 ID：$signed\n应用 ID：$bundle\n'
            '重签时请让两者相同';

  @visibleForTesting
  static void update(Map state) {
    thermal = ThermalState.fromIndex(state['thermal'] as int?);
    isLowPowerMode = state['lowPower'] as bool? ?? false;
    applyDanmakuFps();
    _changes.add(null);
  }

  static bool get isHot => thermal.index >= ThermalState.serious.index;

  static bool get shouldSavePower =>
      (isHot || isLowPowerMode) && Pref.autoPowerSaving;

  static void applyDanmakuFps() {
    final pref = Pref.danmakuMaxFps;
    LimitedTicker.maxFps = danmakuFps(
      pref: pref,
      // Low Power Mode already limits the display to 60Hz
      isHot: isHot && Pref.autoPowerSaving,
    );
  }

  /// `0` means unlimited.
  @visibleForTesting
  static int danmakuFps({required int pref, required bool isHot}) =>
      isHot && (pref <= 0 || pref > hotDanmakuFps) ? hotDanmakuFps : pref;
}
