// The editor's live preview: the export's own composition and compositor, played by AVPlayer
// and drawn into a Flutter texture, so what you see is what the export makes.
// Used on the main thread only, except copyPixelBuffer (Flutter's raster thread).

import AVFoundation
import CoreVideo
#if os(macOS)
import FlutterMacOS
#else
import Flutter
#endif
import QuartzCore

final class PreviewPlayer: NSObject, FlutterTexture {
  private let registry: FlutterTextureRegistry
  private(set) var textureId: Int64 = 0
  private let player = AVPlayer()
  private let onState: (_ textureId: Int64, _ position: Double, _ duration: Double, _ playing: Bool) -> Void

  private var built: ReactionComposer.Built?
  private var output: AVPlayerItemVideoOutput?
  private var renderSize = CGSize.zero
  #if os(macOS)
  private var displayLink: Timer?
  #else
  private var displayLink: CADisplayLink?
  #endif
  private var timeObserver: Any?
  private var endObserver: NSObjectProtocol?
  private var loadGeneration = 0

  private let frameLock = NSLock()
  private var latestFrame: CVPixelBuffer?

  // Redrawing a paused frame after a look change, merged so gestures never queue up.
  private let redrawQueue = DispatchQueue(label: "reaction.preview.redraw")
  private var redrawPool: CVPixelBufferPool?
  private var redrawing = false
  private var redrawAgain = false

  // Scrubbing: one seek at a time, the latest target wins.
  private var seeking = false
  private var pendingSeek: Double?

  init(registry: FlutterTextureRegistry, onState: @escaping (Int64, Double, Double, Bool) -> Void) {
    self.registry = registry
    self.onState = onState
    super.init()
    player.actionAtItemEnd = .pause
    textureId = registry.register(self)
    #if os(macOS)
    let link = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in self?.tick() }
    RunLoop.main.add(link, forMode: .common)
    displayLink = link
    #else
    let link = CADisplayLink(target: DisplayLinkProxy(self), selector: #selector(DisplayLinkProxy.tick))
    link.add(to: .main, forMode: .common)
    displayLink = link
    #endif
    timeObserver = player.addPeriodicTimeObserver(
      forInterval: CMTime(value: 1, timescale: 30), queue: .main
    ) { [weak self] _ in self?.report() }
  }

  // MARK: FlutterTexture

  func copyPixelBuffer() -> Unmanaged<CVPixelBuffer>? {
    frameLock.lock()
    defer { frameLock.unlock() }
    guard let frame = latestFrame else { return nil }
    return Unmanaged.passRetained(frame)
  }

  // MARK: Loading

  /// Builds the composition for `request` and shows it at `position` (output seconds).
  func load(_ request: ComposerExportRequest, at position: Double) async throws {
    loadGeneration += 1
    let generation = loadGeneration
    let built = try await ReactionComposer.build(request, live: ComposerLiveLook(request.look))
    // A newer load started while this one was building.
    guard generation == loadGeneration else { return }

    let wasPlaying = player.rate != 0
    let item = AVPlayerItem(asset: built.composition)
    item.videoComposition = built.videoComposition
    item.audioMix = built.audioMix
    item.audioTimePitchAlgorithm = .spectral
    let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
      kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA),
      kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
    ])
    item.add(output)

    if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
    endObserver = NotificationCenter.default.addObserver(
      forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main
    ) { [weak self] _ in self?.report() }

    self.built = built
    self.output = output
    let size = CGSize(width: request.width, height: request.height)
    if size != renderSize || redrawPool == nil {
      renderSize = size
      redrawPool = Self.makePool(size)
    }
    player.replaceCurrentItem(with: item)
    seeking = false
    pendingSeek = nil
    seek(to: position)
    if wasPlaying { player.play() }
  }

  /// Applies a new look and mix without reloading. False when the preview isn't loaded yet.
  @discardableResult
  func apply(_ request: ComposerExportRequest) -> Bool {
    guard let built else { return false }
    built.live.look = request.look
    // The sounds stay where they were placed; their volume, fades and ducking come from the
    // new request.
    let lanes = built.audioLanes.map { lane in
      ReactionComposer.AudioLane(
        track: lane.track,
        clips: lane.clips.map { placed in
          guard
            let wanted = request.audioClips.first(where: {
              $0.path == placed.path && abs($0.at - placed.at) < 0.02
            })
          else { return placed }
          var clip = placed
          clip.volume = wanted.volume
          clip.fadeIn = wanted.fadeIn
          clip.fadeOut = wanted.fadeOut
          clip.duck = wanted.duck
          return clip
        })
    }
    player.currentItem?.audioMix = ReactionComposer.audioMix(
      source: built.sourceAudio, camera: built.cameraAudio, sourceVolume: request.sourceVolume,
      micVolume: request.micVolume, sourceGains: request.sourceAudioGains, duck: request.duck, clips: built.clipMap,
      lanes: lanes, musicDuck: request.musicDuck, whistleDuck: request.whistleDuck)
    if player.rate == 0 { redrawPaused() }
    return true
  }

  // MARK: Transport

  func play() {
    Self.allowPlayback()
    if let item = player.currentItem, let built,
      item.currentTime().seconds >= built.timeRange.duration.seconds - 0.05
    {
      seek(to: 0)
    }
    player.play()
    report()
  }

  /// Silences the preview, for recording a voice-over over it.
  func setMuted(_ muted: Bool) {
    player.isMuted = muted
  }

  func pause() {
    player.pause()
    // Draw the exact paused frame again: playback renders a little ahead, and a later redraw
    // (after a layout change) reuses the last frame drawn.
    seek(to: player.currentTime().seconds)
  }

  func seek(to seconds: Double) {
    let duration = built?.timeRange.duration.seconds ?? 0
    let target = max(0, min(seconds, max(0, duration - 0.001)))
    if seeking {
      pendingSeek = target
      return
    }
    seeking = true
    player.seek(
      to: CMTime(seconds: target, preferredTimescale: ReactionComposer.timescale),
      toleranceBefore: .zero, toleranceAfter: .zero
    ) { [weak self] _ in
      DispatchQueue.main.async {
        guard let self else { return }
        self.seeking = false
        if let next = self.pendingSeek {
          self.pendingSeek = nil
          self.seek(to: next)
        } else {
          self.report()
        }
      }
    }
  }

  func dispose() {
    displayLink?.invalidate()
    displayLink = nil
    if let timeObserver { player.removeTimeObserver(timeObserver) }
    timeObserver = nil
    if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
    endObserver = nil
    player.pause()
    player.replaceCurrentItem(with: nil)
    built?.live.forget()
    built = nil
    registry.unregisterTexture(textureId)
  }

  // MARK: Frames

  fileprivate func tick() {
    guard let output else { return }
    let time = output.itemTime(forHostTime: CACurrentMediaTime())
    guard output.hasNewPixelBuffer(forItemTime: time),
      let frame = output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil)
    else { return }
    publish(frame)
  }

  private func publish(_ frame: CVPixelBuffer) {
    frameLock.lock()
    latestFrame = frame
    frameLock.unlock()
    registry.textureFrameAvailable(textureId)
  }

  private func redrawPaused() {
    guard !redrawing else {
      redrawAgain = true
      return
    }
    guard let built, let pool = redrawPool else { return }
    redrawing = true
    let live = built.live
    let size = renderSize
    redrawQueue.async { [weak self] in
      var buffer: CVPixelBuffer?
      CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
      let drawn = buffer.map { ReactionCompositor.redraw(live, size: size, into: $0) } ?? false
      DispatchQueue.main.async {
        guard let self else { return }
        if drawn, let buffer, self.built?.live === live { self.publish(buffer) }
        self.redrawing = false
        if self.redrawAgain {
          self.redrawAgain = false
          self.redrawPaused()
        }
      }
    }
  }

  private func report() {
    let duration = built?.timeRange.duration.seconds ?? 0
    let position = player.currentTime().seconds
    onState(textureId, position.isFinite ? position : 0, duration, player.rate != 0)
  }

  private static func makePool(_ size: CGSize) -> CVPixelBufferPool? {
    var pool: CVPixelBufferPool?
    let attributes: [String: Any] = [
      kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA),
      kCVPixelBufferWidthKey as String: Int(size.width),
      kCVPixelBufferHeightKey as String: Int(size.height),
      kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
    ]
    CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &pool)
    return pool
  }

  /// Makes sure the preview is heard: keeps a recording session as it is, otherwise plays
  /// alongside other apps.
  private static func allowPlayback() {
    #if os(iOS)
    let session = AVAudioSession.sharedInstance()
    if session.category != .playback && session.category != .playAndRecord {
      try? session.setCategory(.playback, mode: .moviePlayback, options: [.mixWithOthers])
    }
    try? session.setActive(true)
    #endif
  }
}

/// CADisplayLink retains its target; this keeps the player free to go away.
private final class DisplayLinkProxy: NSObject {
  weak var player: PreviewPlayer?

  init(_ player: PreviewPlayer) {
    self.player = player
  }

  @objc func tick() {
    player?.tick()
  }
}
