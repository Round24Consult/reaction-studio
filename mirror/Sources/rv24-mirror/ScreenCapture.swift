// Captures a display or one window with ScreenCaptureKit. ScreenCaptureKit only delivers a frame
// when something on screen changes, so the last picture is sent again when the screen stays still
// (the iPhone then keeps a steady stream, and a requested keyframe comes at once).

import AppKit
import CoreMedia
import CoreVideo
import Foundation
import ScreenCaptureKit

enum CaptureError: LocalizedError {
  case noPermission
  case noDisplay(Int, available: Int)
  case noWindow(String, available: [String])

  var errorDescription: String? {
    switch self {
    case .noPermission:
      return """
        macOS has not allowed RV24 Mirror to record the screen yet.
        Open System Settings > Privacy & Security > Screen & System Audio Recording, turn on \
        RV24 Mirror, then run it again. (If you started the rv24-mirror binary directly, turn on your \
        terminal app instead.)
        """
    case .noDisplay(let n, let available):
      return "There is no display \(n). This Mac has \(available)."
    case .noWindow(let name, let available):
      let list = available.prefix(15).map { "  - \($0)" }.joined(separator: "\n")
      return "No window matches \"\(name)\". Windows on screen:\n\(list)"
    }
  }
}

final class ScreenCapture: NSObject, SCStreamOutput, SCStreamDelegate {
  /// Each picture and its capture time (microseconds, host clock). Called on the capture queue.
  var onPicture: ((CVPixelBuffer, UInt64) -> Void)?
  var onStop: ((Error?) -> Void)?

  private let queue = DispatchQueue(label: "rv24.mirror.capture")
  private var stream: SCStream?
  private var lastPicture: CVPixelBuffer?
  private var lastSent = 0.0
  private var timer: DispatchSourceTimer?

  struct Target {
    let width: Int
    let height: Int
    let description: String
  }

  /// Starts capturing `window` (an app name or window title) or display `display` (1-based).
  func start(window: String?, display: Int, maxSide: Int, fps: Int) async throws -> Target {
    if !CGPreflightScreenCaptureAccess() {
      _ = CGRequestScreenCaptureAccess()
    }
    let content: SCShareableContent
    do {
      content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
    } catch {
      throw CaptureError.noPermission
    }
    let filter: SCContentFilter
    let points: CGSize
    let scale: CGFloat
    let description: String
    if let window {
      let candidates = content.windows.filter { $0.frame.width >= 200 && $0.frame.height >= 150 && $0.isOnScreen }
      let needle = window.lowercased()
      guard
        let match = candidates.first(where: {
          ($0.owningApplication?.applicationName.lowercased().contains(needle) ?? false)
            || ($0.title?.lowercased().contains(needle) ?? false)
        })
      else {
        throw CaptureError.noWindow(
          window,
          available: candidates.map { "\($0.owningApplication?.applicationName ?? "?"): \($0.title ?? "")" })
      }
      filter = SCContentFilter(desktopIndependentWindow: match)
      points = match.frame.size
      scale = Self.scale(at: match.frame.origin)
      description = "the \(match.owningApplication?.applicationName ?? "") window"
    } else {
      let displays = content.displays
      guard display >= 1, display <= displays.count else {
        throw CaptureError.noDisplay(display, available: displays.count)
      }
      let target = displays[display - 1]
      filter = SCContentFilter(display: target, excludingWindows: [])
      points = CGSize(width: target.width, height: target.height)
      scale = Self.scale(for: target.displayID)
      description = displays.count > 1 ? "display \(display)" : "the screen"
    }
    let (width, height) = Self.outputSize(points: points, scale: scale, maxSide: maxSide)
    let configuration = SCStreamConfiguration()
    configuration.width = width
    configuration.height = height
    configuration.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(fps))
    configuration.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
    configuration.showsCursor = true
    configuration.queueDepth = 5
    let stream = SCStream(filter: filter, configuration: configuration, delegate: self)
    try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
    try await stream.startCapture()
    self.stream = stream
    startRepeating(fps: fps)
    return Target(width: width, height: height, description: description)
  }

  func stop() {
    timer?.cancel()
    timer = nil
    stream?.stopCapture { _ in }
    stream = nil
  }

  /// Sends the last picture again now (for a requested keyframe while the screen is still).
  func repeatLastPicture() {
    queue.async { [self] in
      if let lastPicture { emit(lastPicture) }
    }
  }

  /// Even sizes, the long side at most `maxSide` pixels.
  static func outputSize(points: CGSize, scale: CGFloat, maxSide: Int) -> (Int, Int) {
    var width = points.width * scale
    var height = points.height * scale
    let longSide = max(width, height)
    if longSide > CGFloat(maxSide) {
      width *= CGFloat(maxSide) / longSide
      height *= CGFloat(maxSide) / longSide
    }
    func even(_ v: CGFloat) -> Int { max(2, Int(v.rounded()) & ~1) }
    return (even(width), even(height))
  }

  private static func scale(for displayID: CGDirectDisplayID) -> CGFloat {
    NSScreen.screens.first {
      ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == displayID
    }?.backingScaleFactor ?? 2
  }

  private static func scale(at point: CGPoint) -> CGFloat {
    NSScreen.screens.first { $0.frame.contains(point) }?.backingScaleFactor ?? 2
  }

  // MARK: SCStreamOutput

  func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
    guard type == .screen, sample.isValid, let picture = CMSampleBufferGetImageBuffer(sample) else { return }
    // Idle and blank frames carry a status other than complete.
    if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
      as? [[SCStreamFrameInfo: Any]],
      let raw = attachments.first?[.status] as? Int,
      let status = SCFrameStatus(rawValue: raw), status != .complete
    {
      return
    }
    lastPicture = picture
    emit(picture)
  }

  func stream(_ stream: SCStream, didStopWithError error: Error) {
    onStop?(error)
  }

  private func emit(_ picture: CVPixelBuffer) {
    let now = Self.nowMicros()
    lastSent = Double(now) / 1_000_000
    onPicture?(picture, now)
  }

  /// While the screen is still, send the last picture again every half second.
  private func startRepeating(fps: Int) {
    let timer = DispatchSource.makeTimerSource(queue: queue)
    timer.schedule(deadline: .now() + 0.5, repeating: 0.25)
    timer.setEventHandler { [weak self] in
      guard let self, let picture = self.lastPicture else { return }
      if Double(Self.nowMicros()) / 1_000_000 - self.lastSent >= 0.5 { self.emit(picture) }
    }
    timer.resume()
    self.timer = timer
  }

  static func nowMicros() -> UInt64 {
    UInt64(CMTimeGetSeconds(CMClockGetTime(CMClockGetHostTimeClock())) * 1_000_000)
  }
}
