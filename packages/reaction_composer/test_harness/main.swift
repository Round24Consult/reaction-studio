// macOS harness: runs ComposerCore exports from JSON job files.
// Usage: composer-harness <job.json>
import CoreGraphics
import Foundation

struct JobPane: Decodable {
  let content: String
  let x: Double, y: Double, width: Double, height: Double
  let fill: Bool
  let cornerRadius: Double
  let mirror: Bool
}
struct JobSegment: Decodable {
  let camStart: Double, camEnd: Double, sourceStart: Double, freeze: Bool
  let speed: Double?
}
struct JobClip: Decodable {
  let camStart: Double, camEnd: Double
}
struct JobBackground: Decodable {
  let red: Double, green: Double, blue: Double, blur: Bool
}
struct JobZoom: Decodable {
  let t: Double, scale: Double, cx: Double, cy: Double
}
struct JobOverlay: Decodable {
  let id: String, kind: String, start: Double, end: Double, cx: Double, cy: Double, size: Double
  let opacity: Double?, text: String?, textStyle: String?, color: UInt32?, path: String?
}
struct JobWord: Decodable { let text: String, start: Double, end: Double }
struct JobCue: Decodable { let start: Double, end: Double, text: String, words: [JobWord]? }
struct JobCaptions: Decodable {
  let cues: [JobCue], style: String, cy: Double, size: Double, highlightColor: UInt32?
}
struct JobAdjust: Decodable {
  let brightness: Double, contrast: Double, saturation: Double, warmth: Double
  let vibrance: Double?, shadows: Double?, highlights: Double?, sharpen: Double?, smooth: Double?
}
struct JobDuck: Decodable { let intervals: [[Double]], level: Float }
struct JobEffect: Decodable { let kind: String, start: Double, end: Double, intensity: Double? }
struct JobAudioClip: Decodable {
  let path: String, at: Double, from: Double?, duration: Double
  let volume: Float?, fadeIn: Double?, fadeOut: Double?, duck: Bool?
}
struct Job: Decodable {
  let sourcePath: String, cameraPath: String, outputPath: String
  let width: Int, height: Int, fps: Int
  let panes: [JobPane]
  let segments: [JobSegment]
  let sourceVolume: Float, micVolume: Float
  let sourceIsImage: Bool?
  let clips: [JobClip]?
  let background: JobBackground?
  let sourceZoom: [JobZoom]?
  let cameraZoom: [JobZoom]?
  let overlays: [JobOverlay]?
  let captions: JobCaptions?
  let sourceAdjust: JobAdjust?
  let cameraAdjust: JobAdjust?
  let cameraCutout: Bool?
  let duck: JobDuck?
  let audioClips: [JobAudioClip]?
  let musicDuck: JobDuck?
  let whistleDuck: JobDuck?
  let micAudioPath: String?
  let sourceAudioPaths: [String]?
  let sourceAudioGains: [Double]?
  let effects: [JobEffect]?
  let transition: String?
  let transitionDuration: Double?
}

func adjust(_ a: JobAdjust?) -> ComposerAdjust {
  a.map {
    ComposerAdjust(
      brightness: $0.brightness, contrast: $0.contrast, saturation: $0.saturation, warmth: $0.warmth,
      vibrance: $0.vibrance ?? 0, shadows: $0.shadows ?? 0, highlights: $0.highlights ?? 0,
      sharpen: $0.sharpen ?? 0, smooth: $0.smooth ?? 0)
  } ?? .none
}

let args = CommandLine.arguments
if args.count == 3 && args[1] == "transcribe" {
  // composer-harness transcribe <audio-or-video>
  do {
    let words = try await Transcriber.transcribe(
      url: URL(fileURLWithPath: args[2]), localeIdentifier: "en-US", askPermission: false)
    for w in words { print("WORD \(String(format: "%.2f %.2f", w.start, w.end)) \(w.text)") }
    exit(0)
  } catch {
    print("TRANSCRIBE FAILED: \(error.localizedDescription)")
    exit(1)
  }
}
if args.count == 4 && args[1] == "extract" {
  // composer-harness extract <in> <out.m4a>
  do {
    let length = try await AudioTools.extractAudio(from: URL(fileURLWithPath: args[2]), to: URL(fileURLWithPath: args[3]))
    print("EXTRACTED \(String(format: "%.2f", length))")
    exit(0)
  } catch {
    print("EXTRACT FAILED: \(error.localizedDescription)")
    exit(1)
  }
}
if args.count == 4 && args[1] == "speak" {
  // composer-harness speak <text> <out.caf>
  do {
    let length = try await AudioTools.speak(args[2], voiceId: nil, rate: 1, to: URL(fileURLWithPath: args[3]))
    print("SPOKE \(String(format: "%.2f", length)) voices=\(AudioTools.voices().count)")
    exit(0)
  } catch {
    print("SPEAK FAILED: \(error.localizedDescription)")
    exit(1)
  }
}
if args.count == 4 && args[1] == "suggest" {
  // composer-harness suggest <video> <atSec>
  let a = try await Retouch.suggest(url: URL(fileURLWithPath: args[2]), atSec: Double(args[3])!, face: true)
  print(String(format: "SUGGEST brightness=%.2f vibrance=%.2f shadows=%.2f highlights=%.2f sharpen=%.2f",
               a.brightness, a.vibrance, a.shadows, a.highlights, a.sharpen))
  exit(0)
}
if args.count == 4 && args[1] == "review" {
  let a = try await TakeAnalyzer.inspect(url: URL(fileURLWithPath: args[2]), reference: URL(fileURLWithPath: args[3]))
  print("REVIEW correlation=\(String(describing: a.correlation)) classified=\(a.classified) labels=\(Dictionary(grouping: a.moments, by: { $0.kind }).mapValues { $0.count })")
  exit(0)
}
if args.count == 4 && args[1] == "whistle" {
  let input = URL(fileURLWithPath: args[2])
  let notes = try await WhistleStudio.scan(input)
  for note in notes {
    print("WHISTLE \(note.start) \(note.end) \(note.hz.first ?? 0)")
  }
  try await WhistleStudio.enhance(input, output: URL(fileURLWithPath: args[3]), phrases: notes, preset: "studio")
  exit(0)
}
if args.count == 3 && args[1] == "analyze" {
  // composer-harness analyze <take>
  let a = try await TakeAnalyzer.analyze(url: URL(fileURLWithPath: args[2]))
  print("ANALYZED step=\(a.step) loudness=\(a.loudness.map { String(format: "%.3f", $0) }.joined(separator: ",")) moments=\(a.moments.count)")
  exit(0)
}
if args.count == 5 && args[1] == "import" {
  // composer-harness import <in> <out> <maxSide>
  let info = try ReactionComposer.importImage(
    url: URL(fileURLWithPath: args[2]), outputURL: URL(fileURLWithPath: args[3]), maxSide: Int(args[4])!)
  print("IMPORTED \(info.width)x\(info.height)")
  exit(0)
}
guard args.count == 2 else {
  FileHandle.standardError.write("usage: composer-harness <job.json>\n".data(using: .utf8)!)
  exit(2)
}
let data = try Data(contentsOf: URL(fileURLWithPath: args[1]))
let job = try JSONDecoder().decode(Job.self, from: data)
let request = ComposerExportRequest(
  sourceURL: URL(fileURLWithPath: job.sourcePath),
  cameraURL: URL(fileURLWithPath: job.cameraPath),
  outputURL: URL(fileURLWithPath: job.outputPath),
  width: job.width, height: job.height, fps: job.fps,
  panes: job.panes.map {
    ComposerPane(
      content: $0.content == "camera" ? .camera : .source,
      rect: CGRect(x: $0.x, y: $0.y, width: $0.width, height: $0.height),
      fill: $0.fill, cornerRadius: $0.cornerRadius, mirror: $0.mirror)
  },
  segments: job.segments.map {
    ComposerSegment(
      camStart: $0.camStart, camEnd: $0.camEnd, sourceStart: $0.sourceStart, freeze: $0.freeze, speed: $0.speed ?? 1)
  },
  sourceVolume: job.sourceVolume, micVolume: job.micVolume, sourceIsImage: job.sourceIsImage ?? false,
  clips: (job.clips ?? []).map { ComposerClip(camStart: $0.camStart, camEnd: $0.camEnd) },
  background: job.background.map {
    ComposerBackground(red: $0.red, green: $0.green, blue: $0.blue, blur: $0.blur)
  } ?? .blurred,
  sourceZoom: (job.sourceZoom ?? []).map { ComposerZoomKey(t: $0.t, scale: $0.scale, cx: $0.cx, cy: $0.cy) },
  cameraZoom: (job.cameraZoom ?? []).map { ComposerZoomKey(t: $0.t, scale: $0.scale, cx: $0.cx, cy: $0.cy) },
  overlays: (job.overlays ?? []).map {
    ComposerOverlay(
      id: $0.id, kind: $0.kind == "text" ? .text : $0.kind == "image" ? .image : .video,
      start: $0.start, end: $0.end, cx: $0.cx, cy: $0.cy, size: $0.size, opacity: $0.opacity ?? 1,
      text: $0.text ?? "", textStyle: $0.textStyle == "box" ? .box : $0.textStyle == "outline" ? .outline : .plain,
      color: $0.color ?? 0xFFFFFF, path: $0.path ?? "")
  },
  captions: job.captions.map { c in
    ComposerCaptions(
      cues: c.cues.map { cue in
        ComposerCaptionCue(
          start: cue.start, end: cue.end, text: cue.text,
          words: (cue.words ?? []).map { ComposerCaptionWord(text: $0.text, start: $0.start, end: $0.end) })
      },
      style: c.style == "classic" ? .classic : c.style == "highlight" ? .highlight : .bold,
      cy: c.cy, size: c.size, highlightColor: c.highlightColor ?? 0xFFD60A)
  },
  sourceAdjust: adjust(job.sourceAdjust), cameraAdjust: adjust(job.cameraAdjust),
  cameraCutout: job.cameraCutout ?? false,
  duck: job.duck.map { d in ComposerDuck(intervals: d.intervals.map { (start: $0[0], end: $0[1]) }, level: d.level) },
  audioClips: (job.audioClips ?? []).map {
    ComposerAudioClip(
      path: $0.path, at: $0.at, from: $0.from ?? 0, duration: $0.duration, volume: $0.volume ?? 1,
      fadeIn: $0.fadeIn ?? 0, fadeOut: $0.fadeOut ?? 0, duck: $0.duck ?? false)
  },
  musicDuck: job.musicDuck.map { d in ComposerDuck(intervals: d.intervals.map { (start: $0[0], end: $0[1]) }, level: d.level) },
  whistleDuck: job.whistleDuck.map { d in ComposerDuck(intervals: d.intervals.map { (start: $0[0], end: $0[1]) }, level: d.level) },
  micAudioURL: job.micAudioPath.map { URL(fileURLWithPath: $0) },
  sourceAudioURLs: (job.sourceAudioPaths ?? []).map { URL(fileURLWithPath: $0) },
  sourceAudioGains: job.sourceAudioGains ?? [],
  effects: (job.effects ?? []).map {
    ComposerEffect(kind: ComposerEffect.Kind(rawValue: $0.kind) ?? .flash, start: $0.start, end: $0.end, intensity: $0.intensity ?? 0.7)
  },
  transition: job.transition.flatMap { ComposerTransition(rawValue: $0) } ?? .none,
  transitionDuration: job.transitionDuration ?? 0.3)

if let audio = ProcessInfo.processInfo.environment["AUDIO_OUT"] {
  let seconds = try await AudioTools.renderAudio(request, to: URL(fileURLWithPath: audio))
  print("MIX \(seconds)")
  exit(0)
}
if let frameAt = ProcessInfo.processInfo.environment["FRAME_AT"] {
  // A single frame instead of the video.
  try await ReactionComposer.renderFrame(request, atSec: Double(frameAt)!, to: request.outputURL)
  print("FRAME \(request.outputURL.lastPathComponent)")
  exit(0)
}
let composer = ReactionComposer()
let done = DispatchSemaphore(value: 0)
var failure: Error?
var lastReported = -1
composer.export(jobId: "harness", request: request, progress: { p in
  let pct = Int(p * 100)
  if pct / 25 != lastReported / 25 { lastReported = pct; print("progress \(pct)%") }
}, completion: { result in
  if case .failure(let e) = result { failure = e }
  done.signal()
})
done.wait()
if let failure {
  print("FAILED: \(failure.localizedDescription)")
  exit(1)
}
let info = try await ReactionComposer.probe(url: request.outputURL)
print("OK \(info.width)x\(info.height) \(String(format: "%.2f", info.durationSec))s fps=\(info.fps) audio=\(info.hasAudio)")
