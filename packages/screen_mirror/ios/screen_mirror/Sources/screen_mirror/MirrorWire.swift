// The screen-mirroring wire format, shared by the Mac helper (mirror/) and the iPhone receiver.
//
// A TCP stream of messages: [u32 big-endian length][u8 kind][payload], where the length counts the
// kind byte and the payload. The Mac sends hello, format and frames; the iPhone may send
// keyframeRequest back (for example when it starts recording, so the file starts on a keyframe).

import Foundation

enum MirrorWire {
  /// The port the iPhone listens on, over Wi-Fi and through the USB tunnel.
  static let port: UInt16 = 47024
  /// The Bonjour service the iPhone advertises while the mirror studio is open.
  static let bonjourType = "_rv24mirror._tcp"
  static let version = 1
  /// Largest accepted message. A 1080p keyframe is a few hundred kilobytes.
  static let maxMessage = 8 * 1024 * 1024

  enum Kind: UInt8 {
    case hello = 1
    case format = 2
    case frame = 3
    case bye = 4
    case keyframeRequest = 5
  }

  struct Hello: Codable, Equatable {
    var name: String
    var width: Int
    var height: Int
    var version: Int = MirrorWire.version
  }

  /// H.264 parameter sets for the frames that follow.
  struct Format: Equatable {
    var sps: Data
    var pps: Data
  }

  struct Frame: Equatable {
    /// When the Mac captured the frame, in microseconds on the Mac's clock.
    var timeMicros: UInt64
    var keyframe: Bool
    /// NAL units, each preceded by its 4-byte big-endian length (AVCC).
    var avcc: Data
  }

  enum Message: Equatable {
    case hello(Hello)
    case format(Format)
    case frame(Frame)
    case bye
    case keyframeRequest
  }

  enum WireError: Error, Equatable {
    case tooLarge(Int)
    case unknownKind(UInt8)
    case malformed(String)
  }

  // MARK: Encoding

  static func encode(_ message: Message) -> Data {
    var payload = Data()
    let kind: Kind
    switch message {
    case .hello(let hello):
      kind = .hello
      payload = (try? JSONEncoder().encode(hello)) ?? Data()
    case .format(let format):
      kind = .format
      payload.appendUInt16(UInt16(format.sps.count))
      payload.append(format.sps)
      payload.appendUInt16(UInt16(format.pps.count))
      payload.append(format.pps)
    case .frame(let frame):
      kind = .frame
      payload.appendUInt64(frame.timeMicros)
      payload.append(frame.keyframe ? 1 : 0)
      payload.append(frame.avcc)
    case .bye:
      kind = .bye
    case .keyframeRequest:
      kind = .keyframeRequest
    }
    var out = Data(capacity: payload.count + 5)
    out.appendUInt32(UInt32(payload.count + 1))
    out.append(kind.rawValue)
    out.append(payload)
    return out
  }

  // MARK: Decoding

  /// Splits a byte stream into messages. Feed it whatever the socket delivers; it keeps partial
  /// messages until the rest arrives and throws on anything malformed, after which the connection
  /// should be dropped.
  struct Parser {
    private var buffer = Data()

    init() {}

    mutating func append(_ data: Data) throws -> [Message] {
      buffer.append(data)
      var messages: [Message] = []
      while buffer.count >= 4 {
        let start = buffer.startIndex
        let length = Int(buffer.readUInt32(at: start))
        guard length >= 1 else { throw WireError.malformed("empty message") }
        guard length <= MirrorWire.maxMessage else { throw WireError.tooLarge(length) }
        guard buffer.count >= 4 + length else { break }
        let kindByte = buffer[start + 4]
        let payload = buffer.subdata(in: (start + 5)..<(start + 4 + length))
        buffer.removeSubrange(start..<(start + 4 + length))
        messages.append(try MirrorWire.decode(kindByte: kindByte, payload: payload))
      }
      // Keep the buffer's indices starting at zero.
      buffer = Data(buffer)
      return messages
    }
  }

  static func decode(kindByte: UInt8, payload: Data) throws -> Message {
    guard let kind = Kind(rawValue: kindByte) else { throw WireError.unknownKind(kindByte) }
    let p = Data(payload)
    switch kind {
    case .hello:
      guard let hello = try? JSONDecoder().decode(Hello.self, from: p) else {
        throw WireError.malformed("hello is not valid JSON")
      }
      guard hello.width > 0, hello.height > 0, hello.width <= 16384, hello.height <= 16384 else {
        throw WireError.malformed("hello has an impossible size")
      }
      return .hello(hello)
    case .format:
      guard p.count >= 2 else { throw WireError.malformed("format too short") }
      let spsLength = Int(p.readUInt16(at: 0))
      guard p.count >= 2 + spsLength + 2 else { throw WireError.malformed("format: SPS cut off") }
      let sps = p.subdata(in: 2..<(2 + spsLength))
      let ppsLength = Int(p.readUInt16(at: 2 + spsLength))
      guard p.count == 4 + spsLength + ppsLength else { throw WireError.malformed("format: PPS cut off") }
      let pps = p.subdata(in: (4 + spsLength)..<(4 + spsLength + ppsLength))
      guard !sps.isEmpty, !pps.isEmpty else { throw WireError.malformed("format: empty parameter set") }
      return .format(Format(sps: sps, pps: pps))
    case .frame:
      guard p.count > 9 else { throw WireError.malformed("frame too short") }
      let time = p.readUInt64(at: 0)
      let avcc = p.subdata(in: 9..<p.count)
      guard MirrorWire.isValidAVCC(avcc) else { throw WireError.malformed("frame: bad NAL lengths") }
      return .frame(Frame(timeMicros: time, keyframe: p[8] != 0, avcc: avcc))
    case .bye:
      return .bye
    case .keyframeRequest:
      return .keyframeRequest
    }
  }

  /// True if `data` is a whole number of 4-byte-length-prefixed NAL units.
  static func isValidAVCC(_ data: Data) -> Bool {
    let d = Data(data)
    var offset = 0
    while offset < d.count {
      guard offset + 4 <= d.count else { return false }
      let length = Int(d.readUInt32(at: offset))
      guard length > 0, offset + 4 + length <= d.count else { return false }
      offset += 4 + length
    }
    return offset == d.count && offset > 0
  }
}

extension Data {
  mutating func appendUInt16(_ v: UInt16) { append(contentsOf: [UInt8(v >> 8), UInt8(v & 0xff)]) }

  mutating func appendUInt32(_ v: UInt32) {
    append(contentsOf: [UInt8(v >> 24), UInt8((v >> 16) & 0xff), UInt8((v >> 8) & 0xff), UInt8(v & 0xff)])
  }

  mutating func appendUInt64(_ v: UInt64) {
    appendUInt32(UInt32(v >> 32))
    appendUInt32(UInt32(v & 0xffff_ffff))
  }

  /// Big-endian reads at an absolute index.
  func readUInt16(at i: Index) -> UInt16 { UInt16(self[i]) << 8 | UInt16(self[i + 1]) }

  func readUInt32(at i: Index) -> UInt32 {
    UInt32(self[i]) << 24 | UInt32(self[i + 1]) << 16 | UInt32(self[i + 2]) << 8 | UInt32(self[i + 3])
  }

  func readUInt64(at i: Index) -> UInt64 { UInt64(readUInt32(at: i)) << 32 | UInt64(readUInt32(at: i + 4)) }
}
