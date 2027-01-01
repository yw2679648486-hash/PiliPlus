/// Decides at which refresh of the screen a frame is shown.
///
/// A frame that is ready about when the screen refreshes would make it in time
/// or not by chance. 30 fps would be shown for 1 or 3 refreshes instead of 2
/// all the time then, until the video is started or sought again. So if the
/// frame rate fits the screen, frames keep their distance to the previous one,
/// even if they have to wait for one more refresh.
///
/// Times are in seconds.
struct FramePacing {
  private var shown: (time: Double, at: Double)?

  /// The refreshes a frame may be shown late, before others are skipped.
  private static let maxLate = 1.5

  mutating func reset() {
    shown = nil
  }

  /// `times` of the waiting frames, in order. Returns how many of them to take
  /// at the refresh `now`, of which the last is to be shown.
  mutating func take(_ times: [Double], now: Double, refresh: Double) -> Int {
    let due = times.prefix { $0 <= now }.count
    guard due > 0 else { return 0 }
    guard refresh > 0 else {
      shown = (times[due - 1], now)
      return due
    }

    let maxLate = refresh * FramePacing.maxLate
    var count = 1
    // The screen may also be too slow for all of them.
    while count < due,
      now - times[count - 1] >= maxLate
        || times[count] - times[count - 1] < refresh * 0.75
    {
      count += 1
    }
    let time = times[count - 1]
    if let shown = shown,
      let refreshes = FramePacing.refreshes(in: time - shown.time, of: refresh)
    {
      let turn = shown.at + refreshes * refresh
      if now < turn - refresh / 2, turn - time < maxLate { return 0 }
    }
    shown = (time, now)
    return count
  }

  /// How many refreshes `interval` takes, `nil` if it isn't a multiple.
  static func refreshes(in interval: Double, of refresh: Double) -> Double? {
    let count = (interval / refresh).rounded()
    guard count >= 1, count <= 6,
      abs(interval - count * refresh) < refresh * 0.1
    else { return nil }
    return count
  }
}

/// Measures how many of the last frames were shown for too long or too short.
struct FrameEvenness {
  /// If each had been shown at the next refresh after it was ready.
  private(set) var unpaced = 0.0
  private(set) var paced = 0.0
  /// Frames that were ready at another time than expected.
  private(set) var irregular = 0.0

  private var last: (time: Double, next: Double, at: Double)?

  /// A frame for `time`, ready at `ready`, is shown at the refresh `now`.
  mutating func add(
    time: Double, ready: Double, isNext: Bool, now: Double, refresh: Double
  ) {
    guard refresh > 0 else { return }
    let next = now - ((now - ready) / refresh).rounded(.down) * refresh
    defer { last = (time, next, now) }
    guard let last = last, now - last.at < 0.25 else { return }
    FrameEvenness.update(&irregular, !isNext)
    guard
      let count = FramePacing.refreshes(in: time - last.time, of: refresh)
    else { return }
    func isOff(_ interval: Double) -> Bool {
      return abs(interval - count * refresh) > refresh / 2
    }
    FrameEvenness.update(&unpaced, isOff(next - last.next))
    FrameEvenness.update(&paced, isOff(now - last.at))
  }

  /// Over about 100 frames.
  private static func update(_ value: inout Double, _ isSet: Bool) {
    value += ((isSet ? 1 : 0) - value) * 0.01
  }
}
