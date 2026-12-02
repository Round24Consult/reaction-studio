import AVFoundation
import Flutter
import Foundation

/// Runs the bundled download engine (python/app/rs_engine.py on top of yt-dlp) and merges
/// separate video and audio downloads with AVFoundation. Exposed to Dart on the
/// "reaction_studio/device_engine" channel. Every reply is a JSON string; failures are
/// {"error": "..."} so the app can fall back to the download server.
final class DeviceEngine {
  static let shared = DeviceEngine()

  private let startLock = NSLock()
  private var started = false
  private var startError: String?
  private let work = DispatchQueue(label: "reaction_studio.device_engine", attributes: .concurrent)

  private lazy var cacheDir: String = {
    let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
    let dir = base.appendingPathComponent("yt-dlp", isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir.path
  }()

  func register(with messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(
      name: "reaction_studio/device_engine", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self else { return }
      let args = call.arguments as? [String: Any] ?? [:]
      let jobId = args["jobId"] as? String ?? ""
      self.work.async {
        let reply: String
        switch call.method {
        case "version":
          reply = self.call("version", "")
        case "resolve":
          reply = self.call(
            "resolve", Self.json(["url": args["url"] as? String ?? "", "cache_dir": self.cacheDir]))
        case "download":
          reply = self.download(args)
        case "progress":
          reply = self.call("progress", jobId)
        case "cancel":
          reply = self.call("cancel", jobId)
        default:
          DispatchQueue.main.async { result(FlutterMethodNotImplemented) }
          return
        }
        DispatchQueue.main.async { result(reply) }
      }
    }
  }

  // MARK: Python

  /// Starts the interpreter on first use. Returns an error message, or nil when it is running.
  private func ensureStarted() -> String? {
    startLock.lock()
    defer { startLock.unlock() }
    if started { return nil }
    if let startError { return startError }
    guard let resources = Bundle.main.resourcePath else { return "The app bundle has no resources" }
    let home = resources + "/python"
    let paths = [resources + "/app", resources + "/app_packages"].joined(separator: ":")
    var error: UnsafeMutablePointer<CChar>?
    if rs_python_start(home, paths, &error) != 0 {
      startError = error.map { String(cString: $0) } ?? "Could not start Python"
      rs_python_free(error)
      return startError
    }
    started = true
    return nil
  }

  private func call(_ function: String, _ argument: String) -> String {
    if let problem = ensureStarted() {
      return Self.json(["error": "The on-device engine could not start: \(problem)"])
    }
    var error: UnsafeMutablePointer<CChar>?
    guard let value = rs_python_call("rs_engine", function, argument, &error) else {
      let message = error.map { String(cString: $0) } ?? "Unknown error"
      rs_python_free(error)
      return Self.json(["error": message])
    }
    defer { rs_python_free(value) }
    return String(cString: value)
  }

  // MARK: Download

  private func download(_ args: [String: Any]) -> String {
    let jobId = (args["jobId"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? UUID().uuidString
    let outDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("device-downloads", isDirectory: true)
      .appendingPathComponent(jobId, isDirectory: true)
    try? FileManager.default.removeItem(at: outDir)
    let request = Self.json([
      "url": args["url"] as? String ?? "",
      "quality": args["quality"] as? String ?? "best",
      "job_id": jobId,
      "out_dir": outDir.path,
      "cache_dir": cacheDir,
    ])
    let reply = call("download", request)
    defer { _ = call("forget", jobId) }
    guard var info = Self.parse(reply), info["error"] == nil else { return reply }

    let files = (info["files"] as? [String] ?? []).map { URL(fileURLWithPath: $0) }
    do {
      let output: URL
      if files.count == 2 {
        output = outDir.appendingPathComponent("\(jobId).mp4")
        try Self.blocking { try await Self.merge(video: files[0], audio: files[1], output: output) }
        files.forEach { try? FileManager.default.removeItem(at: $0) }
      } else if let file = files.first {
        output = file
      } else {
        return Self.json(["error": "The download produced no file"])
      }
      try Self.blocking { try await Self.checkPlayable(output) }
      info["files"] = nil
      info["path"] = output.path
      return Self.json(info)
    } catch {
      return Self.json(["error": "Could not prepare the video on this iPhone: \(error.localizedDescription)"])
    }
  }

  /// Puts the video track and the audio track in one MP4 without re-encoding.
  private static func merge(video: URL, audio: URL, output: URL) async throws {
    let composition = AVMutableComposition()
    let videoAsset = AVURLAsset(url: video)
    let audioAsset = AVURLAsset(url: audio)
    guard let videoTrack = try await videoAsset.loadTracks(withMediaType: .video).first,
      let compositionVideo = composition.addMutableTrack(
        withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
    else { throw EngineError("The video file has no picture") }
    let videoRange = try await videoTrack.load(.timeRange)
    try compositionVideo.insertTimeRange(videoRange, of: videoTrack, at: .zero)
    compositionVideo.preferredTransform = try await videoTrack.load(.preferredTransform)

    if let audioTrack = try await audioAsset.loadTracks(withMediaType: .audio).first,
      let compositionAudio = composition.addMutableTrack(
        withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
    {
      let audioRange = try await audioTrack.load(.timeRange)
      let length = CMTimeMinimum(audioRange.duration, videoRange.duration)
      try compositionAudio.insertTimeRange(
        CMTimeRange(start: audioRange.start, duration: length), of: audioTrack, at: .zero)
    }

    guard
      let session = AVAssetExportSession(
        asset: composition, presetName: AVAssetExportPresetPassthrough)
    else { throw EngineError("Could not create the export") }
    try? FileManager.default.removeItem(at: output)
    if #available(iOS 18.0, *) {
      try await session.export(to: output, as: .mp4)
    } else {
      session.outputURL = output
      session.outputFileType = .mp4
      await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
        session.exportAsynchronously { done.resume() }
      }
      if session.status != .completed {
        throw session.error ?? EngineError("The merge did not finish")
      }
    }
  }

  /// Fails unless AVFoundation can read a picture from the file (so editing will work).
  private static func checkPlayable(_ url: URL) async throws {
    let asset = AVURLAsset(url: url)
    guard try await !asset.loadTracks(withMediaType: .video).isEmpty else {
      throw EngineError("This iPhone cannot read the downloaded video")
    }
  }

  // MARK: Helpers

  private struct EngineError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
  }

  /// Runs async work from a background queue and waits for it.
  private static func blocking(_ work: @escaping @Sendable () async throws -> Void) throws {
    let done = DispatchSemaphore(value: 0)
    var failure: Error?
    Task {
      do { try await work() } catch { failure = error }
      done.signal()
    }
    done.wait()
    if let failure { throw failure }
  }

  private static func json(_ object: [String: Any]) -> String {
    guard let data = try? JSONSerialization.data(withJSONObject: object),
      let text = String(data: data, encoding: .utf8)
    else { return "{\"error\": \"Could not encode a reply\"}" }
    return text
  }

  private static func parse(_ text: String) -> [String: Any]? {
    guard let data = text.data(using: .utf8) else { return nil }
    return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
  }
}
