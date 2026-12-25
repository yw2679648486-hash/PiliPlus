import CoreVideo
import Foundation
import QuartzCore
import UIKit

/// Computes the frame in the middle of two others.
protocol InterpolationSession: AnyObject {
  /// Copies a rendered frame to the format needed by `interpolate`.
  func prepare(_ buffer: CVPixelBuffer) -> CVPixelBuffer?

  /// Calls back on any thread, with `nil` if it failed.
  func interpolate(
    _ previous: CVPixelBuffer,
    _ current: CVPixelBuffer,
    completion: @escaping (CVPixelBuffer?) -> Void
  )

  func end()
}

/// Doubles the frame rate of 20-45 fps videos.
///
/// The frame between two others can only be computed once the second is there,
/// so frames are shown a little late, and the sound is delayed as much.
///
/// All frames go through here while interpolation is turned on, including those
/// of videos that can't be interpolated, which are shown right away.
final class FrameInterpolator: NSObject {
  typealias SessionFactory = (_ width: Int, _ height: Int) throws ->
    InterpolationSession

  /// Posted on the main thread when it stops for the current size, with
  /// `reason`, `width` and `height`.
  static let didFail = Notification.Name("MediaKitVideoFrameInterpolationDidFail")

  /// The time given to computing a frame.
  static let budget = 0.028
  static let periods = (1.0 / 45)...(1.0 / 18)

  private static let maxAttempts = 3
  /// Pairs of frames after which the speed is judged.
  private static let window = 120

  private struct Entry {
    let time: Double
    let buffer: CVPixelBuffer
    let release: (() -> Void)?

    var isInterpolated: Bool { return release == nil }
  }

  private enum State {
    case idle
    case preparing
    case ready(InterpolationSession)
    /// Trying again won't help for this size.
    case failed(String)
  }

  // Any thread, protected by `lock`.
  private let lock = NSRecursiveLock()
  private var queue = [Entry]()
  private var displayed: Entry?
  private var generation = 0
  private var state = State.idle
  private var size = (width: 0, height: 0)
  private var isBusy = false
  private var isInBackground = false
  private var isInvalidated = false
  private var attempts = 0
  private var pairs = 0
  private var missed = 0
  private var interpolated = 0
  private var totalMissed = 0
  private var latency = 0.0

  // The rendering thread.
  private var clock = FrameClock()
  private var previous: CVPixelBuffer?
  private var lastTime = 0.0
  private var delay = 0.0

  // The main thread.
  private var displayLink: CADisplayLink?

  private let makeSession: SessionFactory
  private let onPresent: () -> Void
  private let onDelayChanged: (Double) -> Void
  private let sessionQueue = DispatchQueue(
    label: "media_kit_video.interpolation", qos: .userInitiated)

  /// `onPresent` is called on the main thread when `current` changed.
  init(
    makeSession: @escaping SessionFactory,
    onPresent: @escaping () -> Void,
    onDelayChanged: @escaping (Double) -> Void
  ) {
    self.makeSession = makeSession
    self.onPresent = onPresent
    self.onDelayChanged = onDelayChanged
    super.init()
    let center = NotificationCenter.default
    center.addObserver(
      self, selector: #selector(didEnterBackground),
      name: UIApplication.didEnterBackgroundNotification, object: nil)
    center.addObserver(
      self, selector: #selector(willEnterForeground),
      name: UIApplication.willEnterForegroundNotification, object: nil)
  }

  /// The frame to show.
  var current: CVPixelBuffer? {
    return locked { displayed?.buffer }
  }

  var info: [String: Any] {
    return locked {
      var info: [String: Any] = [
        "width": size.width,
        "height": size.height,
        "interpolated": interpolated,
        "missed": totalMissed,
        "latency": latency,
      ]
      switch state {
      case .idle: info["state"] = "idle"
      case .preparing: info["state"] = "preparing"
      case .ready: info["state"] = delayIsOn ? "active" : "idle"
      case .failed(let reason):
        info["state"] = "failed"
        info["reason"] = reason
      }
      return info
    }
  }

  // Mirrors `delay > 0` for other threads.
  private var delayIsOn = false

  // MARK: Rendering thread

  /// Takes a rendered frame. `release` is called when it can be overwritten.
  ///
  /// `isNew` is false when the last frame was only drawn again.
  func push(
    _ buffer: CVPixelBuffer, isNew: Bool, release: @escaping () -> Void
  ) {
    let now = CACurrentMediaTime()
    guard isNew else {
      lastTime = max(now, lastTime)
      enqueue(Entry(time: lastTime, buffer: buffer, release: release))
      return
    }

    let (time, isNext) = clock.tick(now)
    let session = usableSession(
      width: CVPixelBufferGetWidth(buffer),
      height: CVPixelBufferGetHeight(buffer)
    )
    updateDelay(isInterpolating: session != nil)

    let next = session?.prepare(buffer)
    if let session = session, let next = next, let previous = previous,
      isNext, let period = clock.period
    {
      interpolate(
        session, previous, next, showAt: time + delay - period / 2)
    }
    previous = next

    lastTime = max(time + delay, lastTime)
    enqueue(Entry(time: lastTime, buffer: buffer, release: release))
  }

  /// The session, if the video needs it and it is ready.
  private func usableSession(width: Int, height: Int) -> InterpolationSession? {
    guard let period = clock.period, FrameInterpolator.periods.contains(period)
    else { return nil }
    return locked {
      if isInBackground || isInvalidated { return nil }
      if size != (width, height) {
        endSession()
        size = (width, height)
        attempts = 0
      }
      switch state {
      case .ready(let session): return session
      case .preparing, .failed: return nil
      case .idle:
        startSession()
        return nil
      }
    }
  }

  private func updateDelay(isInterpolating: Bool) {
    var newDelay = 0.0
    if isInterpolating, let period = clock.period {
      newDelay = period / 2 + FrameInterpolator.budget
      // The sound would have to be adjusted all the time.
      if delay > 0, abs(newDelay - delay) < 0.004 { return }
    }
    guard newDelay != delay else { return }
    delay = newDelay
    locked { delayIsOn = newDelay > 0 }
    // Frames wait for the next refresh of the screen, half of one on average.
    onDelayChanged(newDelay > 0 ? newDelay + 0.008 : 0)
  }

  private func interpolate(
    _ session: InterpolationSession, _ previous: CVPixelBuffer,
    _ next: CVPixelBuffer, showAt time: Double
  ) {
    let generation: Int? = locked {
      pairs += 1
      if isBusy {
        miss()
        judgeSpeed()
        return nil
      }
      isBusy = true
      return self.generation
    }
    guard let generation = generation else { return }

    let start = CACurrentMediaTime()
    session.interpolate(previous, next) { [weak self] buffer in
      guard let self = self else { return }
      let now = CACurrentMediaTime()
      self.lock.lock()
      defer { self.lock.unlock() }
      guard generation == self.generation else { return }
      self.isBusy = false
      guard let buffer = buffer else {
        self.sessionFailed()
        return
      }
      self.attempts = 0
      self.latency += (now - start - self.latency) * 0.1
      // Too late, even if the next one hasn't been shown yet.
      if now > time + 0.008 || time <= self.displayed?.time ?? 0 {
        self.miss()
      } else {
        self.enqueue(Entry(time: time, buffer: buffer, release: nil))
      }
      self.judgeSpeed()
    }
  }

  // MARK: Session, with the lock held

  private func startSession() {
    state = .preparing
    generation += 1
    isBusy = false
    pairs = 0
    missed = 0
    let generation = self.generation
    let (width, height) = size
    // Loading the model takes longer than a frame.
    sessionQueue.async { [weak self, makeSession] in
      let result = Result { try makeSession(width, height) }
      guard let self = self else {
        (try? result.get())?.end()
        return
      }
      self.locked {
        guard generation == self.generation, !self.isInvalidated else {
          (try? result.get())?.end()
          return
        }
        switch result {
        case .success(let session): self.state = .ready(session)
        case .failure(let error): self.fail("\(error)")
        }
      }
    }
  }

  private func endSession() {
    if case .ready(let session) = state {
      // It waits for the frame that is being computed.
      sessionQueue.async { session.end() }
    }
    state = .idle
    generation += 1
    isBusy = false
  }

  private func sessionFailed() {
    endSession()
    attempts += 1
    if isInBackground { attempts = 0 }
    if attempts >= FrameInterpolator.maxAttempts {
      fail("error")
    }
  }

  private func fail(_ reason: String) {
    state = .failed(reason)
    let info: [String: Any] = [
      "reason": reason, "width": size.width, "height": size.height,
    ]
    DispatchQueue.main.async {
      NotificationCenter.default.post(
        name: FrameInterpolator.didFail, object: nil, userInfo: info)
    }
  }

  private func miss() {
    missed += 1
    totalMissed += 1
  }

  private func judgeSpeed() {
    guard pairs >= FrameInterpolator.window else { return }
    if missed * 5 > pairs * 2 {
      endSession()
      fail("slow")
    }
    pairs = 0
    missed = 0
  }

  // MARK: Presentation

  private func enqueue(_ entry: Entry) {
    // `nil` if it has to wait.
    let limit: Double? = locked {
      // A frame in between is ready after the one that follows it was queued.
      let index = queue.firstIndex { $0.time > entry.time } ?? queue.count
      queue.insert(entry, at: index)
      // The display link stops there, Picture in Picture goes on.
      if isInBackground { return .infinity }
      let soon = CACurrentMediaTime() + 0.002
      return queue.count == 1 && entry.time <= soon ? soon : nil
    }
    DispatchQueue.main.async { [weak self] in
      if let limit = limit {
        self?.present(until: limit)
      } else {
        self?.startDisplayLink()
      }
    }
  }

  private func startDisplayLink() {
    if locked({ isInvalidated }) { return }
    if displayLink == nil {
      let link = CADisplayLink(
        target: DisplayLinkTarget(self),
        selector: #selector(DisplayLinkTarget.tick(_:)))
      link.add(to: .main, forMode: .common)
      displayLink = link
    }
    displayLink?.isPaused = false
  }

  fileprivate func tick(_ link: CADisplayLink) {
    // Never early, or frames in between would have less time to be computed.
    present(until: link.timestamp)
    if locked({ queue.isEmpty }) {
      link.isPaused = true
    }
  }

  private func present(until time: Double) {
    let isChanged: Bool = locked {
      let count = queue.prefix { $0.time <= time }.count
      guard count > 0, !isInvalidated else { return false }
      displayed?.release?()
      for entry in queue[..<(count - 1)] {
        entry.release?()
        // Computed, but too late for the screen.
        if entry.isInterpolated { miss() }
      }
      let entry = queue[count - 1]
      if entry.isInterpolated { interpolated += 1 }
      displayed = entry
      queue.removeFirst(count)
      return true
    }
    if isChanged { onPresent() }
  }

  // MARK: Life cycle

  /// Stops for good. Returns the frame on display.
  @discardableResult
  func invalidate() -> CVPixelBuffer? {
    NotificationCenter.default.removeObserver(self)
    let buffer: CVPixelBuffer? = locked {
      isInvalidated = true
      endSession()
      let last = queue.last?.buffer ?? displayed?.buffer
      queue = []
      return last
    }
    // The main thread owns it. Not `self`, which may be deallocating.
    let link = displayLink
    DispatchQueue.main.async { link?.invalidate() }
    return buffer
  }

  @objc private func didEnterBackground() {
    locked { isInBackground = true }
    present(until: .infinity)
  }

  @objc private func willEnterForeground() {
    locked { isInBackground = false }
  }

  private func locked<T>(_ body: () throws -> T) rethrows -> T {
    lock.lock()
    defer { lock.unlock() }
    return try body()
  }
}

/// `CADisplayLink` retains its target.
private final class DisplayLinkTarget: NSObject {
  private weak var interpolator: FrameInterpolator?

  init(_ interpolator: FrameInterpolator) {
    self.interpolator = interpolator
  }

  @objc func tick(_ link: CADisplayLink) {
    guard let interpolator = interpolator else {
      link.invalidate()
      return
    }
    interpolator.tick(link)
  }
}
