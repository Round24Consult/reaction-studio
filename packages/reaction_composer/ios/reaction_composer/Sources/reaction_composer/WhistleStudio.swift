import AVFoundation

struct WhistlePhrase {
  let start: Double
  let end: Double
  let hz: [Double]
}

/// Work only on the camera audio. Pitches and edit positions stay on its clock.
enum WhistleStudio {
  static let hop = 0.04

  static func scan(_ camera: URL) async throws -> [WhistlePhrase] {
    let audio = FileManager.default.temporaryDirectory.appendingPathComponent("pitch-\(UUID()).m4a")
    defer { try? FileManager.default.removeItem(at: audio) }
    _ = try await AudioTools.extractAudio(from: camera, to: audio)
    let labels = ((try? TakeAnalyzer.classify(audio, review: true)) ?? []).filter { $0.kind == "whistling" }
    let input = try AVAudioFile(forReading: audio)
    let rate = input.processingFormat.sampleRate
    let step = AVAudioFrameCount((rate * hop).rounded())
    guard let buffer = AVAudioPCMBuffer(pcmFormat: input.processingFormat, frameCapacity: step) else {
      throw AudioToolError.failed("Could not read the microphone track.")
    }
    var pitches = [Double]()
    var cursor = 0
    while input.framePosition < input.length {
      let t = Double(input.framePosition) / rate
      try input.read(into: buffer, frameCount: step)
      let n = Int(buffer.frameLength)
      guard n >= Int(step)/2, let channels = buffer.floatChannelData else { break }
      while cursor < labels.count && labels[cursor].end < t { cursor += 1 }
      let supported = cursor < labels.count && labels[cursor].start <= t + hop
      // A short central window follows glides better than a whole analysis frame.
      let count = Int(rate * 0.018)
      let offset = (n - count) / 2
      let x = (0..<count).map { Double(channels[0][offset + $0]) }
      pitches.append(pitch(x, rate: rate, supported: supported))
    }
    var phrases = [WhistlePhrase]()
    var start = 0
    while start < pitches.count {
      if pitches[start] == 0 { start += 1; continue }
      var last = start
      var voiced = 1
      var i = start + 1
      while i < pitches.count && i - last <= 4 {
        if pitches[i] > 0 { last = i; voiced += 1 }
        i += 1
      }
      if voiced >= 4 {
        phrases.append(WhistlePhrase(start: Double(start)*hop, end: min(Double(last+1)*hop, Double(input.length)/rate),
                                     hz: Array(pitches[start...last])))
      }
      start = last + 1
    }
    return phrases
  }

  /// YIN cumulative mean normalized difference, with parabolic interpolation.
  /// Require a mostly sinusoidal, high fundamental. Apple whistling evidence
  /// relaxes the purity test but never supplies pitch or timing on its own.
  static func pitch(_ x: [Double], rate: Double, supported: Bool) -> Double {
    let limit = Int(rate / 550)
    let n = x.count - limit
    guard n > 0, limit > 3 else { return 0 }
    let mean = x.reduce(0,+) / Double(x.count)
    let energy = x.reduce(0.0) { $0 + ($1-mean)*($1-mean) }
    guard energy > 0.00001 * Double(x.count) else { return 0 }
    var diff = [1.0]
    var sum = 0.0
    for lag in 1...limit {
      var d = 0.0
      for j in 0..<n {
        let delta = x[j] - x[j+lag]
        d += delta*delta
      }
      sum += d
      diff.append(d * Double(lag) / max(1e-16,sum))
      let k = lag - 1
      guard k >= 2, diff[k] < (supported ? 0.26 : 0.10),
            diff[k] < diff[k-1], diff[k] <= diff[k+1] else { continue }
      let period = Double(k) + 0.5*(diff[k-1]-diff[k+1])/(diff[k-1]+diff[k+1]-2*diff[k])
      let f = rate / period
      guard f >= 600 && f <= 4000 else { return 0 }
      var re = 0.0, im = 0.0
      for j in x.indices {
        let phase = 2 * Double.pi * Double(j) / period
        re += (x[j]-mean)*cos(phase)
        im += (x[j]-mean)*sin(phase)
      }
      let purity = 2*(re*re+im*im)/(Double(x.count)*energy)
      return purity > (supported ? 0.42 : 0.78) ? f : 0
    }
    return 0
  }

  /// Render the entire mic once so cuts, preview and export share the same
  /// processing. Never pitch-shift or normalize unrelated speech.
  static func enhance(_ camera: URL, output: URL, phrases: [WhistlePhrase], preset: String) async throws {
    let audio = FileManager.default.temporaryDirectory.appendingPathComponent("dry-\(UUID()).m4a")
    defer { try? FileManager.default.removeItem(at: audio) }
    _ = try await AudioTools.extractAudio(from: camera, to: audio)
    let input = try AVAudioFile(forReading: audio)
    let format = input.processingFormat
    let rate = format.sampleRate
    let writer = try AVAudioFile(forWriting: output, settings: format.settings)
    guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4096) else {
      throw AudioToolError.failed("Could not prepare whistle audio.")
    }
    var filters = (0..<Int(format.channelCount)).map { _ in ToneFilter(rate: rate, preset: preset) }
    var i = 0
    while input.framePosition < input.length {
      let first = input.framePosition
      try input.read(into: buffer)
      guard buffer.frameLength > 0, let channels = buffer.floatChannelData else { break }
      for j in 0..<Int(buffer.frameLength) {
        let t = Double(first + Int64(j)) / rate
        while i < phrases.count && t >= phrases[i].end { i += 1 }
        var hz = 0.0
        if i < phrases.count && t >= phrases[i].start {
          let p = phrases[i]
          let index = Int((t - p.start)/hop)
          if !p.hz.isEmpty { hz = p.hz[min(index,p.hz.count-1)] }
        }
        for c in filters.indices {
          channels[c][j] = filters[c].process(Double(channels[c][j]), hz: hz)
        }
      }
      try writer.write(from: buffer)
    }
  }
}

/// A tracking biquad bandpass, level-dependent gain and a pair of diffuse echoes.
private struct ToneFilter {
  let rate: Double
  let room: Double
  let strength: Double
  let smoothing: Double
  var first: [Double], second: [Double]
  var a = 0, b = 0
  var mix = 0.0, env = 0.0, last = 0.0
  var z1 = 0.0, z2 = 0.0, c0 = 0.0, c1 = 0.0, c2 = 0.0

  init(rate: Double, preset: String) {
    self.rate = rate
    room = preset == "concert" ? 0.23 : (preset == "studio" ? 0.10 : 0)
    strength = preset == "clear" ? 0.65 : 1
    smoothing = 1 - exp(-1/(rate*0.009))
    first = Array(repeating: 0, count: Int(rate*0.037))
    second = Array(repeating: 0, count: Int(rate*0.053))
  }

  mutating func process(_ dry: Double, hz: Double) -> Float {
    if hz > 0, hz != last {
      let angle = 2 * Double.pi * min(hz/rate,0.45)
      let alpha = sin(angle)/4
      c0 = alpha/(1+alpha)
      c1 = -2*cos(angle)/(1+alpha)
      c2 = (1-alpha)/(1+alpha)
      last = hz
    }
    mix += smoothing*((hz > 0 ? 1 : 0)-mix)
    let band = c0*dry + z1
    z1 = z2 - c1*band
    z2 = -c0*dry - c2*band
    env += smoothing*(abs(band)-env)
    let gain = min(2.2, max(0.85, 0.62/sqrt(max(0.001,env))))
    let wet = (band*gain - 0.65*dry)*strength*mix
    var y = dry+wet
    if room > 0 {
      let echoes = first[a]+second[b]
      first[a] = band*mix + 0.38*second[b]
      second[b] = band*mix + 0.34*first[a]
      a = (a+1)%first.count
      b = (b+1)%second.count
      y += room*echoes
    }
    if abs(y) > 0.85 && (mix > 0.001 || abs(y-dry)>0.001) {
      y = (y < 0 ? -1 : 1)*(0.85 + 0.15*tanh((abs(y)-0.85)/0.15))
    }
    return Float(y)
  }
}
