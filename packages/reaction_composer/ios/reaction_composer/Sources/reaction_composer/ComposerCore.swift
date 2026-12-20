// Core of the reaction export engine. Pure AVFoundation + Core Image: no Flutter or UIKit,
// so the same file compiles for iOS (the plugin) and macOS (the test harness).

import AVFoundation
import CoreImage
import Foundation
import ImageIO
import Metal
import Vision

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
/// at `speed` (2 = twice as fast) for (camEnd - camStart) seconds of camera; in a freeze
/// segment it holds the frame at `sourceStart` and its audio is silent.
public struct ComposerSegment {
  public var camStart: Double
  public var camEnd: Double
  public var sourceStart: Double
  public var freeze: Bool
  public var speed: Double

  public init(camStart: Double, camEnd: Double, sourceStart: Double, freeze: Bool, speed: Double = 1) {
    self.camStart = camStart
    self.camEnd = camEnd
    self.sourceStart = sourceStart
    self.freeze = freeze
    self.speed = speed > 0 ? speed : 1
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

/// Colour adjustments for one picture. The defaults change nothing.
public struct ComposerAdjust: Equatable {
  /// -1...1
  public var brightness: Double
  /// 0...2, 1 = unchanged
  public var contrast: Double
  /// 0...2, 1 = unchanged
  public var saturation: Double
  /// -1 (cooler) ... 1 (warmer)
  public var warmth: Double
  /// 0...1: more colour where it's dull, leaving skin alone.
  public var vibrance: Double
  /// 0...1: lifts dark areas.
  public var shadows: Double
  /// 0...1: brings back bright areas.
  public var highlights: Double
  /// 0...1
  public var sharpen: Double
  /// 0...1: softens skin (Retouch).
  public var smooth: Double

  public init(
    brightness: Double = 0, contrast: Double = 1, saturation: Double = 1, warmth: Double = 0,
    vibrance: Double = 0, shadows: Double = 0, highlights: Double = 0, sharpen: Double = 0, smooth: Double = 0
  ) {
    self.brightness = brightness
    self.contrast = contrast
    self.saturation = saturation
    self.warmth = warmth
    self.vibrance = vibrance
    self.shadows = shadows
    self.highlights = highlights
    self.sharpen = sharpen
    self.smooth = smooth
  }

  public static let none = ComposerAdjust()
  public var isNone: Bool { self == .none }
}

/// Text, a picture or a video drawn over the frame from `start` to `end` (take clock).
public struct ComposerOverlay {
  public enum Kind { case text, image, video }
  public enum TextStyle { case plain, box, outline }

  public var id: String
  public var kind: Kind
  public var start: Double
  public var end: Double
  /// Centre, normalized with the origin top-left.
  public var cx: Double
  public var cy: Double
  /// Text: font size as a share of the frame's shorter side. Picture or video: width as a
  /// share of the frame width.
  public var size: Double
  public var opacity: Double
  public var text: String
  public var textStyle: TextStyle
  /// 0xRRGGBB: the text colour (plain, outline) or the box colour (box).
  public var color: UInt32
  /// Picture or video file.
  public var path: String

  public init(
    id: String, kind: Kind, start: Double, end: Double, cx: Double, cy: Double, size: Double,
    opacity: Double = 1, text: String = "", textStyle: TextStyle = .plain, color: UInt32 = 0xFFFFFF,
    path: String = ""
  ) {
    self.id = id
    self.kind = kind
    self.start = start
    self.end = end
    self.cx = cx
    self.cy = cy
    self.size = size
    self.opacity = opacity
    self.text = text
    self.textStyle = textStyle
    self.color = color
    self.path = path
  }
}

public struct ComposerCaptionWord {
  public var text: String
  public var start: Double
  public var end: Double

  public init(text: String, start: Double, end: Double) {
    self.text = text
    self.start = start
    self.end = end
  }
}

/// One caption on screen from `start` to `end` (take clock). With `words`, the highlight style
/// colours the word being spoken.
public struct ComposerCaptionCue {
  public var start: Double
  public var end: Double
  public var text: String
  public var words: [ComposerCaptionWord]

  public init(start: Double, end: Double, text: String, words: [ComposerCaptionWord] = []) {
    self.start = start
    self.end = end
    self.text = text
    self.words = words
  }
}

public struct ComposerCaptions {
  public enum Style { case classic, bold, highlight }

  public var cues: [ComposerCaptionCue]
  public var style: Style
  /// Centre of the caption, normalized from the top.
  public var cy: Double
  /// Font size as a share of the frame's shorter side.
  public var size: Double
  /// 0xRRGGBB for the spoken word in the highlight style.
  public var highlightColor: UInt32

  public init(cues: [ComposerCaptionCue], style: Style = .bold, cy: Double = 0.8, size: Double = 0.06,
              highlightColor: UInt32 = 0xFFD60A) {
    self.cues = cues
    self.style = style
    self.cy = cy
    self.size = size
    self.highlightColor = highlightColor
  }
}

/// Lowers the source's volume to `level` (0...1 of its volume) during `intervals` (take clock),
/// for example while you talk.
public struct ComposerDuck {
  public var intervals: [(start: Double, end: Double)]
  public var level: Float

  public init(intervals: [(start: Double, end: Double)], level: Float) {
    self.intervals = intervals
    self.level = level
  }
}

/// A visual effect over the whole frame from `start` to `end` (take clock).
public struct ComposerEffect {
  public enum Kind: String { case flash, shake, zoomPunch, glitch, blur, mono, vignette, pulse }

  public var kind: Kind
  public var start: Double
  public var end: Double
  /// 0...1
  public var intensity: Double

  public init(kind: Kind, start: Double, end: Double, intensity: Double = 0.7) {
    self.kind = kind
    self.start = start
    self.end = end
    self.intensity = intensity
  }
}

/// How the picture moves across each cut between kept clips.
public enum ComposerTransition: String { case none, flash, fadeBlack, zoom, blur, glitch }

/// A sound on the finished video's timeline: music, a sound effect, a voice-over or speech.
public struct ComposerAudioClip {
  public var path: String
  /// Where it starts in the finished video, and where in its file it starts (seconds).
  public var at: Double
  public var from: Double
  public var duration: Double
  /// 0...1
  public var volume: Float
  public var fadeIn: Double
  public var fadeOut: Double
  /// Lowered while you talk, by `ComposerExportRequest.musicDuck`.
  public var duck: Bool

  public init(
    path: String, at: Double, from: Double = 0, duration: Double, volume: Float = 1,
    fadeIn: Double = 0, fadeOut: Double = 0, duck: Bool = false
  ) {
    self.path = path
    self.at = at
    self.from = from
    self.duration = duration
    self.volume = volume
    self.fadeIn = fadeIn
    self.fadeOut = fadeOut
    self.duck = duck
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
  /// Drawn over the windows in order, captions on top.
  public var overlays: [ComposerOverlay]
  public var captions: ComposerCaptions?
  public var sourceAdjust: ComposerAdjust
  public var cameraAdjust: ComposerAdjust
  /// Cut the person out of the camera picture, so what's behind it shows.
  public var cameraCutout: Bool
  public var duck: ComposerDuck?
  /// Sounds laid over the video, on the output clock.
  public var audioClips: [ComposerAudioClip]
  /// When you talk (take clock) and how low the sounds marked `duck` go then.
  public var musicDuck: ComposerDuck?
  public var whistleDuck: ComposerDuck?
  /// Your voice from this file instead of the camera's sound (for example after a clean-up);
  /// it runs on the camera's clock.
  public var micAudioURL: URL?
  public var sourceAudioURLs: [URL]
  public var sourceAudioGains: [Double]
  public var effects: [ComposerEffect]
  public var transition: ComposerTransition
  /// Seconds, centred on each cut.
  public var transitionDuration: Double

  public init(
    sourceURL: URL, cameraURL: URL, outputURL: URL, width: Int, height: Int, fps: Int,
    panes: [ComposerPane], segments: [ComposerSegment], sourceVolume: Float, micVolume: Float,
    sourceIsImage: Bool = false, clips: [ComposerClip] = [],
    background: ComposerBackground = .blurred, sourceZoom: [ComposerZoomKey] = [],
    cameraZoom: [ComposerZoomKey] = [], overlays: [ComposerOverlay] = [],
    captions: ComposerCaptions? = nil, sourceAdjust: ComposerAdjust = .none,
    cameraAdjust: ComposerAdjust = .none, cameraCutout: Bool = false, duck: ComposerDuck? = nil,
    audioClips: [ComposerAudioClip] = [], musicDuck: ComposerDuck? = nil, whistleDuck: ComposerDuck? = nil, micAudioURL: URL? = nil,
    sourceAudioURLs: [URL] = [], sourceAudioGains: [Double] = [],
    effects: [ComposerEffect] = [], transition: ComposerTransition = .none, transitionDuration: Double = 0.3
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
    self.overlays = overlays
    self.captions = captions
    self.sourceAdjust = sourceAdjust
    self.cameraAdjust = cameraAdjust
    self.cameraCutout = cameraCutout
    self.duck = duck
    self.audioClips = audioClips
    self.musicDuck = musicDuck
    self.whistleDuck = whistleDuck
    self.micAudioURL = micAudioURL
    self.sourceAudioURLs = sourceAudioURLs
    self.sourceAudioGains = sourceAudioGains
    self.effects = effects
    self.transition = transition
    self.transitionDuration = transitionDuration
  }

  /// What can change without rebuilding the composition.
  public var look: ComposerLook {
    ComposerLook(
      panes: panes, background: background,
      sourceZoom: sourceZoom.sorted { $0.t < $1.t }, cameraZoom: cameraZoom.sorted { $0.t < $1.t },
      overlays: overlays, captions: captions, sourceAdjust: sourceAdjust, cameraAdjust: cameraAdjust,
      cameraCutout: cameraCutout, effects: effects, transition: transition,
      transitionDuration: transitionDuration)
  }
}

/// How each frame is drawn: the windows, the background and the zooms.
public struct ComposerLook {
  public var panes: [ComposerPane]
  public var background: ComposerBackground
  public var sourceZoom: [ComposerZoomKey]
  public var cameraZoom: [ComposerZoomKey]
  public var overlays: [ComposerOverlay] = []
  public var captions: ComposerCaptions?
  public var sourceAdjust: ComposerAdjust = .none
  public var cameraAdjust: ComposerAdjust = .none
  public var cameraCutout = false
  public var effects: [ComposerEffect] = []
  public var transition: ComposerTransition = .none
  public var transitionDuration = 0.3
}

/// The look a composition draws with. The preview changes it while you edit; the compositor
/// reads it for every frame, and keeps the last pictures it drew so a paused preview can be
/// redrawn without decoding again.
public final class ComposerLiveLook: @unchecked Sendable {
  private let lock = NSLock()
  private var value: ComposerLook
  private var lastInputs: (
    source: CIImage?, camera: CIImage?, overlays: [String: CIImage], takeTime: Double, outputTime: Double
  )?
  private var cutTimes: [Double] = []

  public init(_ look: ComposerLook) {
    value = look
  }

  /// Output times of the cuts between kept clips (set when the composition is built).
  var cuts: [Double] {
    get {
      lock.lock()
      defer { lock.unlock() }
      return cutTimes
    }
    set {
      lock.lock()
      cutTimes = newValue
      lock.unlock()
    }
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

  func remember(source: CIImage?, camera: CIImage?, overlays: [String: CIImage], takeTime: Double, outputTime: Double) {
    lock.lock()
    lastInputs = (source, camera, overlays, takeTime, outputTime)
    lock.unlock()
  }

  func remembered() -> (
    source: CIImage?, camera: CIImage?, overlays: [String: CIImage], takeTime: Double, outputTime: Double
  )? {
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
    let sourceAudio: [AVMutableCompositionTrack]
    let cameraAudio: AVMutableCompositionTrack?
    /// Where each kept clip landed: output start, take start, length (seconds).
    let clipMap: [ClipPlacement]
    /// The added sounds, packed onto as few tracks as don't overlap.
    let audioLanes: [AudioLane]
  }

  /// A composition track holding added sounds that don't overlap, as placed.
  struct AudioLane {
    let track: AVMutableCompositionTrack
    var clips: [ComposerAudioClip]
  }

  /// A video overlay's composition track.
  struct OverlayTrack {
    let trackID: CMPersistentTrackID
    let orientation: CGImagePropertyOrientation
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
            sourceStart: seg.freeze ? seg.sourceStart : seg.sourceStart + (start - seg.camStart) * seg.speed,
            freeze: seg.freeze, speed: seg.speed))
      }
    }
    return result
  }

  /// Seconds the source takes to fade down before you talk, and back up after.
  static let duckFall = 0.15
  static let duckRise = 0.3

  /// Duck intervals moved onto the output clock and merged where their fades would overlap.
  static func duckRanges(_ intervals: [(start: Double, end: Double)], clips: [ClipPlacement]) -> [(start: Double, end: Double)] {
    var pieces: [(start: Double, end: Double)] = []
    for clip in clips {
      for iv in intervals {
        let start = max(iv.start, clip.takeStart)
        let end = min(iv.end, clip.takeStart + clip.duration)
        if end - start > 0.01 {
          pieces.append((clip.outStart + start - clip.takeStart, clip.outStart + end - clip.takeStart))
        }
      }
    }
    pieces.sort { $0.start < $1.start }
    var merged: [(start: Double, end: Double)] = []
    for piece in pieces {
      if let last = merged.last, piece.start - duckFall <= last.end + duckRise + 0.01 {
        merged[merged.count - 1].end = max(last.end, piece.end)
      } else {
        merged.append(piece)
      }
    }
    return merged
  }

  static func audioMix(
    source: [AVMutableCompositionTrack], camera: AVMutableCompositionTrack?, sourceVolume: Float,
    micVolume: Float, sourceGains: [Double] = [], duck: ComposerDuck? = nil, clips: [ClipPlacement] = [],
    lanes: [AudioLane] = [], musicDuck: ComposerDuck? = nil, whistleDuck: ComposerDuck? = nil
  ) -> AVMutableAudioMix {
    let mix = AVMutableAudioMix()
    var params: [AVMutableAudioMixInputParameters] = []
    typealias Dips = [(start: Double, end: Double, low: Double)]
    func dips(_ spec: ComposerDuck?) -> Dips {
      guard let spec else { return [] }
      let low = Double(max(0, min(1, spec.level)))
      return duckRanges(spec.intervals, clips: clips).map { ($0.start, $0.end, low) }
    }
    let whistles = dips(whistleDuck)
    let sourceDips = dips(duck) + whistles
    let duration = clips.last.map { $0.outStart + $0.duration } ?? 0
    for (i, track) in source.enumerated() {
      let p = AVMutableAudioMixInputParameters(track: track)
      let gain = sourceGains.indices.contains(i) ? Float(sourceGains[i]) : 1
      let base = max(0, min(1, sourceVolume * gain))
      p.setVolume(base, at: .zero)
      if !sourceDips.isEmpty, base > 0 {
        let clip = ComposerAudioClip(path: "", at: 0, duration: duration, volume: base)
        applyEnvelope(p, clip, dips: sourceDips)
      }
      params.append(p)
    }
    if let camera {
      let p = AVMutableAudioMixInputParameters(track: camera)
      p.setVolume(max(0, min(1, micVolume)), at: .zero)
      params.append(p)
    }
    let musicDips = dips(musicDuck) + whistles
    for lane in lanes {
      let p = AVMutableAudioMixInputParameters(track: lane.track)
      p.setVolume(0, at: .zero)
      for clip in lane.clips {
        applyEnvelope(p, clip, dips: clip.duck ? musicDips : [])
      }
      params.append(p)
    }
    mix.inputParameters = params
    return mix
  }

  /// Combine fades and independent speech and whistle levels on the output clock.
  static func applyEnvelope(
    _ p: AVMutableAudioMixInputParameters, _ clip: ComposerAudioClip,
    dips: [(start: Double, end: Double, low: Double)]
  ) {
    let start = clip.at
    let end = clip.at + clip.duration
    let level = Double(max(0, min(1, clip.volume)))
    let fadeIn = min(max(0, clip.fadeIn), clip.duration / 2)
    let fadeOut = min(max(0, clip.fadeOut), clip.duration / 2)
    func fade(_ t: Double) -> Double {
      var g = 1.0
      if fadeIn > 0, t < start + fadeIn { g = min(g, (t - start) / fadeIn) }
      if fadeOut > 0, t > end - fadeOut { g = min(g, (end - t) / fadeOut) }
      return max(0, g)
    }
    func duckGain(_ t: Double) -> Double {
      var gain = 1.0
      for r in dips {
        if t >= r.start && t <= r.end { gain = min(gain, r.low) }
        if t >= r.start - duckFall && t < r.start {
          gain = min(gain, 1 + (r.low - 1) * (t - (r.start - duckFall)) / duckFall)
        }
        if t > r.end && t <= r.end + duckRise {
          gain = min(gain, r.low + (1 - r.low) * (t - r.end) / duckRise)
        }
      }
      return gain
    }
    var times: Set<Double> = [start, end, start + fadeIn, end - fadeOut]
    for r in dips {
      for t in [r.start - duckFall, r.start, r.end, r.end + duckRise] where t > start && t < end {
        times.insert(t)
      }
    }
    let points = times.filter { $0 >= start && $0 <= end }.sorted().map { t in
      (t: t, v: level * fade(t) * duckGain(t))
    }
    for (a, b) in zip(points, points.dropFirst()) where b.t - a.t > 0.0005 {
      p.setVolumeRamp(fromStartVolume: Float(a.v), toEndVolume: Float(b.v),
                      timeRange: CMTimeRange(start: time(a.t), end: time(b.t)))
    }
  }

  static func build(_ request: ComposerExportRequest, live: ComposerLiveLook? = nil) async throws -> Built {
    guard request.width > 0, request.height > 0 else {
      throw ComposerError.invalidRequest("render size must be positive")
    }
    let cameraAsset = AVURLAsset(url: request.cameraURL)
    guard let camVideo = try await cameraAsset.loadTracks(withMediaType: .video).first else {
      throw ComposerError.missingVideoTrack("camera")
    }
    let micAsset = request.micAudioURL.map { AVURLAsset(url: $0) }
    var camAudio = try await micAsset?.loadTracks(withMediaType: .audio).first
    if camAudio == nil { camAudio = try await cameraAsset.loadTracks(withMediaType: .audio).first }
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
    // An imported clip occupies the main track only, even after cuts and shape changes.
    let singleTrack = request.segments.isEmpty &&
      request.cameraURL.standardizedFileURL == request.sourceURL.standardizedFileURL
    let srcVideo = still == nil && !singleTrack ? try await sourceAsset.loadTracks(withMediaType: .video).first : nil
    if still == nil && !singleTrack && srcVideo == nil {
      throw ComposerError.missingVideoTrack("source")
    }
    // Stem files follow every source split, pause, speed change and replay. Never
    // silently substitute the original soundtrack if a requested stem is missing.
    var sourceTracks: [(media: AVAssetTrack, range: CMTimeRange, target: AVMutableCompositionTrack)] = []
    // AVAssetTrack does not retain its parent asset through insertion.
    let assets = request.sourceAudioURLs.isEmpty ? [sourceAsset] : request.sourceAudioURLs.map { AVURLAsset(url: $0) }
    defer { withExtendedLifetime(assets) {} }
    if srcVideo != nil {
      for asset in assets {
        guard let media = try await asset.loadTracks(withMediaType: .audio).first else {
          if request.sourceAudioURLs.isEmpty { continue }
          throw ComposerError.invalidRequest("Missing separated audio. Switch back to the original in Audio.")
        }
        guard let target = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
        else { throw ComposerError.exportFailed("Couldn't create source audio track.") }
        sourceTracks.append((media, try await media.load(.timeRange), target))
      }
    }
    let compSrcAudio = sourceTracks.map { $0.target }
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
      for track in compSrcAudio { try padTo(segStart, track) }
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
        // At speed s, `wanted` seconds of output use s times as much source.
        let speed = seg.speed
        let length = CMTimeMinimum(time(wanted.seconds * speed), available)
        if length > .zero {
          let range = CMTimeRange(start: start, duration: length)
          let shown = abs(speed - 1) < 0.001 ? length : time(length.seconds / speed)
          try compSrcVideo.insertTimeRange(range, of: srcVideo, at: at)
          if shown != length {
            compSrcVideo.scaleTimeRange(CMTimeRange(start: at, duration: length), toDuration: shown)
          }
          for audio in sourceTracks {
            let heard = CMTimeRangeGetIntersection(range, otherRange: audio.range)
            guard heard.duration > .zero else { continue }
            let delay = time(CMTimeSubtract(heard.start, start).seconds / speed)
            let audioAt = CMTimeMaximum(CMTimeAdd(at, delay), trackEnd(audio.target))
            try padTo(audioAt, audio.target)
            try audio.target.insertTimeRange(heard, of: audio.media, at: audioAt)
            if shown != length {
              audio.target.scaleTimeRange(CMTimeRange(start: audioAt, duration: heard.duration),
                                          toDuration: time(heard.duration.seconds / speed))
            }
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
        for track in compSrcAudio { try padTo(CMTimeAdd(at, wanted), track) }
      }
    }

    // Video overlays: a track each, laid out where their stretch of the take survives the cuts.
    // Their sound is left out.
    var overlayTracks: [String: OverlayTrack] = [:]
    for overlay in request.overlays where overlay.kind == .video && overlay.end > overlay.start {
      let asset = AVURLAsset(url: URL(fileURLWithPath: overlay.path))
      guard let media = try? await asset.loadTracks(withMediaType: .video).first,
        let mediaRange = try? await media.load(.timeRange),
        let comp = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
      else { continue }
      let transform = (try? await media.load(.preferredTransform)) ?? .identity
      for clip in placements {
        let start = max(overlay.start, clip.takeStart)
        let end = min(overlay.end, clip.takeStart + clip.duration)
        let mediaStart = start - overlay.start
        let mediaEnd = min(end - overlay.start, mediaRange.duration.seconds)
        guard mediaEnd - mediaStart > 0.001 else { continue }
        let at = time(clip.outStart + start - clip.takeStart)
        try padTo(at, comp)
        try comp.insertTimeRange(
          CMTimeRange(start: CMTimeAdd(mediaRange.start, time(mediaStart)), end: CMTimeAdd(mediaRange.start, time(mediaEnd))),
          of: media, at: CMTimeMaximum(at, trackEnd(comp)))
      }
      if comp.segments.allSatisfy(\.isEmpty) {
        composition.removeTrack(comp)
        continue
      }
      overlayTracks[overlay.id] = OverlayTrack(trackID: comp.trackID, orientation: orientation(for: transform))
    }

    // Added sounds: each on the first track that's free when it starts.
    var lanes: [AudioLane] = []
    for clip in request.audioClips.sorted(by: { $0.at < $1.at }) {
      let asset = AVURLAsset(url: URL(fileURLWithPath: clip.path))
      guard let media = try? await asset.loadTracks(withMediaType: .audio).first,
        let mediaRange = try? await media.load(.timeRange)
      else { continue }
      let start = max(0, clip.at)
      let from = max(0, clip.from + (start - clip.at))
      let length = min(clip.at + clip.duration, outDuration.seconds) - start
      let placed = min(length, mediaRange.duration.seconds - from)
      guard placed > 0.01 else { continue }
      let index: Int
      if let free = lanes.firstIndex(where: { trackEnd($0.track).seconds <= start + 0.0005 }) {
        index = free
      } else {
        guard
          let track = composition.addMutableTrack(
            withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
        else { continue }
        lanes.append(AudioLane(track: track, clips: []))
        index = lanes.count - 1
      }
      let track = lanes[index].track
      try padTo(time(start), track)
      let at = CMTimeMaximum(time(start), trackEnd(track))
      try track.insertTimeRange(
        CMTimeRange(start: CMTimeAdd(mediaRange.start, time(from)), duration: time(placed)),
        of: media, at: at)
      lanes[index].clips.append(
        ComposerAudioClip(
          path: clip.path, at: at.seconds, from: from, duration: placed, volume: clip.volume,
          fadeIn: clip.fadeIn, fadeOut: clip.fadeOut, duck: clip.duck))
    }

    if ProcessInfo.processInfo.environment["COMPOSER_DEBUG"] != nil {
      for (name, track) in [("srcV", compSrcVideo), ("srcA", compSrcAudio.first), ("camV", Optional(compCamVideo)), ("camA", compCamAudio)] {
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
    liveLook.cuts = placements.dropFirst().map(\.outStart)
    let instruction = ReactionInstruction(
      timeRange: CMTimeRange(start: .zero, duration: outDuration),
      cameraTrackID: compCamVideo.trackID,
      sourceTrackID: compSrcVideo?.trackID ?? kCMPersistentTrackID_Invalid,
      cameraOrientation: orientation(for: camTransform),
      sourceOrientation: orientation(for: srcTransform),
      renderSize: renderSize,
      live: liveLook,
      clipMap: placements,
      overlayTracks: overlayTracks,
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
        micVolume: request.micVolume, sourceGains: request.sourceAudioGains, duck: request.duck, clips: placements, lanes: lanes,
        musicDuck: request.musicDuck, whistleDuck: request.whistleDuck),
      timeRange: CMTimeRange(start: .zero, duration: outDuration),
      live: liveLook,
      sourceAudio: compSrcAudio,
      cameraAudio: compCamAudio,
      clipMap: placements,
      audioLanes: lanes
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
    // Sped-up or slowed-down video keeps its voices at their natural pitch.
    session.audioTimePitchAlgorithm = .spectral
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

  /// The finished video's frame at `atSec` (output clock), drawn exactly as the export draws it,
  /// saved as a JPEG at the request's size.
  public static func renderFrame(_ request: ComposerExportRequest, atSec: Double, to url: URL) async throws {
    let built = try await build(request)
    let generator = AVAssetImageGenerator(asset: built.composition)
    generator.videoComposition = built.videoComposition
    generator.requestedTimeToleranceBefore = .zero
    generator.requestedTimeToleranceAfter = .zero
    let duration = built.timeRange.duration.seconds
    let at = time(min(max(0, atSec), max(0, duration - 0.04)))
    let image: CGImage
    if #available(iOS 16.0, macOS 13.0, *) {
      image = try await generator.image(at: at).image
    } else {
      image = try generator.copyCGImage(at: at, actualTime: nil)
    }
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try writeJPEG(image, to: url, quality: 0.92)
  }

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

  /// Keeps the scale between 1 and `maxScale` and the centre on the picture. Where the centre may
  /// go also depends on the window's shape: see `inWindow`.
  static func clamped(_ k: ComposerZoomKey) -> Value {
    Value(scale: min(max(k.scale, 1), maxScale), cx: min(max(k.cx, 0), 1), cy: min(max(k.cy, 0), 1))
  }

  /// Share of the picture's width and height a window shows. At scale 1 a filled window shows
  /// the part of the picture of its own shape, and a fitted one the whole picture plus the bands
  /// beside it (more than 1 on one side). Zooming divides both by the scale.
  static func visible(scale: Double, pictureAspect: Double, windowAspect: Double, fill: Bool) -> (Double, Double) {
    let s = max(1, scale)
    guard pictureAspect > 0, windowAspect > 0 else { return (1 / s, 1 / s) }
    let w = windowAspect / pictureAspect
    let h = pictureAspect / windowAspect
    return fill ? (min(1, w) / s, min(1, h) / s) : (max(1, w) / s, max(1, h) / s)
  }

  /// The zoom with its centre moved where the window stays sensible: when the picture overflows
  /// the window on a side, no gap opens on that side; when it is smaller, it stays wholly inside.
  static func inWindow(_ v: Value, pictureAspect: Double, windowAspect: Double, fill: Bool) -> Value {
    let (vw, vh) = visible(scale: v.scale, pictureAspect: pictureAspect, windowAspect: windowAspect, fill: fill)
    func keep(_ c: Double, _ span: Double) -> Double {
      let half = span / 2
      return min(max(c, min(half, 1 - half)), max(half, 1 - half))
    }
    return Value(scale: v.scale, cx: keep(v.cx, vw), cy: keep(v.cy, vh))
  }

  /// The same zoom on a picture flipped left to right.
  static func mirrored(_ v: Value) -> Value { Value(scale: v.scale, cx: 1 - v.cx, cy: v.cy) }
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
  let overlayTracks: [String: ReactionComposer.OverlayTrack]
  /// A still image used as the source instead of a source track.
  let sourceStill: CIImage?

  init(
    timeRange: CMTimeRange, cameraTrackID: CMPersistentTrackID, sourceTrackID: CMPersistentTrackID,
    cameraOrientation: CGImagePropertyOrientation, sourceOrientation: CGImagePropertyOrientation,
    renderSize: CGSize, live: ComposerLiveLook, clipMap: [ClipPlacement],
    overlayTracks: [String: ReactionComposer.OverlayTrack] = [:], sourceStill: CIImage? = nil
  ) {
    self.timeRange = timeRange
    self.cameraTrackID = cameraTrackID
    self.sourceTrackID = sourceTrackID
    self.cameraOrientation = cameraOrientation
    self.sourceOrientation = sourceOrientation
    self.renderSize = renderSize
    self.live = live
    self.clipMap = clipMap
    self.overlayTracks = overlayTracks
    self.sourceStill = sourceStill
    var ids = [NSNumber(value: cameraTrackID)]
    if sourceTrackID != kCMPersistentTrackID_Invalid { ids.append(NSNumber(value: sourceTrackID)) }
    ids += overlayTracks.values.map { NSNumber(value: $0.trackID) }
    self.requiredSourceTrackIDs = ids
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
  /// Cuts the person out of camera frames, following them from frame to frame (renderQueue).
  private lazy var segmenter = PersonSegmenter()
  /// For redrawing a paused preview (one redraw at a time).
  static let redrawSegmenter = PersonSegmenter()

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
    var overlayFrames: [String: CIImage] = [:]
    for (id, track) in instruction.overlayTracks {
      if let pb = request.sourceFrame(byTrackID: track.trackID) {
        overlayFrames[id] = Self.upright(CIImage(cvPixelBuffer: pb), track.orientation)
      }
    }
    let outputTime = request.compositionTime.seconds
    let takeTime = instruction.takeTime(at: outputTime)
    instruction.live.remember(
      source: sourceImage, camera: cameraImage, overlays: overlayFrames, takeTime: takeTime, outputTime: outputTime)

    let size = instruction.renderSize
    let segmenter = self.segmenter
    let frame = Self.compose(
      source: sourceImage, camera: cameraImage, overlayFrames: overlayFrames, look: instruction.live.look,
      takeTime: takeTime, outputTime: outputTime, cuts: instruction.live.cuts, size: size,
      cutout: { segmenter.cutout($0) })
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
      source: inputs.source, camera: inputs.camera, overlayFrames: inputs.overlays, look: live.look,
      takeTime: inputs.takeTime, outputTime: inputs.outputTime, cuts: live.cuts, size: size,
      cutout: { redrawSegmenter.cutout($0) })
    tagRec709(output)
    ciContext.render(frame, to: output, bounds: CGRect(origin: .zero, size: size), colorSpace: outputColorSpace)
    return true
  }

  /// One output frame: the background, then every window in order.
  static func compose(
    source: CIImage?, camera: CIImage?, overlayFrames: [String: CIImage] = [:], look: ComposerLook,
    takeTime: Double, outputTime: Double? = nil, cuts: [Double] = [], size: CGSize,
    cutout: ((CIImage) -> CIImage?)? = nil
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
    // A cut-out camera window lets the background through.
    let opaque = placed.filter { !(look.cameraCutout && $0.pane.content == .camera) }
    if bg.blur && !covers(opaque, canvasRect) {
      // The first window's picture, blurred across the whole frame.
      let first = placed.first.flatMap { $0.pane.content == .source ? source : camera } ?? source ?? camera
      if let first { canvas = blurredFill(first, in: canvasRect) }
    }

    for (pane, rect) in placed {
      let isSource = pane.content == .source
      guard var image = isSource ? source : camera else { continue }
      let zoom = ZoomMath.value(isSource ? look.sourceZoom : look.cameraZoom, at: takeTime)
      image = adjusted(image, isSource ? look.sourceAdjust : look.cameraAdjust)
      var cut = false
      if !isSource && look.cameraCutout, let person = cutout?(image) {
        image = person
        cut = true
      }
      if pane.mirror { image = upright(image, .upMirrored) }
      let drawn = place(
        image, in: rect, fill: pane.fill, cornerRadius: CGFloat(pane.cornerRadius) * minSide,
        blurBackdrop: bg.blur && !cut, zoom: pane.mirror ? zoom.map { ZoomMath.mirrored($0) } : zoom)
      canvas = drawn.composited(over: canvas)
    }

    // Effects and the move across cuts change the picture; text on top stays readable.
    canvas = FrameEffects.apply(
      canvas.cropped(to: canvasRect), look: look, takeTime: takeTime, outputTime: outputTime ?? takeTime,
      cuts: cuts, size: size)

    for overlay in look.overlays where takeTime >= overlay.start && takeTime < overlay.end {
      guard var image = overlayImage(overlay, frames: overlayFrames, size: size) else { continue }
      let e = image.extent
      image = image.transformed(
        by: CGAffineTransform(
          translationX: overlay.cx * size.width - e.width / 2 - e.minX,
          y: (1 - overlay.cy) * size.height - e.height / 2 - e.minY))
      if overlay.opacity < 0.999 {
        image = image.applyingFilter(
          "CIColorMatrix", parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: CGFloat(max(0, overlay.opacity)))])
      }
      canvas = image.composited(over: canvas)
    }

    if let captions = look.captions,
      let cue = captions.cues.first(where: { takeTime >= $0.start && takeTime < $0.end }),
      !cue.text.isEmpty
    {
      var spec = TextRenderer.Spec(
        text: cue.text, fontSize: Int((captions.size * minSide).rounded()),
        maxWidth: Int(size.width * 0.86), kind: .outline, color: 0xFFFFFFFF, boxColor: 0x000000BF,
        highlight: nil, highlightColor: (captions.highlightColor << 8) | 0xFF)
      switch captions.style {
      case .classic: spec.kind = .box
      case .bold: break
      case .highlight: spec.highlight = spokenWord(in: cue, at: takeTime)
      }
      var image = TextRenderer.image(spec)
      let e = image.extent
      image = image.transformed(
        by: CGAffineTransform(
          translationX: size.width / 2 - e.width / 2 - e.minX,
          y: (1 - captions.cy) * size.height - e.height / 2 - e.minY))
      canvas = image.composited(over: canvas)
    }
    return canvas.cropped(to: canvasRect)
  }

  /// Character range (UTF-16) of the word being spoken, when the cue's text is its words.
  static func spokenWord(in cue: ComposerCaptionCue, at t: Double) -> Range<Int>? {
    guard !cue.words.isEmpty, cue.words.map(\.text).joined(separator: " ") == cue.text else { return nil }
    var location = 0
    var found: Range<Int>?
    for word in cue.words {
      let length = (word.text as NSString).length
      if word.start <= t { found = location..<(location + length) }
      location += length + 1
    }
    return found
  }

  private static let imageLock = NSLock()
  private static var images: [String: CIImage] = [:]

  /// An overlay picture, loaded once.
  static func overlayPicture(_ path: String) -> CIImage? {
    imageLock.lock()
    defer { imageLock.unlock() }
    if let hit = images[path] { return hit }
    guard let image = CIImage(contentsOf: URL(fileURLWithPath: path), options: [.applyOrientationProperty: true])
    else { return nil }
    let upright = upright(image, .up)
    if images.count > 40 { images.removeAll() }
    images[path] = upright
    return upright
  }

  /// The overlay drawn at its size, origin at zero.
  static func overlayImage(_ overlay: ComposerOverlay, frames: [String: CIImage], size: CGSize) -> CIImage? {
    let minSide = min(size.width, size.height)
    switch overlay.kind {
    case .text:
      guard !overlay.text.isEmpty else { return nil }
      let rgba = (overlay.color << 8) | 0xFF
      let r = Double((overlay.color >> 16) & 0xFF)
      let g = Double((overlay.color >> 8) & 0xFF)
      let b = Double(overlay.color & 0xFF)
      // Dark text on light boxes.
      let onBox: UInt32 = (0.299 * r + 0.587 * g + 0.114 * b) > 160 ? 0x000000FF : 0xFFFFFFFF
      let kind: TextRenderer.Kind
      switch overlay.textStyle {
      case .plain: kind = .plain
      case .box: kind = .box
      case .outline: kind = .outline
      }
      return TextRenderer.image(
        TextRenderer.Spec(
          text: overlay.text, fontSize: Int((overlay.size * minSide).rounded()), maxWidth: Int(size.width * 0.9),
          kind: kind, color: overlay.textStyle == .box ? onBox : rgba, boxColor: rgba, highlight: nil,
          highlightColor: 0))
    case .image, .video:
      guard let picture = overlay.kind == .image ? overlayPicture(overlay.path) : frames[overlay.id] else { return nil }
      let e = picture.extent
      guard e.width > 0 else { return nil }
      let s = overlay.size * size.width / e.width
      return picture
        .transformed(by: CGAffineTransform(translationX: -e.minX, y: -e.minY))
        .transformed(by: CGAffineTransform(scaleX: s, y: s))
    }
  }

  /// Brightness, contrast, saturation and warmth.
  static func adjusted(_ image: CIImage, _ a: ComposerAdjust) -> CIImage {
    guard !a.isNone else { return image }
    let e = image.extent
    var out = image.applyingFilter(
      "CIColorControls",
      parameters: [
        kCIInputBrightnessKey: a.brightness * 0.3,
        kCIInputContrastKey: max(0, a.contrast),
        kCIInputSaturationKey: max(0, a.saturation),
      ])
    if abs(a.warmth) > 0.001 {
      // A lower target temperature warms the picture, a higher one cools it.
      out = out.applyingFilter(
        "CITemperatureAndTint",
        parameters: [
          "inputNeutral": CIVector(x: 6500, y: 0),
          "inputTargetNeutral": CIVector(x: 6500 - a.warmth * 3000, y: 0),
        ])
    }
    if a.vibrance > 0.001 {
      out = out.applyingFilter("CIVibrance", parameters: ["inputAmount": a.vibrance])
    }
    if a.shadows > 0.001 || a.highlights > 0.001 {
      out = out.applyingFilter(
        "CIHighlightShadowAdjust",
        parameters: ["inputShadowAmount": a.shadows, "inputHighlightAmount": 1 - 0.8 * a.highlights])
    }
    if a.smooth > 0.001 { out = Retouch.smoothSkin(out.cropped(to: e), amount: a.smooth) }
    if a.sharpen > 0.001 {
      out = out.applyingFilter("CISharpenLuminance", parameters: [kCIInputSharpnessKey: 0.8 * a.sharpen])
    }
    return out.cropped(to: e)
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

  /// Draws `image` in `rect`: filling it (cropped to its shape) or fitted inside it, then zoomed
  /// by `zoom` (picture point cx, cy at the window's centre, magnified by its scale). Where a
  /// fitted picture doesn't reach, a blurred copy of it shows, or nothing so the background does.
  static func place(
    _ image: CIImage, in rect: CGRect, fill: Bool, cornerRadius: CGFloat, blurBackdrop: Bool = true,
    zoom: ZoomMath.Value? = nil
  ) -> CIImage {
    let e = image.extent
    guard e.width > 0, e.height > 0, rect.width > 0, rect.height > 0 else { return CIImage.empty() }
    let base = fill
      ? max(rect.width / e.width, rect.height / e.height)
      : min(rect.width / e.width, rect.height / e.height)
    let z = ZoomMath.inWindow(
      zoom ?? ZoomMath.Value(scale: 1, cx: 0.5, cy: 0.5), pictureAspect: Double(e.width / e.height),
      windowAspect: Double(rect.width / rect.height), fill: fill)
    let s = base * CGFloat(z.scale)
    // The picture point (cx, cy), measured from the top left, lands on the window's centre.
    let placed = image
      .transformed(by: CGAffineTransform(translationX: -e.minX, y: -e.minY))
      .transformed(by: CGAffineTransform(scaleX: s, y: s))
      .transformed(
        by: CGAffineTransform(
          translationX: rect.midX - CGFloat(z.cx) * e.width * s,
          y: rect.midY - CGFloat(1 - z.cy) * e.height * s))
      .cropped(to: rect)
    let covers = placed.extent.insetBy(dx: 0.5, dy: 0.5).contains(rect.insetBy(dx: 1, dy: 1))
    var result: CIImage
    if covers || !blurBackdrop {
      result = placed
    } else {
      // Over a blurred copy of itself where it doesn't reach.
      result = placed.composited(over: blurredFill(image, in: rect)).cropped(to: rect)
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

/// Cuts the person out of camera frames with Vision, leaving the rest transparent.
final class PersonSegmenter: @unchecked Sendable {
  private let lock = NSLock()
  private let request: VNGeneratePersonSegmentationRequest = {
    let r = VNGeneratePersonSegmentationRequest()
    r.qualityLevel = .balanced
    r.outputPixelFormat = kCVPixelFormatType_OneComponent8
    return r
  }()
  private let sequence = VNSequenceRequestHandler()

  /// The person in `image` (origin at zero) over transparency; nil if Vision fails.
  func cutout(_ image: CIImage) -> CIImage? {
    lock.lock()
    defer { lock.unlock() }
    let e = image.extent
    guard e.width >= 2, e.height >= 2 else { return nil }
    do {
      try sequence.perform([request], on: image)
    } catch {
      return nil
    }
    guard let buffer = request.results?.first?.pixelBuffer else { return nil }
    let mask = CIImage(cvPixelBuffer: buffer)
    let m = mask.extent
    let scaled = mask
      .transformed(by: CGAffineTransform(scaleX: e.width / m.width, y: e.height / m.height))
      .transformed(by: CGAffineTransform(translationX: e.minX, y: e.minY))
    return image.applyingFilter(
      "CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: CIImage.empty(), kCIInputMaskImageKey: scaled]
    ).cropped(to: e)
  }
}
