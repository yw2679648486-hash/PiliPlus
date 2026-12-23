import Flutter
import UIKit

/// Reports the thermal state and Low Power Mode, so that playback can be made
/// cheaper before iOS starts throttling the device.
final class DeviceStatePlugin: NSObject, FlutterPlugin {
  private static let channelName = "com.example.piliplus/device_state"

  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: channelName,
      binaryMessenger: registrar.messenger()
    )
    let instance = DeviceStatePlugin(channel: channel)
    // The channel's handler retains the plugin.
    registrar.addMethodCallDelegate(instance, channel: channel)
  }

  private let channel: FlutterMethodChannel

  private init(channel: FlutterMethodChannel) {
    self.channel = channel
    super.init()
    // Both may be posted on a background thread.
    for name in [
      ProcessInfo.thermalStateDidChangeNotification,
      Notification.Name.NSProcessInfoPowerStateDidChange,
    ] {
      NotificationCenter.default.addObserver(
        self,
        selector: #selector(stateDidChange),
        name: name,
        object: nil
      )
    }
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "get":
      result(Self.state)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  @objc private func stateDidChange() {
    DispatchQueue.main.async { [weak self] in
      self?.channel.invokeMethod("onChanged", arguments: Self.state)
    }
  }

  private static var state: [String: Any] {
    let info = ProcessInfo.processInfo
    // Not `rawValue`: the order is relied upon by the Dart side.
    let thermal: Int
    switch info.thermalState {
    case .nominal: thermal = 0
    case .fair: thermal = 1
    case .serious: thermal = 2
    case .critical: thermal = 3
    @unknown default: thermal = 0
    }
    return ["thermal": thermal, "lowPower": info.isLowPowerModeEnabled]
  }
}
