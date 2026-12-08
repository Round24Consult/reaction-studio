// Keeps a connection to the iPhone app (USB first, then Wi-Fi) and streams the encoded screen to
// it, reconnecting whenever the app goes away.

import Foundation

final class Sender {
  private let hello: MirrorWire.Hello
  private let encoder: H264Encoder
  private let capture: ScreenCapture
  private let queue = DispatchQueue(label: "rv24.mirror.sender")
  private var transport: MirrorTransport?
  private var droppingUntilKeyframe = false
  private var saidWaiting = false
  /// Frames waiting to go out beyond this many bytes (about 3 s at 8 Mbit/s) are dropped until
  /// the next keyframe, so a slow link catches up instead of falling behind.
  private let backlogLimit = 3_000_000

  init(hello: MirrorWire.Hello, encoder: H264Encoder, capture: ScreenCapture) {
    self.hello = hello
    self.encoder = encoder
    self.capture = capture
    encoder.onFrame = { [weak self] format, frame in self?.queue.async { self?.send(format, frame) } }
  }

  func run() {
    queue.async { self.attempt() }
  }

  private func attempt() {
    if let usb = connectUSB() {
      use(usb)
      return
    }
    ConnectionTransport.find(timeout: 2.5) { [weak self] wifi in
      guard let self else { return }
      self.queue.async {
        if let wifi {
          self.use(wifi)
        } else {
          if !self.saidWaiting {
            self.saidWaiting = true
            log("Waiting for the iPhone. In RV24, tap New reaction > Mirror your computer screen.")
            log("Connect the iPhone by cable, or use the same Wi-Fi as this Mac.")
            status("Waiting for the iPhone")
          }
          self.queue.asyncAfter(deadline: .now() + 1.5) { self.attempt() }
        }
      }
    }
  }

  private func connectUSB() -> MirrorTransport? {
    guard let devices = try? UsbMux.devices() else { return nil }
    for device in devices {
      // Refused means the app isn't listening on that phone (the mirror screen is not open).
      if let fd = try? UsbMux.connect(deviceID: device.id, port: MirrorWire.port) {
        return SocketTransport(fd: fd)
      }
    }
    return nil
  }

  private func use(_ newTransport: MirrorTransport) {
    transport = newTransport
    saidWaiting = false
    droppingUntilKeyframe = false
    newTransport.onMessage = { [weak self, weak newTransport] message in
      guard let self else { return }
      switch message {
      case .keyframeRequest:
        self.encoder.requestKeyframe()
        self.capture.repeatLastPicture()
      case .bye:
        newTransport?.close()
      default:
        break
      }
    }
    newTransport.onClose = { [weak self, weak newTransport] in
      guard let self else { return }
      self.queue.async {
        guard let newTransport, self.transport === newTransport else { return }
        self.transport = nil
        log("Disconnected from the iPhone.")
        status("Disconnected from the iPhone")
        self.queue.asyncAfter(deadline: .now() + 1) { self.attempt() }
      }
    }
    newTransport.start()
    newTransport.send(MirrorWire.encode(.hello(hello)))
    encoder.requestKeyframe()
    capture.repeatLastPicture()
    let who = newTransport.peerName.map { "\"\($0)\"" } ?? "the iPhone"
    log("Connected to \(who) over \(newTransport.link). If the phone asks, tap Allow.")
    status("Connected to \(who) over \(newTransport.link)")
  }

  private func send(_ format: MirrorWire.Format?, _ frame: MirrorWire.Frame) {
    guard let transport else { return }
    if frame.keyframe {
      droppingUntilKeyframe = false
    } else if droppingUntilKeyframe {
      return
    } else if transport.pendingBytes > backlogLimit {
      droppingUntilKeyframe = true
      encoder.requestKeyframe()
      return
    }
    // The parameter sets go before every keyframe, so the phone can start from any of them.
    if frame.keyframe, let format { transport.send(MirrorWire.encode(.format(format))) }
    transport.send(MirrorWire.encode(.frame(frame)))
  }
}

func log(_ message: String) {
  let time = DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .medium)
  print("[\(time)] \(message)")
  fflush(stdout)
}
