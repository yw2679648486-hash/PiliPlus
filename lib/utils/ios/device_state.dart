import 'dart:io' show Platform;

import 'package:PiliPlus/utils/storage_pref.dart';
import 'package:canvas_danmaku/canvas_danmaku.dart' show LimitedTicker;
import 'package:flutter/foundation.dart'
    show kDebugMode, debugPrint, visibleForTesting;
import 'package:flutter/services.dart';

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

  /// Danmaku frame rate while [shouldSavePower].
  static const powerSavingDanmakuFps = 30;

  static ThermalState thermal = ThermalState.nominal;
  static bool isLowPowerMode = false;

  static Future<void> init() async {
    if (!Platform.isIOS) return;
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'onChanged') update(call.arguments as Map);
    });
    try {
      final state = await _channel.invokeMethod<Map>('get');
      if (state != null) update(state);
    } catch (e) {
      if (kDebugMode) debugPrint('IOSDeviceState init: $e');
    }
  }

  @visibleForTesting
  static void update(Map state) {
    thermal = ThermalState.fromIndex(state['thermal'] as int?);
    isLowPowerMode = state['lowPower'] as bool? ?? false;
    applyDanmakuFps();
  }

  static bool get isHot => thermal.index >= ThermalState.serious.index;

  static bool get shouldSavePower =>
      (isHot || isLowPowerMode) && Pref.autoPowerSaving;

  static void applyDanmakuFps() {
    final pref = Pref.danmakuMaxFps;
    LimitedTicker.maxFps = danmakuFps(
      pref: pref,
      savePower: shouldSavePower,
    );
  }

  /// `0` means unlimited.
  @visibleForTesting
  static int danmakuFps({required int pref, required bool savePower}) =>
      savePower && (pref <= 0 || pref > powerSavingDanmakuFps)
      ? powerSavingDanmakuFps
      : pref;
}
