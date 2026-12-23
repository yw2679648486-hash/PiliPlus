import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show MethodChannel;

/// Frame interpolation of iOS 26, added to media_kit_video by
/// `lib/scripts/media_kit`.
abstract final class FrameInterpolation {
  static const _channel = MethodChannel('com.alexmercerind/media_kit_video');

  /// What the system can interpolate, and the phone in time.
  static const maxPixels = 1280 * 720;

  /// Whether to interpolate a video of [fps] frames per second, played at
  /// [speed]. Unknown is worth a try, the native side measures it.
  static bool isUseful({required double? fps, double speed = 1}) =>
      fps == null || fps <= 0 || fps * speed <= 45;

  static Future<void> setEnabled(int handle, bool enabled) async {
    try {
      await _channel.invokeMethod('VideoOutputManager.SetFrameInterpolation', {
        'handle': handle.toString(),
        'enabled': enabled,
      });
    } catch (e) {
      if (kDebugMode) debugPrint('FrameInterpolation: $e');
    }
  }

  static Future<String> status(int handle) async {
    try {
      return describe(
        await _channel.invokeMethod<Map>(
          'VideoOutputManager.FrameInterpolationInfo',
          {'handle': handle.toString()},
        ),
      );
    } catch (e) {
      return '$e';
    }
  }

  @visibleForTesting
  static String describe(Map? info) {
    if (info == null) return '未运行';
    final size = '${info['width']}x${info['height']}';
    final latency = ((info['latency'] as num? ?? 0) * 1000).round();
    final count =
        '已生成${info['interpolated']}帧，来不及显示${info['missed']}帧，'
        '每帧耗时$latency毫秒';
    return switch (info['state']) {
      'active' => '运行中（$size），$count',
      'preparing' => '正在准备（$size）',
      'failed' => switch (info['reason']) {
        'unsupported' => '系统不支持，需要 iOS 26 或更高版本',
        'size' => '系统不支持这个画面尺寸（$size）',
        'slow' => '手机来不及计算，已停止（$size），$count',
        'error' => '连续出错，已停止（$size）',
        final reason => '启动失败（$size）：$reason',
      },
      _ => '等待稳定的 20～45 帧画面',
    };
  }
}
