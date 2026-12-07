// End-to-end test of screen mirroring on macOS: the Mac helper's encoder sends a test pattern over
// a loopback TCP connection to the iPhone's receiver, which shows and records it. Built and run by
// run_tests.py together with MirrorWire.swift, the receiver files and H264Encoder.swift.
//
// Usage: mirror-harness <output.mp4>

import CoreMedia
import CoreVideo
import Foundation
import Network

var failures = 0

func check(_ condition: Bool, _ message: String) {
  print("\(condition ? "ok  " : "FAIL") \(message)")
  if !condition { failures += 1 }
}

func waitUntil(_ timeout: TimeInterval, _ condition: () -> Bool) -> Bool {
  let end = Date().addingTimeInterval(timeout)
  while Date() < end {
    if condition() { return true }
    usleep(10_000)
  }
  return condition()
}

final class Locked<T> {
  private let lock = NSLock()
  private var value: T
  init(_ value: T) { self.value = value }
  func get() -> T {
    lock.lock()
    defer { lock.unlock() }
    return value
  }
  func update(_ change: (inout T) -> Void) {
    lock.lock()
    change(&value)
    lock.unlock()
  }
}

func hostMicros() -> UInt64 {
  UInt64(CMTimeGetSeconds(CMClockGetTime(CMClockGetHostTimeClock())) * 1_000_000)
}

// MARK: Wire format

func wireTests() {
  let hello = MirrorWire.Message.hello(.init(name: "Test Mac", width: 1280, height: 800))
  let format = MirrorWire.Message.format(.init(sps: Data([0x67, 1, 2, 3]), pps: Data([0x68, 4, 5])))
  let frame = MirrorWire.Message.frame(
    .init(timeMicros: 123_456_789_012, keyframe: true, avcc: Data([0, 0, 0, 3, 0x65, 1, 2, 0, 0, 0, 1, 0x41])))
  let messages = [hello, format, frame, .bye, .keyframeRequest]
  var stream = Data()
  messages.forEach { stream.append(MirrorWire.encode($0)) }
  var parser = MirrorWire.Parser()
  var received: [MirrorWire.Message] = []
  for byte in stream { received += (try? parser.append(Data([byte]))) ?? [] }
  check(received == messages, "every message survives byte-by-byte delivery")

  func rejected(_ bytes: Data) -> Bool {
    var p = MirrorWire.Parser()
    return (try? p.append(bytes)) == nil
  }
  func message(kind: UInt8, payload: Data) -> Data {
    var d = Data()
    d.appendUInt32(UInt32(payload.count + 1))
    d.append(kind)
    d.append(payload)
    return d
  }
  var huge = Data()
  huge.appendUInt32(UInt32(MirrorWire.maxMessage + 1))
  huge.append(3)
  check(rejected(huge), "a message over 8 MB is rejected before it is buffered")
  check(rejected(message(kind: 99, payload: Data())), "an unknown message kind is rejected")
  var badFrame = Data()
  badFrame.appendUInt64(1)
  badFrame.append(1)
  badFrame.append(contentsOf: [0, 0, 0, 9, 0x65])
  check(rejected(message(kind: 3, payload: badFrame)), "a frame whose NAL length runs past the end is rejected")
  check(rejected(message(kind: 2, payload: Data([0, 5, 0x67]))), "a cut-off format is rejected")
  check(rejected(message(kind: 1, payload: Data("{\"name\":\"x\",\"width\":0,\"height\":5}".utf8))),
    "a hello with an impossible size is rejected")
  check(rejected(message(kind: 1, payload: Data("not json".utf8))), "a hello that is not JSON is rejected")
}

// MARK: Test pattern

let palette: [(UInt8, UInt8, UInt8)] = [
  (220, 40, 40), (40, 180, 60), (40, 80, 220), (230, 200, 40), (160, 60, 200), (40, 200, 200),
]

func pattern(width: Int, height: Int, color: (UInt8, UInt8, UInt8), frame: Int) -> CVPixelBuffer {
  var buffer: CVPixelBuffer?
  let attributes = [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary
  CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, attributes, &buffer)
  let pixelBuffer = buffer!
  CVPixelBufferLockBaseAddress(pixelBuffer, [])
  let base = CVPixelBufferGetBaseAddress(pixelBuffer)!.assumingMemoryBound(to: UInt8.self)
  let stride = CVPixelBufferGetBytesPerRow(pixelBuffer)
  // A white square moves along the top so consecutive frames differ.
  let squareX = (frame * 12) % (width - 80)
  for y in 0..<height {
    let row = base + y * stride
    for x in 0..<width {
      let inSquare = y < 80 && x >= squareX && x < squareX + 80
      row[x * 4] = inSquare ? 255 : color.2
      row[x * 4 + 1] = inSquare ? 255 : color.1
      row[x * 4 + 2] = inSquare ? 255 : color.0
      row[x * 4 + 3] = 255
    }
  }
  CVPixelBufferUnlockBaseAddress(pixelBuffer, [])
  return pixelBuffer
}

// MARK: Loopback sender

final class TestSender {
  let connection: NWConnection
  private let queue = DispatchQueue(label: "harness.sender")
  private var parser = MirrorWire.Parser()
  let keyframeRequests = Locked(0)
  let closed = Locked(false)
  var onKeyframeRequest: (() -> Void)?

  init(port: UInt16) {
    connection = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
  }

  func start() -> Bool {
    let ready = Locked(false)
    connection.stateUpdateHandler = { [weak self] state in
      switch state {
      case .ready: ready.update { $0 = true }
      case .failed, .cancelled: self?.closed.update { $0 = true }
      default: break
      }
    }
    connection.start(queue: queue)
    guard waitUntil(5, { ready.get() }) else { return false }
    receive()
    return true
  }

  private func receive() {
    connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, done, error in
      guard let self else { return }
      if let data, let messages = try? self.parser.append(data) {
        for message in messages where message == .keyframeRequest {
          self.keyframeRequests.update { $0 += 1 }
          self.onKeyframeRequest?()
        }
      }
      if done || error != nil {
        self.closed.update { $0 = true }
      } else {
        self.receive()
      }
    }
  }

  func send(_ message: MirrorWire.Message) {
    connection.send(content: MirrorWire.encode(message), completion: .idempotent)
  }

  func sendRaw(_ data: Data) {
    connection.send(content: data, completion: .idempotent)
  }
}

func startReceiver(trusted: Bool) -> (MirrorReceiver, UInt16, Locked<[MirrorReceiver.State]>) {
  let receiver = MirrorReceiver(port: 0, advertise: false)
  receiver.isTrusted = { _ in trusted }
  let states = Locked<[MirrorReceiver.State]>([])
  receiver.onState = { state in states.update { $0.append(state) } }
  try! receiver.start()
  var port: UInt16 = 0
  _ = waitUntil(5) {
    port = receiver.port ?? 0
    return port != 0
  }
  return (receiver, port, states)
}

// MARK: End to end

func endToEnd(output: String) {
  let (receiver, port, states) = startReceiver(trusted: true)
  let pictures = Locked(0)
  receiver.onPicture = { _ in pictures.update { $0 += 1 } }
  let sender = TestSender(port: port)
  check(sender.start(), "the Mac side connects to the receiver")
  let encoder = H264Encoder(bitrate: 4_000_000, fps: 30)
  encoder.onFrame = { format, frame in
    if let format { sender.send(.format(format)) }
    sender.send(.frame(frame))
  }
  sender.onKeyframeRequest = { encoder.requestKeyframe() }
  sender.send(.hello(.init(name: "Test Mac", width: 1280, height: 800)))

  let fps = 30
  let start = Date()
  var info: MirrorRecordingInfo?
  var recordingError: Error?
  for i in 0..<(fps * 6) {
    let color = palette[(i / fps) % palette.count]
    encoder.encode(pattern(width: 1280, height: 800, color: color, frame: i), timeMicros: hostMicros())
    if i == fps {
      do {
        try receiver.startRecording(to: URL(fileURLWithPath: output))
      } catch {
        recordingError = error
      }
    }
    if i == fps * 5 {
      let done = Locked(false)
      receiver.stopRecording { result in
        switch result {
        case .success(let value): info = value
        case .failure(let error): recordingError = error
        }
        done.update { $0 = true }
      }
      _ = waitUntil(10) { done.get() }
    }
    let next = start.addingTimeInterval(Double(i + 1) / Double(fps)).timeIntervalSinceNow
    if next > 0 { usleep(UInt32(next * 1_000_000)) }
  }
  check(
    states.get().contains(.connected(name: "Test Mac", width: 1280, height: 800, usb: true)),
    "a trusted Mac connects without asking, and a loopback link counts as USB")
  check(pictures.get() > 120, "the live view decoded \(pictures.get()) of 180 pictures")
  check(sender.keyframeRequests.get() >= 1, "starting a recording asks the Mac for a keyframe")
  check(recordingError == nil, "recording works (\(recordingError?.localizedDescription ?? "no error"))")
  if let info {
    check(abs(info.duration - 4) < 0.35, String(format: "the recording lasts %.2f s (4 s expected)", info.duration))
    check(info.startOffset < 0.3, String(format: "the file starts %.3f s after recording began", info.startOffset))
  } else {
    check(false, "the recording finished")
  }
  receiver.stop()
}

// MARK: Asking, declining and bad input

func approvalAndBadInput() {
  let (receiver, port, states) = startReceiver(trusted: false)
  let first = TestSender(port: port)
  _ = first.start()
  first.send(.hello(.init(name: "Stranger", width: 800, height: 600)))
  check(waitUntil(3) { states.get().contains(.pending(name: "Stranger")) }, "an unknown Mac waits for the user's answer")
  receiver.respond(allow: false)
  check(waitUntil(3) { first.closed.get() }, "declining closes the connection")
  check(waitUntil(3) { receiver.state == .listening }, "after declining the receiver listens again")

  let pendingBefore = states.get().filter { $0 == .pending(name: "Stranger") }.count
  let second = TestSender(port: port)
  _ = second.start()
  second.send(.hello(.init(name: "Stranger", width: 800, height: 600)))
  check(waitUntil(3) { second.closed.get() }, "a declined Mac is turned away")
  check(
    states.get().filter { $0 == .pending(name: "Stranger") }.count == pendingBefore,
    "without asking the user again")

  let third = TestSender(port: port)
  _ = third.start()
  var huge = Data()
  huge.appendUInt32(0xFFFF_FFF0)
  huge.append(3)
  third.sendRaw(huge)
  check(waitUntil(3) { third.closed.get() }, "a malformed message drops the connection")
  receiver.stop()
}

guard CommandLine.arguments.count == 2 else {
  print("usage: mirror-harness <output.mp4>")
  exit(2)
}
wireTests()
approvalAndBadInput()
endToEnd(output: CommandLine.arguments[1])
print(failures == 0 ? "all checks passed" : "\(failures) check(s) failed")
exit(failures == 0 ? 0 : 1)
