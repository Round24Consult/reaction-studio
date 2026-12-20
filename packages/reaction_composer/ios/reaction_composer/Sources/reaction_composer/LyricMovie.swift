import AVFoundation
import CoreImage

/// The Flutter text layout is painted once in screen-sized tiles. Only the
/// current tile and the next need to be resident, even for a long song.
enum LyricMovie {
  static func render(tiles: [String], guide: String, output: URL, startY: Double, endY: Double,
                     seconds: Double) async throws {
    guard !tiles.isEmpty, seconds.isFinite, (1...600).contains(seconds),
          let overlay = CIImage(contentsOf: URL(fileURLWithPath: guide)),
          startY >= 0, endY >= startY, endY <= Double(tiles.count - 1) * overlay.extent.height else {
      throw AudioToolError.failed("Could not prepare the scrolling text.")
    }
    let bounds = overlay.extent
    let width = Int(bounds.width), height = Int(bounds.height)
    let fps: Int32 = 30
    let frames = Int((seconds * Double(fps)).rounded())
    let writer = try AVAssetWriter(outputURL: output, fileType: .mp4)
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
      AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
      AVVideoCompressionPropertiesKey: [
        AVVideoAverageBitRateKey: 2_500_000, AVVideoMaxKeyFrameIntervalKey: 30,
        AVVideoExpectedSourceFrameRateKey: fps, AVVideoAllowFrameReorderingKey: false
      ]
    ])
    let adapter = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
      kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
      kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
      kCVPixelBufferIOSurfacePropertiesKey as String: [:]
    ])
    guard writer.canAdd(input) else { throw AudioToolError.failed("Video encoding unavailable.") }
    writer.add(input)
    guard writer.startWriting() else { throw writer.error ?? AudioToolError.failed("Could not start the video.") }
    defer { if writer.status == .writing { writer.cancelWriting() } }
    writer.startSession(atSourceTime: .zero)
    guard let pool = adapter.pixelBufferPool else { throw AudioToolError.failed("No video buffers available.") }
    let context = CIContext(options: [.cacheIntermediates: false, .workingColorSpace: NSNull()])
    var cache: [Int: CIImage] = [:]
    let hold = min(0.7, seconds * 0.12)
    let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    for frame in 0..<frames {
      let deadline = ProcessInfo.processInfo.systemUptime + 20
      while !input.isReadyForMoreMediaData {
        guard writer.status == .writing, ProcessInfo.processInfo.systemUptime < deadline else {
          throw writer.error ?? AudioToolError.failed("Video encoding stalled.")
        }
        try await Task.sleep(nanoseconds: 3_000_000)
      }
      try autoreleasepool {
        let elapsed = Double(frame) / Double(fps)
        let progress = min(1, max(0, (elapsed - hold) / (seconds - 2 * hold)))
        let offset = Int((startY + (endY - startY) * progress).rounded())
        let index = offset / height
        cache[index - 1] = nil
        var view = CIImage.empty()
        for i in index...min(index + 1, tiles.count - 1) {
          guard let tile = cache[i] ?? CIImage(contentsOf: URL(fileURLWithPath: tiles[i])),
                tile.extent == bounds else { throw AudioToolError.failed("Missing text image.") }
          cache[i] = tile
          // Core Image has a bottom-left origin. Scrolling up increases Y.
          let y = CGFloat(offset - i * height)
          view = tile.transformed(by: CGAffineTransform(translationX: 0, y: y)).composited(over: view)
        }
        var pixel: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pixel) == kCVReturnSuccess, let pixel else {
          throw AudioToolError.failed("Could not allocate a video frame.")
        }
        context.render(overlay.composited(over: view).cropped(to: bounds), to: pixel,
                       bounds: bounds, colorSpace: colorSpace)
        guard adapter.append(pixel, withPresentationTime: CMTime(value: Int64(frame), timescale: fps)) else {
          throw writer.error ?? AudioToolError.failed("Could not write a scrolling frame.")
        }
      }
    }
    input.markAsFinished()
    writer.endSession(atSourceTime: CMTime(value: Int64(frames), timescale: fps))
    await writer.finishWriting()
    guard writer.status == .completed else { throw writer.error ?? AudioToolError.failed("Could not finish the video.") }
  }
}
