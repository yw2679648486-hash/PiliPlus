import Foundation

/// The indices of the frame buffers that can be rendered to. The one freed
/// first is used first, so that Flutter has time to finish reading it.
final class FreeList {
  private let lock = NSLock()
  private var indices: [Int]

  init(count: Int) {
    indices = Array(0..<count)
  }

  func take() -> Int? {
    lock.lock()
    defer { lock.unlock() }
    return indices.isEmpty ? nil : indices.removeFirst()
  }

  func put(_ index: Int) {
    lock.lock()
    defer { lock.unlock() }
    indices.append(index)
  }
}
