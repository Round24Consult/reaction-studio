// Listens to a take for its best moments: how loud it is over time, and where Apple's built-in
// sound classifier hears laughing, cheering, gasps and the like. On the device.

import AVFoundation
import SoundAnalysis

public struct TakeMoment {
  public let start: Double
  public let end: Double
  /// "laughter", "excitement", or (during review) "speech", "singing" or "music".
  public let kind: String
  public let confidence: Double
}

public struct TakeAnalysis {
  /// Seconds between loudness values.
  public let step: Double
  /// Loudness (RMS, 0...1) every `step` seconds from the start.
  public let loudness: [Double]
  public let moments: [TakeMoment]
  public var correlation: Double?
  public var classified = true
}

public enum TakeAnalyzer {
  /// Sounds that mean something funny happened, and sounds of surprise or excitement, as the
  /// classifier names them (labels it doesn't have are simply never heard).
  static let laughter: Set<String> = [
    "laughter", "giggling", "belly_laugh", "chuckle_chortle", "snicker", "baby_laughter",
  ]
  static let excitement: Set<String> = [
    "applause", "cheering", "crowd", "screaming", "shout", "yell", "gasp", "whoop", "children_shouting",
  ]

  public static func analyze(url: URL, step: Double = 0.25) async throws -> TakeAnalysis {
    // Sound analysis reads audio files, so the take's sound is taken out first.
    let audio = FileManager.default.temporaryDirectory.appendingPathComponent("analyze-\(UUID().uuidString).m4a")
    _ = try await AudioTools.extractAudio(from: url, to: audio)
    defer { try? FileManager.default.removeItem(at: audio) }
    let loud = try loudness(audio, step: step)
    let moments = (try? classify(audio)) ?? []
    return TakeAnalysis(step: step, loudness: loud, moments: moments)
  }

  /// The review already rendered audio-only files, with identical edit timing.
  public static func inspect(url: URL, reference: URL?) async throws -> TakeAnalysis {
    let loud = try loudness(url, step: 0.25)
    let labels = try? classify(url, review: true)
    return TakeAnalysis(step: 0.25, loudness: loud, moments: labels ?? [],
                        correlation: reference.flatMap { try? correlation(url, $0) }, classified: labels != nil)
  }

  /// Pearson correlation on simultaneous mono frames. Never treat silence or a
  /// mismatched sample clock as a perfect match. Memory stays constant for long takes.
  static func correlation(_ lhs: URL, _ rhs: URL) throws -> Double? {
    let a = try AVAudioFile(forReading: lhs)
    let b = try AVAudioFile(forReading: rhs)
    let size: AVAudioFrameCount = 8192
    guard a.processingFormat.sampleRate == b.processingFormat.sampleRate,
          let x = AVAudioPCMBuffer(pcmFormat: a.processingFormat, frameCapacity: size),
          let y = AVAudioPCMBuffer(pcmFormat: b.processingFormat, frameCapacity: size) else { return nil }
    let nx = Int(x.format.channelCount), ny = Int(y.format.channelCount)
    var n = 0.0, sx = 0.0, sy = 0.0, xx = 0.0, yy = 0.0, xy = 0.0
    while a.framePosition < a.length && b.framePosition < b.length {
      try a.read(into: x, frameCount: size)
      try b.read(into: y, frameCount: size)
      let count = Int(min(x.frameLength, y.frameLength))
      guard count > 0, let l = x.floatChannelData, let r = y.floatChannelData else { break }
      for i in 0..<count {
        var u = 0.0, v = 0.0
        for c in 0..<nx { u += Double(l[c][i]) }
        for c in 0..<ny { v += Double(r[c][i]) }
        u /= Double(nx)
        v /= Double(ny)
        sx += u
        sy += v
        xx += u*u
        yy += v*v
        xy += u*v
      }
      n += Double(count)
    }
    guard n > 0 else { return nil }
    let vx = xx - sx*sx/n, vy = yy - sy*sy/n
    guard vx > n*1e-10, vy > n*1e-10 else { return nil }
    return max(-1, min(1, (xy - sx*sy/n) / (vx*vy).squareRoot()))
  }

  static func loudness(_ url: URL, step: Double) throws -> [Double] {
    let file = try AVAudioFile(forReading: url)
    let format = file.processingFormat
    let window = AVAudioFrameCount(max(1, (format.sampleRate * step).rounded()))
    guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: window) else { return [] }
    var out: [Double] = []
    while file.framePosition < file.length {
      try file.read(into: buffer, frameCount: window)
      let n = Int(buffer.frameLength)
      guard n > 0, let data = buffer.floatChannelData else { break }
      var sum = 0.0
      for c in 0..<Int(format.channelCount) {
        let ch = data[c]
        for i in 0..<n { sum += Double(ch[i] * ch[i]) }
      }
      out.append(min(1, (sum / Double(n * Int(format.channelCount))).squareRoot()))
    }
    return out
  }

  static func classify(_ url: URL, review: Bool = false) throws -> [TakeMoment] {
    let analyzer = try SNAudioFileAnalyzer(url: url)
    let request = try SNClassifySoundRequest(classifierIdentifier: .version1)
    request.windowDuration = CMTime(seconds: 1.5, preferredTimescale: 48_000)
    request.overlapFactor = 0.5
    let observer = MomentObserver()
    observer.review = review
    try analyzer.add(request, withObserver: observer)
    analyzer.analyze()
    if review && !observer.received { throw AudioToolError.failed("Sound classification unavailable.") }
    return observer.moments
  }
}

final class MomentObserver: NSObject, SNResultsObserving {
  var review = false
  var received = false
  private(set) var moments: [TakeMoment] = []

  func request(_ request: SNRequest, didProduce result: SNResult) {
    guard let result = result as? SNClassificationResult else { return }
    received = true
    let start = result.timeRange.start.seconds
    let end = CMTimeRangeGetEnd(result.timeRange).seconds
    var laugh = 0.0
    var excite = 0.0
    for c in result.classifications {
      if review && c.confidence >= 0.35 && ["speech", "music", "singing", "choir_singing", "whistling"].contains(c.identifier) {
        let kind = c.identifier == "choir_singing" ? "singing" : c.identifier
        moments.append(TakeMoment(start: start, end: end, kind: kind, confidence: c.confidence))
      }
      if TakeAnalyzer.laughter.contains(c.identifier) { laugh = max(laugh, c.confidence) }
      if TakeAnalyzer.excitement.contains(c.identifier) { excite = max(excite, c.confidence) }
    }
    if laugh > 0.3 { moments.append(TakeMoment(start: start, end: end, kind: "laughter", confidence: laugh)) }
    if excite > 0.3 { moments.append(TakeMoment(start: start, end: end, kind: "excitement", confidence: excite)) }
  }
}
