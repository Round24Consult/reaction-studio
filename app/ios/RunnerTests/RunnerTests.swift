import AVFoundation
import AVKit
import Flutter
import XCTest
@testable import Runner

class RunnerTests: XCTestCase {
  /// A hardware-only smoke test. Uses sample text and never opens a camera or microphone.
  @MainActor
  func testSystemFloatingWindow() async throws {
    try XCTSkipUnless(AVPictureInPictureController.isPictureInPictureSupported())
    let opened = expectation(description: "Picture in Picture opened")
    let closed = expectation(description: "Picture in Picture closed")
    let script = "The floating script is ready.\n\nRead at your own pace.\nTap Play to begin."
    FloatingPrompter.start(settings: ["script": script], result: { result in
      XCTAssertEqual(result as? Bool, true, (result as? FlutterError)?.message ?? "No start response")
      opened.fulfill()
    }, onStop: { closed.fulfill() })
    await fulfillment(of: [opened], timeout: 10)
    let session = try XCTUnwrap(FloatingPrompter.current)
    let pip = try XCTUnwrap(session.controller)
    let clock = try XCTUnwrap(pip.contentSource?.sampleBufferDisplayLayer?.controlTimebase)
    XCTAssertTrue(pip.isPictureInPictureActive)
    XCTAssertTrue(session.pictureInPictureControllerIsPlaybackPaused(pip))
    XCTAssertEqual(clock.time.seconds, 0, accuracy: 0.01)
    session.pictureInPictureController(pip, setPlaying: true)
    try await Task.sleep(nanoseconds: 1_200_000_000)
    XCTAssertFalse(session.pictureInPictureControllerIsPlaybackPaused(pip))
    XCTAssertGreaterThan(clock.time.seconds, 1)
    XCTAssertTrue(pip.isPictureInPictureActive)
    let range = session.pictureInPictureControllerTimeRangeForPlayback(pip)
    session.pictureInPictureController(pip, skipByInterval: range.duration) {}
    XCTAssertTrue(range.containsTime(clock.time))
    XCTAssertTrue(session.pictureInPictureControllerIsPlaybackPaused(pip))
    session.pictureInPictureController(pip, setPlaying: true)
    XCTAssertLessThan(clock.time.seconds, 0.1)
    session.pictureInPictureController(pip, setPlaying: false)
    pip.stopPictureInPicture()
    await fulfillment(of: [closed], timeout: 5)
    XCTAssertNil(FloatingPrompter.current)
  }

  func testOnlyNonemptyScriptsAndValidTimesProduceFrames() throws {
    XCTAssertNil(PromptFrames(settings: ["script": "  \n\t "]))
    let frames = try XCTUnwrap(PromptFrames(settings: ["script": "你好 👋🏽\nمرحبا"]))
    XCTAssertNil(frames.sample(at: .invalid))
    let time = CMTime(value: 11, timescale: 30)
    let sample = try XCTUnwrap(frames.sample(at: time))
    XCTAssertEqual(sample.presentationTimeStamp, time)
    XCTAssertEqual(sample.duration, CMTime(value: 1, timescale: 30))
    let image = try XCTUnwrap(sample.imageBuffer)
    XCTAssertNotNil(CVPixelBufferGetIOSurface(image))
    XCTAssertEqual(CVPixelBufferGetPixelFormatType(image), kCVPixelFormatType_32BGRA)
  }

  func testStartPositionMovesTheVisibleText() throws {
    func reader(_ position: Double) throws -> PromptFrames {
      try XCTUnwrap(PromptFrames(settings: ["script": "Read me", "size": 40, "startPosition": position]))
    }
    let high = try firstTextRow(reader(0), at: 0)
    let low = try firstTextRow(reader(1), at: 0)
    XCTAssertLessThan(high, 0.25)
    XCTAssertGreaterThan(low, 0.60)
  }

  func testCountdownPreservesFirstLineAndLastLineReturnsToCue() throws {
    let frames = try XCTUnwrap(PromptFrames(settings: [
      "script": "Read me\n\n\n\n\nRead me", "countdown": 2, "size": 20,
      "pointsPerSecond": 27, "startPosition": 0.65
    ]))
    // Leave enough blank lines for the first one to scroll fully out of sight.
    XCTAssertEqual(frames.duration, 8.5, accuracy: 0.001)
    let start = try firstTextRow(frames, at: 0)
    XCTAssertEqual(try firstTextRow(frames, at: 1.5), start)
    XCTAssertLessThan(try firstTextRow(frames, at: 3), start - 0.1)
    XCTAssertEqual(try firstTextRow(frames, at: 7), start)
    XCTAssertEqual(try firstTextRow(frames, at: 8.4), start)
  }

  /// Scan just the script area of the actual BGRA frame, excluding the cue gutter.
  private func firstTextRow(_ frames: PromptFrames, at seconds: Double) throws -> Double {
    let sample = try XCTUnwrap(frames.sample(at: CMTime(seconds: seconds, preferredTimescale: 30)))
    let buffer = try XCTUnwrap(sample.imageBuffer)
    XCTAssertEqual(CVPixelBufferLockBaseAddress(buffer, .readOnly), kCVReturnSuccess)
    defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
    let data = try XCTUnwrap(CVPixelBufferGetBaseAddress(buffer)).assumingMemoryBound(to: UInt8.self)
    let width = CVPixelBufferGetWidth(buffer)
    let height = CVPixelBufferGetHeight(buffer)
    let stride = CVPixelBufferGetBytesPerRow(buffer)
    for y in 0..<height {
      for x in width / 16..<width where data[y * stride + 4 * x] > 200 {
        return Double(y) / Double(height)
      }
    }
    XCTFail("No legible text in the sample")
    return -1
  }
}
