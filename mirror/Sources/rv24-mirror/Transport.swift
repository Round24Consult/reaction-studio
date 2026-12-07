// A connection to the iPhone app: the USB tunnel (a socket from usbmuxd) or a Wi-Fi connection
// found through Bonjour. Both carry the same MirrorWire messages.

import Foundation
import Network

protocol MirrorTransport: AnyObject {
  /// "USB" or "Wi-Fi".
  var link: String { get }
  /// The phone's name when known.
  var peerName: String? { get }
  var onMessage: ((MirrorWire.Message) -> Void)? { get set }
  var onClose: (() -> Void)? { get set }
  /// Bytes handed to `send` that are not on the wire yet.
  var pendingBytes: Int { get }
  func start()
  func send(_ data: Data)
  func close()
}

/// The USB tunnel: a connected socket descriptor.
final class SocketTransport: MirrorTransport {
  let link = "USB"
  let peerName: String? = nil
  var onMessage: ((MirrorWire.Message) -> Void)?
  var onClose: (() -> Void)?

  private let fd: Int32
  private let writeQueue = DispatchQueue(label: "rv24.mirror.usb.write")
  private let lock = NSLock()
  private var pending = 0
  private var closed = false

  init(fd: Int32) { self.fd = fd }

  var pendingBytes: Int {
    lock.lock()
    defer { lock.unlock() }
    return pending
  }

  func start() {
    Thread.detachNewThread { [self] in
      var parser = MirrorWire.Parser()
      var buffer = [UInt8](repeating: 0, count: 64 * 1024)
      while true {
        let n = read(fd, &buffer, buffer.count)
        if n < 0, errno == EINTR { continue }
        guard n > 0 else { break }
        guard let messages = try? parser.append(Data(buffer[0..<n])) else { break }
        messages.forEach { onMessage?($0) }
      }
      finish()
    }
  }

  func send(_ data: Data) {
    lock.lock()
    if closed {
      lock.unlock()
      return
    }
    pending += data.count
    lock.unlock()
    writeQueue.async { [self] in
      let ok = (try? UsbMux.writeAll(fd, data)) != nil
      lock.lock()
      pending -= data.count
      lock.unlock()
      if !ok { close() }
    }
  }

  func close() {
    // Wakes the reader, which then calls finish().
    shutdown(fd, SHUT_RDWR)
  }

  private func finish() {
    lock.lock()
    let first = !closed
    closed = true
    lock.unlock()
    guard first else { return }
    writeQueue.async { [fd] in Darwin.close(fd) }
    onClose?()
  }
}

/// A Wi-Fi connection to the phone's Bonjour service.
final class ConnectionTransport: MirrorTransport {
  let link = "Wi-Fi"
  let peerName: String?
  var onMessage: ((MirrorWire.Message) -> Void)?
  var onClose: (() -> Void)?

  private let connection: NWConnection
  private let lock = NSLock()
  private var pending = 0
  private var parser = MirrorWire.Parser()
  private var closed = false

  init(connection: NWConnection, peerName: String?) {
    self.connection = connection
    self.peerName = peerName
  }

  var pendingBytes: Int {
    lock.lock()
    defer { lock.unlock() }
    return pending
  }

  func start() {
    connection.stateUpdateHandler = { [weak self] state in
      switch state {
      case .failed, .cancelled: self?.finish()
      default: break
      }
    }
    receive()
  }

  private func receive() {
    connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, done, error in
      guard let self else { return }
      if let data, !data.isEmpty {
        guard let messages = try? self.parser.append(data) else {
          self.close()
          return
        }
        messages.forEach { self.onMessage?($0) }
      }
      if done || error != nil {
        self.close()
      } else {
        self.receive()
      }
    }
  }

  func send(_ data: Data) {
    lock.lock()
    pending += data.count
    lock.unlock()
    connection.send(content: data, completion: .contentProcessed { [weak self] error in
      guard let self else { return }
      self.lock.lock()
      self.pending -= data.count
      self.lock.unlock()
      if error != nil { self.close() }
    })
  }

  func close() {
    connection.cancel()
  }

  private func finish() {
    lock.lock()
    let first = !closed
    closed = true
    lock.unlock()
    if first { onClose?() }
  }

  /// Finds the phone on the local network and connects, or calls back with nil after `timeout`.
  static func find(timeout: TimeInterval, completion: @escaping (ConnectionTransport?) -> Void) {
    let queue = DispatchQueue(label: "rv24.mirror.browse")
    let browser = NWBrowser(for: .bonjour(type: MirrorWire.bonjourType, domain: nil), using: .tcp)
    var done = false
    func finish(_ transport: ConnectionTransport?) {
      guard !done else { return }
      done = true
      browser.cancel()
      completion(transport)
    }
    browser.browseResultsChangedHandler = { results, _ in
      guard !done, let result = results.first else { return }
      var name: String?
      if case .service(let serviceName, _, _, _) = result.endpoint { name = serviceName }
      let tcp = NWProtocolTCP.Options()
      tcp.noDelay = true
      let connection = NWConnection(to: result.endpoint, using: NWParameters(tls: nil, tcp: tcp))
      connection.stateUpdateHandler = { state in
        switch state {
        case .ready:
          connection.stateUpdateHandler = nil
          finish(ConnectionTransport(connection: connection, peerName: name))
        case .failed, .cancelled:
          finish(nil)
        default:
          break
        }
      }
      // The same queue as the browser, so `done` is only touched there.
      connection.start(queue: queue)
    }
    browser.start(queue: queue)
    queue.asyncAfter(deadline: .now() + timeout) { finish(nil) }
  }
}
