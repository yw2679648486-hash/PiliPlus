import CoreMedia
import CoreVideo
import Foundation
import VideoToolbox

enum SystemInterpolation {
  struct Failure: Error, CustomStringConvertible {
    let description: String
  }

  /// The interpolation built into iOS 26, which runs on the Neural Engine.
  static func makeSession(
    width: Int, height: Int
  ) throws -> InterpolationSession {
    #if compiler(>=6.2) && !targetEnvironment(simulator)
      if #available(iOS 26.0, *) {
        return try LowLatencySession(width: width, height: height)
      }
    #endif
    throw Failure(description: "unsupported")
  }
}

#if compiler(>=6.2) && !targetEnvironment(simulator)
  @available(iOS 26.0, *)
  private final class LowLatencySession: InterpolationSession {
    private let processor = VTFrameProcessor()
    private let sourcePool: CVPixelBufferPool
    private let resultPool: CVPixelBufferPool
    private let outputPool: CVPixelBufferPool
    // Used by one thread each.
    private let toSource: VTPixelTransferSession
    private let toOutput: VTPixelTransferSession
    private var frameNumber: Int64 = 0

    init(width: Int, height: Int) throws {
      guard VTLowLatencyFrameInterpolationConfiguration.isSupported else {
        throw SystemInterpolation.Failure(description: "unsupported")
      }
      guard
        let configuration = VTLowLatencyFrameInterpolationConfiguration(
          frameWidth: width, frameHeight: height, numberOfInterpolatedFrames: 1)
      else {
        throw SystemInterpolation.Failure(description: "size")
      }
      var source = [String: Any]()
      for (key, value) in configuration.sourcePixelBufferAttributes {
        source[key] = value
      }
      var result = [String: Any]()
      for (key, value) in configuration.destinationPixelBufferAttributes {
        result[key] = value
      }
      let output: [String: Any] = [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
      ]
      sourcePool = try LowLatencySession.makePool(source, width, height)
      resultPool = try LowLatencySession.makePool(result, width, height)
      outputPool = try LowLatencySession.makePool(output, width, height)
      toSource = try LowLatencySession.makeTransfer()
      toOutput = try LowLatencySession.makeTransfer()
      try processor.startSession(configuration: configuration)
    }

    func prepare(_ buffer: CVPixelBuffer) -> CVPixelBuffer? {
      LowLatencySession.tag(buffer)
      return LowLatencySession.convert(buffer, with: toSource, to: sourcePool)
    }

    func interpolate(
      _ previous: CVPixelBuffer,
      _ current: CVPixelBuffer,
      completion: @escaping (CVPixelBuffer?) -> Void
    ) {
      // Only the order of the frames matters.
      frameNumber += 1
      func time(_ value: Int64) -> CMTime {
        return CMTime(value: value, timescale: 60)
      }
      guard
        let result = LowLatencySession.makeBuffer(resultPool),
        let previousFrame = VTFrameProcessorFrame(
          buffer: previous, presentationTimeStamp: time(frameNumber * 2 - 2)),
        let currentFrame = VTFrameProcessorFrame(
          buffer: current, presentationTimeStamp: time(frameNumber * 2)),
        let resultFrame = VTFrameProcessorFrame(
          buffer: result, presentationTimeStamp: time(frameNumber * 2 - 1)),
        let parameters = VTLowLatencyFrameInterpolationParameters(
          sourceFrame: currentFrame,
          previousFrame: previousFrame,
          interpolationPhase: [0.5],
          destinationFrames: [resultFrame])
      else {
        completion(nil)
        return
      }
      let toOutput = self.toOutput
      let outputPool = self.outputPool
      processor.process(parameters: parameters) { _, error in
        if let error = error {
          NSLog("FrameInterpolation: \(error)")
          completion(nil)
          return
        }
        completion(
          LowLatencySession.convert(result, with: toOutput, to: outputPool))
      }
    }

    func end() {
      processor.endSession()
    }

    private static func makePool(
      _ attributes: [String: Any], _ width: Int, _ height: Int
    ) throws -> CVPixelBufferPool {
      var attributes = attributes
      // One of the formats has to be chosen.
      let formatKey = kCVPixelBufferPixelFormatTypeKey as String
      if let formats = attributes[formatKey] as? [NSNumber] {
        attributes[formatKey] =
          formats.first {
            $0.uint32Value == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
              || $0.uint32Value
                == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
          } ?? formats.first
      }
      attributes[kCVPixelBufferWidthKey as String] = width
      attributes[kCVPixelBufferHeightKey as String] = height
      attributes[kCVPixelBufferMetalCompatibilityKey as String] = true
      attributes[kCVPixelBufferIOSurfacePropertiesKey as String] =
        [String: Any]()
      var pool: CVPixelBufferPool?
      let status = CVPixelBufferPoolCreate(
        kCFAllocatorDefault, nil, attributes as CFDictionary, &pool)
      guard status == kCVReturnSuccess, let pool = pool else {
        throw SystemInterpolation.Failure(description: "pool \(status)")
      }
      return pool
    }

    private static func makeTransfer() throws -> VTPixelTransferSession {
      var session: VTPixelTransferSession?
      let status = VTPixelTransferSessionCreate(
        allocator: kCFAllocatorDefault, pixelTransferSessionOut: &session)
      guard status == noErr, let session = session else {
        throw SystemInterpolation.Failure(description: "transfer \(status)")
      }
      return session
    }

    private static func makeBuffer(_ pool: CVPixelBufferPool) -> CVPixelBuffer? {
      var buffer: CVPixelBuffer?
      CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &buffer)
      if let buffer = buffer { tag(buffer) }
      return buffer
    }

    private static func convert(
      _ buffer: CVPixelBuffer, with session: VTPixelTransferSession,
      to pool: CVPixelBufferPool
    ) -> CVPixelBuffer? {
      guard let output = makeBuffer(pool) else { return nil }
      let status = VTPixelTransferSessionTransferImage(
        session, from: buffer, to: output)
      return status == noErr ? output : nil
    }

    /// The same colors everywhere, so that converting back restores them.
    private static func tag(_ buffer: CVPixelBuffer) {
      for (key, value) in [
        (kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2),
        (kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2),
        (kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2),
      ] {
        CVBufferSetAttachment(buffer, key, value, .shouldPropagate)
      }
    }
  }
#endif
