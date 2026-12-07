// Turns received H.264 frames into pictures for the live view and into an MP4 file, without
// re-encoding. Only uses frameworks that also exist on macOS, so the test harness can run it.

import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import VideoToolbox

enum MirrorMediaError: LocalizedError {
  case format(OSStatus)
  case sample(OSStatus)
  case writer(String)
  case noFrames

  var errorDescription: String? {
    switch self {
    case .format(let s): return "The screen's video format is not valid (\(s))."
    case .sample(let s): return "A screen frame could not be read (\(s))."
    case .writer(let m): return "The screen recording could not be written: \(m)"
    case .noFrames: return "No screen frames arrived while recording."
    }
  }
}

enum MirrorMedia {
  static func formatDescription(_ format: MirrorWire.Format) throws -> CMVideoFormatDescription {
    var description: CMVideoFormatDescription?
    let status = format.sps.withUnsafeBytes { (sps: UnsafeRawBufferPointer) -> OSStatus in
      format.pps.withUnsafeBytes { (pps: UnsafeRawBufferPointer) -> OSStatus in
        let pointers: [UnsafePointer<UInt8>] = [
          sps.bindMemory(to: UInt8.self).baseAddress!, pps.bindMemory(to: UInt8.self).baseAddress!,
        ]
        let sizes = [format.sps.count, format.pps.count]
        return CMVideoFormatDescriptionCreateFromH264ParameterSets(
          allocator: kCFAllocatorDefault, parameterSetCount: 2, parameterSetPointers: pointers,
          parameterSetSizes: sizes, nalUnitHeaderLength: 4, formatDescriptionOut: &description)
      }
    }
    guard status == noErr, let description else { throw MirrorMediaError.format(status) }
    return description
  }

  /// A compressed sample buffer holding one frame (AVCC NAL units) at `pts`.
  static func sampleBuffer(
    avcc: Data, format: CMVideoFormatDescription, pts: CMTime, keyframe: Bool
  ) throws -> CMSampleBuffer {
    var block: CMBlockBuffer?
    var status = CMBlockBufferCreateWithMemoryBlock(
      allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: avcc.count,
      blockAllocator: kCFAllocatorDefault, customBlockSource: nil, offsetToData: 0,
      dataLength: avcc.count, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
    guard status == noErr, let block else { throw MirrorMediaError.sample(status) }
    status = avcc.withUnsafeBytes {
      CMBlockBufferReplaceDataBytes(
        with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: avcc.count)
    }
    guard status == noErr else { throw MirrorMediaError.sample(status) }
    var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: pts, decodeTimeStamp: .invalid)
    var size = avcc.count
    var sample: CMSampleBuffer?
    status = CMSampleBufferCreateReady(
      allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: format, sampleCount: 1,
      sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 1,
      sampleSizeArray: &size, sampleBufferOut: &sample)
    guard status == noErr, let sample else { throw MirrorMediaError.sample(status) }
    if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true),
      CFArrayGetCount(attachments) > 0
    {
      let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
      let notSync: CFBoolean = keyframe ? kCFBooleanFalse : kCFBooleanTrue
      CFDictionarySetValue(
        dict, Unmanaged.passUnretained(kCMSampleAttachmentKey_NotSync).toOpaque(),
        Unmanaged.passUnretained(notSync).toOpaque())
    }
    return sample
  }

  /// Seconds on the host clock (the clock the camera and AVFoundation use).
  static func hostNow() -> Double {
    CMTimeGetSeconds(CMClockGetTime(CMClockGetHostTimeClock()))
  }
}

/// Decodes frames into BGRA pixel buffers (IOSurface-backed, so Flutter can show them).
final class MirrorDecoder {
  private var session: VTDecompressionSession?
  private var format: CMVideoFormatDescription?
  /// Called with each decoded picture, on VideoToolbox's queue.
  var onPicture: ((CVPixelBuffer) -> Void)?

  func decode(_ sample: CMSampleBuffer) {
    guard let sampleFormat = CMSampleBufferGetFormatDescription(sample) else { return }
    if session == nil || format.map({ !CMFormatDescriptionEqual($0, otherFormatDescription: sampleFormat) }) ?? true {
      reset()
      makeSession(sampleFormat)
    }
    guard let session else { return }
    let handler = onPicture
    VTDecompressionSessionDecodeFrame(
      session, sampleBuffer: sample, flags: [._EnableAsynchronousDecompression], infoFlagsOut: nil
    ) { status, _, imageBuffer, _, _ in
      if status == noErr, let imageBuffer { handler?(imageBuffer) }
    }
  }

  func reset() {
    if let session {
      VTDecompressionSessionInvalidate(session)
    }
    session = nil
    format = nil
  }

  private func makeSession(_ newFormat: CMVideoFormatDescription) {
    let attributes: [CFString: Any] = [
      kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
      kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
      kCVPixelBufferMetalCompatibilityKey: true,
    ]
    var newSession: VTDecompressionSession?
    let status = VTDecompressionSessionCreate(
      allocator: kCFAllocatorDefault, formatDescription: newFormat, decoderSpecification: nil,
      imageBufferAttributes: attributes as CFDictionary, outputCallback: nil,
      decompressionSessionOut: &newSession)
    if status == noErr {
      session = newSession
      format = newFormat
    }
  }

  deinit { reset() }
}

/// Writes the received frames into an MP4 as they are (no re-encoding). The file starts at the
/// first keyframe and ends where `finish` says, holding the last frame until then.
final class MirrorRecorder {
  let url: URL
  private let format: CMFormatDescription
  private let writer: AVAssetWriter
  private let input: AVAssetWriterInput
  private(set) var firstPTS: CMTime?
  private(set) var lastPTS: CMTime?
  private(set) var frameCount = 0

  init(url: URL, format: CMFormatDescription) throws {
    self.url = url
    self.format = format
    try? FileManager.default.removeItem(at: url)
    writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
    input = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: format)
    input.expectsMediaDataInRealTime = true
    guard writer.canAdd(input) else { throw MirrorMediaError.writer("cannot add the video track") }
    writer.add(input)
    guard writer.startWriting() else {
      throw MirrorMediaError.writer(writer.error?.localizedDescription ?? "cannot start")
    }
  }

  /// Adds a frame. Frames before the first keyframe, out of order, or with a different format are
  /// skipped. Returns whether the frame went into the file.
  @discardableResult
  func append(_ sample: CMSampleBuffer, keyframe: Bool) -> Bool {
    // A file has one format; frames in another (the Mac changed size) are left out.
    guard let sampleFormat = CMSampleBufferGetFormatDescription(sample),
      CMFormatDescriptionEqual(sampleFormat, otherFormatDescription: format)
    else { return false }
    let pts = CMSampleBufferGetPresentationTimeStamp(sample)
    if firstPTS == nil {
      guard keyframe else { return false }
      writer.startSession(atSourceTime: pts)
      firstPTS = pts
    }
    if let lastPTS, CMTimeCompare(pts, lastPTS) <= 0 { return false }
    guard writer.status == .writing, input.isReadyForMoreMediaData else { return false }
    guard input.append(sample) else { return false }
    lastPTS = pts
    frameCount += 1
    return true
  }

  /// Ends the file at `end` (host seconds). Calls back with the file's duration.
  func finish(atHostSeconds end: Double, completion: @escaping (Result<Double, Error>) -> Void) {
    guard let first = firstPTS, let last = lastPTS else {
      writer.cancelWriting()
      try? FileManager.default.removeItem(at: url)
      completion(.failure(MirrorMediaError.noFrames))
      return
    }
    var endTime = CMTime(seconds: end, preferredTimescale: 1_000_000)
    let minimum = CMTimeAdd(last, CMTime(value: 1, timescale: 30))
    if CMTimeCompare(endTime, minimum) < 0 { endTime = minimum }
    input.markAsFinished()
    writer.endSession(atSourceTime: endTime)
    let writer = self.writer
    writer.finishWriting {
      if writer.status == .completed {
        completion(.success(CMTimeGetSeconds(CMTimeSubtract(endTime, first))))
      } else {
        completion(.failure(MirrorMediaError.writer(writer.error?.localizedDescription ?? "failed")))
      }
    }
  }

  func cancel() {
    if writer.status == .writing { writer.cancelWriting() }
    try? FileManager.default.removeItem(at: url)
  }
}
