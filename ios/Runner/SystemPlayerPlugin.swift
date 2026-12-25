import AVFoundation
import Flutter
import UIKit

/// Plays videos with AVPlayer, shown by a layer that the system draws without
/// the app: `lib/plugin/system_player/system_player.dart`.
final class SystemPlayerPlugin: NSObject, FlutterPlugin {
  private static let name = "com.example.piliplus/system_player"

  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: name, binaryMessenger: registrar.messenger())
    let instance = SystemPlayerPlugin(channel: channel)
    // The channel's handler retains the plugin.
    registrar.addMethodCallDelegate(instance, channel: channel)
    registrar.register(SystemPlayerViewFactory(plugin: instance), withId: name)
  }

  private let channel: FlutterMethodChannel
  private var player: AVPlayer?
  /// Tells the player on the other side from one that was closed.
  private var id = 0
  private var rate: Float = 1
  private var timeObserver: Any?
  private var observations = [NSKeyValueObservation]()
  private weak var view: SystemPlayerView?

  private init(channel: FlutterMethodChannel) {
    self.channel = channel
    super.init()
    let center = NotificationCenter.default
    center.addObserver(
      self, selector: #selector(didEnterBackground),
      name: UIApplication.didEnterBackgroundNotification, object: nil)
    center.addObserver(
      self, selector: #selector(willEnterForeground),
      name: UIApplication.willEnterForegroundNotification, object: nil)
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any]
    switch call.method {
    case "open":
      guard let args = args, let id = args["id"] as? Int,
        let url = (args["url"] as? String).flatMap(URL.init(string:))
      else { return result(FlutterMethodNotImplemented) }
      open(
        id: id, url: url,
        headers: args["headers"] as? [String: String] ?? [:],
        position: args["position"] as? Int ?? 0)
      result(nil)
    case "play":
      play()
      result(nil)
    case "pause":
      player?.pause()
      result(nil)
    case "setRate":
      rate = (args?["rate"] as? NSNumber)?.floatValue ?? 1
      if let player = player, player.rate != 0 { play() }
      result(nil)
    case "seek":
      guard let player = player else { return result(nil) }
      player.seek(
        to: Self.time(args?["position"] as? Int ?? 0),
        toleranceBefore: .zero, toleranceAfter: .zero
      ) { _ in DispatchQueue.main.async { result(nil) } }
    case "info":
      result(info)
    case "close":
      // Another one may have been opened since.
      if args?["id"] as? Int == id { close() }
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  fileprivate func attach(_ view: SystemPlayerView) {
    self.view = view
    view.playerLayer.player = player
  }

  // MARK: Player

  private func open(
    id: Int, url: URL, headers: [String: String], position: Int
  ) {
    close()
    self.id = id
    rate = 1
    // The key isn't documented, but the servers want to know the page, and
    // there is no other way to tell them.
    let asset = AVURLAsset(
      url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": headers])
    let item = AVPlayerItem(asset: asset)
    // Speech stays clear when the speed is changed.
    item.audioTimePitchAlgorithm = .timeDomain
    let player = AVPlayer(playerItem: item)
    // Another device can't reach the playlists.
    player.allowsExternalPlayback = false
    if #available(iOS 15.0, *) {
      player.audiovisualBackgroundPlaybackPolicy = .continuesIfPossible
    }
    if position > 0 {
      player.seek(to: Self.time(position))
    }
    self.player = player
    view?.playerLayer.player = player

    observations = [
      item.observe(\.status) { [weak self] _, _ in self?.sendState() },
      item.observe(\.presentationSize) { [weak self] _, _ in self?.sendState() },
      player.observe(\.timeControlStatus) { [weak self] _, _ in
        self?.sendState()
      },
    ]
    timeObserver = player.addPeriodicTimeObserver(
      forInterval: CMTime(value: 1, timescale: 10), queue: .main
    ) { [weak self] time in
      guard let self = self, time.isNumeric else { return }
      self.send(["position": Self.milliseconds(time)])
    }
    let center = NotificationCenter.default
    center.addObserver(
      self, selector: #selector(didEnd),
      name: .AVPlayerItemDidPlayToEndTime, object: item)
    center.addObserver(
      self, selector: #selector(didFail),
      name: .AVPlayerItemFailedToPlayToEndTime, object: item)
  }

  private func play() {
    guard let player = player else { return }
    if #available(iOS 16.0, *) {
      player.defaultRate = rate
      player.play()
    } else {
      player.rate = rate
    }
  }

  private func close() {
    guard let player = player else { return }
    observations = []
    if let observer = timeObserver { player.removeTimeObserver(observer) }
    timeObserver = nil
    let center = NotificationCenter.default
    center.removeObserver(
      self, name: .AVPlayerItemDidPlayToEndTime, object: nil)
    center.removeObserver(
      self, name: .AVPlayerItemFailedToPlayToEndTime, object: nil)
    player.pause()
    player.replaceCurrentItem(with: nil)
    view?.playerLayer.player = nil
    self.player = nil
  }

  private func send(_ event: [String: Any]) {
    var event = event
    event["id"] = id
    channel.invokeMethod("onEvent", arguments: event)
  }

  private func sendState() {
    // They change on any thread.
    DispatchQueue.main.async { [weak self] in
      guard let self = self, let player = self.player,
        let item = player.currentItem
      else { return }
      var event: [String: Any] = [
        "ready": item.status == .readyToPlay,
        "playing": player.timeControlStatus != .paused,
        "buffering": player.timeControlStatus
          == .waitingToPlayAtSpecifiedRate,
        "width": Int(item.presentationSize.width),
        "height": Int(item.presentationSize.height),
      ]
      if item.duration.isNumeric {
        event["duration"] = Self.milliseconds(item.duration)
      }
      if item.status == .failed {
        event["error"] = Self.describe(item.error, item.errorLog())
      }
      self.send(event)
    }
  }

  @objc private func didEnd() {
    DispatchQueue.main.async { [weak self] in self?.send(["ended": true]) }
  }

  @objc private func didFail(_ notification: Notification) {
    let error =
      notification.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey]
      as? Error
    DispatchQueue.main.async { [weak self] in
      guard let self = self else { return }
      self.send([
        "error": Self.describe(error, self.player?.currentItem?.errorLog())
      ])
    }
  }

  private static func describe(
    _ error: Error?, _ log: AVPlayerItemErrorLog?
  ) -> String {
    var lines = [String]()
    if let error = error as NSError? {
      lines.append("\(error.domain) \(error.code) \(error.localizedDescription)")
      if let cause = error.userInfo[NSUnderlyingErrorKey] as? NSError {
        lines.append("\(cause.domain) \(cause.code)")
      }
    }
    if let event = log?.events.last {
      lines.append(
        "\(event.errorDomain) \(event.errorStatusCode) "
          + (event.errorComment ?? ""))
    }
    return lines.isEmpty ? "unknown" : lines.joined(separator: "\n")
  }

  private var info: [String: Any]? {
    guard let player = player, let item = player.currentItem else { return nil }
    var info: [String: Any] = [
      "readyForDisplay": view?.playerLayer.isReadyForDisplay ?? false,
      "width": Int(item.presentationSize.width),
      "height": Int(item.presentationSize.height),
      "rate": player.rate,
    ]
    // One for every time the bitrate or the server changes.
    if let events = item.accessLog()?.events, let last = events.last {
      info["dropped"] = events.reduce(0) { $0 + max(0, $1.numberOfDroppedVideoFrames) }
      info["stalls"] = events.reduce(0) { $0 + max(0, $1.numberOfStalls) }
      info["observedBitrate"] = last.observedBitrate
      info["startup"] = events.first?.startupTime
    }
    let position = item.currentTime()
    for range in item.loadedTimeRanges.map(\.timeRangeValue)
    where range.containsTime(position) {
      info["buffered"] = (range.end - position).seconds
    }
    for track in item.tracks {
      guard let track = track.assetTrack, track.mediaType == .video,
        let any = track.formatDescriptions.first
      else { continue }
      let format = any as! CMFormatDescription
      let type = CMFormatDescriptionGetMediaSubType(format)
      info["codec"] = String(
        [24, 16, 8, 0].map {
          Character(UnicodeScalar(UInt8(type >> $0 & 0xff)))
        })
    }
    return info
  }

  // MARK: Background

  // The sound only goes on without a layer.
  @objc private func didEnterBackground() {
    view?.playerLayer.player = nil
  }

  @objc private func willEnterForeground() {
    view?.playerLayer.player = player
  }

  private static func time(_ milliseconds: Int) -> CMTime {
    return CMTime(value: Int64(milliseconds), timescale: 1000)
  }

  private static func milliseconds(_ time: CMTime) -> Int {
    return Int(time.seconds * 1000)
  }
}

final class SystemPlayerView: UIView {
  override class var layerClass: AnyClass { return AVPlayerLayer.self }

  var playerLayer: AVPlayerLayer { return layer as! AVPlayerLayer }
}

private final class SystemPlayerViewFactory: NSObject,
  FlutterPlatformViewFactory
{
  private weak var plugin: SystemPlayerPlugin?

  init(plugin: SystemPlayerPlugin) {
    self.plugin = plugin
  }

  func create(
    withFrame frame: CGRect, viewIdentifier viewId: Int64, arguments args: Any?
  ) -> FlutterPlatformView {
    let view = SystemPlayerView(frame: frame)
    view.backgroundColor = .black
    view.playerLayer.videoGravity = .resizeAspect
    // Controls and danmaku are drawn above it by Flutter.
    view.isUserInteractionEnabled = false
    plugin?.attach(view)
    return PlatformView(view)
  }

  private final class PlatformView: NSObject, FlutterPlatformView {
    private let _view: UIView

    init(_ view: UIView) {
      _view = view
    }

    func view() -> UIView {
      return _view
    }
  }
}
