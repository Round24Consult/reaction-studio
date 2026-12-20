// Sound helpers for the editor's audio lane: taking the sound out of a video, measuring a
// file, speaking text with the system's voices and recording a voice-over. All on-device.

import AVFoundation

public enum AudioToolError: LocalizedError {
  case noSound
  case failed(String)

  public var errorDescription: String? {
    switch self {
    case .noSound: return "There's no sound in this file."
    case .failed(let why): return why
    }
  }
}

public enum AudioTools {
  /// Writes the sound of `url` (a video or audio file) to `outputURL` as AAC in an .m4a and
  /// returns its length in seconds.
  public static func extractAudio(
    from url: URL, to outputURL: URL, start: Double? = nil, duration: Double? = nil
  ) async throws -> Double {
    return try await write(AVURLAsset(url: url), to: outputURL, start: start, duration: duration)
  }

  public static func renderAudio(_ request: ComposerExportRequest, to outputURL: URL) async throws -> Double {
    let built = try await ReactionComposer.build(request)
    return try await write(built.composition, to: outputURL, start: 0, duration: built.timeRange.duration.seconds,
                           mix: built.audioMix)
  }

  private static func write(_ asset: AVAsset, to outputURL: URL, start: Double?, duration: Double?,
                            mix: AVAudioMix? = nil) async throws -> Double {
    guard try await !asset.loadTracks(withMediaType: .audio).isEmpty else { throw AudioToolError.noSound }
    guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else {
      throw AudioToolError.failed("Couldn't read the sound.")
    }
    try? FileManager.default.removeItem(at: outputURL)
    try FileManager.default.createDirectory(
      at: outputURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    if let mix {
      session.audioMix = mix
      session.audioTimePitchAlgorithm = .spectral
    }
    if let start, let duration {
      session.timeRange = CMTimeRange(
        start: CMTime(seconds: max(0, start), preferredTimescale: 600),
        duration: CMTime(seconds: max(0.1, duration), preferredTimescale: 600))
    }
    if #available(iOS 18.0, macOS 15.0, *) {
      try await session.export(to: outputURL, as: .m4a)
    } else {
      session.outputURL = outputURL
      session.outputFileType = .m4a
      await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
        session.exportAsynchronously { cont.resume() }
      }
      if session.status != .completed {
        throw AudioToolError.failed(session.error?.localizedDescription ?? "Couldn't save the sound.")
      }
    }
    return try await AudioTools.duration(of: outputURL)
  }

  /// Length of the sound in `url`, in seconds.
  public static func duration(of url: URL) async throws -> Double {
    let asset = AVURLAsset(url: url)
    guard let track = try await asset.loadTracks(withMediaType: .audio).first else {
      throw AudioToolError.noSound
    }
    let range = try await track.load(.timeRange)
    return range.duration.seconds
  }

  // MARK: Speech

  public struct Voice {
    public let id: String
    public let name: String
    public let language: String
    /// 0 novelty (robot, bells...), 1 default, 2 enhanced, 3 premium.
    public let quality: Int
  }

  /// The system's voices: the device language's default voice first, then the best ones,
  /// novelty voices last.
  public static func voices() -> [Voice] {
    let preferred = AVSpeechSynthesisVoice(language: AVSpeechSynthesisVoice.currentLanguageCode())?.identifier
    func novelty(_ v: AVSpeechSynthesisVoice) -> Bool {
      if #available(iOS 17.0, macOS 14.0, *) { return v.voiceTraits.contains(.isNoveltyVoice) }
      return false
    }
    return AVSpeechSynthesisVoice.speechVoices()
      .map {
        Voice(id: $0.identifier, name: $0.name, language: $0.language, quality: novelty($0) ? 0 : $0.quality.rawValue)
      }
      .sorted { a, b in
        if (a.id == preferred) != (b.id == preferred) { return a.id == preferred }
        if a.quality != b.quality { return a.quality > b.quality }
        return a.name < b.name
      }
  }

  /// Speaks `text` with the voice `voiceId` (nil: the device language's default) at `rate`
  /// (0.5 slow ... 1 normal ... 1.5 fast) into `outputURL` (a .caf), returning its length.
  public static func speak(_ text: String, voiceId: String?, rate: Double, to outputURL: URL) async throws -> Double {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { throw AudioToolError.failed("There's nothing to say.") }
    try? FileManager.default.removeItem(at: outputURL)
    try FileManager.default.createDirectory(
      at: outputURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    let utterance = AVSpeechUtterance(string: trimmed)
    if let voiceId, let voice = AVSpeechSynthesisVoice(identifier: voiceId) {
      utterance.voice = voice
    } else {
      utterance.voice = AVSpeechSynthesisVoice(language: Locale.preferredLanguages.first)
    }
    let normal = Double(AVSpeechUtteranceDefaultSpeechRate)
    let span = rate < 1
      ? normal - Double(AVSpeechUtteranceMinimumSpeechRate)
      : Double(AVSpeechUtteranceMaximumSpeechRate) - normal
    utterance.rate = Float(normal + (min(1.5, max(0.5, rate)) - 1) * span)
    let writer = SpeechFileWriter(outputURL)
    try await writer.write(utterance)
    return try await duration(of: outputURL)
  }
}

/// Collects a synthesizer's buffers into a file. Kept alive until the last buffer arrives.
final class SpeechFileWriter: @unchecked Sendable {
  private let url: URL
  private let synthesizer = AVSpeechSynthesizer()
  private var file: AVAudioFile?
  private var failure: Error?

  init(_ url: URL) { self.url = url }

  func write(_ utterance: AVSpeechUtterance) async throws {
    try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
      var finished = false
      synthesizer.write(utterance) { [self] buffer in
        guard !finished else { return }
        guard let pcm = buffer as? AVAudioPCMBuffer, pcm.frameLength > 0 else {
          // An empty buffer marks the end.
          finished = true
          file = nil
          if let failure {
            cont.resume(throwing: failure)
          } else if FileManager.default.fileExists(atPath: url.path) {
            cont.resume()
          } else {
            cont.resume(throwing: AudioToolError.failed("This voice couldn't speak that text."))
          }
          return
        }
        do {
          if file == nil {
            file = try AVAudioFile(
              forWriting: url, settings: pcm.format.settings, commonFormat: pcm.format.commonFormat,
              interleaved: pcm.format.isInterleaved)
          }
          try file?.write(from: pcm)
        } catch {
          failure = error
        }
      }
    }
  }
}

/// Records the microphone into an .m4a. Set up the audio session for recording first.
public final class VoiceRecorder {
  private var recorder: AVAudioRecorder?

  public init() {}

  public var isRecording: Bool { recorder?.isRecording ?? false }

  public func start(to url: URL) throws {
    stop()
    try? FileManager.default.removeItem(at: url)
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let settings: [String: Any] = [
      AVFormatIDKey: kAudioFormatMPEG4AAC,
      AVSampleRateKey: 48_000,
      AVNumberOfChannelsKey: 1,
      AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue,
    ]
    let recorder = try AVAudioRecorder(url: url, settings: settings)
    guard recorder.record() else { throw AudioToolError.failed("Couldn't start recording.") }
    self.recorder = recorder
  }

  /// Stops and returns the recording's length in seconds (0 when nothing was recording).
  @discardableResult
  public func stop() -> Double {
    guard let recorder else { return 0 }
    let length = recorder.currentTime
    recorder.stop()
    self.recorder = nil
    return length
  }
}
