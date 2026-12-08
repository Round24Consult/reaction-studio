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
}

let args = CommandLine.arguments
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
    ComposerSegment(camStart: $0.camStart, camEnd: $0.camEnd, sourceStart: $0.sourceStart, freeze: $0.freeze)
  },
  sourceVolume: job.sourceVolume, micVolume: job.micVolume, sourceIsImage: job.sourceIsImage ?? false,
  clips: (job.clips ?? []).map { ComposerClip(camStart: $0.camStart, camEnd: $0.camEnd) },
  background: job.background.map {
    ComposerBackground(red: $0.red, green: $0.green, blue: $0.blue, blur: $0.blur)
  } ?? .blurred,
  sourceZoom: (job.sourceZoom ?? []).map { ComposerZoomKey(t: $0.t, scale: $0.scale, cx: $0.cx, cy: $0.cy) },
  cameraZoom: (job.cameraZoom ?? []).map { ComposerZoomKey(t: $0.t, scale: $0.scale, cx: $0.cx, cy: $0.cy) })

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
