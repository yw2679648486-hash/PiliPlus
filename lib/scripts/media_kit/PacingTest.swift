import CoreVideo
import Foundation
import QuartzCore

/// Only on the test branch: feeds frames like mpv does, and looks at what is
/// shown.
enum PacingTest {
  private final class FakeSession: InterpolationSession {
    let queue = DispatchQueue(label: "fake")
    func prepare(_ buffer: CVPixelBuffer) -> CVPixelBuffer? { return buffer }
    func interpolate(
      _ previous: CVPixelBuffer, _ current: CVPixelBuffer,
      completion: @escaping (CVPixelBuffer?) -> Void
    ) {
      queue.asyncAfter(deadline: .now() + 0.01) { completion(current) }
    }
    func end() {}
  }

  static func schedule() {
    Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { timer in
      let start = NSTemporaryDirectory() + "pacing.start"
      guard FileManager.default.fileExists(atPath: start) else { return }
      timer.invalidate()
      DispatchQueue.global(qos: .userInteractive).async {
        var lines = [String]()
        for (fps, phase, fake, count) in [
          (30.0, 0.0, false, 4), (30, 0.004, false, 4), (30, 0.008, false, 4), (30, 0.012, false, 4),
          (60, 0.008, false, 4), (24, 0, false, 4), (120, 0, false, 4), (30, 0, true, 6), (30, 0.008, true, 6),
        ] { lines.append(run(fps, phase, fake, count)) }
        lines.append("END")
        try? lines.joined(separator: "\n").write(
          toFile: NSTemporaryDirectory() + "pacing.txt", atomically: true, encoding: .utf8)
      }
    }
  }

  private static func run(_ fps: Double, _ phase: Double, _ fake: Bool, _ count: Int) -> String {
    var shown = [Double](), delays = [Double]()
    let interpolator = FrameInterpolator(
      makeSession: fake ? { _, _ in FakeSession() } : nil,
      onPresent: { shown.append(CACurrentMediaTime()) },
      onDelayChanged: { delays.append($0) })
    let buffers: [CVPixelBuffer] = (0..<count).map { _ in
      var b: CVPixelBuffer?
      CVPixelBufferCreate(nil, 320, 180, kCVPixelFormatType_32BGRA, nil, &b)
      return b!
    }
    let free = FreeList(count: count)
    var flushes = 0, lost = 0
    let start = (CACurrentMediaTime() * 60).rounded(.up) / 60 + phase
    let frames = Int(fps * 4)
    for i in 0..<frames {
      let due = start + Double(i) / fps + .random(in: 0...0.003)
      let wait = due - CACurrentMediaTime()
      if wait > 0 { Thread.sleep(forTimeInterval: wait) }
      var index = free.take()
      if index == nil {
        flushes += 1
        interpolator.flush()
        index = free.take()
      }
      guard let index = index else { lost += 1; continue }
      interpolator.push(buffers[index], isNew: true) { free.put(index) }
    }
    Thread.sleep(forTimeInterval: 0.3)
    let info = interpolator.info
    func percent(_ key: String) -> Int { return Int((info[key] as? Double ?? -1) * 100) }
    var gaps = [Int: Int]()
    DispatchQueue.main.sync {
      for (a, b) in zip(shown, shown.dropFirst()) { gaps[Int(((b - a) * 60).rounded()), default: 0] += 1 }
    }
    interpolator.invalidate()
    return "PACING fps=\(fps) phase=\(phase) interpolated=\(fake) pushed=\(frames) shown=\(shown.count) flushes=\(flushes) lost=\(lost) unpaced=\(percent("unpaced"))% paced=\(percent("paced"))% irregular=\(percent("irregular"))% gaps60Hz=\(gaps.sorted { $0.key < $1.key }.map { "\($0.key):\($0.value)" }.joined(separator: " ")) delays=\(delays.map { Int($0 * 1000) }) state=\(info["state"] ?? "") generated=\(info["interpolated"] ?? 0) missed=\(info["missed"] ?? 0)"
  }
}
