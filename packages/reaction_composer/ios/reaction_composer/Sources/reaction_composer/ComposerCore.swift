// Core of the reaction export engine. Pure AVFoundation + Core Image: no Flutter or UIKit,
// so the same file compiles for iOS (the plugin) and macOS (the test harness).

import AVFoundation
import CoreImage
import Foundation
import ImageIO
import Metal

// MARK: - Models

public struct ComposerPane {
  public enum Content { case source, camera }
  public var content: Content
  /// Normalized rect in canvas space, origin top-left, 0...1.
  public var rect: CGRect
  /// true = aspect fill (crop), false = aspect fit over a blurred copy.
  public var fill: Bool
  /// Corner radius as a fraction of min(canvas width, canvas height).
  public var cornerRadius: Double
  public var mirror: Bool

  public init(content: Content, rect: CGRect, fill: Bool, cornerRadius: Double, mirror: Bool) {
    self.content = content
    self.rect = rect
    self.fill = fill
    self.cornerRadius = cornerRadius
    self.mirror = mirror
  }
}

/// One stretch of the camera timeline. In a play segment the source plays from `sourceStart`
/// for (camEnd - camStart) seconds; in a freeze segment it holds the frame at `sourceStart`
/// and its audio is silent.
public struct ComposerSegment {
  public var camStart: Double
  public var camEnd: Double
  public var sourceStart: Double
  public var freeze: Bool

  public init(camStart: Double, camEnd: Double, sourceStart: Double, freeze: Bool) {
    self.camStart = camStart
    self.camEnd = camEnd
    self.sourceStart = sourceStart
    self.freeze = freeze
  }
}

public struct ComposerExportRequest {
  public var sourceURL: URL
  public var cameraURL: URL
  public var outputURL: URL
  public var width: Int
  public var height: Int
  public var fps: Int
  public var panes: [ComposerPane]
  public var segments: [ComposerSegment]
  public var sourceVolume: Float
  public var micVolume: Float
  /// The source is a still image shown for the whole take, with no sound.
  public var sourceIsImage: Bool

  public init(
    sourceURL: URL, cameraURL: URL, outputURL: URL, width: Int, height: Int, fps: Int,
    panes: [ComposerPane], segments: [ComposerSegment], sourceVolume: Float, micVolume: Float,
    sourceIsImage: Bool = false
  ) {
    self.sourceURL = sourceURL
    self.cameraURL = cameraURL
    self.outputURL = outputURL
    self.width = width
    self.height = height
    self.fps = fps
    self.panes = panes
    self.segments = segments
    self.sourceVolume = sourceVolume
    self.micVolume = micVolume
    self.sourceIsImage = sourceIsImage
  }
}

public struct ComposerMediaInfo {
  public var durationSec: Double
  public var width: Int
  public var height: Int
  public var fps: Double
  public var hasAudio: Bool
}

public enum ComposerError: LocalizedError {
  case missingVideoTrack(String)
  case invalidRequest(String)
  case exportFailed(String)
  case cancelled

  public var errorDescription: String? {
    switch self {
    case .missingVideoTrack(let which): return "The \(which) file has no video track."
    case .invalidRequest(let why): return "Invalid export request: \(why)"
    case .exportFailed(let why): return "Export failed: \(why)"
    case .cancelled: return "Export cancelled."
    }
  }
}

// MARK: - Composer

public final class ReactionComposer {
  private let lock = NSLock()
  private var tasks: [String: Task<Void, Never>] = [:]

  public init() {}

  /// Builds and exports the reaction video. `progress` and `completion` are called on an
  /// arbitrary queue.
  public func export(
    jobId: String,
    request: ComposerExportRequest,
    progress: @escaping (Double) -> Void,
    completion: @escaping (Result<URL, Error>) -> Void
  ) {
    let task = Task {
      do {
        let built = try await Self.build(request)
        try await Self.runExport(built, request: request, progress: progress)
        completion(.success(request.outputURL))
      } catch is CancellationError {
        completion(.failure(ComposerError.cancelled))
      } catch {
        completion(.failure(error))
      }
      self.setTask(nil, for: jobId)
    }
    setTask(task, for: jobId)
  }

  public func cancel(jobId: String) {
    lock.lock()
    let task = tasks[jobId]
    lock.unlock()
    task?.cancel()
  }

  private func setTask(_ task: Task<Void, Never>?, for jobId: String) {
    lock.lock()
    defer { lock.unlock() }
    if let task {
      tasks[jobId] = task
    } else {
      tasks.removeValue(forKey: jobId)
    }
  }

  // MARK: Building

  struct Built {
    let composition: AVMutableComposition
    let videoComposition: AVMutableVideoComposition
    let audioMix: AVMutableAudioMix
    let timeRange: CMTimeRange
  }

  static let timescale: CMTimeScale = 6000

  static func time(_ seconds: Double) -> CMTime {
    CMTime(seconds: seconds, preferredTimescale: timescale)
  }

  static func build(_ request: ComposerExportRequest) async throws -> Built {
    guard request.width > 0, request.height > 0 else {
      throw ComposerError.invalidRequest("render size must be positive")
    }
    let cameraAsset = AVURLAsset(url: request.cameraURL)
    guard let camVideo = try await cameraAsset.loadTracks(withMediaType: .video).first else {
      throw ComposerError.missingVideoTrack("camera")
    }
    let camAudio = try await cameraAsset.loadTracks(withMediaType: .audio).first
    let camTrackRange = try await camVideo.load(.timeRange)
    let camDuration = camTrackRange.duration
    let camTransform = try await camVideo.load(.preferredTransform)

    let composition = AVMutableComposition()
    guard
      let compCamVideo = composition.addMutableTrack(
        withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
    else { throw ComposerError.exportFailed("could not create composition tracks") }

    // A photo as the source: no source tracks; the compositor draws the still on every frame.
    var still: CIImage?
    if request.sourceIsImage {
      guard let image = CIImage(contentsOf: request.sourceURL, options: [.applyOrientationProperty: true])
      else { throw ComposerError.invalidRequest("could not read the source image") }
      still = ReactionCompositor.upright(image, .up)
    }

    let sourceAsset = AVURLAsset(url: request.sourceURL)
    let srcVideo = still == nil ? try await sourceAsset.loadTracks(withMediaType: .video).first : nil
    if still == nil && srcVideo == nil {
      throw ComposerError.missingVideoTrack("source")
    }
    let srcAudio = srcVideo == nil ? nil : try await sourceAsset.loadTracks(withMediaType: .audio).first
    let srcDuration = srcVideo == nil ? CMTime.zero : try await sourceAsset.load(.duration)
    let srcTransform = try await srcVideo?.load(.preferredTransform) ?? .identity
    let srcMinFrame = try await srcVideo?.load(.minFrameDuration) ?? .invalid
    let srcFrameDuration =
      (srcMinFrame.isValid && srcMinFrame.seconds > 0) ? srcMinFrame : CMTime(value: 1, timescale: 30)
    let compSrcVideo =
      srcVideo == nil
      ? nil
      : composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)

    // Camera + mic: one continuous track each, the master timeline.
    try compCamVideo.insertTimeRange(camTrackRange, of: camVideo, at: .zero)
    var compCamAudio: AVMutableCompositionTrack?
    if let camAudio {
      let audioRange = try await camAudio.load(.timeRange)
      let track = composition.addMutableTrack(
        withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
      let clipped = CMTimeRangeGetIntersection(audioRange, otherRange: camTrackRange)
      if clipped.duration > .zero {
        try track?.insertTimeRange(
          clipped, of: camAudio, at: CMTimeSubtract(clipped.start, camTrackRange.start))
      }
      compCamAudio = track
    }

    var compSrcAudio: AVMutableCompositionTrack?
    if srcAudio != nil {
      compSrcAudio = composition.addMutableTrack(
        withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
    }

    // Source: play ranges and freeze frames laid out along the camera timeline.
    let segments =
      (srcVideo == nil ? [] : request.segments)
      .filter { $0.camEnd > $0.camStart }
      .sorted { $0.camStart < $1.camStart }
    for seg in segments {
      guard let srcVideo, let compSrcVideo else { break }
      let segStart = time(seg.camStart)
      let segEnd = CMTimeMinimum(time(seg.camEnd), camDuration)
      guard segEnd > segStart else { continue }
      try padTo(segStart, compSrcVideo)
      if let compSrcAudio { try padTo(segStart, compSrcAudio) }
      // Insert at the track's real end so rounding never leaves overlaps.
      let at = CMTimeMaximum(trackEnd(compSrcVideo), segStart)
      let wanted = CMTimeSubtract(segEnd, at)
      if ProcessInfo.processInfo.environment["COMPOSER_DEBUG"] != nil {
        print("[debug] seg cam \(seg.camStart)-\(seg.camEnd) src \(seg.sourceStart) freeze=\(seg.freeze) trackEnd=\(trackEnd(compSrcVideo).seconds) at=\(at.seconds) wanted=\(wanted.seconds)")
      }
      guard wanted > .zero else { continue }

      if !seg.freeze {
        let start = CMTimeClampToRange(time(seg.sourceStart), range: CMTimeRange(start: .zero, end: srcDuration))
        let available = CMTimeSubtract(srcDuration, start)
        let length = CMTimeMinimum(wanted, available)
        if length > .zero {
          let range = CMTimeRange(start: start, duration: length)
          try compSrcVideo.insertTimeRange(range, of: srcVideo, at: at)
          if let srcAudio, let compSrcAudio {
            try compSrcAudio.insertTimeRange(range, of: srcAudio, at: at)
          }
        }
        // Anything past the end of the source falls through to the compositor,
        // which holds the last frame.
      } else {
        let latest = CMTimeMaximum(.zero, CMTimeSubtract(srcDuration, srcFrameDuration))
        let frameStart = CMTimeClampToRange(time(seg.sourceStart), range: CMTimeRange(start: .zero, end: latest))
        let frameRange = CMTimeRange(start: frameStart, duration: srcFrameDuration)
        try compSrcVideo.insertTimeRange(frameRange, of: srcVideo, at: at)
        compSrcVideo.scaleTimeRange(
          CMTimeRange(start: at, duration: srcFrameDuration), toDuration: wanted)
        if let compSrcAudio {
          compSrcAudio.insertEmptyTimeRange(CMTimeRange(start: at, duration: wanted))
        }
      }
    }

    if ProcessInfo.processInfo.environment["COMPOSER_DEBUG"] != nil {
      for (name, track) in [("srcV", compSrcVideo), ("srcA", compSrcAudio), ("camV", Optional(compCamVideo))] {
        guard let track else { continue }
        print("[debug] \(name) id=\(track.trackID)")
        for s in track.segments {
          let m = s.timeMapping
          print(String(format: "   src %.3f+%.3f -> tgt %.3f+%.3f empty=%d",
            m.source.start.seconds, m.source.duration.seconds,
            m.target.start.seconds, m.target.duration.seconds, s.isEmpty ? 1 : 0))
        }
      }
    }

    // Video composition: our compositor draws every pane.
    let renderSize = CGSize(width: request.width, height: request.height)
    let instruction = ReactionInstruction(
      timeRange: CMTimeRange(start: .zero, duration: camDuration),
      cameraTrackID: compCamVideo.trackID,
      sourceTrackID: compSrcVideo?.trackID ?? kCMPersistentTrackID_Invalid,
      cameraOrientation: orientation(for: camTransform),
      sourceOrientation: orientation(for: srcTransform),
      panes: request.panes,
      renderSize: renderSize,
      sourceStill: still
    )
    let videoComposition = AVMutableVideoComposition()
    videoComposition.customVideoCompositorClass = ReactionCompositor.self
    videoComposition.renderSize = renderSize
    videoComposition.frameDuration = CMTime(value: 1, timescale: CMTimeScale(max(1, request.fps)))
    videoComposition.instructions = [instruction]

    let audioMix = AVMutableAudioMix()
    var params: [AVMutableAudioMixInputParameters] = []
    if let compSrcAudio {
      let p = AVMutableAudioMixInputParameters(track: compSrcAudio)
      p.setVolume(max(0, min(1, request.sourceVolume)), at: .zero)
      params.append(p)
    }
    if let compCamAudio {
      let p = AVMutableAudioMixInputParameters(track: compCamAudio)
      p.setVolume(max(0, min(1, request.micVolume)), at: .zero)
      params.append(p)
    }
    audioMix.inputParameters = params

    return Built(
      composition: composition,
      videoComposition: videoComposition,
      audioMix: audioMix,
      timeRange: CMTimeRange(start: .zero, duration: camDuration)
    )
  }

  /// End of a composition track; an empty track reports an invalid range, which counts as zero.
  static func trackEnd(_ track: AVMutableCompositionTrack) -> CMTime {
    let range = track.timeRange
    guard !track.segments.isEmpty, range.isValid, range.end.isNumeric else { return .zero }
    return range.end
  }

  private static func padTo(_ t: CMTime, _ track: AVMutableCompositionTrack) throws {
    let end = trackEnd(track)
    if t > end {
      track.insertEmptyTimeRange(CMTimeRange(start: end, end: t))
    }
  }

  /// Maps a track's preferredTransform to the orientation that makes its frames upright.
  static func orientation(for t: CGAffineTransform) -> CGImagePropertyOrientation {
    func near(_ a: CGFloat, _ b: CGFloat) -> Bool { abs(a - b) < 0.01 }
    switch (t.a, t.b, t.c, t.d) {
    case let (a, b, c, d) where near(a, 0) && near(b, 1) && near(c, -1) && near(d, 0): return .right
    case let (a, b, c, d) where near(a, 0) && near(b, -1) && near(c, 1) && near(d, 0): return .left
    case let (a, b, c, d) where near(a, -1) && near(b, 0) && near(c, 0) && near(d, -1): return .down
    case let (a, b, c, d) where near(a, -1) && near(b, 0) && near(c, 0) && near(d, 1): return .upMirrored
    case let (a, b, c, d) where near(a, 1) && near(b, 0) && near(c, 0) && near(d, -1): return .downMirrored
    case let (a, b, c, d) where near(a, 0) && near(b, 1) && near(c, 1) && near(d, 0): return .leftMirrored
    case let (a, b, c, d) where near(a, 0) && near(b, -1) && near(c, -1) && near(d, 0): return .rightMirrored
    default: return .up
    }
  }

  // MARK: Exporting

  static func runExport(
    _ built: Built, request: ComposerExportRequest, progress: @escaping (Double) -> Void
  ) async throws {
    guard
      let session = AVAssetExportSession(
        asset: built.composition, presetName: AVAssetExportPresetHighestQuality)
    else { throw ComposerError.exportFailed("could not create export session") }
    session.videoComposition = built.videoComposition
    session.audioMix = built.audioMix
    session.timeRange = built.timeRange
    session.shouldOptimizeForNetworkUse = true

    let fm = FileManager.default
    try? fm.removeItem(at: request.outputURL)
    try fm.createDirectory(
      at: request.outputURL.deletingLastPathComponent(), withIntermediateDirectories: true)

    if #available(iOS 18.0, macOS 15.0, *) {
      let watcher = Task {
        for await state in session.states(updateInterval: 0.15) {
          if case .exporting(let p) = state { progress(p.fractionCompleted) }
        }
      }
      defer { watcher.cancel() }
      try await session.export(to: request.outputURL, as: .mp4)
      progress(1)
    } else {
      session.outputURL = request.outputURL
      session.outputFileType = .mp4
      try await withTaskCancellationHandler {
        try await legacyExport(session, progress: progress)
      } onCancel: {
        session.cancelExport()
      }
    }
  }

  @available(iOS, deprecated: 18.0)
  @available(macOS, deprecated: 15.0)
  private static func legacyExport(
    _ session: AVAssetExportSession, progress: @escaping (Double) -> Void
  ) async throws {
    let timer = DispatchSource.makeTimerSource(queue: .global())
    timer.schedule(deadline: .now(), repeating: 0.15)
    timer.setEventHandler { progress(Double(session.progress)) }
    timer.resume()
    defer { timer.cancel() }
    await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
      session.exportAsynchronously { cont.resume() }
    }
    switch session.status {
    case .completed: progress(1)
    case .cancelled: throw ComposerError.cancelled
    default: throw ComposerError.exportFailed(session.error?.localizedDescription ?? "unknown error")
    }
  }

  // MARK: Probe and thumbnails

  public static func probe(url: URL) async throws -> ComposerMediaInfo {
    let asset = AVURLAsset(url: url)
    let duration = try await asset.load(.duration)
    let videoTracks = try await asset.loadTracks(withMediaType: .video)
    let audioTracks = try await asset.loadTracks(withMediaType: .audio)
    var width = 0
    var height = 0
    var fps = 0.0
    if let v = videoTracks.first {
      let (size, transform, rate) = try await v.load(.naturalSize, .preferredTransform, .nominalFrameRate)
      let shown = CGRect(origin: .zero, size: size).applying(transform)
      width = Int(abs(shown.width).rounded())
      height = Int(abs(shown.height).rounded())
      fps = Double(rate)
    }
    return ComposerMediaInfo(
      durationSec: duration.seconds.isFinite ? duration.seconds : 0,
      width: width, height: height, fps: fps, hasAudio: !audioTracks.isEmpty)
  }

  public static func thumbnail(url: URL, atSec: Double, outputURL: URL, maxSize: CGFloat = 640) async throws -> URL {
    let asset = AVURLAsset(url: url)
    let generator = AVAssetImageGenerator(asset: asset)
    generator.appliesPreferredTrackTransform = true
    generator.maximumSize = CGSize(width: maxSize, height: maxSize)
    generator.requestedTimeToleranceBefore = CMTime(seconds: 1, preferredTimescale: 600)
    generator.requestedTimeToleranceAfter = CMTime(seconds: 1, preferredTimescale: 600)
    let at = CMTime(seconds: max(0, atSec), preferredTimescale: 600)
    let image: CGImage
    if #available(iOS 16.0, macOS 13.0, *) {
      image = try await generator.image(at: at).image
    } else {
      image = try generator.copyCGImage(at: at, actualTime: nil)
    }
    try FileManager.default.createDirectory(
      at: outputURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    guard
      let dest = CGImageDestinationCreateWithURL(outputURL as CFURL, "public.jpeg" as CFString, 1, nil)
    else { throw ComposerError.exportFailed("could not write thumbnail") }
    CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
    guard CGImageDestinationFinalize(dest) else {
      throw ComposerError.exportFailed("could not write thumbnail")
    }
    return outputURL
  }
}

extension ReactionComposer {
  /// Writes `url` (JPEG, HEIC, PNG, WebP...) to `outputURL` as an upright JPEG whose longer side
  /// is at most `maxSide`, and returns its size.
  public static func importImage(url: URL, outputURL: URL, maxSide: Int) throws -> ComposerMediaInfo {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
      throw ComposerError.invalidRequest("That file is not an image this iPhone can read.")
    }
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceThumbnailMaxPixelSize: max(1, maxSide),
    ]
    guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
      throw ComposerError.invalidRequest("That file is not an image this iPhone can read.")
    }
    try FileManager.default.createDirectory(
      at: outputURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    guard
      let dest = CGImageDestinationCreateWithURL(outputURL as CFURL, "public.jpeg" as CFString, 1, nil)
    else { throw ComposerError.exportFailed("could not write the image") }
    CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
    guard CGImageDestinationFinalize(dest) else {
      throw ComposerError.exportFailed("could not write the image")
    }
    return ComposerMediaInfo(
      durationSec: 0, width: image.width, height: image.height, fps: 0, hasAudio: false)
  }
}

// MARK: - Compositor

final class ReactionInstruction: NSObject, AVVideoCompositionInstructionProtocol {
  let timeRange: CMTimeRange
  let enablePostProcessing = false
  let containsTweening = true
  let requiredSourceTrackIDs: [NSValue]?
  let passthroughTrackID: CMPersistentTrackID = kCMPersistentTrackID_Invalid

  let cameraTrackID: CMPersistentTrackID
  let sourceTrackID: CMPersistentTrackID
  let cameraOrientation: CGImagePropertyOrientation
  let sourceOrientation: CGImagePropertyOrientation
  let panes: [ComposerPane]
  let renderSize: CGSize
  /// A still image used as the source instead of a source track.
  let sourceStill: CIImage?

  init(
    timeRange: CMTimeRange, cameraTrackID: CMPersistentTrackID, sourceTrackID: CMPersistentTrackID,
    cameraOrientation: CGImagePropertyOrientation, sourceOrientation: CGImagePropertyOrientation,
    panes: [ComposerPane], renderSize: CGSize, sourceStill: CIImage? = nil
  ) {
    self.timeRange = timeRange
    self.cameraTrackID = cameraTrackID
    self.sourceTrackID = sourceTrackID
    self.cameraOrientation = cameraOrientation
    self.sourceOrientation = sourceOrientation
    self.panes = panes
    self.renderSize = renderSize
    self.sourceStill = sourceStill
    self.requiredSourceTrackIDs =
      sourceTrackID == kCMPersistentTrackID_Invalid
      ? [NSNumber(value: cameraTrackID)]
      : [NSNumber(value: cameraTrackID), NSNumber(value: sourceTrackID)]
  }
}

final class ReactionCompositor: NSObject, AVVideoCompositing {
  private static let ciContext: CIContext = {
    if let device = MTLCreateSystemDefaultDevice() {
      return CIContext(mtlDevice: device, options: [.cacheIntermediates: false])
    }
    return CIContext(options: [.cacheIntermediates: false])
  }()
  private static let outputColorSpace =
    CGColorSpace(name: CGColorSpace.itur_709) ?? CGColorSpaceCreateDeviceRGB()

  private let renderQueue = DispatchQueue(label: "reaction.compositor.render")
  /// Last source frame seen, held when the source track has a gap. Only touched on renderQueue.
  private var lastSourceFrame: CIImage?

  let sourcePixelBufferAttributes: [String: any Sendable]? = [
    kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA)
  ]
  let requiredPixelBufferAttributesForRenderContext: [String: any Sendable] = [
    kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA)
  ]

  func renderContextChanged(_ newRenderContext: AVVideoCompositionRenderContext) {}

  func startRequest(_ request: AVAsynchronousVideoCompositionRequest) {
    renderQueue.async {
      autoreleasepool {
        do {
          let frame = try self.render(request)
          request.finish(withComposedVideoFrame: frame)
        } catch {
          request.finish(with: error)
        }
      }
    }
  }

  func cancelAllPendingVideoCompositionRequests() {
    renderQueue.sync { self.lastSourceFrame = nil }
  }

  private func render(_ request: AVAsynchronousVideoCompositionRequest) throws -> CVPixelBuffer {
    guard let instruction = request.videoCompositionInstruction as? ReactionInstruction else {
      throw ComposerError.exportFailed("unexpected instruction")
    }
    guard let output = request.renderContext.newPixelBuffer() else {
      throw ComposerError.exportFailed("no output buffer")
    }
    let size = instruction.renderSize
    let canvasRect = CGRect(origin: .zero, size: size)

    var sourceImage: CIImage?
    if let still = instruction.sourceStill {
      sourceImage = still
    } else if let pb = request.sourceFrame(byTrackID: instruction.sourceTrackID) {
      let img = Self.upright(CIImage(cvPixelBuffer: pb), instruction.sourceOrientation)
      lastSourceFrame = img
      sourceImage = img
    } else {
      sourceImage = lastSourceFrame
    }
    let cameraImage = request.sourceFrame(byTrackID: instruction.cameraTrackID).map {
      Self.upright(CIImage(cvPixelBuffer: $0), instruction.cameraOrientation)
    }

    var canvas = CIImage(color: .black).cropped(to: canvasRect)
    let minSide = min(size.width, size.height)
    for pane in instruction.panes {
      guard var image = (pane.content == .source ? sourceImage : cameraImage) else { continue }
      if pane.mirror { image = Self.upright(image, .upMirrored) }
      // Normalized top-left rect -> Core Image bottom-left pixels.
      let r = pane.rect
      let rect = CGRect(
        x: r.minX * size.width,
        y: (1 - r.minY - r.height) * size.height,
        width: r.width * size.width,
        height: r.height * size.height
      ).integral.intersection(canvasRect)
      guard rect.width >= 1, rect.height >= 1 else { continue }
      let placed = Self.place(
        image, in: rect, fill: pane.fill, cornerRadius: CGFloat(pane.cornerRadius) * minSide)
      canvas = placed.composited(over: canvas)
    }

    Self.tagRec709(output)
    Self.ciContext.render(canvas, to: output, bounds: canvasRect, colorSpace: Self.outputColorSpace)
    return output
  }

  /// Applies an orientation and moves the image back to the origin.
  static func upright(_ image: CIImage, _ orientation: CGImagePropertyOrientation) -> CIImage {
    let oriented = orientation == .up ? image : image.oriented(orientation)
    let e = oriented.extent
    return oriented.transformed(by: CGAffineTransform(translationX: -e.minX, y: -e.minY))
  }

  static func place(_ image: CIImage, in rect: CGRect, fill: Bool, cornerRadius: CGFloat) -> CIImage {
    let e = image.extent
    guard e.width > 0, e.height > 0 else { return CIImage.empty() }
    func scaled(_ s: CGFloat) -> CIImage {
      image
        .transformed(by: CGAffineTransform(translationX: -e.minX, y: -e.minY))
        .transformed(by: CGAffineTransform(scaleX: s, y: s))
        .transformed(
          by: CGAffineTransform(
            translationX: rect.minX + (rect.width - e.width * s) / 2,
            y: rect.minY + (rect.height - e.height * s) / 2))
    }
    let fillScale = max(rect.width / e.width, rect.height / e.height)
    var result: CIImage
    if fill {
      result = scaled(fillScale).cropped(to: rect)
    } else {
      let fitScale = min(rect.width / e.width, rect.height / e.height)
      let background = scaled(fillScale)
        .clampedToExtent()
        .applyingGaussianBlur(sigma: Double(max(rect.width, rect.height) * 0.03))
        .applyingFilter("CIColorControls", parameters: [kCIInputBrightnessKey: -0.12])
        .cropped(to: rect)
      result = scaled(fitScale).composited(over: background).cropped(to: rect)
    }
    if cornerRadius > 0.5,
      let mask = CIFilter(
        name: "CIRoundedRectangleGenerator",
        parameters: [
          "inputExtent": CIVector(cgRect: rect),
          "inputRadius": min(cornerRadius, min(rect.width, rect.height) / 2),
          "inputColor": CIColor.white,
        ])?.outputImage
    {
      result = result.applyingFilter(
        "CIBlendWithMask",
        parameters: [kCIInputBackgroundImageKey: CIImage.empty(), kCIInputMaskImageKey: mask])
    }
    return result
  }

  static func tagRec709(_ buffer: CVPixelBuffer) {
    CVBufferSetAttachment(
      buffer, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
    CVBufferSetAttachment(
      buffer, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)
    CVBufferSetAttachment(
      buffer, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
  }
}
