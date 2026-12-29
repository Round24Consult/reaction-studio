import AVFoundation
#if os(macOS)
import FlutterMacOS
import AppKit
#else
import Flutter
import UIKit
#endif

public class ReactionComposerPlugin: NSObject, FlutterPlugin, ComposerHostApi {
  private let composer = ReactionComposer()
  private let flutterApi: ComposerFlutterApi
  private let textures: FlutterTextureRegistry
  private var previews: [Int64: PreviewPlayer] = [:]
  private let voiceRecorder = VoiceRecorder()

  init(messenger: FlutterBinaryMessenger, textures: FlutterTextureRegistry) {
    flutterApi = ComposerFlutterApi(binaryMessenger: messenger)
    self.textures = textures
  }

  public static func register(with registrar: FlutterPluginRegistrar) {
    #if os(macOS)
    DesktopCapture.register(registrar)
    let instance = ReactionComposerPlugin(messenger: registrar.messenger, textures: registrar.textures)
    ComposerHostApiSetup.setUp(binaryMessenger: registrar.messenger, api: instance)
    #else
    let instance = ReactionComposerPlugin(messenger: registrar.messenger(), textures: registrar.textures())
    ComposerHostApiSetup.setUp(binaryMessenger: registrar.messenger(), api: instance)
    #endif
  }

  /// The engine's request for a request from Dart.
  private static func core(_ request: ExportRequest) -> ComposerExportRequest {
    ComposerExportRequest(
      sourceURL: URL(fileURLWithPath: request.sourcePath),
      cameraURL: URL(fileURLWithPath: request.cameraPath),
      outputURL: URL(fileURLWithPath: request.outputPath),
      width: Int(request.width),
      height: Int(request.height),
      fps: Int(request.fps),
      panes: request.panes.map {
        ComposerPane(
          content: $0.content == .camera ? .camera : .source,
          rect: CGRect(x: $0.x, y: $0.y, width: $0.width, height: $0.height),
          fill: $0.fill,
          cornerRadius: $0.cornerRadius,
          mirror: $0.mirror)
      },
      segments: request.segments.map {
        ComposerSegment(
          camStart: $0.camStart, camEnd: $0.camEnd, sourceStart: $0.sourceStart, freeze: $0.freeze,
          speed: $0.speed ?? 1)
      },
      sourceVolume: Float(request.sourceVolume),
      micVolume: Float(request.micVolume),
      sourceIsImage: request.sourceIsImage ?? false,
      clips: (request.clips ?? []).map { ComposerClip(camStart: $0.camStart, camEnd: $0.camEnd) },
      background: request.background.map {
        ComposerBackground(red: $0.red, green: $0.green, blue: $0.blue, blur: $0.blur)
      } ?? .blurred,
      sourceZoom: (request.sourceZoom ?? []).map {
        ComposerZoomKey(t: $0.t, scale: $0.scale, cx: $0.cx, cy: $0.cy)
      },
      cameraZoom: (request.cameraZoom ?? []).map {
        ComposerZoomKey(t: $0.t, scale: $0.scale, cx: $0.cx, cy: $0.cy)
      },
      overlays: (request.overlays ?? []).map(overlay),
      captions: request.captions.map(captions),
      sourceAdjust: adjust(request.sourceAdjust),
      cameraAdjust: adjust(request.cameraAdjust),
      cameraCutout: request.cameraCutout ?? false,
      duck: request.duck.map(duck),
      audioClips: (request.audioClips ?? []).map {
        ComposerAudioClip(
          path: $0.path, at: $0.at, from: $0.from, duration: $0.duration, volume: Float($0.volume),
          fadeIn: $0.fadeIn, fadeOut: $0.fadeOut, duck: $0.duck)
      },
      musicDuck: request.musicDuck.map(duck), whistleDuck: request.whistleDuck.map(duck),
      micAudioURL: request.micAudioPath.map { URL(fileURLWithPath: $0) },
      sourceAudioURLs: (request.sourceAudioPaths ?? []).map { URL(fileURLWithPath: $0) },
      sourceAudioGains: request.sourceAudioGains ?? [],
      effects: (request.effects ?? []).map {
        ComposerEffect(
          kind: ComposerEffect.Kind(rawValue: "\($0.kind)") ?? .flash, start: $0.start, end: $0.end,
          intensity: $0.intensity)
      },
      transition: request.transition.flatMap { ComposerTransition(rawValue: "\($0)") } ?? .none,
      transitionDuration: request.transitionDuration ?? 0.3)
  }

  private static func duck(_ d: DuckSpec) -> ComposerDuck {
    ComposerDuck(intervals: zip(d.starts, d.ends).map { (start: $0, end: $1) }, level: Float(d.level))
  }

  private static func overlay(_ o: OverlaySpec) -> ComposerOverlay {
    let kind: ComposerOverlay.Kind
    switch o.kind {
    case .text: kind = .text
    case .image: kind = .image
    case .video: kind = .video
    }
    let style: ComposerOverlay.TextStyle
    switch o.textStyle {
    case .plain: style = .plain
    case .box: style = .box
    case .outline: style = .outline
    }
    return ComposerOverlay(
      id: o.id, kind: kind, start: o.start, end: o.end, cx: o.cx, cy: o.cy, size: o.size,
      opacity: o.opacity, text: o.text, textStyle: style, color: UInt32(truncatingIfNeeded: o.color),
      path: o.path)
  }

  private static func captions(_ c: CaptionsSpec) -> ComposerCaptions {
    let style: ComposerCaptions.Style
    switch c.style {
    case .classic: style = .classic
    case .bold: style = .bold
    case .highlight: style = .highlight
    }
    return ComposerCaptions(
      cues: c.cues.map { cue in
        ComposerCaptionCue(
          start: cue.start, end: cue.end, text: cue.text,
          words: cue.words.map { ComposerCaptionWord(text: $0.text, start: $0.start, end: $0.end) })
      },
      style: style, cy: c.cy, size: c.size, highlightColor: UInt32(truncatingIfNeeded: c.highlightColor))
  }

  private static func adjust(_ a: AdjustSpec?) -> ComposerAdjust {
    guard let a else { return .none }
    return ComposerAdjust(
      brightness: a.brightness, contrast: a.contrast, saturation: a.saturation, warmth: a.warmth,
      vibrance: a.vibrance ?? 0, shadows: a.shadows ?? 0, highlights: a.highlights ?? 0,
      sharpen: a.sharpen ?? 0, smooth: a.smooth ?? 0)
  }

  // MARK: Export

  func exportVideo(jobId: String, request: ExportRequest) async throws -> String {
    let core = Self.core(request)
    let api = flutterApi
    var lastSent = -1.0
    return try await withCheckedThrowingContinuation { continuation in
      composer.export(
        jobId: jobId, request: core,
        progress: { value in
          DispatchQueue.main.async {
            // Throttle to whole percents so the channel isn't flooded.
            let rounded = (value * 100).rounded() / 100
            guard rounded != lastSent else { return }
            lastSent = rounded
            Task { @MainActor in try? await api.onExportProgress(jobId: jobId, progress: rounded) }
          }
        },
        completion: { result in
          switch result {
          case .success(let url):
            continuation.resume(returning: url.path)
          case .failure(let error):
            let code = (error as? ComposerError).map { if case .cancelled = $0 { return "cancelled" }; return "export_failed" } ?? "export_failed"
            continuation.resume(
              throwing: PigeonError(code: code, message: error.localizedDescription, details: nil))
          }
        })
    }
  }

  func cancelExport(jobId: String) throws {
    composer.cancel(jobId: jobId)
  }

  // MARK: Media info

  func probe(path: String) async throws -> MediaInfo {
    do {
      let info = try await ReactionComposer.probe(url: URL(fileURLWithPath: path))
      return MediaInfo(
        durationSec: info.durationSec, width: Int64(info.width), height: Int64(info.height),
        fps: info.fps, hasAudio: info.hasAudio)
    } catch {
      throw PigeonError(code: "probe_failed", message: error.localizedDescription, details: nil)
    }
  }

  func thumbnail(path: String, atSec: Double, outputPath: String) async throws -> String {
    do {
      let url = try await ReactionComposer.thumbnail(
        url: URL(fileURLWithPath: path), atSec: atSec, outputURL: URL(fileURLWithPath: outputPath))
      return url.path
    } catch {
      throw PigeonError(code: "thumbnail_failed", message: error.localizedDescription, details: nil)
    }
  }

  func thumbnails(path: String, times: [Double], outputDir: String, maxSide: Int64) async throws -> [String] {
    do {
      return try await ReactionComposer.thumbnails(
        url: URL(fileURLWithPath: path), times: times, outputDir: URL(fileURLWithPath: outputDir),
        maxSide: Int(maxSide))
    } catch {
      throw PigeonError(code: "thumbnail_failed", message: error.localizedDescription, details: nil)
    }
  }

  // MARK: Preview

  func createPreview(request: ExportRequest) async throws -> Int64 {
    let api = flutterApi
    let preview = PreviewPlayer(registry: textures) { id, position, duration, playing in
      Task { @MainActor in
        try? await api.onPreviewState(
          previewId: id, positionSec: position, durationSec: duration, playing: playing)
      }
    }
    let id = preview.textureId
    previews[id] = preview
    do {
      try await preview.load(Self.core(request), at: 0)
    } catch {
      preview.dispose()
      previews.removeValue(forKey: id)
      throw PigeonError(code: "preview_failed", message: error.localizedDescription, details: nil)
    }
    return id
  }

  func updatePreview(previewId: Int64, request: ExportRequest, rebuild: Bool, positionSec: Double) async throws {
    guard let preview = previews[previewId] else { return }
    let core = Self.core(request)
    if !rebuild && preview.apply(core) { return }
    do {
      try await preview.load(core, at: positionSec)
    } catch {
      throw PigeonError(code: "preview_failed", message: error.localizedDescription, details: nil)
    }
  }

  func previewPlay(previewId: Int64) throws {
    previews[previewId]?.play()
  }

  func previewPause(previewId: Int64) throws {
    previews[previewId]?.pause()
  }

  func previewSeek(previewId: Int64, positionSec: Double) throws {
    previews[previewId]?.seek(to: positionSec)
  }

  func disposePreview(previewId: Int64) throws {
    previews.removeValue(forKey: previewId)?.dispose()
  }

  func previewSetMuted(previewId: Int64, muted: Bool) throws {
    previews[previewId]?.setMuted(muted)
  }

  // MARK: Transcription

  func transcribe(path: String, localeId: String?) async throws -> [CaptionWordSpec] {
    do {
      let words = try await Transcriber.transcribe(url: URL(fileURLWithPath: path), localeIdentifier: localeId)
      return words.map { CaptionWordSpec(text: $0.text, start: $0.start, end: $0.end) }
    } catch let error as TranscriberError {
      let code: String
      switch error {
      case .noSound: code = "no_sound"
      case .notAllowed: code = "not_allowed"
      case .unsupportedLanguage, .notOnDevice: code = "unsupported_language"
      case .failed: code = "failed"
      }
      throw PigeonError(code: code, message: error.localizedDescription, details: nil)
    } catch {
      throw PigeonError(code: "failed", message: error.localizedDescription, details: nil)
    }
  }

  func importImage(path: String, outputPath: String, maxSide: Int64) async throws -> MediaInfo {
    do {
      let info = try ReactionComposer.importImage(
        url: URL(fileURLWithPath: path), outputURL: URL(fileURLWithPath: outputPath),
        maxSide: Int(maxSide))
      return MediaInfo(
        durationSec: 0, width: Int64(info.width), height: Int64(info.height), fps: 0,
        hasAudio: false)
    } catch {
      throw PigeonError(code: "import_image_failed", message: error.localizedDescription, details: nil)
    }
  }

  // MARK: Sound for the audio lane

  func extractAudio(path: String, outputPath: String) async throws -> Double {
    do {
      return try await AudioTools.extractAudio(
        from: URL(fileURLWithPath: path), to: URL(fileURLWithPath: outputPath))
    } catch AudioToolError.noSound {
      throw PigeonError(code: "no_sound", message: AudioToolError.noSound.localizedDescription, details: nil)
    } catch {
      throw PigeonError(code: "failed", message: error.localizedDescription, details: nil)
    }
  }

  func extractAudioRange(path: String, outputPath: String, start: Double, duration: Double) async throws -> Double {
    do {
      return try await AudioTools.extractAudio(
        from: URL(fileURLWithPath: path), to: URL(fileURLWithPath: outputPath), start: start, duration: duration)
    } catch AudioToolError.noSound {
      throw PigeonError(code: "no_sound", message: AudioToolError.noSound.localizedDescription, details: nil)
    } catch {
      throw PigeonError(code: "failed", message: error.localizedDescription, details: nil)
    }
  }

  func audioDuration(path: String) async throws -> Double {
    do {
      return try await AudioTools.duration(of: URL(fileURLWithPath: path))
    } catch {
      throw PigeonError(code: "no_sound", message: error.localizedDescription, details: nil)
    }
  }

  func speechVoices() throws -> [VoiceSpec] {
    AudioTools.voices().map {
      VoiceSpec(id: $0.id, name: $0.name, language: $0.language, quality: Int64($0.quality))
    }
  }

  func speak(text: String, voiceId: String?, rate: Double, outputPath: String) async throws -> Double {
    do {
      return try await AudioTools.speak(text, voiceId: voiceId, rate: rate, to: URL(fileURLWithPath: outputPath))
    } catch {
      throw PigeonError(code: "failed", message: error.localizedDescription, details: nil)
    }
  }

  func startVoiceRecording(outputPath: String) async throws {
    let allowed: Bool
    #if os(macOS)
    allowed = await AVCaptureDevice.requestAccess(for: .audio)
    #else
    if #available(iOS 17.0, *) {
      allowed = await AVAudioApplication.requestRecordPermission()
    } else {
      allowed = await withCheckedContinuation { cont in
        AVAudioSession.sharedInstance().requestRecordPermission { cont.resume(returning: $0) }
      }
    }
    #endif
    guard allowed else {
      throw PigeonError(code: "not_allowed", message: "Reaction Studio can't use the microphone.", details: nil)
    }
    do {
      try configureRecordingAudioSession()
      try voiceRecorder.start(to: URL(fileURLWithPath: outputPath))
    } catch let error as PigeonError {
      throw error
    } catch {
      throw PigeonError(code: "failed", message: error.localizedDescription, details: nil)
    }
  }

  func stopVoiceRecording() throws -> Double {
    voiceRecorder.stop()
  }

  // MARK: Writing posts

  func postWriterStatus() throws -> String {
    PostWriter.status()
  }

  func writePost(transcript: String, videoTitle: String) async throws -> PostDraftSpec {
    do {
      let draft = try await PostWriter.write(transcript: transcript, videoTitle: videoTitle)
      return PostDraftSpec(title: draft.title, caption: draft.caption, hashtags: draft.hashtags)
    } catch let error as PostWriterError {
      if case .unavailable = error {
        throw PigeonError(code: "unavailable", message: error.localizedDescription, details: nil)
      }
      throw PigeonError(code: "failed", message: error.localizedDescription, details: nil)
    } catch {
      throw PigeonError(code: "failed", message: error.localizedDescription, details: nil)
    }
  }

  // MARK: Listening and translating

  func renderAudio(request: ExportRequest, outputPath: String) async throws -> Double {
    do {
      return try await AudioTools.renderAudio(Self.core(request), to: URL(fileURLWithPath: outputPath))
    } catch AudioToolError.noSound {
      throw PigeonError(code: "no_sound", message: AudioToolError.noSound.localizedDescription, details: nil)
    } catch {
      throw PigeonError(code: "failed", message: error.localizedDescription, details: nil)
    }
  }

  func scrollText(tiles: [String], guide: String, outputPath: String, startY: Double, endY: Double, seconds: Double) async throws {
    do {
      try await LyricMovie.render(tiles: tiles, guide: guide, output: URL(fileURLWithPath: outputPath),
                                  startY: startY, endY: endY, seconds: seconds)
    } catch {
      throw PigeonError(code: "failed", message: error.localizedDescription, details: nil)
    }
  }

  func scanWhistles(path: String) async throws -> [WhistleSpec] {
    do {
      return try await WhistleStudio.scan(URL(fileURLWithPath: path)).map {
        WhistleSpec(start: $0.start, end: $0.end, hz: $0.hz)
      }
    } catch {
      throw PigeonError(code: "failed", message: error.localizedDescription, details: nil)
    }
  }

  func enhanceWhistles(path: String, outputPath: String, phrases: [WhistleSpec], preset: String) async throws {
    do {
      try await WhistleStudio.enhance(URL(fileURLWithPath: path), output: URL(fileURLWithPath: outputPath),
        phrases: phrases.map { WhistlePhrase(start: $0.start, end: $0.end, hz: $0.hz) }, preset: preset)
    } catch {
      throw PigeonError(code: "failed", message: error.localizedDescription, details: nil)
    }
  }

  func inspectAudio(path: String, referencePath: String?) async throws -> TakeAnalysisSpec {
    do {
      let a = try await TakeAnalyzer.inspect(url: URL(fileURLWithPath: path),
                                             reference: referencePath.map { URL(fileURLWithPath: $0) })
      return TakeAnalysisSpec(
        step: a.step, loudness: a.loudness,
        moments: a.moments.map { MomentSpec(start: $0.start, end: $0.end, kind: $0.kind, confidence: $0.confidence) },
        correlation: a.correlation, classified: a.classified)
    } catch {
      throw PigeonError(code: "failed", message: error.localizedDescription, details: nil)
    }
  }

  func analyzeTake(path: String) async throws -> TakeAnalysisSpec {
    do {
      let a = try await TakeAnalyzer.analyze(url: URL(fileURLWithPath: path))
      return TakeAnalysisSpec(
        step: a.step, loudness: a.loudness,
        moments: a.moments.map { MomentSpec(start: $0.start, end: $0.end, kind: $0.kind, confidence: $0.confidence) })
    } catch AudioToolError.noSound {
      throw PigeonError(code: "no_sound", message: AudioToolError.noSound.localizedDescription, details: nil)
    } catch {
      throw PigeonError(code: "failed", message: error.localizedDescription, details: nil)
    }
  }

  func translateTexts(texts: [String], from: String?, to: String) async throws -> [String] {
    do {
      return try await CaptionTranslator.translate(texts, from: from, to: to)
    } catch let error as CaptionTranslatorError {
      let code: String
      switch error {
      case .needsDownload: code = "needs_download"
      case .unsupported: code = "unsupported"
      case .unavailable: code = "unavailable"
      case .failed: code = "failed"
      }
      throw PigeonError(code: code, message: error.localizedDescription, details: nil)
    }
  }

  // MARK: Frames

  func renderFrame(request: ExportRequest, atSec: Double, outputPath: String) async throws -> String {
    do {
      try await ReactionComposer.renderFrame(Self.core(request), atSec: atSec, to: URL(fileURLWithPath: outputPath))
      return outputPath
    } catch {
      throw PigeonError(code: "failed", message: error.localizedDescription, details: nil)
    }
  }

  // MARK: Picture suggestions

  func suggestAdjust(path: String, atSec: Double, face: Bool) async throws -> AdjustSpec {
    do {
      let a = try await Retouch.suggest(url: URL(fileURLWithPath: path), atSec: atSec, face: face)
      return AdjustSpec(
        brightness: a.brightness, contrast: a.contrast, saturation: a.saturation, warmth: a.warmth,
        vibrance: a.vibrance, shadows: a.shadows, highlights: a.highlights, sharpen: a.sharpen, smooth: a.smooth)
    } catch {
      throw PigeonError(code: "failed", message: error.localizedDescription, details: nil)
    }
  }

  // MARK: Audio session

  func configureRecordingAudioSession() throws {
    #if os(iOS)
    let session = AVAudioSession.sharedInstance()
    do {
      try session.setCategory(
        .playAndRecord, mode: .videoRecording,
        options: [.defaultToSpeaker, .allowBluetoothA2DP, .mixWithOthers])
      try session.setActive(true)
    } catch {
      throw PigeonError(code: "audio_session", message: error.localizedDescription, details: nil)
    }
    #endif
  }

  func isHeadphonesConnected() throws -> Bool {
    #if os(macOS)
    return false // macOS audio routing is controlled in System Settings.
    #else
    let headphoneTypes: Set<AVAudioSession.Port> = [
      .headphones, .bluetoothA2DP, .bluetoothHFP, .bluetoothLE, .usbAudio,
    ]
    return AVAudioSession.sharedInstance().currentRoute.outputs.contains {
      headphoneTypes.contains($0.portType)
    }
    #endif
  }
}
