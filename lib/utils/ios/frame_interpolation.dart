import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show MethodChannel;

/// Frame interpolation of iOS 26, added to media_kit_video by
/// `lib/scripts/media_kit`.
abstract final class FrameInterpolation {
  static const _channel = MethodChannel('com.alexmercerind/media_kit_video');

  static const _maxPixels1080 = 1920 * 1080;
  static const _maxPixels720 = 1280 * 720;

  /// What the system can interpolate, and the phone in time.
  static int get maxPixels => _maxPixels;
  static int _maxPixels = _maxPixels720;

  /// Whether the system does so for 1080p, iOS 26 only does for 720p.
  static set supports1080p(bool value) =>
      _maxPixels = value ? _maxPixels1080 : _maxPixels720;

  /// It stopped at [width]x[height]. Returns whether to go on with less, which
  /// is kept until the app is started again: the phone won't become faster.
  static bool onFailed({required int width, required int height}) {
    if (_maxPixels == _maxPixels720 || width * height <= _maxPixels720) {
      return false;
    }
    _maxPixels = _maxPixels720;
    return true;
  }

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

  /// Also tells how evenly frames are shown, with or without interpolation.
  static Future<Map?> info(int handle) async {
    try {
      return await _channel.invokeMethod<Map>(
        'VideoOutputManager.FrameInterpolationInfo',
        {'handle': handle.toString()},
      );
    } catch (e) {
      if (kDebugMode) debugPrint('FrameInterpolation: $e');
      return null;
    }
  }

  /// Of the last 100 frames or so, in percent: those that would have been on
  /// the screen for too long or too short, those that were, and those that came
  /// at another time than expected.
  static ({double unpaced, double paced, double irregular})? evenness(
    Map? info,
  ) {
    if (info?['paced'] is! num) return null;
    double read(String key) => (info![key] as num? ?? 0) * 100;
    return (
      unpaced: read('unpaced'),
      paced: read('paced'),
      irregular: read('irregular'),
    );
  }

  static String? describeEvenness(Map? info) {
    final values = evenness(info);
    if (values == null) return null;
    return '${values.paced.round()}% 的帧长短不一'
        '（校准前 ${values.unpaced.round()}%），'
        '${values.irregular.round()}% 没按时到';
  }

  static String describe(Map? info) {
    if (info == null || info['state'] == 'off') return '未运行';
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
