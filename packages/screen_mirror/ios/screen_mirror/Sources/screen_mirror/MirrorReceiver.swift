// Listens for the Mac helper, shows its screen and records it. Platform-neutral (Network,
// CoreMedia, VideoToolbox, AVFoundation), so the macOS test harness runs the same code.

import CoreMedia
import CoreVideo
import Foundation
import Network

struct MirrorRecordingInfo {
  let url: URL
  /// Length of the file in seconds.
  let duration: Double
  /// Seconds from `startRecording` to the file's first frame.
  let startOffset: Double
}

enum MirrorReceiverError: LocalizedError {
  case notConnected
  case alreadyRecording
  case notRecording

  var errorDescription: String? {
    switch self {
    case .notConnected: return "Your Mac is not connected."
    case .alreadyRecording: return "The screen is already being recorded."
    case .notRecording: return "The screen is not being recorded."
    }
  }
}

final class MirrorReceiver {
  enum State: Equatable {
    case stopped
    case listening
    /// A Mac said hello and waits for `respond(allow:)`.
    case pending(name: String)
    case connected(name: String, width: Int, height: Int, usb: Bool)
  }

  /// State changes, on the receiver's queue.
  var onState: ((State) -> Void)?
  /// Each decoded picture of the screen, on a VideoToolbox queue.
  var onPicture: ((CVPixelBuffer) -> Void)?
  /// Whether a Mac with this name may connect without asking.
  var isTrusted: ((String) -> Bool)?

  private let queue = DispatchQueue(label: "rv24.mirror.receiver")
  private let requestedPort: UInt16
  private let advertise: Bool
  private var listener: NWListener?
  private var connection: NWConnection?
  private var parser = MirrorWire.Parser()
  private var lastReceived = 0.0
  private var hello: MirrorWire.Hello?
  private var accepted = false
  private var usb = false
  private var format: CMVideoFormatDescription?
  private var wireFormat: MirrorWire.Format?
  /// Macs declined since `start`: they are turned away without asking again.
  private var declined: Set<String> = []
  private let decoder = MirrorDecoder()
  private var waitingForKeyframe = true
  /// Host time minus the Mac's capture time, tracked at its smallest (capture plus the fastest
  /// delivery seen), so frames keep their capture spacing.
  private var clockOffset: Double?
  private var lastPTS = -Double.infinity
  private var recorder: MirrorRecorder?
  private var recordingURL: URL?
  private var recordingStart = 0.0
  private(set) var state: State = .stopped {
    didSet { if state != oldValue { onState?(state) } }
  }

  init(port: UInt16 = MirrorWire.port, advertise: Bool = true) {
    requestedPort = port
    self.advertise = advertise
    decoder.onPicture = { [weak self] picture in self?.onPicture?(picture) }
  }

  /// The port actually listened on (useful when created with port 0).
  var port: UInt16? { queue.sync { listener?.port?.rawValue } }

  // MARK: Listening

  func start() throws {
    try queue.sync {
      guard listener == nil else { return }
      declined = []
      try startListener()
      state = .listening
    }
  }

  func stop() {
    queue.sync {
      recorder?.cancel()
      recorder = nil
      recordingURL = nil
      dropConnection(sayBye: true)
      listener?.cancel()
      listener = nil
      state = .stopped
    }
  }

  private func startListener() throws {
    let parameters = NWParameters.tcp
    parameters.allowLocalEndpointReuse = true
    let port = requestedPort == 0 ? NWEndpoint.Port.any : NWEndpoint.Port(rawValue: requestedPort)!
    let listener = try NWListener(using: parameters, on: port)
    if advertise { listener.service = NWListener.Service(type: MirrorWire.bonjourType) }
    listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
    listener.stateUpdateHandler = { [weak self, weak listener] newState in
      guard let self, case .failed = newState, let listener, listener === self.listener else { return }
      // For example the network changed: listen again shortly.
      listener.cancel()
      self.listener = nil
      self.queue.asyncAfter(deadline: .now() + 1) { [weak self] in
        guard let self, self.state != .stopped, self.listener == nil else { return }
        try? self.startListener()
      }
    }
    self.listener = listener
    listener.start(queue: queue)
  }

  /// Answers the pending connection's request.
  func respond(allow: Bool) {
    queue.async { [self] in
      guard case .pending = state, connection != nil else { return }
      if allow {
        accepted = true
        enterConnected()
        requestKeyframe()
      } else {
        if let name = hello?.name { declined.insert(name) }
        dropConnection(sayBye: true)
      }
    }
  }

  // MARK: Connections

  private func accept(_ newConnection: NWConnection) {
    // One Mac at a time. A new connection replaces the current one only if that one went quiet
    // (for example the Mac helper was restarted).
    if connection != nil, MirrorMedia.hostNow() - lastReceived < 3 {
      newConnection.cancel()
      return
    }
    dropConnection(sayBye: false)
    connection = newConnection
    parser = MirrorWire.Parser()
    hello = nil
    accepted = false
    waitingForKeyframe = true
    clockOffset = nil
    lastReceived = MirrorMedia.hostNow()
    usb = Self.isLoopback(newConnection.endpoint)
    newConnection.stateUpdateHandler = { [weak self, weak newConnection] newState in
      guard let self, let newConnection else { return }
      switch newState {
      case .ready:
        self.receive(on: newConnection)
      case .failed, .cancelled:
        if newConnection === self.connection { self.dropConnection(sayBye: false) }
      default:
        break
      }
    }
    newConnection.start(queue: queue)
  }

  /// Connections through the USB tunnel arrive from the phone's loopback address.
  static func isLoopback(_ endpoint: NWEndpoint) -> Bool {
    guard case .hostPort(let host, _) = endpoint else { return false }
    switch host {
    case .ipv4(let address): return address.isLoopback
    case .ipv6(let address): return address.isLoopback
    case .name(let name, _): return name == "localhost"
    @unknown default: return false
    }
  }

  private func receive(on connection: NWConnection) {
    connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 18) {
      [weak self, weak connection] data, _, isComplete, error in
      guard let self, let connection, connection === self.connection else { return }
      if let data, !data.isEmpty {
        self.lastReceived = MirrorMedia.hostNow()
        do {
          for message in try self.parser.append(data) { self.handle(message) }
        } catch {
          self.dropConnection(sayBye: false)
          return
        }
      }
      if isComplete || error != nil {
        self.dropConnection(sayBye: false)
      } else if connection === self.connection {
        self.receive(on: connection)
      }
    }
  }

  private func handle(_ message: MirrorWire.Message) {
    switch message {
    case .hello(let newHello):
      hello = newHello
      if declined.contains(newHello.name) {
        dropConnection(sayBye: true)
        return
      }
      if accepted || (isTrusted?(newHello.name) ?? false) {
        accepted = true
        enterConnected()
      } else {
        state = .pending(name: newHello.name)
      }
    case .format(let newFormat):
      // The Mac repeats the format before every keyframe; only a new one matters.
      guard newFormat != wireFormat, let description = try? MirrorMedia.formatDescription(newFormat) else {
        return
      }
      wireFormat = newFormat
      format = description
      waitingForKeyframe = true
    case .frame(let frame):
      handle(frame)
    case .bye:
      dropConnection(sayBye: false)
    case .keyframeRequest:
      break
    }
  }

  private func handle(_ frame: MirrorWire.Frame) {
    guard accepted, let format else { return }
    if waitingForKeyframe {
      guard frame.keyframe else { return }
      waitingForKeyframe = false
    }
    let pts = hostTime(forMacMicros: frame.timeMicros)
    guard
      let sample = try? MirrorMedia.sampleBuffer(
        avcc: frame.avcc, format: format, pts: CMTime(seconds: pts, preferredTimescale: 1_000_000),
        keyframe: frame.keyframe)
    else { return }
    decoder.decode(sample)
    recorder?.append(sample, keyframe: frame.keyframe)
  }

  /// Maps the Mac's capture time onto the host clock. The offset only shrinks (a faster delivery
  /// shows the old one included delay), except after a stall of over a second, when it re-anchors.
  private func hostTime(forMacMicros micros: UInt64) -> Double {
    let mac = Double(micros) / 1_000_000
    let now = MirrorMedia.hostNow()
    var mapped: Double
    if let offset = clockOffset {
      mapped = mac + offset
      if now < mapped || now - mapped > 1 {
        clockOffset = now - mac
        mapped = now
      }
    } else {
      clockOffset = now - mac
      mapped = now
    }
    // Keep timestamps increasing even when the offset tightens.
    mapped = max(mapped, lastPTS + 0.001)
    lastPTS = mapped
    return mapped
  }

  private func enterConnected() {
    guard let hello else { return }
    state = .connected(name: hello.name, width: hello.width, height: hello.height, usb: usb)
  }

  private func requestKeyframe() {
    connection?.send(content: MirrorWire.encode(.keyframeRequest), completion: .idempotent)
  }

  private func dropConnection(sayBye: Bool) {
    guard let current = connection else { return }
    if sayBye { current.send(content: MirrorWire.encode(.bye), completion: .idempotent) }
    connection = nil
    current.cancel()
    decoder.reset()
    hello = nil
    accepted = false
    // The format stays: a recording keeps going and picks up again when the Mac reconnects with
    // the same format.
    if listener != nil { state = .listening }
  }

  // MARK: Recording

  /// Starts writing the screen to `url`. The file begins with the next keyframe, which the Mac is
  /// asked for right away.
  func startRecording(to url: URL) throws {
    try queue.sync {
      guard recorder == nil, recordingURL == nil else { throw MirrorReceiverError.alreadyRecording }
      guard accepted, let format else { throw MirrorReceiverError.notConnected }
      recorder = try MirrorRecorder(url: url, format: format)
      recordingURL = url
      recordingStart = MirrorMedia.hostNow()
      waitingForKeyframe = true
      requestKeyframe()
    }
  }

  /// Seconds of screen recorded so far (the clock keeps running while the screen is still).
  var recordedSeconds: Double {
    queue.sync {
      guard let first = recorder?.firstPTS else { return 0 }
      return max(0, MirrorMedia.hostNow() - CMTimeGetSeconds(first))
    }
  }

  func stopRecording(completion: @escaping (Result<MirrorRecordingInfo, Error>) -> Void) {
    queue.async { [self] in
      guard let recorder, let url = recordingURL else {
        completion(.failure(MirrorReceiverError.notRecording))
        return
      }
      self.recorder = nil
      recordingURL = nil
      let start = recordingStart
      let first = recorder.firstPTS.map { CMTimeGetSeconds($0) }
      recorder.finish(atHostSeconds: MirrorMedia.hostNow()) { result in
        completion(
          result.map { duration in
            MirrorRecordingInfo(url: url, duration: duration, startOffset: max(0, (first ?? start) - start))
          })
      }
    }
  }
}
