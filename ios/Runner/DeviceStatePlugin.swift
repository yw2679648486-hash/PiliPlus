import Flutter
import UIKit
import VideoToolbox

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
    case "signedBundleId":
      result(Self.signedBundleId)
    case "frameProcessors":
      result(Self.frameProcessors)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  @objc private func stateDidChange() {
    DispatchQueue.main.async { [weak self] in
      self?.channel.invokeMethod("onChanged", arguments: Self.state)
    }
  }

  /// The bundle identifier the app was signed for, without the team prefix.
  ///
  /// Tools that re-sign an app may leave it different from the one in
  /// Info.plist, and iOS seems to look up the owner of the Now Playing card by
  /// this one.
  private static let signedBundleId: String? = {
    typealias CreateFromSelf = @convention(c) (CFAllocator?) -> Unmanaged<CFTypeRef>?
    typealias CopyValue = @convention(c) (
      CFTypeRef, CFString, UnsafeMutableRawPointer?
    ) -> Unmanaged<CFTypeRef>?
    // Not in the iOS SDK, hence looked up at runtime.
    guard
      let security = dlopen(
        "/System/Library/Frameworks/Security.framework/Security", RTLD_LAZY),
      let create = dlsym(security, "SecTaskCreateFromSelf"),
      let copy = dlsym(security, "SecTaskCopyValueForEntitlement"),
      let task = unsafeBitCast(create, to: CreateFromSelf.self)(nil)?
        .takeRetainedValue(),
      let value = unsafeBitCast(copy, to: CopyValue.self)(
        task, "application-identifier" as CFString, nil
      )?.takeRetainedValue() as? String
    else { return nil }
    guard let dot = value.firstIndex(of: ".") else { return value }
    return String(value[value.index(after: dot)...])
  }()

  /// Which of the video effects built into iOS 26 this device supports. They
  /// depend on the chip, which Apple doesn't document.
  private static var frameProcessors: [String: Bool]? {
    #if compiler(>=6.2) && !targetEnvironment(simulator)
      if #available(iOS 26.0, *) {
        return [
          "interpolation": VTLowLatencyFrameInterpolationConfiguration.isSupported,
          "superResolution": VTLowLatencySuperResolutionScalerConfiguration.isSupported,
        ]
      }
    #endif
    return nil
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
