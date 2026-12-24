import Flutter
import UIKit

/// Lets iOS download files, which goes on while the app is suspended.
///
/// A file is requested in parts. All of them are handed over at once, iOS needs
/// no help from the app until the last one is done. What is there already is
/// never lost: a part is appended to the file as soon as it is complete and the
/// ones before it are.
final class SystemDownloadPlugin: NSObject, FlutterPlugin {
  private static let channelName = "com.example.piliplus/system_download"

  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: channelName,
      binaryMessenger: registrar.messenger()
    )
    let instance = SystemDownloadPlugin()
    registrar.addMethodCallDelegate(instance, channel: channel)
    PartDownloader.shared.onEvent = { method, arguments in
      DispatchQueue.main.async {
        channel.invokeMethod(method, arguments: arguments)
      }
    }
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let arguments = call.arguments as? [String: Any] ?? [:]
    func reply(_ value: Any?) {
      DispatchQueue.main.async { result(value) }
    }
    if call.method == "stayAwake" {
      PartDownloader.shared.stayAwake()
      return result(nil)
    }
    if call.method == "running" {
      return PartDownloader.shared.running { reply($0) }
    }
    guard let path = arguments["path"] as? String else {
      return result(
        FlutterError(code: "arguments", message: "no path", details: nil))
    }
    switch call.method {
    case "prepare":
      PartDownloader.shared.prepare(path) { reply($0) }
    case "start":
      guard let url = (arguments["url"] as? String).flatMap(URL.init(string:)),
        let headers = arguments["headers"] as? [String: String],
        let total = (arguments["total"] as? NSNumber)?.int64Value
      else {
        return result(
          FlutterError(code: "arguments", message: "start", details: nil))
      }
      PartDownloader.shared.start(
        path, url: url, headers: headers, total: total
      ) { reply($0) }
    case "cancel":
      PartDownloader.shared.cancel(path) { reply(nil) }
    case "discard":
      PartDownloader.shared.discard(path) { reply(nil) }
    default:
      result(FlutterMethodNotImplemented)
    }
  }
}

final class PartDownloader: NSObject, URLSessionDownloadDelegate {
  static let shared = PartDownloader()

  static let identifier = "com.example.piliplus.downloads"
  /// What is lost at most when a download is interrupted.
  private static let partSize: Int64 = 16 * 1024 * 1024

  var onEvent: ((String, [String: Any]) -> Void)?

  /// Everything below is only used on this queue.
  private let queue = DispatchQueue(label: "PartDownloader")
  private var session: URLSession!
  private var jobs = [String: Job]()

  /// The tasks of an earlier run of the app are known.
  private var isReady = false
  private var waiting = [() -> Void]()

  private final class Job {
    init(total: Int64) { self.total = total }
    let total: Int64
    /// Otherwise it only holds the end of a task of an earlier run.
    var isWhole = false
    /// Bytes received by the tasks that are still running.
    var tasks = [Int: Int64]()
    var error: String?
    var isCancelled = false
    var onEnd = [() -> Void]()
    var lastEvent = Date.distantPast
  }

  /// Kept by iOS with the task, also when the app is started again.
  private struct Part: Codable {
    /// Relative to the home directory, which moves when the app is updated.
    let path: String
    let start: Int64
    let end: Int64
    let total: Int64

    var file: String {
      path.hasPrefix("/") ? path : NSHomeDirectory() + "/" + path
    }
  }

  private override init() {
    super.init()
    let configuration = URLSessionConfiguration.background(
      withIdentifier: PartDownloader.identifier)
    configuration.isDiscretionary = false
    configuration.sessionSendsLaunchEvents = true
    configuration.httpShouldSetCookies = false
    configuration.httpCookieStorage = nil
    configuration.urlCache = nil
    configuration.httpMaximumConnectionsPerHost = 2
    configuration.timeoutIntervalForResource = 24 * 60 * 60
    let delegateQueue = OperationQueue()
    delegateQueue.maxConcurrentOperationCount = 1
    delegateQueue.underlyingQueue = queue
    session = URLSession(
      configuration: configuration, delegate: self,
      delegateQueue: delegateQueue)
    session.getAllTasks { [weak self] tasks in
      guard let self = self else { return }
      self.queue.async {
        for task in tasks where task.state != .completed {
          guard let part = Self.part(of: task) else {
            task.cancel()
            continue
          }
          let job = self.job(for: part)
          job.isWhole = true
          if job.tasks[task.taskIdentifier] == nil {
            job.tasks[task.taskIdentifier] = task.countOfBytesReceived
          }
        }
        self.isReady = true
        // Those that ended before all were known.
        self.jobs.forEach { self.finishIfDone($0.key, $0.value) }
        self.waiting.forEach { $0() }
        self.waiting.removeAll()
      }
    }
  }

  private func whenReady(_ action: @escaping () -> Void) {
    queue.async {
      if self.isReady { action() } else { self.waiting.append(action) }
    }
  }

  private static func part(of task: URLSessionTask) -> Part? {
    guard let data = task.taskDescription?.data(using: .utf8) else {
      return nil
    }
    return try? JSONDecoder().decode(Part.self, from: data)
  }

  private func job(for part: Part) -> Job {
    if let job = jobs[part.file] { return job }
    let job = Job(total: part.total)
    jobs[part.file] = job
    return job
  }

  // MARK: Requests

  /// Paths of what is being downloaded.
  func running(completion: @escaping ([String]) -> Void) {
    whenReady { completion(Array(self.jobs.keys)) }
  }

  /// Finishes what an earlier download has left.
  func prepare(_ path: String, completion: @escaping ([String: Any]) -> Void) {
    whenReady {
      if let job = self.jobs[path], !job.isCancelled {
        return completion([
          "isRunning": true,
          "received": self.received(path, job),
          "total": job.total,
        ])
      }
      self.merge(path)
      completion(["isRunning": false, "received": Self.size(of: path)])
    }
  }

  /// Requests what is missing. Completes with whether there is anything.
  func start(
    _ path: String, url: URL, headers: [String: String], total: Int64,
    completion: @escaping (Bool) -> Void
  ) {
    whenReady {
      if let job = self.jobs[path], !job.isCancelled {
        return completion(true)
      }
      for part in self.parts(of: path) where part.total != total {
        try? FileManager.default.removeItem(atPath: part.file)
      }
      self.merge(path)
      let done = self.parts(of: path)
      let home = NSHomeDirectory() + "/"
      let stored =
        path.hasPrefix(home) ? String(path.dropFirst(home.count)) : path

      let job = Job(total: total)
      job.isWhole = true
      var tasks = [URLSessionDownloadTask]()
      var start = Self.size(of: path)
      while start < total {
        // The same limits every time, so that parts fit together.
        let end = min((start / Self.partSize + 1) * Self.partSize, total) - 1
        if !done.contains(where: { $0.start <= start && $0.end >= end }) {
          var request = URLRequest(url: url)
          for (name, value) in headers {
            request.setValue(value, forHTTPHeaderField: name)
          }
          request.setValue("bytes=\(start)-\(end)", forHTTPHeaderField: "Range")
          let task = self.session.downloadTask(with: request)
          let part = Part(path: stored, start: start, end: end, total: total)
          task.taskDescription = (try? JSONEncoder().encode(part)).flatMap {
            String(data: $0, encoding: .utf8)
          }
          task.countOfBytesClientExpectsToReceive = end - start + 1
          job.tasks[task.taskIdentifier] = 0
          tasks.append(task)
        }
        start = end + 1
      }
      if tasks.isEmpty { return completion(false) }
      self.jobs[path] = job
      tasks.forEach { $0.resume() }
      completion(true)
    }
  }

  /// Completes when nothing is written any more.
  func cancel(_ path: String, completion: @escaping () -> Void) {
    whenReady {
      guard let job = self.jobs[path] else { return completion() }
      job.isCancelled = true
      job.onEnd.append(completion)
      self.cancelTasks(of: job)
    }
  }

  /// Deletes the parts that aren't in the file yet.
  func discard(_ path: String, completion: @escaping () -> Void) {
    cancel(path) {
      self.queue.async {
        for part in self.parts(of: path) {
          try? FileManager.default.removeItem(atPath: part.file)
        }
        completion()
      }
    }
  }

  private func cancelTasks(of job: Job) {
    let identifiers = Set(job.tasks.keys)
    session.getAllTasks { tasks in
      for task in tasks where identifiers.contains(task.taskIdentifier) {
        task.cancel()
      }
    }
  }

  // MARK: Files

  private struct PartFile {
    let file: String
    let start: Int64
    let size: Int64
    let total: Int64
    var end: Int64 { start + size - 1 }
  }

  private static func size(of path: String) -> Int64 {
    let attributes = try? FileManager.default.attributesOfItem(atPath: path)
    return (attributes?[.size] as? NSNumber)?.int64Value ?? 0
  }

  private static func partFile(_ path: String, _ part: Part) -> String {
    "\(path).\(part.total).\(part.start).part"
  }

  private func parts(of path: String) -> [PartFile] {
    let url = URL(fileURLWithPath: path)
    let directory = url.deletingLastPathComponent().path
    let prefix = url.lastPathComponent + "."
    let names =
      (try? FileManager.default.contentsOfDirectory(atPath: directory)) ?? []
    return names.compactMap { name in
      guard name.hasPrefix(prefix), name.hasSuffix(".part") else { return nil }
      let numbers = name.dropFirst(prefix.count).dropLast(5).split(
        separator: ".")
      guard numbers.count == 2, let total = Int64(numbers[0]),
        let start = Int64(numbers[1])
      else { return nil }
      let file = directory + "/" + name
      return PartFile(
        file: file, start: start, size: Self.size(of: file), total: total)
    }
  }

  /// Appends the parts that continue the file.
  private func merge(_ path: String) {
    let manager = FileManager.default
    var parts = self.parts(of: path)
    if !manager.fileExists(atPath: path) {
      if parts.isEmpty { return }
      manager.createFile(atPath: path, contents: nil)
    }
    var length = Self.size(of: path)
    // The app may have been stopped while a part was appended.
    while let index = parts.firstIndex(where: {
      $0.start <= length && $0.end >= length
    }) {
      let part = parts.remove(at: index)
      do {
        try Self.append(part.file, from: length - part.start, to: path)
      } catch {
        NSLog("PartDownloader: \(error)")
        return
      }
      length = Self.size(of: path)
      try? manager.removeItem(atPath: part.file)
    }
    for part in parts where part.end < length {
      try? manager.removeItem(atPath: part.file)
    }
  }

  private static func append(
    _ source: String, from offset: Int64, to path: String
  ) throws {
    let input = try FileHandle(forReadingFrom: URL(fileURLWithPath: source))
    defer { try? input.close() }
    let output = try FileHandle(forWritingTo: URL(fileURLWithPath: path))
    defer { try? output.close() }
    try input.seek(toOffset: UInt64(offset))
    try output.seekToEnd()
    while try autoreleasepool(invoking: { () throws -> Bool in
      guard let data = try input.read(upToCount: 1 << 20), !data.isEmpty else {
        return false
      }
      try output.write(contentsOf: data)
      return true
    }) {}
  }

  private func received(_ path: String, _ job: Job) -> Int64 {
    let length = Self.size(of: path)
    let parts = self.parts(of: path).filter { $0.end >= length }
    return min(
      job.total,
      length + parts.reduce(0) { $0 + $1.size }
        + job.tasks.values.reduce(0, +))
  }

  // MARK: URLSessionDownloadDelegate

  func urlSession(
    _ session: URLSession, downloadTask: URLSessionDownloadTask,
    didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
    totalBytesExpectedToWrite: Int64
  ) {
    guard let part = Self.part(of: downloadTask) else { return }
    let job = self.job(for: part)
    job.tasks[downloadTask.taskIdentifier] = totalBytesWritten
    let now = Date()
    // The clock may be set back.
    if abs(now.timeIntervalSince(job.lastEvent)) < 1 || job.isCancelled {
      return
    }
    job.lastEvent = now
    onEvent?(
      "onProgress",
      [
        "path": part.file,
        "received": received(part.file, job),
        "total": job.total,
      ])
  }

  func urlSession(
    _ session: URLSession, downloadTask: URLSessionDownloadTask,
    didFinishDownloadingTo location: URL
  ) {
    guard let part = Self.part(of: downloadTask) else { return }
    let job = self.job(for: part)
    let response = downloadTask.response as? HTTPURLResponse
    let status = response?.statusCode ?? 0
    let range = response?.value(forHTTPHeaderField: "Content-Range")
    let isFile = part.start == 0 && part.end == part.total - 1
    guard
      (status == 206
        && (range == nil
          || range == "bytes \(part.start)-\(part.end)/\(part.total)"))
        || (status == 200 && isFile),
      Self.size(of: location.path) == part.end - part.start + 1
    else {
      job.error = job.error ?? "HTTP \(status) \(range ?? "")"
      return
    }
    let target = Self.partFile(part.file, part)
    try? FileManager.default.removeItem(atPath: target)
    do {
      // It is deleted when this returns.
      try FileManager.default.moveItem(atPath: location.path, toPath: target)
    } catch {
      job.error = job.error ?? "\(error)"
    }
  }

  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    didCompleteWithError error: Error?
  ) {
    guard let part = Self.part(of: task) else { return }
    let path = part.file
    let job = self.job(for: part)
    job.tasks[task.taskIdentifier] = nil
    if let error = error, !job.isCancelled, job.error == nil {
      job.error = error.localizedDescription
    }
    if job.error != nil && !job.isCancelled && !job.tasks.isEmpty {
      // The others would fail too, usually since the address has expired.
      cancelTasks(of: job)
    }
    merge(path)
    finishIfDone(path, job)
  }

  private func finishIfDone(_ path: String, _ job: Job) {
    guard job.tasks.isEmpty, isReady else { return }
    jobs[path] = nil
    let onEnd = job.onEnd
    if !job.isCancelled {
      // For the app to go on with the next one.
      stayAwake()
      if Self.size(of: path) == job.total {
        onEvent?("onDone", ["path": path, "total": job.total])
      } else if job.isWhole {
        onEvent?("onError", ["path": path, "error": job.error ?? "incomplete"])
      }
    }
    onEnd.forEach { $0() }
  }

  // MARK: Background

  private var completionHandler: (() -> Void)?

  /// Called on the main thread when iOS has started or resumed the app since
  /// all downloads are done.
  func handleEvents(completion: @escaping () -> Void) {
    completionHandler?()
    completionHandler = completion
  }

  func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
    // The next download may be started meanwhile.
    DispatchQueue.main.asyncAfter(deadline: .now() + 20) {
      self.completionHandler?()
      self.completionHandler = nil
    }
  }

  private var awake = UIBackgroundTaskIdentifier.invalid
  private var awakeTimer: Timer?

  /// Keeps the app running for a moment if it is left now.
  func stayAwake() {
    DispatchQueue.main.async {
      let old = self.awake
      self.awake = UIApplication.shared.beginBackgroundTask(
        withName: "download"
      ) { [weak self] in
        self?.sleep()
      }
      if old != .invalid { UIApplication.shared.endBackgroundTask(old) }
      self.awakeTimer?.invalidate()
      self.awakeTimer = Timer.scheduledTimer(
        withTimeInterval: 25, repeats: false
      ) { [weak self] _ in
        self?.sleep()
      }
    }
  }

  private func sleep() {
    awakeTimer?.invalidate()
    awakeTimer = nil
    if awake != .invalid {
      UIApplication.shared.endBackgroundTask(awake)
      awake = .invalid
    }
  }
}
