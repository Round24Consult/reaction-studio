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

/// A stretch of the take that stays in the output, in camera-clock seconds. Kept stretches
/// play one after another; whatever lies between them is cut.
public struct ComposerClip {
  public var camStart: Double
  public var camEnd: Double

  public init(camStart: Double, camEnd: Double) {
    self.camStart = camStart
    self.camEnd = camEnd
  }
}

/// What shows where no window covers the frame, and around a fitted picture.
public struct ComposerBackground {
  /// 0...1 each.
  public var red: Double
  public var green: Double
  public var blue: Double
  /// true: a blurred, darkened copy of the picture instead of the color.
  public var blur: Bool

  public init(red: Double, green: Double, blue: Double, blur: Bool) {
    self.red = red
    self.green = green
    self.blue = blue
    self.blur = blur
  }

  public static let blurred = ComposerBackground(red: 0, green: 0, blue: 0, blur: true)
}

/// A zoom keyframe at `t` (camera-clock seconds): the picture is magnified `scale` times
/// (1 = whole picture) around (`cx`, `cy`), normalized with the origin top-left.
public struct ComposerZoomKey {
  public var t: Double
  public var scale: Double
  public var cx: Double
  public var cy: Double

  public init(t: Double, scale: Double, cx: Double, cy: Double) {
    self.t = t
    self.scale = scale
    self.cx = cx
    self.cy = cy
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
  /// The stretches of the take to keep, in order. Empty keeps the whole take.
  public var clips: [ComposerClip]
  public var background: ComposerBackground
  /// Zoom keyframes for each picture, sorted by time. Empty means no zoom.
  public var sourceZoom: [ComposerZoomKey]
  public var cameraZoom: [ComposerZoomKey]

  public init(
    sourceURL: URL, cameraURL: URL, outputURL: URL, width: Int, height: Int, fps: Int,
    panes: [ComposerPane], segments: [ComposerSegment], sourceVolume: Float, micVolume: Float,
    sourceIsImage: Bool = false, clips: [ComposerClip] = [],
    background: ComposerBackground = .blurred, sourceZoom: [ComposerZoomKey] = [],
    cameraZoom: [ComposerZoomKey] = []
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
    self.clips = clips
    self.background = background
    self.sourceZoom = sourceZoom
    self.cameraZoom = cameraZoom
  }

  /// What can change without rebuilding the composition.
  public var look: ComposerLook {
    ComposerLook(
      panes: panes, background: background,
      sourceZoom: sourceZoom.sorted { $0.t < $1.t }, cameraZoom: cameraZoom.sorted { $0.t < $1.t })
  }
}

/// How each frame is drawn: the windows, the background and the zooms.
public struct ComposerLook {
  public var panes: [ComposerPane]
  public var background: ComposerBackground
  public var sourceZoom: [ComposerZoomKey]
  public var cameraZoom: [ComposerZoomKey]
}

/// The look a composition draws with. The preview changes it while you edit; the compositor
/// reads it for every frame, and keeps the last pictures it drew so a paused preview can be
/// redrawn without decoding again.
public final class ComposerLiveLook: @unchecked Sendable {
  private let lock = NSLock()
  private var value: ComposerLook
  private var lastInputs: (source: CIImage?, camera: CIImage?, takeTime: Double)?

  public init(_ look: ComposerLook) {
    value = look
  }

  public var look: ComposerLook {
    get {
      lock.lock()
      defer { lock.unlock() }
      return value
    }
    set {
      lock.lock()
      value = newValue
      lock.unlock()
    }
  }

  func remember(source: CIImage?, camera: CIImage?, takeTime: Double) {
    lock.lock()
    lastInputs = (source, camera, takeTime)
    lock.unlock()
  }

  func remembered() -> (source: CIImage?, camera: CIImage?, takeTime: Double)? {
    lock.lock()
    defer { lock.unlock() }
    return lastInputs
  }

  func forget() {
    lock.lock()
    lastInputs = nil
    lock.unlock()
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
    let live: ComposerLiveLook
    let sourceAudio: AVMutableCompositionTrack?
    let cameraAudio: AVMutableCompositionTrack?
    /// Where each kept clip landed: output start, take start, length (seconds).
    let clipMap: [ClipPlacement]
  }

  static let timescale: CMTimeScale = 6000

  static func time(_ seconds: Double) -> CMTime {
    CMTime(seconds: seconds, preferredTimescale: timescale)
  }

  /// The clips to lay out: inside the take, in order, not overlapping. None means the whole take.
  static func normalizedClips(_ clips: [ComposerClip], takeDuration: Double) -> [ComposerClip] {
    var result: [ComposerClip] = []
    for clip in clips.sorted(by: { $0.camStart < $1.camStart }) {
      let start = max(clip.camStart, result.last?.camEnd ?? 0, 0)
      let end = min(clip.camEnd, takeDuration)
      if end - start >= 0.001 { result.append(ComposerClip(camStart: start, camEnd: end)) }
    }
    return result.isEmpty ? [ComposerClip(camStart: 0, camEnd: takeDuration)] : result
  }

  /// Moves take-clock segments onto the output clock, keeping only what falls inside a clip.
  static func outputSegments(_ segments: [ComposerSegment], clips: [ClipPlacement]) -> [ComposerSegment] {
    var result: [ComposerSegment] = []
    for clip in clips {
      for seg in segments {
        let start = max(seg.camStart, clip.takeStart)
        let end = min(seg.camEnd, clip.takeStart + clip.duration)
        guard end - start > 1e-6 else { continue }
        result.append(
          ComposerSegment(
            camStart: clip.outStart + (start - clip.takeStart),
            camEnd: clip.outStart + (end - clip.takeStart),
            sourceStart: seg.freeze ? seg.sourceStart : seg.sourceStart + (start - seg.camStart),
            freeze: seg.freeze))
      }
    }
    return result
  }

  static func audioMix(
    source: AVMutableCompositionTrack?, camera: AVMutableCompositionTrack?, sourceVolume: Float,
    micVolume: Float
  ) -> AVMutableAudioMix {
    let mix = AVMutableAudioMix()
    var params: [AVMutableAudioMixInputParameters] = []
    if let source {
      let p = AVMutableAudioMixInputParameters(track: source)
      p.setVolume(max(0, min(1, sourceVolume)), at: .zero)
      params.append(p)
    }
    if let camera {
      let p = AVMutableAudioMixInputParameters(track: camera)
      p.setVolume(max(0, min(1, micVolume)), at: .zero)
      params.append(p)
    }
    mix.inputParameters = params
    return mix
  }

  static func build(_ request: ComposerExportRequest, live: ComposerLiveLook? = nil) async throws -> Built {
    guard request.width > 0, request.height > 0 else {
      throw ComposerError.invalidRequest("render size must be positive")
    }
    let cameraAsset = AVURLAsset(url: request.cameraURL)
    guard let camVideo = try await cameraAsset.loadTracks(withMediaType: .video).first else {
      throw ComposerError.missingVideoTrack("camera")
    }
    let camAudio = try await cameraAsset.loadTracks(withMediaType: .audio).first
    let camTrackRange = try await camVideo.load(.timeRange)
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

    // Camera + mic: the kept clips of the take, one after another. This is the master timeline.
    var compCamAudio: AVMutableCompositionTrack?
    let camAudioRange = try await camAudio?.load(.timeRange)
    if camAudio != nil {
      compCamAudio = composition.addMutableTrack(
        withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
    }
    var placements: [ClipPlacement] = []
    for clip in normalizedClips(request.clips, takeDuration: camTrackRange.duration.seconds) {
      let at = trackEnd(compCamVideo)
      let fileRange = CMTimeRange(
        start: CMTimeAdd(camTrackRange.start, time(clip.camStart)),
        end: CMTimeMinimum(CMTimeAdd(camTrackRange.start, time(clip.camEnd)), camTrackRange.end))
      guard fileRange.duration > .zero else { continue }
      try compCamVideo.insertTimeRange(fileRange, of: camVideo, at: at)
      if let camAudio, let compCamAudio, let camAudioRange {
        let heard = CMTimeRangeGetIntersection(camAudioRange, otherRange: fileRange)
        if heard.duration > .zero {
          let heardAt = CMTimeAdd(at, CMTimeSubtract(heard.start, fileRange.start))
          try padTo(heardAt, compCamAudio)
          try compCamAudio.insertTimeRange(heard, of: camAudio, at: CMTimeMaximum(heardAt, trackEnd(compCamAudio)))
        }
      }
      let placedEnd = trackEnd(compCamVideo)
      placements.append(
        ClipPlacement(
          outStart: at.seconds, takeStart: clip.camStart,
          duration: CMTimeSubtract(placedEnd, at).seconds))
    }
    let outDuration = trackEnd(compCamVideo)
    guard outDuration > .zero else { throw ComposerError.invalidRequest("nothing left to export") }

    var compSrcAudio: AVMutableCompositionTrack?
    if srcAudio != nil {
      compSrcAudio = composition.addMutableTrack(
        withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
    }

    // Source: play ranges and freeze frames laid out along the output timeline.
    let segments =
      (srcVideo == nil ? [] : outputSegments(request.segments, clips: placements))
      .filter { $0.camEnd > $0.camStart }
      .sorted { $0.camStart < $1.camStart }
    for seg in segments {
      guard let srcVideo, let compSrcVideo else { break }
      let segStart = time(seg.camStart)
      let segEnd = CMTimeMinimum(time(seg.camEnd), outDuration)
      guard segEnd > segStart else { continue }
      try padTo(segStart, compSrcVideo)
      if let compSrcAudio { try padTo(segStart, compSrcAudio) }
      // Insert at the track's real end so rounding never leaves overlaps.
      let at = CMTimeMaximum(trackEnd(compSrcVideo), segStart)
      let wanted = CMTimeSubtract(segEnd, at)
      if ProcessInfo.processInfo.environment["COMPOSER_DEBUG"] != nil {
        print("[debug] seg out \(seg.camStart)-\(seg.camEnd) src \(seg.sourceStart) freeze=\(seg.freeze) trackEnd=\(trackEnd(compSrcVideo).seconds) at=\(at.seconds) wanted=\(wanted.seconds)")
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
            try padTo(at, compSrcAudio)
            try compSrcAudio.insertTimeRange(range, of: srcAudio, at: CMTimeMaximum(at, trackEnd(compSrcAudio)))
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
          try padTo(at, compSrcAudio)
          compSrcAudio.insertEmptyTimeRange(CMTimeRange(start: trackEnd(compSrcAudio), end: CMTimeAdd(at, wanted)))
        }
      }
    }

    if ProcessInfo.processInfo.environment["COMPOSER_DEBUG"] != nil {
      for (name, track) in [("srcV", compSrcVideo), ("srcA", compSrcAudio), ("camV", Optional(compCamVideo)), ("camA", compCamAudio)] {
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
    let liveLook = live ?? ComposerLiveLook(request.look)
    let instruction = ReactionInstruction(
      timeRange: CMTimeRange(start: .zero, duration: outDuration),
      cameraTrackID: compCamVideo.trackID,
      sourceTrackID: compSrcVideo?.trackID ?? kCMPersistentTrackID_Invalid,
      cameraOrientation: orientation(for: camTransform),
      sourceOrientation: orientation(for: srcTransform),
      renderSize: renderSize,
      live: liveLook,
      clipMap: placements,
      sourceStill: still
    )
    let videoComposition = AVMutableVideoComposition()
    videoComposition.customVideoCompositorClass = ReactionCompositor.self
    videoComposition.renderSize = renderSize
    videoComposition.frameDuration = CMTime(value: 1, timescale: CMTimeScale(max(1, request.fps)))
    videoComposition.instructions = [instruction]

    return Built(
      composition: composition,
      videoComposition: videoComposition,
      audioMix: audioMix(
        source: compSrcAudio, camera: compCamAudio, sourceVolume: request.sourceVolume,
        micVolume: request.micVolume),
      timeRange: CMTimeRange(start: .zero, duration: outDuration),
      live: liveLook,
      sourceAudio: compSrcAudio,
      cameraAudio: compCamAudio,
      clipMap: placements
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
  /// Small JPEG frames of `url` at `times` (seconds), written to `outputDir` as
  /// thumb_<ms>.jpg. Frames already there are reused. A frame that can't be made comes back
  /// as an empty path.
  public static func thumbnails(url: URL, times: [Double], outputDir: URL, maxSide: Int) async throws -> [String] {
    try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)
    let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
    generator.appliesPreferredTrackTransform = true
    generator.maximumSize = CGSize(width: maxSide, height: maxSide)
    let tolerance = CMTime(seconds: 0.25, preferredTimescale: 600)
    generator.requestedTimeToleranceBefore = tolerance
    generator.requestedTimeToleranceAfter = tolerance
    var paths: [String] = []
    for t in times {
      try Task.checkCancellation()
      let out = outputDir.appendingPathComponent("thumb_\(Int((max(0, t) * 1000).rounded())).jpg")
      if FileManager.default.fileExists(atPath: out.path) {
        paths.append(out.path)
        continue
      }
      let at = CMTime(seconds: max(0, t), preferredTimescale: 600)
      do {
        let image: CGImage
        if #available(iOS 16.0, macOS 13.0, *) {
          image = try await generator.image(at: at).image
        } else {
          image = try generator.copyCGImage(at: at, actualTime: nil)
        }
        try writeJPEG(image, to: out, quality: 0.7)
        paths.append(out.path)
      } catch {
        paths.append("")
      }
    }
    return paths
  }

  static func writeJPEG(_ image: CGImage, to url: URL, quality: Double) throws {
    guard let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.jpeg" as CFString, 1, nil)
    else { throw ComposerError.exportFailed("could not write \(url.lastPathComponent)") }
    CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
    guard CGImageDestinationFinalize(dest) else {
      throw ComposerError.exportFailed("could not write \(url.lastPathComponent)")
    }
  }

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

/// Where a kept clip sits on the output clock (seconds).
struct ClipPlacement {
  let outStart: Double
  let takeStart: Double
  let duration: Double
}

/// Zoom maths shared by the export and the preview (the app mirrors it in Dart).
enum ZoomMath {
  struct Value: Equatable {
    var scale: Double
    var cx: Double
    var cy: Double
  }

  static let maxScale = 5.0

  /// The zoom at take time `t`. Between keyframes it eases in and out; before the first and
  /// after the last it holds. Keys must be sorted by time.
  static func value(_ keys: [ComposerZoomKey], at t: Double) -> Value? {
    guard let first = keys.first, let last = keys.last else { return nil }
    if keys.count == 1 || t <= first.t { return clamped(first) }
    if t >= last.t { return clamped(last) }
    for i in 1..<keys.count where t < keys[i].t {
      let a = keys[i - 1]
      let b = keys[i]
      let span = b.t - a.t
      let u = span > 0 ? (t - a.t) / span : 1
      let e = u * u * (3 - 2 * u)
      return clamped(
        ComposerZoomKey(
          t: t, scale: a.scale + (b.scale - a.scale) * e, cx: a.cx + (b.cx - a.cx) * e,
          cy: a.cy + (b.cy - a.cy) * e))
    }
    return clamped(last)
  }

  /// Keeps the magnified region inside the picture.
  static func clamped(_ k: ComposerZoomKey) -> Value {
    let scale = min(max(k.scale, 1), maxScale)
    let half = 0.5 / scale
    return Value(scale: scale, cx: min(max(k.cx, half), 1 - half), cy: min(max(k.cy, half), 1 - half))
  }

  /// The magnified part of `image`, moved to the origin.
  static func apply(_ value: Value?, to image: CIImage) -> CIImage {
    guard let value, value.scale > 1.0001 else { return image }
    let e = image.extent
    let w = e.width / value.scale
    let h = e.height / value.scale
    // Normalized top-left centre -> Core Image bottom-left pixels.
    let rect = CGRect(
      x: e.minX + value.cx * e.width - w / 2,
      y: e.minY + (1 - value.cy) * e.height - h / 2,
      width: w, height: h)
    return image.cropped(to: rect).transformed(by: CGAffineTransform(translationX: -rect.minX, y: -rect.minY))
  }
}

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
  let renderSize: CGSize
  let live: ComposerLiveLook
  let clipMap: [ClipPlacement]
  /// A still image used as the source instead of a source track.
  let sourceStill: CIImage?

  init(
    timeRange: CMTimeRange, cameraTrackID: CMPersistentTrackID, sourceTrackID: CMPersistentTrackID,
    cameraOrientation: CGImagePropertyOrientation, sourceOrientation: CGImagePropertyOrientation,
    renderSize: CGSize, live: ComposerLiveLook, clipMap: [ClipPlacement], sourceStill: CIImage? = nil
  ) {
    self.timeRange = timeRange
    self.cameraTrackID = cameraTrackID
    self.sourceTrackID = sourceTrackID
    self.cameraOrientation = cameraOrientation
    self.sourceOrientation = sourceOrientation
    self.renderSize = renderSize
    self.live = live
    self.clipMap = clipMap
    self.sourceStill = sourceStill
    self.requiredSourceTrackIDs =
      sourceTrackID == kCMPersistentTrackID_Invalid
      ? [NSNumber(value: cameraTrackID)]
      : [NSNumber(value: cameraTrackID), NSNumber(value: sourceTrackID)]
  }

  /// Take time (camera clock) shown at output time `t`.
  func takeTime(at t: Double) -> Double {
    guard var clip = clipMap.first else { return t }
    for c in clipMap where c.outStart <= t { clip = c }
    return clip.takeStart + min(max(t - clip.outStart, 0), clip.duration)
  }
}

final class ReactionCompositor: NSObject, AVVideoCompositing {
  static let ciContext: CIContext = {
    if let device = MTLCreateSystemDefaultDevice() {
      return CIContext(mtlDevice: device, options: [.cacheIntermediates: false])
    }
    return CIContext(options: [.cacheIntermediates: false])
  }()
  static let outputColorSpace =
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
    let takeTime = instruction.takeTime(at: request.compositionTime.seconds)
    instruction.live.remember(source: sourceImage, camera: cameraImage, takeTime: takeTime)

    let size = instruction.renderSize
    let frame = Self.compose(
      source: sourceImage, camera: cameraImage, look: instruction.live.look, takeTime: takeTime, size: size)
    Self.tagRec709(output)
    Self.ciContext.render(
      frame, to: output, bounds: CGRect(origin: .zero, size: size), colorSpace: Self.outputColorSpace)
    return output
  }

  /// Draws the last pictures the compositor saw with the look as it is now, into `output`.
  /// False when nothing has been drawn yet.
  static func redraw(_ live: ComposerLiveLook, size: CGSize, into output: CVPixelBuffer) -> Bool {
    guard let inputs = live.remembered() else { return false }
    let frame = compose(
      source: inputs.source, camera: inputs.camera, look: live.look, takeTime: inputs.takeTime, size: size)
    tagRec709(output)
    ciContext.render(frame, to: output, bounds: CGRect(origin: .zero, size: size), colorSpace: outputColorSpace)
    return true
  }

  /// One output frame: the background, then every window in order.
  static func compose(
    source: CIImage?, camera: CIImage?, look: ComposerLook, takeTime: Double, size: CGSize
  ) -> CIImage {
    let canvasRect = CGRect(origin: .zero, size: size)
    let minSide = min(size.width, size.height)
    let bg = look.background

    // Normalized top-left rect -> Core Image bottom-left pixels.
    let placed: [(pane: ComposerPane, rect: CGRect)] = look.panes.compactMap { pane in
      let r = pane.rect
      let rect = CGRect(
        x: r.minX * size.width,
        y: (1 - r.minY - r.height) * size.height,
        width: r.width * size.width,
        height: r.height * size.height
      ).integral.intersection(canvasRect)
      return rect.width >= 1 && rect.height >= 1 ? (pane, rect) : nil
    }

    var canvas = CIImage(color: CIColor(red: bg.red, green: bg.green, blue: bg.blue)).cropped(to: canvasRect)
    if bg.blur && !covers(placed, canvasRect) {
      // The first window's picture, blurred across the whole frame.
      let first = placed.first.flatMap { $0.pane.content == .source ? source : camera } ?? source ?? camera
      if let first { canvas = blurredFill(first, in: canvasRect) }
    }

    for (pane, rect) in placed {
      let isSource = pane.content == .source
      guard var image = isSource ? source : camera else { continue }
      image = ZoomMath.apply(ZoomMath.value(isSource ? look.sourceZoom : look.cameraZoom, at: takeTime), to: image)
      if pane.mirror { image = upright(image, .upMirrored) }
      let drawn = place(
        image, in: rect, fill: pane.fill, cornerRadius: CGFloat(pane.cornerRadius) * minSide,
        blurBackdrop: bg.blur)
      canvas = drawn.composited(over: canvas)
    }
    return canvas
  }

  /// True when the windows leave no part of the frame showing.
  static func covers(_ placed: [(pane: ComposerPane, rect: CGRect)], _ canvas: CGRect) -> Bool {
    if placed.contains(where: { $0.pane.cornerRadius <= 0 && $0.rect.contains(canvas) }) { return true }
    guard placed.allSatisfy({ $0.pane.cornerRadius <= 0 }) else { return false }
    let area = placed.reduce(0.0) { $0 + Double($1.rect.width * $1.rect.height) }
    return area >= Double(canvas.width * canvas.height)
  }

  /// Applies an orientation and moves the image back to the origin.
  static func upright(_ image: CIImage, _ orientation: CGImagePropertyOrientation) -> CIImage {
    let oriented = orientation == .up ? image : image.oriented(orientation)
    let e = oriented.extent
    return oriented.transformed(by: CGAffineTransform(translationX: -e.minX, y: -e.minY))
  }

  /// `image` scaled to cover `rect`, blurred and darkened.
  static func blurredFill(_ image: CIImage, in rect: CGRect) -> CIImage {
    let e = image.extent
    guard e.width > 0, e.height > 0 else { return CIImage.empty() }
    let s = max(rect.width / e.width, rect.height / e.height)
    return image
      .transformed(by: CGAffineTransform(translationX: -e.minX, y: -e.minY))
      .transformed(by: CGAffineTransform(scaleX: s, y: s))
      .transformed(
        by: CGAffineTransform(
          translationX: rect.minX + (rect.width - e.width * s) / 2,
          y: rect.minY + (rect.height - e.height * s) / 2))
      .clampedToExtent()
      .applyingGaussianBlur(sigma: Double(max(rect.width, rect.height) * 0.03))
      .applyingFilter("CIColorControls", parameters: [kCIInputBrightnessKey: -0.12])
      .cropped(to: rect)
  }

  static func place(
    _ image: CIImage, in rect: CGRect, fill: Bool, cornerRadius: CGFloat, blurBackdrop: Bool = true
  ) -> CIImage {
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
      let fitted = scaled(fitScale).cropped(to: rect)
      // Over a blurred copy of itself, or over nothing so the background colour shows.
      result = blurBackdrop ? fitted.composited(over: blurredFill(image, in: rect)).cropped(to: rect) : fitted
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
