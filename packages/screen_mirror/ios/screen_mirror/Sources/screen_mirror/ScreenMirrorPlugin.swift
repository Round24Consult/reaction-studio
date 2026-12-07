import CoreVideo
import Flutter
import UIKit

/// Connects the receiver to Flutter: a texture for the live view, status events and recording.
public class ScreenMirrorPlugin: NSObject, FlutterPlugin, MirrorHostApi {
  private let textures: FlutterTextureRegistry
  private let flutterApi: MirrorFlutterApi
  private var receiver: MirrorReceiver?
  private var texture: MirrorTexture?
  private var textureId: Int64?

  init(registrar: FlutterPluginRegistrar) {
    textures = registrar.textures()
    flutterApi = MirrorFlutterApi(binaryMessenger: registrar.messenger())
  }

  public static func register(with registrar: FlutterPluginRegistrar) {
    let instance = ScreenMirrorPlugin(registrar: registrar)
    MirrorHostApiSetup.setUp(binaryMessenger: registrar.messenger(), api: instance)
  }

  // MARK: Listening

  func start(trustedNames: [String]) throws -> Int64 {
    if let textureId, receiver != nil { return textureId }
    let texture = MirrorTexture()
    let id = textures.register(texture)
    let receiver = MirrorReceiver()
    let trusted = Set(trustedNames)
    receiver.isTrusted = { trusted.contains($0) }
    receiver.onPicture = { [weak self, weak texture] picture in
      texture?.update(picture)
      DispatchQueue.main.async { self?.textures.textureFrameAvailable(id) }
    }
    receiver.onState = { [weak self] state in
      DispatchQueue.main.async {
        guard let self else { return }
        let status = Self.status(state)
        Task { @MainActor in try? await self.flutterApi.onStatus(status: status) }
      }
    }
    do {
      try receiver.start()
    } catch {
      textures.unregisterTexture(id)
      throw PigeonError(
        code: "listen_failed", message: "Could not wait for your Mac: \(error.localizedDescription)", details: nil)
    }
    self.receiver = receiver
    self.texture = texture
    textureId = id
    return id
  }

  func stop() throws {
    receiver?.stop()
    receiver = nil
    if let textureId { textures.unregisterTexture(textureId) }
    textureId = nil
    texture = nil
  }

  func respond(allow: Bool) throws {
    receiver?.respond(allow: allow)
  }

  func status() throws -> MirrorStatus {
    Self.status(receiver?.state ?? .stopped)
  }

  static func status(_ state: MirrorReceiver.State) -> MirrorStatus {
    switch state {
    case .stopped:
      return MirrorStatus(state: .stopped)
    case .listening:
      return MirrorStatus(state: .listening)
    case .pending(let name):
      return MirrorStatus(state: .pending, name: name)
    case .connected(let name, let width, let height, let usb):
      return MirrorStatus(
        state: .connected, name: name, width: Int64(width), height: Int64(height), usb: usb)
    }
  }

  // MARK: Recording

  func startRecording(path: String) throws {
    guard let receiver else { throw PigeonError(code: "not_listening", message: "Mirroring is off.", details: nil) }
    do {
      try receiver.startRecording(to: URL(fileURLWithPath: path))
    } catch {
      throw PigeonError(code: "record_failed", message: error.localizedDescription, details: nil)
    }
  }

  func stopRecording() async throws -> MirrorRecording {
    guard let receiver else { throw PigeonError(code: "not_listening", message: "Mirroring is off.", details: nil) }
    return try await withCheckedThrowingContinuation { continuation in
      receiver.stopRecording { result in
        switch result {
        case .success(let info):
          continuation.resume(
            returning: MirrorRecording(path: info.url.path, duration: info.duration, startOffset: info.startOffset))
        case .failure(let error):
          continuation.resume(
            throwing: PigeonError(code: "record_failed", message: error.localizedDescription, details: nil))
        }
      }
    }
  }

  func recordedSeconds() throws -> Double {
    receiver?.recordedSeconds ?? 0
  }
}

/// Hands the latest decoded picture to Flutter.
final class MirrorTexture: NSObject, FlutterTexture {
  private let lock = NSLock()
  private var latest: CVPixelBuffer?

  func update(_ picture: CVPixelBuffer) {
    lock.lock()
    latest = picture
    lock.unlock()
  }

  func copyPixelBuffer() -> Unmanaged<CVPixelBuffer>? {
    lock.lock()
    defer { lock.unlock() }
    guard let latest else { return nil }
    return Unmanaged.passRetained(latest)
  }
}
