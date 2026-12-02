import AVFoundation
import Flutter
import UIKit

public class ReactionComposerPlugin: NSObject, FlutterPlugin, ComposerHostApi {
  private let composer = ReactionComposer()
  private let flutterApi: ComposerFlutterApi

  init(messenger: FlutterBinaryMessenger) {
    flutterApi = ComposerFlutterApi(binaryMessenger: messenger)
  }

  public static func register(with registrar: FlutterPluginRegistrar) {
    let instance = ReactionComposerPlugin(messenger: registrar.messenger())
    ComposerHostApiSetup.setUp(binaryMessenger: registrar.messenger(), api: instance)
  }

  // MARK: Export

  func exportVideo(jobId: String, request: ExportRequest) async throws -> String {
    let core = ComposerExportRequest(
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
          camStart: $0.camStart, camEnd: $0.camEnd, sourceStart: $0.sourceStart, freeze: $0.freeze)
      },
      sourceVolume: Float(request.sourceVolume),
      micVolume: Float(request.micVolume),
      sourceIsImage: request.sourceIsImage ?? false)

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

  // MARK: Audio session

  func configureRecordingAudioSession() throws {
    let session = AVAudioSession.sharedInstance()
    do {
      try session.setCategory(
        .playAndRecord, mode: .videoRecording,
        options: [.defaultToSpeaker, .allowBluetoothA2DP, .mixWithOthers])
      try session.setActive(true)
    } catch {
      throw PigeonError(code: "audio_session", message: error.localizedDescription, details: nil)
    }
  }

  func isHeadphonesConnected() throws -> Bool {
    let headphoneTypes: Set<AVAudioSession.Port> = [
      .headphones, .bluetoothA2DP, .bluetoothHFP, .bluetoothLE, .usbAudio,
    ]
    return AVAudioSession.sharedInstance().currentRoute.outputs.contains {
      headphoneTypes.contains($0.portType)
    }
  }
}
