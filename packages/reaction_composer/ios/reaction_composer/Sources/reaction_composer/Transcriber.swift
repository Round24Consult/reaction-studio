// On-device speech to text for captions. Nothing leaves the device: iOS 26+ uses
// SpeechAnalyzer; older systems use SFSpeechRecognizer with on-device recognition required.
// No Flutter or UIKit, so it also builds for the macOS test harness.

import AVFoundation
import Foundation
import Speech

public struct TranscribedWord: Equatable {
  public var text: String
  /// Seconds from the start of the file.
  public var start: Double
  public var end: Double

  public init(text: String, start: Double, end: Double) {
    self.text = text
    self.start = start
    self.end = end
  }
}

public enum TranscriberError: LocalizedError {
  case noSound
  case notAllowed
  case unsupportedLanguage(String)
  case notOnDevice(String)
  case failed(String)

  public var errorDescription: String? {
    switch self {
    case .noSound: return "This take has no sound to transcribe."
    case .notAllowed:
      return "Speech recognition is turned off for Reaction Studio. Turn it on in Settings > Privacy & Security > Speech Recognition."
    case .unsupportedLanguage(let id):
      return "This iPhone can't transcribe \(Locale.current.localizedString(forIdentifier: id) ?? id) yet."
    case .notOnDevice(let id):
      return "This iPhone can't transcribe \(Locale.current.localizedString(forIdentifier: id) ?? id) on the device, and Reaction Studio doesn't send your voice anywhere."
    case .failed(let why): return "Transcription failed: \(why)"
    }
  }
}

public enum Transcriber {
  /// Transcribes the speech in `url` (any audio or video file), on this device.
  /// `localeIdentifier` nil means the device's language. SpeechAnalyzer needs no permission;
  /// the older recognizer asks for speech recognition unless `askPermission` is false (the
  /// macOS test harness, which can't show a prompt).
  public static func transcribe(
    url: URL, localeIdentifier: String?, askPermission: Bool = true
  ) async throws -> [TranscribedWord] {
    let audio = try await extractAudio(from: url)
    defer { try? FileManager.default.removeItem(at: audio) }
    let locale = localeIdentifier.map { Locale(identifier: $0) } ?? Locale.current
    if #available(iOS 26.0, macOS 26.0, *), SpeechTranscriber.isAvailable {
      return try await analyze(audio, locale: locale)
    }
    if askPermission { try await authorize() }
    return try await recognize(audio, locale: locale)
  }

  /// The file's sound as an .m4a in the temporary folder.
  static func extractAudio(from url: URL) async throws -> URL {
    let asset = AVURLAsset(url: url)
    guard try await !asset.loadTracks(withMediaType: .audio).isEmpty else { throw TranscriberError.noSound }
    guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else {
      throw TranscriberError.failed("could not read the sound")
    }
    let out = FileManager.default.temporaryDirectory.appendingPathComponent("transcribe-\(UUID().uuidString).m4a")
    if #available(iOS 18.0, macOS 15.0, *) {
      try await session.export(to: out, as: .m4a)
    } else {
      session.outputURL = out
      session.outputFileType = .m4a
      await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
        session.exportAsynchronously { cont.resume() }
      }
      if session.status != .completed {
        throw TranscriberError.failed(session.error?.localizedDescription ?? "could not read the sound")
      }
    }
    return out
  }

  static func authorize() async throws {
    let status: SFSpeechRecognizerAuthorizationStatus =
      SFSpeechRecognizer.authorizationStatus() == .notDetermined
      ? await withCheckedContinuation { cont in SFSpeechRecognizer.requestAuthorization { cont.resume(returning: $0) } }
      : SFSpeechRecognizer.authorizationStatus()
    guard status == .authorized else { throw TranscriberError.notAllowed }
  }

  @available(iOS 26.0, macOS 26.0, *)
  static func analyze(_ url: URL, locale: Locale) async throws -> [TranscribedWord] {
    guard let supported = await SpeechTranscriber.supportedLocale(equivalentTo: locale) else {
      throw TranscriberError.unsupportedLanguage(locale.identifier)
    }
    let transcriber = SpeechTranscriber(
      locale: supported, transcriptionOptions: [], reportingOptions: [], attributeOptions: [.audioTimeRange])
    // The language model is part of the system; fetch it once if it isn't there yet.
    if let install = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
      try await install.downloadAndInstall()
    }
    let file = try AVAudioFile(forReading: url)
    let analyzer = SpeechAnalyzer(modules: [transcriber])
    async let collected: [TranscribedWord] = {
      var words: [TranscribedWord] = []
      for try await result in transcriber.results where result.isFinal {
        words += Self.words(in: result.text)
      }
      return words
    }()
    if let end = try await analyzer.analyzeSequence(from: file) {
      try await analyzer.finalizeAndFinish(through: end)
    } else {
      await analyzer.cancelAndFinishNow()
    }
    return try await collected.sorted { $0.start < $1.start }
  }

  /// Words with their times from a transcriber result. A timed run holding several words
  /// shares its time between them by length.
  @available(iOS 26.0, macOS 26.0, *)
  static func words(in text: AttributedString) -> [TranscribedWord] {
    var words: [TranscribedWord] = []
    for run in text.runs {
      guard let range = run.audioTimeRange else { continue }
      let piece = String(text[run.range].characters)
      words += split(piece, start: range.start.seconds, end: range.end.seconds)
    }
    return words
  }

  static func split(_ piece: String, start: Double, end: Double) -> [TranscribedWord] {
    let parts = piece.split(whereSeparator: { $0.isWhitespace }).map(String.init)
    guard !parts.isEmpty, start.isFinite, end.isFinite else { return [] }
    let total = Double(parts.reduce(0) { $0 + $1.count })
    var at = start
    return parts.map { part in
      let length = total > 0 ? (end - start) * Double(part.count) / total : 0
      defer { at += length }
      return TranscribedWord(text: part, start: at, end: at + length)
    }
  }

  static func recognize(_ url: URL, locale: Locale) async throws -> [TranscribedWord] {
    guard let recognizer = SFSpeechRecognizer(locale: locale), recognizer.isAvailable else {
      throw TranscriberError.unsupportedLanguage(locale.identifier)
    }
    guard recognizer.supportsOnDeviceRecognition else {
      throw TranscriberError.notOnDevice(locale.identifier)
    }
    let request = SFSpeechURLRecognitionRequest(url: url)
    request.shouldReportPartialResults = false
    request.requiresOnDeviceRecognition = true
    if #available(iOS 16.0, macOS 13.0, *) { request.addsPunctuation = true }
    return try await withCheckedThrowingContinuation { cont in
      let once = OnceFlag()
      recognizer.recognitionTask(with: request) { result, error in
        if let error {
          if once.claim() { cont.resume(throwing: TranscriberError.failed(error.localizedDescription)) }
          return
        }
        guard let result, result.isFinal, once.claim() else { return }
        cont.resume(
          returning: result.bestTranscription.segments.map {
            TranscribedWord(text: $0.substring, start: $0.timestamp, end: $0.timestamp + $0.duration)
          })
      }
    }
  }
}

/// Lets a callback that may fire more than once resume a continuation exactly once.
private final class OnceFlag: @unchecked Sendable {
  private let lock = NSLock()
  private var done = false

  func claim() -> Bool {
    lock.lock()
    defer { lock.unlock() }
    if done { return false }
    done = true
    return true
  }
}
