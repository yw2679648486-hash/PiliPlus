/// Derives the frame rate from when frames arrive, and evens out the arrival.
///
/// Times are in seconds.
struct FrameClock {
  /// The time between frames, `nil` until it is known to be steady.
  private(set) var period: Double?

  private var last: Double?
  private var history = [Double]()
  private var misses = 0

  private static let historySize = 8
  private static let maxMisses = 8

  mutating func reset() {
    self = FrameClock()
  }

  /// Registers a frame that arrived at [now]. Returns when it should have, and
  /// whether it directly follows the previous one.
  mutating func tick(_ now: Double) -> (time: Double, isNext: Bool) {
    guard let last = last else {
      self.last = now
      return (now, false)
    }
    let interval = now - last
    self.last = now
    // Paused, or seeking.
    guard interval > 0, interval < 0.25 else {
      return (now, false)
    }

    guard let period = period else {
      history.append(interval)
      if history.count > FrameClock.historySize {
        history.removeFirst()
      }
      self.period = FrameClock.steadyPeriod(history)
      return (now, false)
    }

    let error = interval - period
    guard abs(error) < period / 2 else {
      // A dropped frame, or another frame rate if it goes on.
      misses += 1
      if misses >= FrameClock.maxMisses {
        self.period = nil
        history = []
        misses = 0
      }
      return (now, false)
    }
    misses = 0
    self.period = period + error * 0.02
    let time = last + period + error * 0.1
    self.last = time
    return (time, true)
  }

  private static func steadyPeriod(_ history: [Double]) -> Double? {
    guard history.count >= historySize else { return nil }
    let median = history.sorted()[history.count / 2]
    let steady = history.filter { abs($0 - median) < median * 0.25 }
    guard steady.count >= historySize - 2 else { return nil }
    return steady.reduce(0, +) / Double(steady.count)
  }
}
