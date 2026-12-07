// Reaches a port on a USB-connected iPhone through usbmuxd, the macOS service Xcode and Finder use
// to talk to iPhones over the cable. After a successful Connect, the socket is a plain byte
// stream to that port on the phone.

import Foundation

enum UsbMuxError: LocalizedError {
  case socket(String)
  case protocolError(String)
  case refused(Int)

  var errorDescription: String? {
    switch self {
    case .socket(let message): return "usbmuxd: \(message)"
    case .protocolError(let message): return "usbmuxd: \(message)"
    case .refused(let code): return "usbmuxd refused the connection (\(code))"
    }
  }
}

enum UsbMux {
  struct Device {
    let id: Int
    let serial: String
  }

  static let socketPath = "/var/run/usbmuxd"

  /// iPhones connected by cable.
  static func devices() throws -> [Device] {
    let fd = try openSocket()
    defer { close(fd) }
    let reply = try exchange(fd, ["MessageType": "ListDevices"])
    let list = reply["DeviceList"] as? [[String: Any]] ?? []
    return list.compactMap { entry in
      guard let properties = entry["Properties"] as? [String: Any],
        properties["ConnectionType"] as? String == "USB",
        let id = (entry["DeviceID"] as? Int) ?? (properties["DeviceID"] as? Int)
      else { return nil }
      return Device(id: id, serial: properties["SerialNumber"] as? String ?? "")
    }
  }

  /// Opens a byte stream to `port` on the device. The caller owns (and closes) the descriptor.
  static func connect(deviceID: Int, port: UInt16) throws -> Int32 {
    let fd = try openSocket()
    do {
      // usbmuxd wants the port in network byte order inside the integer.
      let networkPort = Int((port & 0xff) << 8 | (port >> 8))
      let reply = try exchange(fd, ["MessageType": "Connect", "DeviceID": deviceID, "PortNumber": networkPort])
      let code = reply["Number"] as? Int ?? -1
      guard code == 0 else { throw UsbMuxError.refused(code) }
      return fd
    } catch {
      close(fd)
      throw error
    }
  }

  private static func openSocket() throws -> Int32 {
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { throw UsbMuxError.socket("cannot create a socket") }
    var noSigPipe: Int32 = 1
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    let path = Array(socketPath.utf8CString)
    withUnsafeMutableBytes(of: &address.sun_path) { raw in
      for (i, byte) in path.enumerated() where i < raw.count { raw[i] = UInt8(bitPattern: byte) }
    }
    let result = withUnsafePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
      }
    }
    guard result == 0 else {
      close(fd)
      throw UsbMuxError.socket("cannot reach \(socketPath)")
    }
    return fd
  }

  /// Sends one plist request and reads one plist reply.
  private static func exchange(_ fd: Int32, _ request: [String: Any]) throws -> [String: Any] {
    var message = request
    message["ClientVersionString"] = "rv24-mirror"
    message["ProgName"] = "rv24-mirror"
    let body = try PropertyListSerialization.data(fromPropertyList: message, format: .xml, options: 0)
    var packet = Data()
    // Header: length, version 1, message type 8 (plist), tag; little-endian.
    for value in [UInt32(16 + body.count), 1, 8, 1] {
      withUnsafeBytes(of: value.littleEndian) { packet.append(contentsOf: $0) }
    }
    packet.append(body)
    try writeAll(fd, packet)
    let header = try readExactly(fd, 16)
    let length = Int(header.withUnsafeBytes { $0.load(as: UInt32.self) }.littleEndian)
    guard length >= 16, length < 1 << 20 else { throw UsbMuxError.protocolError("bad reply length") }
    let reply = try readExactly(fd, length - 16)
    guard let plist = try PropertyListSerialization.propertyList(from: reply, format: nil) as? [String: Any] else {
      throw UsbMuxError.protocolError("reply is not a dictionary")
    }
    return plist
  }

  static func writeAll(_ fd: Int32, _ data: Data) throws {
    try data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
      var offset = 0
      while offset < raw.count {
        let n = write(fd, raw.baseAddress! + offset, raw.count - offset)
        if n < 0 {
          if errno == EINTR { continue }
          throw UsbMuxError.socket("write failed (\(errno))")
        }
        offset += n
      }
    }
  }

  static func readExactly(_ fd: Int32, _ count: Int) throws -> Data {
    var data = Data(count: count)
    var offset = 0
    try data.withUnsafeMutableBytes { (raw: UnsafeMutableRawBufferPointer) in
      while offset < count {
        let n = read(fd, raw.baseAddress! + offset, count - offset)
        if n < 0, errno == EINTR { continue }
        guard n > 0 else { throw UsbMuxError.socket("connection closed") }
        offset += n
      }
    }
    return data
  }
}
